import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CategoryTab, Drama } from '../model/Models';

/** 首屏快照：冷启动先渲染，再后台刷新。 */
export class HomeSnapshot {
  sourceId: string = '';
  sourceName: string = '';
  tabId: string = '';
  tabs: CategoryTab[] = [];
  items: Drama[] = [];
  hasMore: boolean = false;
  savedAt: number = 0;
}

/** 主页目录的本地缓存（按站源保存最近一次成功结果）。 */
export class HomeCache {
  static readonly instance: HomeCache = new HomeCache();

  private static readonly STORE: string = 'guoapp_cache';
  private static readonly KEY: string = 'home_v1';

  private prefs: preferences.Preferences | undefined = undefined;
  private snapshot: HomeSnapshot | undefined = undefined;
  private initPromise: Promise<void> | undefined = undefined;
  private saveTimer: number = -1;
  private pending: HomeSnapshot | undefined = undefined;

  init(context: common.UIAbilityContext): Promise<void> {
    if (this.initPromise === undefined) {
      this.initPromise = this.doInit(context);
    }
    return this.initPromise;
  }

  private async doInit(context: common.UIAbilityContext): Promise<void> {
    try {
      const options: preferences.Options = { name: HomeCache.STORE };
      this.prefs = await preferences.getPreferences(context, options);
      const raw: string = this.prefs.getSync(HomeCache.KEY, '') as string;
      if (raw.length > 0) {
        this.snapshot = this.decode(raw);
      }
    } catch (error) {
      hilog.warn(0x0001, 'guoapp-cache', 'load home cache failed');
    }
  }

  get(): HomeSnapshot | undefined {
    return this.snapshot;
  }

  /** 清除首屏快照缓存。 */
  clear(): void {
    this.snapshot = undefined;
    this.pending = undefined;
    if (this.saveTimer >= 0) {
      clearTimeout(this.saveTimer);
      this.saveTimer = -1;
    }
    if (this.prefs !== undefined) {
      try {
        this.prefs.deleteSync(HomeCache.KEY);
        this.prefs.flushSync();
      } catch (error) {
        hilog.warn(0x0001, 'guoapp-cache', 'clear home cache failed');
      }
    }
  }

  save(sourceId: string, sourceName: string, tabId: string, tabs: CategoryTab[],
    items: Drama[], hasMore: boolean): void {
    if (sourceId.length === 0 || items.length === 0) {
      return;
    }
    const snapshot: HomeSnapshot = new HomeSnapshot();
    snapshot.sourceId = sourceId;
    snapshot.sourceName = sourceName;
    snapshot.tabId = tabId;
    snapshot.tabs = tabs;
    snapshot.items = items;
    snapshot.hasMore = hasMore;
    snapshot.savedAt = Date.now();
    this.snapshot = snapshot;
    this.pending = snapshot;
    if (this.saveTimer >= 0) {
      clearTimeout(this.saveTimer);
    }
    this.saveTimer = setTimeout(() => {
      this.flush();
    }, 400);
  }

  private flush(): void {
    this.saveTimer = -1;
    const snapshot: HomeSnapshot | undefined = this.pending;
    this.pending = undefined;
    if (snapshot === undefined || this.prefs === undefined) {
      return;
    }
    try {
      this.prefs.putSync(HomeCache.KEY, JSON.stringify(snapshot));
      this.prefs.flushSync();
    } catch (error) {
      hilog.warn(0x0001, 'guoapp-cache', 'save home cache failed');
    }
  }

  private decode(raw: string): HomeSnapshot | undefined {
    try {
      const parsed: HomeSnapshot = JSON.parse(raw) as HomeSnapshot;
      if (parsed === null || parsed === undefined || parsed.sourceId.length === 0) {
        return undefined;
      }
      const snapshot: HomeSnapshot = new HomeSnapshot();
      snapshot.sourceId = parsed.sourceId;
      snapshot.sourceName = parsed.sourceName ?? '';
      snapshot.tabId = parsed.tabId ?? '';
      snapshot.tabs = (parsed.tabs ?? []).map((tab: CategoryTab) =>
        new CategoryTab(tab.id, tab.label, tab.kind));
      snapshot.items = (parsed.items ?? []).map((item: Drama) => new Drama(item.id, item.title,
        item.subtitle, item.description, item.category, item.tags ?? [], item.episodes,
        item.views ?? '', item.score ?? '', item.releaseStatus ?? '', item.badge ?? '',
        item.vip === true, item.colors ?? [], item.source ?? '', item.sourceId ?? '', item.cover ?? ''));
      snapshot.hasMore = parsed.hasMore === true;
      snapshot.savedAt = parsed.savedAt ?? 0;
      return snapshot;
    } catch (error) {
      return undefined;
    }
  }
}
