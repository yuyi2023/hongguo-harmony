import { CategoryTab, Drama, DramaDetail, Episode } from '../model/Models';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  arrayField,
  asArray,
  asObject,
  asText,
  field,
  firstTextField,
  JsonObject,
  numberField,
  objectField,
  textField
} from './Json';
import { ModuleRuntime } from './ModuleRuntime';
import { CencDecryptor } from './CencDecryptor';
import {
  DanmakuItem,
  DanmakuPage,
  ModuleManifest,
  PlayMedia,
  PlayQuality,
  RankBoard,
  SiteSource,
  SourceInfo,
  SourceMeta,
  SourcePage
} from './SourceTypes';

const USER_AGENT: string =
  'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) ' +
  'Chrome/126.0.0.0 Mobile Safari/537.36';
const TAG: string = 'guoapp-source';
/** 与原版 SourceCatalog 一致：推荐流固定使用发现页推荐源。 */
const RECOMMEND_GENRE: string = 'find_drama';
const RECOMMEND_PREFIX: string = 'app:recommend';
const RANK_PREFIX: string = 'app:rank:';
const RECOMMEND_SEEN_LIMIT: number = 540;

/** 与原版 categoryName 对齐的题材名归一化。 */
function categoryName(name: string): string {
  const trimmed: string = name.trim();
  const compact: string = trimmed.replace(/\s+/g, '');
  if (compact === 'AI成人短剧' || compact === 'AI短剧') {
    return 'AI 短剧';
  }
  if (compact === 'AI成人漫剧' || compact === 'AI漫剧') {
    return 'AI 漫剧';
  }
  if (compact === 'AI换脸') {
    return 'AI 换脸';
  }
  if (compact === 'AI魔改') {
    return 'AI 魔改';
  }
  if (compact === 'AI剧') {
    return 'AI 剧';
  }
  if (compact.length === 0) {
    return '未分类';
  }
  return trimmed;
}
const PALETTE: string[][] = [
  ['#FF6B4A', '#B02E1B'], ['#FF7EA8', '#8E2D5B'], ['#D9A441', '#5A3A12'],
  ['#4E6E8E', '#101A26'], ['#3F8C7B', '#0E2E27'], ['#9B2C2C', '#2A0808'],
  ['#B07CC6', '#3D1C50'], ['#6C8EBF', '#1B2C44'], ['#E0A15C', '#6B3E15'],
  ['#5563C1', '#141833']
];

class CachedDetail {
  drama: Drama;
  episodes: Episode[];
  chapters: Object[];

  constructor(drama: Drama, episodes: Episode[], chapters: Object[]) {
    this.drama = drama;
    this.episodes = episodes;
    this.chapters = chapters;
  }
}

class MediaTask {
  dramaId: string;
  dramaTitle: string;
  chapter: Object;
  index: number;
  total: number;

  constructor(dramaId: string, dramaTitle: string, chapter: Object, index: number, total: number) {
    this.dramaId = dramaId;
    this.dramaTitle = dramaTitle;
    this.chapter = chapter;
    this.index = index;
    this.total = total;
  }
}

/**
 * JS 模块站源适配器：在 WebView 运行时中调用原版 categories / catalogPage / search / detail / resolveMedia。
 */
export class JsSource implements SiteSource {
  private static readonly NO_SEARCH: string[] = ['huangguo-video', 'huangguo-old', 'huangdou'];
  private meta: SourceMeta;
  private details: Map<string, CachedDetail> = new Map<string, CachedDetail>();
  private tabs: CategoryTab[] | undefined = undefined;
  private recommendCursor: Object | undefined = undefined;
  private recommendSeen: string[] = [];

  constructor(meta: SourceMeta) {
    this.meta = meta;
  }

  info(): SourceInfo {
    return new SourceInfo(this.meta.id, this.meta.name, this.meta.version, this.meta.description);
  }

  async warmUp(): Promise<void> {
    await ModuleRuntime.instance.ensureModule(this.meta.id);
    await this.call('categories', '[]');
  }

  private async call(name: string, argsJson: string): Promise<Object | null> {
    try {
      const value: Object | null = await ModuleRuntime.instance.invoke(this.meta.id, name, argsJson);
      hilog.info(0x0001, TAG, '%{public}s.%{public}s ok', this.meta.id, name);
      return value;
    } catch (error) {
      hilog.error(0x0001, TAG, '%{public}s.%{public}s failed: %{public}s',
        this.meta.id, name, (error as Error).message);
      throw error as Error;
    }
  }

  async categories(): Promise<CategoryTab[]> {
    if (this.tabs !== undefined) {
      return this.tabs;
    }
    const raw: Object | null = await this.call('categories', '[false]');
    hilog.info(0x0001, TAG, '%{public}s categories raw=%{public}s', this.meta.id,
      raw === null ? 'null' : JSON.stringify(raw).substring(0, 200));
    let rows: Object[] | undefined = asArray(raw);
    if (rows === undefined) {
      rows = arrayField(asObject(raw), 'items');
    }
    const manifest: ModuleManifest | undefined = ModuleRuntime.instance.manifestOf(this.meta.id);
    const tabs: CategoryTab[] = [];
    if (manifest !== undefined && manifest.supports('recommendations')) {
      tabs.push(new CategoryTab(RECOMMEND_PREFIX, '推荐', 'recommend'));
    }
    tabs.push(new CategoryTab('', '全部', 'all'));
    if (manifest !== undefined) {
      for (const board of manifest.rankings) {
        tabs.push(new CategoryTab(RANK_PREFIX + board.id, board.name, 'rank'));
      }
    }
    const names: Set<string> = new Set<string>();
    if (rows !== undefined) {
      for (const item of rows) {
        const row: JsonObject | undefined = asObject(item);
        const id: string = textField(row, 'id');
        if (id.length === 0) {
          continue;
        }
        const name: string = categoryName(firstTextField(row, ['name', 'label', 'title']));
        if (name.length === 0 || names.has(name)) {
          continue;
        }
        names.add(name);
        tabs.push(new CategoryTab(id, name, 'genre'));
      }
    }
    this.tabs = tabs;
    hilog.info(0x0001, TAG, '%{public}s tabs=%{public}d recommend=%{public}s ranks=%{public}d',
      this.meta.id, tabs.length,
      manifest !== undefined && manifest.supports('recommendations') ? 'yes' : 'no',
      manifest === undefined ? 0 : manifest.rankings.length);
    return tabs;
  }

  async catalog(category: string, page: number, force: boolean): Promise<SourcePage> {
    if (category === RECOMMEND_PREFIX) {
      return await this.recommend(page, force);
    }
    if (category.indexOf(RANK_PREFIX) === 0) {
      return await this.ranking(category.substring(RANK_PREFIX.length), page);
    }
    const raw: Object | null = await this.call('catalogPage', JSON.stringify([page, category]));
    const result: SourcePage = this.pageOf(raw);
    hilog.info(0x0001, TAG, '%{public}s catalog tab=%{public}s page=%{public}d items=%{public}d',
      this.meta.id, category, page, result.items.length);
    return result;
  }

  /** 推荐流按原版语义累计分页：页码 1 重置游标，后续沿用游标与已看剧集。 */
  private async recommend(page: number, force: boolean): Promise<SourcePage> {
    if (page <= 1 || force) {
      this.recommendCursor = undefined;
      this.recommendSeen = [];
    }
    if (page > 1 && this.recommendCursor === undefined) {
      // 缓存恢复后游标尚未建立，避免把首页内容重复拼接到列表。
      return new SourcePage([], false);
    }
    const cursorText: string = this.recommendCursor === undefined ? 'null' :
      JSON.stringify(this.recommendCursor);
    const args: string = '[' + JSON.stringify(RECOMMEND_GENRE) + ',' + cursorText + ',' +
      JSON.stringify(this.recommendSeen) + ']';
    const raw: Object | null = await this.call('recommendations', args);
    const object: JsonObject | undefined = asObject(raw);
    if (object === undefined) {
      return new SourcePage([], false);
    }
    const rows: Object[] | undefined = arrayField(object, 'items');
    const items: Drama[] = [];
    const localSeen: Set<string> = new Set<string>();
    if (rows !== undefined) {
      for (const item of rows) {
        const drama: Drama | undefined = this.dramaOf(asObject(item));
        if (drama === undefined || localSeen.has(drama.id)) {
          continue;
        }
        localSeen.add(drama.id);
        items.push(drama);
        const sourceId: string = drama.sourceId.length > 0 ? drama.sourceId : this.sourceIdOf(drama.id);
        if (sourceId.length > 0 && !this.recommendSeen.includes(sourceId)) {
          this.recommendSeen.push(sourceId);
        }
      }
    }
    if (this.recommendSeen.length > RECOMMEND_SEEN_LIMIT) {
      this.recommendSeen = this.recommendSeen.slice(this.recommendSeen.length - RECOMMEND_SEEN_LIMIT);
    }
    const cursor: Object | undefined = field(object, 'cursor');
    this.recommendCursor = cursor === undefined || cursor === null ? undefined : cursor;
    const hasMore: boolean = field(object, 'hasMore') === true;
    hilog.info(0x0001, TAG, '%{public}s recommend page=%{public}d items=%{public}d seen=%{public}d more=%{public}s',
      this.meta.id, page, items.length, this.recommendSeen.length, String(hasMore));
    return new SourcePage(items, hasMore);
  }

  private async ranking(boardId: string, page: number): Promise<SourcePage> {
    const raw: Object | null = await this.call('rankingPage', JSON.stringify([boardId, page]));
    const object: JsonObject | undefined = asObject(raw);
    const items: Drama[] = [];
    const rows: Object[] | undefined = arrayField(object, 'items');
    if (rows !== undefined) {
      for (const value of rows) {
        const row: JsonObject | undefined = asObject(value);
        if (row === undefined) {
          continue;
        }
        const drama: Drama | undefined = this.dramaOf(objectField(row, 'drama') ?? row);
        if (drama !== undefined) {
          items.push(drama);
        }
      }
    }
    const hasMore: boolean = field(object, 'hasMore') === true;
    hilog.info(0x0001, TAG, '%{public}s ranking board=%{public}s page=%{public}d items=%{public}d more=%{public}s',
      this.meta.id, boardId, page, items.length, String(hasMore));
    return new SourcePage(items, hasMore);
  }

  async search(query: string, page: number): Promise<SourcePage> {
    const keyword: string = query.trim();
    if (keyword.length === 0) {
      return new SourcePage([], false);
    }
    if (JsSource.NO_SEARCH.includes(this.meta.id)) {
      throw new Error('「' + this.meta.name + '」不支持在线搜索，请在发现页浏览');
    }
    const raw: Object | null = await this.call('search', JSON.stringify([page, keyword]));
    return this.pageOf(raw);
  }

  private pageOf(raw: Object | null): SourcePage {
    const object: JsonObject | undefined = asObject(raw);
    let rows: Object[] | undefined = asArray(raw);
    if (rows === undefined) {
      rows = arrayField(object, 'items');
    }
    const items: Drama[] = [];
    const seen: Set<string> = new Set<string>();
    if (rows !== undefined) {
      for (const item of rows) {
        const drama: Drama | undefined = this.dramaOf(asObject(item));
        if (drama === undefined || seen.has(drama.id)) {
          continue;
        }
        seen.add(drama.id);
        items.push(drama);
        if (items.length >= 2000) {
          break;
        }
      }
    }
    const hasMore: boolean = object === undefined ? rows !== undefined && rows.length > 0 :
      (field(object, 'hasMore') === true || field(object, 'more') === true);
    return new SourcePage(items, hasMore);
  }

  async detail(dramaId: string): Promise<DramaDetail> {
    const cached: CachedDetail | undefined = this.details.get(dramaId);
    if (cached !== undefined) {
      return new DramaDetail(cached.drama, cached.episodes, '');
    }
    const sourceId: string = this.sourceIdOf(dramaId);
    const raw: Object | null = await this.call('detail', JSON.stringify([sourceId]));
    const object: JsonObject | undefined = asObject(raw);
    if (object === undefined) {
      throw new Error('站源未返回剧集详情');
    }
    const dramaRow: JsonObject | undefined = objectField(object, 'drama') ?? object;
    const drama: Drama | undefined = this.dramaOf(dramaRow);
    if (drama === undefined) {
      throw new Error('站源未返回剧集资料');
    }
    const rows: Object[] | undefined = arrayField(object, 'chapters');
    if (rows === undefined) {
      throw new Error('站源未返回分集目录');
    }
    const episodes: Episode[] = [];
    const chapters: Object[] = [];
    const seen: Set<string> = new Set<string>();
    let number: number = 0;
    for (const value of rows) {
      const chapter: JsonObject | undefined = asObject(value);
      if (chapter === undefined) {
        continue;
      }
      number++;
      const id: string = textField(chapter, 'id');
      const title: string = firstTextField(chapter, ['title', 'name'], '第 ' + number + ' 集');
      const duration: number = numberField(chapter, 'durationSeconds') > 0 ?
        numberField(chapter, 'durationSeconds') : numberField(chapter, 'duration');
      if (id.length > 0 && seen.has(id)) {
        continue;
      }
      if (id.length > 0) {
        seen.add(id);
      }
      episodes.push(new Episode(number, title, field(chapter, 'vip') === true,
        duration > 0 ? duration : 60, id));
      chapters.push(chapter as Object);
      if (episodes.length >= 10000) {
        break;
      }
    }
    if (episodes.length > 0) {
      drama.episodes = Math.max(drama.episodes, episodes.length);
    }
    this.details.set(dramaId, new CachedDetail(drama, episodes, chapters));
    hilog.info(0x0001, TAG, '%{public}s detail id=%{public}s chapters=%{public}d',
      this.meta.id, dramaId, episodes.length);
    return new DramaDetail(drama, episodes, '');
  }

  async resolvePlay(dramaId: string, episodeId: string, quality: string = '',
    onProgress?: (received: number, total: number) => void): Promise<PlayMedia> {
    const detail: DramaDetail = await this.detail(dramaId);
    const cached: CachedDetail | undefined = this.details.get(dramaId);
    if (cached === undefined) {
      throw new Error('站源详情缓存失效');
    }
    let index: number = 0;
    for (let cursor = 0; cursor < cached.chapters.length; cursor++) {
      const chapter: JsonObject | undefined = asObject(cached.chapters[cursor]);
      if (chapter !== undefined && textField(chapter, 'id') === episodeId) {
        index = cursor;
        break;
      }
    }
    const episode: Episode | undefined =
      detail.episodes.find((item: Episode) => item.id === episodeId);
    if (episode !== undefined) {
      index = Math.max(0, episode.number - 1);
    }
    if (cached.chapters.length === 0) {
      throw new Error('站源没有可播放分集');
    }
    const chapter: Object = cached.chapters[Math.min(index, cached.chapters.length - 1)];
    const task: MediaTask = new MediaTask(dramaId, detail.drama.title, chapter,
      index, cached.chapters.length);
    const raw: Object | null = await this.call('resolveMedia', JSON.stringify([task]));
    // 弹幕定位与播放解耦：模块未实现 danmakuIds 时静默视为无弹幕。
    let series: string = '';
    let video: string = '';
    try {
      const plan: JsonObject | undefined = asObject(
        await ModuleRuntime.instance.invoke(this.meta.id, 'danmakuIds', JSON.stringify([task])));
      series = textField(plan, 'series');
      video = textField(plan, 'video');
    } catch (error) {
      series = '';
      video = '';
    }
    hilog.info(0x0001, TAG, '%{public}s danmakuIds series=%{public}s video=%{public}s',
      this.meta.id, series, video);
    return await this.mediaOf(raw, detail.drama, series, video, quality, onProgress);
  }

  /** 按剧集与时间窗向站源检索真实弹幕。 */
  async danmaku(series: string, video: string, startMs: number, durationMs: number): Promise<DanmakuPage | null> {
    if (series.length === 0 || video.length === 0 || durationMs <= startMs) {
      return null;
    }
    let raw: Object | null = null;
    try {
      raw = await ModuleRuntime.instance.invoke(this.meta.id, 'danmaku',
        JSON.stringify([series, video, startMs, durationMs]));
    } catch (error) {
      hilog.warn(0x0001, TAG, '%{public}s danmaku %{public}s-%{public}s [%{public}d,%{public}d] failed: %{public}s',
        this.meta.id, series, video, startMs, durationMs, (error as Error).message);
      return null;
    }
    const object: JsonObject | undefined = asObject(raw);
    if (object === undefined) {
      hilog.warn(0x0001, TAG, '%{public}s danmaku empty reply %{public}s',
        this.meta.id, raw === null ? 'null' : JSON.stringify(raw).substring(0, 160));
      return null;
    }
    const items: DanmakuItem[] = [];
    const rows: Object[] | undefined = arrayField(object, 'items');
    if (rows !== undefined) {
      for (const value of rows) {
        const row: JsonObject | undefined = asObject(value);
        const text: string = textField(row, 'text');
        const timeMs: number = numberField(row, 'timeMs');
        if (text.length === 0 || timeMs < 0) {
          continue;
        }
        items.push(new DanmakuItem(textField(row, 'id'), text, timeMs));
        if (items.length >= 200) {
          break;
        }
      }
    }
    hilog.info(0x0001, TAG, '%{public}s danmaku %{public}s window=%{public}d items=%{public}d total=%{public}d next=%{public}d',
      this.meta.id, series, startMs, items.length, numberField(object, 'total'),
      numberField(object, 'nextMs'));
    if (items.length === 0) {
      hilog.warn(0x0001, TAG, '%{public}s danmaku empty raw=%{public}s', this.meta.id,
        JSON.stringify(raw).substring(0, 1400));
      return null;
    }
    return new DanmakuPage(textField(object, 'episodeId'), items,
      numberField(object, 'startMs'), numberField(object, 'nextMs'), numberField(object, 'total'));
  }

  private heightOf(label: string): number {
    const match: RegExpMatchArray | null = label.match(/(\d{3,4})/);
    return match === null ? 0 : Number(match[1]);
  }

  /** 优先精确档位；不可用时向下兼容到最接近的可用档位。 */
  private pickQuality(qualities: PlayQuality[], preferred: string): PlayQuality | undefined {
    if (qualities.length === 0) {
      return undefined;
    }
    if (preferred.length === 0) {
      // 自动档优先最高画质，标签无法解析高度时退回站源首个档位。
      let best: PlayQuality = qualities[0];
      let bestHeight: number = this.heightOf(best.label);
      for (const quality of qualities) {
        const height: number = this.heightOf(quality.label);
        if (height > bestHeight) {
          best = quality;
          bestHeight = height;
        }
      }
      return best;
    }
    for (const quality of qualities) {
      if (quality.label === preferred) {
        return quality;
      }
    }
    const target: number = this.heightOf(preferred);
    if (target <= 0) {
      return qualities[0];
    }
    let best: PlayQuality | undefined = undefined;
    let bestHeight: number = -1;
    let lowest: PlayQuality | undefined = undefined;
    let lowestHeight: number = Number.MAX_SAFE_INTEGER;
    for (const quality of qualities) {
      const height: number = this.heightOf(quality.label);
      if (height <= 0) {
        continue;
      }
      if (height < lowestHeight) {
        lowest = quality;
        lowestHeight = height;
      }
      if (height <= target && height > bestHeight) {
        best = quality;
        bestHeight = height;
      }
    }
    if (best !== undefined) {
      return best;
    }
    return lowest !== undefined ? lowest : qualities[0];
  }

  private qualityLabelOf(row: JsonObject | undefined, index: number): string {
    if (row !== undefined) {
      const text: string = firstTextField(row, ['qualityLabel', 'label', 'name']).trim();
      if (text.length > 0) {
        return text;
      }
      const definition: string = firstTextField(row, ['definition']).trim().toUpperCase();
      if (definition.length > 0) {
        return definition.endsWith('P') ? definition : definition + 'P';
      }
      const quality: number = numberField(row, 'quality');
      if (quality > 0) {
        return quality + 'P';
      }
      const height: number = numberField(row, 'height');
      if (height > 0) {
        return height + 'P';
      }
    }
    return '线路 ' + (index + 1);
  }

  private async mediaOf(raw: Object | null, drama: Drama, danmakuSeries: string,
    danmakuVideo: string, preferredQuality: string,
    onProgress?: (received: number, total: number) => void): Promise<PlayMedia> {
    const media: JsonObject | undefined = asObject(raw);
    if (media === undefined) {
      throw new Error('站源未返回播放信息');
    }
    const qualities: PlayQuality[] = [];
    let namedQuality: boolean = false;
    const rows: Object[] | undefined = arrayField(media, 'variants');
    if (rows !== undefined) {
      for (const item of rows) {
        const variant: JsonObject | undefined = asObject(item);
        if (variant === undefined) {
          continue;
        }
        const address: string = this.absolute(textField(variant, 'url'), '');
        if (address.length === 0) {
          continue;
        }
        const label: string = this.qualityLabelOf(variant, qualities.length);
        if (label.indexOf('线路 ') !== 0) {
          namedQuality = true;
        }
        let duplicated: boolean = false;
        for (const quality of qualities) {
          if (quality.label === label) {
            duplicated = true;
            break;
          }
        }
        if (duplicated) {
          continue;
        }
        qualities.push(new PlayQuality(label, address, textField(variant, 'cencKey')));
      }
    }
    // 没有任何清晰度命名的多线路只是镜像，保留首选一条。
    if (!namedQuality && qualities.length > 1) {
      qualities.splice(1, qualities.length - 1);
    }
    let url: string = this.absolute(textField(media, 'url'), '');
    let cencKey: string = textField(media, 'cencKey');
    if (url.length === 0 && qualities.length > 0) {
      url = qualities[0].url;
      cencKey = qualities[0].cencKey;
    }
    if (url.length === 0) {
      throw new Error('站源未返回有效播放地址，请刷新详情后重试');
    }
    let qualityLabel: string = qualities.length > 0 ? qualities[0].label : '';
    const chosen: PlayQuality | undefined = this.pickQuality(qualities, preferredQuality);
    if (chosen !== undefined) {
      url = chosen.url;
      cencKey = chosen.cencKey;
      qualityLabel = chosen.label;
    }
    const credentials: JsonObject | undefined = objectField(media, 'credentials');
    const referer: string = firstTextField(media, ['referer'],
      firstTextField(credentials, ['referer'], ''));
    const headers: Record<string, string> = {};
    headers['User-Agent'] = firstTextField(credentials, ['userAgent'], USER_AGENT);
    if (referer.length > 0) {
      headers['Referer'] = referer;
    }
    const origin: string = textField(credentials, 'origin');
    if (origin.length > 0) {
      headers['Origin'] = origin;
    }
    const cookie: string = textField(credentials, 'cookie');
    if (cookie.length > 0) {
      headers['Cookie'] = cookie;
    }
    if (headers['Referer'] === undefined || headers['Referer'].length === 0) {
      headers['Referer'] = this.siteOf(url);
    }
    if (cencKey.length > 0) {
      const localPath: string = await CencDecryptor.decrypt(url, headers, cencKey, onProgress);
      return new PlayMedia(url, headers, numberField(media, 'durationMs'), referer, localPath,
        danmakuSeries, danmakuVideo, qualities, qualityLabel);
    }
    return new PlayMedia(url, headers, numberField(media, 'durationMs'), referer, '',
      danmakuSeries, danmakuVideo, qualities, qualityLabel);
  }

  private dramaOf(row: JsonObject | undefined): Drama | undefined {
    if (row === undefined) {
      return undefined;
    }
    const sourceId: string = firstTextField(row, ['sourceId', 'source_id']);
    const rawId: string = textField(row, 'id');
    const title: string = firstTextField(row, ['title', 'name']);
    if (title.length === 0) {
      return undefined;
    }
    const id: string = rawId.length > 0 ? rawId :
      (sourceId.length > 0 ? this.meta.id + ':' + sourceId : '');
    if (id.length === 0) {
      return undefined;
    }
    const tags: string[] = this.tagList(row);
    const description: string = firstTextField(row, ['desc', 'intro', 'description', 'summary'], title);
    const cover: string = this.absolute(firstTextField(row,
      ['coverUrl', 'cover', 'cover_url', 'pic', 'poster', 'imageUrl', 'image', 'img',
        'thumbnail', 'thumb']), '');
    const episodes: number = Math.max(0, numberField(row, 'episodeCount') ||
      numberField(row, 'episode_count') || numberField(row, 'totalEpisode') ||
      numberField(row, 'chapterCount') || numberField(row, 'episodes'));
    const release: string = firstTextField(row, ['releaseStatus', 'status'], 'ongoing');
    const vip: boolean = field(row, 'vip') === true ||
      firstTextField(row, ['payType', 'pay_type']).toLowerCase() === 'vip';
    return new Drama(id, title, tags.length > 0 ? tags.slice(0, 3).join(' · ') :
      description.substring(0, 24), description, tags.length > 0 ? tags[0] : '短剧',
      tags, episodes, '', firstTextField(row, ['score', 'rating']),
      release === 'finished' ? 'finished' : 'ongoing',
      firstTextField(row, ['badge']), vip, PALETTE[this.hash(id) % PALETTE.length],
      this.meta.id, sourceId.length > 0 ? sourceId : this.sourceIdOf(id), cover);
  }

  private tagList(row: JsonObject): string[] {
    const tags: string[] = [];
    const rows: Object[] | undefined = arrayField(row, 'tags');
    if (rows !== undefined) {
      for (const value of rows) {
        const object: JsonObject | undefined = asObject(value);
        const tag: string = object === undefined ? asText(value).trim() :
          firstTextField(object, ['name', 'title', 'label', 'tag']);
        if (tag.length === 0 || tags.includes(tag) || tag.length > 24) {
          continue;
        }
        tags.push(tag);
        if (tags.length >= 24) {
          break;
        }
      }
    }
    return tags;
  }

  private absolute(value: string, site: string): string {
    const text: string = value.trim();
    if (text.length === 0) {
      return '';
    }
    if (text.indexOf('https://') === 0 || text.indexOf('http://') === 0) {
      return text;
    }
    if (text.indexOf('//') === 0) {
      return 'https:' + text;
    }
    if (site.length > 0 && text.indexOf('/') === 0) {
      return site + text;
    }
    return text;
  }

  private siteOf(address: string): string {
    const match: RegExpMatchArray | null = address.match(/^https?:\/\/[^\/]+/);
    return match === null ? '' : match[0] + '/';
  }

  private sourceIdOf(dramaId: string): string {
    const index: number = dramaId.indexOf(':');
    return index >= 0 ? dramaId.substring(index + 1) : dramaId;
  }

  private hash(text: string): number {
    let value: number = 2166136261;
    for (let index = 0; index < text.length; index++) {
      value = value ^ text.charCodeAt(index);
      value = Math.imul(value, 16777619);
    }
    return Math.abs(value);
  }
}
