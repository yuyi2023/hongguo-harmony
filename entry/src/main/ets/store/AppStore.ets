import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppData, BackupEnvelope, Drama, FollowEntry, ProfileLibrary, Settings,
  SourceProxySetting, UserProfile, WatchEntry } from '../model/Models';
import { FeedTasteStore } from '../source/FeedTasteStore';

/** 原项目 zhenguojian 备份中的剧集字段。 */
interface RawDrama {
  id?: string;
  source?: string;
  sourceId?: string;
  title?: string;
  description?: string;
  cover?: string;
  episodes?: number;
  category?: string;
  vip?: boolean;
  views?: string;
  score?: string;
  tags?: string[];
  releaseStatus?: string;
  badge?: string;
}

interface RawWatchEntry {
  drama?: RawDrama;
  episode?: number;
  position?: number;
  duration?: number;
  updatedAt?: string;
}

interface RawFollowState {
  knownEpisodes?: number;
  readEpisodes?: number;
}

interface RawLibrary {
  history?: RawWatchEntry[];
  favorites?: RawDrama[];
  followStates?: Record<string, RawFollowState>;
  source?: string;
  playback?: Object;
  downloadPreferences?: Object;
  recentSearches?: string[];
}

interface OriginalBackup {
  schema?: number;
  app?: string;
  profiles?: UserProfile[];
  libraries?: Record<string, RawLibrary>;
  displayMode?: string;
  themeMode?: string;
  themeColor?: string;
  pureBlack?: boolean;
  followSystemColor?: boolean;
  blurCoversButton?: boolean;
  blurCoversLaunch?: string;
  blurAllCovers?: boolean;
  forceLogin?: boolean;
  historyTab?: boolean;
  sourceSwitches?: Record<string, boolean>;
  sourceOrder?: string[];
  modules?: string[];
}

export class AppStorageKeys {
  static readonly ROUTE: string = 'route';
  static readonly DETAIL_ID: string = 'detailId';
  /** 列表卡片直接起播：值为 dramaId，由 Index 消费后清空。 */
  static readonly PLAY_NOW: string = 'playNow';
  /** 需要显示锁屏登录层。 */
  static readonly LOGIN_REQUIRED: string = 'loginRequired';
  static readonly PLAYER_SESSION: string = 'playerSession';
  static readonly PLAYER_VISIBLE: string = 'playerVisible';
  static readonly PLAYER_REVISION: string = 'playerRevision';
  static readonly PIP_ACTIVE: string = 'pipActive';
  static readonly MINI_VISIBLE: string = 'miniVisible';
  static readonly DATA_REVISION: string = 'dataRevision';
  static readonly SYSTEM_DARK: string = 'systemDark';
  static readonly IS_WIDE: string = 'isWide';
  static readonly SHELL_TAB: string = 'shellTab';
  /** 发现短视频流当前页索引：跨组件广播，保证切页时旧视频暂停、下一条预加载。 */
  static readonly FEED_ACTIVE_INDEX: string = 'feedActiveIndex';
  static readonly TOAST: string = 'toastMessage';
  static readonly SOURCE_REVISION: string = 'sourceRevision';
  static readonly DOWNLOAD_REVISION: string = 'downloadRevision';
  /** 主题版本号：主题相关设置变化时递增，驱动页面重建以刷新全局配色。 */
  static readonly THEME_REVISION: string = 'themeRevision';
  /** 封面模糊会话开关：眼睛按钮切换，不持久化。 */
  static readonly COVER_BLUR_ON: string = 'coverBlurOn';
  /** 本次会话是否手动按过眼睛；手动后不再受「仅限制级」筛选。 */
  static readonly COVER_BLUR_MANUAL: string = 'coverBlurManual';
  /** 头像裁剪层：提升到 Index 全屏渲染，避免被底部导航栏遮挡。 */
  static readonly CROP_OPEN: string = 'cropOpen';
  static readonly CROP_URI: string = 'cropUri';
  /** 页面内的底部面板/站源面板打开时置 true，壳层据此下沉悬浮底栏。 */
  static readonly OVERLAY_OPEN: string = 'overlayOpen';
  /** 悬浮底栏占用的总高度（底栏 + 离底 + 安全区 + 余量），页面用它在列表底部留白。 */
  static readonly SHELL_BAR_SPACE: string = 'shellBarSpace';
  /** 全面屏布局下状态栏高度，壳层与二级页面据此做顶部避让。 */
  static readonly SHELL_TOP_INSET: string = 'shellTopInset';
}

/**
 * 全局上下文：保存 UIAbility / windowStage，供播放器与画中画使用。
 */
export class AppContext {
  static context: common.UIAbilityContext | undefined = undefined;
  static windowStage: window.WindowStage | undefined = undefined;
  static mainWindow: window.Window | undefined = undefined;
  static systemDark: boolean = false;
  static pendingDramaId: string = '';
  static pendingEpisode: number = 1;
}

export class Nav {
  /** 二级页面返回栈：记录进入当前路由前的页面，保证逐级返回。 */
  private static stack: string[] = [];

  static go(route: string): void {
    const current: string = AppStorage.get<string>(AppStorageKeys.ROUTE) ?? 'shell';
    if (current === route) {
      return;
    }
    const known: number = Nav.stack.indexOf(route);
    if (known >= 0) {
      // 目标页已在栈中，说明是在点“返回上级”，截断到该位置避免重复入栈。
      Nav.stack = Nav.stack.slice(0, known);
    } else if (route === 'shell' || current === 'shell') {
      Nav.stack = [];
    } else {
      Nav.stack.push(current);
    }
    AppStorage.setOrCreate(AppStorageKeys.ROUTE, route);
  }

  /** 返回上一级；没有历史时回主页。 */
  static back(): void {
    const target: string = Nav.stack.length > 0 ? Nav.stack[Nav.stack.length - 1] : 'shell';
    Nav.stack = Nav.stack.slice(0, Math.max(0, Nav.stack.length - 1));
    if (target === 'shell') {
      Nav.stack = [];
    }
    AppStorage.setOrCreate(AppStorageKeys.ROUTE, target);
  }

  /** 统一剧集卡片入口：直接播放时留在列表并拉起播放器，否则进入详情。 */
  static openDrama(dramaId: string): void {
    if (AppStore.instance.data.settings.directPlay) {
      AppStorage.setOrCreate(AppStorageKeys.PLAY_NOW, dramaId);
      return;
    }
    Nav.openDetail(dramaId);
  }

  static openDetail(dramaId: string): void {
    AppStorage.setOrCreate(AppStorageKeys.DETAIL_ID, dramaId);
    Nav.go('detail');
  }

  static home(): void {
    Nav.go('shell');
  }
}

@Observed
export class AppStore {
  static readonly instance: AppStore = new AppStore();

  /** 屏蔽词归一化：去空白、去重、单个最多 40 字、最多 60 个。 */
  private static normalizeWords(value: string[] | undefined): string[] {
    const result: string[] = [];
    const keys: Set<string> = new Set<string>();
    if (!Array.isArray(value)) {
      return result;
    }
    for (const item of value) {
      if (typeof item !== 'string') {
        continue;
      }
      const word: string = item.trim();
      if (word.length === 0 || word.length > 40) {
        continue;
      }
      const key: string = word.toLowerCase();
      if (keys.has(key)) {
        continue;
      }
      keys.add(key);
      result.push(word);
      if (result.length >= 60) {
        break;
      }
    }
    return result;
  }

  data: AppData = new AppData();
  /** 已加载过的剧集资料（内存），供追剧/记录/详情复用。 */
  library: Drama[] = [];
  revision: number = 0;
  initialized: boolean = false;
  private initPromise: Promise<void> | undefined = undefined;
  private prefs: preferences.Preferences | undefined = undefined;
  private static readonly STORE_NAME: string = 'guoapp_store';
  private static readonly DATA_KEY: string = 'snapshot_v1';

  static get(): AppStore {
    return AppStore.instance;
  }

  init(context: common.UIAbilityContext): Promise<void> {
    if (this.initialized) {
      return Promise.resolve();
    }
    if (this.initPromise !== undefined) {
      return this.initPromise;
    }
    this.initPromise = this.doInit(context);
    return this.initPromise;
  }

  private async doInit(context: common.UIAbilityContext): Promise<void> {
    try {
      const options: preferences.Options = { name: AppStore.STORE_NAME };
      this.prefs = await preferences.getPreferences(context, options);
      const raw: string = this.prefs.getSync(AppStore.DATA_KEY, '') as string;
      if (raw.length > 0) {
        this.restore(raw);
      }
    } catch (error) {
      hilog.error(0x0001, 'guoapp', 'load store failed: %{public}s', JSON.stringify(error));
    }
    AppStorage.setOrCreate(AppStorageKeys.SYSTEM_DARK, AppContext.systemDark);
    AppStorage.setOrCreate(AppStorageKeys.ROUTE, 'shell');
    AppStorage.setOrCreate(AppStorageKeys.DATA_REVISION, 1);
    AppStorage.setOrCreate(AppStorageKeys.THEME_REVISION, 1);
    AppStorage.setOrCreate(AppStorageKeys.PIP_ACTIVE, false);
    AppStorage.setOrCreate(AppStorageKeys.MINI_VISIBLE, false);
    AppStorage.setOrCreate(AppStorageKeys.PLAYER_VISIBLE, false);
    await FeedTasteStore.instance.init(context, this.data.settings.sourceId);
    this.initialized = true;
  }

  private restore(raw: string): void {
    const parsed: AppData = JSON.parse(raw) as AppData;
    if (parsed === null || parsed === undefined) {
      return;
    }
    const legacyHistory: WatchEntry[] = this.readHistory(parsed.history ?? []);
    const legacyFollows: FollowEntry[] = this.readFollows(parsed.follows ?? []);
    const legacySearches: string[] = (parsed.searches ?? []).slice(0, 10);
    this.data.settings = this.readSettings(parsed.settings);
    this.data.profiles = this.readProfiles(parsed);
    this.data.dramaCache = this.readDramaCache(parsed.dramaCache);
    this.data.libraries = this.readLibraries(parsed, legacyHistory, legacyFollows, legacySearches);
    let current: string = parsed.currentProfileId ?? 'default';
    if (this.profileById(current) === undefined) {
      current = 'default';
    }
    this.data.currentProfileId = current;
    this.data.user = this.profileById(current) as UserProfile;
    const library: ProfileLibrary = this.libraryFor(current);
    this.data.history = library.history.slice();
    this.data.follows = library.follows.slice();
    this.data.searches = library.searches.slice(0, 10);
  }

  private readHistory(rows: WatchEntry[]): WatchEntry[] {
    const result: WatchEntry[] = [];
    rows.forEach((item: WatchEntry) => {
      result.push(new WatchEntry(item.dramaId, item.episode,
        item.positionMs, item.durationMs, item.updatedAt));
    });
    return result;
  }

  private readFollows(rows: FollowEntry[]): FollowEntry[] {
    const result: FollowEntry[] = [];
    rows.forEach((item: FollowEntry) => {
      result.push(new FollowEntry(item.dramaId, item.addedAt,
        item.lastEpisode, item.updateEpisodes));
    });
    return result;
  }

  private readDramaCache(raw: Record<string, Drama> | undefined): Record<string, Drama> {
    const result: Record<string, Drama> = {};
    if (raw === null || raw === undefined) {
      return result;
    }
    for (const key of Object.keys(raw)) {
      const drama: Drama | undefined = this.copyDrama(raw[key]);
      if (drama !== undefined) {
        result[drama.id] = drama;
      }
    }
    return result;
  }

  private copyDrama(row: Drama): Drama | undefined {
    if (row === null || row === undefined || typeof row.id !== 'string' || row.id.length === 0) {
      return undefined;
    }
    return new Drama(row.id, row.title ?? '', row.subtitle ?? '', row.description ?? '',
      row.category ?? '', Array.isArray(row.tags) ? row.tags.slice() : [],
      typeof row.episodes === 'number' ? row.episodes : 0,
      row.views ?? '', row.score ?? '', row.releaseStatus ?? '', row.badge ?? '',
      row.vip === true, Array.isArray(row.colors) ? row.colors.slice() : [],
      row.source ?? '', row.sourceId ?? '', row.cover ?? '');
  }

  private cacheDramas(items: Drama[]): void {
    for (const item of items) {
      this.data.dramaCache[item.id] = item;
    }
    const keys: string[] = Object.keys(this.data.dramaCache);
    if (keys.length <= 400) {
      return;
    }
    const next: Record<string, Drama> = {};
    for (const key of keys.slice(keys.length - 400)) {
      next[key] = this.data.dramaCache[key];
    }
    this.data.dramaCache = next;
  }

  private readProfiles(parsed: AppData): UserProfile[] {
    const result: UserProfile[] = [];
    const rows: UserProfile[] = Array.isArray(parsed.profiles) ? parsed.profiles : [];
    rows.forEach((item: UserProfile) => {
      if (item === null || item === undefined || typeof item.id !== 'string' ||
        item.id.length === 0) {
        return;
      }
      result.push(new UserProfile(item.id, item.name ?? '用户', item.admin === true,
        Array.isArray(item.sources) ? item.sources.slice() : [],
        item.download !== false, item.browse !== false,
        typeof item.salt === 'string' ? item.salt : '',
        typeof item.pinHash === 'string' ? item.pinHash : '',
        typeof item.avatarPath === 'string' ? item.avatarPath : ''));
    });
    // 兼容升级前只有单个 user 的旧快照。
    if (result.length === 0) {
      const name: string = parsed.user !== undefined && parsed.user !== null ?
        (parsed.user.name ?? '管理员') : '管理员';
      result.push(new UserProfile('default', name, true));
    }
    // 管理员固定使用 default id，缺失时补一个，避免旧/损坏数据导致无法管理。
    if (result.find((item: UserProfile) => item.id === 'default') === undefined) {
      result.unshift(new UserProfile('default', '管理员', true));
    }
    return result;
  }

  private readLibraries(parsed: AppData, legacyHistory: WatchEntry[],
    legacyFollows: FollowEntry[], legacySearches: string[]): Record<string, ProfileLibrary> {
    const result: Record<string, ProfileLibrary> = {};
    const raw: Record<string, ProfileLibrary> =
      parsed.libraries !== undefined && parsed.libraries !== null ? parsed.libraries : {};
    for (const profile of this.data.profiles) {
      const source: ProfileLibrary | undefined = raw[profile.id];
      if (source !== undefined && source !== null) {
        const library: ProfileLibrary = new ProfileLibrary();
        library.history = this.readHistory(source.history ?? []);
        library.follows = this.readFollows(source.follows ?? []);
        library.searches = Array.isArray(source.searches) ? source.searches.slice() : [];
        library.favorites = Array.isArray(source.favorites) ? source.favorites.slice() : [];
        library.followStatesRaw = typeof source.followStatesRaw === 'string' ?
          source.followStatesRaw : '';
        library.source = typeof source.source === 'string' ? source.source : '';
        library.playbackRaw = typeof source.playbackRaw === 'string' ? source.playbackRaw : '';
        library.downloadPreferencesRaw = typeof source.downloadPreferencesRaw === 'string' ?
          source.downloadPreferencesRaw : '';
        library.raw = typeof source.raw === 'string' ? source.raw : '';
        result[profile.id] = library;
      } else {
        const library: ProfileLibrary = new ProfileLibrary();
        if (profile.id === (parsed.currentProfileId ?? 'default')) {
          library.history = legacyHistory;
          library.follows = legacyFollows;
          library.searches = legacySearches;
        }
        result[profile.id] = library;
      }
    }
    return result;
  }

  private readSettings(settings: Settings | undefined): Settings {
    const source: Settings = settings ?? new Settings();
    const result: Settings = new Settings();
    result.themeMode = source.themeMode === 'light' || source.themeMode === 'dark' ?
      source.themeMode : 'system';
    result.themeColor = source.themeColor ?? 'orange';
    result.autoPip = source.autoPip !== false;
    result.autoNext = source.autoNext !== false;
    result.danmaku = source.danmaku !== false;
    result.danmakuSpeed = source.danmakuSpeed ?? 1;
    result.danmakuLines = source.danmakuLines ?? 4;
    const limit: number = Number(source.danmakuLimit ?? 20);
    result.danmakuLimit = Number.isFinite(limit) ?
      Math.max(5, Math.min(60, Math.round(limit))) : 20;
    result.danmakuFontSize = source.danmakuFontSize ?? 14;
    result.danmakuColor = source.danmakuColor ?? '#FFFFFF';
    const opacity: number = Number(source.danmakuOpacity ?? 1);
    result.danmakuOpacity = Number.isFinite(opacity) ?
      Math.max(0.1, Math.min(1, opacity)) : 1;
    const stroke: number = Number(source.danmakuStroke ?? 0);
    result.danmakuStroke = Number.isFinite(stroke) ?
      Math.max(0, Math.min(6, stroke)) : 0;
    const shadow: number = Number(source.danmakuShadow ?? 3);
    result.danmakuShadow = Number.isFinite(shadow) ?
      Math.max(0, Math.min(12, shadow)) : 3;
    result.danmakuWords = AppStore.normalizeWords(source.danmakuWords);
    const merge: number = Number(source.danmakuMerge ?? 10);
    result.danmakuMerge = merge === 0 || merge === 20 || merge === 30 ? merge : 10;
    result.pureBlack = source.pureBlack === true;
    result.blurCovers = source.blurCovers === true;
    // 旧版只有 blurCovers 时按它迁移，避免升级后突然全模糊或丢开关。
    const hasNewBlur: boolean = source.blurCoversButton !== undefined;
    result.blurCoversButton = hasNewBlur ? source.blurCoversButton !== false :
      source.blurCovers === true;
    result.blurCoversLaunch = source.blurCoversLaunch === 'off' ||
      source.blurCoversLaunch === 'adult' || source.blurCoversLaunch === 'all' ?
      source.blurCoversLaunch : (result.blurCoversButton ? 'all' : 'off');
    result.blurAllCovers = source.blurAllCovers !== undefined ?
      source.blurAllCovers !== false : true;
    result.historyTab = source.historyTab !== false;
    result.displayMode = source.displayMode === 'television' ||
      source.displayMode === 'phone' || source.displayMode === 'pad' ||
      source.displayMode === 'window' ? source.displayMode : 'auto';
    result.followSystemColor = source.followSystemColor !== false;
    const speed: number = Number(source.defaultSpeed ?? 1);
    result.defaultSpeed = Number.isFinite(speed) ? speed : 1;
    const boost: number = Number(source.boostSpeed ?? 2);
    result.boostSpeed = Number.isFinite(boost) ? boost : 2;
    result.defaultPlayQuality = source.defaultPlayQuality ?? '';
    result.defaultDownloadQuality = source.defaultDownloadQuality ?? '';
    result.decoderMode = source.decoderMode === 'hardware' ||
      source.decoderMode === 'software' ? source.decoderMode : 'optimized';
    result.preopen = source.preopen !== false;
    result.directPlay = source.directPlay === true;
    result.backgroundPlayback = source.backgroundPlayback === true;
    result.handAware = source.handAware !== false;
    const sleep: number = Number(source.sleepTimerMinutes ?? 30);
    result.sleepTimerMinutes = Number.isFinite(sleep) ?
      Math.max(1, Math.min(720, Math.round(sleep))) : 30;
    result.downloadIncludeVip = source.downloadIncludeVip === true;
    result.downloadDanmaku = source.downloadDanmaku !== false;
    result.downloadBySource = source.downloadBySource === true;
    result.downloadDirectory = source.downloadDirectory ?? '';
    const concurrency: number = Number(source.downloadConcurrency ?? 3);
    result.downloadConcurrency = Number.isFinite(concurrency) ?
      Math.max(1, Math.min(8, Math.round(concurrency))) : 3;
    const legacyProxy: string = source.proxyUrl ?? '';
    result.proxyMode = source.proxyMode === 'direct' || source.proxyMode === 'manual' ?
      source.proxyMode : (legacyProxy.length > 0 ? 'manual' : 'auto');
    result.proxyUrl = legacyProxy;
    result.sourceProxies = {};
    if (source.sourceProxies !== undefined && source.sourceProxies !== null) {
      for (const key of Object.keys(source.sourceProxies)) {
        const item: SourceProxySetting = source.sourceProxies[key];
        if (item === undefined || item === null) {
          continue;
        }
        const mode: string = item.mode === 'auto' || item.mode === 'direct' ||
          item.mode === 'manual' ? item.mode : 'follow';
        result.sourceProxies[key] = new SourceProxySetting(mode, item.url ?? '');
      }
    }
    result.downloadWifiOnly = source.downloadWifiOnly !== false;
    result.playbackCacheLimitGb = typeof source.playbackCacheLimitGb === 'number' ?
      source.playbackCacheLimitGb : 3;
    result.forceLogin = source.forceLogin === true;
    result.webdavUrl = source.webdavUrl ?? '';
    result.webdavUser = source.webdavUser ?? '';
    result.webdavPassword = source.webdavPassword ?? '';
    result.autoBackup = source.autoBackup === true;
    result.sourceId = source.sourceId ?? 'jinguoduanju';
    result.installedSources = Array.isArray(source.installedSources) ?
      source.installedSources.slice() : [];
    result.enabledSources = Array.isArray(source.enabledSources) ?
      source.enabledSources.slice() : [];
    result.sourcesInitialized = source.sourcesInitialized === true;
    result.hongguoSeeded = source.hongguoSeeded === true;
    return result;
  }

  /** 把当前用户镜像写回其 library，所有保存/切换前都必须先调用。 */
  private syncCurrentLibrary(): void {
    const library: ProfileLibrary = this.libraryFor(this.data.currentProfileId);
    library.history = this.data.history.slice();
    library.follows = this.data.follows.slice();
    library.searches = this.data.searches.slice();
    this.data.libraries[this.data.currentProfileId] = library;
    this.data.user = this.currentProfile();
  }

  /** 原项目档案 JSON 里的剧集对象；字段按原项目 Drama.toJson 输出。 */
  private dramaToBackup(drama: Drama): Record<string, Object> {
    const row: Record<string, Object> = {
      'metadataSchema': 1,
      'id': drama.id,
      'source': drama.source.length > 0 ? drama.source : drama.sourceId,
      'sourceId': drama.sourceId.length > 0 ? drama.sourceId : drama.source,
      'title': drama.title,
      'description': drama.description,
      'cover': drama.cover,
      'episodes': drama.episodes,
      'category': drama.category,
      'vip': drama.vip,
      'heat': '',
      'views': drama.views,
      'onlineDate': '',
      'score': drama.score,
      'tags': drama.tags,
      'releaseStatus': drama.releaseStatus,
      'badge': drama.badge
    };
    return row;
  }

  /** 历史/追剧缓存缺失时，用 id 兜底构造一个可被原项目解析的 Drama。 */
  private backupDramaFor(id: string, library: ProfileLibrary): Drama {
    const cached: Drama | undefined = this.drama(id);
    if (cached !== undefined) {
      return cached;
    }
    const favorite: Drama | undefined = library.favorites.find((item: Drama) => item.id === id);
    if (favorite !== undefined) {
      return favorite;
    }
    const colon: number = id.indexOf(':');
    const source: string = colon > 0 ? id.substring(0, colon) : '';
    return new Drama(id, id, '', '', '', [], 0, '', '', '', '', false,
      ['#FF664F', '#8E2D5B'], source, source, '');
  }

  private watchToBackup(entry: WatchEntry, library: ProfileLibrary): Record<string, Object> {
    const row: Record<string, Object> = {
      'drama': this.dramaToBackup(this.backupDramaFor(entry.dramaId, library)),
      'episode': entry.episode,
      'position': entry.positionMs / 1000,
      'duration': entry.durationMs / 1000,
      'updatedAt': new Date(entry.updatedAt).toISOString()
    };
    return row;
  }

  private profileToBackup(profile: UserProfile): Record<string, Object> {
    const row: Record<string, Object> = {
      'id': profile.id,
      'name': profile.name,
      'admin': profile.admin,
      'sources': profile.sources,
      'download': profile.download,
      'browse': profile.browse,
      'salt': profile.salt,
      'pinHash': profile.pinHash
    };
    return row;
  }

  private parseObject(raw: string): Object {
    if (raw.length === 0) {
      return new Object();
    }
    try {
      return JSON.parse(raw) as Object;
    } catch (error) {
      return new Object();
    }
  }

  /** 生成原项目 `zhenguojian` 兼容备份，换机/与原项目互相恢复不丢数据。 */
  exportBackup(): string {
    this.syncCurrentLibrary();
    const settings: Settings = this.data.settings;
    const libraries: Record<string, Object> = {};
    for (const profile of this.data.profiles) {
      const lib: ProfileLibrary = this.libraryFor(profile.id);
      const history: Object[] = lib.history.map((entry: WatchEntry) => this.watchToBackup(entry, lib));
      const favorites: Object[] = lib.favorites.map((item: Drama) => this.dramaToBackup(item));
      const followStates: Record<string, Object> = {};
      for (const entry of lib.follows) {
        const known: number = Math.max(0, entry.lastEpisode);
        const row: Record<string, Object> = {
          'knownEpisodes': known,
          'readEpisodes': Math.max(0, known - Math.max(0, entry.updateEpisodes))
        };
        followStates[entry.dramaId] = row;
      }
      const library: Record<string, Object> = {
        'history': history,
        'favorites': favorites,
        'followStates': followStates,
        'source': lib.source,
        'playback': this.parseObject(lib.playbackRaw),
        'downloadPreferences': this.parseObject(lib.downloadPreferencesRaw),
        'recentSearches': lib.searches.slice(0, 20)
      };
      libraries[profile.id] = library;
    }
    const switches: Record<string, boolean> = {};
    for (const id of settings.installedSources) {
      switches[id] = settings.enabledSources.includes(id);
    }
    const content: Record<string, Object> = {
      'schema': 1,
      'app': 'zhenguojian',
      'profiles': this.data.profiles.map((item: UserProfile) => this.profileToBackup(item)),
      'displayMode': settings.displayMode,
      'themeMode': settings.themeMode,
      'themeColor': settings.themeColor,
      'pureBlack': settings.pureBlack,
      'followSystemColor': settings.followSystemColor,
      'blurCoversButton': settings.blurCoversButton,
      'blurCoversLaunch': settings.blurCoversLaunch,
      'blurAllCovers': settings.blurAllCovers,
      'forceLogin': settings.forceLogin,
      'historyTab': settings.historyTab,
      'sourceSwitches': switches,
      'sourceOrder': settings.installedSources.slice(),
      'modules': settings.installedSources.slice(),
      'libraries': libraries,
      'feedTaste': FeedTasteStore.instance.snapshot()
    };
    return JSON.stringify(content);
  }

  private dramaFromBackup(raw: RawDrama | undefined): Drama {
    const id: string = raw !== undefined && typeof raw.id === 'string' ? raw.id : '';
    const source: string = raw !== undefined && typeof raw.source === 'string' ? raw.source : '';
    const sourceId: string = raw !== undefined && typeof raw.sourceId === 'string' ?
      raw.sourceId : source;
    return new Drama(id,
      raw !== undefined && typeof raw.title === 'string' ? raw.title : id,
      '', raw !== undefined && typeof raw.description === 'string' ? raw.description : '',
      raw !== undefined && typeof raw.category === 'string' ? raw.category : '',
      raw !== undefined && Array.isArray(raw.tags) ? raw.tags.slice() : [],
      raw !== undefined ? Number(raw.episodes ?? 0) : 0,
      raw !== undefined && typeof raw.views === 'string' ? raw.views : '',
      raw !== undefined && typeof raw.score === 'string' ? raw.score : '',
      raw !== undefined && typeof raw.releaseStatus === 'string' ? raw.releaseStatus : '',
      raw !== undefined && typeof raw.badge === 'string' ? raw.badge : '',
      raw !== undefined && raw.vip === true,
      ['#FF664F', '#8E2D5B'], source, sourceId,
      raw !== undefined && typeof raw.cover === 'string' ? raw.cover : '');
  }

  private watchFromBackup(raw: RawWatchEntry): WatchEntry {
    const dramaId: string = raw.drama !== undefined && typeof raw.drama.id === 'string' ?
      raw.drama.id : '';
    const episode: number = Number(raw.episode ?? 1);
    const positionMs: number = Math.round(Number(raw.position ?? 0) * 1000);
    const durationMs: number = Math.round(Number(raw.duration ?? 0) * 1000);
    let updatedAt: number = Date.now();
    if (typeof raw.updatedAt === 'string') {
      const parsed: number = Date.parse(raw.updatedAt);
      if (!Number.isNaN(parsed)) {
        updatedAt = parsed;
      }
    }
    return new WatchEntry(dramaId, Number.isFinite(episode) ? episode : 1,
      Number.isFinite(positionMs) ? positionMs : 0,
      Number.isFinite(durationMs) ? durationMs : 0, updatedAt);
  }

  /** 把原项目备份写回鸿蒙数据模型；raw 字段原样保留用于再次导出。 */
  private applyOriginalBackup(data: OriginalBackup): void {
    const profiles: UserProfile[] = [];
    const rawProfiles: UserProfile[] = Array.isArray(data.profiles) ? data.profiles : [];
    for (const item of rawProfiles) {
      if (item === null || item === undefined || typeof item.id !== 'string' ||
        item.id.length === 0) {
        continue;
      }
      profiles.push(new UserProfile(item.id, typeof item.name === 'string' ? item.name : '用户',
        item.admin === true, Array.isArray(item.sources) ? item.sources.slice() : [],
        item.download !== false, item.browse !== false,
        typeof item.salt === 'string' ? item.salt : '',
        typeof item.pinHash === 'string' ? item.pinHash : '',
        typeof item.avatarPath === 'string' ? item.avatarPath : ''));
    }
    if (profiles.length === 0) {
      profiles.push(new UserProfile('default', '管理员', true));
    }
    if (profiles.find((item: UserProfile) => item.id === 'default') === undefined) {
      profiles.unshift(new UserProfile('default', '管理员', true));
    }

    const settings: Settings = this.data.settings.clone();
    if (data.displayMode === 'television' || data.displayMode === 'phone' ||
      data.displayMode === 'pad' || data.displayMode === 'window') {
      settings.displayMode = data.displayMode;
    }
    if (data.themeMode === 'light' || data.themeMode === 'dark') {
      settings.themeMode = data.themeMode;
    }
    if (typeof data.themeColor === 'string' && data.themeColor.length > 0) {
      settings.themeColor = data.themeColor;
    }
    settings.pureBlack = data.pureBlack === true;
    settings.followSystemColor = data.followSystemColor !== false;
    settings.blurCoversButton = data.blurCoversButton !== false;
    settings.blurCoversLaunch = data.blurCoversLaunch === 'off' ||
      data.blurCoversLaunch === 'adult' || data.blurCoversLaunch === 'all' ?
      data.blurCoversLaunch : 'adult';
    settings.blurAllCovers = data.blurAllCovers !== false;
    settings.forceLogin = data.forceLogin === true;
    if (typeof data.historyTab === 'boolean') {
      settings.historyTab = data.historyTab;
    }
    const switches: Record<string, boolean> = data.sourceSwitches ?? {};
    const installed: string[] = Object.keys(switches);
    const modules: string[] = Array.isArray(data.modules) ? data.modules : [];
    for (const id of modules) {
      if (!installed.includes(id)) {
        installed.push(id);
      }
    }
    if (installed.length > 0) {
      settings.installedSources = installed;
      settings.enabledSources = installed.filter((id: string) => switches[id] !== false);
      settings.sourcesInitialized = true;
    }
    this.data.settings = settings;

    const libraries: Record<string, ProfileLibrary> = {};
    const rawLibraries: Record<string, RawLibrary> = data.libraries ?? {};
    for (const profile of profiles) {
      const lib: ProfileLibrary = new ProfileLibrary();
      const rawLib: RawLibrary | undefined = rawLibraries[profile.id];
      if (rawLib !== undefined && rawLib !== null) {
        const rawHistory: RawWatchEntry[] = Array.isArray(rawLib.history) ? rawLib.history : [];
        lib.history = rawHistory.map((item: RawWatchEntry) => this.watchFromBackup(item))
          .filter((item: WatchEntry) => item.dramaId.length > 0);
        const rawFavorites: RawDrama[] = Array.isArray(rawLib.favorites) ? rawLib.favorites : [];
        lib.favorites = rawFavorites.map((item: RawDrama) => this.dramaFromBackup(item))
          .filter((item: Drama) => item.id.length > 0);
        lib.searches = Array.isArray(rawLib.recentSearches) ? rawLib.recentSearches.slice(0, 10) : [];
        lib.followStatesRaw = JSON.stringify(rawLib.followStates ?? {});
        lib.source = typeof rawLib.source === 'string' ? rawLib.source : '';
        lib.playbackRaw = JSON.stringify(rawLib.playback ?? {});
        lib.downloadPreferencesRaw = JSON.stringify(rawLib.downloadPreferences ?? {});
        const states: Record<string, RawFollowState> = rawLib.followStates ?? {};
        const follows: FollowEntry[] = [];
        for (const id of Object.keys(states)) {
          const state: RawFollowState = states[id];
          const known: number = Number(state.knownEpisodes ?? 0);
          const read: number = state.readEpisodes === undefined || state.readEpisodes === null ?
            known : Number(state.readEpisodes);
          follows.push(new FollowEntry(id, Date.now(), Math.max(0, read),
            Math.max(0, known - read)));
        }
        if (follows.length === 0) {
          for (const favorite of lib.favorites) {
            follows.push(new FollowEntry(favorite.id, Date.now(), 0, 0));
          }
        }
        lib.follows = follows;
      }
      libraries[profile.id] = lib;
    }

    this.data.profiles = profiles;
    this.data.libraries = libraries;
    this.data.currentProfileId = 'default';
    this.data.user = this.profileById('default') as UserProfile;
    const current: ProfileLibrary = libraries['default'] ?? new ProfileLibrary();
    this.data.history = current.history.slice();
    this.data.follows = current.follows.slice();
    this.data.searches = current.searches.slice(0, 10);
    for (const profile of profiles) {
      const lib: ProfileLibrary = libraries[profile.id];
      for (const favorite of lib.favorites) {
        if (this.drama(favorite.id) === undefined) {
          this.library.unshift(favorite);
        }
      }
    }
    if (this.library.length > 4000) {
      this.library = this.library.slice(0, 4000);
    }
  }

  /** 恢复备份：兼容原项目 zhenguojian 格式、旧外层 envelope 与直接 AppData。 */
  importBackup(raw: string): string {
    try {
      const parsed: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
      if (parsed === null || parsed === undefined) {
        return '备份文件格式不正确';
      }
      if (parsed['schema'] === 1 && parsed['app'] === 'zhenguojian') {
        this.applyOriginalBackup(JSON.parse(raw) as OriginalBackup);
      } else if (parsed['app'] !== undefined && parsed['app'] !== null) {
        const envelope: BackupEnvelope = JSON.parse(raw) as BackupEnvelope;
        if (envelope.app !== undefined && envelope.app !== null) {
          this.restore(JSON.stringify(envelope.app));
        } else {
          this.restore(raw);
        }
      } else {
        this.restore(raw);
      }
      const feedTaste: Object | undefined = parsed['feedTaste'];
      if (feedTaste !== undefined && feedTaste !== null) {
        FeedTasteStore.instance.importJson(JSON.stringify(feedTaste));
      }
      this.save();
      this.notify();
      AppStorage.setOrCreate(AppStorageKeys.DATA_REVISION,
        (AppStorage.get<number>(AppStorageKeys.DATA_REVISION) ?? 0) + 1);
      return '备份已恢复';
    } catch (error) {
      return '备份文件格式不正确';
    }
  }

  save(): void {
    if (this.prefs === undefined) {
      return;
    }
    try {
      this.syncCurrentLibrary();
      this.prefs.putSync(AppStore.DATA_KEY, JSON.stringify(this.data));
      this.prefs.flushSync();
    } catch (error) {
      hilog.error(0x0001, 'guoapp', 'save store failed: %{public}s', JSON.stringify(error));
    }
  }

  notify(): void {
    this.revision = this.revision + 1;
    const current: number = AppStorage.get<number>(AppStorageKeys.DATA_REVISION) ?? 0;
    AppStorage.setOrCreate(AppStorageKeys.DATA_REVISION, current + 1);
  }

  settings(): Settings {
    return this.data.settings;
  }

  updateSettings(update: (settings: Settings) => void): void {
    update(this.data.settings);
    this.save();
    this.notify();
  }

  // ---------- 用户与资料库分层 ----------
  profiles(): UserProfile[] {
    return this.data.profiles;
  }

  profileById(id: string): UserProfile | undefined {
    return this.data.profiles.find((item: UserProfile) => item.id === id);
  }

  currentProfile(): UserProfile {
    const found: UserProfile | undefined = this.profileById(this.data.currentProfileId);
    if (found !== undefined) {
      return found;
    }
    const admin: UserProfile | undefined = this.profileById('default');
    return admin !== undefined ? admin : this.data.user;
  }

  /** 获取指定用户资料库；不存在时创建空库，便于新增用户/恢复备份。 */
  libraryFor(id: string): ProfileLibrary {
    const existing: ProfileLibrary | undefined = this.data.libraries[id];
    if (existing !== undefined) {
      return existing;
    }
    const created: ProfileLibrary = new ProfileLibrary();
    this.data.libraries[id] = created;
    return created;
  }

  /** 切换当前用户：先落盘当前镜像，再加载目标用户的独立追剧/记录/搜索。 */
  switchProfile(id: string): boolean {
    const target: UserProfile | undefined = this.profileById(id);
    if (target === undefined) {
      return false;
    }
    this.syncCurrentLibrary();
    this.data.currentProfileId = id;
    this.data.user = target;
    const library: ProfileLibrary = this.libraryFor(id);
    this.data.history = library.history.slice();
    this.data.follows = library.follows.slice();
    this.data.searches = library.searches.slice(0, 10);
    this.save();
    this.notify();
    return true;
  }

  /** 站源访问权限：管理员放行，普通用户按勾选列表。 */
  profileAllows(sourceId: string): boolean {
    const profile: UserProfile = this.currentProfile();
    return profile.admin || profile.sources.includes(sourceId);
  }

  // ---------- 追剧 ----------
  isFollowed(dramaId: string): boolean {
    return this.data.follows.some((item: FollowEntry) => item.dramaId === dramaId);
  }

  toggleFollow(drama: Drama): void {
    const index: number = this.data.follows.findIndex((item: FollowEntry) => item.dramaId === drama.id);
    if (index >= 0) {
      this.data.follows.splice(index, 1);
    } else {
      const updates: number = drama.releaseStatus === 'ongoing' ? 2 : 0;
      this.data.follows.unshift(new FollowEntry(drama.id, Date.now(), 0, updates));
      if (drama.title.length > 0 && drama.title !== '已下架剧集') {
        this.cacheDramas([drama]);
      }
    }
    this.trimFollows();
    this.save();
    this.notify();
  }

  /** 追剧数量上限：每个站源各自保留最新加入的 N 条，互不影响。 */
  private trimFollows(): void {
    const limit: number = this.data.settings.followLimit;
    if (limit <= 0) {
      return;
    }
    const groups: Record<string, FollowEntry[]> = {};
    for (const entry of this.data.follows) {
      const key: string = this.sourceOf(entry.dramaId);
      const list: FollowEntry[] = groups[key] ?? [];
      list.push(entry);
      groups[key] = list;
    }
    const drop: string[] = [];
    for (const key of Object.keys(groups)) {
      const list: FollowEntry[] = groups[key];
      if (list.length <= limit) {
        continue;
      }
      list.sort((a: FollowEntry, b: FollowEntry) => b.addedAt - a.addedAt);
      for (const entry of list.slice(limit)) {
        drop.push(entry.dramaId);
      }
    }
    if (drop.length > 0) {
      this.data.follows = this.data.follows.filter((item: FollowEntry) => !drop.includes(item.dramaId));
    }
  }

  /** 设置里调小追剧上限后立即裁剪并刷新。 */
  enforceFollowLimit(): void {
    const before: number = this.data.follows.length;
    this.trimFollows();
    if (this.data.follows.length !== before) {
      this.save();
      this.notify();
    }
  }

  /** 清除全部站源的追剧记录（观看记录不受影响）。 */
  clearFollows(): void {
    this.data.follows = [];
    this.save();
    this.notify();
  }

  removeFollows(ids: string[]): void {
    this.data.follows = this.data.follows.filter((item: FollowEntry) => !ids.includes(item.dramaId));
    this.save();
    this.notify();
  }

  follows(onlyUpdates: boolean): FollowEntry[] {
    const rows: FollowEntry[] = this.data.follows.filter((item: FollowEntry) =>
      this.inActiveSource(item.dramaId));
    if (onlyUpdates) {
      return rows.filter((item: FollowEntry) => item.updateEpisodes > 0);
    }
    return rows;
  }

  followCount(): number {
    return this.follows(false).length;
  }

  updateCount(): number {
    return this.data.follows.filter((item: FollowEntry) =>
      item.updateEpisodes > 0 && this.inActiveSource(item.dramaId)).length;
  }

  /** 剧集资料缺失时用 id 前缀判断站源；无法判断的旧记录保留展示。 */
  private inActiveSource(dramaId: string): boolean {
    const source: string = this.sourceOf(dramaId);
    if (source.length === 0) {
      return true;
    }
    return source === this.data.settings.sourceId;
  }

  /** 剧集所属站源：优先用资料里的 source，缺失时用 id 前缀（冒号前）。 */
  private sourceOf(dramaId: string): string {
    const drama: Drama | undefined = this.drama(dramaId);
    let source: string = drama === undefined ? '' : drama.source;
    if (source.length === 0) {
      const separator: number = dramaId.indexOf(':');
      if (separator > 0) {
        source = dramaId.substring(0, separator);
      }
    }
    return source;
  }

  // ---------- 观看记录 ----------
  history(): WatchEntry[] {
    return this.data.history.filter((item: WatchEntry) => this.inActiveSource(item.dramaId))
      .sort((a: WatchEntry, b: WatchEntry) => b.updatedAt - a.updatedAt);
  }

  resumeFor(dramaId: string): WatchEntry | undefined {
    return this.data.history.find((item: WatchEntry) => item.dramaId === dramaId);
  }

  latestHistory(): WatchEntry | undefined {
    const rows: WatchEntry[] = this.history();
    for (const row of rows) {
      if (this.drama(row.dramaId) !== undefined) {
        return row;
      }
    }
    return undefined;
  }

  recordPlayback(dramaId: string, episode: number, positionMs: number, durationMs: number): void {
    const index: number = this.data.history.findIndex((item: WatchEntry) => item.dramaId === dramaId);
    const previousEpisode: number = index >= 0 ? this.data.history[index].episode : -1;
    const entry: WatchEntry = new WatchEntry(dramaId, episode, positionMs, durationMs, Date.now());
    if (index >= 0) {
      this.data.history.splice(index, 1);
    }
    this.data.history.unshift(entry);
    const followIndex: number = this.data.follows.findIndex((item: FollowEntry) => item.dramaId === dramaId);
    if (followIndex >= 0) {
      this.data.follows[followIndex].updateEpisodes = 0;
      this.data.follows[followIndex].lastEpisode = episode;
    }
    this.save();
    // 仅在新剧或换集时通知界面，避免播放进度每 5 秒触发全量刷新。
    if (index < 0 || previousEpisode !== episode) {
      this.notify();
    }
  }

  removeHistory(ids: string[]): void {
    this.data.history = this.data.history.filter((item: WatchEntry) => !ids.includes(item.dramaId));
    this.save();
    this.notify();
  }

  clearHistory(): void {
    this.data.history = [];
    this.save();
    this.notify();
  }

  /** 清除应用数据：观看记录、追剧、搜索、设置与本地剧库索引。 */
  clearAllData(): void {
    this.data = new AppData();
    this.library = [];
    this.save();
    this.notify();
  }

  // ---------- 搜索 ----------
  addSearch(keyword: string): void {
    const query: string = keyword.trim();
    if (query.length === 0) {
      return;
    }
    this.data.searches = this.data.searches.filter((item: string) => item !== query);
    this.data.searches.unshift(query);
    if (this.data.searches.length > 10) {
      this.data.searches = this.data.searches.slice(0, 10);
    }
    this.save();
    this.notify();
  }

  removeSearch(keyword: string): void {
    this.data.searches = this.data.searches.filter((item: string) => item !== keyword);
    this.save();
    this.notify();
  }

  clearSearches(): void {
    this.data.searches = [];
    this.save();
    this.notify();
  }

  upsertDramas(items: Drama[]): void {
    let changed: boolean = false;
    for (const item of items) {
      const index: number = this.library.findIndex((drama: Drama) => drama.id === item.id);
      if (index >= 0) {
        this.library[index] = item;
      } else {
        this.library.unshift(item);
      }
      changed = true;
    }
    if (this.library.length > 4000) {
      this.library = this.library.slice(0, 4000);
    }
    this.cacheDramas(items);
    if (changed) {
      this.save();
      this.notify();
    }
  }

  replaceLibrary(items: Drama[]): void {
    this.library = items.slice(0, 4000);
    this.cacheDramas(items);
    this.save();
    this.notify();
  }

  drama(id: string): Drama | undefined {
    const found: Drama | undefined = this.library.find((item: Drama) => item.id === id);
    if (found !== undefined) {
      return found;
    }
    const cached: Drama | undefined = this.data.dramaCache[id];
    if (cached === undefined) {
      return undefined;
    }
    if (this.library.length >= 4000) {
      this.library.pop();
    }
    this.library.push(cached);
    return cached;
  }

  dramaTitle(id: string): string {
    const drama: Drama | undefined = this.drama(id);
    return drama === undefined ? '已下架剧集' : drama.title;
  }
}
