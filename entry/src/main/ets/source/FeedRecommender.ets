import { common } from '@kit.AbilityKit';
import { CategoryTab, Drama } from '../model/Models';
import { SourcePage } from './SourceTypes';
import { SourceManager } from './SourceManager';
import { FeedTasteStore } from './FeedTasteStore';
import { FeedPoolCache } from './FeedPoolCache';
import { Diary } from '../store/Diary';

const TAG: string = 'guoapp-feed';
const RECOMMEND_MAX_PAGE: number = 8;
const RANK_MAX_PAGE: number = 3;
const GENRE_MAX_ATTEMPTS: number = 5;
const POOL_TARGET: number = 60;
const PREFETCH_ROUNDS: number = 4;

const LANE_RANK: number = 0;
const LANE_RECOMMEND: number = 1;
const LANE_GENRE: number = 2;
const LANE_ALL: number = 3;
const LANE_COUNT: number = 4;

/**
 * 发现页推荐引擎：站源推荐流 + 各榜单 + 偏好加权随机题材页 + 兜底全部页，
 * 本地偏好打分后无放回洗牌，配合已推送记录与候选池缓存实现随机、不重复、有偏好。
 */
export class FeedRecommender {
  static readonly instance: FeedRecommender = new FeedRecommender();

  private pool: Drama[] = [];
  private origins: Map<string, string> = new Map<string, string>();
  private tabs: CategoryTab[] = [];
  private recommendTab: CategoryTab | undefined = undefined;
  private allTab: CategoryTab | undefined = undefined;
  private ranks: CategoryTab[] = [];
  private genres: CategoryTab[] = [];
  private recommendPage: number = 1;
  private recommendDone: boolean = false;
  private allPage: number = 1;
  private allDone: boolean = false;
  private rankPages: Map<string, number> = new Map<string, number>();
  private rankCursor: number = 0;
  private genrePages: Map<string, number> = new Map<string, number>();
  private genreAttempts: number = 0;
  private lane: number = 0;
  private cacheLoaded: boolean = false;
  private prefetching: boolean = false;
  private ready: Promise<void> = Promise.resolve();
  private sourceId: string = '';

  init(context: common.UIAbilityContext | undefined): Promise<void> {
    const sourceId: string = SourceManager.instance.activeId;
    if (this.sourceId.length > 0 && this.sourceId !== sourceId) {
      this.reset();
    }
    this.sourceId = sourceId;
    this.ready = FeedTasteStore.instance.init(context, sourceId).then(() => {
      return FeedPoolCache.instance.init(context, sourceId);
    });
    return this.ready;
  }

  reset(): void {
    this.pool = [];
    this.origins.clear();
    this.tabs = [];
    this.recommendTab = undefined;
    this.allTab = undefined;
    this.ranks = [];
    this.genres = [];
    this.recommendPage = 1;
    this.recommendDone = false;
    this.allPage = 1;
    this.allDone = false;
    this.rankPages.clear();
    this.rankCursor = 0;
    this.genrePages.clear();
    this.genreAttempts = 0;
    this.lane = 0;
    this.cacheLoaded = false;
    this.sourceId = SourceManager.instance.activeId;
    FeedTasteStore.instance.init(undefined, this.sourceId);
  }

  clear(): void {
    FeedTasteStore.instance.clear();
    FeedPoolCache.instance.clear();
    this.reset();
  }

  hasMore(): boolean {
    return !this.recommendDone || !this.allDone || this.pool.length > 0 ||
      this.genreAttempts < GENRE_MAX_ATTEMPTS || this.rankAvailable();
  }

  async next(count: number): Promise<Drama[]> {
    if (count <= 0) {
      return [];
    }
    try {
      await this.ready;
      await this.ensureCache();
      if (this.freshCount() >= count) {
        return this.take(count);
      }
      await this.ensureTabs();
      let attempts: number = 0;
      while (this.pool.length < count && attempts < 12) {
        const added: number = await this.refillOne();
        attempts++;
        if (added === 0 && this.exhausted()) {
          break;
        }
      }
      return this.take(count);
    } catch (error) {
      Diary.instance.warn(TAG, 'next failed: ' + (error as Error).message);
      return [];
    }
  }

  /** 用户打开播放 / 追剧时强化对应题材、榜单、标签与分类。 */
  noteOpen(drama: Drama, followed: boolean): void {
    const weight: number = followed ? 2 : 1;
    const origin: string | undefined = this.origins.get(drama.id);
    if (origin !== undefined && origin.length > 0) {
      FeedTasteStore.instance.rewardGenre(origin, followed ? 4 : 2);
    }
    FeedTasteStore.instance.rewardTags(drama.tags, weight);
    FeedTasteStore.instance.rewardCategory(drama.category, weight);
    Diary.instance.info(TAG, 'reward ' + drama.id + ' followed=' + followed +
      ' origin=' + (origin === undefined ? '' : origin));
  }

  /** 停留时间足够长视为喜欢：强化来源与标签；过久额外加权。 */
  noteWatch(drama: Drama, dwellMs: number): void {
    const weight: number = dwellMs >= 45000 ? 2 : 1;
    const origin: string | undefined = this.origins.get(drama.id);
    if (origin !== undefined && origin.length > 0) {
      FeedTasteStore.instance.rewardGenre(origin, weight * 2);
    }
    FeedTasteStore.instance.rewardTags(drama.tags, weight);
    FeedTasteStore.instance.rewardCategory(drama.category, weight);
    Diary.instance.info(TAG, 'watch ' + drama.id + ' dwell=' + dwellMs);
  }

  /** 快速划过视为不感兴趣：降低来源、标签与分类权重。 */
  noteSkip(drama: Drama): void {
    const origin: string | undefined = this.origins.get(drama.id);
    if (origin !== undefined && origin.length > 0) {
      FeedTasteStore.instance.penalizeGenre(origin, 1);
    }
    FeedTasteStore.instance.penalizeTags(drama.tags, 1);
    FeedTasteStore.instance.penalizeCategory(drama.category, 1);
    Diary.instance.info(TAG, 'skip ' + drama.id);
  }

  private async ensureCache(): Promise<void> {
    if (this.cacheLoaded) {
      return;
    }
    this.cacheLoaded = true;
    const entry = FeedPoolCache.instance.load(this.sourceId);
    if (entry.items.length === 0) {
      return;
    }
    this.addItems(entry.items, '');
    for (const key of Object.keys(entry.origins)) {
      if (!this.origins.has(key)) {
        this.origins.set(key, entry.origins[key]);
      }
    }
    Diary.instance.info(TAG, 'pool restored=' + entry.items.length);
  }

  private freshCount(): number {
    let count: number = 0;
    for (const item of this.pool) {
      if (!FeedTasteStore.instance.isSeen(item.id)) {
        count++;
      }
    }
    return count;
  }

  private async ensureTabs(): Promise<void> {
    if (this.tabs.length > 0) {
      return;
    }
    const tabs: CategoryTab[] = await SourceManager.instance.categories();
    if (tabs.length === 0) {
      return;
    }
    this.tabs = tabs.slice();
    this.recommendTab = tabs.find((tab: CategoryTab) => tab.kind === 'recommend') ??
      tabs.find((tab: CategoryTab) => tab.id === 'home') ?? tabs[0];
    this.allTab = tabs.find((tab: CategoryTab) => tab.kind === 'all') ??
      tabs.find((tab: CategoryTab) => tab.id === '') ?? this.recommendTab;
    this.genres = tabs.filter((tab: CategoryTab) => tab.kind === 'genre');
    const ranks: CategoryTab[] = tabs.filter((tab: CategoryTab) => tab.kind === 'rank');
    ranks.sort((left: CategoryTab, right: CategoryTab) =>
      FeedTasteStore.instance.genreWeight(right.label) -
        FeedTasteStore.instance.genreWeight(left.label));
    this.ranks = ranks;
    Diary.instance.info(TAG, 'tabs ranks=' + this.ranks.length + ' genres=' + this.genres.length);
  }

  private async refillOne(): Promise<number> {
    for (let step = 0; step < LANE_COUNT; step++) {
      const lane: number = this.lane;
      this.lane = (this.lane + 1) % LANE_COUNT;
      const added: number = await this.refillLane(lane);
      if (added > 0) {
        return added;
      }
    }
    return 0;
  }

  private async refillLane(lane: number): Promise<number> {
    if (lane === LANE_RANK) {
      return this.refillRank();
    }
    if (lane === LANE_RECOMMEND) {
      return this.refillRecommend();
    }
    if (lane === LANE_GENRE) {
      return this.refillGenre();
    }
    return this.refillAll();
  }

  /** 所有榜单轮询取页，保证每个榜单都有内容进入候选池。 */
  private async refillRank(): Promise<number> {
    if (this.ranks.length === 0) {
      return 0;
    }
    for (let checked = 0; checked < this.ranks.length; checked++) {
      const tab: CategoryTab = this.ranks[this.rankCursor % this.ranks.length];
      this.rankCursor++;
      const pageNo: number = (this.rankPages.get(tab.id) ?? 0) + 1;
      if (pageNo > RANK_MAX_PAGE) {
        continue;
      }
      try {
        const page: SourcePage = await SourceManager.instance.catalog(tab.id, pageNo, false);
        this.rankPages.set(tab.id, page.hasMore ? pageNo : RANK_MAX_PAGE);
        const added: number = this.addItems(page.items, tab.label);
        Diary.instance.info(TAG, 'rank=' + tab.label + ' page=' + pageNo +
          ' items=' + page.items.length + ' added=' + added);
        return added;
      } catch (error) {
        this.rankPages.set(tab.id, RANK_MAX_PAGE);
        Diary.instance.warn(TAG, 'rank ' + tab.label + ' failed: ' +
          (error as Error).message);
      }
    }
    return 0;
  }

  private async refillRecommend(): Promise<number> {
    if (this.recommendDone || this.recommendPage > RECOMMEND_MAX_PAGE ||
      this.recommendTab === undefined) {
      return 0;
    }
    try {
      const page: SourcePage = await SourceManager.instance.catalog(this.recommendTab.id,
        this.recommendPage, false);
      this.recommendPage++;
      if (!page.hasMore) {
        this.recommendDone = true;
      }
      const added: number = this.addItems(page.items, '');
      Diary.instance.info(TAG, 'recommend page=' + (this.recommendPage - 1) +
        ' items=' + page.items.length + ' added=' + added);
      return added;
    } catch (error) {
      this.recommendDone = true;
      Diary.instance.warn(TAG, 'recommend failed: ' + (error as Error).message);
      return 0;
    }
  }

  private async refillGenre(): Promise<number> {
    if (this.genres.length === 0 || this.genreAttempts >= GENRE_MAX_ATTEMPTS) {
      return 0;
    }
    this.genreAttempts++;
    const tab: CategoryTab | undefined = this.pickGenre();
    if (tab === undefined) {
      return 0;
    }
    const pageNo: number = (this.genrePages.get(tab.id) ?? 0) + 1;
    this.genrePages.set(tab.id, pageNo);
    try {
      const page: SourcePage = await SourceManager.instance.catalog(tab.id, pageNo, false);
      const added: number = this.addItems(page.items, tab.label);
      Diary.instance.info(TAG, 'genre=' + tab.label + ' page=' + pageNo +
        ' items=' + page.items.length + ' added=' + added);
      return added;
    } catch (error) {
      Diary.instance.warn(TAG, 'genre ' + tab.label + ' failed: ' +
        (error as Error).message);
      return 0;
    }
  }

  private async refillAll(): Promise<number> {
    if (this.allDone || this.allTab === undefined) {
      return 0;
    }
    try {
      const page: SourcePage = await SourceManager.instance.catalog(this.allTab.id,
        this.allPage, false);
      this.allPage++;
      if (!page.hasMore) {
        this.allDone = true;
      }
      const added: number = this.addItems(page.items, '');
      Diary.instance.info(TAG, 'all page=' + (this.allPage - 1) +
        ' items=' + page.items.length + ' added=' + added);
      return added;
    } catch (error) {
      this.allDone = true;
      Diary.instance.warn(TAG, 'all failed: ' + (error as Error).message);
      return 0;
    }
  }

  private addItems(items: Drama[], origin: string): number {
    let added: number = 0;
    for (const item of items) {
      if (origin.length > 0) {
        this.origins.set(item.id, origin);
      }
      if (this.pool.some((known: Drama) => known.id === item.id)) {
        continue;
      }
      this.pool.push(item);
      added++;
    }
    return added;
  }

  private pickGenre(): CategoryTab | undefined {
    if (this.genres.length === 0) {
      return undefined;
    }
    const weights: number[] = [];
    let total: number = 0;
    for (const tab of this.genres) {
      const weight: number = FeedTasteStore.instance.genreWeight(tab.id);
      weights.push(weight);
      total += weight;
    }
    let point: number = Math.random() * total;
    for (let index = 0; index < this.genres.length; index++) {
      point -= weights[index];
      if (point <= 0) {
        return this.genres[index];
      }
    }
    return this.genres[this.genres.length - 1];
  }

  private take(count: number): Drama[] {
    if (this.pool.length === 0) {
      return [];
    }
    let fresh: Drama[] = this.pool.filter((item: Drama) =>
      !FeedTasteStore.instance.isSeen(item.id));
    if (fresh.length < 8 && this.pool.length > 0) {
      FeedTasteStore.instance.relaxSeen();
      fresh = this.pool.filter((item: Drama) =>
        !FeedTasteStore.instance.isSeen(item.id));
    }
    if (fresh.length === 0) {
      return [];
    }
    fresh.sort((a: Drama, b: Drama) => this.score(b) - this.score(a));
    const batch: Drama[] = fresh.slice(0, count);
    const ids: Set<string> = new Set<string>();
    const batchIds: string[] = [];
    for (const item of batch) {
      ids.add(item.id);
      batchIds.push(item.id);
    }
    this.pool = this.pool.filter((item: Drama) => !ids.has(item.id));
    FeedTasteStore.instance.markSeen(batchIds);
    FeedPoolCache.instance.save(this.sourceId, this.pool, this.origins);
    Diary.instance.info(TAG, 'serve=' + batch.length + ' pool=' + this.pool.length +
      ' origins=' + this.origins.size);
    this.schedulePrefetch();
    return batch;
  }

  /** 后台把候选池补到目标规模，让下次冷启动有足够本地旧数据可用。 */
  private schedulePrefetch(): void {
    if (this.prefetching || this.pool.length >= POOL_TARGET) {
      return;
    }
    this.prefetching = true;
    const source: string = this.sourceId;
    const run = async (): Promise<void> => {
      let rounds: number = 0;
      while (this.pool.length < POOL_TARGET && rounds < PREFETCH_ROUNDS &&
        this.sourceId === source) {
        const added: number = await this.refillOne();
        rounds++;
        if (added === 0 && this.exhausted()) {
          break;
        }
      }
      FeedPoolCache.instance.save(this.sourceId, this.pool, this.origins);
      this.prefetching = false;
    };
    run().catch((error: Error) => {
      this.prefetching = false;
      Diary.instance.warn(TAG, 'prefetch failed: ' + error.message);
    });
  }

  private score(drama: Drama): number {
    const origin: string | undefined = this.origins.get(drama.id);
    const genreScore: number = origin === undefined ? 0 :
      FeedTasteStore.instance.genreScore(origin);
    const tagScore: number = FeedTasteStore.instance.tagScore(drama.tags);
    const categoryScore: number = FeedTasteStore.instance.categoryScore(drama.category);
    const pref: number = Math.min(1,
      (genreScore * 0.8 + tagScore * 0.4 + categoryScore * 0.2) / 6);
    return Math.random() + pref * 0.8;
  }

  private rankAvailable(): boolean {
    for (const tab of this.ranks) {
      if ((this.rankPages.get(tab.id) ?? 0) < RANK_MAX_PAGE) {
        return true;
      }
    }
    return false;
  }

  private exhausted(): boolean {
    return this.recommendDone && this.allDone &&
      this.genreAttempts >= GENRE_MAX_ATTEMPTS && !this.rankAvailable();
  }
}
