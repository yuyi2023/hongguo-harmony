import { media } from '@kit.MediaKit';
import { PiPWindow } from '@kit.ArkUI';
import { window } from '@kit.ArkUI';
import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppContext, AppStorageKeys, AppStore } from '../store/AppStore';
import { Diary } from '../store/Diary';
import { Drama, Episode } from '../model/Models';
import { SourceManager } from '../source/SourceManager';
import { DanmakuItem, PlayMedia, PlayQuality } from '../source/SourceTypes';
import { DownloadManager } from '../download/DownloadManager';
import { SystemBars } from '../components/SystemBars';
import { mergeDanmakuItems } from '../components/Danmaku';
import { PlayerSession, PlayerSessionHandlers } from './PlayerSession';
import { PlaybackCache } from '../source/PlaybackCache';

const TAG: string = 'guoapp-player';

/** 低版本 AVPlayer 只支持固定档位：把任意倍速折算到最接近的枚举值。 */
export function playbackSpeedOf(speed: number): media.PlaybackSpeed {
  if (speed <= 0.5) {
    return media.PlaybackSpeed.SPEED_FORWARD_0_50_X;
  }
  if (speed <= 0.75) {
    return media.PlaybackSpeed.SPEED_FORWARD_0_75_X;
  }
  if (speed <= 1) {
    return media.PlaybackSpeed.SPEED_FORWARD_1_00_X;
  }
  if (speed <= 1.25) {
    return media.PlaybackSpeed.SPEED_FORWARD_1_25_X;
  }
  if (speed <= 1.5) {
    return media.PlaybackSpeed.SPEED_FORWARD_1_50_X;
  }
  if (speed <= 1.75) {
    return media.PlaybackSpeed.SPEED_FORWARD_1_75_X;
  }
  return media.PlaybackSpeed.SPEED_FORWARD_2_00_X;
}

/** 播放页返回发现页时移交的播放现场。 */
export class FeedHandoff {
  player: media.AVPlayer;
  dramaId: string;
  episode: number;
  positionMs: number;
  durationMs: number;
  localFd: number;
  qualityLabel: string;
  series: string;
  video: string;
  speed: number;

  constructor(player: media.AVPlayer, dramaId: string, episode: number, positionMs: number,
    durationMs: number, localFd: number, qualityLabel: string, series: string, video: string,
    speed: number) {
    this.player = player;
    this.dramaId = dramaId;
    this.episode = episode;
    this.positionMs = positionMs;
    this.durationMs = durationMs;
    this.localFd = localFd;
    this.qualityLabel = qualityLabel;
    this.series = series;
    this.video = video;
    this.speed = speed;
  }
}

/**
 * 原生播放内核：AVPlayer + XComponent（Surface 模式）。
 * 同时负责 HarmonyOS 原生画中画（PiPWindow）生命周期。
 */
@Observed
export class PlayerManager {
  static readonly instance: PlayerManager = new PlayerManager();

  xController: XComponentController = new XComponentController();
  dramaId: string = '';
  episode: number = 1;
  playing: boolean = false;
  prepared: boolean = false;
  loading: boolean = false;
  durationMs: number = 0;
  positionMs: number = 0;
  speed: number = 1;
  errorText: string = '';
  pipActive: boolean = false;
  /** 播放页选集面板是否展开，返回键优先关闭面板。 */
  panelOpen: boolean = false;
  landscape: boolean = false;
  episodeList: Episode[] = [];
  /** 当前选择的清晰度标签，空表示站源默认（通常最高画质）。 */
  qualityLabel: string = '';
  currentUrl: string = '';
  /** 定时关闭：off | duration | episodeEnd | dramaEnd。 */
  sleepMode: string = 'off';
  sleepRemainingMs: number = 0;
  private sleepEndAt: number = 0;
  private sleepTicker: number = -1;
  private playerSession: PlayerSession = new PlayerSession();
  private sessionReady: boolean = false;
  private lastSessionSync: number = 0;

  private constructor() {
    const handlers: PlayerSessionHandlers = {
      play: () => {
        this.togglePlay();
      },
      pause: () => {
        if (this.playing) {
          this.togglePlay();
        }
      },
      stop: () => {
        this.close();
      },
      next: () => {
        this.next();
      },
      previous: () => {
        this.previous();
      },
      seek: (time: number) => {
        this.seekTo(time);
      }
    };
    this.playerSession.bind(handlers);
  }

  private qualitiesCache: PlayQuality[] = [];
  private mediaCache: Map<number, PlayMedia> = new Map<number, PlayMedia>();
  private prefetching: Map<number, Promise<PlayMedia>> = new Map<number, Promise<PlayMedia>>();
  private pendingSeekMs: number = 0;
  /** 当前剧集内每集最近播放进度：来回切集后仍从上次位置继续。 */
  private episodePositions: Map<number, number> = new Map<number, number>();
  private videoWidth: number = 0;
  private videoHeight: number = 0;
  private avPlayer: media.AVPlayer | undefined = undefined;
  private localFd: number = -1;
  private surfaceId: string = '';
  private pipController: PiPWindow.PiPController | undefined = undefined;
  private pipPreparePromise: Promise<void> | undefined = undefined;
  private pipStarting: boolean = false;
  private pipEpoch: number = 0;
  private pipIntent: string = 'keep';
  private endingSession: boolean = false;
  private openToken: number = 0;
  private lastSaveAt: number = 0;
  private lastPublishAt: number = 0;
  private danmakuSeries: string = '';
  private danmakuVideo: string = '';
  private danmakuBuckets: Map<number, DanmakuItem[]> = new Map<number, DanmakuItem[]>();
  /** 按接口返回的 next_query_danmaku_list_time 顺序推进，避免固定 30 秒窗口漏掉弹幕。 */
  private danmakuNextStart: number = 0;
  private danmakuStopped: boolean = false;
  private danmakuLoading: boolean = false;
  private lastDanmakuCheck: number = 0;
  /** 从发现页进入的会话：结束时把播放器交还给发现页而不是释放。 */
  private fromFeed: boolean = false;
  private feedHandoff: FeedHandoff | undefined = undefined;
  private stateListener = (state: string): void => {
    this.handleState(state);
  };
  private timeListener = (time: number): void => {
    this.positionMs = time;
    if (time > 0) {
      this.loading = false;
    }
    const now: number = Date.now();
    if (now - this.lastDanmakuCheck >= 1000) {
      this.lastDanmakuCheck = now;
      this.ensureDanmaku(time);
    }
    if (now - this.lastPublishAt >= 250) {
      this.lastPublishAt = now;
      this.bump();
    }
    this.persistProgress(false);
  };
  private durationListener = (duration: number): void => {
    if (duration > 0) {
      this.durationMs = duration;
    }
  };
  private sizeListener = (width: number, height: number): void => {
    if (width > 0 && height > 0) {
      this.videoWidth = width;
      this.videoHeight = height;
      this.applyPipAspectRatio();
    }
  };
  private errorListener = (error: BusinessError): void => {
    this.loading = false;
    this.playing = false;
    this.errorText = '播放出错：' + error.message;
    Diary.instance.error('player', 'AVPlayer error: ' + error.message);
    hilog.error(0x0001, TAG, 'player error: %{public}s', error.message);
  };

  /** ArkUI 对单例的深层属性观察不稳定，这里用 AppStorage 版本号驱动播放器页面刷新。 */
  private bump(): void {
    const current: number = AppStorage.get<number>(AppStorageKeys.PLAYER_REVISION) ?? 0;
    AppStorage.setOrCreate(AppStorageKeys.PLAYER_REVISION, current + 1);
    const now: number = Date.now();
    if (now - this.lastSessionSync > 900) {
      this.lastSessionSync = now;
      this.syncSession();
    }
  }

  private async syncSession(): Promise<void> {
    const context = AppContext.context;
    if (context === undefined) {
      return;
    }
    if (!this.sessionReady) {
      await this.playerSession.ensure(context);
      this.sessionReady = true;
    }
    await this.playerSession.update(this.title(), this.episode, this.playing,
      this.positionMs, this.speed);
  }

  drama(): Drama | undefined {
    return AppStore.instance.drama(this.dramaId);
  }

  title(): string {
    const drama: Drama | undefined = this.drama();
    return drama === undefined ? '' : drama.title;
  }

  totalEpisodes(): number {
    if (this.episodeList.length > 0) {
      return this.episodeList.length;
    }
    const drama: Drama | undefined = this.drama();
    return drama === undefined ? 0 : drama.episodes;
  }

  async open(dramaId: string, episode: number): Promise<void> {
    Diary.instance.info('player', 'open drama=' + dramaId + ' episode=' + episode);
    this.discardFeedHandoff();
    this.fromFeed = false;
    if (this.dramaId !== dramaId) {
      this.episodePositions.clear();
    }
    this.dramaId = dramaId;
    this.episode = episode;
    this.episodeList = [];
    this.panelOpen = false;
    this.errorText = '';
    this.qualityLabel = AppStore.instance.data.settings.defaultPlayQuality;
    this.qualitiesCache = [];
    this.mediaCache.clear();
    this.prefetching.clear();
    this.pendingSeekMs = this.episodePositions.get(episode) ?? 0;
    // 新开会话不沿用上一部剧的进度快照，避免误记到当前集。
    this.positionMs = 0;
    this.durationMs = 0;
    this.videoWidth = 0;
    this.videoHeight = 0;
    AppStorage.setOrCreate(AppStorageKeys.PLAYER_SESSION, true);
    AppStorage.setOrCreate(AppStorageKeys.PLAYER_VISIBLE, true);
    AppStorage.setOrCreate(AppStorageKeys.MINI_VISIBLE, false);
    this.speed = AppStore.instance.data.settings.defaultSpeed;
    this.bump();
    // 尽早预创建小窗控制器，保证刚进页就退桌面时系统能自动拉起小窗。
    if (AppStore.instance.data.settings.autoPip) {
      this.preparePiP();
    }
    await this.loadSource(episode);
  }

  /**
   * 从发现页接管正在播放的播放器：沿用当前画面、进度与弹幕游标，不再重新解析和加载。
   * 调用方需先移除自己的播放器监听，并把本地文件句柄移交过来。
   */
  async openFromFeed(dramaId: string, episode: number, player: media.AVPlayer,
    positionMs: number, durationMs: number, localFd: number, qualityLabel: string,
    danmakuSeries: string, danmakuVideo: string, speed: number): Promise<void> {
    Diary.instance.info('player', 'handoff drama=' + dramaId + ' episode=' + episode);
    this.discardFeedHandoff();
    this.fromFeed = true;
    if (this.dramaId !== dramaId) {
      this.episodePositions.clear();
    }
    this.dramaId = dramaId;
    this.episode = episode;
    this.episodeList = [];
    this.panelOpen = false;
    this.errorText = '';
    this.qualityLabel = qualityLabel;
    this.qualitiesCache = [];
    this.mediaCache.clear();
    this.prefetching.clear();
    this.pendingSeekMs = 0;
    this.positionMs = 0;
    this.durationMs = 0;
    // 沿用发现页正在使用的倍速，避免进播放页被重置成 1x。
    this.speed = speed > 0 ? speed : AppStore.instance.data.settings.defaultSpeed;
    // 先接管播放器再广播会话状态，避免播放页挂载时拿不到实例。
    this.closeLocalFile();
    this.localFd = localFd;
    this.avPlayer = player;
    this.bindPlayer(player);
    // 发现页移交的实例已解码过，直接沿用真实视频尺寸，避免小窗按默认 16:9 打开。
    this.videoWidth = player.width > 0 ? player.width : 0;
    this.videoHeight = player.height > 0 ? player.height : 0;
    this.applyPipAspectRatio();
    AppStorage.setOrCreate(AppStorageKeys.PLAYER_SESSION, true);
    AppStorage.setOrCreate(AppStorageKeys.PLAYER_VISIBLE, true);
    AppStorage.setOrCreate(AppStorageKeys.MINI_VISIBLE, false);
    if (AppStore.instance.data.settings.autoPip) {
      this.preparePiP();
    }
    try {
      player.videoScaleType = media.VideoScaleType.VIDEO_SCALE_TYPE_SCALED_ASPECT;
    } catch (error) {
      // 播放器已释放时忽略
    }
    this.prepared = true;
    this.durationMs = durationMs;
    this.positionMs = positionMs;
    this.playing = player.state === 'playing';
    // 等播放页的新 surface 就绪后由 onSurfaceReady 换绑，这里不猜测旧 surface。
    this.loading = true;
    this.danmakuSeries = danmakuSeries;
    this.danmakuVideo = danmakuVideo;
    this.danmakuBuckets.clear();
    this.danmakuNextStart =
      Math.floor(positionMs / PlayerManager.DANMAKU_WINDOW_MS) * PlayerManager.DANMAKU_WINDOW_MS;
    this.danmakuStopped = false;
    this.danmakuLoading = false;
    this.lastDanmakuCheck = 0;
    this.ensureDanmaku(positionMs);
    this.bump();
    try {
      const detail = await SourceManager.instance.detail(dramaId);
      if (this.dramaId === dramaId) {
        this.episodeList = detail.episodes;
        this.prefetchNeighbors(episode);
        this.bump();
      }
    } catch (error) {
      // 详情不可用时仍继续播放当前集
    }
  }

  private async loadSource(episode: number): Promise<void> {
    const token: number = ++this.openToken;
    const switching: boolean = this.episode !== episode;
    let restore: number = this.pendingSeekMs;
    if (switching) {
      // 切集前记录当前集进度；已播完的集不记忆，下次从头开始。
      if (this.positionMs > 0) {
        if (this.durationMs > 0 && this.positionMs >= this.durationMs - 1500) {
          this.episodePositions.delete(this.episode);
        } else {
          this.episodePositions.set(this.episode, this.positionMs);
        }
      }
      restore = this.episodePositions.get(episode) ?? 0;
    }
    this.episode = episode;
    this.loading = true;
    this.prepared = false;
    this.playing = false;
    this.durationMs = 0;
    this.positionMs = 0;
    this.pendingSeekMs = Math.max(0, restore);
    this.resetDanmaku();
    this.bump();
    try {
      // 离线时详情接口不可用，只要本地已有该集就继续播放。
      try {
        const detail = await SourceManager.instance.detail(this.dramaId);
        if (token !== this.openToken) {
          return;
        }
        this.episodeList = detail.episodes;
        const target: Episode | undefined =
          detail.episodes.find((item: Episode) => item.number === episode);
        if (target === undefined) {
          throw new Error('第 ' + episode + ' 集不存在');
        }
      } catch (error) {
        if (DownloadManager.instance.localPathFor(this.dramaId, episode,
          this.qualityLabel).length === 0) {
          throw error as Error;
        }
        hilog.info(0x0001, TAG, 'detail unavailable, playing offline episode %{public}d', episode);
      }
      const play: PlayMedia = await this.resolveMedia(episode);
      if (token !== this.openToken) {
        return;
      }
      // 默认清晰度不可用时按站源实际档位回退，界面显示实际生效值。
      if (play.qualityLabel.length > 0 && play.qualityLabel !== this.qualityLabel) {
        this.qualityLabel = play.qualityLabel;
        this.bump();
      }
      this.danmakuSeries = play.danmakuSeries;
      this.danmakuVideo = play.danmakuVideo;
      if (play.localPath.length > 0 && this.loadOfflineDanmaku(play.localPath)) {
        // 离线弹幕已一次性载入，不再请求站源。
      } else if (this.danmakuSeries.length > 0 && this.danmakuVideo.length > 0) {
        this.ensureDanmaku(0);
      }
      const player: media.AVPlayer = await this.ensurePlayer();
      if (token !== this.openToken) {
        return;
      }
      if (player.state !== 'idle') {
        await player.reset();
      }
      if (token !== this.openToken) {
        return;
      }
      const source: media.MediaSource = media.createMediaSourceWithUrl(play.url, play.headers);
      if (play.localPath.length > 0) {
        this.closeLocalFile();
        const file: fileIo.File = fileIo.openSync(play.localPath, fileIo.OpenMode.READ_ONLY);
        const stat: fileIo.Stat = fileIo.statSync(play.localPath);
        this.localFd = file.fd;
        player.fdSrc = { fd: file.fd, offset: 0, length: stat.size };
      } else {
        this.closeLocalFile();
        await player.setMediaSource(source);
      }
      this.loading = this.surfaceId.length === 0;
      this.bump();
      this.currentUrl = play.localPath.length > 0 ? play.localPath : play.url;
      if (play.localPath.length > 0) {
        PlaybackCache.instance.setActive(play.localPath);
      }
      hilog.info(0x0001, TAG, 'media resolved: %{public}s', this.currentUrl);
      Diary.instance.info('player', 'media episode=' + episode + ' quality=' +
        (this.qualityLabel.length > 0 ? this.qualityLabel : 'auto') +
        (play.localPath.length > 0 ? ' local' : ' online'));
      this.prefetchNeighbors(episode);
    } catch (error) {
      this.loading = false;
      this.errorText = '播放失败：' + (error as Error).message;
      this.bump();
      Diary.instance.error('player', 'load episode=' + episode + ' failed: ' +
        (error as Error).message);
      hilog.error(0x0001, TAG, 'load source failed: %{public}s', JSON.stringify(error));
    }
  }

  /** 取流优先用已下载的本地文件，其次复用预解析缓存。 */
  private async resolveMedia(episode: number): Promise<PlayMedia> {
    const cached: PlayMedia | undefined = this.mediaCache.get(episode);
    if (cached !== undefined) {
      return cached;
    }
    const pending: Promise<PlayMedia> | undefined = this.prefetching.get(episode);
    if (pending !== undefined) {
      const play: PlayMedia = await pending;
      const resolved: PlayMedia | undefined = this.mediaCache.get(episode);
      return resolved !== undefined ? resolved : play;
    }
    const localPath: string =
      DownloadManager.instance.localPathFor(this.dramaId, episode, this.qualityLabel);
    if (localPath.length > 0) {
      const offline: PlayMedia = new PlayMedia(localPath, {}, 0, '', localPath);
      this.mediaCache.set(episode, offline);
      return offline;
    }
    const play: PlayMedia =
      await SourceManager.instance.resolvePlay(this.dramaId, episode, this.qualityLabel);
    if (play.qualities.length > this.qualitiesCache.length) {
      this.qualitiesCache = play.qualities;
      hilog.info(0x0001, TAG, 'quality options: %{public}s', JSON.stringify(play.qualities));
    }
    this.mediaCache.set(episode, play);
    return play;
  }

  /** 预解析相邻集，切换时直接命中缓存，接近秒开。 */
  private prefetchNeighbors(episode: number): void {
    this.prefetch(episode + 1);
    // 上一集延后解析，避免红果解密并发抢占 CPU 造成播放卡顿。
    setTimeout(() => {
      this.prefetch(episode - 1);
    }, 2500);
  }

  private prefetch(episode: number): void {
    if (!AppStore.instance.data.settings.preopen) {
      return;
    }
    if (episode < 1 || episode > this.totalEpisodes()) {
      return;
    }
    if (this.mediaCache.has(episode) || this.prefetching.has(episode)) {
      return;
    }
    const dramaId: string = this.dramaId;
    const quality: string = this.qualityLabel;
    const startedAt: number = Date.now();
    const task: Promise<PlayMedia> = SourceManager.instance.resolvePlay(dramaId, episode, quality);
    this.prefetching.set(episode, task);
    task.then((play: PlayMedia) => {
      if (dramaId !== this.dramaId || quality !== this.qualityLabel) {
        return;
      }
      this.mediaCache.set(episode, play);
      if (play.qualities.length > this.qualitiesCache.length) {
        this.qualitiesCache = play.qualities;
      }
      hilog.info(0x0001, TAG, 'prefetch episode %{public}d ready in %{public}dms',
        episode, Date.now() - startedAt);
    }).catch((error: Error) => {
      hilog.warn(0x0001, TAG, 'prefetch episode %{public}d failed: %{public}s',
        episode, error.message);
    }).finally(() => {
      if (this.prefetching.get(episode) === task) {
        this.prefetching.delete(episode);
      }
    });
  }

  qualityOptions(): PlayQuality[] {
    return this.qualitiesCache;
  }

  /** 切换清晰度：保留当前播放进度重新取流。 */
  async setQuality(label: string): Promise<void> {
    if (label.length === 0 || label === this.qualityLabel) {
      return;
    }
    this.qualityLabel = label;
    this.bump();
    this.mediaCache.clear();
    this.prefetching.clear();
    this.pendingSeekMs = Math.max(0, this.positionMs);
    await this.loadSource(this.episode);
  }

  private async ensurePlayer(): Promise<media.AVPlayer> {
    if (this.avPlayer !== undefined) {
      return this.avPlayer;
    }
    const player: media.AVPlayer = await media.createAVPlayer();
    this.avPlayer = player;
    this.bindPlayer(player);
    return player;
  }

  /** 监听播放器事件；发现页移交过来的播放器也走同一套绑定。 */
  private bindPlayer(player: media.AVPlayer): void {
    player.on('stateChange', this.stateListener);
    player.on('timeUpdate', this.timeListener);
    player.on('durationUpdate', this.durationListener);
    player.on('videoSizeChange', this.sizeListener);
    player.on('error', this.errorListener);
  }

  private unbindPlayer(player: media.AVPlayer): void {
    try {
      player.off('stateChange', this.stateListener);
      player.off('timeUpdate', this.timeListener);
      player.off('durationUpdate', this.durationListener);
      player.off('videoSizeChange', this.sizeListener);
      player.off('error', this.errorListener);
    } catch (error) {
      // 播放器已释放时忽略
    }
  }

  private handleState(state: string): void {
    const player: media.AVPlayer | undefined = this.avPlayer;
    if (player === undefined) {
      return;
    }
    Diary.instance.info('player', 'state=' + state + ' episode=' + this.episode);
    this.bump();
    if (state === 'initialized') {
      if (this.surfaceId.length > 0) {
        player.surfaceId = this.surfaceId;
        player.prepare();
      }
      return;
    }
    if (state === 'prepared') {
      this.prepared = true;
      this.loading = false;
      this.durationMs = player.duration;
      player.videoScaleType = media.VideoScaleType.VIDEO_SCALE_TYPE_SCALED_ASPECT;
      if (player.width > 0 && player.height > 0) {
        this.videoWidth = player.width;
        this.videoHeight = player.height;
      }
      this.applyPipAspectRatio();
      hilog.info(0x0001, TAG, 'prepared video=%{public}dx%{public}d duration=%{public}d',
        player.width, player.height, this.durationMs);
      this.applySpeed();
      this.playing = true;
      this.loading = false;
      if (this.pendingSeekMs > 0) {
        const target: number = this.pendingSeekMs;
        this.pendingSeekMs = 0;
        this.positionMs = target;
        player.seek(target, media.SeekMode.SEEK_PREV_SYNC);
      }
      player.play();
      this.updatePipStatus();
      // 仅在开启自动小窗时预创建控制器；关闭时避免残留控制器在退后台被系统拉起。
      if (AppStore.instance.data.settings.autoPip) {
        this.preparePiP();
      }
      hilog.info(0x0001, TAG, 'prepared duration=%{public}d', this.durationMs);
      return;
    }
    if (state === 'playing') {
      this.playing = true;
      this.loading = false;
      this.updatePipStatus();
      return;
    }
    if (state === 'paused') {
      this.playing = false;
      this.loading = false;
      this.persistProgress(true);
      this.updatePipStatus();
      return;
    }
    if (state === 'completed') {
      this.playing = false;
      this.loading = false;
      this.persistProgress(true);
      if (this.sleepMode === 'episodeEnd') {
        this.pauseForSleep();
        return;
      }
      const hasNext: boolean = this.episode < this.totalEpisodes();
      if (hasNext && (AppStore.instance.data.settings.autoNext ||
        this.sleepMode === 'dramaEnd')) {
        Diary.instance.info('player', 'auto next episode=' + (this.episode + 1));
        this.loadSource(this.episode + 1);
      } else if (this.sleepMode === 'dramaEnd') {
        this.pauseForSleep();
      }
      return;
    }
    if (state === 'error') {
      this.loading = false;
      this.playing = false;
    }
  }

  onSurfaceReady(): void {
    const surface: string = this.xController.getXComponentSurfaceId();
    if (surface.length === 0) {
      return;
    }
    this.surfaceId = surface;
    const player: media.AVPlayer | undefined = this.avPlayer;
    if (player === undefined) {
      return;
    }
    // 发现页移交过来的播放器已在播放，换绑 surface 即可无缝续播。
    if (player.state !== 'idle' && player.state !== 'released') {
      try {
        player.surfaceId = surface;
      } catch (error) {
        hilog.warn(0x0001, TAG, 'rebind surface failed');
      }
    }
    if (player.state === 'initialized') {
      player.prepare();
    }
    this.loading = false;
    this.bump();
    // 播放页一出现就预创建小窗控制器：用户刚进页就退桌面时也能由系统自动拉起小窗。
    if (AppStore.instance.data.settings.autoPip) {
      this.preparePiP();
    }
  }

  /** 竖屏保留状态栏与导航栏，横屏才真正全屏隐藏。 */
  private async applySystemBars(): Promise<void> {
    try {
      const win: window.Window | undefined = AppContext.mainWindow;
      if (win !== undefined) {
        await win.setWindowLayoutFullScreen(true);
        if (this.landscape) {
          await win.setWindowSystemBarEnable([]);
        } else {
          await win.setWindowSystemBarEnable(['status', 'navigation']);
          SystemBars.applyPlayer();
        }
        await win.setWindowKeepScreenOn(true);
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'apply system bars failed');
    }
  }

  async enterImmersive(): Promise<void> {
    await this.applySystemBars();
  }

  async exitImmersive(): Promise<void> {
    try {
      const win: window.Window | undefined = AppContext.mainWindow;
      if (win !== undefined) {
        // 壳层本身也是全面屏，退出播放时恢复背景全面屏而不是回到安全区布局。
        await win.setWindowLayoutFullScreen(true);
        await win.setWindowSystemBarEnable(['status', 'navigation']);
        await win.setWindowKeepScreenOn(false);
        SystemBars.apply();
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'exit immersive failed');
    }
  }

  async toggleOrientation(): Promise<void> {
    await this.setLandscape(!this.landscape);
  }

  async setLandscape(value: boolean): Promise<void> {
    const win: window.Window | undefined = AppContext.mainWindow;
    if (win === undefined) {
      return;
    }
    try {
      if (value) {
        // 先固定进入横屏，保证按一下立刻横过来。
        await win.setPreferredOrientation(window.Orientation.LANDSCAPE);
      } else {
        await win.setPreferredOrientation(window.Orientation.PORTRAIT);
      }
      this.landscape = value;
      this.bump();
      await this.applySystemBars();
      this.applyPipAspectRatio();
      hilog.info(0x0001, TAG, 'orientation -> %{public}s', value ? 'landscape' : 'portrait');
      if (value) {
        // 横屏后交给传感器在左右两个横屏方向间切换；竖屏不做自动感应，避免横屏被转回竖屏。
        setTimeout(() => {
          if (!this.landscape) {
            return;
          }
          win.setPreferredOrientation(window.Orientation.AUTO_ROTATION_LANDSCAPE)
            .catch(() => {});
        }, 600);
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'set orientation failed');
    }
  }

  /** 设置定时关闭；duration 使用绝对结束时间，避免后台计时漂移。 */
  setSleepTimer(mode: string, minutes: number): void {
    this.clearSleepTicker();
    this.sleepMode = mode === 'duration' || mode === 'episodeEnd' ||
      mode === 'dramaEnd' ? mode : 'off';
    this.sleepEndAt = 0;
    this.sleepRemainingMs = 0;
    if (this.sleepMode === 'duration') {
      const limit: number = Math.max(1, Math.min(720, Math.round(minutes)));
      this.sleepEndAt = Date.now() + limit * 60000;
      this.sleepRemainingMs = limit * 60000;
      this.sleepTicker = setInterval(() => {
        this.tickSleep();
      }, 1000);
    }
    this.bump();
  }

  private tickSleep(): void {
    if (this.sleepMode !== 'duration' || this.sleepEndAt <= 0) {
      return;
    }
    this.sleepRemainingMs = Math.max(0, this.sleepEndAt - Date.now());
    this.bump();
    if (this.sleepRemainingMs <= 0) {
      this.pauseForSleep();
    }
  }

  private clearSleepTicker(): void {
    if (this.sleepTicker >= 0) {
      clearInterval(this.sleepTicker);
      this.sleepTicker = -1;
    }
  }

  private pauseForSleep(): void {
    Diary.instance.info('player', 'sleep timer fired mode=' + this.sleepMode);
    this.sleepMode = 'off';
    this.sleepRemainingMs = 0;
    this.sleepEndAt = 0;
    this.clearSleepTicker();
    const player: media.AVPlayer | undefined = this.avPlayer;
    if (player !== undefined && player.state === 'playing') {
      player.pause();
    }
    this.bump();
  }

  async castCurrent(): Promise<boolean> {
    const ok: boolean = await this.playerSession.cast(this.currentUrl, this.title(), this.episode);
    if (ok && this.playing) {
      const player: media.AVPlayer | undefined = this.avPlayer;
      if (player !== undefined && player.state === 'playing') {
        player.pause();
      }
    }
    return ok;
  }

  sleepLabel(): string {
    if (this.sleepMode === 'episodeEnd') {
      return '播完本集';
    }
    if (this.sleepMode === 'dramaEnd') {
      return '播完本剧';
    }
    if (this.sleepMode === 'duration') {
      const total: number = Math.ceil(this.sleepRemainingMs / 60000);
      return total + ' 分钟后关闭';
    }
    return '未开启';
  }

  togglePlay(): void {
    const player: media.AVPlayer | undefined = this.avPlayer;
    if (player === undefined) {
      return;
    }
    if (player.state === 'playing') {
      player.pause();
    } else if (player.state === 'paused' || player.state === 'prepared' ||
      player.state === 'completed') {
      if (player.state === 'completed') {
        player.seek(0, media.SeekMode.SEEK_PREV_SYNC);
      }
      player.play();
    }
  }

  seekTo(positionMs: number): void {
    const player: media.AVPlayer | undefined = this.avPlayer;
    if (player === undefined || this.durationMs <= 0) {
      return;
    }
    const target: number = Math.max(0, Math.min(positionMs, this.durationMs - 500));
    this.positionMs = target;
    player.seek(target, media.SeekMode.SEEK_PREV_SYNC);
  }

  seekBy(deltaMs: number): void {
    this.seekTo(this.positionMs + deltaMs);
  }

  next(): void {
    if (this.episode < this.totalEpisodes()) {
      this.loadSource(this.episode + 1);
    }
  }

  previous(): void {
    if (this.episode > 1) {
      this.loadSource(this.episode - 1);
    }
  }

  playEpisode(episode: number): void {
    if (episode !== this.episode) {
      this.loadSource(episode);
    }
  }

  setSpeed(speed: number): void {
    this.speed = speed;
    this.applySpeed();
    this.bump();
    AppStore.instance.updateSettings((settings) => {
      settings.defaultSpeed = speed;
    });
  }

  /** 长按临时倍速：只作用于当前播放，不改写用户默认倍速。 */
  setTempSpeed(speed: number): void {
    this.speed = speed;
    this.applySpeed();
    this.bump();
  }

  private applySpeed(): void {
    const player: media.AVPlayer | undefined = this.avPlayer;
    if (player === undefined) {
      return;
    }
    try {
      // API 20+ 支持任意倍速；低版本会抛错，回退到枚举档位。
      player.setPlaybackRate(this.speed);
    } catch (error) {
      player.setSpeed(playbackSpeedOf(this.speed));
    }
  }

  setVolume(value: number): void {
    const player: media.AVPlayer | undefined = this.avPlayer;
    if (player !== undefined && (player.state === 'playing' || player.state === 'paused' ||
      player.state === 'prepared' || player.state === 'completed')) {
      player.setVolume(Math.max(0, Math.min(1, value)));
    }
  }

  private loadOfflineDanmaku(videoPath: string): boolean {
    const sidecar: string = videoPath.endsWith('.mp4') ?
      videoPath.slice(0, videoPath.length - 4) + '.danmaku.json' :
      videoPath + '.danmaku.json';
    try {
      if (!fileIo.accessSync(sidecar)) {
        return false;
      }
      const content: string = fileIo.readTextSync(sidecar);
      const items: DanmakuItem[] = JSON.parse(content) as DanmakuItem[];
      if (items.length === 0) {
        return false;
      }
      this.danmakuBuckets.clear();
      this.danmakuBuckets.set(0, items);
      this.danmakuSeries = 'offline';
      this.danmakuVideo = 'offline';
      this.danmakuStopped = true;
      Diary.instance.info('player', 'offline danmaku loaded items=' + items.length);
      return true;
    } catch (error) {
      return false;
    }
  }

  private resetDanmaku(): void {
    this.danmakuSeries = '';
    this.danmakuVideo = '';
    this.danmakuBuckets.clear();
    this.danmakuNextStart = 0;
    this.danmakuStopped = false;
    this.danmakuLoading = false;
    this.lastDanmakuCheck = 0;
  }

  private static readonly DANMAKU_WINDOW_MS: number = 30000;
  /** 距下一段弹幕起点不足该值时提前拉取，保证滚动时不断档。 */
  private static readonly DANMAKU_LEAD_MS: number = 60000;

  /** 按接口游标顺序补齐弹幕；next_query_danmaku_list_time 决定下一段起点。 */
  private ensureDanmaku(positionMs: number): void {
    if (this.danmakuSeries.length === 0 || this.danmakuVideo.length === 0 ||
      this.danmakuLoading || this.danmakuStopped) {
      return;
    }
    const windowMs: number = PlayerManager.DANMAKU_WINDOW_MS;
    // 用户拖动进度条跳转后，直接从当前位置重新对齐拉取。
    if (positionMs > this.danmakuNextStart + windowMs * 2) {
      this.danmakuNextStart = Math.floor(positionMs / windowMs) * windowMs;
    }
    if (positionMs + PlayerManager.DANMAKU_LEAD_MS < this.danmakuNextStart) {
      return;
    }
    const startMs: number = this.danmakuNextStart;
    this.danmakuLoading = true;
    SourceManager.instance.danmaku(this.dramaId, this.danmakuSeries, this.danmakuVideo,
      startMs, startMs + windowMs).then((page) => {
        this.danmakuLoading = false;
        if (page === null) {
          this.danmakuNextStart = startMs + windowMs;
        } else {
          if (page.items.length > 0) {
            this.danmakuBuckets.set(startMs, page.items);
          }
          let next: number = page.nextMs;
          if (next <= startMs) {
            next = startMs + windowMs;
          }
          if (next - startMs < 5000) {
            next = startMs + 5000;
          }
          this.danmakuNextStart = next;
          if (this.durationMs > 0 && page.nextMs >= this.durationMs) {
            this.danmakuStopped = true;
          }
        }
        hilog.info(0x0001, TAG, 'danmaku cursor start=%{public}d next=%{public}d items=%{public}d',
          startMs, this.danmakuNextStart, page === null ? 0 : page.items.length);
        this.bump();
        this.ensureDanmaku(this.positionMs);
      }).catch((error: Error) => {
        this.danmakuLoading = false;
        this.bump();
        hilog.warn(0x0001, TAG, 'danmaku window %{public}d failed: %{public}s', startMs,
          error.message);
      });
  }

  /** 当前正在飞过的真实弹幕（生命周期 8 秒，与原版一致）。 */
  danmakuVisible(positionMs: number): DanmakuItem[] {
    const result: DanmakuItem[] = [];
    if (this.danmakuSeries.length === 0) {
      return result;
    }
    const all: DanmakuItem[] = [];
    for (const items of this.danmakuBuckets.values()) {
      for (const item of items) {
        all.push(item);
      }
    }
    const merged: DanmakuItem[] =
      mergeDanmakuItems(all, AppStore.instance.data.settings.danmakuMerge);
    for (const item of merged) {
      const age: number = positionMs - item.timeMs;
      if (age >= 0 && age < 8000) {
        result.push(item);
        if (result.length >= 24) {
          return result;
        }
      }
    }
    return result;
  }

  private persistProgress(force: boolean): void {
    if (this.dramaId.length === 0 || this.positionMs <= 0) {
      return;
    }
    const now: number = Date.now();
    if (!force && now - this.lastSaveAt < 5000) {
      return;
    }
    this.lastSaveAt = now;
    AppStore.instance.recordPlayback(this.dramaId, this.episode,
      this.positionMs, this.durationMs);
  }

  private closeLocalFile(): void {
    if (this.localFd >= 0) {
      try {
        fileIo.closeSync(this.localFd);
      } catch (error) {
      }
      this.localFd = -1;
    }
  }

  /** 关闭播放会话（释放播放器 / 画中画）。 */
  async close(): Promise<void> {
    if (this.endingSession) {
      return;
    }
    this.endingSession = true;
    this.persistProgress(true);
    this.clearSleepTicker();
    this.sleepMode = 'off';
    this.sleepRemainingMs = 0;
    this.playerSession.release();
    if (this.currentUrl.length > 0) {
      PlaybackCache.instance.clearActive(this.currentUrl);
    }
    this.sessionReady = false;
    this.pipIntent = 'close';
    this.panelOpen = false;
    // 先失效可见状态，避免异步结束期间退后台又满足活动会话条件被拉起小窗。
    AppStorage.setOrCreate(AppStorageKeys.PLAYER_VISIBLE, false);
    AppStorage.setOrCreate(AppStorageKeys.MINI_VISIBLE, false);
    AppStorage.setOrCreate(AppStorageKeys.PIP_ACTIVE, false);
    this.pipActive = false;
    this.playing = false;
    await this.stopPiP();
    await this.finishSession();
    this.endingSession = false;
  }

  /** 返回键：先关选集面板，再退出横屏，最后才结束播放会话。 */
  handleBack(): boolean {
    if (this.panelOpen) {
      this.setPanelOpen(false);
      return true;
    }
    if (this.landscape) {
      this.setLandscape(false);
      return true;
    }
    return false;
  }

  setPanelOpen(open: boolean): void {
    this.panelOpen = open;
    this.bump();
  }

  /** 真正结束会话：移除播放页与所有小窗状态，不触发 PiP 回跳。 */
  private async finishSession(): Promise<void> {
    this.panelOpen = false;
    // 有些结束路径不经过 close()，这里兜底释放画中画控制器并关闭自动进入。
    await this.stopPiP();
    // 播放页内调节过窗口亮度时，退出后恢复系统默认，避免整个应用被压暗。
    await this.resetWindowBrightness();
    await this.setLandscape(false);
    const keepForFeed: boolean = this.fromFeed && this.avPlayer !== undefined;
    const current: media.AVPlayer | undefined = this.avPlayer;
    if (current !== undefined) {
      if (keepForFeed) {
        this.stashForFeed(current);
      } else {
        try {
          await current.release();
        } catch (error) {
          hilog.warn(0x0001, TAG, 'release player failed');
        }
      }
      this.avPlayer = undefined;
    }
    if (!keepForFeed) {
      this.closeLocalFile();
    }
    this.fromFeed = false;
    AppStorage.setOrCreate(AppStorageKeys.PLAYER_SESSION, false);
    AppStorage.setOrCreate(AppStorageKeys.PLAYER_VISIBLE, false);
    AppStorage.setOrCreate(AppStorageKeys.MINI_VISIBLE, false);
    AppStorage.setOrCreate(AppStorageKeys.PIP_ACTIVE, false);
    this.pipActive = false;
    this.episodeList = [];
    this.prepared = false;
    this.playing = false;
    this.resetDanmaku();
    this.bump();
    AppStore.instance.notify();
  }

  /** 暂停并保存播放现场，交给发现页在回到前台时接管。 */
  private stashForFeed(player: media.AVPlayer): void {
    try {
      player.pause();
    } catch (error) {
      // 播放器已释放时忽略
    }
    this.unbindPlayer(player);
    this.feedHandoff = new FeedHandoff(player, this.dramaId, this.episode, this.positionMs,
      this.durationMs, this.localFd, this.qualityLabel, this.danmakuSeries, this.danmakuVideo,
      this.speed);
    this.localFd = -1;
    Diary.instance.info('player', 'handoff back to feed episode=' + this.episode);
  }

  /** 发现页取回移交的播放现场；剧集不匹配时释放，避免残留播放。 */
  takeFeedHandoff(dramaId: string): FeedHandoff | undefined {
    const handoff: FeedHandoff | undefined = this.feedHandoff;
    if (handoff === undefined) {
      return undefined;
    }
    this.feedHandoff = undefined;
    if (handoff.dramaId !== dramaId) {
      try {
        handoff.player.release();
      } catch (error) {
        // 已释放时忽略
      }
      if (handoff.localFd >= 0) {
        try {
          fileIo.closeSync(handoff.localFd);
        } catch (error) {
          // 已关闭时忽略
        }
      }
      return undefined;
    }
    return handoff;
  }

  private discardFeedHandoff(): void {
    const handoff: FeedHandoff | undefined = this.feedHandoff;
    if (handoff === undefined) {
      return;
    }
    this.feedHandoff = undefined;
    try {
      handoff.player.release();
    } catch (error) {
      // 已释放时忽略
    }
    if (handoff.localFd >= 0) {
      try {
        fileIo.closeSync(handoff.localFd);
      } catch (error) {
        // 已关闭时忽略
      }
    }
  }

  /** 用户在系统小窗点关闭/拖拽删除：结束会话，不回到播放页。 */
  private endFromPiPWindow(): void {
    if (this.endingSession) {
      return;
    }
    this.endingSession = true;
    this.pipIntent = 'close';
    this.pipActive = false;
    AppStorage.setOrCreate(AppStorageKeys.PIP_ACTIVE, false);
    AppStorage.setOrCreate(AppStorageKeys.PLAYER_VISIBLE, false);
    AppStorage.setOrCreate(AppStorageKeys.MINI_VISIBLE, false);
    this.finishSession().then(() => {
      this.endingSession = false;
    }).catch(() => {
      this.endingSession = false;
    });
  }

  /** 系统小窗恢复为全屏。 */
  private showPlayerFromPiP(): void {
    this.pipActive = false;
    AppStorage.setOrCreate(AppStorageKeys.PIP_ACTIVE, false);
    AppStorage.setOrCreate(AppStorageKeys.PLAYER_VISIBLE, true);
    AppStorage.setOrCreate(AppStorageKeys.MINI_VISIBLE, false);
    this.bump();
  }

  /** 从系统小窗主动恢复（应用回前台）。 */
  async restoreFromPiP(): Promise<void> {
    this.pipIntent = 'restore';
    await this.stopPiP();
    this.showPlayerFromPiP();
  }

  /** 下载当前集（使用设置中的默认下载清晰度）。 */
  async downloadEpisode(episode: number): Promise<string> {
    const title: string = this.title();
    const episodeTitle: string = '第 ' + episode + ' 集';
    const drama: Drama | undefined = this.drama();
    return DownloadManager.instance.enqueue(this.dramaId, title, episode, episodeTitle,
      '', drama === undefined ? '' : drama.cover,
      drama === undefined ? '' : drama.sourceId);
  }

  // ---------------- 画中画 ----------------

  canUsePiP(): boolean {
    try {
      return PiPWindow.isPiPEnabled();
    } catch (error) {
      return false;
    }
  }

  /** 按当前视频真实宽高更新 PiP 窗口比例（16:9 / 9:16 / 其他）。 */
  private applyPipAspectRatio(): void {
    const controller: PiPWindow.PiPController | undefined = this.pipController;
    if (controller === undefined || this.videoWidth <= 0 || this.videoHeight <= 0) {
      return;
    }
    try {
      controller.updateContentSize(this.videoWidth, this.videoHeight);
      hilog.info(0x0001, TAG, 'pip content size %{public}dx%{public}d',
        this.videoWidth, this.videoHeight);
    } catch (error) {
      hilog.warn(0x0001, TAG, 'update pip content size failed');
    }
  }

  private async preparePiP(): Promise<void> {
    if (this.pipController !== undefined) {
      return;
    }
    if (this.pipPreparePromise !== undefined) {
      await this.pipPreparePromise;
      return;
    }
    this.pipPreparePromise = this.doPreparePiP();
    await this.pipPreparePromise;
    this.pipPreparePromise = undefined;
  }

  private async doPreparePiP(): Promise<void> {
    if (!this.canUsePiP() || AppContext.context === undefined) {
      return;
    }
    const epoch: number = this.pipEpoch;
    try {
      const config: PiPWindow.PiPConfiguration = {
        context: AppContext.context,
        componentController: this.xController,
        templateType: PiPWindow.PiPTemplateType.VIDEO_PLAY,
        contentWidth: this.videoWidth > 0 ? this.videoWidth : 1280,
        contentHeight: this.videoHeight > 0 ? this.videoHeight : 720,
        controlGroups: [
          PiPWindow.VideoPlayControlGroup.VIDEO_PREVIOUS_NEXT
        ]
      };
      const controller: PiPWindow.PiPController = await PiPWindow.create(config);
      if (epoch !== this.pipEpoch) {
        await controller.stopPiP();
        return;
      }
      this.pipController = controller;
      this.applyPipAspectRatio();
      controller.on('stateChange', (state: PiPWindow.PiPState, reason: string) => {
        hilog.info(0x0001, TAG, 'PiP state=%{public}d reason=%{public}s intent=%{public}s',
          state, reason, this.pipIntent);
        if (state === PiPWindow.PiPState.STARTED) {
          this.pipActive = true;
          AppStorage.setOrCreate(AppStorageKeys.PIP_ACTIVE, true);
          AppStorage.setOrCreate(AppStorageKeys.PLAYER_VISIBLE, false);
          AppStorage.setOrCreate(AppStorageKeys.MINI_VISIBLE, false);
          this.bump();
          return;
        }
        if (state === PiPWindow.PiPState.ABOUT_TO_RESTORE ||
          reason === 'panelActionRestore') {
          // 用户在小窗点“恢复”：回到全屏播放页。
          this.showPlayerFromPiP();
          return;
        }
        if (state === PiPWindow.PiPState.STOPPED) {
          if (reason === 'panelActionDelete' || reason === 'dragDelete' || reason === 'other') {
            // 用户关闭/拖删小窗：结束会话，不回到播放器。
            this.endFromPiPWindow();
            return;
          }
          if (this.pipIntent === 'restore') {
            this.showPlayerFromPiP();
          } else if (this.pipIntent === 'keep' && !this.endingSession) {
            // 未知原因被系统关闭：按结束会话处理，避免莫名回跳播放页。
            this.endFromPiPWindow();
          }
          return;
        }
        if (state === PiPWindow.PiPState.ERROR) {
          this.endFromPiPWindow();
        }
      });
      controller.on('controlEvent', (event: PiPWindow.ControlEventParam) => {
        this.handlePipControl(event.controlType);
      });
      controller.setAutoStartEnabled(AppStore.instance.data.settings.autoPip);
      this.bump();
      hilog.info(0x0001, TAG, 'PiP controller ready');
    } catch (error) {
      this.pipController = undefined;
      hilog.error(0x0001, TAG, 'prepare PiP failed: %{public}s', JSON.stringify(error));
    }
  }

  async enterPiP(): Promise<void> {
    if (this.pipActive || this.pipStarting || this.endingSession) {
      return;
    }
    this.pipIntent = 'keep';
    hilog.info(0x0001, TAG, 'enterPiP requested');
    if (!this.canUsePiP()) {
      return;
    }
    this.pipStarting = true;
    const epoch: number = this.pipEpoch;
    try {
      if (this.pipController === undefined) {
        await this.preparePiP();
      }
      const controller: PiPWindow.PiPController | undefined = this.pipController;
      if (controller === undefined || epoch !== this.pipEpoch) {
        return;
      }
      controller.setAutoStartEnabled(AppStore.instance.data.settings.autoPip);
      this.applyPipAspectRatio();
      await controller.startPiP();
      if (epoch !== this.pipEpoch) {
        return;
      }
      this.pipActive = true;
      AppStorage.setOrCreate(AppStorageKeys.PIP_ACTIVE, true);
      AppStorage.setOrCreate(AppStorageKeys.PLAYER_VISIBLE, false);
      AppStorage.setOrCreate(AppStorageKeys.MINI_VISIBLE, false);
      this.bump();
    } catch (error) {
      hilog.error(0x0001, TAG, 'enter PiP failed: %{public}s', JSON.stringify(error));
      this.pipActive = false;
      AppStorage.setOrCreate(AppStorageKeys.PIP_ACTIVE, false);
      AppStorage.setOrCreate(AppStorageKeys.PLAYER_VISIBLE, true);
      this.bump();
    } finally {
      this.pipStarting = false;
    }
  }

  updateAutoPip(enabled: boolean): void {
    const controller: PiPWindow.PiPController | undefined = this.pipController;
    if (controller !== undefined) {
      try {
        controller.setAutoStartEnabled(enabled);
      } catch (error) {
        hilog.warn(0x0001, TAG, 'update auto PiP failed');
      }
    }
  }

  private handlePipControl(type: PiPWindow.PiPControlType): void {
    if (type === PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE) {
      this.togglePlay();
    } else if (type === PiPWindow.PiPControlType.VIDEO_PREVIOUS) {
      this.previous();
    } else if (type === PiPWindow.PiPControlType.VIDEO_NEXT) {
      this.next();
    } else if (type === PiPWindow.PiPControlType.FAST_FORWARD) {
      this.seekBy(10000);
    } else if (type === PiPWindow.PiPControlType.FAST_BACKWARD) {
      this.seekBy(-10000);
    }
  }

  private updatePipStatus(): void {
    const controller: PiPWindow.PiPController | undefined = this.pipController;
    if (controller === undefined) {
      return;
    }
    try {
      controller.updatePiPControlStatus(PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE,
        this.playing ? PiPWindow.PiPControlStatus.PLAY : PiPWindow.PiPControlStatus.PAUSE);
    } catch (error) {
      hilog.warn(0x0001, TAG, 'update PiP status failed');
    }
  }

  async stopPiP(): Promise<void> {
    this.pipEpoch++;
    this.pipStarting = false;
    const controller: PiPWindow.PiPController | undefined = this.pipController;
    this.pipController = undefined;
    if (controller !== undefined) {
      try {
        // 先关闭自动进入，避免退后台时系统再次拉起残留小窗。
        controller.setAutoStartEnabled(false);
      } catch (error) {
        hilog.warn(0x0001, TAG, 'disable auto PiP failed');
      }
      try {
        await controller.stopPiP();
      } catch (error) {
        hilog.warn(0x0001, TAG, 'stop PiP failed');
      }
    }
    this.pipActive = false;
    AppStorage.setOrCreate(AppStorageKeys.PIP_ACTIVE, false);
  }

  /** 是否存在有效的活动播放会话（会话存在、播放页可见、已准备且正在播放）。 */
  private hasActivePlayback(): boolean {
    if (this.endingSession) {
      return false;
    }
    const session: boolean = AppStorage.get<boolean>(AppStorageKeys.PLAYER_SESSION) ?? false;
    const visible: boolean = AppStorage.get<boolean>(AppStorageKeys.PLAYER_VISIBLE) ?? false;
    return session && visible && this.prepared && this.playing &&
      this.durationMs > 0 && this.avPlayer !== undefined;
  }

  /** 是否存在播放会话（不要求已开始播放，刚进页加载中也可进入小窗）。 */
  private hasPlayerSession(): boolean {
    if (this.endingSession) {
      return false;
    }
    const session: boolean = AppStorage.get<boolean>(AppStorageKeys.PLAYER_SESSION) ?? false;
    const visible: boolean = AppStorage.get<boolean>(AppStorageKeys.PLAYER_VISIBLE) ?? false;
    return session && visible;
  }

  /** 应用切后台（Home / 任务键）：仅在有效播放会话下自动进入系统画中画。 */
  onAppBackground(): void {
    const visible: boolean = AppStorage.get<boolean>(AppStorageKeys.PLAYER_VISIBLE) ?? false;
    hilog.info(0x0001, TAG, 'app background playing=%{public}s visible=%{public}s prepared=%{public}s',
      this.playing.toString(), visible.toString(), this.prepared.toString());
    if (this.pipActive) {
      return;
    }
    if (this.hasActivePlayback() && AppStore.instance.data.settings.backgroundPlayback) {
      this.playerSession.startBackground();
    }
    if (!this.hasPlayerSession() || !AppStore.instance.data.settings.autoPip) {
      // 没有活动会话时顺手清掉可能残留的控制器，避免下一次退后台弹出小窗。
      this.stopPiP();
      return;
    }
    // 控制器可能尚未创建：enterPiP 内部会先 prepare 再 start。
    this.enterPiP();
  }

  /** 应用回到前台：画中画转为应用内全屏播放。 */
  onAppForeground(): void {
    this.playerSession.stopBackground();
    if (this.pipActive) {
      this.restoreFromPiP();
    }
  }

  getProgress(): number {
    if (this.durationMs <= 0) {
      return 0;
    }
    return this.positionMs / this.durationMs;
  }

  async setWindowBrightness(value: number): Promise<void> {
    try {
      const win: window.Window | undefined = AppContext.mainWindow;
      if (win !== undefined) {
        await win.setWindowBrightness(value);
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'set brightness failed');
    }
  }

  async resetWindowBrightness(): Promise<void> {
    try {
      const win: window.Window | undefined = AppContext.mainWindow;
      if (win !== undefined) {
        await win.setWindowBrightness(-1);
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'reset brightness failed');
    }
  }
}
