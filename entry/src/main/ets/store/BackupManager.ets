import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppStore } from './AppStore';
import { HttpClient } from '../source/HttpClient';

const TAG: string = 'guoapp-webdav';
const FILE_NAME: string = 'guoapp-backup.json';

/** WebDAV 备份：单文件 PUT/GET，兼容坚果云、Nextcloud 等标准 WebDAV。 */
export class BackupManager {
  static readonly instance: BackupManager = new BackupManager();

  /** 规范化用户填写的地址：补协议、去尾部斜杠，区分文件地址与目录地址。 */
  private normalized(): string {
    let raw: string = AppStore.instance.data.settings.webdavUrl.trim();
    if (raw.length === 0) {
      return '';
    }
    if (raw.indexOf('://') < 0) {
      raw = 'https://' + raw;
    }
    while (raw.endsWith('/')) {
      raw = raw.substring(0, raw.length - 1);
    }
    return raw;
  }

  private isFileUrl(): boolean {
    const raw: string = this.normalized();
    return raw.toLowerCase().endsWith('.json');
  }

  /**
   * 备份文件地址：目录型地址统一放进应用的 guoapp 子目录。
   * 部分服务（如坚果云）不允许直接在 WebDAV 根目录 PUT，子目录才可写。
   */
  private endpoint(): string {
    if (this.normalized().length === 0) {
      return '';
    }
    if (this.isFileUrl()) {
      return this.normalized();
    }
    return this.folderUrl() + FILE_NAME;
  }

  /** 备份文件所在目录，始终以 / 结尾，便于 PROPFIND 与 MKCOL。 */
  private folderUrl(): string {
    const raw: string = this.normalized();
    if (raw.length === 0) {
      return '';
    }
    if (this.isFileUrl()) {
      return raw.substring(0, raw.lastIndexOf('/') + 1);
    }
    if (raw.endsWith('/guoapp') || raw.endsWith('/GuoApp')) {
      return raw + '/';
    }
    return raw + '/guoapp/';
  }

  /** 用户填写的目录本身（不含 guoapp 子目录），用于连通性测试。 */
  private baseFolderUrl(): string {
    const raw: string = this.normalized();
    if (raw.length === 0) {
      return '';
    }
    if (this.isFileUrl()) {
      return raw.substring(0, raw.lastIndexOf('/') + 1);
    }
    return raw + '/';
  }

  /** 旧版本曾把文件放在用户填写的目录根下，恢复时兼容这个位置。 */
  private legacyEndpoint(): string {
    const raw: string = this.normalized();
    if (raw.length === 0 || this.isFileUrl()) {
      return '';
    }
    return raw + '/' + FILE_NAME;
  }

  private headers(): Record<string, string> {
    const settings = AppStore.instance.data.settings;
    const headers: Record<string, string> = {
      'Content-Type': 'application/json; charset=utf-8',
      'Accept': 'application/json, text/plain, */*'
    };
    if (settings.webdavUser.length > 0 || settings.webdavPassword.length > 0) {
      const token: string = settings.webdavUser + ':' + settings.webdavPassword;
      const encoder: util.TextEncoder = new util.TextEncoder();
      const bytes: Uint8Array = encoder.encodeInto(token);
      headers['Authorization'] = 'Basic ' + new util.Base64Helper().encodeToStringSync(bytes);
    }
    return headers;
  }

  private async propfind(url: string, depth: string): Promise<number> {
    const request: http.HttpRequest = http.createHttp();
    try {
      const headers: Record<string, string> = this.headers();
      headers['Depth'] = depth;
      const response: http.HttpResponse = await request.request(url, {
        method: http.RequestMethod.POST,
        customMethod: 'PROPFIND',
        header: headers,
        connectTimeout: 15000,
        readTimeout: 20000,
        usingProxy: HttpClient.proxyOption()
      });
      return response.responseCode;
    } catch (error) {
      hilog.warn(0x0001, TAG, 'PROPFIND failed: %{public}s', (error as BusinessError).message);
      return 0;
    } finally {
      try {
        request.destroy();
      } catch (error) {
      }
    }
  }

  private async mkcol(url: string): Promise<number> {
    const request: http.HttpRequest = http.createHttp();
    try {
      const headers: Record<string, string> = this.headers();
      const response: http.HttpResponse = await request.request(url, {
        method: http.RequestMethod.POST,
        customMethod: 'MKCOL',
        header: headers,
        connectTimeout: 15000,
        readTimeout: 15000,
        usingProxy: HttpClient.proxyOption()
      });
      return response.responseCode;
    } catch (error) {
      return 0;
    } finally {
      try {
        request.destroy();
      } catch (error) {
      }
    }
  }

  private originEnd(url: string): number {
    const scheme: number = url.indexOf('://');
    if (scheme < 0) {
      return 0;
    }
    const slash: number = url.indexOf('/', scheme + 3);
    return slash < 0 ? url.length : slash;
  }

  /** 逐级 MKCOL，已存在的目录会返回 405，视为成功。 */
  private async createFolderChain(folder: string): Promise<boolean> {
    const base: string = folder.substring(0, this.originEnd(folder));
    const pathPart: string = folder.substring(this.originEnd(folder));
    const segments: string[] = pathPart.split('/').filter((item: string) => item.length > 0);
    let current: string = base;
    for (const segment of segments) {
      current = current + '/' + segment;
      const code: number = await this.mkcol(current + '/');
      hilog.info(0x0001, TAG, 'MKCOL %{public}s -> %{public}d', current, code);
      if (code !== 201 && code !== 200 && code !== 204 && code !== 405 && code !== 301 &&
        code !== 302) {
        // 目录已存在时部分服务器返回 409/423，继续尝试下一级。
        if (code !== 409 && code !== 423) {
          return false;
        }
      }
    }
    return true;
  }

  /** WebDAV 连通性检测：PROPFIND Depth:0，目录地址补尾部斜杠。 */
  async testConnection(): Promise<string> {
    if (this.normalized().length === 0) {
      return '请先填写 WebDAV 地址';
    }
    const code: number = await this.propfind(this.baseFolderUrl(), '0');
    if (code >= 200 && code < 300) {
      return '连接成功';
    }
    if (code === 401) {
      return '认证失败，请检查用户名和密码';
    }
    if (code === 404) {
      return '目录不存在（上传时会尝试自动创建）';
    }
    if (code === 0) {
      return '连接失败，请检查网络或地址';
    }
    return '连接失败，HTTP ' + code;
  }

  private locationOf(response: http.HttpResponse): string {
    try {
      const header: Record<string, string> = response.header as Record<string, string>;
      for (const key of Object.keys(header)) {
        if (key.toLowerCase() === 'location') {
          const value: string = header[key];
          if (value.indexOf('://') >= 0) {
            return value;
          }
          // 相对重定向：按同源补全。
          return this.normalized().substring(0, this.originEnd(this.normalized())) + value;
        }
      }
    } catch (error) {
    }
    return '';
  }

  private async putOnce(url: string, json: string): Promise<http.HttpResponse | undefined> {
    const request: http.HttpRequest = http.createHttp();
    try {
      return await request.request(url, {
        method: http.RequestMethod.PUT,
        header: this.headers(),
        extraData: json,
        connectTimeout: 20000,
        readTimeout: 30000,
        usingProxy: HttpClient.proxyOption()
      });
    } catch (error) {
      hilog.warn(0x0001, TAG, 'PUT failed: %{public}s', (error as BusinessError).message);
      return undefined;
    } finally {
      try {
        request.destroy();
      } catch (error) {
      }
    }
  }

  /** PUT 并按服务端 3xx 重定向继续提交。 */
  private async putWithRedirects(url: string, json: string): Promise<http.HttpResponse | undefined> {
    let current: string = url;
    let response: http.HttpResponse | undefined = await this.putOnce(current, json);
    let hops: number = 0;
    while (response !== undefined && hops < 3 &&
      (response.responseCode === 301 || response.responseCode === 302 ||
        response.responseCode === 303 || response.responseCode === 307 ||
        response.responseCode === 308)) {
      const next: string = this.locationOf(response);
      if (next.length === 0) {
        break;
      }
      current = next;
      hops++;
      response = await this.putOnce(current, json);
    }
    return response;
  }

  async upload(json: string): Promise<string> {
    const url: string = this.endpoint();
    if (url.length === 0) {
      return '请先填写 WebDAV 地址';
    }
    // 先直接 PUT：部分服务器（坚果云等）对 PROPFIND 无请求体会返回 404，
    // 若以此判断目录不存在会误判，因此以 PUT 的实际结果为准。
    let response: http.HttpResponse | undefined = await this.putWithRedirects(url, json);
    if (response === undefined) {
      return '上传失败：网络不可达';
    }
    if (response.responseCode === 403 || response.responseCode === 404 ||
      response.responseCode === 409) {
      const created: boolean = await this.createFolderChain(this.folderUrl());
      hilog.info(0x0001, TAG, 'folder ensured=%{public}s before retry', created ? 'yes' : 'no');
      response = await this.putWithRedirects(url, json);
      if (response === undefined) {
        return '上传失败：网络不可达';
      }
    }
    if (response.responseCode === 404 || response.responseCode === 409) {
      // 兼容不支持创建子目录的服务端：回退到用户填写的根目录。
      const legacy: string = this.legacyEndpoint();
      if (legacy.length > 0 && legacy !== url) {
        const retried: http.HttpResponse | undefined = await this.putWithRedirects(legacy, json);
        if (retried !== undefined) {
          response = retried;
        }
      }
    }
    const ok: boolean = response.responseCode >= 200 && response.responseCode < 300;
    hilog.info(0x0001, TAG, 'PUT -> %{public}d', response.responseCode);
    return ok ? '已上传 WebDAV 备份' : '上传失败，HTTP ' + response.responseCode;
  }

  async download(): Promise<string> {
    const url: string = this.endpoint();
    if (url.length === 0) {
      return '';
    }
    const body: string = await this.downloadUrl(url);
    if (body.length > 0) {
      return body;
    }
    // 兼容旧版本写在根目录的备份文件。
    const legacy: string = this.legacyEndpoint();
    if (legacy.length > 0 && legacy !== url) {
      return this.downloadUrl(legacy);
    }
    return '';
  }

  private async downloadUrl(url: string): Promise<string> {
    const request: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await request.request(url, {
        method: http.RequestMethod.GET,
        header: this.headers(),
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 20000,
        readTimeout: 30000,
        usingProxy: HttpClient.proxyOption()
      });
      if (response.responseCode >= 200 && response.responseCode < 300) {
        return typeof response.result === 'string' ? response.result as string : '';
      }
      return '';
    } catch (error) {
      return '';
    } finally {
      try {
        request.destroy();
      } catch (error) {
      }
    }
  }

  async restoreFromWebdav(): Promise<string> {
    const raw: string = await this.download();
    if (raw.length === 0) {
      return '未读取到 WebDAV 备份';
    }
    return AppStore.instance.importBackup(raw);
  }
}
