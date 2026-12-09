import { CategoryTab, Drama, DramaDetail } from '../model/Models';

/** 站源模块的静态元数据（对应 manifest.json）。 */
export class SourceMeta {
  id: string;
  name: string;
  version: string;
  description: string;
  adult: boolean;
  native: boolean;
  custom: boolean;

  constructor(id: string, name: string, version: string, description: string,
    adult: boolean = false, native: boolean = false, custom: boolean = false) {
    this.id = id;
    this.name = name;
    this.version = version;
    this.description = description;
    this.adult = adult;
    this.native = native;
    this.custom = custom;
  }
}

/** 站源商店条目：元数据 + 安装/启用状态。 */
export class SourceEntry {
  id: string;
  name: string;
  version: string;
  description: string;
  adult: boolean;
  native: boolean;
  custom: boolean;
  installed: boolean;
  enabled: boolean;
  active: boolean;
  /** 当前生效层：manual / online。 */
  layer: string = '';
  hasManual: boolean = false;
  hasOnline: boolean = false;
  /** 在线仓库存在更高版本。 */
  updateAvailable: boolean = false;
  remoteVersion: string = '';

  constructor(meta: SourceMeta, installed: boolean, enabled: boolean, active: boolean) {
    this.id = meta.id;
    this.name = meta.name;
    this.version = meta.version;
    this.description = meta.description;
    this.adult = meta.adult;
    this.native = meta.native;
    this.custom = meta.custom;
    this.installed = installed;
    this.enabled = enabled;
    this.active = active;
  }
}

export class SourceInfo {
  id: string;
  name: string;
  version: string;
  description: string;

  constructor(id: string, name: string, version: string, description: string) {
    this.id = id;
    this.name = name;
    this.version = version;
    this.description = description;
  }
}

/** 站源返回的一条清晰度线路。 */
export class PlayQuality {
  label: string;
  url: string;
  cencKey: string;

  constructor(label: string, url: string, cencKey: string = '') {
    this.label = label;
    this.url = url;
    this.cencKey = cencKey;
  }
}

export class PlayMedia {
  url: string;
  headers: Record<string, string>;
  durationMs: number;
  referer: string;
  localPath: string;
  /** 弹幕定位：仅部分站源（如红果）提供，空表示该剧集无弹幕。 */
  danmakuSeries: string;
  danmakuVideo: string;
  /** 全部清晰度线路（按站源优先级排序），仅一条时表示无多画质。 */
  qualities: PlayQuality[];
  qualityLabel: string;

  constructor(url: string, headers: Record<string, string>, durationMs: number, referer: string,
    localPath: string = '', danmakuSeries: string = '', danmakuVideo: string = '',
    qualities: PlayQuality[] = [], qualityLabel: string = '') {
    this.url = url;
    this.headers = headers;
    this.durationMs = durationMs;
    this.referer = referer;
    this.localPath = localPath;
    this.danmakuSeries = danmakuSeries;
    this.danmakuVideo = danmakuVideo;
    this.qualities = qualities;
    this.qualityLabel = qualityLabel;
  }
}

/** 单条真实弹幕。 */
export class DanmakuItem {
  id: string;
  text: string;
  timeMs: number;

  constructor(id: string, text: string, timeMs: number) {
    this.id = id;
    this.text = text;
    this.timeMs = timeMs;
  }
}

/** 模块返回的一段时间窗弹幕。 */
export class DanmakuPage {
  episodeId: string;
  items: DanmakuItem[];
  startMs: number;
  nextMs: number;
  total: number;

  constructor(episodeId: string, items: DanmakuItem[], startMs: number, nextMs: number, total: number) {
    this.episodeId = episodeId;
    this.items = items;
    this.startMs = startMs;
    this.nextMs = nextMs;
    this.total = total;
  }
}

export class SourcePage {
  items: Drama[];
  hasMore: boolean;

  constructor(items: Drama[], hasMore: boolean) {
    this.items = items;
    this.hasMore = hasMore;
  }
}

/** 模块 manifest 声明的榜单。 */
export class RankBoard {
  id: string;
  name: string;
  description: string;

  constructor(id: string, name: string, description: string = '') {
    this.id = id;
    this.name = name;
    this.description = description;
  }
}

/** 站源模块 manifest 的宿主侧元数据。 */
export class ModuleManifest {
  id: string;
  capabilities: string[];
  rankings: RankBoard[];

  constructor(id: string, capabilities: string[], rankings: RankBoard[]) {
    this.id = id;
    this.capabilities = capabilities;
    this.rankings = rankings;
  }

  supports(capability: string): boolean {
    return this.capabilities.includes(capability);
  }
}

/**
 * 站源接口：对应原版 JS 模块的 categories / catalogPage / search / detail / resolveMedia。
 * 每个站源自行处理鉴权、请求头与播放地址解析。
 */
export interface SiteSource {
  info(): SourceInfo;

  /** 预热鉴权，进入站源页时调用以便尽早暴露网络问题。 */
  warmUp(): Promise<void>;

  categories(): Promise<CategoryTab[]>;

  catalog(category: string, page: number, force: boolean): Promise<SourcePage>;

  search(query: string, page: number): Promise<SourcePage>;

  detail(dramaId: string): Promise<DramaDetail>;

  resolvePlay(dramaId: string, episodeId: string, quality: string,
    onProgress?: (received: number, total: number) => void): Promise<PlayMedia>;

  /** 按站源剧集/时间窗检索真实弹幕；未实现或检索不到时返回 null。 */
  danmaku?(series: string, video: string, startMs: number, durationMs: number): Promise<DanmakuPage | null>;
}
