import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Drama } from '../model/Models';

const TAG: string = 'guoapp-feed';
const STORE_NAME: string = 'guoapp_feed_pool';
const DATA_KEY: string = 'pool_v1';
const MAX_ITEMS: number = 150;
const MAX_ORIGINS: number = 300;
const TTL_MS: number = 7 * 24 * 60 * 60 * 1000;

class PoolCacheData {
  version: number = 1;
  sourceId: string = '';
  savedAt: number = 0;
  items: Drama[] = [];
  origins: Record<string, string> = {};
}

export class FeedPoolEntry {
  items: Drama[] = [];
  origins: Record<string, string> = {};
}

/** 发现页候选池缓存：冷启动先复用上次未推送的候选，减少请求并扩大偏好池。 */
export class FeedPoolCache {
  static readonly instance: FeedPoolCache = new FeedPoolCache();

  private prefs: preferences.Preferences | undefined = undefined;
  private initPromise: Promise<void> | undefined = undefined;
  private sourceId: string = '';
  private saveTimer: number = -1;
  private pendingItems: Drama[] = [];
  private pendingOrigins: Record<string, string> = {};

  init(context: common.UIAbilityContext | undefined, sourceId: string): Promise<void> {
    this.sourceId = sourceId;
    if (context === undefined || this.initPromise !== undefined) {
      return this.initPromise === undefined ? Promise.resolve() : this.initPromise;
    }
    this.initPromise = this.doInit(context);
    return this.initPromise;
  }

  private async doInit(context: common.UIAbilityContext): Promise<void> {
    try {
      const options: preferences.Options = { name: STORE_NAME };
      this.prefs = await preferences.getPreferences(context, options);
    } catch (error) {
      hilog.warn(0x0001, TAG, 'load feed pool failed');
    }
  }

  load(sourceId: string): FeedPoolEntry {
    const entry: FeedPoolEntry = new FeedPoolEntry();
    if (this.prefs === undefined) {
      return entry;
    }
    try {
      const raw: string = this.prefs.getSync(DATA_KEY, '') as string;
      if (raw.length === 0) {
        return entry;
      }
      const parsed: PoolCacheData = JSON.parse(raw) as PoolCacheData;
      if (parsed === null || parsed === undefined || parsed.version !== 1) {
        return entry;
      }
      if (parsed.sourceId !== sourceId) {
        return entry;
      }
      if (typeof parsed.savedAt === 'number' && Date.now() - parsed.savedAt > TTL_MS) {
        return entry;
      }
      const rows: Drama[] = Array.isArray(parsed.items) ? parsed.items : [];
      for (const row of rows) {
        const drama: Drama | undefined = FeedPoolCache.readDrama(row);
        if (drama === undefined) {
          continue;
        }
        entry.items.push(drama);
        if (entry.items.length >= MAX_ITEMS) {
          break;
        }
      }
      const origins: Record<string, string> = parsed.origins ?? {};
      for (const key of Object.keys(origins)) {
        const value: string = origins[key];
        if (typeof value === 'string' && value.length > 0) {
          entry.origins[key] = value;
        }
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'read feed pool failed');
    }
    return entry;
  }

  save(sourceId: string, items: Drama[], origins: Map<string, string>): void {
    if (this.prefs === undefined) {
      return;
    }
    this.sourceId = sourceId;
    this.pendingItems = items.slice(0, MAX_ITEMS);
    const pending: Record<string, string> = {};
    let count: number = 0;
    this.pendingItems.forEach((item: Drama) => {
      const origin: string | undefined = origins.get(item.id);
      if (origin !== undefined && origin.length > 0 && count < MAX_ORIGINS) {
        pending[item.id] = origin;
        count++;
      }
    });
    this.pendingOrigins = pending;
    this.scheduleSave();
  }

  clear(): void {
    if (this.saveTimer >= 0) {
      clearTimeout(this.saveTimer);
      this.saveTimer = -1;
    }
    this.pendingItems = [];
    this.pendingOrigins = {};
    if (this.prefs === undefined) {
      return;
    }
    try {
      this.prefs.deleteSync(DATA_KEY);
      this.prefs.flushSync();
    } catch (error) {
      hilog.warn(0x0001, TAG, 'clear feed pool failed');
    }
  }

  private scheduleSave(): void {
    if (this.saveTimer >= 0) {
      clearTimeout(this.saveTimer);
    }
    this.saveTimer = setTimeout(() => {
      this.flush();
    }, 800);
  }

  private flush(): void {
    this.saveTimer = -1;
    if (this.prefs === undefined) {
      return;
    }
    try {
      const data: PoolCacheData = new PoolCacheData();
      data.version = 1;
      data.sourceId = this.sourceId;
      data.savedAt = Date.now();
      data.items = this.pendingItems;
      data.origins = this.pendingOrigins;
      this.prefs.putSync(DATA_KEY, JSON.stringify(data));
      this.prefs.flushSync();
    } catch (error) {
      hilog.warn(0x0001, TAG, 'save feed pool failed');
    }
  }

  private static readDrama(row: Drama): Drama | undefined {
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
}
