import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'guoapp-feed';
const SEEN_LIMIT: number = 300;
const SEEN_TTL_MS: number = 7 * 24 * 60 * 60 * 1000;
const WEIGHT_LIMIT: number = 20;
const WEIGHT_KEY_LIMIT: number = 80;

/** 发现页推荐偏好与已推送记录：随主备份导出/导入，不改变原有备份字段。 */
export class FeedTaste {
  version: number = 1;
  /** seen 所属站源；每个站源独立一份。 */
  seenSourceId: string = '';
  /** dramaId -> 最近推送时间。 */
  seen: Record<string, number> = {};
  /** 题材 key -> 权重。 */
  genres: Record<string, number> = {};
  /** 标签 -> 权重。 */
  tags: Record<string, number> = {};
  /** 分类 -> 权重。 */
  categories: Record<string, number> = {};
  savedAt: number = 0;
}

/** 本地偏好文件：按站源隔离存储，不同站源互不影响。 */
class FeedTasteFile {
  version: number = 2;
  sources: Record<string, FeedTaste> = {};
}

export class FeedTasteStore {
  static readonly instance: FeedTasteStore = new FeedTasteStore();

  private static readonly STORE_NAME: string = 'guoapp_feed';
  private static readonly DATA_KEY: string = 'taste_v1';

  private prefs: preferences.Preferences | undefined = undefined;
  private file: FeedTasteFile = new FeedTasteFile();
  private data: FeedTaste = new FeedTaste();
  private sourceId: string = '';
  private initPromise: Promise<void> | undefined = undefined;
  private saveTimer: number = -1;

  init(context: common.UIAbilityContext | undefined, sourceId: string): Promise<void> {
    this.sourceId = sourceId;
    if (context === undefined) {
      this.ensureSource();
      return Promise.resolve();
    }
    if (this.initPromise === undefined) {
      this.initPromise = this.doInit(context);
    }
    return this.initPromise.then(() => {
      this.ensureSource();
    });
  }

  private async doInit(context: common.UIAbilityContext): Promise<void> {
    try {
      const options: preferences.Options = { name: FeedTasteStore.STORE_NAME };
      this.prefs = await preferences.getPreferences(context, options);
      const raw: string = this.prefs.getSync(FeedTasteStore.DATA_KEY, '') as string;
      if (raw.length > 0) {
        this.restore(raw);
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'load feed taste failed');
    }
  }

  /** 兼容旧的单站源格式：迁移为按站源隔离的文件。 */
  private restore(raw: string): void {
    const parsed: FeedTasteFile = JSON.parse(raw) as FeedTasteFile;
    if (parsed !== null && parsed !== undefined && parsed.version === 2 &&
      parsed.sources !== undefined && parsed.sources !== null) {
      this.file = this.normalizeFile(parsed);
      return;
    }
    const legacy: FeedTaste = JSON.parse(raw) as FeedTaste;
    if (legacy !== null && legacy !== undefined && legacy.version === 1) {
      const key: string = typeof legacy.seenSourceId === 'string' &&
        legacy.seenSourceId.length > 0 ? legacy.seenSourceId : this.sourceId;
      this.file = new FeedTasteFile();
      this.file.sources[key] = this.normalize(legacy);
    }
  }

  private normalizeFile(parsed: FeedTasteFile): FeedTasteFile {
    const file: FeedTasteFile = new FeedTasteFile();
    file.version = 2;
    for (const key of Object.keys(parsed.sources)) {
      file.sources[key] = this.normalize(parsed.sources[key]);
    }
    return file;
  }

  private ensureSource(): void {
    const existing: FeedTaste | undefined = this.file.sources[this.sourceId];
    if (existing === undefined) {
      const fresh: FeedTaste = new FeedTaste();
      fresh.seenSourceId = this.sourceId;
      this.file.sources[this.sourceId] = fresh;
      this.data = fresh;
    } else {
      existing.seenSourceId = this.sourceId;
      this.data = existing;
    }
    this.scheduleSave();
  }

  markSeen(ids: string[]): void {
    if (ids.length === 0) {
      return;
    }
    const now: number = Date.now();
    for (const id of ids) {
      this.data.seen[id] = now;
    }
    this.trimSeen();
    this.scheduleSave();
  }

  isSeen(id: string): boolean {
    const at: number | undefined = this.data.seen[id];
    if (at === undefined) {
      return false;
    }
    return Date.now() - at < SEEN_TTL_MS;
  }

  relaxSeen(): void {
    const keys: string[] = Object.keys(this.data.seen);
    if (keys.length === 0) {
      return;
    }
    keys.sort((a: string, b: string) => this.data.seen[a] - this.data.seen[b]);
    const remove: number = Math.ceil(keys.length / 2);
    const kept: Record<string, number> = {};
    for (let index = remove; index < keys.length; index++) {
      kept[keys[index]] = this.data.seen[keys[index]];
    }
    this.data.seen = kept;
    this.scheduleSave();
  }

  rewardGenre(key: string, weight: number): void {
    const map: Record<string, number> = this.copyMap(this.data.genres);
    this.bump(map, key, weight);
    this.data.genres = this.pruneWeights(map);
    this.scheduleSave();
  }

  rewardTags(tags: string[], weight: number): void {
    const map: Record<string, number> = this.copyMap(this.data.tags);
    for (const tag of tags) {
      this.bump(map, tag, weight);
    }
    this.data.tags = this.pruneWeights(map);
    this.scheduleSave();
  }

  rewardCategory(category: string, weight: number): void {
    const map: Record<string, number> = this.copyMap(this.data.categories);
    this.bump(map, category, weight);
    this.data.categories = this.pruneWeights(map);
    this.scheduleSave();
  }

  penalizeGenre(key: string, weight: number): void {
    const map: Record<string, number> = this.copyMap(this.data.genres);
    this.decay(map, key, weight);
    this.data.genres = this.pruneWeights(map);
    this.scheduleSave();
  }

  penalizeTags(tags: string[], weight: number): void {
    const map: Record<string, number> = this.copyMap(this.data.tags);
    for (const tag of tags) {
      this.decay(map, tag, weight);
    }
    this.data.tags = this.pruneWeights(map);
    this.scheduleSave();
  }

  penalizeCategory(category: string, weight: number): void {
    const map: Record<string, number> = this.copyMap(this.data.categories);
    this.decay(map, category, weight);
    this.data.categories = this.pruneWeights(map);
    this.scheduleSave();
  }

  genreWeight(key: string): number {
    return 1 + (this.data.genres[key] ?? 0);
  }

  genreScore(key: string): number {
    return this.data.genres[key] ?? 0;
  }

  tagScore(tags: string[]): number {
    let sum: number = 0;
    for (const tag of tags) {
      sum += this.data.tags[tag] ?? 0;
    }
    return sum;
  }

  categoryScore(category: string): number {
    return this.data.categories[category] ?? 0;
  }

  snapshot(): FeedTaste {
    const copy: FeedTaste = new FeedTaste();
    copy.version = 1;
    copy.seenSourceId = this.data.seenSourceId;
    copy.seen = this.copyMap(this.data.seen);
    copy.genres = this.copyMap(this.data.genres);
    copy.tags = this.copyMap(this.data.tags);
    copy.categories = this.copyMap(this.data.categories);
    copy.savedAt = Date.now();
    return copy;
  }

  importJson(raw: string): string {
    try {
      const parsed: FeedTaste = JSON.parse(raw) as FeedTaste;
      if (parsed === null || parsed === undefined || parsed.version !== 1) {
        return '偏好文件格式不正确';
      }
      const incoming: FeedTaste = this.normalize(parsed);
      const key: string = incoming.seenSourceId.length > 0 ?
        incoming.seenSourceId : this.sourceId;
      let target: FeedTaste | undefined = this.file.sources[key];
      if (target === undefined) {
        target = new FeedTaste();
        target.seenSourceId = key;
        this.file.sources[key] = target;
      }
      if (key === this.sourceId) {
        target.seen = incoming.seen;
        target.seenSourceId = this.sourceId;
      }
      target.genres = this.mergeWeights(target.genres, incoming.genres);
      target.tags = this.mergeWeights(target.tags, incoming.tags);
      target.categories = this.mergeWeights(target.categories, incoming.categories);
      target.savedAt = Date.now();
      this.data = this.file.sources[this.sourceId];
      this.scheduleSave();
      return '已导入推荐偏好';
    } catch (error) {
      return '偏好文件格式不正确';
    }
  }

  hasData(): boolean {
    return Object.keys(this.data.seen).length > 0 ||
      Object.keys(this.data.genres).length > 0 ||
      Object.keys(this.data.tags).length > 0 ||
      Object.keys(this.data.categories).length > 0;
  }

  summary(): string {
    const seen: number = Object.keys(this.data.seen).length;
    const genres: number = Object.keys(this.data.genres).length;
    return seen + ' 部已推送 · ' + genres + ' 个题材偏好';
  }

  clear(): void {
    this.file = new FeedTasteFile();
    this.data = new FeedTaste();
    this.data.seenSourceId = this.sourceId;
    this.file.sources[this.sourceId] = this.data;
    if (this.saveTimer >= 0) {
      clearTimeout(this.saveTimer);
      this.saveTimer = -1;
    }
    if (this.prefs !== undefined) {
      try {
        this.prefs.deleteSync(FeedTasteStore.DATA_KEY);
        this.prefs.flushSync();
      } catch (error) {
        hilog.warn(0x0001, TAG, 'clear feed taste failed');
      }
    }
  }

  private trimSeen(): void {
    const keys: string[] = Object.keys(this.data.seen);
    if (keys.length <= SEEN_LIMIT) {
      return;
    }
    keys.sort((a: string, b: string) => this.data.seen[a] - this.data.seen[b]);
    const kept: Record<string, number> = {};
    for (let index = keys.length - SEEN_LIMIT; index < keys.length; index++) {
      kept[keys[index]] = this.data.seen[keys[index]];
    }
    this.data.seen = kept;
  }

  private bump(map: Record<string, number>, key: string, weight: number): void {
    if (key.length === 0 || weight <= 0) {
      return;
    }
    const next: number = (map[key] ?? 0) + weight;
    map[key] = Math.min(WEIGHT_LIMIT, next);
  }

  private decay(map: Record<string, number>, key: string, weight: number): void {
    if (key.length === 0 || weight <= 0) {
      return;
    }
    const current: number | undefined = map[key];
    if (current === undefined) {
      return;
    }
    map[key] = Math.max(0, current - weight);
  }

  private pruneWeights(map: Record<string, number>): Record<string, number> {
    const keys: string[] = Object.keys(map);
    if (keys.length <= WEIGHT_KEY_LIMIT) {
      return map;
    }
    keys.sort((a: string, b: string) => map[b] - map[a]);
    const kept: Record<string, number> = {};
    for (let index = 0; index < WEIGHT_KEY_LIMIT; index++) {
      kept[keys[index]] = map[keys[index]];
    }
    return kept;
  }

  private mergeWeights(current: Record<string, number>, incoming: Record<string, number>): Record<string, number> {
    const merged: Record<string, number> = this.copyMap(current);
    for (const key of Object.keys(incoming)) {
      merged[key] = Math.min(WEIGHT_LIMIT, (merged[key] ?? 0) + incoming[key]);
    }
    return this.pruneWeights(merged);
  }

  private normalize(raw: FeedTaste): FeedTaste {
    const data: FeedTaste = new FeedTaste();
    data.version = 1;
    data.seenSourceId = typeof raw.seenSourceId === 'string' ? raw.seenSourceId : '';
    data.seen = this.readNumberMap(raw.seen, SEEN_LIMIT, 0, Number.MAX_SAFE_INTEGER);
    data.genres = this.readNumberMap(raw.genres, WEIGHT_KEY_LIMIT, 0, WEIGHT_LIMIT);
    data.tags = this.readNumberMap(raw.tags, WEIGHT_KEY_LIMIT, 0, WEIGHT_LIMIT);
    data.categories = this.readNumberMap(raw.categories, WEIGHT_KEY_LIMIT, 0, WEIGHT_LIMIT);
    data.savedAt = typeof raw.savedAt === 'number' ? raw.savedAt : 0;
    return data;
  }

  private readNumberMap(source: Record<string, number>, limit: number,
    min: number, max: number): Record<string, number> {
    const result: Record<string, number> = {};
    if (source === undefined || source === null) {
      return result;
    }
    for (const key of Object.keys(source)) {
      const value: number = source[key];
      if (typeof value === 'number' && Number.isFinite(value)) {
        result[key] = Math.max(min, Math.min(max, value));
      }
    }
    const keys: string[] = Object.keys(result);
    if (keys.length > limit) {
      keys.sort((a: string, b: string) => result[b] - result[a]);
      const kept: Record<string, number> = {};
      for (let index = 0; index < limit; index++) {
        kept[keys[index]] = result[keys[index]];
      }
      return kept;
    }
    return result;
  }

  private copyMap(source: Record<string, number>): Record<string, number> {
    const copy: Record<string, number> = {};
    for (const key of Object.keys(source)) {
      copy[key] = source[key];
    }
    return copy;
  }

  private scheduleSave(): void {
    if (this.prefs === undefined) {
      return;
    }
    if (this.saveTimer >= 0) {
      clearTimeout(this.saveTimer);
    }
    this.saveTimer = setTimeout(() => {
      this.flush();
    }, 400);
  }

  private flush(): void {
    this.saveTimer = -1;
    if (this.prefs === undefined) {
      return;
    }
    try {
      this.data.savedAt = Date.now();
      this.file.version = 2;
      this.prefs.putSync(FeedTasteStore.DATA_KEY, JSON.stringify(this.file));
      this.prefs.flushSync();
    } catch (error) {
      hilog.warn(0x0001, TAG, 'save feed taste failed');
    }
  }
}
