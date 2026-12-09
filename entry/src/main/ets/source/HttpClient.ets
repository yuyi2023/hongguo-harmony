import { connection, http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { url } from '@kit.ArkTS';
import { AppStore } from '../store/AppStore';

const TAG: string = 'guoapp-http';

export class HttpTextResult {
  code: number;
  body: string;

  constructor(code: number, body: string) {
    this.code = code;
    this.body = body;
  }

  ok(): boolean {
    return this.code >= 200 && this.code < 300;
  }
}

export class HttpClient {
  /** 站源 id -> 主页地址；由 SourceManager 注册，用于按源代理反查。 */
  private static sourceBases: Map<string, string> = new Map<string, string>();

  static registerSourceBase(id: string, base: string): void {
    if (id.length > 0 && base.length > 0) {
      HttpClient.sourceBases.set(id, base);
    }
  }

  private static sourceIdForUrl(requestUrl: string): string {
    let best: string = '';
    let bestLength: number = 0;
    HttpClient.sourceBases.forEach((base: string, id: string) => {
      if (base.length > bestLength && requestUrl.indexOf(base) === 0) {
        best = id;
        bestLength = base.length;
      }
    });
    return best;
  }

  private static parseProxy(raw: string): boolean | connection.HttpProxy {
    if (raw.length === 0) {
      return true;
    }
    try {
      const address: url.URL = url.URL.parseURL(raw);
      const host: string = address.hostname;
      let port: number = address.port.length > 0 ? Number(address.port) : 80;
      if (port <= 0) {
        port = 80;
      }
      if (host.length > 0) {
        return { host: host, port: port, exclusionList: [] };
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'invalid proxy url: %{public}s', raw);
    }
    return true;
  }

  /** 代理配置：按站源覆盖优先，其次全局；direct 显式关闭代理。 */
  static proxyOption(sourceId: string = ''): boolean | connection.HttpProxy {
    const settings = AppStore.instance.data.settings;
    const perSource = settings.sourceProxies[sourceId];
    const useSource: boolean = sourceId.length > 0 && perSource !== undefined &&
      perSource.mode !== 'follow';
    const mode: string = useSource ? perSource.mode : settings.proxyMode;
    const raw: string = (useSource ? perSource.url : settings.proxyUrl).trim();
    if (mode === 'direct') {
      return false;
    }
    if (mode === 'auto') {
      // 自动：始终使用系统代理，忽略可能残留的手动地址。
      return true;
    }
    return HttpClient.parseProxy(raw);
  }

  /** 局域网/本机地址不应走系统或手动代理，否则扫码安装、本地 WebDAV 会失败。 */
  private static isPrivateUrl(requestUrl: string): boolean {
    try {
      const host: string = url.URL.parseURL(requestUrl).hostname;
      if (host === 'localhost' || host === '127.0.0.1' || host === '::1') {
        return true;
      }
      if (host.indexOf('192.168.') === 0 || host.indexOf('10.') === 0) {
        return true;
      }
      if (host.indexOf('172.') === 0) {
        const second: number = Number(host.split('.')[1]);
        return second >= 16 && second <= 31;
      }
    } catch (error) {
    }
    return false;
  }

  static proxyForUrl(requestUrl: string): boolean | connection.HttpProxy {
    if (HttpClient.isPrivateUrl(requestUrl)) {
      return false;
    }
    return HttpClient.proxyOption(HttpClient.sourceIdForUrl(requestUrl));
  }

  static async getText(url: string, headers: Record<string, string>,
    timeoutMs: number = 15000): Promise<HttpTextResult> {
    return HttpClient.send(url, http.RequestMethod.GET, headers, '', timeoutMs, false);
  }

  static async postText(url: string, headers: Record<string, string>, body: string,
    timeoutMs: number = 15000): Promise<HttpTextResult> {
    return HttpClient.send(url, http.RequestMethod.POST, headers, body, timeoutMs, false);
  }

  static async getBinary(url: string, headers: Record<string, string>,
    timeoutMs: number = 20000): Promise<ArrayBuffer | undefined> {
    const request: http.HttpRequest = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: timeoutMs,
        readTimeout: timeoutMs,
        usingCache: false,
        usingProxy: HttpClient.proxyForUrl(url)
      };
      const response: http.HttpResponse = await request.request(url, options);
      const result: string | Object | ArrayBuffer = response.result;
      const size: number = result instanceof ArrayBuffer ? (result as ArrayBuffer).byteLength : 0;
      hilog.info(0x0001, TAG, 'image %{public}d %{public}dB %{public}s', response.responseCode, size,
        url.length > 90 ? url.substring(0, 90) : url);
      if (result instanceof ArrayBuffer && size > 0) {
        return result as ArrayBuffer;
      }
      return undefined;
    } catch (error) {
      hilog.warn(0x0001, TAG, 'binary request failed: %{public}s', JSON.stringify(error));
      return undefined;
    }
  }

  private static async send(url: string, method: http.RequestMethod,
    headers: Record<string, string>, body: string, timeoutMs: number,
    binary: boolean): Promise<HttpTextResult> {
    const request: http.HttpRequest = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: method,
        header: headers,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: timeoutMs,
        readTimeout: timeoutMs,
        usingCache: false,
        usingProxy: HttpClient.proxyForUrl(url)
      };
      if (body.length > 0) {
        options.extraData = body;
      }
      const response: http.HttpResponse = await request.request(url, options);
      const code: number = Number(response.responseCode);
      const text: string = typeof response.result === 'string' ? response.result as string : '';
      return new HttpTextResult(code, text);
    } catch (error) {
      const failure: BusinessError = error as BusinessError;
      hilog.warn(0x0001, TAG, 'request %{public}s failed: %{public}s', url, failure.message);
      throw new Error('网络请求失败：' + failure.message);
    }
  }
}
