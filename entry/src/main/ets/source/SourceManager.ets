import { util } from '@kit.ArkTS';
import { CategoryTab, Drama, DramaDetail, Episode } from '../model/Models';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import { AppContext, AppStorageKeys, AppStore } from '../store/AppStore';
import { JsSource } from './JsSource';
import { CoverStore } from './CoverStore';
import { HttpClient } from './HttpClient';
import { ModuleRuntime } from './ModuleRuntime';
import { ModuleStore } from './ModuleStore';
import { RemoteModule, RepoInstallResult, Repository } from './Repository';
import { DanmakuPage, PlayMedia, SiteSource, SourceEntry, SourceInfo, SourceMeta, SourcePage } from './SourceTypes';

/**
 * 站源管理：所有站源均由「在线仓库」安装后写入本地模块目录，
 * 应用不随包内置任何站源模块。
 */
export class SourceManager {
  static readonly instance: SourceManager = new SourceManager();

  private instances: Map<string, SiteSource> = new Map<string, SiteSource>();
  private customs: SourceMeta[] = [];
  private remoteList: RemoteModule[] = [];
  private details: Map<string, DramaDetail> = new Map<string, DramaDetail>();
  private catalogCache: Map<string, SourcePage> = new Map<string, SourcePage>();
  private catalogAt: Map<string, number> = new Map<string, number>();
  /** 同一个非推荐页正在请求时复用同一个 Promise，避免重复网络与重复插入。 */
  private catalogPending: Map<string, Promise<SourcePage>> = new Map<string, Promise<SourcePage>>();
  /** 榜单页缓存有效期：期间在同一站源内来回切榜不再请求网络。 */
  private static readonly RANK_TTL: number = 3 * 60 * 1000;
  /** 目录请求串行队列：推荐流游标、榜单页码都依赖顺序，避免并发请求互相覆盖。 */
  private catalogChain: Promise<void> = Promise.resolve();
  private tabs: CategoryTab[] | undefined = undefined;
  private tabsSource: string = '';
  private baseUrls: Map<string, string> = new Map<string, string>();
  private initialized: boolean = false;
  private initPromise: Promise<void> | undefined = undefined;
  activeId: string = '';

  init(): Promise<void> {
    if (this.initialized) {
      return Promise.resolve();
    }
    if (this.initPromise === undefined) {
      this.initPromise = this.doInit();
    }
    return this.initPromise;
  }

  private async doInit(): Promise<void> {
    if (AppContext.context !== undefined) {
      await AppStore.instance.init(AppContext.context);
    }
    if (this.initialized) {
      return;
    }
    ModuleStore.instance.reload();
    this.loadCustoms();
    const settings = AppStore.instance.data.settings;
    if (!settings.sourcesInitialized) {
      // 新安装不预置任何站源，全部由用户在「在线仓库」自行安装。
      settings.installedSources = [];
      settings.enabledSources = [];
      settings.sourceId = '';
      settings.sourcesInitialized = true;
      settings.hongguoSeeded = true;
      AppStore.instance.save();
    }
    if (!Array.isArray(settings.installedSources)) {
      settings.installedSources = [];
    }
    if (!Array.isArray(settings.enabledSources)) {
      settings.enabledSources = [];
    }
    // 旧版本记录里可能包含已撤下的随包站源，只保留本地真实存在的模块。
    const installedBefore: number = settings.installedSources.length + settings.enabledSources.length;
    const sourceBefore: string = settings.sourceId;
    settings.installedSources = settings.installedSources.filter(
      (id: string) => this.metaOf(id) !== undefined);
    settings.enabledSources = settings.enabledSources.filter(
      (id: string) => this.metaOf(id) !== undefined);
    const listsChanged: boolean =
      settings.installedSources.length + settings.enabledSources.length !== installedBefore;
    if (settings.sourceId.length > 0 && this.available(settings.sourceId)) {
      this.activeId = settings.sourceId;
    } else {
      this.activeId = this.firstAvailableId();
      settings.sourceId = this.activeId;
    }
    if (listsChanged || settings.sourceId !== sourceBefore) {
      AppStore.instance.save();
    }
    this.initialized = true;
  }

  /** 已安装且启用的第一个站源，没有则返回空串。 */
  private firstAvailableId(): string {
    const installed: string[] = AppStore.instance.data.settings.installedSources;
    for (const id of installed) {
      if (this.available(id)) {
        return id;
      }
    }
    return '';
  }

  private loadCustoms(): void {
    this.customs = ModuleStore.instance.metas();
  }

  private allMetas(): SourceMeta[] {
    return this.customs;
  }

  private remoteOf(id: string): RemoteModule | undefined {
    return this.remoteList.find((item: RemoteModule) => item.id === id);
  }

  metaOf(id: string): SourceMeta | undefined {
    return this.allMetas().find((meta: SourceMeta) => meta.id === id);
  }

  installed(id: string): boolean {
    return AppStore.instance.data.settings.installedSources.includes(id);
  }

  enabled(id: string): boolean {
    return AppStore.instance.data.settings.enabledSources.includes(id);
  }

  private available(id: string): boolean {
    return this.installed(id) && this.enabled(id) && this.metaOf(id) !== undefined &&
      AppStore.instance.profileAllows(id);
  }

  entries(): SourceEntry[] {
    const result: SourceEntry[] = [];
    for (const meta of this.allMetas()) {
      const entry: SourceEntry = new SourceEntry(meta, this.installed(meta.id), this.enabled(meta.id),
        meta.id === this.activeId);
      const layer: string = ModuleStore.instance.layerOf(meta.id);
      entry.layer = layer;
      entry.hasManual = ModuleStore.instance.hasManual(meta.id);
      entry.hasOnline = ModuleStore.instance.hasOnline(meta.id);
      entry.custom = layer.length > 0;
      const remote: RemoteModule | undefined = this.remoteOf(meta.id);
      if (remote !== undefined && Repository.compareVersion(remote.version, meta.version) > 0) {
        entry.updateAvailable = true;
        entry.remoteVersion = remote.version;
      }
      result.push(entry);
    }
    return result;
  }

  sourcesInfo(): SourceInfo[] {
    return this.entries().filter((entry: SourceEntry) => entry.installed)
      .map((entry: SourceEntry) => new SourceInfo(entry.id, entry.name, entry.version, entry.description));
  }

  active(): SiteSource {
    const source: SiteSource | undefined = this.instanceOf(this.activeId);
    if (source !== undefined) {
      return source;
    }
    throw new Error('还没有安装站源，请到「站源模块 › 在线仓库」安装');
  }

  activeName(): string {
    const meta: SourceMeta | undefined = this.metaOf(this.activeId);
    return meta === undefined ? '未安装站源' : meta.name;
  }

  setActive(id: string): void {
    if (!this.available(id)) {
      return;
    }
    if (this.activeId === id) {
      return;
    }
    this.activeId = id;
    this.tabs = undefined;
    this.tabsSource = '';
    AppStore.instance.updateSettings((settings) => {
      settings.sourceId = id;
    });
    this.bumpSource();
  }

  install(id: string): void {
    const meta: SourceMeta | undefined = this.metaOf(id);
    if (meta === undefined) {
      return;
    }
    const settings = AppStore.instance.data.settings;
    if (!settings.installedSources.includes(id)) {
      settings.installedSources.push(id);
    }
    if (!settings.enabledSources.includes(id)) {
      settings.enabledSources.push(id);
    }
    // 全新安装后第一个装上的站源直接作为当前站源。
    if (!this.available(this.activeId)) {
      this.activeId = id;
      settings.sourceId = id;
    }
    AppStore.instance.save();
    this.bumpSource();
  }

  /** 从本地 zip 安装/升级站源模块（手动层）。 */
  async installCustom(uri: string): Promise<SourceMeta> {
    return this.installCustomFile(uri, false);
  }

  /** 手动层安装：本地文件、在线 zip 或局域网传输共用。 */
  async installCustomFile(path: string, fromLan: boolean = false): Promise<SourceMeta> {
    const meta: SourceMeta = await ModuleStore.instance.installFromZip(path, ModuleStore.MANUAL);
    this.afterInstalled(meta);
    if (fromLan) {
      hilog.info(0x0001, 'guoapp-src', 'lan module installed: %{public}s', meta.id);
    }
    return meta;
  }

  private afterInstalled(meta: SourceMeta): void {
    ModuleRuntime.instance.invalidate(meta.id);
    this.loadCustoms();
    this.instances.delete(meta.id);
    this.install(meta.id);
  }

  /** 手动层：从在线 zip 地址安装。 */
  async installFromUrl(url: string): Promise<SourceMeta> {
    const meta: SourceMeta = await ModuleStore.instance.installFromUrl(url, ModuleStore.MANUAL);
    this.afterInstalled(meta);
    return meta;
  }

  /** 在线仓库安装（online 层）。 */
  async installOnline(id: string): Promise<SourceMeta> {
    const modules: RemoteModule[] = await Repository.instance.modules();
    this.remoteList = modules;
    const remote: RemoteModule | undefined = Repository.instance.remoteOf(modules, id);
    if (remote === undefined) {
      throw new Error('在线仓库中没有该模块');
    }
    const meta: SourceMeta = await Repository.instance.install(remote);
    this.afterInstalled(meta);
    return meta;
  }

  /** 一键安装在线仓库的全部模块。 */
  async installAllOnline(onProgress: (text: string) => void): Promise<RepoInstallResult> {
    const modules: RemoteModule[] = await Repository.instance.modules(true);
    this.remoteList = modules;
    const result: RepoInstallResult = await Repository.instance.installAll(modules, onProgress);
    for (const id of result.installed) {
      ModuleRuntime.instance.invalidate(id);
    }
    this.loadCustoms();
    const settings = AppStore.instance.data.settings;
    for (const id of result.installed) {
      if (!settings.installedSources.includes(id)) {
        settings.installedSources.push(id);
      }
      if (!settings.enabledSources.includes(id)) {
        settings.enabledSources.push(id);
      }
    }
    AppStore.instance.save();
    this.bumpSource();
    return result;
  }

  /** 拉取在线索引并刷新可更新标记，返回已安装模块中的可更新数量。 */
  async checkUpdates(force: boolean = true): Promise<number> {
    const modules: RemoteModule[] = await Repository.instance.modules(force);
    this.remoteList = modules;
    let count: number = 0;
    for (const meta of this.allMetas()) {
      if (!this.installed(meta.id)) {
        continue;
      }
      const remote: RemoteModule | undefined = this.remoteOf(meta.id);
      if (remote !== undefined && Repository.compareVersion(remote.version, meta.version) > 0) {
        count++;
      }
    }
    this.bumpSource();
    return count;
  }

  remoteModules(): RemoteModule[] {
    return this.remoteList;
  }

  /**
   * 卸载：只移除当前最高层。
   * 手动覆盖在线时回退到在线层并保持安装。
   */
  uninstall(id: string): void {
    const layer: string = ModuleStore.instance.layerOf(id);
    const settings = AppStore.instance.data.settings;
    if (layer === ModuleStore.MANUAL) {
      ModuleStore.instance.removeManual(id);
    } else if (layer === ModuleStore.ONLINE) {
      ModuleStore.instance.removeOnline(id);
    }
    ModuleRuntime.instance.invalidate(id);
    this.loadCustoms();
    this.instances.delete(id);
    // 在线层卸载后从已安装移除，确保在线仓库状态回到「未安装」，可直接重装；
    // 手动层卸载则回退到在线层并保留（版本回退场景）。
    let remains: boolean = false;
    if (layer === ModuleStore.MANUAL) {
      remains = ModuleStore.instance.has(id);
    }
    if (!remains) {
      settings.installedSources = settings.installedSources.filter((item: string) => item !== id);
      settings.enabledSources = settings.enabledSources.filter((item: string) => item !== id);
    }
    if (this.activeId === id && !this.available(id)) {
      this.activeId = this.firstAvailableId();
      settings.sourceId = this.activeId;
      this.tabs = undefined;
      this.tabsSource = '';
    }
    AppStore.instance.save();
    this.bumpSource();
  }

  setEnabled(id: string, enabled: boolean): void {
    const settings = AppStore.instance.data.settings;
    if (enabled) {
      if (!settings.installedSources.includes(id)) {
        settings.installedSources.push(id);
      }
      if (!settings.enabledSources.includes(id)) {
        settings.enabledSources.push(id);
      }
    } else {
      settings.enabledSources = settings.enabledSources.filter((item: string) => item !== id);
      if (this.activeId === id) {
        this.activeId = this.firstAvailableId();
        settings.sourceId = this.activeId;
        this.tabs = undefined;
        this.tabsSource = '';
      }
    }
    AppStore.instance.save();
    this.bumpSource();
  }

  private bumpSource(): void {
    this.catalogCache.clear();
    this.catalogAt.clear();
    this.catalogPending.clear();
    this.tabs = undefined;
    this.tabsSource = '';
    const current: number = AppStorage.get<number>(AppStorageKeys.SOURCE_REVISION) ?? 0;
    AppStorage.setOrCreate(AppStorageKeys.SOURCE_REVISION, current + 1);
  }

  private instanceOf(id: string): SiteSource | undefined {
    const cached: SiteSource | undefined = this.instances.get(id);
    if (cached !== undefined) {
      return cached;
    }
    const meta: SourceMeta | undefined = this.metaOf(id);
    if (meta === undefined || !this.available(id)) {
      return undefined;
    }
    const source: SiteSource = new JsSource(meta);
    this.instances.set(id, source);
    return source;
  }

  private sourceFor(dramaId: string): SiteSource {
    const index: number = dramaId.indexOf(':');
    if (index > 0) {
      const source: SiteSource | undefined = this.instanceOf(dramaId.substring(0, index));
      if (source !== undefined) {
        return source;
      }
    }
    return this.active();
  }

  async warmUp(): Promise<void> {
    await this.active().warmUp();
  }

  async categories(force: boolean = false): Promise<CategoryTab[]> {
    const id: string = this.activeId;
    if (!force && this.tabs !== undefined && this.tabsSource === id) {
      return this.tabs;
    }
    const tabs: CategoryTab[] = await this.active().categories();
    this.tabs = tabs;
    this.tabsSource = id;
    return tabs;
  }

  async catalog(category: string, page: number, force: boolean = false): Promise<SourcePage> {
    // 推荐流带游标，不能复用旧结果；榜单按页返回排名，做短时缓存方便来回切换。
    const recommend: boolean = category === 'app:recommend';
    const rank: boolean = category.indexOf('app:rank:') === 0;
    const key: string = this.activeId + '|' + category + '|' + page;
    if (!force && !recommend) {
      const cached: SourcePage | undefined = this.catalogCache.get(key);
      if (cached !== undefined) {
        const fresh: boolean = !rank ||
          Date.now() - (this.catalogAt.get(key) ?? 0) <= SourceManager.RANK_TTL;
        if (fresh) {
          this.register(cached.items);
          return cached;
        }
        this.catalogCache.delete(key);
        this.catalogAt.delete(key);
      }
    }
    const source: SiteSource = this.active();
    if (!recommend && !force) {
      const pending: Promise<SourcePage> | undefined = this.catalogPending.get(key);
      if (pending !== undefined) {
        return await pending;
      }
    }
    const task: Promise<SourcePage> = this.catalogChain.then(
      () => source.catalog(category, page, force),
      () => source.catalog(category, page, force));
    this.catalogChain = task.then(() => {
    }, () => {
    });
    if (!recommend && !force) {
      this.catalogPending.set(key, task);
    }
    try {
      const result: SourcePage = await task;
      if (!recommend) {
        this.catalogCache.set(key, result);
        this.catalogAt.set(key, Date.now());
      }
      this.register(result.items);
      return result;
    } finally {
      if (!recommend && !force) {
        this.catalogPending.delete(key);
      }
    }
  }

  async search(query: string, page: number): Promise<SourcePage> {
    const result: SourcePage = await this.active().search(query, page);
    this.register(result.items);
    return result;
  }

  async detail(dramaId: string): Promise<DramaDetail> {
    const cached: DramaDetail | undefined = this.details.get(dramaId);
    if (cached !== undefined) {
      return cached;
    }
    const detail: DramaDetail = await this.sourceFor(dramaId).detail(dramaId);
    this.details.set(dramaId, detail);
    this.register([detail.drama]);
    return detail;
  }

  /** 按集号解析真实播放地址；episodeNumber 从 1 开始。 */
  async resolvePlay(dramaId: string, episodeNumber: number, quality: string = '',
    onProgress?: (received: number, total: number) => void): Promise<PlayMedia> {
    const detail: DramaDetail = await this.detail(dramaId);
    const episode: Episode | undefined =
      detail.episodes.find((item: Episode) => item.number === episodeNumber);
    if (episode === undefined) {
      throw new Error('没有找到第 ' + episodeNumber + ' 集');
    }
    if (episode.id.length === 0) {
      throw new Error('该集缺少播放标识');
    }
    return this.sourceFor(dramaId).resolvePlay(dramaId, episode.id, quality, onProgress);
  }

  /** 按当前剧集的时间窗检索真实弹幕；站源不支持时返回 null。 */
  async danmaku(dramaId: string, series: string, video: string, startMs: number,
    durationMs: number): Promise<DanmakuPage | null> {
    const source: SiteSource = this.sourceFor(dramaId);
    if (source.danmaku === undefined) {
      return null;
    }
    return source.danmaku(series, video, startMs, durationMs);
  }

  /** 根据请求 URL 反查站源，供按站源代理使用。 */
  sourceIdForUrl(requestUrl: string): string {
    let best: string = '';
    let bestLength: number = 0;
    this.baseUrls.forEach((base: string, id: string) => {
      if (base.length > bestLength && requestUrl.indexOf(base) === 0) {
        best = id;
        bestLength = base.length;
      }
    });
    return best;
  }

  /** 站源主页根地址，用于封面等资源的 Referer。 */
  baseUrlOf(id: string): string {
    const known: string | undefined = this.baseUrls.get(id);
    if (known !== undefined) {
      return known;
    }
    let text: string = '';
    try {
      if (ModuleStore.instance.has(id)) {
        text = util.TextDecoder.create('utf-8').decodeToString(ModuleStore.instance.readManifest(id));
      }
    } catch (error) {
      text = '';
    }
    let base: string = '';
    if (text.length > 0) {
      try {
        const parsed: Record<string, string> = JSON.parse(text) as Record<string, string>;
        base = parsed['baseUrl'] === undefined ? '' : String(parsed['baseUrl']);
      } catch (error) {
        base = '';
      }
    }
    if (base.length > 0 && base.indexOf('://') < 0) {
      base = 'https://' + base;
    }
    this.baseUrls.set(id, base);
    HttpClient.registerSourceBase(id, base);
    return base;
  }

  /** 封面请求 Referer：优先站源主页，回退到图片域名。 */
  coverReferer(drama: Drama): string {
    const base: string = this.baseUrlOf(drama.source);
    if (base.length === 0) {
      const mark: number = drama.cover.indexOf('://');
      if (mark < 0) {
        return '';
      }
      const slash: number = drama.cover.indexOf('/', mark + 3);
      return slash > 0 ? drama.cover.substring(0, slash + 1) : drama.cover + '/';
    }
    return base.endsWith('/') ? base : base + '/';
  }

  drama(id: string): Drama | undefined {
    return AppStore.instance.drama(id);
  }

  private register(items: Drama[]): void {
    if (items.length > 0) {
      AppStore.instance.upsertDramas(items);
    }
  }

  /** 逐个站源自检：分类 → 目录 → 详情 → 取流，结果写入 hilog 并回调进度。 */
  async diagnose(onProgress: (text: string) => void): Promise<string[]> {
    const lines: string[] = [];
    const metas: SourceMeta[] = this.allMetas();
    for (const meta of metas) {
      const line: string = await this.diagnoseOne(meta);
      lines.push(line);
      hilog.info(0x0001, 'guoapp-diag', '%{public}s', line);
      onProgress('自检 ' + lines.length + '/' + metas.length + ' · ' + line);
    }
    return lines;
  }

  private async diagnoseOne(meta: SourceMeta): Promise<string> {
    try {
      const source: SiteSource = new JsSource(meta);
      const tabs: CategoryTab[] = await source.categories();
      if (tabs.length === 0) {
        return meta.name + '：分类为空';
      }
      let page: SourcePage = await source.catalog(tabs[0].id, 1, true);
      if (page.items.length === 0 && tabs.length > 1) {
        page = await source.catalog(tabs[1].id, 1, true);
      }
      if (page.items.length === 0) {
        return meta.name + '：目录为空（分类 ' + tabs.length + ' 个）';
      }
      const drama: Drama = page.items[0];
      const detail: DramaDetail = await source.detail(drama.id);
      if (detail.episodes.length === 0) {
        return meta.name + '：详情无分集';
      }
      const coverText: string = await this.diagnoseCover(drama.cover.length > 0 ? drama : detail.drama);
      let mediaText: string = '';
      try {
        const media: PlayMedia = await source.resolvePlay(drama.id, detail.episodes[0].id, '');
        mediaText = ' / 流 ' + this.hostOf(media.url);
      } catch (error) {
        mediaText = ' / 流失败 ' + (error as Error).message;
      }
      return meta.name + '：OK 分类' + tabs.length + ' / 目录' + page.items.length +
        ' / 集' + detail.episodes.length + ' / ' + coverText + mediaText;
    } catch (error) {
      return meta.name + '：失败 ' + (error as Error).message;
    }
  }

  private async diagnoseCover(drama: Drama): Promise<string> {
    if (drama.cover.length === 0) {
      return '封面无地址';
    }
    const referer: string = this.coverReferer(drama);
    const pixel: image.PixelMap | undefined = await CoverStore.instance.load(drama.cover, referer);
    if (pixel === undefined) {
      return '封面失败';
    }
    try {
      const info: image.ImageInfo = pixel.getImageInfoSync();
      return '封面OK ' + info.size.width + 'x' + info.size.height;
    } catch (error) {
      return '封面OK';
    }
  }

  private hostOf(url: string): string {
    const index: number = url.indexOf('://');
    if (index < 0) {
      return url;
    }
    const rest: string = url.substring(index + 3);
    const slash: number = rest.indexOf('/');
    return slash < 0 ? rest : rest.substring(0, slash);
  }
}
