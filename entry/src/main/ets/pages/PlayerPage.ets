import { display, window } from '@kit.ArkUI';
import { Drama, Episode, Settings } from '../model/Models';
import { Theme } from '../model/Theme';
import { AppContext, AppStorageKeys, AppStore } from '../store/AppStore';
import { PlayerManager } from '../player/PlayerManager';
import { avSession } from '@kit.AVSessionKit';
import { motion } from '@kit.MultimodalAwarenessKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Diary } from '../store/Diary';
import { PlayQuality } from '../source/SourceTypes';
import { ChoiceOption, ChoiceSheet, formatDuration, formatTime, toast } from '../components/Common';
import { DanmakuLayer } from '../components/Danmaku';

@Component
export struct PlayerPage {
  @ObjectLink manager: PlayerManager;
  @Consume('store') store: AppStore;
  @StorageLink(AppStorageKeys.PLAYER_VISIBLE) @Watch('onLayoutStateChanged') visible: boolean = false;
  @StorageLink(AppStorageKeys.PIP_ACTIVE) @Watch('onPipChanged') pip: boolean = false;
  @StorageLink(AppStorageKeys.PLAYER_REVISION) @Watch('onPlayerTick') playerRevision: number = 0;
  @State panelVisible: boolean = false;
  @State quickOpen: boolean = false;
  @State castBusy: boolean = false;
  @StorageLink(AppStorageKeys.DATA_REVISION) @Watch('onDataChanged') dataRevision: number = 0;
  @State settings: Settings = new Settings();
  @State controls: boolean = true;
  @State locked: boolean = false;
  @State dragging: boolean = false;
  @State dragSeconds: number = 0;
  @State vpWidth: number = 390;
  @State vpHeight: number = 844;
  @State brightnessLevel: number = 0.55;
  @State brightnessAdjusting: boolean = false;
  private brightnessStart: number = 0.55;
  @State seekPreview: boolean = false;
  @State seekTargetMs: number = 0;
  @State seekDeltaMs: number = 0;
  @State boostHint: string = '';
  @State swipeOffset: number = 0;
  @State swipeDirection: number = 0;
  /** 拖动过程中最后一次有效移动的时间：停住超过阈值后松手不切集。 */
  private lastPanMoveAt: number = 0;
  private lastPanY: number = 0;
  private static readonly HOLD_CANCEL_MS: number = 200;
  @State uiLoading: boolean = true;
  @State uiPlaying: boolean = false;
  @State uiDuration: number = 0;
  @State uiPosition: number = 0;
  @State uiEpisode: number = 1;
  @State uiSpeed: number = 1;
  @State uiQuality: string = '';
  /** 定时关闭文案：管理器是单例，必须同步到 @State 才能稳定刷新。 */
  @State uiSleepLabel: string = '未开启';
  @State sleepCustomOpen: boolean = false;
  @State sleepHourText: string = '0';
  @State sleepMinuteText: string = '30';
  /** 统一底部选择面板：定时关闭 / 清晰度 / 倍速。 */
  @State choiceOpen: boolean = false;
  @State choiceTitle: string = '';
  @State choiceOptions: ChoiceOption[] = [];
  @State choiceValue: string = '';
  private choiceKind: string = '';
  @State uiDanmaku: boolean = true;
  @State landscape: boolean = false;
  @State safeTop: number = 0;
  @State safeBottom: number = 0;
  @State safeLeft: number = 0;
  @State safeRight: number = 0;
  /** 当前握持手是否为左手：驱动操作栏镜像到左侧。 */
  @State handLeft: boolean = false;
  private handSubscribed: boolean = false;
  private readonly holdingHandCallback = (status: motion.HoldingHandStatus): void => {
    if (status === motion.HoldingHandStatus.LEFT_HAND_HELD) {
      this.handLeft = true;
    } else if (status === motion.HoldingHandStatus.RIGHT_HAND_HELD) {
      this.handLeft = false;
    }
    // 双手 / 未握持 / 未知：保持上一次左右侧，避免控件来回跳
  };
  private syncTimer: number = -1;
  private hideTimer: number = -1;
  private boostActive: boolean = false;
  private boostBackup: number = 1;
  private swipeAnimating: boolean = false;
  private gestureMode: string = '';
  /** 松手前最后一次纵向位移：滑回原位时据此取消切换。 */
  private lastSwitchDy: number = 0;
  private touchStartY: number = -1;
  private touchEndY: number = -1;
  private seekBaseMs: number = 0;
  private tapTimer: number = -1;
  private win: window.Window | undefined = undefined;
  private sizeListener = (size: window.Size): void => {
    this.refreshViewport();
  };
  private avoidListener = (data: window.AvoidAreaOptions): void => {
    this.refreshViewport();
  };

  aboutToAppear(): void {
    this.syncSettings();
    this.refreshViewport();
    this.win = AppContext.mainWindow;
    if (this.win !== undefined) {
      try {
        this.win.on('windowSizeChange', this.sizeListener);
        this.win.on('avoidAreaChange', this.avoidListener);
      } catch (error) {
        this.win = undefined;
      }
    }
    this.manager.enterImmersive();
    this.controls = true;
    this.panelVisible = this.manager.panelOpen;
    this.scheduleHide();
    this.syncTimer = setInterval(() => {
      this.syncFromManager();
    }, 350);
    if (this.visible && !this.pip) {
      this.subscribeHoldingHand();
    }
  }

  private syncSettings(): void {
    // 用状态快照绑定控件，确保设置被外部修改后播放页也能即时响应。
    this.settings = this.store.data.settings.clone();
    this.uiDanmaku = this.settings.danmaku;
  }

  private onDataChanged(): void {
    this.syncSettings();
    if (!this.settings.handAware) {
      this.unsubscribeHoldingHand();
      this.handLeft = false;
    } else if (this.visible && !this.pip) {
      this.subscribeHoldingHand();
    }
  }

  private refreshViewport(): void {
    const win: window.Window | undefined = AppContext.mainWindow;
    if (win !== undefined) {
      try {
        const rect: window.Rect = win.getWindowProperties().windowRect;
        if (rect.width > 0 && rect.height > 0) {
          this.vpWidth = px2vp(rect.width);
          this.vpHeight = px2vp(rect.height);
          this.updateSafeArea(win);
          return;
        }
      } catch (error) {
      }
    }
    const info: display.Display = display.getDefaultDisplaySync();
    this.vpWidth = px2vp(info.width);
    this.vpHeight = px2vp(info.height);
  }

  private updateSafeArea(win: window.Window): void {
    try {
      const system: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const cutout: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      this.safeTop = px2vp(Math.max(system.topRect.height, cutout.topRect.height));
      this.safeBottom = px2vp(Math.max(system.bottomRect.height, cutout.bottomRect.height));
      this.safeLeft = px2vp(Math.max(system.leftRect.width, cutout.leftRect.width));
      this.safeRight = px2vp(Math.max(system.rightRect.width, cutout.rightRect.width));
    } catch (error) {
      this.safeTop = 0;
      this.safeBottom = 0;
      this.safeLeft = 0;
      this.safeRight = 0;
    }
  }

  /** 管理器的面板状态变化通过版本号同步到本页 @State，单例深层属性观察不可靠。 */
  private onPlayerTick(): void {
    this.syncFromManager();
  }

  private syncFromManager(): void {
    this.uiLoading = this.manager.loading;
    this.uiPlaying = this.manager.playing;
    this.uiDuration = this.manager.durationMs;
    this.uiPosition = this.manager.positionMs;
    this.uiEpisode = this.manager.episode;
    this.uiSpeed = this.manager.speed;
    this.uiQuality = this.manager.qualityLabel;
    this.uiSleepLabel = this.manager.sleepLabel();
    this.panelVisible = this.manager.panelOpen;
    const wasLandscape: boolean = this.landscape;
    this.landscape = this.manager.landscape;
    if (wasLandscape !== this.landscape) {
      this.controls = true;
      this.hidePanels();
      if (this.landscape) {
        this.scheduleHide();
      } else {
        this.clearHideTimer();
      }
    }
  }

  aboutToDisappear(): void {
    this.unsubscribeHoldingHand();
    if (this.syncTimer >= 0) {
      clearInterval(this.syncTimer);
    }
    if (this.hideTimer >= 0) {
      clearTimeout(this.hideTimer);
    }
    if (this.tapTimer >= 0) {
      clearTimeout(this.tapTimer);
      this.tapTimer = -1;
    }
    if (this.win !== undefined) {
      try {
        this.win.off('windowSizeChange', this.sizeListener);
        this.win.off('avoidAreaChange', this.avoidListener);
      } catch (error) {
      }
      this.win = undefined;
    }
    this.manager.exitImmersive();
  }

  onLayoutStateChanged(): void {
    if (this.pip || !this.visible) {
      this.unsubscribeHoldingHand();
      if (this.landscape) {
        this.manager.setLandscape(false);
      }
      this.manager.exitImmersive();
    } else {
      this.subscribeHoldingHand();
      this.manager.enterImmersive();
    }
  }

  private onPipChanged(): void {
    if (this.pip) {
      this.unsubscribeHoldingHand();
    } else if (this.visible) {
      this.subscribeHoldingHand();
    }
  }

  /** 订阅系统握持手感知：左手/右手实时驱动操作栏所在侧。 */
  private subscribeHoldingHand(): void {
    if (this.handSubscribed) {
      return;
    }
    if (!this.settings.handAware) {
      this.handLeft = false;
      return;
    }
    try {
      motion.on('holdingHandChanged', this.holdingHandCallback);
      this.handSubscribed = true;
      Diary.instance.info('player', 'holding hand subscribed');
      // 收不到首个握持事件时，用最近操作手初始化左右侧。
      try {
        const operating: motion.OperatingHandStatus = motion.getRecentOperatingHandStatus();
        if (operating === motion.OperatingHandStatus.LEFT_HAND_OPERATED) {
          this.handLeft = true;
        } else if (operating === motion.OperatingHandStatus.RIGHT_HAND_OPERATED) {
          this.handLeft = false;
        }
      } catch (error) {
        // 操作手不可用时保持默认右侧
      }
    } catch (error) {
      Diary.instance.warn('player',
        'holding hand unavailable: ' + (error as BusinessError).message);
    }
  }

  private unsubscribeHoldingHand(): void {
    if (!this.handSubscribed) {
      return;
    }
    this.handSubscribed = false;
    try {
      motion.off('holdingHandChanged', this.holdingHandCallback);
    } catch (error) {
      // 已释放或服务异常时忽略
    }
  }

  private scheduleHide(): void {
    if (this.hideTimer >= 0) {
      clearTimeout(this.hideTimer);
      this.hideTimer = -1;
    }
    // 竖屏控件常显；仅横屏自动隐藏。
    if (!this.landscape || this.locked) {
      return;
    }
    this.hideTimer = setTimeout(() => {
      this.controls = false;
      this.hidePanels();
    }, 4200);
  }

  private showControls(): void {
    this.controls = true;
    this.scheduleHide();
  }

  private clearHideTimer(): void {
    if (this.hideTimer >= 0) {
      clearTimeout(this.hideTimer);
      this.hideTimer = -1;
    }
  }

  private hidePanels(): void {
    this.brightnessAdjusting = false;
  }

  private closePanel(): void {
    this.panelVisible = false;
    this.manager.setPanelOpen(false);
  }

  /** 横屏单击显隐控件；双击只切换播放/暂停，不影响控件状态。 */
  private handleSingleTap(): void {
    if (this.locked) {
      return;
    }
    if (!this.landscape) {
      this.manager.togglePlay();
      this.showControls();
      return;
    }
    this.controls = !this.controls;
    if (this.controls) {
      this.scheduleHide();
    } else {
      this.hidePanels();
    }
  }

  private handleDoubleTap(): void {
    if (this.locked) {
      return;
    }
    this.manager.togglePlay();
  }

  private handleScreenTap(): void {
    if (this.locked) {
      return;
    }
    if (!this.landscape) {
      this.manager.togglePlay();
      this.showControls();
      return;
    }
    // 横屏：320ms 内第二次点击判定为双击，只切播放/暂停；
    // 单击则延迟到双击窗口结束后再显隐控件，避免双击把已隐藏的控件带出来。
    if (this.tapTimer >= 0) {
      clearTimeout(this.tapTimer);
      this.tapTimer = -1;
      this.handleDoubleTap();
      return;
    }
    this.tapTimer = setTimeout(() => {
      this.tapTimer = -1;
      this.handleSingleTap();
    }, 320);
  }

  /** 长按临时 2 倍速；松手恢复长按前的倍速，不改写默认设置。 */
  private startBoost(): void {
    if (this.locked || this.boostActive) {
      return;
    }
    this.boostActive = true;
    this.boostBackup = this.manager.speed;
    const boost: number = this.settings.boostSpeed > 0 ? this.settings.boostSpeed : 2;
    this.manager.setTempSpeed(boost);
    this.boostHint = boost + 'x 倍速中';
  }

  private stopBoost(): void {
    if (!this.boostActive) {
      return;
    }
    this.boostActive = false;
    this.manager.setTempSpeed(this.boostBackup);
    this.boostHint = '';
  }

  private durationSec(): number {
    return this.uiDuration / 1000;
  }

  private positionSec(): number {
    if (this.seekPreview) {
      return this.seekTargetMs / 1000;
    }
    if (this.dragging) {
      return this.dragSeconds;
    }
    return this.uiPosition / 1000;
  }

  private dramas(): Drama | undefined {
    return this.manager.drama();
  }

  private episodes(): Episode[] {
    return this.manager.episodeList;
  }

  private speedOptions(): number[] {
    return [0.5, 0.75, 1, 1.25, 1.5, 2, 3];
  }

  private qualities(): PlayQuality[] {
    return this.manager.qualityOptions();
  }

  private qualityText(): string {
    if (this.uiQuality.length > 0) {
      return this.uiQuality;
    }
    const rows: PlayQuality[] = this.qualities();
    return rows.length > 0 ? rows[0].label : '画质';
  }

  private seekDeltaText(): string {
    const seconds: number = Math.round(this.seekDeltaMs / 1000);
    if (seconds === 0) {
      return '±0 秒';
    }
    return (seconds > 0 ? '+' : '-') + Math.abs(seconds) + ' 秒';
  }

  private downloadCurrent(): void {
    this.manager.downloadEpisode(this.uiEpisode).then((message: string) => {
      toast(message);
    }).catch((error: Error) => {
      toast('下载失败：' + error.message);
    });
    this.showControls();
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Stack({ alignContent: Alignment.TopStart }) {
        XComponent({
          id: 'guoapp_video_surface',
          type: XComponentType.SURFACE,
          controller: this.manager.xController
        })
          .width('100%')
          .height('100%')
          .onLoad(() => {
            this.manager.onSurfaceReady();
          })

        if (this.visible) {
          this.fullOverlay()
        }

        if (this.uiLoading && this.uiDuration <= 0) {
          Column({ space: 12 }) {
            LoadingProgress()
              .width(40)
              .height(40)
              .color('#FFFFFF')
            Text('正在解析播放地址…')
              .fontSize(12)
              .fontColor('#CCFFFFFF')
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .hitTestBehavior(HitTestMode.None)
        }

        if (this.manager.errorText.length > 0) {
          Column({ space: 10 }) {
            Text(this.manager.errorText)
              .fontSize(13)
              .fontColor('#FFFFFF')
              .textAlign(TextAlign.Center)
            Text('返回')
              .fontSize(13)
              .fontColor('#FFB4A8')
              .onClick(() => {
                this.manager.close();
              })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor('#99000000')
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#000000')
      .translate({ y: this.swipeOffset })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
    .opacity(this.visible ? 1 : 0)
    .hitTestBehavior(this.visible ? HitTestMode.Default : HitTestMode.None)
    .accessibilityText('播放器 ' + this.playerRevision)
  }

  @Builder
  gestureLayer() {
    Column()
      .width('100%')
      .height('100%')
      .onClick(() => {
        this.handleScreenTap();
      })
      .onTouch((event: TouchEvent) => {
        this.trackTouch(event);
      })
      .gesture(
        GestureGroup(GestureMode.Exclusive,
          LongPressGesture({ repeat: false, duration: 380 })
            .onAction(() => {
              this.startBoost();
            })
            .onActionEnd(() => {
              this.stopBoost();
            })
            .onActionCancel(() => {
              this.stopBoost();
            }),
          // 按方向区分：横向拖动快进/快退，纵向拖动切换上下集，二者互不冲突。
          PanGesture({ direction: PanDirection.All, distance: 10 })
            .onActionStart(() => {
              this.gestureMode = '';
              this.lastSwitchDy = 0;
              this.lastPanMoveAt = Date.now();
              this.lastPanY = 0;
            })
            .onActionUpdate((event: GestureEvent) => {
              this.handlePanUpdate(event);
            })
            .onActionEnd((event: GestureEvent) => {
              this.handlePanEnd(event);
            })
        )
      )
  }

  private handlePanUpdate(event: GestureEvent): void {
    if (this.locked || this.swipeAnimating) {
      return;
    }
    const dx: number = event.offsetX;
    const dy: number = event.offsetY;
    // 只有明显位移才刷新计时，手指停住时的微小抖动不算继续滑动。
    if (Math.abs(dy - this.lastPanY) > 3) {
      this.lastPanY = dy;
      this.lastPanMoveAt = Date.now();
    }
    if (this.gestureMode.length === 0) {
      if (Math.abs(dx) > Math.abs(dy) && Math.abs(dx) > 24) {
        this.gestureMode = 'seek';
        this.seekBaseMs = this.manager.positionMs;
        this.seekTargetMs = this.seekBaseMs;
        this.seekDeltaMs = 0;
        this.seekPreview = true;
        this.controls = true;
        this.showControls();
      } else if (Math.abs(dy) > 10) {
        this.gestureMode = 'switch';
      } else {
        return;
      }
    }
    if (this.gestureMode === 'seek') {
      const duration: number = this.manager.durationMs > 0 ? this.manager.durationMs : 0;
      let target: number = this.seekBaseMs + dx * 50;
      target = duration > 0 ? Math.max(0, Math.min(target, duration)) : Math.max(0, target);
      this.seekTargetMs = target;
      this.seekDeltaMs = target - this.seekBaseMs;
      return;
    }
    if (this.gestureMode !== 'switch' || Math.abs(dy) < 10) {
      return;
    }
    this.lastSwitchDy = dy;
    if (this.landscape) {
      this.controls = false;
    }
    const dir: number = dy < 0 ? 1 : -1;
    const canMove: boolean = dir > 0 ?
      this.manager.episode < this.manager.totalEpisodes() : this.manager.episode > 1;
    this.swipeDirection = dir;
    this.swipeOffset = canMove ?
      Math.max(-this.vpHeight, Math.min(this.vpHeight, dy)) : dy * 0.25;
  }

  private handlePanEnd(event: GestureEvent): void {
    if (this.locked || this.swipeAnimating) {
      return;
    }
    const mode: string = this.gestureMode;
    this.gestureMode = '';
    if (mode === 'seek') {
      const target: number = this.seekTargetMs;
      const delta: number = this.seekDeltaMs;
      this.seekPreview = false;
      this.seekTargetMs = 0;
      this.seekDeltaMs = 0;
      if (Math.abs(delta) > 300) {
        this.manager.seekTo(target);
      }
      this.scheduleHide();
      return;
    }
    if (mode === 'switch') {
      let dy: number = this.lastSwitchDy;
      // 用按下/抬起坐标计算最终位移，滑回原位时不会误判为切换。
      if (this.touchStartY >= 0 && this.touchEndY >= 0) {
        dy = this.touchEndY - this.touchStartY;
      }
      this.touchStartY = -1;
      this.touchEndY = -1;
      this.lastSwitchDy = 0;
      // 停住超过阈值后直接松手：取消切集并回弹到原集。
      if (this.lastPanMoveAt > 0 &&
        Date.now() - this.lastPanMoveAt >= PlayerPage.HOLD_CANCEL_MS) {
        this.lastPanMoveAt = 0;
        this.cancelSwipe();
        return;
      }
      this.lastPanMoveAt = 0;
      this.settleSwipe(dy);
    }
  }

  /** 取消本次切集，画面回弹复位。 */
  private cancelSwipe(): void {
    if (Math.abs(this.swipeOffset) < 1) {
      this.swipeOffset = 0;
      this.swipeDirection = 0;
      this.swipeAnimating = false;
      return;
    }
    this.swipeAnimating = true;
    animateTo({ duration: 160, curve: Curve.EaseOut }, () => {
      this.swipeOffset = 0;
    });
    setTimeout(() => {
      this.swipeOffset = 0;
      this.swipeDirection = 0;
      this.swipeAnimating = false;
    }, 180);
  }

  private trackTouch(event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      this.touchStartY = event.touches.length > 0 ? event.touches[0].y : -1;
      this.touchEndY = -1;
      return;
    }
    if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      if (event.changedTouches.length > 0) {
        this.touchEndY = event.changedTouches[0].y;
      } else if (event.touches.length > 0) {
        this.touchEndY = event.touches[0].y;
      }
    }
  }

  private settleSwipe(dy: number): void {
    const dir: number = dy < 0 ? 1 : -1;
    const canNext: boolean = this.manager.episode < this.manager.totalEpisodes();
    const canPrev: boolean = this.manager.episode > 1;
    const available: boolean = dir > 0 ? canNext : canPrev;
    const commit: boolean = available && Math.abs(dy) > this.vpHeight * 0.10;
    this.swipeAnimating = true;
    if (commit) {
      animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
        this.swipeOffset = dir > 0 ? -this.vpHeight : this.vpHeight;
      });
      // 用定时器收尾，避免部分设备 animateTo.onFinish 不回调导致页面卡在过渡态。
      setTimeout(() => {
        if (dir > 0) {
          this.manager.next();
        } else {
          this.manager.previous();
        }
        this.swipeOffset = dir > 0 ? this.vpHeight : -this.vpHeight;
        animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
          this.swipeOffset = 0;
        });
        setTimeout(() => {
          this.swipeOffset = 0;
          this.swipeDirection = 0;
          this.swipeAnimating = false;
        }, 200);
      }, 190);
      return;
    }
    animateTo({ duration: 160, curve: Curve.EaseOut }, () => {
      this.swipeOffset = 0;
    });
    setTimeout(() => {
      this.swipeOffset = 0;
      this.swipeDirection = 0;
      this.swipeAnimating = false;
    }, 180);
  }

  @Builder
  fullOverlay() {
    Stack({ alignContent: Alignment.TopStart }) {
      this.gestureLayer()

      // 渐变暗层仅在竖屏控件显示时出现；放在弹幕下面，避免压暗弹幕文字。
      if (this.controls && !this.landscape) {
        Column()
          .width('100%')
          .height(160)
          .linearGradient({
            angle: 180,
            colors: [['#B3000000', 0.0], ['#00000000', 1.0]]
          })
          .hitTestBehavior(HitTestMode.None)

        Column()
          .width('100%')
          .height(Math.min(340, this.vpHeight * 0.5))
          .position({ x: 0, y: Math.max(0, this.vpHeight - Math.min(340, this.vpHeight * 0.5)) })
          .linearGradient({
            angle: 0,
            colors: [['#D9000000', 0.0], ['#00000000', 1.0]]
          })
          .hitTestBehavior(HitTestMode.None)
      }

      if (this.settings.danmaku && !this.locked) {
        DanmakuLayer({
          items: this.manager.danmakuVisible(this.uiPosition),
          positionMs: this.uiPosition,
          episode: this.uiEpisode,
          paused: !this.uiPlaying,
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
          .margin({ top: Math.max(this.safeTop, 10) + 54 })
      }

      if (this.controls) {
        Column() {
          this.topBar()
        }
        .width('100%')
        .hitTestBehavior(HitTestMode.Transparent)

        Column() {
          Blank()
          this.bottomBar()
        }
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.Transparent)

        this.playerRail()
      }

      if (this.locked) {
        Row({ space: 7 }) {
          this.lockGlyph('#FFFFFF', true)
          Text('已锁定')
            .fontSize(12)
            .fontColor('#FFFFFF')
        }
        .padding({ left: 14, right: 14, top: 8, bottom: 8 })
        .backgroundColor('#66000000')
        .borderRadius(999)
        .margin({ left: 16 + this.safeLeft, top: Math.max(this.safeTop, 10) + 16 })
        .zIndex(4)
        .onClick(() => {
          this.locked = false;
          this.showControls();
        })
      }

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
        .position({ x: this.vpWidth / 2 - 85, y: this.vpHeight / 2 - 58 })
        .hitTestBehavior(HitTestMode.None)
      }

      if (this.quickOpen) {
        this.quickPanel()
      }

      if (this.panelVisible) {
        this.episodePanel()
      }

      if (this.choiceOpen) {
        ChoiceSheet({
          title: this.choiceTitle,
          options: this.choiceOptions,
          current: this.choiceValue,
          onPick: (value: string) => {
            this.applyChoice(value);
          },
          onClose: () => {
            this.choiceOpen = false;
            this.showControls();
          }
        })
      }

      if (this.boostHint.length > 0) {
        Text(this.boostHint)
          .fontSize(13)
          .fontColor('#FFFFFF')
          .backgroundColor('#80000000')
          .borderRadius(999)
          .padding({ left: 16, right: 16, top: 9, bottom: 9 })
          .position({ x: this.vpWidth / 2 - 56, y: Math.max(this.safeTop, 12) + 58 })
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 锁定图标：实心锁体 + 锁梁；closed 为闭合锁，false 为打开锁。 */
  @Builder
  lockGlyph(color: string, closed: boolean) {
    Stack({ alignContent: Alignment.TopStart }) {
      Path()
        .width(18)
        .height(18)
        .commands(closed ?
          'M5 9 L5 6.5 A4 4 0 0 1 13 6.5 L13 9' :
          'M5 9 L5 6.5 A4 4 0 0 1 13 6.5')
        .stroke(color)
        .strokeWidth(1.8)
        .fillOpacity(0)
      Column()
        .width(15)
        .height(10)
        .borderRadius(2.5)
        .backgroundColor(color)
        .position({ x: 1.5, y: 8 })
    }
    .width(18)
    .height(18)
  }

  @Builder
  topBar() {
    Row({ space: 12 }) {
      Text('‹')
        .fontSize(28)
        .fontColor('#FFFFFF')
        .width(40)
        .height(40)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.leavePlayer();
        })
      Column({ space: 2 }) {
        Text(this.manager.title())
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('第 ' + this.uiEpisode + ' 集 / 共 ' + this.manager.totalEpisodes() + ' 集')
          .fontSize(10)
          .fontColor('#B3FFFFFF')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Column({ space: 4 }) {
        Column()
          .width(4)
          .height(4)
          .borderRadius(2)
          .backgroundColor('#FFFFFF')
        Column()
          .width(4)
          .height(4)
          .borderRadius(2)
          .backgroundColor('#FFFFFF')
        Column()
          .width(4)
          .height(4)
          .borderRadius(2)
          .backgroundColor('#FFFFFF')
      }
      .width(40)
      .height(40)
      .justifyContent(FlexAlign.Center)
      .accessibilityText('播放快捷设置')
      .onClick(() => {
        this.quickOpen = true;
        this.showControls();
      })
    }
    .width('100%')
    .padding({
      left: 14 + this.safeLeft,
      right: 14 + this.safeRight,
      top: Math.max(this.safeTop, 12) + 8
    })
    .zIndex(2)
  }

  private adjustBrightness(offsetY: number): void {
    const span: number = Math.max(240, this.vpHeight * 0.55);
    this.brightnessLevel = Math.max(0.01, Math.min(1, this.brightnessStart - offsetY / span));
    this.manager.setWindowBrightness(this.brightnessLevel);
  }

  /** 右下角操作栏：亮度（按住上下滑动）、锁定、翻转。 */
  @Builder
  playerRail() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.brightness'))
          .fontSize(24)
          .fontColor(['#FFFFFF'])
        if (this.brightnessAdjusting) {
          Stack({ alignContent: Alignment.Start }) {
            Row()
              .width('100%')
              .height(4)
              .borderRadius(2)
              .backgroundColor('#4DFFFFFF')
            Row()
              .width(Math.round(this.brightnessLevel * 100) + '%')
              .height(4)
              .borderRadius(2)
              .backgroundColor('#FFFFFF')
          }
          .layoutWeight(1)
          .height(4)
          Text(Math.round(this.brightnessLevel * 100) + '%')
            .fontSize(10)
            .fontColor('#FFFFFF')
            .width(30)
            .textAlign(TextAlign.End)
        }
      }
      .height(44)
      .width(this.brightnessAdjusting ? 172 : 44)
      .padding({ left: 10, right: 10 })
      .borderRadius(22)
      .backgroundColor(this.brightnessAdjusting ? 'rgba(0,0,0,0.55)' : '#00000000')
      .animation({ duration: 140, curve: Curve.EaseOut })
      .accessibilityText('亮度')
      .gesture(
        PanGesture({ direction: PanDirection.Vertical, distance: 1 })
          .onActionStart(() => {
            this.showControls();
            this.brightnessStart = this.brightnessLevel;
            this.brightnessAdjusting = true;
          })
          .onActionUpdate((event: GestureEvent) => {
            this.adjustBrightness(event.offsetY);
          })
          .onActionEnd(() => {
            this.brightnessAdjusting = false;
            this.scheduleHide();
          })
          .onActionCancel(() => {
            this.brightnessAdjusting = false;
          })
      )

      Column() {
        SymbolGlyph($r('sys.symbol.lock_fill'))
          .fontSize(24)
          .fontColor(['#FFFFFF'])
      }
      .width(44)
      .height(44)
      .justifyContent(FlexAlign.Center)
      .accessibilityText('锁定')
      .onClick(() => {
        this.locked = true;
        this.controls = false;
        this.hidePanels();
      })

      Column() {
        SymbolGlyph($r('sys.symbol.screen_rotation'))
          .fontSize(24)
          .fontColor(['#FFFFFF'])
      }
      .width(44)
      .height(44)
      .justifyContent(FlexAlign.Center)
      .accessibilityText('翻转')
      .onClick(() => {
        this.manager.toggleOrientation();
        this.showControls();
      })
    }
    // 收起时只占按钮本身的宽度，避免空白区域挡住上下滑切集；左手握持时镜像到左侧。
    .width(this.brightnessAdjusting ? 172 : 44)
    .alignItems(this.handLeft ? HorizontalAlign.Start : HorizontalAlign.End)
    .position({
      x: this.handLeft ?
        this.safeLeft + 14 :
        this.vpWidth - (this.brightnessAdjusting ? 186 : 58) - this.safeRight,
      y: this.vpHeight - (this.landscape ? 250 : 300)
    })
  }

  @Builder
  bottomBar() {
    Column({ space: 2 }) {
      Row({ space: 2 }) {
        this.speedButton()
        this.danmakuToggle()
        this.toolButton('选集', () => {
          this.controls = true;
          this.clearHideTimer();
          // 延迟到本次点击结束后再展开，避免同一次触摸立刻命中面板遮罩导致闪退。
          setTimeout(() => {
            this.panelVisible = true;
            this.manager.setPanelOpen(true);
          }, 60);
        })
        this.qualityButton()
        Blank()
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Slider({
        value: this.positionSec(),
        min: 0,
        max: Math.max(1, this.durationSec()),
        step: 0.1,
        style: SliderStyle.OutSet
      })
        .width('100%')
        .trackThickness(3)
        .selectedColor('#FFFFFF')
        .trackColor('#4DFFFFFF')
        .blockColor('#FFFFFF')
        .blockSize({ width: 12, height: 12 })
        .onChange((value: number, mode: SliderChangeMode) => {
          if (mode === SliderChangeMode.Begin) {
            this.dragging = true;
          }
          this.dragSeconds = value;
          if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
            this.manager.seekTo(value * 1000);
            this.dragging = false;
            this.scheduleHide();
          }
        })

      Row() {
        Text(formatTime(this.positionSec() * 1000))
          .fontSize(10)
          .fontColor('#B3FFFFFF')
        Blank()
        Text(formatDuration(this.uiDuration))
          .fontSize(10)
          .fontColor('#B3FFFFFF')
      }
      .width('100%')
      .padding({ left: 8, right: 8 })
    }
    .width('100%')
    .padding({
      left: 16 + this.safeLeft,
      right: 16 + this.safeRight,
      bottom: 10 + this.safeBottom
    })
    .alignItems(HorizontalAlign.Start)
    .zIndex(2)
  }

  @Builder
  toolButton(title: string, onTap: () => void) {
    Text(title)
      .fontSize(12)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .maxLines(1)
      .height(34)
      .padding({ left: 7, right: 7 })
      .textAlign(TextAlign.Center)
      .onClick(() => {
        onTap();
      })
  }

  /** 倍速按钮直接读取 uiSpeed，确保切换后文字立即刷新，不再停在 1x。 */
  @Builder
  speedButton() {
    Text(this.uiSpeed + 'x')
      .fontSize(12)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .maxLines(1)
      .height(34)
      .padding({ left: 7, right: 7 })
      .textAlign(TextAlign.Center)
      .onClick(() => {
        this.chooseSpeed();
      })
  }

  /** 画质按钮直接读取 uiQuality，切换后文字立即同步。 */
  @Builder
  qualityButton() {
    Text(this.qualityText())
      .fontSize(12)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .maxLines(1)
      .height(34)
      .padding({ left: 7, right: 7 })
      .textAlign(TextAlign.Center)
      .onClick(() => {
        this.chooseQuality();
      })
  }

  /** 底部控件栏内的弹幕开关：文字与底色随真实开关状态过渡。 */
  @Builder
  danmakuToggle() {
    Row({ space: 3 }) {
      Text('弹幕')
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.uiDanmaku ? '#FFFFFF' : '#80FFFFFF')
        .animation({ duration: 180, curve: Curve.EaseOut })
      Text(this.uiDanmaku ? '开' : '关')
        .fontSize(10)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.uiDanmaku ? '#FF6E8B' : '#80FFFFFF')
        .animation({ duration: 180, curve: Curve.EaseOut })
    }
    .height(34)
    .padding({ left: 7, right: 7 })
    .onClick(() => {
      const next: boolean = !this.uiDanmaku;
      this.uiDanmaku = next;
      animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
        this.store.updateSettings((settings: Settings) => {
          settings.danmaku = next;
        });
      });
      this.showControls();
    })
  }

  /** 播放设置单行：只显示当前值，点行打开底部选择面板。 */
  @Builder
  quickRow(title: string, value: string, onTap: () => void) {
    Row({ space: 10 }) {
      Text(title)
        .fontSize(14)
        .fontColor('#FFFFFF')
      Blank()
      Text(value)
        .fontSize(12)
        .fontColor('#B3FFFFFF')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text('›')
        .fontSize(16)
        .fontColor('#80FFFFFF')
    }
    .width('100%')
    .height(42)
    .onClick(() => {
      onTap();
    })
  }

  private sleepOptions(): string[] {
    return ['关闭', '30', '60', '播完本剧', '自定义'];
  }

  /** 当前定时关闭在面板中对应的选项值。 */
  private sleepCurrent(): string {
    if (this.uiSleepLabel === '未开启') {
      return '关闭';
    }
    if (this.uiSleepLabel.indexOf('播完本剧') >= 0) {
      return '播完本剧';
    }
    if (this.uiSleepLabel.indexOf('30 分钟') >= 0) {
      return '30';
    }
    if (this.uiSleepLabel.indexOf('60 分钟') >= 0) {
      return '60';
    }
    return '自定义';
  }

  private choiceList(values: string[], suffix: string = ''): ChoiceOption[] {
    const result: ChoiceOption[] = [];
    for (const value of values) {
      result.push(new ChoiceOption(value + suffix, value));
    }
    return result;
  }

  private openChoice(kind: string, title: string, value: string, options: ChoiceOption[]): void {
    this.choiceKind = kind;
    this.choiceTitle = title;
    this.choiceValue = value;
    this.choiceOptions = options;
    this.choiceOpen = true;
    this.showControls();
  }

  private chooseSleep(): void {
    this.openChoice('sleep', '定时关闭', this.sleepCurrent(),
      this.choiceList(this.sleepOptions()));
  }

  private chooseQuality(): void {
    const rows: PlayQuality[] = this.qualities();
    const options: ChoiceOption[] = [];
    for (const row of rows) {
      options.push(new ChoiceOption(row.label, row.label));
    }
    this.openChoice('quality', '清晰度', this.uiQuality.length > 0 ? this.uiQuality : this.qualityText(),
      options);
  }

  private chooseSpeed(): void {
    this.openChoice('speed', '倍速', this.uiSpeed.toString(),
      this.choiceList(this.speedOptions().map((value: number) => value.toString()), 'x'));
  }

  private applyChoice(value: string): void {
    const kind: string = this.choiceKind;
    this.choiceOpen = false;
    this.showControls();
    if (kind === 'sleep') {
      if (value === '自定义') {
        this.sleepCustomOpen = true;
        return;
      }
      this.sleepCustomOpen = false;
      this.applySleep(value);
      this.uiSleepLabel = this.manager.sleepLabel();
      return;
    }
    if (kind === 'quality') {
      this.manager.setQuality(value);
      this.uiQuality = value;
      return;
    }
    if (kind === 'speed') {
      const speed: number = Number(value);
      this.manager.setSpeed(speed);
      this.uiSpeed = speed;
    }
  }

  /** 自定义定时：最长 12 小时，统一换算成分钟交给 PlayerManager。 */
  private applyCustomSleep(): void {
    const hours: number = Number(this.sleepHourText);
    const minutes: number = Number(this.sleepMinuteText);
    const h: number = Number.isFinite(hours) ? Math.max(0, Math.min(12, Math.floor(hours))) : 0;
    const m: number = Number.isFinite(minutes) ? Math.max(0, Math.min(59, Math.floor(minutes))) : 0;
    const total: number = h * 60 + m;
    if (total <= 0) {
      toast('请输入有效的关闭时间');
      return;
    }
    this.manager.setSleepTimer('duration', total);
    this.uiSleepLabel = this.manager.sleepLabel();
    this.sleepCustomOpen = false;
  }

  private async openCast(): Promise<void> {
    const context = AppContext.context;
    if (context === undefined || this.castBusy) {
      return;
    }
    this.castBusy = true;
    try {
      const helper: avSession.AVCastPickerHelper = new avSession.AVCastPickerHelper(context);
      await helper.select();
      const ok: boolean = await this.manager.castCurrent();
      toast(ok ? '已连接投屏设备' : '未连接投屏设备');
    } catch (error) {
      toast('当前环境不支持系统投屏');
    }
    this.castBusy = false;
  }

  private applySleep(label: string): void {
    if (label === '关闭') {
      this.manager.setSleepTimer('off', 0);
    } else if (label === '播完本剧') {
      this.manager.setSleepTimer('dramaEnd', 0);
    } else {
      this.manager.setSleepTimer('duration', Number(label));
    }
  }

  @Builder
  quickPanel() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')
        .onClick(() => {
          this.quickOpen = false;
        })
      Column({ space: 14 }) {
        Row({ space: 10 }) {
          Text('播放设置')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Blank()
          Text('关闭')
            .fontSize(13)
            .fontColor('#B3FFFFFF')
            .onClick(() => {
              this.quickOpen = false;
            })
        }
        .width('100%')

        this.quickRow('定时关闭', this.uiSleepLabel, () => {
          this.chooseSleep();
        })

        if (this.sleepCustomOpen) {
          Row({ space: 8 }) {
            TextInput({ text: this.sleepHourText })
              .type(InputType.Number)
              .width(48)
              .height(36)
              .fontSize(13)
              .fontColor('#FFFFFF')
              .textAlign(TextAlign.Center)
              .backgroundColor('#33FFFFFF')
              .borderRadius(8)
              .padding({ left: 4, right: 4 })
              .onChange((value: string) => {
                this.sleepHourText = value;
              })
            Text('小时')
              .fontSize(12)
              .fontColor('#B3FFFFFF')
            TextInput({ text: this.sleepMinuteText })
              .type(InputType.Number)
              .width(48)
              .height(36)
              .fontSize(13)
              .fontColor('#FFFFFF')
              .textAlign(TextAlign.Center)
              .backgroundColor('#33FFFFFF')
              .borderRadius(8)
              .padding({ left: 4, right: 4 })
              .onChange((value: string) => {
                this.sleepMinuteText = value;
              })
            Text('分钟')
              .fontSize(12)
              .fontColor('#B3FFFFFF')
            Blank()
            Text('开始')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.colors().onPrimary)
              .backgroundColor(Theme.colors().primary)
              .borderRadius(999)
              .padding({ left: 16, right: 16, top: 8, bottom: 8 })
              .onClick(() => {
                this.applyCustomSleep();
              })
          }
          .width('100%')
        }

        Row() {
          Text('后台播放')
            .fontSize(14)
            .fontColor('#FFFFFF')
          Blank()
          Toggle({ type: ToggleType.Switch, isOn: this.settings.backgroundPlayback })
            .selectedColor(Theme.colors().primary)
            .onChange((value: boolean) => {
              this.store.updateSettings((settings: Settings) => {
                settings.backgroundPlayback = value;
              });
            })
        }
        .width('100%')

        Row() {
          Text('自动小窗')
            .fontSize(14)
            .fontColor('#FFFFFF')
          Blank()
          Toggle({ type: ToggleType.Switch, isOn: this.settings.autoPip })
            .selectedColor(Theme.colors().primary)
            .onChange((value: boolean) => {
              this.store.updateSettings((settings: Settings) => {
                settings.autoPip = value;
              });
              this.manager.updateAutoPip(value);
            })
        }
        .width('100%')

        Row() {
          Text('投屏')
            .fontSize(14)
            .fontColor('#FFFFFF')
          Blank()
          Text(this.castBusy ? '连接中…' : '选择设备')
            .fontSize(12)
            .fontColor(Theme.colors().primary)
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .onClick(() => {
              this.openCast();
            })
        }
        .width('100%')

        this.quickRow('清晰度', this.qualityText(), () => {
          this.chooseQuality();
        })

        this.quickRow('倍速', this.uiSpeed + 'x', () => {
          this.chooseSpeed();
        })
      }
      .width('86%')
      .padding(18)
      .backgroundColor('rgba(20,22,28,0.62)')
      .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
      .border({ width: 1, color: 'rgba(255,255,255,0.12)' })
      .borderRadius(18)
      .shadow({ radius: 28, color: 'rgba(0,0,0,0.55)', offsetY: 10 })
    }
    .width('100%')
    .height('100%')
    .zIndex(5)
  }

  @Builder
  episodePanel() {
    Stack({ alignContent: Alignment.BottomStart }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')
        .onClick(() => {
          this.closePanel();
        })
      Column() {
        Row() {
          Text('选集')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(Theme.colors().text)
          Blank()
          Text('共 ' + this.manager.totalEpisodes() + ' 集')
            .fontSize(11)
            .fontColor(Theme.colors().secondary)
          Text('  ✕')
            .fontSize(15)
            .fontColor(Theme.colors().text)
            .onClick(() => {
              this.closePanel();
            })
        }
        .width('100%')
        .padding({ left: 18, right: 18, top: 16, bottom: 12 })

        Scroll() {
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
            ForEach(this.episodes(), (episode: Episode) => {
              Column({ space: 2 }) {
                Text(episode.number.toString())
                  .fontSize(13)
                  .fontWeight(episode.number === this.uiEpisode ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor(episode.number === this.uiEpisode ?
                    Theme.colors().onPrimary : Theme.colors().text)
                if (episode.vip) {
                  Text('VIP')
                    .fontSize(7)
                    .fontColor(episode.number === this.uiEpisode ?
                      Theme.colors().onPrimary : Theme.colors().secondary)
                }
              }
              .width('18%')
              .height(44)
              .justifyContent(FlexAlign.Center)
              .backgroundColor(episode.number === this.uiEpisode ?
                Theme.colors().primary : Theme.colors().elevated)
              .borderRadius(8)
              .margin({ bottom: 8 })
              .onClick(() => {
                this.manager.playEpisode(episode.number);
                this.closePanel();
              })
            }, (episode: Episode) => 'panel' + episode.number +
              (episode.number === this.uiEpisode ? ':on' : ''))
          }
          .width('100%')
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('62%')
      .backgroundColor(Theme.colors().card)
      .borderRadius({ topLeft: 20, topRight: 20 })
      .padding({ left: 14, right: 14, bottom: 20 })
    }
    .width('100%')
    .height('100%')
    .zIndex(3)
  }

  private leavePlayer(): void {
    // 横屏返回先切回竖屏，再次返回才退出播放页。
    if (this.manager.landscape) {
      this.manager.setLandscape(false);
      return;
    }
    if (this.pip) {
      this.manager.stopPiP();
      AppStorage.setOrCreate(AppStorageKeys.PLAYER_VISIBLE, true);
      return;
    }
    this.manager.close();
  }
}
