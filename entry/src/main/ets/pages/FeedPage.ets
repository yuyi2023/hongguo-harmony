import { image } from '@kit.ImageKit';
import { media } from '@kit.MediaKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { Drama, Settings } from '../model/Models';
import { DanmakuItem, DanmakuPage, PlayMedia } from '../source/SourceTypes';
import { Theme } from '../model/Theme';
import { AppContext, AppStorageKeys, AppStore, Nav } from '../store/AppStore';
import { FeedRecommender } from '../source/FeedRecommender';
import { SourceManager } from '../source/SourceManager';
import { CoverStore } from '../source/CoverStore';
import { PlayerManager, playbackSpeedOf } from '../player/PlayerManager';
import { toast, formatTime, shouldBlurCover } from '../components/Common';
import { SystemBars } from '../components/SystemBars';
import { DanmakuLayer, mergeDanmakuItems } from '../components/Danmaku';

const FEED_DANMAKU_WINDOW_MS: number = 30000;
const FEED_DANMAKU_LEAD_MS: number = 60000;

/** 竖向短视频流的数据源：追加式更新，避免整页重建打断当前播放。 */
class FeedDataSource implements IDataSource {
  private items: Drama[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): Drama {
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const index: number = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }

  reset(items: Drama[]): void {
    this.items = items.slice();
    this.listeners.forEach((listener: DataChangeListener) => {
      listener.onDataReloaded();
    });
  }

  append(items: Drama[]): void {
    const start: number = this.items.length;
    items.forEach((item: Drama) => {
      this.items.push(item);
    });
    this.listeners.forEach((listener: DataChangeListener) => {
      for (let offset = 0; offset < items.length; offset++) {
        listener.onDataAdd(start + offset);
      }
    });
  }
}

/**
 * 发现（短视频流）：直接播放首页推荐列表每个作品的第一集。
 * 上滑切换作品，当前/上一条/下一条各持有一个 AVPlayer，下一条提前 prepare 保证秒切。
 */
@Component
export struct FeedPage {
  @StorageLink(AppStorageKeys.SHELL_TAB) @Watch('onTabChanged') tabKey: string = 'discover';
  @StorageLink(AppStorageKeys.PLAYER_VISIBLE) playerVisible: boolean = false;
  @StorageLink(AppStorageKeys.SOURCE_REVISION) @Watch('onSourceChanged') sourceRevision: number = 0;
  @StorageLink(AppStorageKeys.SHELL_BAR_SPACE) barSpace: number = 92;
  @State items: Drama[] = [];
  @State activeIndex: number = 0;
  @State loading: boolean = true;
  @State loadingMore: boolean = false;
  @State errorText: string = '';
  private dataSource: FeedDataSource = new FeedDataSource();
  private swiperController: SwiperController = new SwiperController();
  /** 按下/抬起的纵向位置与起始索引：用松手时的最终位移判断是否补切页。 */
  private touchStartY: number = -1;
  private touchEndY: number = -1;
  private dragStartIndex: number = -1;
  /** 拖动中最后一次有效移动的时间与位置：停住超过阈值后松手不切页。 */
  private lastMoveAt: number = 0;
  private lastMoveY: number = 0;
  private holdCancel: boolean = false;
  private restoringFromHold: boolean = false;
  private static readonly HOLD_CANCEL_MS: number = 200;
  private hasMore: boolean = false;
  private requestToken: number = 0;
  /** 当前作品开始展示的时间：用于快速划过 / 长时间观看的偏好反馈。 */
  private visibleSince: number = 0;

  aboutToAppear(): void {
    SystemBars.applyFeed();
    FeedRecommender.instance.init(AppContext.context);
    this.reload(true);
  }

  private onTabChanged(): void {
    // 切走时子项会因 active 变化自动暂停，这里只处理回到本页时的恢复。
  }

  private onSourceChanged(): void {
    FeedRecommender.instance.reset();
    this.reload(true);
  }

  private async reload(resetIndex: boolean): Promise<void> {
    const token: number = ++this.requestToken;
    this.loading = true;
    this.errorText = '';
    if (resetIndex) {
      this.activeIndex = 0;
      AppStorage.setOrCreate(AppStorageKeys.FEED_ACTIVE_INDEX, 0);
      this.items = [];
      this.dataSource.reset([]);
    }
    try {
      const batch: Drama[] = await FeedRecommender.instance.next(10);
      if (token !== this.requestToken) {
        return;
      }
      this.items = this.dedupe(batch);
      this.hasMore = FeedRecommender.instance.hasMore();
      this.dataSource.reset(this.items);
      this.loading = false;
      this.visibleSince = Date.now();
    } catch (error) {
      if (token !== this.requestToken) {
        return;
      }
      this.loading = false;
      this.errorText = (error as Error).message;
    }
  }

  /** 触底前预取下一批，保持连续上滑不断流。 */
  private maybeLoadMore(index: number): void {
    if (!this.hasMore || this.loadingMore || this.items.length === 0) {
      return;
    }
    if (index < this.items.length - 2) {
      return;
    }
    this.loadingMore = true;
    const token: number = this.requestToken;
    FeedRecommender.instance.next(12).then((batch: Drama[]) => {
      if (token !== this.requestToken) {
        this.loadingMore = false;
        return;
      }
      const fresh: Drama[] = this.dedupe(batch).filter((item: Drama) =>
        !this.items.some((known: Drama) => known.id === item.id));
      if (fresh.length > 0) {
        this.items = this.items.concat(fresh);
        this.dataSource.append(fresh);
      }
      this.hasMore = FeedRecommender.instance.hasMore();
      this.loadingMore = false;
    }).catch((error: Error) => {
      this.loadingMore = false;
    });
  }

  /** 根据上一件作品的停留时长反馈偏好：过快划过降权，停留较久加权。 */
  private settleDwell(nextIndex: number): void {
    const previous: Drama | undefined = this.items[this.activeIndex];
    const since: number = this.visibleSince;
    if (previous === undefined || since <= 0 || nextIndex === this.activeIndex) {
      return;
    }
    const dwell: number = Date.now() - since;
    if (dwell < 2500) {
      FeedRecommender.instance.noteSkip(previous);
    } else if (dwell >= 15000) {
      FeedRecommender.instance.noteWatch(previous, dwell);
    }
  }

  private dedupe(items: Drama[]): Drama[] {
    const result: Drama[] = [];
    const seen: Set<string> = new Set<string>();
    items.forEach((item: Drama) => {
      if (!seen.has(item.id)) {
        seen.add(item.id);
        result.push(item);
      }
    });
    return result;
  }

  /** 拖动时 Swiper 逐帧跟手；手指抬起后若原生只回弹，再按松手位置补一次切换。 */
  private onDragFrame(index: number): void {
    if (this.dragStartIndex < 0) {
      this.dragStartIndex = index;
    }
  }

  private trackTouch(event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      this.touchStartY = event.touches.length > 0 ? event.touches[0].y : -1;
      this.touchEndY = -1;
      this.lastMoveY = this.touchStartY;
      this.lastMoveAt = Date.now();
      this.holdCancel = false;
      return;
    }
    if (event.type === TouchType.Move) {
      const y: number = event.touches.length > 0 ? event.touches[0].y : this.lastMoveY;
      if (Math.abs(y - this.lastMoveY) > 4) {
        this.lastMoveY = y;
        this.lastMoveAt = Date.now();
      }
      return;
    }
    if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      if (event.changedTouches.length > 0) {
        this.touchEndY = event.changedTouches[0].y;
      } else if (event.touches.length > 0) {
        this.touchEndY = event.touches[0].y;
      }
      this.holdCancel = this.lastMoveAt > 0 &&
        Date.now() - this.lastMoveAt >= FeedPage.HOLD_CANCEL_MS;
    }
  }

  private onSwipeSettle(index: number): void {
    const start: number = this.dragStartIndex;
    const startY: number = this.touchStartY;
    const endY: number = this.touchEndY;
    const cancelled: boolean = this.holdCancel;
    this.dragStartIndex = -1;
    this.touchStartY = -1;
    this.touchEndY = -1;
    this.holdCancel = false;
    this.lastMoveAt = 0;
    // 停住后松手：若原生已翻页则回到原页，否则保持原位。
    if (cancelled) {
      if (start >= 0 && index !== start) {
        this.restoringFromHold = true;
        this.swiperController.changeIndex(start, true);
      }
      return;
    }
    // 手指已滑回原位时 endY 接近 startY，不补切页，保证可以取消切换。
    if (start < 0 || index !== start || startY < 0 || endY < 0) {
      return;
    }
    const dy: number = startY - endY;
    if (Math.abs(dy) < 64) {
      return;
    }
    if (dy > 0) {
      this.swiperController.showNext();
    } else {
      this.swiperController.showPrevious();
    }
  }

  private openWork(drama: Drama, episode: number = 1): void {
    // 进入作品播放页；返回后短视频流保持原位置。
    PlayerManager.instance.open(drama.id, episode);
  }

  /** 接管发现页正在播放的实例，进入播放页时不重新解析、不重新加载。 */
  private adoptPlayback(drama: Drama, episode: number, player: media.AVPlayer,
    positionMs: number, durationMs: number, localFd: number, qualityLabel: string,
    series: string, video: string, speed: number): void {
    PlayerManager.instance.openFromFeed(drama.id, episode, player, positionMs, durationMs,
      localFd, qualityLabel, series, video, speed);
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Swiper(this.swiperController) {
        LazyForEach(this.dataSource, (drama: Drama, index: number) => {
          FeedItem({
            drama: drama,
            index: index,
            barSpace: this.barSpace,
            onOpen: (item: Drama, episode: number = 1) => {
              this.openWork(item, episode);
            },
            onHandoff: (item: Drama, episode: number, player: media.AVPlayer, positionMs: number,
              durationMs: number, localFd: number, qualityLabel: string,
              series: string, video: string, speed: number) => {
              this.adoptPlayback(item, episode, player, positionMs, durationMs, localFd,
                qualityLabel, series, video, speed);
            }
          })
        }, (drama: Drama) => drama.id)
      }
      .vertical(true)
      .loop(false)
      .indicator(false)
      .cachedCount(1)
      .duration(260)
      .curve(Curve.EaseOut)
      .index(this.activeIndex)
      .width('100%')
      .height('100%')
      .onChange((index: number) => {
        if (this.restoringFromHold) {
          this.restoringFromHold = false;
        } else {
          this.settleDwell(index);
        }
        this.activeIndex = index;
        this.visibleSince = Date.now();
        AppStorage.setOrCreate(AppStorageKeys.FEED_ACTIVE_INDEX, index);
        this.maybeLoadMore(index);
      })
      .onTouch((event: TouchEvent) => {
        this.trackTouch(event);
      })
      .onGestureSwipe((index: number) => {
        this.onDragFrame(index);
      })
      .onAnimationEnd((index: number) => {
        this.onSwipeSettle(index);
      })

      if (this.loading && this.items.length === 0) {
        Column({ space: 12 }) {
          LoadingProgress().width(36).height(36).color('#FFFFFF')
          Text('正在准备推荐视频…')
            .fontSize(12)
            .fontColor('#CCFFFFFF')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      }

      if (!this.loading && this.items.length === 0) {
        Column({ space: 12 }) {
          Text(this.errorText.length > 0 ? this.errorText :
            '暂无推荐内容')
            .fontSize(14)
            .fontColor('#FFFFFF')
            .textAlign(TextAlign.Center)
            .padding({ left: 32, right: 32 })
          Text(this.errorText.indexOf('安装站源') >= 0 ? '去安装站源' : '点击重试')
            .fontSize(13)
            .fontColor(Theme.colors().primary)
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            .backgroundColor('rgba(255,255,255,0.12)')
            .borderRadius(999)
            .onClick(() => {
              if (this.errorText.indexOf('安装站源') >= 0) {
                Nav.go('sources');
              } else {
                this.reload(true);
              }
            })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      }

    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
    .clip(true)
  }
}

/** 单个作品：封面 + 内嵌视频 + 红果式信息层。 */
@Component
struct FeedItem {
  @Prop drama: Drama = new Drama('', '', '', '', '', [], 0, '', '', '', '', false, []);
  @Prop index: number = 0;
  /** 通过 AppStorage 广播，避免 LazyForEach 复用组件时 @Prop 不刷新导致切页不暂停。 */
  @StorageLink(AppStorageKeys.FEED_ACTIVE_INDEX) @Watch('onFeedState') feedIndex: number = 0;
  @StorageLink(AppStorageKeys.SHELL_TAB) @Watch('onFeedState') tabKey: string = 'discover';
  @StorageLink(AppStorageKeys.PLAYER_VISIBLE) @Watch('onFeedState') playerVisible: boolean = false;
  @Prop barSpace: number = 92;
  onOpen: (drama: Drama, episode?: number) => void = () => {
  };
  /** 把正在播放的实例移交给全屏播放器，实现无缝跳转。 */
  onHandoff: (drama: Drama, episode: number, player: media.AVPlayer, positionMs: number,
    durationMs: number, localFd: number, qualityLabel: string, series: string,
    video: string, speed: number) => void = () => {
  };
  @State cover: image.PixelMap | undefined = undefined;
  @State ready: boolean = false;
  @State failed: boolean = false;
  @State playing: boolean = false;
  @State userPaused: boolean = false;
  @State currentEpisode: number = 1;
  @State followed: boolean = false;
  @State coverBlur: boolean = false;
  @State videoW: number = 0;
  @State videoH: number = 0;
  @State viewW: number = 360;
  @State viewH: number = 640;
  @State seekPreview: boolean = false;
  @State seekTargetMs: number = 0;
  @State seekDeltaMs: number = 0;
  @State boostHint: string = '';
  @State danmakuItems: DanmakuItem[] = [];
  @StorageLink(AppStorageKeys.PLAYER_SESSION) @Watch('onFeedState') playerSession: boolean = false;
  @StorageLink(AppStorageKeys.DATA_REVISION) @Watch('onSettingsChanged') dataRevision: number = 0;
  private settings: Settings = new Settings();
  private player: media.AVPlayer | undefined = undefined;
  private xController: XComponentController = new XComponentController();
  private surfaceId: string = '';
  private initialized: boolean = false;
  private prepared: boolean = false;
  private attached: boolean = false;
  private prepareStarted: boolean = false;
  private destroyed: boolean = false;
  private localFd: number = -1;
  private positionMs: number = 0;
  private durationMs: number = 0;
  private qualityLabel: string = '';
  private seekBaseMs: number = 0;
  private seekTargetBaseMs: number = 0;
  private gestureMode: string = '';
  private boostActive: boolean = false;
  private boostBackup: number = 1;
  /** 发现页基准倍速：跟随设置里的默认倍速，长按唤醒临时倍速后恢复到它。 */
  private baseSpeed: number = 1;
  private interacted: boolean = false;
  private wasActive: boolean = false;
  private handedOff: boolean = false;
  private danmakuSeries: string = '';
  private danmakuVideo: string = '';
  private danmakuBuckets: Map<number, DanmakuItem[]> = new Map<number, DanmakuItem[]>();
  private danmakuNextStart: number = 0;
  private danmakuLoading: boolean = false;
  private danmakuStopped: boolean = false;
  private lastDanmakuRefresh: number = 0;
  private lastDanmakuCheck: number = 0;
  private stateHandler = (state: string): void => {
    this.handleState(state);
  };
  private timeHandler = (time: number): void => {
    this.positionMs = time;
    const now: number = Date.now();
    if (now - this.lastDanmakuRefresh >= 500) {
      this.lastDanmakuRefresh = now;
      this.refreshDanmaku(time);
      this.loadDanmaku(time);
    }
  };
  private durationHandler = (duration: number): void => {
    if (duration > 0) {
      this.durationMs = duration;
    }
  };
  private sizeHandler = (width: number, height: number): void => {
    if (width > 0 && height > 0) {
      this.videoW = width;
      this.videoH = height;
    }
  };
  private errorHandler = (error: BusinessError): void => {
    this.failed = true;
    this.ready = false;
  };

  aboutToAppear(): void {
    this.followed = AppStore.instance.isFollowed(this.drama.id);
    this.settings = AppStore.instance.data.settings.clone();
    this.baseSpeed = this.settings.defaultSpeed > 0 ? this.settings.defaultSpeed : 1;
    this.coverBlur = AppStorage.get<boolean>(AppStorageKeys.COVER_BLUR_ON) ?? false;
    this.loadCover();
    if (this.isActive() && this.adoptFromPlayer()) {
      this.wasActive = true;
      return;
    }
    if (this.shouldPrepare()) {
      this.prepare();
    }
    this.wasActive = this.isActive();
    if (this.isActive() && this.prepared) {
      this.playNow();
    }
  }

  aboutToDisappear(): void {
    this.destroyed = true;
    const player: media.AVPlayer | undefined = this.player;
    this.player = undefined;
    if (player !== undefined) {
      try {
        player.release();
      } catch (error) {
        // 已释放时忽略
      }
    }
    if (this.localFd >= 0) {
      try {
        fileIo.closeSync(this.localFd);
      } catch (error) {
        // 已关闭时忽略
      }
      this.localFd = -1;
    }
  }

  private isActive(): boolean {
    return this.index === this.feedIndex && this.tabKey === 'feed' &&
      !this.playerVisible && !this.playerSession;
  }

  private shouldPrepare(): boolean {
    return this.index >= this.feedIndex - 1 && this.index <= this.feedIndex + 1;
  }

  private onSettingsChanged(): void {
    this.settings = AppStore.instance.data.settings.clone();
    this.coverBlur = AppStorage.get<boolean>(AppStorageKeys.COVER_BLUR_ON) ?? false;
    this.baseSpeed = this.settings.defaultSpeed > 0 ? this.settings.defaultSpeed : 1;
    const player: media.AVPlayer | undefined = this.player;
    if (player !== undefined && this.prepared && !this.boostActive) {
      this.applyRate(player, this.baseSpeed);
    }
  }

  private onFeedState(): void {
    const active: boolean = this.isActive();
    if (active) {
      SystemBars.applyFeed();
    }
    if (this.wasActive && !active) {
      this.interacted = true;
    }
    this.wasActive = active;
    if (active && this.handedOff) {
      // 播放页关闭：优先取回正在播放的实例，取不到再走普通加载。
      this.handedOff = false;
      this.prepareStarted = false;
      this.prepared = false;
      this.attached = false;
      this.initialized = false;
      this.localFd = -1;
      this.danmakuItems = [];
      if (this.adoptFromPlayer()) {
        return;
      }
    }
    if (this.shouldPrepare()) {
      this.prepare();
    }
    if (active) {
      this.playNow();
    } else {
      this.pauseNow();
    }
  }

  private async loadCover(): Promise<void> {
    if (this.drama.cover.length === 0) {
      return;
    }
    const referer: string = SourceManager.instance.baseUrlOf(this.drama.sourceId);
    const pixel: image.PixelMap | undefined = await CoverStore.instance.load(this.drama.cover, referer);
    if (!this.destroyed && pixel !== undefined) {
      this.cover = pixel;
    }
  }

  private async prepare(): Promise<void> {
    if (this.prepareStarted || this.destroyed) {
      return;
    }
    this.prepareStarted = true;
    this.currentEpisode = 1;
    this.danmakuBuckets.clear();
    this.danmakuNextStart = 0;
    this.danmakuStopped = false;
    try {
      const quality: string = this.settings.defaultPlayQuality;
      const play: PlayMedia = await SourceManager.instance.resolvePlay(this.drama.id, 1, quality);
      if (this.destroyed) {
        return;
      }
      this.qualityLabel = play.qualityLabel;
      this.danmakuSeries = play.danmakuSeries;
      this.danmakuVideo = play.danmakuVideo;
      const player: media.AVPlayer = await media.createAVPlayer();
      if (this.destroyed) {
        player.release();
        return;
      }
      this.player = player;
      player.loop = false;
      player.on('stateChange', this.stateHandler);
      player.on('timeUpdate', this.timeHandler);
      player.on('durationUpdate', this.durationHandler);
      player.on('videoSizeChange', this.sizeHandler);
      player.on('error', this.errorHandler);
      if (this.settings.danmaku && this.danmakuSeries.length > 0 &&
        this.danmakuVideo.length > 0) {
        this.loadDanmaku(0);
      }
      if (play.localPath.length > 0) {
        // 红果等站源会先解密到本地文件，直接播 URL 会解码失败。
        const file: fileIo.File = fileIo.openSync(play.localPath, fileIo.OpenMode.READ_ONLY);
        const stat: fileIo.Stat = fileIo.statSync(play.localPath);
        this.localFd = file.fd;
        player.fdSrc = { fd: file.fd, offset: 0, length: stat.size };
      } else {
        const source: media.MediaSource = media.createMediaSourceWithUrl(play.url, play.headers);
        await player.setMediaSource(source);
      }
    } catch (error) {
      this.failed = true;
      this.ready = false;
    }
  }

  /** 按时间窗拉取弹幕；与全屏播放器共用同一套游标策略。 */
  private loadDanmaku(positionMs: number): void {
    if (this.danmakuSeries.length === 0 || this.danmakuVideo.length === 0 ||
      this.danmakuLoading || this.danmakuStopped) {
      return;
    }
    const windowMs: number = FEED_DANMAKU_WINDOW_MS;
    if (positionMs > this.danmakuNextStart + windowMs * 2) {
      this.danmakuNextStart = Math.floor(positionMs / windowMs) * windowMs;
    }
    if (positionMs + FEED_DANMAKU_LEAD_MS < this.danmakuNextStart) {
      return;
    }
    const startMs: number = this.danmakuNextStart;
    this.danmakuLoading = true;
    SourceManager.instance.danmaku(this.drama.id, this.danmakuSeries, this.danmakuVideo,
      startMs, startMs + windowMs).then((page: DanmakuPage | null) => {
        this.danmakuLoading = false;
        if (page === null) {
          this.danmakuNextStart = startMs + windowMs;
          return;
        }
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
        this.refreshDanmaku(this.positionMs);
        this.loadDanmaku(this.positionMs);
      }).catch((error: Error) => {
        this.danmakuLoading = false;
      });
  }

  /** 取出当前时间点正在飞过的弹幕，供 DanmakuLayer 渲染。 */
  private refreshDanmaku(positionMs: number): void {
    if (this.danmakuBuckets.size === 0) {
      return;
    }
    const all: DanmakuItem[] = [];
    for (const items of this.danmakuBuckets.values()) {
      for (const item of items) {
        all.push(item);
      }
    }
    const merged: DanmakuItem[] = mergeDanmakuItems(all, this.settings.danmakuMerge);
    const result: DanmakuItem[] = [];
    for (const item of merged) {
      const age: number = positionMs - item.timeMs;
      if (age >= 0 && age < 8000) {
        result.push(item);
        if (result.length >= 24) {
          break;
        }
      }
    }
    this.danmakuItems = result;
  }

  private handleState(state: string): void {
    if (state === 'initialized') {
      this.initialized = true;
      this.attachSurface();
      return;
    }
    if (state === 'prepared') {
      this.prepared = true;
      this.ready = true;
      const player: media.AVPlayer | undefined = this.player;
      if (player !== undefined && !this.boostActive) {
        this.applyRate(player, this.baseSpeed);
      }
      if (this.isActive() && !this.userPaused) {
        this.playNow();
      }
      return;
    }
    if (state === 'playing') {
      this.playing = true;
      return;
    }
    if (state === 'completed') {
      this.playing = false;
      if (this.isActive() && !this.interacted && this.drama.episodes > 1) {
        this.onOpen(this.drama, 2);
      }
      return;
    }
    if (state === 'paused' || state === 'stopped') {
      this.playing = false;
    }
  }

  private onSurfaceReady(): void {
    this.surfaceId = this.xController.getXComponentSurfaceId();
    // 从播放页接管的实例已在播放，只需把画面换回本页 surface。
    if (this.player !== undefined && this.attached && this.surfaceId.length > 0) {
      try {
        this.player.surfaceId = this.surfaceId;
      } catch (error) {
        // 播放器尚未初始化时由 attachSurface 处理
      }
      return;
    }
    this.attachSurface();
  }

  private attachSurface(): void {
    const player: media.AVPlayer | undefined = this.player;
    if (player === undefined || !this.initialized || this.attached || this.surfaceId.length === 0) {
      return;
    }
    this.attached = true;
    player.surfaceId = this.surfaceId;
    // 保持原始画面比例，不再裁剪拉满全屏。
    player.videoScaleType = media.VideoScaleType.VIDEO_SCALE_TYPE_SCALED_ASPECT;
    player.prepare();
  }

  private playNow(): void {
    const player: media.AVPlayer | undefined = this.player;
    if (player === undefined || !this.prepared) {
      return;
    }
    player.play().catch((error: Error) => {
      // 切换过快时忽略瞬时失败
    });
  }

  private pauseNow(): void {
    const player: media.AVPlayer | undefined = this.player;
    if (player === undefined || !this.prepared) {
      return;
    }
    player.pause().catch((error: Error) => {
      // 忽略
    });
  }

  private startBoost(): void {
    if (this.boostActive || this.player === undefined || !this.prepared) {
      return;
    }
    this.boostActive = true;
    this.boostBackup = this.baseSpeed;
    const boost: number = this.settings.boostSpeed > 1 ? this.settings.boostSpeed : 2;
    this.boostHint = boost + 'x 倍速中';
    this.applyRate(this.player, boost);
  }

  private stopBoost(): void {
    this.boostHint = '';
    if (!this.boostActive || this.player === undefined) {
      return;
    }
    this.boostActive = false;
    this.applyRate(this.player, this.boostBackup > 0 ? this.boostBackup : this.baseSpeed);
  }

  private applyRate(player: media.AVPlayer, speed: number): void {
    const target: number = speed > 0 ? speed : 1;
    try {
      player.setPlaybackRate(target);
    } catch (error) {
      try {
        player.setSpeed(playbackSpeedOf(target));
      } catch (inner) {
        // 播放器尚未进入可设置状态时忽略，等 prepared 再设置
      }
    }
  }

  private togglePlay(): void {
    const player: media.AVPlayer | undefined = this.player;
    if (player === undefined || !this.prepared) {
      return;
    }
    this.interacted = true;
    if (this.playing) {
      this.userPaused = true;
      player.pause();
    } else {
      this.userPaused = false;
      player.play();
    }
  }

  private seekTo(positionMs: number): void {
    const player: media.AVPlayer | undefined = this.player;
    if (player === undefined || !this.prepared || this.durationMs <= 0) {
      return;
    }
    this.interacted = true;
    this.userPaused = false;
    player.seek(Math.max(0, Math.min(positionMs, this.durationMs - 500)), media.SeekMode.SEEK_PREV_SYNC);
  }

  private handlePan(event: GestureEvent): void {
    const dx: number = event.offsetX;
    const dy: number = event.offsetY;
    if (this.gestureMode.length === 0) {
      this.gestureMode = Math.abs(dx) >= Math.abs(dy) ? 'seek' : 'vertical';
      if (this.gestureMode === 'seek') {
        this.seekBaseMs = this.positionMs;
        this.seekTargetBaseMs = this.positionMs;
      }
    }
    if (this.gestureMode === 'seek') {
      const delta: number = dx * 50;
      this.seekTargetMs = this.durationMs > 0 ?
        Math.max(0, Math.min(this.durationMs, this.seekBaseMs + delta)) : this.seekBaseMs + delta;
      this.seekDeltaMs = this.seekTargetMs - this.seekTargetBaseMs;
      this.seekPreview = true;
    }
  }

  private endPan(event: GestureEvent): void {
    if (this.gestureMode === 'seek') {
      this.seekPreview = false;
      this.seekTo(this.seekTargetMs);
    }
    this.gestureMode = '';
  }

  private seekDeltaText(): string {
    const seconds: number = Math.round(this.seekDeltaMs / 1000);
    if (seconds === 0) {
      return '±0 秒';
    }
    return (seconds > 0 ? '+' : '-') + Math.abs(seconds) + ' 秒';
  }

  /** 点击标题/看全集：能复用当前实例就无缝移交，否则退回普通打开。 */
  private openFullPlayer(): void {
    this.interacted = true;
    FeedRecommender.instance.noteOpen(this.drama, false);
    const player: media.AVPlayer | undefined = this.player;
    if (player === undefined || !this.prepared) {
      this.onOpen(this.drama, this.currentEpisode);
      return;
    }
    const fd: number = this.localFd;
    const position: number = this.positionMs;
    const duration: number = this.durationMs;
    const episode: number = this.currentEpisode;
    player.off('stateChange', this.stateHandler);
    player.off('timeUpdate', this.timeHandler);
    player.off('durationUpdate', this.durationHandler);
    player.off('videoSizeChange', this.sizeHandler);
    player.off('error', this.errorHandler);
    this.player = undefined;
    this.localFd = -1;
    this.handedOff = true;
    this.prepared = false;
    this.ready = false;
    this.playing = false;
    this.danmakuItems = [];
    this.onHandoff(this.drama, episode, player, position, duration, fd, this.qualityLabel,
      this.danmakuSeries, this.danmakuVideo, this.baseSpeed);
  }

  /** 播放页关闭后取回同一播放实例，继续当前集与进度，不重新加载。 */
  private adoptFromPlayer(): boolean {
    const handoff = PlayerManager.instance.takeFeedHandoff(this.drama.id);
    if (handoff === undefined) {
      return false;
    }
    const player: media.AVPlayer = handoff.player;
    this.player = player;
    // 播放页可能已改变倍速，返回发现页沿用实际倍速。
    this.baseSpeed = handoff.speed > 0 ? handoff.speed : this.baseSpeed;
    this.localFd = handoff.localFd;
    this.qualityLabel = handoff.qualityLabel;
    this.danmakuSeries = handoff.series;
    this.danmakuVideo = handoff.video;
    this.currentEpisode = handoff.episode;
    this.positionMs = handoff.positionMs;
    this.durationMs = handoff.durationMs;
    player.on('stateChange', this.stateHandler);
    player.on('timeUpdate', this.timeHandler);
    player.on('durationUpdate', this.durationHandler);
    player.on('videoSizeChange', this.sizeHandler);
    player.on('error', this.errorHandler);
    this.prepared = true;
    this.initialized = true;
    this.attached = true;
    this.ready = true;
    this.failed = false;
    this.userPaused = false;
    this.prepareStarted = true;
    this.danmakuBuckets.clear();
    this.danmakuNextStart =
      Math.floor(this.positionMs / FEED_DANMAKU_WINDOW_MS) * FEED_DANMAKU_WINDOW_MS;
    this.danmakuStopped = false;
    this.danmakuLoading = false;
    try {
      player.videoScaleType = media.VideoScaleType.VIDEO_SCALE_TYPE_SCALED_ASPECT;
    } catch (error) {
      // 播放器已释放时忽略
    }
    if (this.surfaceId.length > 0) {
      try {
        player.surfaceId = this.surfaceId;
      } catch (error) {
        // 等 onLoad 重新绑定
      }
    }
    player.play().catch((error: Error) => {
      // 忽略瞬时失败
    });
    if (this.settings.danmaku) {
      this.loadDanmaku(this.positionMs);
    }
    return true;
  }

  private videoDisplayWidth(): Length {
    if (this.videoW <= 0 || this.videoH <= 0 || this.viewW <= 0 || this.viewH <= 0) {
      return '100%';
    }
    const scale: number = Math.min(this.viewW / this.videoW, this.viewH / this.videoH);
    return this.videoW * scale;
  }

  private videoDisplayHeight(): Length {
    if (this.videoW <= 0 || this.videoH <= 0 || this.viewW <= 0 || this.viewH <= 0) {
      return '100%';
    }
    const scale: number = Math.min(this.viewW / this.videoW, this.viewH / this.videoH);
    return this.videoH * scale;
  }

  private toggleFollow(): void {
    AppStore.instance.toggleFollow(this.drama);
    this.followed = AppStore.instance.isFollowed(this.drama.id);
    if (this.followed) {
      FeedRecommender.instance.noteOpen(this.drama, true);
    }
    toast(this.followed ? '已加入追剧' : '已取消追剧');
  }

  build() {
    Stack({ alignContent: Alignment.BottomStart }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#000000')

      if (!this.ready && this.cover !== undefined) {
        Image(this.cover)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .blur(shouldBlurCover(this.drama, true) ? 24 : 0)
      }

      // 视频按原始宽高比缩放并垂直居中，与播放页保持一致。
      Stack({ alignContent: Alignment.Center }) {
        XComponent({
          id: 'feed_surface_' + this.index,
          type: XComponentType.SURFACE,
          controller: this.xController
        })
          .width(this.videoDisplayWidth())
          .height(this.videoDisplayHeight())
          .hitTestBehavior(HitTestMode.None)
          .onLoad(() => {
            this.onSurfaceReady();
          })
      }
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.None)

      // 当前作品滚动显示真实弹幕。
      if (this.settings.danmaku && this.isActive()) {
        Column() {
          DanmakuLayer({
            items: this.danmakuItems,
            positionMs: this.positionMs,
            episode: 1,
            paused: !this.playing,
            speed: this.settings.danmakuSpeed,
            lines: this.settings.danmakuLines,
            limit: this.settings.danmakuLimit,
            fontSize: this.settings.danmakuFontSize,
            color: this.settings.danmakuColor,
            textOpacity: this.settings.danmakuOpacity,
            stroke: this.settings.danmakuStroke,
            shadowRadius: this.settings.danmakuShadow,
            words: this.settings.danmakuWords
          })
        }
        .width('100%')
        .padding({ left: 10, right: 10 })
        .position({ x: 0, y: 112 })
        .hitTestBehavior(HitTestMode.None)
      }

      // 仅当前活动项响应点击和手势；预加载项不显示播放控件。
      Column()
        .width('100%')
        .height('100%')
        .onClick(() => {
          if (this.isActive()) {
            this.togglePlay();
          }
        })
        .gesture(
          GestureGroup(GestureMode.Exclusive,
            LongPressGesture({ repeat: false, duration: 380 })
              .onAction(() => {
                if (this.isActive()) {
                  this.startBoost();
                }
              })
              .onActionEnd(() => {
                this.stopBoost();
              })
              .onActionCancel(() => {
                this.stopBoost();
              }),
            PanGesture({ direction: PanDirection.Horizontal, distance: 10 })
              .onActionUpdate((event: GestureEvent) => {
                if (this.isActive()) {
                  this.handlePan(event);
                }
              })
              .onActionEnd((event: GestureEvent) => {
                if (this.isActive()) {
                  this.endPan(event);
                }
              })
          )
        )
      if (!this.playing && this.userPaused && this.ready && this.isActive()) {
        SymbolGlyph($r('sys.symbol.play_fill'))
          .fontSize(54)
          .fontColor(['#FFFFFF'])
          .position({ x: '50%', y: '50%' })
          .translate({ x: -27, y: -27 })
          .hitTestBehavior(HitTestMode.None)
      }

      // 横向拖动进度提示：目标时间 + 相对当前进度的偏移。
      if (this.seekPreview) {
        Column({ space: 4 }) {
          Text(formatTime(this.seekTargetMs))
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Text(this.seekDeltaText())
            .fontSize(13)
            .fontColor(this.seekDeltaMs >= 0 ? '#7CFFB2' : '#FFB3B3')
        }
        .width(170)
        .padding({ top: 12, bottom: 12 })
        .backgroundColor('#99000000')
        .borderRadius(16)
        .alignItems(HorizontalAlign.Center)
        .position({ x: '50%', y: '40%' })
        .translate({ x: -85, y: 0 })
        .hitTestBehavior(HitTestMode.None)
      }

      if (this.boostHint.length > 0) {
        Text(this.boostHint)
          .fontSize(13)
          .fontColor('#FFFFFF')
          .backgroundColor('#80000000')
          .borderRadius(999)
          .padding({ left: 16, right: 16, top: 9, bottom: 9 })
          .position({ x: '50%', y: 76 })
          .translate({ x: -52, y: 0 })
          .hitTestBehavior(HitTestMode.None)
      }

      if (!this.ready) {
        if (this.failed) {
          Text('视频暂不可播')
            .fontSize(13)
            .fontColor('#FFFFFF')
            .padding({ left: 14, right: 14, top: 8, bottom: 8 })
            .backgroundColor('rgba(0,0,0,0.4)')
            .borderRadius(999)
            .position({ x: '50%', y: '44%' })
            .translate({ x: -52, y: 0 })
        } else {
          LoadingProgress()
            .width(34)
            .height(34)
            .color('#FFFFFF')
            .position({ x: '50%', y: '46%' })
            .translate({ x: -17, y: 0 })
        }
      }

      // 作品信息与操作栏
      Row() {
        Column({ space: 8 }) {
        Text(this.drama.title)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .onClick(() => {
            this.openFullPlayer();
          })
        Row({ space: 8 }) {
          Text('第 ' + this.currentEpisode + ' 集')
            .fontSize(11)
            .fontColor('#FFFFFF')
            .backgroundColor('rgba(255,102,79,0.9)')
            .borderRadius(999)
            .padding({ left: 9, right: 9, top: 3, bottom: 3 })
          Text('共 ' + this.drama.episodes + ' 集 · ' + this.drama.category)
            .fontSize(11)
            .fontColor('#D9FFFFFF')
        }
        if (this.drama.subtitle.length > 0) {
          Text(this.drama.subtitle)
            .fontSize(12)
            .lineHeight(18)
            .fontColor('#CCFFFFFF')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        Text('看全集')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor('#1B1D22')
          .backgroundColor('#FFFFFF')
          .borderRadius(999)
          .padding({ left: 20, right: 20, top: 9, bottom: 9 })
          .margin({ top: 4 })
          .onClick(() => {
            this.openFullPlayer();
          })
        }
        .alignItems(HorizontalAlign.Start)
        .width('72%')
        Blank()
      }
      .width('100%')
      .padding({
        left: 18,
        right: 18,
        bottom: this.barSpace + 14
      })
      .alignItems(VerticalAlign.Bottom)
      .hitTestBehavior(HitTestMode.Transparent)

      // 红果式操作栏：追剧 + 看全集
      Row() {
        Blank()
        Column({ space: 18 }) {
          Column({ space: 5 }) {
            Image($r('app.media.ic_tab_follow'))
              .width(24)
              .height(24)
              .fillColor(this.followed ? Theme.colors().primary : '#FFFFFF')
            Text(this.followed ? '已追' : '追剧')
              .fontSize(10)
              .fontColor('#FFFFFF')
          }
          .onClick(() => {
            this.toggleFollow();
          })

          Column({ space: 5 }) {
            Image($r('app.media.ic_tab_feed'))
              .width(24)
              .height(24)
              .fillColor('#FFFFFF')
            Text('看全集')
              .fontSize(10)
              .fontColor('#FFFFFF')
          }
          .onClick(() => {
            this.openFullPlayer();
          })
        }
        .alignItems(HorizontalAlign.Center)
      }
      .width('100%')
      .height('100%')
      .padding({ left: 14, right: 14, bottom: this.barSpace + 118 })
      .alignItems(VerticalAlign.Bottom)
      .hitTestBehavior(HitTestMode.Transparent)

      // 右上角搜索入口，与首页保持一致的图标样式。
      if (this.isActive()) {
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass'))
            .fontSize(21)
            .fontColor(['#FFFFFF'])
        }
        .width(38)
        .height(38)
        .borderRadius(19)
        .backgroundColor('rgba(0,0,0,0.28)')
        .position({ x: '100%', y: 54 })
        .translate({ x: -52, y: 0 })
        .accessibilityText('搜索')
        .onClick(() => {
          this.interacted = true;
          this.userPaused = true;
          this.pauseNow();
          Nav.go('search');
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
    .clip(true)
    .onAreaChange((oldArea: Area, newArea: Area) => {
      const width: number = Number(newArea.width);
      const height: number = Number(newArea.height);
      if (width > 0 && Math.abs(width - this.viewW) > 1) {
        this.viewW = width;
      }
      if (height > 0 && Math.abs(height - this.viewH) > 1) {
        this.viewH = height;
      }
    })
  }
}
