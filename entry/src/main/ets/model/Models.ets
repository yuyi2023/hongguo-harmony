/**
 * 鸿果短剧 HarmonyOS 原生版 - 数据模型
 * 对应 Flutter 版 lib/models.dart 的核心字段。
 */

export class Drama {
  id: string;
  title: string;
  subtitle: string;
  description: string;
  category: string;
  tags: string[];
  episodes: number;
  views: string;
  score: string;
  releaseStatus: string;
  badge: string;
  vip: boolean;
  colors: string[];
  source: string;
  sourceId: string;
  cover: string;

  constructor(id: string, title: string, subtitle: string, description: string,
    category: string, tags: string[], episodes: number, views: string,
    score: string, releaseStatus: string, badge: string, vip: boolean,
    colors: string[], source: string = '', sourceId: string = '', cover: string = '') {
    this.id = id;
    this.title = title;
    this.subtitle = subtitle;
    this.description = description;
    this.category = category;
    this.tags = tags;
    this.episodes = episodes;
    this.views = views;
    this.score = score;
    this.releaseStatus = releaseStatus;
    this.badge = badge;
    this.vip = vip;
    this.colors = colors;
    this.source = source;
    this.sourceId = sourceId;
    this.cover = cover;
  }

  releaseLabel(): string {
    return this.releaseStatus === 'finished' ? '已完结' : '连载中';
  }
}

export class Episode {
  number: number;
  title: string;
  vip: boolean;
  durationSeconds: number;
  id: string;

  constructor(number: number, title: string, vip: boolean = false, durationSeconds: number = 60,
    id: string = '') {
    this.number = number;
    this.title = title;
    this.vip = vip;
    this.durationSeconds = durationSeconds;
    this.id = id;
  }
}

export class DramaDetail {
  drama: Drama;
  episodes: Episode[];
  warning: string;

  constructor(drama: Drama, episodes: Episode[], warning: string = '') {
    this.drama = drama;
    this.episodes = episodes;
    this.warning = warning;
  }
}

export class CategoryTab {
  id: string;
  label: string;
  kind: string; // recommend | all | rank | genre

  constructor(id: string, label: string, kind: string) {
    this.id = id;
    this.label = label;
    this.kind = kind;
  }
}

export class WatchEntry {
  dramaId: string;
  episode: number;
  positionMs: number;
  durationMs: number;
  updatedAt: number;

  constructor(dramaId: string, episode: number, positionMs: number, durationMs: number, updatedAt: number) {
    this.dramaId = dramaId;
    this.episode = episode;
    this.positionMs = positionMs;
    this.durationMs = durationMs;
    this.updatedAt = updatedAt;
  }

  progress(): number {
    if (this.durationMs <= 0) {
      return 0;
    }
    return Math.min(1, this.positionMs / this.durationMs);
  }
}

export class FollowEntry {
  dramaId: string;
  addedAt: number;
  lastEpisode: number;
  updateEpisodes: number;

  constructor(dramaId: string, addedAt: number, lastEpisode: number, updateEpisodes: number) {
    this.dramaId = dramaId;
    this.addedAt = addedAt;
    this.lastEpisode = lastEpisode;
    this.updateEpisodes = updateEpisodes;
  }
}

export class UserProfile {
  id: string;
  name: string;
  admin: boolean;
  /** 可访问站源；管理员忽略此限制。 */
  sources: string[] = [];
  /** 是否允许下载；管理员始终允许。 */
  download: boolean = true;
  /** 是否允许浏览发现和搜索；关闭后仅能看追剧/记录。 */
  browse: boolean = true;
  /** 加盐密码哈希，与原项目 LocalProfile.salt/pinHash 保持一致；明文不落盘。 */
  salt: string = '';
  pinHash: string = '';
  /** 头像本地文件路径（鸿蒙新增，不进入原项目兼容备份）。 */
  avatarPath: string = '';

  constructor(id: string, name: string, admin: boolean, sources: string[] = [],
    download: boolean = true, browse: boolean = true, salt: string = '',
    pinHash: string = '', avatarPath: string = '') {
    this.id = id;
    this.name = name;
    this.admin = admin;
    this.sources = sources;
    this.download = download;
    this.browse = browse;
    this.salt = salt;
    this.pinHash = pinHash;
    this.avatarPath = avatarPath;
  }

  clone(): UserProfile {
    return new UserProfile(this.id, this.name, this.admin, this.sources.slice(),
      this.download, this.browse, this.salt, this.pinHash, this.avatarPath);
  }
}

/**
 * 单个用户的资料库。当前 UI 仍读写 AppData 的镜像字段，
 * 切换用户时通过 AppStore 在镜像与这里之间同步。
 * raw/raw* 字段用于后续备份互通时保留原项目字段，B0 阶段只负责存储。
 */
export class ProfileLibrary {
  history: WatchEntry[] = [];
  follows: FollowEntry[] = [];
  searches: string[] = [];
  favorites: Drama[] = [];
  followStatesRaw: string = '';
  source: string = '';
  playbackRaw: string = '';
  downloadPreferencesRaw: string = '';
  raw: string = '';

  clone(): ProfileLibrary {
    const copy: ProfileLibrary = new ProfileLibrary();
    copy.history = this.history.map((item: WatchEntry) =>
      new WatchEntry(item.dramaId, item.episode, item.positionMs, item.durationMs, item.updatedAt));
    copy.follows = this.follows.map((item: FollowEntry) =>
      new FollowEntry(item.dramaId, item.addedAt, item.lastEpisode, item.updateEpisodes));
    copy.searches = this.searches.slice();
    copy.favorites = this.favorites.slice();
    copy.followStatesRaw = this.followStatesRaw;
    copy.source = this.source;
    copy.playbackRaw = this.playbackRaw;
    copy.downloadPreferencesRaw = this.downloadPreferencesRaw;
    copy.raw = this.raw;
    return copy;
  }
}

export class SourceProxySetting {
  /** follow | auto | direct | manual */
  mode: string = 'follow';
  url: string = '';

  constructor(mode: string = 'follow', url: string = '') {
    this.mode = mode;
    this.url = url;
  }

  clone(): SourceProxySetting {
    return new SourceProxySetting(this.mode, this.url);
  }
}

export class Settings {
  themeMode: string = 'system'; // system | light | dark
  themeColor: string = 'orange';
  autoPip: boolean = true;
  autoNext: boolean = true;
  danmaku: boolean = true;
  /** 弹幕速度倍率：0.5 / 0.75 / 1 / 1.25 / 1.5 / 2。 */
  danmakuSpeed: number = 1;
  /** 弹幕轨道行数。 */
  danmakuLines: number = 4;
  /** 同时显示的最大弹幕条数。 */
  danmakuLimit: number = 20;
  /** 弹幕字号（vp）。 */
  danmakuFontSize: number = 14;
  /** 弹幕文字颜色。 */
  danmakuColor: string = '#FFFFFF';
  /** 弹幕不透明度：0.1 - 1，默认 1。 */
  danmakuOpacity: number = 1;
  /** 弹幕描边粗细：0 - 6，0 表示关闭。 */
  danmakuStroke: number = 0;
  /** 弹幕阴影浓度：0 - 12，0 表示关闭。 */
  danmakuShadow: number = 3;
  /** 弹幕屏蔽词，含屏蔽词的弹幕不显示。 */
  danmakuWords: string[] = [];
  /** 合并重复：0 关闭，10/20/30 为合并时间窗（秒）。 */
  danmakuMerge: number = 10;
  pureBlack: boolean = false;
  /** 旧版模糊开关，仅用于迁移；新代码使用 blurCoversButton/blurCoversLaunch。 */
  blurCovers: boolean = false;
  /** 外观：主页底栏显示历史。 */
  historyTab: boolean = true;
  /** 外观：发现页搜索左侧显示眼睛按钮。 */
  blurCoversButton: boolean = true;
  /** 外观：开屏自动模糊封面：off | adult | all。 */
  blurCoversLaunch: string = 'adult';
  /** 外观：模糊所有界面的封面（需先开启 blurCoversButton）。 */
  blurAllCovers: boolean = true;
  /** 外观：auto | television | phone | pad | window。 */
  displayMode: string = 'auto';
  /** 外观：跟随系统取色（鸿蒙当前不支持，保留字段用于备份/兼容）。 */
  followSystemColor: boolean = true;
  defaultSpeed: number = 1;
  /** 长按临时倍速。 */
  boostSpeed: number = 2;
  /** 默认播放清晰度（空字符串表示跟随站源首选）。 */
  defaultPlayQuality: string = '';
  /** 默认下载清晰度（空字符串表示跟随站源首选）。 */
  defaultDownloadQuality: string = '';
  /** 解码方式：optimized | hardware | software（鸿蒙目前由系统自动选择）。 */
  decoderMode: string = 'optimized';
  /** 播放：预取/预开下一集。 */
  preopen: boolean = true;
  /** 播放：点开剧集直接播放，跳过详情页。 */
  directPlay: boolean = false;
  /** 播放：后台播放（锁屏/退后台继续出声）。 */
  backgroundPlayback: boolean = false;
  /** 播放：智感握姿，按左右手握持自动把操作栏移到同侧。 */
  handAware: boolean = true;
  /** 播放：定时关闭默认时长（分钟），仅作为面板默认值。 */
  sleepTimerMinutes: number = 30;
  /** 下载：默认包含 VIP 集。 */
  downloadIncludeVip: boolean = false;
  /** 下载：同时缓存弹幕。 */
  downloadDanmaku: boolean = true;
  /** 下载：按站源分类保存。 */
  downloadBySource: boolean = false;
  /** 下载目录 URI；空字符串表示应用内部存储。 */
  downloadDirectory: string = '';
  /** 同时下载的任务数：1 - 8，默认 3。 */
  downloadConcurrency: number = 3;
  /** 播放解密缓存上限（GB）：1 - 10，超出后自动删除较早文件。 */
  playbackCacheLimitGb: number = 3;
  /** 每个站源的追剧记录数量上限：30 / 100 / 200，0 表示不限制，各站源独立计数。 */
  followLimit: number = 0;
  /** 代理：auto | direct | manual。 */
  proxyMode: string = 'auto';
  proxyUrl: string = '';
  /** 按站源覆盖代理；mode=follow 表示跟随全局。 */
  sourceProxies: Record<string, SourceProxySetting> = {};
  downloadWifiOnly: boolean = true;
  /** 启动时需要登录。 */
  forceLogin: boolean = false;
  /** 备份：WebDAV 目录（可包含 basename）。 */
  webdavUrl: string = '';
  webdavUser: string = '';
  webdavPassword: string = '';
  /** 备份：启动/退出时自动上传。 */
  autoBackup: boolean = false;
  sourceId: string = 'jinguoduanju';
  installedSources: string[] = [];
  enabledSources: string[] = [];
  sourcesInitialized: boolean = false;
  hongguoSeeded: boolean = false;

  constructor() {
  }

  /** 生成一份浅拷贝快照，供页面状态绑定，避免嵌套对象修改无法触发刷新。 */
  clone(): Settings {
    const copy: Settings = new Settings();
    copy.themeMode = this.themeMode;
    copy.themeColor = this.themeColor;
    copy.autoPip = this.autoPip;
    copy.autoNext = this.autoNext;
    copy.danmaku = this.danmaku;
    copy.danmakuSpeed = this.danmakuSpeed;
    copy.danmakuLines = this.danmakuLines;
    copy.danmakuLimit = this.danmakuLimit;
    copy.danmakuFontSize = this.danmakuFontSize;
    copy.danmakuColor = this.danmakuColor;
    copy.danmakuOpacity = this.danmakuOpacity;
    copy.danmakuStroke = this.danmakuStroke;
    copy.danmakuShadow = this.danmakuShadow;
    copy.danmakuWords = this.danmakuWords.slice();
    copy.danmakuMerge = this.danmakuMerge;
    copy.pureBlack = this.pureBlack;
    copy.blurCovers = this.blurCovers;
    copy.historyTab = this.historyTab;
    copy.blurCoversButton = this.blurCoversButton;
    copy.blurCoversLaunch = this.blurCoversLaunch;
    copy.blurAllCovers = this.blurAllCovers;
    copy.displayMode = this.displayMode;
    copy.followSystemColor = this.followSystemColor;
    copy.defaultSpeed = this.defaultSpeed;
    copy.boostSpeed = this.boostSpeed;
    copy.defaultPlayQuality = this.defaultPlayQuality;
    copy.defaultDownloadQuality = this.defaultDownloadQuality;
    copy.decoderMode = this.decoderMode;
    copy.preopen = this.preopen;
    copy.directPlay = this.directPlay;
    copy.backgroundPlayback = this.backgroundPlayback;
    copy.handAware = this.handAware;
    copy.sleepTimerMinutes = this.sleepTimerMinutes;
    copy.downloadIncludeVip = this.downloadIncludeVip;
    copy.downloadDanmaku = this.downloadDanmaku;
    copy.downloadBySource = this.downloadBySource;
    copy.downloadDirectory = this.downloadDirectory;
    copy.downloadConcurrency = this.downloadConcurrency;
    copy.playbackCacheLimitGb = this.playbackCacheLimitGb;
    copy.followLimit = this.followLimit;
    copy.proxyMode = this.proxyMode;
    copy.proxyUrl = this.proxyUrl;
    copy.sourceProxies = {};
    for (const key of Object.keys(this.sourceProxies)) {
      copy.sourceProxies[key] = this.sourceProxies[key].clone();
    }
    copy.downloadWifiOnly = this.downloadWifiOnly;
    copy.forceLogin = this.forceLogin;
    copy.webdavUrl = this.webdavUrl;
    copy.webdavUser = this.webdavUser;
    copy.webdavPassword = this.webdavPassword;
    copy.autoBackup = this.autoBackup;
    copy.sourceId = this.sourceId;
    copy.installedSources = this.installedSources.slice();
    copy.enabledSources = this.enabledSources.slice();
    copy.sourcesInitialized = this.sourcesInitialized;
    copy.hongguoSeeded = this.hongguoSeeded;
    return copy;
  }
}

/** 备份文件外层结构：app 内保持原项目字段，便于双向兼容。 */
export class BackupEnvelope {
  version: number = 1;
  exportedAt: number = 0;
  app: AppData | undefined = undefined;
  modules: string[] = [];
}

export class AppData {
  /** 当前用户的镜像字段，保留现有页面读取路径。 */
  history: WatchEntry[] = [];
  follows: FollowEntry[] = [];
  searches: string[] = [];
  settings: Settings = new Settings();
  /** 当前用户，保留给「我的」等现有页面；权威数据在 profiles/currentProfileId。 */
  user: UserProfile = new UserProfile('default', '管理员', true);
  profiles: UserProfile[] = [new UserProfile('default', '管理员', true)];
  currentProfileId: string = 'default';
  libraries: Record<string, ProfileLibrary> = {};
  /** 剧集资料缓存（按 id）：切换站源后观看/追剧仍能显示原名称与封面。 */
  dramaCache: Record<string, Drama> = {};

  constructor() {
    this.libraries['default'] = new ProfileLibrary();
  }
}

export interface PreferenceRow {
  label: string;
  value: string;
}
