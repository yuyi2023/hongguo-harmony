import { http } from '@kit.NetworkKit';
import { preferences } from '@kit.ArkData';
import { fileIo, fileShare, fileUri } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { connection } from '@kit.NetworkKit';
import { AppContext, AppStorageKeys, AppStore } from '../store/AppStore';
import { Diary } from '../store/Diary';
import { Episode } from '../model/Models';
import { HttpClient } from '../source/HttpClient';
import { SourceManager } from '../source/SourceManager';
import { DanmakuPage, PlayMedia } from '../source/SourceTypes';

const TAG: string = 'guoapp-download';
const STORE_NAME: string = 'guoapp_downloads';
const DATA_KEY: string = 'tasks_v1';

export class DownloadTask {
  id: string;
  dramaId: string;
  dramaTitle: string;
  episode: number;
  episodeTitle: string;
  quality: string;
  status: string; // queued | downloading | paused | done | error
  received: number;
  total: number;
  path: string;
  error: string;
  updatedAt: number;
  cover: string;
  sourceId: string = '';
  useSourceFolder: boolean = false;
  danmakuPath: string = '';

  constructor(id: string, dramaId: string, dramaTitle: string, episode: number,
    episodeTitle: string, quality: string, status: string, received: number, total: number,
    path: string, error: string, updatedAt: number, cover: string = '') {
    this.id = id;
    this.dramaId = dramaId;
    this.dramaTitle = dramaTitle;
    this.episode = episode;
    this.episodeTitle = episodeTitle;
    this.quality = quality;
    this.status = status;
    this.received = received;
    this.total = total;
    this.path = path;
    this.error = error;
    this.updatedAt = updatedAt;
    this.cover = cover;
  }

  progress(): number {
    if (this.status === 'done') {
      return 1;
    }
    if (this.total <= 0) {
      return 0;
    }
    return Math.max(0, Math.min(1, this.received / this.total));
  }
}

class StoredTask {
  id: string = '';
  dramaId: string = '';
  dramaTitle: string = '';
  episode: number = 1;
  episodeTitle: string = '';
  quality: string = '';
  status: string = 'paused';
  received: number = 0;
  total: number = 0;
  path: string = '';
  error: string = '';
  updatedAt: number = 0;
  cover: string = '';
  sourceId: string = '';
  useSourceFolder: boolean = false;
  danmakuPath: string = '';
}

/** 单个并发下载任务持有的请求、文件与临时状态。 */
class DownloadJob {
  task: DownloadTask;
  request: http.HttpRequest | undefined = undefined;
  file: fileIo.File | undefined = undefined;
  closed: boolean = false;

  constructor(task: DownloadTask) {
    this.task = task;
  }

  closeFile(): void {
    if (this.file !== undefined) {
      try {
        fileIo.closeSync(this.file);
      } catch (error) {
      }
      this.file = undefined;
    }
  }

  destroy(): void {
    this.closed = true;
    this.closeFile();
    const request: http.HttpRequest | undefined = this.request;
    this.request = undefined;
    if (request !== undefined) {
      try {
        request.destroy();
      } catch (error) {
      }
    }
  }
}

/**
 * 离线下载：维护任务队列、进度与本地文件。
 * 直链 mp4 使用流式写入并支持 Range 断点；红果 CENC 复用取流解密后复制到下载目录。
 */
export class DownloadManager {
  static readonly instance: DownloadManager = new DownloadManager();

  static formatSize(bytes: number): string {
    if (bytes <= 0) {
      return '';
    }
    if (bytes < 1024 * 1024) {
      return (bytes / 1024).toFixed(0) + ' KB';
    }
    return (bytes / 1024 / 1024).toFixed(1) + ' MB';
  }

  tasks: DownloadTask[] = [];
  initialized: boolean = false;

  private prefs: preferences.Preferences | undefined = undefined;
  private jobs: Map<string, DownloadJob> = new Map<string, DownloadJob>();
  private lastNotifyAt: number = 0;
  /** 已解析的外部下载目录（可能是所选目录下的「鸿果短剧」子目录）。 */
  private resolvedExternal: string = '';
  private changingDirectory: boolean = false;

  async init(): Promise<void> {
    if (this.initialized) {
      return;
    }
    this.initialized = true;
    const context = AppContext.context;
    if (context === undefined) {
      return;
    }
    try {
      const options: preferences.Options = { name: STORE_NAME };
      this.prefs = await preferences.getPreferences(context, options);
      const raw: string = this.prefs.getSync(DATA_KEY, '') as string;
      if (raw.length > 0) {
        this.restore(raw);
      }
    } catch (error) {
      hilog.error(0x0001, TAG, 'load downloads failed: %{public}s', JSON.stringify(error));
    }
    for (const task of this.tasks) {
      if (task.status === 'downloading') {
        task.status = 'paused';
      }
    }
    // 重启后重新激活用户选择的下载目录授权，否则外部目录会写入失败。
    const external: string = AppStore.instance.data.settings.downloadDirectory;
    if (external.length > 0) {
      try {
        const policy: fileShare.PolicyInfo = {
          uri: external,
          operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
        };
        await fileShare.activatePermission([policy]);
        hilog.info(0x0001, TAG, 'activated download dir permission');
      } catch (error) {
        hilog.warn(0x0001, TAG, 'activate download dir failed: %{public}s',
          (error as BusinessError).message);
      }
    }
    this.notify();
    this.pump();
  }

  private restore(raw: string): void {
    try {
      const rows: StoredTask[] = JSON.parse(raw) as StoredTask[];
      this.tasks = [];
      for (const row of rows) {
        const task: DownloadTask = new DownloadTask(row.id, row.dramaId, row.dramaTitle,
          row.episode, row.episodeTitle, row.quality, row.status, row.received, row.total,
          row.path, row.error, row.updatedAt, row.cover ?? '');
        task.sourceId = row.sourceId ?? '';
        task.useSourceFolder = row.useSourceFolder ?? false;
        task.danmakuPath = row.danmakuPath ?? '';
        this.tasks.push(task);
      }
    } catch (error) {
      this.tasks = [];
    }
  }

  private save(): void {
    if (this.prefs === undefined) {
      return;
    }
    try {
      this.prefs.putSync(DATA_KEY, JSON.stringify(this.tasks));
      this.prefs.flushSync();
    } catch (error) {
      hilog.warn(0x0001, TAG, 'save downloads failed');
    }
  }

  private notify(): void {
    const current: number = AppStorage.get<number>(AppStorageKeys.DOWNLOAD_REVISION) ?? 0;
    AppStorage.setOrCreate(AppStorageKeys.DOWNLOAD_REVISION, current + 1);
  }

  private notifyThrottled(): void {
    const now: number = Date.now();
    if (now - this.lastNotifyAt < 300) {
      return;
    }
    this.lastNotifyAt = now;
    this.notify();
  }

  /** 当前下载目录；用户选择外部目录后以其 URI 为准。 */
  currentDirectory(): string {
    return AppStore.instance.data.settings.downloadDirectory;
  }

  /**
   * file://docs URI 需要先经 FileUri 转成真实路径再交给 fileIo，自行拼接或
   * 解码 URI 会被文件访问框架判定为非法（13900002）。
   */
  private ioPath(path: string): string {
    if (path.indexOf('file://') === 0) {
      try {
        return new fileUri.FileUri(path).path;
      } catch (error) {
        return path;
      }
    }
    return path;
  }

  private decodedPath(path: string): string {
    try {
      return decodeURIComponent(path);
    } catch (error) {
      return path;
    }
  }

  /** mkdirSync 只接受沙箱路径，但部分版本对 file://docs URI 也能生效，做两种尝试。 */
  private tryMkdir(path: string): boolean {
    try {
      fileIo.mkdirSync(path);
      return true;
    } catch (error) {
      // 13900015 = File exists，目录已存在同样视为可用。
      return (error as BusinessError).code === 13900015;
    }
  }

  /**
   * 用户选择的多半是 Download 之类的公共目录，真正落盘统一放进其下的
   * 「鸿果短剧」子目录；已经选中该子目录时直接使用，避免重复嵌套。
   */
  private ensureExternalDir(uri: string): string {
    let baseUri: string = uri.trim();
    while (baseUri.endsWith('/')) {
      baseUri = baseUri.substring(0, baseUri.length - 1);
    }
    if (baseUri.length === 0) {
      return '';
    }
    const rawName: string = baseUri.substring(baseUri.lastIndexOf('/') + 1);
    const name: string = this.decodedPath(rawName);
    if (name === '鸿果短剧') {
      return this.ioPath(baseUri);
    }
    const childPath: string = this.ioPath(baseUri + '/' + encodeURIComponent('鸿果短剧'));
    if (this.tryMkdir(childPath)) {
      return childPath;
    }
    hilog.warn(0x0001, TAG, 'create download sub folder failed, fallback to selected dir');
    return this.ioPath(baseUri);
  }

  private downloadDir(): string {
    const external: string = this.currentDirectory();
    if (external.length > 0) {
      if (this.resolvedExternal.length === 0) {
        this.resolvedExternal = this.ensureExternalDir(external);
      }
      return this.resolvedExternal;
    }
    this.resolvedExternal = '';
    const context = AppContext.context;
    if (context === undefined) {
      throw new Error('应用上下文未就绪');
    }
    const dir: string = context.filesDir + '/downloads';
    try {
      fileIo.mkdirSync(dir);
    } catch (error) {
    }
    return dir;
  }

  private baseName(path: string): string {
    const slash: number = path.lastIndexOf('/');
    return slash >= 0 ? path.substring(slash + 1) : path;
  }

  /** 读取外部目录/文件 URI 的大小；不存在或不可读返回 -1。 */
  private statUriSize(path: string): number {
    try {
      const file: fileIo.File = fileIo.openSync(this.ioPath(path), fileIo.OpenMode.READ_ONLY);
      try {
        return fileIo.statSync(file.fd).size;
      } finally {
        fileIo.closeSync(file);
      }
    } catch (error) {
      return -1;
    }
  }

  /** 通过文件描述符复制，兼容 picker 返回的 file://docs 目录 URI。 */
  private async copyToUri(sourcePath: string, destPath: string, created: string[]): Promise<void> {
    const source: fileIo.File = await fileIo.open(this.ioPath(sourcePath), fileIo.OpenMode.READ_ONLY);
    try {
      const dest: fileIo.File = await fileIo.open(this.ioPath(destPath),
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        created.push(destPath);
        await fileIo.copyFile(source.fd, dest.fd);
      } finally {
        await fileIo.close(dest);
      }
    } finally {
      await fileIo.close(source);
    }
  }

  /** 在选择的目标目录写入探针，确认持久化授权与写权限真实可用。 */
  private verifyWritable(uri: string): boolean {
    const probe: string = uri + '/guoapp_probe.tmp';
    try {
      const target: string = this.ioPath(probe);
      const file: fileIo.File = fileIo.openSync(target,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, 'ok');
      } finally {
        fileIo.closeSync(file);
      }
      fileIo.unlinkSync(target);
      return true;
    } catch (error) {
      hilog.warn(0x0001, TAG, 'download dir not writable: %{public}s',
        (error as Error).message);
      return false;
    }
  }

  /**
   * 切换下载目录：先把已完成文件完整复制并校验，全部成功才更新设置并删除原文件；
   * 任一步失败则删除本次复制的新文件并保留原目录。
   */
  async changeDirectory(target: string): Promise<string> {
    if (this.changingDirectory) {
      throw new Error('正在迁移下载文件，请稍后再试');
    }
    const uri: string = target.endsWith('/') ? target.substring(0, target.length - 1) : target;
    if (uri.length === 0 || uri === this.currentDirectory()) {
      return '下载目录未变化';
    }
    // 切换目录前暂停正在写入的任务，排队任务保留在队列中，目录切换后继续。
    const created: string[] = [];
    const moved: DownloadTask[] = [];
    const oldPaths: string[] = [];
    const newPaths: string[] = [];
    this.changingDirectory = true;
    try {
      this.pauseRunning();
      const revision: number = AppStorage.get<number>(AppStorageKeys.DOWNLOAD_REVISION) ?? 0;
      const root: string = this.ensureExternalDir(uri);
      if (root.length === 0) {
        throw new Error('目标目录无效，请重新选择文件夹');
      }
      if (!this.verifyWritable(root)) {
        throw new Error('目标目录不可写，请重新选择文件夹');
      }
      for (const task of this.tasks) {
        if (task.status !== 'done' || task.path.length === 0) {
          continue;
        }
        const dest: string = root + '/' + this.baseName(task.path);
        const sourceSize: number = this.statUriSize(task.path);
        if (sourceSize <= 0) {
          throw new Error('原文件不可读：' + task.episodeTitle);
        }
        const destSize: number = this.statUriSize(dest);
        if (destSize > 0 && destSize !== sourceSize) {
          throw new Error('目标目录存在同名但大小不同的文件：' + task.episodeTitle);
        }
        if (destSize <= 0) {
          await this.copyToUri(task.path, dest, created);
          // 复制期间用户可能清空或修改了下载列表，不能提交过期的路径。
          if (AppStorage.get<number>(AppStorageKeys.DOWNLOAD_REVISION) !== revision) {
            throw new Error('下载列表已变化，请重试');
          }
          hilog.info(0x0001, TAG, 'migrated %{public}d bytes to %{public}s', sourceSize, dest);
        }
        if (this.statUriSize(dest) !== sourceSize) {
          throw new Error('文件校验失败：' + task.episodeTitle);
        }
        moved.push(task);
        oldPaths.push(task.path);
        newPaths.push(dest);
      }
      for (let index = 0; index < moved.length; index++) {
        moved[index].path = newPaths[index];
      }
      this.resolvedExternal = root;
      AppStore.instance.updateSettings((settings) => {
        settings.downloadDirectory = uri;
      });
      for (const oldPath of oldPaths) {
        try {
          fileIo.unlinkSync(this.ioPath(oldPath));
        } catch (error) {
        }
      }
      this.save();
      this.notify();
      return moved.length > 0 ? '已迁移 ' + moved.length + ' 个文件' : '下载目录已更新';
    } catch (error) {
      for (const path of created) {
        try {
          fileIo.unlinkSync(this.ioPath(path));
        } catch (cleanupError) {
        }
      }
      for (let index = 0; index < moved.length; index++) {
        moved[index].path = oldPaths[index];
      }
      this.save();
      this.notify();
      Diary.instance.warn('download', 'change fail: ' + (error as Error).message);
      throw new Error('迁移未完成，已保留原目录文件：' + (error as Error).message);
    } finally {
      this.changingDirectory = false;
      this.pump();
    }
  }

  /** 清除全部下载：停止任务、删除已下载文件与索引。 */
  clearAll(): void {
    this.abortAll();
    for (const task of this.tasks) {
      this.deletePath(task.path);
      this.deletePath(task.danmakuPath);
    }
    this.tasks = [];
    this.save();
    this.notify();
  }

  private static hash(text: string): string {
    let value: number = 2166136261;
    for (let index = 0; index < text.length; index++) {
      value = value ^ text.charCodeAt(index);
      value = Math.imul(value, 16777619);
    }
    return (value >>> 0).toString(16);
  }

  private safeFolder(sourceId: string): string {
    const cleaned: string = sourceId.replace(/[^a-zA-Z0-9_-]/g, '_');
    return cleaned.length > 0 ? cleaned : 'unknown';
  }

  private targetPath(sourceId: string, useSourceFolder: boolean,
    dramaId: string, episode: number, quality: string): string {
    const name: string = DownloadManager.hash(dramaId + '|' + episode + '|' + quality) + '.mp4';
    const folder: string = useSourceFolder ? this.downloadDir() + '/' + this.safeFolder(sourceId) :
      this.downloadDir();
    return folder + '/' + name;
  }

  private sidecarPath(path: string): string {
    return path.endsWith('.mp4') ? path.slice(0, path.length - 4) + '.danmaku.json' :
      path + '.danmaku.json';
  }

  private ensureParent(path: string): void {
    const slash: number = path.lastIndexOf('/');
    if (slash <= 0) {
      return;
    }
    const folder: string = path.slice(0, slash);
    try {
      const real: string = this.ioPath(folder);
      if (!fileIo.accessSync(real)) {
        fileIo.mkdirSync(real);
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'mkdir download folder failed');
    }
  }

  private prepareTask(task: DownloadTask): void {
    const settings = AppStore.instance.data.settings;
    task.sourceId = task.sourceId.length > 0 ? task.sourceId : SourceManager.instance.activeId;
    task.useSourceFolder = settings.downloadBySource;
    task.path = this.targetPath(task.sourceId, task.useSourceFolder,
      task.dramaId, task.episode, task.quality);
    task.danmakuPath = settings.downloadDanmaku ? this.sidecarPath(task.path) : '';
    this.ensureParent(task.path);
  }

  find(dramaId: string, episode: number): DownloadTask | undefined {
    return this.tasks.find((task: DownloadTask) => task.dramaId === dramaId && task.episode === episode);
  }

  localPathFor(dramaId: string, episode: number, quality: string): string {
    const task: DownloadTask | undefined = this.find(dramaId, episode);
    if (task === undefined || task.status !== 'done' || task.path.length === 0) {
      return '';
    }
    try {
      const stat: fileIo.Stat = fileIo.statSync(this.ioPath(task.path));
      if (stat.size > 0) {
        return task.path;
      }
    } catch (error) {
    }
    return '';
  }

  /** 默认下载清晰度；空字符串表示跟随站源首选。 */
  private qualityOr(): string {
    const fallback: string = AppStore.instance.data.settings.defaultDownloadQuality;
    return fallback.length > 0 ? fallback : '';
  }

  /** 加入下载队列；重复请求返回提示文案。 */
  enqueue(dramaId: string, dramaTitle: string, episode: number, episodeTitle: string,
    quality: string, cover: string = '', sourceId: string = ''): string {
    if (!AppStore.instance.currentProfile().download) {
      return '当前用户没有下载权限';
    }
    const existing: DownloadTask | undefined = this.find(dramaId, episode);
    if (existing !== undefined) {
      if (existing.status === 'done') {
        return '该集已下载';
      }
      return '该集已在下载队列';
    }
    const id: string = dramaId + '|' + episode;
    const effective: string = quality.length > 0 ? quality : this.qualityOr();
    const task: DownloadTask = new DownloadTask(id, dramaId, dramaTitle, episode,
      episodeTitle.length > 0 ? episodeTitle : '第 ' + episode + ' 集', effective,
      'queued', 0, 0, '', '', Date.now(), cover);
    task.sourceId = sourceId;
    this.prepareTask(task);
    this.tasks.unshift(task);
    Diary.instance.info('download', 'queued drama=' + dramaTitle + ' episode=' + episode);
    this.save();
    this.notify();
    this.pump();
    return '已加入下载：' + task.episodeTitle;
  }

  /** 批量下载整部剧（限制 200 集，避免误触）。 */
  enqueueAll(dramaId: string, dramaTitle: string, quality: string, episodes: Episode[],
    cover: string = '', sourceId: string = ''): string {
    const includeVip: boolean = AppStore.instance.data.settings.downloadIncludeVip;
    const numbers: number[] = episodes.slice(0, 200)
      .filter((episode: Episode) => includeVip || !episode.vip)
      .map((episode: Episode) => episode.number);
    numbers.sort((left: number, right: number) => left - right);
    return this.enqueueEpisodes(dramaId, dramaTitle, cover, quality, episodes, numbers, sourceId);
  }

  /** 批量勾选下载指定集；一次入库并只触发一次队列调度。 */
  enqueueEpisodes(dramaId: string, dramaTitle: string, cover: string, quality: string,
    episodes: Episode[], numbers: number[], sourceId: string = ''): string {
    if (!AppStore.instance.currentProfile().download) {
      return '当前用户没有下载权限';
    }
    const includeVip: boolean = AppStore.instance.data.settings.downloadIncludeVip;
    const effective: string = quality.length > 0 ? quality : this.qualityOr();
    // 统一按集号升序入队，保证并发下载也从第一集开始而不是倒序。
    const ordered: number[] = numbers.slice(0, 200);
    ordered.sort((left: number, right: number) => left - right);
    let added: number = 0;
    let skipped: number = 0;
    for (const number of ordered) {
      const existing: DownloadTask | undefined = this.find(dramaId, number);
      if (existing !== undefined) {
        skipped++;
        continue;
      }
      const episode: Episode | undefined =
        episodes.find((item: Episode) => item.number === number);
      if (episode !== undefined && episode.vip && !includeVip) {
        skipped++;
        continue;
      }
      const title: string = episode === undefined ? '第 ' + number + ' 集' : episode.title;
      const task: DownloadTask = new DownloadTask(dramaId + '|' + number, dramaId, dramaTitle,
        number, title, effective, 'queued', 0, 0, '', '', Date.now(), cover);
      task.sourceId = sourceId;
      this.prepareTask(task);
      this.tasks.push(task);
      added++;
    }
    if (added === 0) {
      return skipped > 0 ? '所选剧集已在下载队列' : '没有需要下载的剧集';
    }
    this.save();
    this.notify();
    this.pump();
    return '已加入 ' + added + ' 集' + (skipped > 0 ? '，' + skipped + ' 集已存在' : '');
  }

  /** 当前并发下载数：1 - 8，来自设置。 */
  concurrency(): number {
    const value: number = Number(AppStore.instance.data.settings.downloadConcurrency);
    if (!Number.isFinite(value)) {
      return 3;
    }
    return Math.max(1, Math.min(8, Math.round(value)));
  }

  /** 设置页修改并发数后调用：超出上限的任务暂停，空出的槽位立即补位。 */
  applyConcurrency(): void {
    const limit: number = this.concurrency();
    const ids: string[] = [];
    this.jobs.forEach((job: DownloadJob, id: string) => {
      ids.push(id);
    });
    for (let index = limit; index < ids.length; index++) {
      const job: DownloadJob | undefined = this.jobs.get(ids[index]);
      if (job !== undefined) {
        job.task.status = 'paused';
        job.task.updatedAt = Date.now();
        this.abortJob(ids[index]);
      }
    }
    this.save();
    this.notify();
    this.pump();
  }

  /** 只暂停正在写文件的任务，保留排队任务。 */
  private pauseRunning(): void {
    const ids: string[] = [];
    this.jobs.forEach((job: DownloadJob, id: string) => {
      ids.push(id);
    });
    for (const id of ids) {
      const job: DownloadJob | undefined = this.jobs.get(id);
      if (job !== undefined) {
        job.task.status = 'paused';
        job.task.updatedAt = Date.now();
        this.abortJob(id);
      }
    }
    this.save();
    this.notify();
  }

  /** 全部暂停：排队中与下载中的任务都转为暂停。 */
  pauseAll(): void {
    let changed: boolean = false;
    for (const task of this.tasks) {
      if (task.status === 'downloading' || task.status === 'queued') {
        task.status = 'paused';
        task.updatedAt = Date.now();
        this.abortJob(task.id);
        changed = true;
      }
    }
    if (changed) {
      this.save();
      this.notify();
    }
    this.pump();
  }

  /** 全部取消：停止未完成任务，删除半成品文件并移出列表。 */
  cancelAllActive(): number {
    const targets: DownloadTask[] = this.tasks.filter((task: DownloadTask) => task.status !== 'done');
    for (const task of targets) {
      this.abortJob(task.id);
      this.deletePath(task.path);
    }
    if (targets.length === 0) {
      return 0;
    }
    this.tasks = this.tasks.filter((task: DownloadTask) => task.status === 'done');
    this.save();
    this.notify();
    this.pump();
    return targets.length;
  }

  pause(id: string): void {
    const task: DownloadTask | undefined = this.tasks.find((item: DownloadTask) => item.id === id);
    if (task === undefined) {
      return;
    }
    task.status = 'paused';
    task.updatedAt = Date.now();
    this.abortJob(id);
    this.save();
    this.notify();
    this.pump();
  }

  resume(id: string): void {
    const task: DownloadTask | undefined = this.tasks.find((item: DownloadTask) => item.id === id);
    if (task === undefined) {
      return;
    }
    task.status = 'queued';
    task.error = '';
    task.updatedAt = Date.now();
    this.save();
    this.notify();
    this.pump();
  }

  retry(id: string): void {
    const task: DownloadTask | undefined = this.tasks.find((item: DownloadTask) => item.id === id);
    if (task === undefined) {
      return;
    }
    task.status = 'queued';
    task.error = '';
    task.received = 0;
    task.total = 0;
    task.updatedAt = Date.now();
    this.save();
    this.notify();
    this.pump();
  }

  remove(id: string): void {
    this.removeFile(id);
  }

  /** 只移除下载记录，本地文件保留在下载目录，不释放存储空间。 */
  removeRecord(id: string): void {
    const index: number = this.tasks.findIndex((item: DownloadTask) => item.id === id);
    if (index < 0) {
      return;
    }
    this.abortJob(id);
    this.tasks.splice(index, 1);
    this.save();
    this.notify();
    this.pump();
  }

  /** 删除本地文件并移除记录。 */
  removeFile(id: string): void {
    const index: number = this.tasks.findIndex((item: DownloadTask) => item.id === id);
    if (index < 0) {
      return;
    }
    const task: DownloadTask = this.tasks[index];
    this.abortJob(id);
    this.deletePath(task.path);
    this.deletePath(task.danmakuPath);
    this.tasks.splice(index, 1);
    this.save();
    this.notify();
    this.pump();
  }

  /** 批量移除一部作品已完成剧集的记录，保留本地文件。 */
  removeWorkRecords(dramaId: string): number {
    const count: number = this.tasks.filter((task: DownloadTask) =>
      task.dramaId === dramaId && task.status === 'done').length;
    if (count === 0) {
      return 0;
    }
    this.tasks = this.tasks.filter((task: DownloadTask) =>
      !(task.dramaId === dramaId && task.status === 'done'));
    this.save();
    this.notify();
    return count;
  }

  /** 批量删除一部作品已下载的本地文件，并移除记录。 */
  removeWorkFiles(dramaId: string): number {
    const targets: DownloadTask[] = this.tasks.filter((task: DownloadTask) =>
      task.dramaId === dramaId && task.status === 'done');
    for (const task of targets) {
      this.deletePath(task.path);
    }
    if (targets.length === 0) {
      return 0;
    }
    this.tasks = this.tasks.filter((task: DownloadTask) =>
      !(task.dramaId === dramaId && task.status === 'done'));
    this.save();
    this.notify();
    return targets.length;
  }

  private deletePath(path: string): void {
    if (path.length === 0) {
      return;
    }
    try {
      fileIo.unlinkSync(this.ioPath(path));
    } catch (error) {
    }
  }

  activeTask(): DownloadTask | undefined {
    let result: DownloadTask | undefined = undefined;
    this.jobs.forEach((job: DownloadJob) => {
      if (result === undefined) {
        result = job.task;
      }
    });
    return result;
  }

  private abortJob(id: string): void {
    const job: DownloadJob | undefined = this.jobs.get(id);
    if (job === undefined) {
      return;
    }
    this.jobs.delete(id);
    job.destroy();
  }

  private abortAll(): void {
    const ids: string[] = [];
    this.jobs.forEach((job: DownloadJob, id: string) => {
      ids.push(id);
    });
    for (const id of ids) {
      this.abortJob(id);
    }
  }

  /** 补满并发槽位：按队列数组顺序（批量下载已按集号升序）启动。 */
  /** 网络或「仅 Wi-Fi」设置变化后重新调度队列。 */
  refreshNetwork(): void {
    this.pump();
  }

  private pump(): void {
    if (this.changingDirectory || !this.initialized || !this.networkAllowed()) {
      return;
    }
    const limit: number = this.concurrency();
    while (this.jobs.size < limit) {
      const task: DownloadTask | undefined = this.tasks.find((item: DownloadTask) =>
        item.status === 'queued' && !this.jobs.has(item.id));
      if (task === undefined) {
        return;
      }
      this.launch(task);
    }
  }

  /** 「仅 Wi-Fi 下载」开启时，移动网络下不启动新任务。 */
  private networkAllowed(): boolean {
    if (!AppStore.instance.data.settings.downloadWifiOnly) {
      return true;
    }
    try {
      const handle: connection.NetHandle = connection.getDefaultNetSync();
      if (handle.netId === 0) {
        return false;
      }
      const caps: connection.NetCapabilities = connection.getNetCapabilitiesSync(handle);
      return caps.bearerTypes.indexOf(connection.NetBearType.BEARER_WIFI) >= 0 ||
        caps.bearerTypes.indexOf(connection.NetBearType.BEARER_ETHERNET) >= 0;
    } catch (error) {
      return true;
    }
  }

  private launch(task: DownloadTask): void {
    task.status = 'downloading';
    task.error = '';
    task.updatedAt = Date.now();
    const job: DownloadJob = new DownloadJob(task);
    this.jobs.set(task.id, job);
    this.notify();
    this.run(job);
  }

  private async run(job: DownloadJob): Promise<void> {
    const task: DownloadTask = job.task;
    try {
      const play: PlayMedia = await SourceManager.instance.resolvePlay(task.dramaId, task.episode,
        task.quality, (received: number, total: number) => {
          if (this.jobs.get(task.id) !== job) {
            return;
          }
          task.received = received;
          task.total = total;
          task.status = 'downloading';
          this.notifyThrottled();
        });
      if (this.jobs.get(task.id) !== job) {
        return;
      }
      // 记录站源实际生效的清晰度（默认档位不可用时会自动向下兼容）。
      if (play.qualityLabel.length > 0) {
        task.quality = play.qualityLabel;
      }
      if (task.path.length === 0) {
        this.prepareTask(task);
      }
      const target: string = task.path;
      // 路径在入队时已确定；实际清晰度变化只影响内容，不改变队列中的文件名。
      this.ensureParent(target);
      if (play.localPath.length > 0) {
        this.importDecrypted(job, play.localPath, target, play);
        return;
      }
      if (play.url.indexOf('.m3u8') >= 0) {
        throw new Error('该线路为 HLS 流，暂不支持离线下载');
      }
      this.stream(job, play, target);
    } catch (error) {
      if (this.jobs.get(task.id) === job) {
        this.fail(job, (error as Error).message);
      }
    }
  }

  private fileSize(path: string): number {
    try {
      return fileIo.statSync(this.ioPath(path)).size;
    } catch (error) {
      return 0;
    }
  }

  /** 红果等 CENC 内容已在取流阶段解密，这里复制到下载目录。 */
  private importDecrypted(job: DownloadJob, source: string, target: string,
    play: PlayMedia): void {
    const task: DownloadTask = job.task;
    try {
      fileIo.copyFileSync(this.ioPath(source), this.ioPath(target));
      if (this.jobs.get(task.id) !== job) {
        return;
      }
      const size: number = this.fileSize(target);
      task.path = target;
      task.received = size;
      task.total = size;
      task.status = 'done';
      task.updatedAt = Date.now();
      Diary.instance.info('download', 'done episode=' + task.episode + ' size=' + size);
      this.jobs.delete(task.id);
      job.destroy();
      this.save();
      this.notify();
      hilog.info(0x0001, TAG, 'decrypted download saved size=%{public}d', size);
      this.cacheDanmaku(task, play).catch(() => {
      });
      this.pump();
    } catch (error) {
      if (this.jobs.get(task.id) === job) {
        this.fail(job, '保存解密视频失败：' + (error as Error).message);
      }
    }
  }

  private stream(job: DownloadJob, play: PlayMedia, target: string): void {
    const task: DownloadTask = job.task;
    let offset: number = this.fileSize(target);
    task.received = offset;
    task.total = 0;
    const headers: Record<string, string> = {};
    for (const key of Object.keys(play.headers)) {
      headers[key] = play.headers[key];
    }
    if (offset > 0) {
      headers['Range'] = 'bytes=' + offset + '-';
    }
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      header: headers,
      connectTimeout: 15000,
      readTimeout: 60000,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      usingCache: false,
      usingProxy: HttpClient.proxyOption(task.sourceId)
    };
    const request: http.HttpRequest = http.createHttp();
    job.request = request;
    let resumed: boolean = offset > 0;
    const openFile = (append: boolean): void => {
      job.closeFile();
      if (append) {
        job.file = fileIo.openSync(this.ioPath(target),
          fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.APPEND);
      } else {
        job.file = fileIo.openSync(this.ioPath(target),
          fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      }
    };
    try {
      openFile(resumed);
    } catch (error) {
      this.fail(job, '打开下载文件失败：' + (error as Error).message);
      return;
    }

    request.on('headersReceive', (header: Object) => {
      if (this.jobs.get(task.id) !== job || job.closed) {
        return;
      }
      try {
        const map: Record<string, string> = header as Record<string, string>;
        let length: number = 0;
        let hasRange: boolean = false;
        for (const key of Object.keys(map)) {
          const lower: string = key.toLowerCase();
          if (lower === 'content-range') {
            hasRange = true;
          }
          if (lower === 'content-length') {
            length = Number(map[key]);
          }
        }
        if (resumed && !hasRange) {
          // 服务端忽略了 Range，需要从头写入，避免文件被重复内容污染。
          resumed = false;
          offset = 0;
          task.received = 0;
          openFile(false);
        }
        if (length > 0) {
          task.total = offset + length;
        }
        this.notifyThrottled();
      } catch (error) {
      }
    });
    request.on('dataReceive', (data: ArrayBuffer) => {
      if (this.jobs.get(task.id) !== job || job.closed) {
        return;
      }
      try {
        if (job.file !== undefined) {
          fileIo.writeSync(job.file.fd, data);
          task.received += data.byteLength;
          this.notifyThrottled();
        }
      } catch (error) {
        this.fail(job, '写入文件失败：' + (error as Error).message);
      }
    });
    request.on('dataEnd', () => {
      job.closeFile();
    });
    request.requestInStream(play.url, options, (error: BusinessError, code: number) => {
      job.closeFile();
      if (this.jobs.get(task.id) !== job) {
        return;
      }
      this.jobs.delete(task.id);
      job.closed = true;
      try {
        request.destroy();
      } catch (destroyError) {
      }
      job.request = undefined;
      if (error) {
        task.status = 'error';
        task.error = error.message;
      } else if (code >= 200 && code < 300) {
        const size: number = this.fileSize(target);
        task.path = target;
        task.received = size;
        task.total = size;
        task.status = 'done';
        this.cacheDanmaku(task, play).catch(() => {
        });
      } else {
        // 断点续传时服务端可能返回 416，文件一般已完整。
        const size: number = this.fileSize(target);
        if (size > 0 && task.total > 0 && size >= task.total) {
          task.path = target;
          task.received = size;
          task.total = size;
          task.status = 'done';
        } else {
          task.status = 'error';
          task.error = '下载失败，HTTP ' + code;
        }
      }
      task.updatedAt = Date.now();
      this.save();
      this.notify();
      hilog.info(0x0001, TAG, 'download %{public}s status=%{public}s size=%{public}d',
        task.id, task.status, task.received);
      this.pump();
    });
  }

  /** 下载完成后缓存一整天时间窗弹幕；站源不支持时静默跳过。 */
  private async cacheDanmaku(task: DownloadTask, play: PlayMedia): Promise<void> {
    if (!AppStore.instance.data.settings.downloadDanmaku ||
      task.danmakuPath.length === 0 ||
      play.danmakuSeries.length === 0 || play.danmakuVideo.length === 0) {
      return;
    }
    try {
      const page: DanmakuPage | null = await SourceManager.instance.danmaku(
        task.dramaId, play.danmakuSeries, play.danmakuVideo, 0, 6 * 60 * 60 * 1000);
      if (page === null) {
        return;
      }
      const file = fileIo.openSync(this.ioPath(task.danmakuPath),
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, JSON.stringify(page.items));
      } finally {
        fileIo.closeSync(file);
      }
      Diary.instance.info('download', 'danmaku cached episode=' + task.episode);
    } catch (error) {
      hilog.warn(0x0001, TAG, 'cache danmaku failed');
    }
  }

  private fail(job: DownloadJob, message: string): void {
    Diary.instance.error('download', 'failed episode=' + job.task.episode + ' ' + message);
    const task: DownloadTask = job.task;
    this.jobs.delete(task.id);
    job.destroy();
    task.status = 'error';
    task.error = message;
    task.updatedAt = Date.now();
    this.save();
    this.notify();
    hilog.warn(0x0001, TAG, 'download %{public}s failed: %{public}s', task.id, message);
    this.pump();
  }
}
