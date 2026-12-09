import { fileIo } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppContext } from '../store/AppStore';
import { HttpClient } from './HttpClient';
import { SourceMeta } from './SourceTypes';

const TAG: string = 'guoapp-modstore';
const ID_PATTERN: RegExp = /^[a-z0-9][a-z0-9_-]{0,40}$/;

class CustomRecord {
  id: string = '';
  name: string = '';
  version: string = '';
  description: string = '';
  adult: boolean = false;
}

/**
 * 站源模块本地仓库，按两层优先级存放：
 *   手动（manual）> 在线仓库（online）。
 * 同一 id 高层覆盖低层；卸载高层后自动回退到低层。
 */
export class ModuleStore {
  static readonly instance: ModuleStore = new ModuleStore();

  static readonly MANUAL: string = 'manual';
  static readonly ONLINE: string = 'online';

  private manualCache: CustomRecord[] | undefined = undefined;
  private onlineCache: CustomRecord[] | undefined = undefined;
  private prepared: boolean = false;

  private root(): string {
    const context = AppContext.context;
    if (context === undefined) {
      throw new Error('应用上下文未就绪');
    }
    return context.filesDir + '/guoapp_modules';
  }

  private manualRoot(): string {
    return this.root() + '/manual';
  }

  private onlineRoot(): string {
    return this.root() + '/online';
  }

  private layerRoot(layer: string): string {
    return layer === ModuleStore.ONLINE ? this.onlineRoot() : this.manualRoot();
  }

  private registryOf(layer: string): string {
    return this.root() + '/' + (layer === ModuleStore.ONLINE ? 'online.json' : 'manual.json');
  }

  moduleDir(id: string): string {
    return this.layerRoot(this.layerOf(id)) + '/' + id;
  }

  dirOf(id: string, layer: string): string {
    return this.layerRoot(layer) + '/' + id;
  }

  private ensureDir(path: string): void {
    if (!fileIo.accessSync(path)) {
      fileIo.mkdirSync(path, true);
    }
  }

  private prepare(): void {
    if (this.prepared) {
      return;
    }
    this.prepared = true;
    this.ensureDir(this.root());
    this.ensureDir(this.manualRoot());
    this.ensureDir(this.onlineRoot());
    this.migrateLegacy();
  }

  reload(): void {
    this.prepared = false;
    this.manualCache = undefined;
    this.onlineCache = undefined;
  }

  /** 旧版本（单层 registry.json）迁移到 manual 层，避免升级后丢失已装模块。 */
  private migrateLegacy(): void {
    const legacy: string = this.root() + '/registry.json';
    if (!fileIo.accessSync(legacy) || fileIo.accessSync(this.registryOf(ModuleStore.MANUAL))) {
      return;
    }
    try {
      const parsed: CustomRecord[] = JSON.parse(fileIo.readTextSync(legacy)) as CustomRecord[];
      if (!Array.isArray(parsed) || parsed.length === 0) {
        return;
      }
      const kept: CustomRecord[] = [];
      for (const record of parsed) {
        if (record === null || record.id === undefined || record.id.length === 0) {
          continue;
        }
        const from: string = this.root() + '/' + record.id;
        if (!fileIo.accessSync(from + '/main.js') || !fileIo.accessSync(from + '/manifest.json')) {
          continue;
        }
        const to: string = this.manualRoot() + '/' + record.id;
        this.ensureDir(to);
        this.writeBytes(to + '/main.js', this.readBytes(from + '/main.js'));
        this.writeText(to + '/manifest.json', fileIo.readTextSync(from + '/manifest.json'));
        kept.push(record);
      }
      if (kept.length > 0) {
        this.writeText(this.registryOf(ModuleStore.MANUAL), JSON.stringify(kept));
        hilog.info(0x0001, TAG, 'migrated %{public}d legacy modules', kept.length);
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'migrate legacy failed: %{public}s', (error as Error).message);
    }
  }

  private recordsOf(layer: string): CustomRecord[] {
    this.prepare();
    if (layer === ModuleStore.ONLINE) {
      if (this.onlineCache !== undefined) {
        return this.onlineCache;
      }
      this.onlineCache = this.readRegistry(ModuleStore.ONLINE);
      return this.onlineCache;
    }
    if (this.manualCache !== undefined) {
      return this.manualCache;
    }
    this.manualCache = this.readRegistry(ModuleStore.MANUAL);
    return this.manualCache;
  }

  private readRegistry(layer: string): CustomRecord[] {
    const result: CustomRecord[] = [];
    try {
      const path: string = this.registryOf(layer);
      if (fileIo.accessSync(path)) {
        const parsed: CustomRecord[] = JSON.parse(fileIo.readTextSync(path)) as CustomRecord[];
        if (Array.isArray(parsed)) {
          for (const item of parsed) {
            if (item !== null && item.id !== undefined && item.id.length > 0) {
              result.push(item);
            }
          }
        }
      }
    } catch (error) {
      hilog.error(0x0001, TAG, 'read %{public}s registry failed: %{public}s',
        layer, (error as Error).message);
    }
    return result;
  }

  private persist(layer: string): void {
    this.prepare();
    const records: CustomRecord[] = this.recordsOf(layer);
    this.writeText(this.registryOf(layer), JSON.stringify(records));
  }

  /** 合并两层元数据：手动 > 在线；返回本地层可用的 id。 */
  metas(): SourceMeta[] {
    const result: SourceMeta[] = [];
    const online: CustomRecord[] = this.recordsOf(ModuleStore.ONLINE);
    const manual: CustomRecord[] = this.recordsOf(ModuleStore.MANUAL);
    const used: Set<string> = new Set<string>();
    for (const record of manual) {
      if (!this.filesOk(ModuleStore.MANUAL, record.id)) {
        continue;
      }
      used.add(record.id);
      result.push(this.metaOfRecord(record));
    }
    for (const record of online) {
      if (used.has(record.id) || !this.filesOk(ModuleStore.ONLINE, record.id)) {
        continue;
      }
      used.add(record.id);
      result.push(this.metaOfRecord(record));
    }
    return result;
  }

  /** 单层元数据（用于在线仓库和手动页展示）。 */
  metasOf(layer: string): SourceMeta[] {
    const result: SourceMeta[] = [];
    for (const record of this.recordsOf(layer)) {
      if (this.filesOk(layer, record.id)) {
        result.push(this.metaOfRecord(record));
      }
    }
    return result;
  }

  private metaOfRecord(record: CustomRecord): SourceMeta {
    return new SourceMeta(record.id, record.name, record.version,
      record.description, record.adult === true, false, true);
  }

  private filesOk(layer: string, id: string): boolean {
    const dir: string = this.dirOf(id, layer);
    return fileIo.accessSync(dir + '/main.js') && fileIo.accessSync(dir + '/manifest.json');
  }

  hasManual(id: string): boolean {
    return this.recordsOf(ModuleStore.MANUAL).some((record: CustomRecord) => record.id === id) &&
      this.filesOk(ModuleStore.MANUAL, id);
  }

  hasOnline(id: string): boolean {
    return this.recordsOf(ModuleStore.ONLINE).some((record: CustomRecord) => record.id === id) &&
      this.filesOk(ModuleStore.ONLINE, id);
  }

  has(id: string): boolean {
    return this.hasManual(id) || this.hasOnline(id);
  }

  /** 当前生效层：manual / online / ''（不存在）。 */
  layerOf(id: string): string {
    if (this.hasManual(id)) {
      return ModuleStore.MANUAL;
    }
    if (this.hasOnline(id)) {
      return ModuleStore.ONLINE;
    }
    return '';
  }

  /** 指定层是否已安装该模块。 */
  hasIn(id: string, layer: string): boolean {
    return layer === ModuleStore.ONLINE ? this.hasOnline(id) : this.hasManual(id);
  }

  readMain(id: string): Uint8Array {
    const layer: string = this.layerOf(id);
    if (layer.length === 0) {
      throw new Error('模块未安装：' + id);
    }
    return this.readBytes(this.dirOf(id, layer) + '/main.js');
  }

  readManifest(id: string): Uint8Array {
    const layer: string = this.layerOf(id);
    if (layer.length === 0) {
      throw new Error('模块未安装：' + id);
    }
    return this.readBytes(this.dirOf(id, layer) + '/manifest.json');
  }

  /** 仅移除手动层；若在线层仍在，模块继续可用。 */
  removeManual(id: string): void {
    this.removeLayer(id, ModuleStore.MANUAL);
  }

  /** 仅移除在线层。 */
  removeOnline(id: string): void {
    this.removeLayer(id, ModuleStore.ONLINE);
  }

  /** 移除最高层（手动优先），用于旧的单层卸载语义。 */
  remove(id: string): void {
    const layer: string = this.layerOf(id);
    if (layer.length === 0) {
      return;
    }
    this.removeLayer(id, layer);
  }

  private removeLayer(id: string, layer: string): void {
    this.prepare();
    const remaining: CustomRecord[] =
      this.recordsOf(layer).filter((record: CustomRecord) => record.id !== id);
    if (layer === ModuleStore.ONLINE) {
      this.onlineCache = remaining;
    } else {
      this.manualCache = remaining;
    }
    this.persist(layer);
    try {
      const dir: string = this.dirOf(id, layer);
      if (fileIo.accessSync(dir)) {
        fileIo.rmdirSync(dir);
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'remove %{public}s dir failed: %{public}s',
        layer, (error as Error).message);
    }
  }

  /** 解包 zip → 校验 manifest/main.js → 写入指定层 → 更新注册表。 */
  async installFromZip(uri: string, layer: string = ModuleStore.MANUAL): Promise<SourceMeta> {
    this.prepare();
    const stamp: number = Date.now();
    const tempDir: string = this.tempRoot() + '/import_' + stamp;
    this.ensureDir(tempDir);
    const zipPath: string = tempDir + '/module.zip';
    this.copyUriToFile(uri, zipPath);
    const extractDir: string = tempDir + '/extract';
    this.ensureDir(extractDir);
    await zlib.decompressFile(zipPath, extractDir);
    let sourceDir: string = extractDir;
    if (!fileIo.accessSync(sourceDir + '/manifest.json')) {
      let found: string = '';
      for (const name of fileIo.listFileSync(extractDir)) {
        if (fileIo.accessSync(extractDir + '/' + name + '/manifest.json')) {
          found = extractDir + '/' + name;
          break;
        }
      }
      if (found.length === 0) {
        throw new Error('压缩包内缺少 manifest.json');
      }
      sourceDir = found;
    }
    const manifestPath: string = sourceDir + '/manifest.json';
    const mainPath: string = sourceDir + '/main.js';
    if (!fileIo.accessSync(mainPath)) {
      throw new Error('压缩包内缺少 main.js');
    }
    const manifestText: string = fileIo.readTextSync(manifestPath);
    const record: CustomRecord = this.parseManifest(manifestText);
    const size: number = fileIo.statSync(mainPath).size;
    this.checkMainSize(size);
    this.storeModule(record, manifestText, this.readBytes(mainPath), layer);
    try {
      fileIo.rmdirSync(tempDir);
    } catch (error) {
    }
    hilog.info(0x0001, TAG, 'installed %{public}s module %{public}s v%{public}s',
      layer, record.id, record.version);
    return this.metaOfRecord(record);
  }

  /** 从在线 zip 地址下载后安装到手动层。 */
  async installFromUrl(url: string, layer: string = ModuleStore.MANUAL): Promise<SourceMeta> {
    const text: string = url.trim();
    if (text.indexOf('https://') !== 0 && text.indexOf('http://') !== 0) {
      throw new Error('请输入 http(s) 开头的 zip 地址');
    }
    const headers: Record<string, string> = {};
    headers['User-Agent'] = 'GuoApp-Harmony/2.0';
    const buffer: ArrayBuffer | undefined = await HttpClient.getBinary(text, headers, 60000);
    if (buffer === undefined || buffer.byteLength === 0) {
      throw new Error('下载 zip 失败');
    }
    this.prepare();
    const path: string = this.tempRoot() + '/url_' + Date.now() + '.zip';
    this.writeBytes(path, new Uint8Array(buffer));
    return this.installFromZip(path, layer);
  }

  /** 直接写入已校验的 manifest 与 main.js（在线仓库安装使用）。 */
  installFiles(manifestText: string, main: Uint8Array, layer: string): SourceMeta {
    this.prepare();
    const record: CustomRecord = this.parseManifest(manifestText);
    this.checkMainSize(main.length);
    this.storeModule(record, manifestText, main, layer);
    hilog.info(0x0001, TAG, 'installed %{public}s module %{public}s v%{public}s',
      layer, record.id, record.version);
    return this.metaOfRecord(record);
  }

  private checkMainSize(size: number): void {
    if (size < 100 || size > 4 * 1024 * 1024) {
      throw new Error('main.js 大小异常');
    }
  }

  private storeModule(record: CustomRecord, manifestText: string, main: Uint8Array,
    layer: string): void {
    const destDir: string = this.dirOf(record.id, layer);
    this.ensureDir(destDir);
    this.writeBytes(destDir + '/main.js', main);
    this.writeText(destDir + '/manifest.json', manifestText);
    const records: CustomRecord[] =
      this.recordsOf(layer).filter((item: CustomRecord) => item.id !== record.id);
    records.push(record);
    if (layer === ModuleStore.ONLINE) {
      this.onlineCache = records;
    } else {
      this.manualCache = records;
    }
    this.persist(layer);
  }

  private parseManifest(manifestText: string): CustomRecord {
    let manifest: Record<string, Object>;
    try {
      manifest = JSON.parse(manifestText) as Record<string, Object>;
    } catch (error) {
      throw new Error('manifest.json 不是合法 JSON');
    }
    const record: CustomRecord = new CustomRecord();
    record.id = this.textOf(manifest, 'id');
    record.name = this.textOf(manifest, 'name');
    record.version = this.textOf(manifest, 'version');
    record.description = this.textOf(manifest, 'description');
    record.adult = manifest['adult'] === true;
    if (!ID_PATTERN.test(record.id)) {
      throw new Error('模块 id 无效（仅支持小写字母、数字、- 和 _）');
    }
    if (record.name.length === 0 || record.name.length > 40) {
      throw new Error('模块名称无效');
    }
    if (record.version.length === 0 || record.version.length > 24) {
      throw new Error('模块版本无效');
    }
    const api: Object | undefined = manifest['api'];
    if (api !== undefined && api !== 1 && api !== 2) {
      throw new Error('模块协议版本不兼容（支持 api=1、2）');
    }
    const runtime: string = this.textOf(manifest, 'runtime');
    if (runtime.length > 0 && runtime !== 'js') {
      throw new Error('暂不支持该模块运行时：' + runtime);
    }
    return record;
  }

  private tempRoot(): string {
    const context = AppContext.context;
    if (context === undefined) {
      throw new Error('应用上下文未就绪');
    }
    return context.cacheDir;
  }

  private textOf(record: Record<string, Object>, key: string): string {
    const value: Object | undefined = record[key];
    return typeof value === 'string' ? (value as string).trim() : '';
  }

  private copyUriToFile(uri: string, destination: string): void {
    const source: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const size: number = fileIo.statSync(source.fd).size;
      const buffer: ArrayBuffer = new ArrayBuffer(size);
      fileIo.readSync(source.fd, buffer);
      this.writeBytes(destination, new Uint8Array(buffer));
    } finally {
      fileIo.closeSync(source);
    }
  }

  private readBytes(path: string): Uint8Array {
    const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const size: number = fileIo.statSync(file.fd).size;
      const buffer: ArrayBuffer = new ArrayBuffer(size);
      fileIo.readSync(file.fd, buffer);
      return new Uint8Array(buffer);
    } finally {
      fileIo.closeSync(file);
    }
  }

  private writeBytes(path: string, bytes: Uint8Array): void {
    const file: fileIo.File = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, bytes.buffer);
    } finally {
      fileIo.closeSync(file);
    }
  }

  private writeText(path: string, text: string): void {
    const file: fileIo.File = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, text);
    } finally {
      fileIo.closeSync(file);
    }
  }
}
