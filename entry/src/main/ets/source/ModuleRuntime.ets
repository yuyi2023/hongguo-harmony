import { webview } from '@kit.ArkWeb';
import { util } from '@kit.ArkTS';
import { http } from '@kit.NetworkKit';
import { preferences } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppContext } from '../store/AppStore';
import { ModuleStore } from './ModuleStore';
import { HttpClient } from './HttpClient';
import { arrayField, asObject, firstTextField, JsonObject, textField } from './Json';
import { ModuleManifest, RankBoard } from './SourceTypes';

const TAG: string = 'guoapp-runtime';
const STATE_STORE: string = 'guoapp_module_state';

interface HostRequest {
  m: string;
  a: Object | null;
}

interface FetchArgs {
  method: string;
  url: string;
  headers: Record<string, string> | null;
  body: string | null;
  binary: boolean;
  timeoutMs: number;
  limit: number;
  followRedirects: boolean;
  anyStatus: boolean;
  acceptStatus: number[];
}

class FetchResult {
  status: number = 0;
  headers: Record<string, string[]> = {};
  body: string = '';
  binary: boolean = false;
  url: string = '';
  blocked: boolean = false;
  oversized: boolean = false;
}

/** 异步网络请求占位：JS 侧轮询取回结果，避免 requestSync 阻塞主线程。 */
class PendingFetch {
  done: boolean = false;
  startedAt: number = 0;
  timeoutMs: number = 0;
  error: string = '';
  url: string = '';
  binary: boolean = false;
  limit: number = 0;
  response: http.HttpResponse | undefined = undefined;
  request: http.HttpRequest | undefined = undefined;
}

class FetchTicket {
  pending: string = '';

  constructor(id: string) {
    this.pending = id;
  }
}

class FetchPoll {
  pending: boolean = false;

  constructor(pending: boolean) {
    this.pending = pending;
  }
}

class HostReply {
  ok: boolean;
  value: Object | null;
  result: Object | null;
  error: string;
  stack: string;

  constructor(ok: boolean, value: Object | null, error: string) {
    this.ok = ok;
    this.value = value;
    this.result = value;
    this.error = error;
    this.stack = '';
  }
}

class HostProxy {
  call(payload: string): string {
    return ModuleRuntime.instance.handle(payload);
  }
}

/**
 * 站源 JS 运行时：隐藏 WebView 中执行原版 main.js，host.fetch 等通过同步代理回到 ArkTS。
 */
export class ModuleRuntime {
  static readonly instance: ModuleRuntime = new ModuleRuntime();

  controller: webview.WebviewController = new webview.WebviewController();
  private proxy: HostProxy = new HostProxy();
  private registered: boolean = false;
  private pageLoaded: boolean = false;
  private pageErrors: number = 0;
  private readyResolve: (() => void) | undefined = undefined;
  private readyPromise: Promise<void> = new Promise<void>((resolve: () => void) => {
    this.readyResolve = resolve;
  });
  private loadedModules: Set<string> = new Set<string>();
  private loadingModules: Map<string, Promise<void>> = new Map<string, Promise<void>>();
  private manifests: Map<string, ModuleManifest> = new Map<string, ModuleManifest>();
  private prefs: preferences.Preferences | undefined = undefined;
  private fetchBudgetUntil: number = 0;
  private pendingFetches: Map<string, PendingFetch> = new Map<string, PendingFetch>();
  private fetchSeq: number = 0;

  onPageEnd(): void {
    if (!this.registered) {
      try {
        this.controller.registerJavaScriptProxy(this.proxy, 'GuoHost', ['call'], []);
        this.registered = true;
        hilog.info(0x0001, TAG, 'proxy registered, reloading runtime page');
        this.controller.refresh();
      } catch (error) {
        hilog.error(0x0001, TAG, 'register proxy failed: %{public}s', JSON.stringify(error));
      }
      return;
    }
    if (!this.pageLoaded) {
      this.pageLoaded = true;
      hilog.info(0x0001, TAG, 'runtime page ready');
      if (this.readyResolve !== undefined) {
        this.readyResolve();
        this.readyResolve = undefined;
      }
      this.controller.runJavaScript('GuoRuntime.selfTest()').then((value: string) => {
        hilog.info(0x0001, TAG, 'self test: %{public}s', value);
      }).catch((error: Object) => {
        hilog.error(0x0001, TAG, 'self test failed: %{public}s', JSON.stringify(error));
      });
    }
  }

  onPageError(): void {
    this.pageErrors++;
    hilog.error(0x0001, TAG, 'runtime page error count=%{public}d', this.pageErrors);
  }

  private async ready(): Promise<void> {
    if (this.pageLoaded) {
      return;
    }
    await Promise.race([
      this.readyPromise,
      new Promise<void>((_resolve: () => void, reject: (error: Error) => void) => {
        setTimeout(() => reject(new Error('站源运行时初始化超时')), 20000);
      })
    ]);
  }

  ensureModule(id: string): Promise<void> {
    if (this.loadedModules.has(id)) {
      return Promise.resolve();
    }
    const pending: Promise<void> | undefined = this.loadingModules.get(id);
    if (pending !== undefined) {
      return pending;
    }
    const task: Promise<void> = this.loadModule(id).finally(() => {
      this.loadingModules.delete(id);
    });
    this.loadingModules.set(id, task);
    return task;
  }

  invalidate(id: string): void {
    this.loadedModules.delete(id);
    this.loadingModules.delete(id);
    this.manifests.delete(id);
    if (this.pageLoaded) {
      this.controller.runJavaScript('GuoRuntime.invalidate(' + JSON.stringify(id) + ')')
        .catch((error: Object) => {
          hilog.warn(0x0001, TAG, 'invalidate module failed: %{public}s', JSON.stringify(error));
        });
    }
  }

  /** 读取并缓存模块 manifest 的能力与榜单元数据。 */
  manifestOf(id: string): ModuleManifest | undefined {
    const cached: ModuleManifest | undefined = this.manifests.get(id);
    if (cached !== undefined) {
      return cached;
    }
    let text: string = '';
    try {
      if (ModuleStore.instance.has(id)) {
        text = util.TextDecoder.create('utf-8').decodeToString(ModuleStore.instance.readManifest(id));
      }
    } catch (error) {
      return undefined;
    }
    if (text.length === 0) {
      return undefined;
    }
    let parsed: JsonObject | undefined = undefined;
    try {
      parsed = asObject(JSON.parse(text) as Object);
    } catch (error) {
      return undefined;
    }
    if (parsed === undefined) {
      return undefined;
    }
    const capabilities: string[] = [];
    const caps: Object[] | undefined = arrayField(parsed, 'capabilities');
    if (caps !== undefined) {
      for (const value of caps) {
        if (typeof value === 'string') {
          capabilities.push(value as string);
        }
      }
    }
    const rankings: RankBoard[] = [];
    const rows: Object[] | undefined = arrayField(parsed, 'rankings');
    if (rows !== undefined) {
      for (const value of rows) {
        const row: JsonObject | undefined = asObject(value);
        const boardId: string = textField(row, 'id');
        if (boardId.length === 0) {
          continue;
        }
        rankings.push(new RankBoard(boardId, firstTextField(row, ['name'], boardId),
          textField(row, 'description')));
      }
    }
    const manifest: ModuleManifest =
      new ModuleManifest(textField(parsed, 'id', id), capabilities, rankings);
    this.manifests.set(id, manifest);
    return manifest;
  }

  private async loadModule(id: string): Promise<void> {
    await this.ready();
    if (!ModuleStore.instance.has(id)) {
      throw new Error('站源模块未安装：' + id);
    }
    const source: Uint8Array = ModuleStore.instance.readMain(id);
    const manifest: Uint8Array = ModuleStore.instance.readManifest(id);
    const encoded: string = new util.Base64Helper().encodeToStringSync(source);
    const manifestText: string = util.TextDecoder.create('utf-8').decodeToString(manifest);
    const script: string = 'GuoRuntime.load(' + JSON.stringify(id) + ',' +
      JSON.stringify(encoded) + ',' + JSON.stringify(manifestText) + ')';
    const raw: string = await this.controller.runJavaScript(script);
    const reply: HostReply = this.parseReply(raw);
    if (!reply.ok) {
      throw new Error(reply.error);
    }
    this.loadedModules.add(id);
    hilog.info(0x0001, TAG, 'module loaded: %{public}s', id);
  }

  async invoke(id: string, functionName: string, argsJson: string): Promise<Object | null> {
    await this.ensureModule(id);
    hilog.info(0x0001, TAG, 'invoke begin %{public}s.%{public}s', id, functionName);
    const script: string = 'GuoRuntime.invoke(' + JSON.stringify(id) + ',' +
      JSON.stringify(functionName) + ',' + JSON.stringify(argsJson) + ')';
    let raw: string = '';
    // 站源同步逻辑在 WebView 线程执行，网络请求改为异步轮询，这里只限制单次调用总耗时。
    this.fetchBudgetUntil = Date.now() + 20000;
    try {
      raw = await this.runWithTimeout(script, 40000);
    } catch (error) {
      hilog.error(0x0001, TAG, 'invoke rejected %{public}s.%{public}s: %{public}s',
        id, functionName, (error as Error).message);
      throw error as Error;
    } finally {
      this.fetchBudgetUntil = 0;
    }
    hilog.info(0x0001, TAG, 'invoke raw len=%{public}d head=%{public}s', raw.length,
      raw.length > 120 ? raw.substring(0, 120) : raw);
    const reply: HostReply = this.parseReply(raw);
    if (!reply.ok) {
      hilog.error(0x0001, TAG, 'invoke %{public}s.%{public}s error=%{public}s stack=%{public}s',
        id, functionName, reply.error, reply.stack === undefined ? '' : reply.stack);
      throw new Error(reply.error.length > 0 ? reply.error : '站源模块调用失败');
    }
    const output: Object | null = reply.result !== undefined ? reply.result : reply.value;
    const serialized: string = JSON.stringify(output === undefined ? null : output);
    hilog.info(0x0001, TAG, 'invoke %{public}s.%{public}s result=%{public}s',
      id, functionName, serialized.length > 160 ? serialized.substring(0, 160) : serialized);
    return output;
  }

  private runWithTimeout(script: string, milliseconds: number): Promise<string> {
    return new Promise<string>((resolve: (value: string) => void, reject: (error: Error) => void) => {
      let settled: boolean = false;
      const timer: number = setTimeout(() => {
        if (settled) {
          return;
        }
        settled = true;
        hilog.error(0x0001, TAG, 'runtime invoke timeout, reloading runtime page');
        this.hardReset();
        reject(new Error('站源响应超时，已中断本次请求'));
      }, milliseconds);
      this.controller.runJavaScript(script).then((value: string) => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(timer);
        resolve(value);
      }).catch((error: Object) => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(timer);
        reject(error as Error);
      });
    });
  }

  /** 站源同步请求卡死时，重载运行时页面以中断渲染进程中的阻塞调用。 */
  private hardReset(): void {
    this.pageLoaded = false;
    this.readyPromise = new Promise<void>((resolve: () => void) => {
      this.readyResolve = resolve;
    });
    this.loadedModules.clear();
    this.loadingModules.clear();
    for (const pending of this.pendingFetches.values()) {
      try {
        pending.request?.destroy();
      } catch (error) {
      }
    }
    this.pendingFetches.clear();
    this.registered = false;
    try {
      this.controller.refresh();
    } catch (error) {
      hilog.error(0x0001, TAG, 'runtime refresh failed: %{public}s', JSON.stringify(error));
    }
  }

  private parseReply(raw: string): HostReply {
    let text: string = raw;
    try {
      const first: Object = JSON.parse(raw) as Object;
      if (typeof first === 'string') {
        text = first as string;
      }
    } catch (error) {
    }
    try {
      return JSON.parse(text) as HostReply;
    } catch (error) {
      throw new Error('站源运行时返回格式无效');
    }
  }

  handle(payload: string): string {
    let request: HostRequest;
    try {
      request = JSON.parse(payload) as HostRequest;
    } catch (error) {
      return JSON.stringify(new HostReply(false, null, '请求格式无效'));
    }
    const startedAt: number = Date.now();
    try {
      const value: Object | null = this.dispatch(request.m, request.a);
      const replyText: string = JSON.stringify(new HostReply(true, value, ''));
      if (request.m !== 'poll') {
        hilog.info(0x0001, TAG, 'host %{public}s %{public}dms reply=%{public}d',
          request.m, Date.now() - startedAt, replyText.length);
      }
      return replyText;
    } catch (error) {
      const message: string = (error as Error).message;
      hilog.warn(0x0001, TAG, 'host %{public}s failed: %{public}s', request.m, message);
      return JSON.stringify(new HostReply(false, null, message));
    }
  }

  private dispatch(method: string, args: Object | null): Object | null {
    if (method === 'ping') {
      return 'pong';
    }
    if (method === 'fetch') {
      return this.handleFetch(args as FetchArgs);
    }
    if (method === 'poll') {
      return this.handlePoll(args as Object);
    }
    if (method === 'prepareMedia') {
      return this.handlePrepareMedia(args as Object);
    }
    if (method === 'loadState') {
      return this.loadState(args as Object);
    }
    if (method === 'saveState') {
      return this.saveState(args as Object);
    }
    if (method === 'log') {
      hilog.info(0x0001, TAG, '%{public}s', JSON.stringify(args));
      return null;
    }
    throw new Error('不支持的宿主能力：' + method);
  }

  private handleFetch(args: FetchArgs): Object {
    const url: string = args.url === undefined ? '' : args.url.trim();
    if (url.indexOf('https://') !== 0 && url.indexOf('http://') !== 0) {
      throw new Error('请求地址无效');
    }
    const headers: Record<string, string> = args.headers === null || args.headers === undefined ? {} : args.headers;
    const requestHeaders: Record<string, string> = {};
    let hasEncoding: boolean = false;
    for (const key of Object.keys(headers)) {
      const name: string = key;
      const lower: string = name.toLowerCase();
      if (lower === 'content-length' || lower === 'host' || lower === 'connection') {
        continue;
      }
      if (lower === 'accept-encoding') {
        hasEncoding = true;
      }
      requestHeaders[name] = String(headers[key]);
    }
    // 站源模块按纯文本解析 JSON，避免服务端返回 gzip 压缩体。
    if (!hasEncoding) {
      requestHeaders['Accept-Encoding'] = 'identity';
    }
    if (url.indexOf('/novel/commentapi/') >= 0) {
      let signature: string = '';
      for (const key of Object.keys(requestHeaders)) {
        const lower: string = key.toLowerCase();
        if (lower.indexOf('x-') === 0 || lower === 'content-type') {
          signature += key + '=' + requestHeaders[key] + '; ';
        }
      }
      let bodyText: string = '';
      const encoded: string = args.body === undefined || args.body === null ? '' : args.body;
      if (encoded.length > 0) {
        try {
          bodyText = util.TextDecoder.create('utf-8')
            .decodeToString(new util.Base64Helper().decodeSync(encoded));
        } catch (error) {
        }
      }
      hilog.info(0x0001, TAG, 'comment request %{public}s %{public}s body=%{public}s sig=%{public}s',
        args.method, url, bodyText.substring(0, 400), signature.substring(0, 500));
    }
    const remaining: number = this.fetchBudgetUntil > 0 ? this.fetchBudgetUntil - Date.now() : 20000;
    if (remaining <= 0) {
      throw new Error('站源请求超时（单次调用已超过 20 秒）');
    }
    const requested: number = args.timeoutMs > 0 ? Math.min(Math.max(args.timeoutMs, 1000), 15000) : 12000;
    const timeout: number = Math.min(requested, Math.max(remaining, 800));
    const options: http.HttpRequestOptions = {
      method: this.methodOf(args.method),
      header: requestHeaders,
      connectTimeout: Math.min(3000, timeout),
      readTimeout: timeout,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      usingCache: false,
      usingProxy: HttpClient.proxyOption()
    };
    if (args.body !== null && args.body !== undefined && args.body.length > 0) {
      const bytes: Uint8Array = new util.Base64Helper().decodeSync(args.body);
      if (bytes.length > 0) {
        const copy: Uint8Array = new Uint8Array(bytes.length);
        copy.set(bytes);
        options.extraData = copy.buffer;
      }
    }
    const id: string = 'f' + (++this.fetchSeq);
    const pending: PendingFetch = new PendingFetch();
    pending.startedAt = Date.now();
    pending.timeoutMs = timeout;
    pending.url = url;
    pending.binary = args.binary === true;
    pending.limit = args.limit;
    const request: http.HttpRequest = http.createHttp();
    pending.request = request;
    this.pendingFetches.set(id, pending);
    hilog.info(0x0001, TAG, 'fetch start %{public}s', url.length > 120 ? url.substring(0, 120) : url);
    try {
      // 使用异步 request + JS 轮询，避免 requestSync 阻塞 UI 线程并触发 libhttp 崩溃。
      request.request(url, options, (error: BusinessError, data: http.HttpResponse) => {
        if (pending.done) {
          return;
        }
        if (error) {
          pending.error = error.message;
        } else {
          pending.response = data;
        }
        pending.done = true;
      });
    } catch (error) {
      pending.done = true;
      pending.error = (error as Error).message;
    }
    return new FetchTicket(id) as Object;
  }

  /** JS 侧轮询异步请求结果；未完成时立即返回，避免占用 UI 线程。 */
  private handlePoll(args: Object): Object {
    const record: Record<string, Object> = args as Record<string, Object>;
    const id: string = typeof record['id'] === 'string' ? record['id'] as string : '';
    const pending: PendingFetch | undefined = this.pendingFetches.get(id);
    if (pending === undefined) {
      throw new Error('网络请求已失效');
    }
    if (!pending.done) {
      if (Date.now() - pending.startedAt > pending.timeoutMs + 3000) {
        pending.done = true;
        pending.error = '网络请求超时';
        try {
          pending.request?.destroy();
        } catch (error) {
        }
      } else {
        return new FetchPoll(true) as Object;
      }
    }
    this.pendingFetches.delete(id);
    if (pending.error.length > 0) {
      throw new Error('网络请求失败：' + pending.error);
    }
    const response: http.HttpResponse | undefined = pending.response;
    if (response === undefined) {
      throw new Error('网络请求失败：无响应');
    }
    hilog.info(0x0001, TAG, 'fetch done %{public}d ms status=%{public}d body=%{public}d binary=%{public}s',
      Date.now() - pending.startedAt, response.responseCode,
      response.result instanceof ArrayBuffer ? (response.result as ArrayBuffer).byteLength : 0,
      String(pending.binary));
    const result: FetchResult = new FetchResult();
    result.status = response.responseCode;
    result.url = pending.url;
    result.headers = this.headerMap(response.header);
    const body: Object = response.result;
    if (body instanceof ArrayBuffer) {
      const bytes: Uint8Array = new Uint8Array(body as ArrayBuffer);
      const limit: number = Math.min(pending.limit > 0 ? pending.limit : 4 * 1024 * 1024, 8 * 1024 * 1024);
      if (bytes.length > limit) {
        result.oversized = true;
        throw new Error('返回的数据过大');
      }
      if (pending.binary) {
        result.binary = true;
        result.body = new util.Base64Helper().encodeToStringSync(bytes);
      } else {
        result.body = util.TextDecoder.create('utf-8').decodeToString(bytes);
      }
    } else if (typeof body === 'string') {
      result.body = body as string;
    } else if (body !== undefined && body !== null) {
      result.body = JSON.stringify(body);
    }
    if (pending.url.indexOf('/novel/commentapi/') >= 0 && !result.binary) {
      const text: string = typeof result.body === 'string' ? result.body as string : '';
      hilog.info(0x0001, TAG, 'comment response %{public}d %{public}s',
        result.status, text.substring(0, 700));
    }
    return result as Object;
  }

  private methodOf(method: string): http.RequestMethod {
    switch ((method === undefined || method === null ? 'GET' : method).toUpperCase()) {
      case 'POST':
        return http.RequestMethod.POST;
      case 'PUT':
        return http.RequestMethod.PUT;
      case 'DELETE':
        return http.RequestMethod.DELETE;
      case 'HEAD':
        return http.RequestMethod.HEAD;
      case 'OPTIONS':
        return http.RequestMethod.OPTIONS;
      case 'TRACE':
        return http.RequestMethod.TRACE;
      case 'CONNECT':
        return http.RequestMethod.CONNECT;
      default:
        return http.RequestMethod.GET;
    }
  }

  private headerMap(header: Object): Record<string, string[]> {
    const result: Record<string, string[]> = {};
    if (header === undefined || header === null) {
      return result;
    }
    const source: Record<string, string> = header as Record<string, string>;
    for (const key of Object.keys(source)) {
      const value: string = String(source[key]);
      result[key] = [value];
      const lower: string = key.toLowerCase();
      if (result[lower] === undefined) {
        result[lower] = [value];
      }
      const canonical: string = this.canonicalHeader(key);
      if (result[canonical] === undefined) {
        result[canonical] = [value];
      }
    }
    return result;
  }

  private canonicalHeader(name: string): string {
    const parts: string[] = name.split('-');
    const result: string[] = [];
    for (const part of parts) {
      if (part.length === 0) {
        result.push(part);
      } else {
        result.push(part.charAt(0).toUpperCase() + part.substring(1).toLowerCase());
      }
    }
    return result.join('-');
  }

  /** 对齐原版 prepareWebMedia / finishMedia：校验地址，m3u8 由播放器直接拉流。 */
  private handlePrepareMedia(args: Object): Object {
    const media: Record<string, Object> = args as Record<string, Object>;
    const url: string = typeof media['url'] === 'string' ? (media['url'] as string).trim() : '';
    if (url.indexOf('https://') !== 0 && url.indexOf('http://') !== 0) {
      throw new Error('站源未返回有效播放地址，请刷新详情后重试');
    }
    return media as Object;
  }

  private statePreferences(): preferences.Preferences | undefined {
    if (this.prefs !== undefined) {
      return this.prefs;
    }
    const context = AppContext.context;
    if (context === undefined) {
      return undefined;
    }
    try {
      this.prefs = preferences.getPreferencesSync(context, { name: STATE_STORE });
    } catch (error) {
      hilog.error(0x0001, TAG, 'open state store failed');
      return undefined;
    }
    return this.prefs;
  }

  private loadState(args: Object): Object {
    const record: Record<string, Object> = args as Record<string, Object>;
    const name: string = typeof record['name'] === 'string' ? record['name'] as string : '';
    const store: preferences.Preferences | undefined = this.statePreferences();
    if (store === undefined || name.length === 0) {
      return '';
    }
    const value: string = store.getSync(name, '') as string;
    return value;
  }

  private saveState(args: Object): Object | null {
    const record: Record<string, Object> = args as Record<string, Object>;
    const name: string = typeof record['name'] === 'string' ? record['name'] as string : '';
    const value: string = typeof record['value'] === 'string' ? record['value'] as string : '';
    const store: preferences.Preferences | undefined = this.statePreferences();
    if (store === undefined || name.length === 0) {
      return null;
    }
    store.putSync(name, value);
    store.flushSync();
    return null;
  }
}

/**
 * 常驻的隐藏 WebView，承载站源 JS 运行时。
 */
@Component
export struct ModuleHostView {
  build() {
    Web({ src: $rawfile('runtime.html'), controller: ModuleRuntime.instance.controller })
      .width(2)
      .height(2)
      .opacity(0.01)
      .position({ x: 0, y: 0 })
      .hitTestBehavior(HitTestMode.None)
      .javaScriptAccess(true)
      .domStorageAccess(true)
      .fileAccess(true)
      .onControllerAttached(() => {
      })
      .onPageEnd(() => {
        ModuleRuntime.instance.onPageEnd();
      })
      .onErrorReceive(() => {
        ModuleRuntime.instance.onPageError();
      })
  }
}

