import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { HttpClient, HttpTextResult } from './HttpClient';
import { ModuleStore } from './ModuleStore';
import { SourceMeta } from './SourceTypes';

const TAG: string = 'guoapp-repo';
const INDEX_URL: string = 'https://raw.githubusercontent.com/guoapp-modules/index/main/index.json';
/** 依次尝试的索引镜像，兼容国内网络环境。 */
const INDEX_CANDIDATES: string[] = [
  INDEX_URL,
  'https://cdn.jsdelivr.net/gh/guoapp-modules/index@main/index.json',
  'https://gh-proxy.com/https://raw.githubusercontent.com/guoapp-modules/index/main/index.json',
  'https://ghproxy.net/https://raw.githubusercontent.com/guoapp-modules/index/main/index.json'
];
const USER_AGENT: string = 'GuoApp-Harmony/2.0';

/** 依次尝试的模块文件镜像，兼容国内网络环境。 */
function fileCandidates(repo: string, tag: string, file: string): string[] {
  return [
    'https://raw.githubusercontent.com/' + repo + '/' + tag + '/' + file,
    'https://cdn.jsdelivr.net/gh/' + repo + '@' + tag + '/' + file,
    'https://gh-proxy.com/https://raw.githubusercontent.com/' + repo + '/' + tag + '/' + file,
    'https://raw.gitmirror.com/' + repo + '/' + tag + '/' + file
  ];
}

/** 在线仓库中的一个模块条目。 */
export class RemoteModule {
  id: string = '';
  name: string = '';
  version: string = '';
  description: string = '';
  adult: boolean = false;
  repo: string = '';
  tag: string = '';
  manifestSha: string = '';
  mainSha: string = '';

  urlOf(file: string): string {
    return fileCandidates(this.repo, this.tag, file)[0];
  }

  mirrorOf(file: string): string {
    return fileCandidates(this.repo, this.tag, file)[1];
  }

  candidatesOf(file: string): string[] {
    return fileCandidates(this.repo, this.tag, file);
  }
}

export class RepoInstallResult {
  installed: string[] = [];
  failed: string[] = [];
  message: string = '';
}

/** 在线站源仓库：索引拉取、下载校验、安装与更新检查。 */
export class Repository {
  static readonly instance: Repository = new Repository();

  private cachedModules: RemoteModule[] | undefined = undefined;
  private cachedAt: number = 0;

  private headers(): Record<string, string> {
    const result: Record<string, string> = {};
    result['Accept'] = 'application/json, text/plain, */*';
    result['User-Agent'] = USER_AGENT;
    return result;
  }

  /** 拉取在线索引；缓存 5 分钟，失败时使用旧缓存。 */
  async modules(force: boolean = false): Promise<RemoteModule[]> {
    if (!force && this.cachedModules !== undefined && Date.now() - this.cachedAt < 5 * 60 * 1000) {
      return this.cachedModules;
    }
    let text: string = '';
    let lastError: string = '';
    for (const candidate of INDEX_CANDIDATES) {
      try {
        const result: HttpTextResult = await HttpClient.getText(candidate, this.headers(), 8000);
        if (result.ok() && result.body.length > 0) {
          text = result.body;
          break;
        }
        lastError = 'HTTP ' + result.code;
      } catch (error) {
        lastError = (error as Error).message;
        hilog.warn(0x0001, TAG, 'index candidate failed: %{public}s', lastError);
      }
    }
    if (text.length === 0) {
      throw new Error('在线索引不可用：' + lastError);
    }
    const modules: RemoteModule[] = this.parseIndex(text);
    this.cachedModules = modules;
    this.cachedAt = Date.now();
    return modules;
  }

  private parseIndex(text: string): RemoteModule[] {
    let parsed: Record<string, Object>;
    try {
      parsed = JSON.parse(text) as Record<string, Object>;
    } catch (error) {
      throw new Error('在线索引格式无效');
    }
    const rows: Object[] | undefined = parsed['modules'] as Object[];
    if (!Array.isArray(rows)) {
      throw new Error('在线索引缺少 modules');
    }
    const result: RemoteModule[] = [];
    for (const value of rows) {
      const row: Record<string, Object> = value as Record<string, Object>;
      if (row === null || row === undefined) {
        continue;
      }
      const module: RemoteModule = new RemoteModule();
      module.id = this.textOf(row, 'id');
      module.name = this.textOf(row, 'name');
      module.version = this.textOf(row, 'version');
      module.description = this.textOf(row, 'description');
      module.adult = row['adult'] === true;
      module.repo = this.textOf(row, 'repo');
      module.tag = this.textOf(row, 'tag');
      const sha: Record<string, Object> | undefined = row['sha256'] as Record<string, Object>;
      if (sha !== undefined && sha !== null) {
        module.manifestSha = this.textOf(sha, 'manifest.json');
        module.mainSha = this.textOf(sha, 'main.js');
      }
      if (module.id.length === 0 || module.repo.length === 0 || module.tag.length === 0) {
        continue;
      }
      result.push(module);
    }
    hilog.info(0x0001, TAG, 'index modules=%{public}d', result.length);
    return result;
  }

  remoteOf(modules: RemoteModule[], id: string): RemoteModule | undefined {
    return modules.find((item: RemoteModule) => item.id === id);
  }

  /** 安装单个在线模块。 */
  async install(remote: RemoteModule): Promise<SourceMeta> {
    const manifestBytes: Uint8Array = await this.download(remote, 'manifest.json');
    this.verify(remote.manifestSha, manifestBytes, 'manifest.json');
    const mainBytes: Uint8Array = await this.download(remote, 'main.js');
    this.verify(remote.mainSha, mainBytes, 'main.js');
    const manifestText: string = util.TextDecoder.create('utf-8').decodeToString(manifestBytes);
    let manifestId: string = '';
    try {
      const parsed: Record<string, Object> = JSON.parse(manifestText) as Record<string, Object>;
      manifestId = this.textOf(parsed, 'id');
    } catch (error) {
      throw new Error('模块 manifest.json 不是合法 JSON');
    }
    if (manifestId.length > 0 && manifestId !== remote.id) {
      throw new Error('模块 id 与索引不一致');
    }
    return ModuleStore.instance.installFiles(manifestText, mainBytes, ModuleStore.ONLINE);
  }

  /** 一键安装多个在线模块，逐项返回成功/失败。 */
  async installAll(modules: RemoteModule[],
    onProgress: (text: string) => void): Promise<RepoInstallResult> {
    const result: RepoInstallResult = new RepoInstallResult();
    let index: number = 0;
    for (const module of modules) {
      index++;
      onProgress('正在安装 ' + index + '/' + modules.length + ' · ' + module.name);
      try {
        await this.install(module);
        result.installed.push(module.id);
      } catch (error) {
        hilog.warn(0x0001, TAG, 'install %{public}s failed: %{public}s',
          module.id, (error as Error).message);
        result.failed.push(module.name + '：' + (error as Error).message);
      }
    }
    result.message = '已安装 ' + result.installed.length + ' 个' +
      (result.failed.length > 0 ? '，失败 ' + result.failed.length + ' 个' : '');
    return result;
  }

  /** 下载模块文件，依次尝试主地址与镜像。 */
  private async download(remote: RemoteModule, file: string): Promise<Uint8Array> {
    const headers: Record<string, string> = {};
    headers['User-Agent'] = USER_AGENT;
    for (const candidate of remote.candidatesOf(file)) {
      const data: ArrayBuffer | undefined = await HttpClient.getBinary(candidate, headers, 30000);
      if (data !== undefined && data.byteLength > 0) {
        return new Uint8Array(data);
      }
      hilog.warn(0x0001, TAG, 'download candidate failed: %{public}s', candidate);
    }
    throw new Error('下载 ' + file + ' 失败（所有镜像均不可用）');
  }

  private verify(expected: string, bytes: Uint8Array, file: string): void {
    if (expected.length === 0) {
      return;
    }
    const actual: string = this.sha256Sync(bytes);
    if (actual.toLowerCase() !== expected.toLowerCase()) {
      throw new Error(file + ' 校验失败（SHA-256 不匹配）');
    }
  }

  private sha256Sync(bytes: Uint8Array): string {
    const md: cryptoFramework.Md = cryptoFramework.createMd('SHA256');
    md.updateSync({ data: bytes });
    const digest: cryptoFramework.DataBlob = md.digestSync();
    let text: string = '';
    for (let index = 0; index < digest.data.length; index++) {
      const part: string = digest.data[index].toString(16);
      text += part.length === 1 ? '0' + part : part;
    }
    return text;
  }

  /** 版本号比较：按点分段，数字优先比较。 */
  static compareVersion(left: string, right: string): number {
    const a: string[] = left.split('.');
    const b: string[] = right.split('.');
    const size: number = Math.max(a.length, b.length);
    for (let index = 0; index < size; index++) {
      const x: number = index < a.length ? Number(a[index]) : 0;
      const y: number = index < b.length ? Number(b[index]) : 0;
      const nx: boolean = Number.isFinite(x);
      const ny: boolean = Number.isFinite(y);
      if (nx && ny) {
        if (x !== y) {
          return x > y ? 1 : -1;
        }
      } else {
        const sx: string = index < a.length ? a[index] : '';
        const sy: string = index < b.length ? b[index] : '';
        if (sx !== sy) {
          return sx > sy ? 1 : -1;
        }
      }
    }
    return 0;
  }

  private textOf(record: Record<string, Object>, key: string): string {
    const value: Object | undefined = record[key];
    return typeof value === 'string' ? (value as string).trim() : '';
  }
}
