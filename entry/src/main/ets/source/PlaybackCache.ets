import { fileIo } from '@kit.CoreFileKit';
import { AppContext, AppStore } from '../store/AppStore';
import { Diary } from '../store/Diary';

const FOLDER: string = '/cenc';
const GRACE_SECONDS: number = 15 * 60;
const GB: number = 1024 * 1024 * 1024;

class CacheFile {
  path: string;
  size: number;
  mtime: number;

  constructor(path: string, size: number, mtime: number) {
    this.path = path;
    this.size = size;
    this.mtime = mtime;
  }
}

/** 在线播放解密缓存（cache/cenc）：独立统计、清理与容量上限，不影响下载与封面。 */
export class PlaybackCache {
  static readonly instance: PlaybackCache = new PlaybackCache();

  private activePath: string = '';

  setActive(path: string): void {
    this.activePath = path;
  }

  clearActive(path: string): void {
    if (this.activePath === path) {
      this.activePath = '';
    }
  }

  sizeBytes(): number {
    const files: CacheFile[] = this.list();
    let total: number = 0;
    for (const file of files) {
      total += file.size;
    }
    return total;
  }

  sizeText(): string {
    const bytes: number = this.sizeBytes();
    if (bytes >= GB) {
      return (bytes / GB).toFixed(2) + ' GB';
    }
    if (bytes >= 1024 * 1024) {
      return (bytes / (1024 * 1024)).toFixed(1) + ' MB';
    }
    return Math.max(0, bytes / 1024).toFixed(1) + ' KB';
  }

  /** 清空播放缓存；正在播放的文件保留，避免中断当前视频。 */
  clear(): string {
    const files: CacheFile[] = this.list();
    let removed: number = 0;
    for (const file of files) {
      if (file.path === this.activePath) {
        continue;
      }
      try {
        fileIo.unlinkSync(file.path);
        removed++;
      } catch (error) {
        // 文件已被系统回收或占用时忽略
      }
    }
    Diary.instance.info('cache', 'clear playback cache files=' + removed);
    return removed > 0 ? '已清理播放缓存' : '播放缓存已为空';
  }

  /** 超出用户设置的上限时，按最近修改时间删除较早的文件。 */
  enforceLimit(): void {
    const configured: number = AppStore.instance.data.settings.playbackCacheLimitGb;
    const limitGb: number = Math.max(1, Math.min(10,
      Number.isFinite(configured) ? configured : 3));
    const limit: number = limitGb * GB;
    const files: CacheFile[] = this.list();
    let total: number = 0;
    for (const file of files) {
      total += file.size;
    }
    if (total <= limit) {
      return;
    }
    files.sort((a: CacheFile, b: CacheFile) => a.mtime - b.mtime);
    const now: number = Math.floor(Date.now() / 1000);
    let removed: number = 0;
    for (const file of files) {
      if (total <= limit) {
        break;
      }
      if (file.path === this.activePath) {
        continue;
      }
      if (now - file.mtime < GRACE_SECONDS) {
        continue;
      }
      try {
        fileIo.unlinkSync(file.path);
        total -= file.size;
        removed++;
      } catch (error) {
        // 删除失败时继续处理下一个
      }
    }
    if (removed > 0) {
      Diary.instance.info('cache', 'auto trim playback cache files=' + removed +
        ' remain=' + total);
    }
  }

  private folder(): string {
    const context = AppContext.context;
    return context === undefined ? '' : context.cacheDir + FOLDER;
  }

  private list(): CacheFile[] {
    const dir: string = this.folder();
    if (dir.length === 0) {
      return [];
    }
    const result: CacheFile[] = [];
    let names: string[] = [];
    try {
      names = fileIo.listFileSync(dir);
    } catch (error) {
      return result;
    }
    for (const name of names) {
      if (!name.endsWith('.mp4')) {
        continue;
      }
      const path: string = dir + '/' + name;
      try {
        const stat: fileIo.Stat = fileIo.statSync(path);
        if (stat.size > 0) {
          result.push(new CacheFile(path, stat.size, stat.mtime));
        }
      } catch (error) {
        // 文件在扫描过程中被删除时忽略
      }
    }
    return result;
  }
}
