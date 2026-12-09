import { display, window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { AppContext, AppStorageKeys, AppStore, Nav } from '../store/AppStore';
import { PlayerManager } from '../player/PlayerManager';
import { SystemBars } from '../components/SystemBars';
import { AvatarCropper, toast } from '../components/Common';
import { Theme } from '../model/Theme';
import { HomeCache } from '../source/HomeCache';
import { MainShell } from './MainShell';
import { DetailPage } from './DetailPage';
import { SearchPage } from './SearchPage';
import { SettingsPage } from './SettingsPage';
import { SettingsSectionPage } from './SettingsSectionPage';
import { UsersPage } from './UsersPage';
import { LoginPage } from './LoginPage';
import { BackupPage } from './BackupPage';
import { SourcesPage } from './SourcesPage';
import { DownloadsPage } from './DownloadsPage';
import { HistoryPage } from './HistoryPage';
import { PlayerPage } from './PlayerPage';
import { SourceManager } from '../source/SourceManager';
import { ModuleHostView } from '../source/ModuleRuntime';
import { DownloadManager } from '../download/DownloadManager';

@Entry
@Component
struct Index {
  @Provide('store') store: AppStore = AppStore.instance;
  @StorageLink(AppStorageKeys.ROUTE) route: string = 'shell';
  @StorageLink(AppStorageKeys.PLAYER_SESSION) session: boolean = false;
  @StorageLink(AppStorageKeys.PLAYER_VISIBLE) playerVisible: boolean = false;
  @StorageLink(AppStorageKeys.PIP_ACTIVE) pip: boolean = false;
  @StorageLink(AppStorageKeys.IS_WIDE) isWide: boolean = false;
  @StorageLink(AppStorageKeys.DATA_REVISION) @Watch('onThemeTick') revision: number = 0;
  @StorageLink(AppStorageKeys.SYSTEM_DARK) @Watch('onThemeTick') systemDark: boolean = false;
  @StorageLink(AppStorageKeys.THEME_REVISION) themeRevision: number = 0;
  @StorageLink(AppStorageKeys.PLAY_NOW) @Watch('onPlayNow') playNowId: string = '';
  @StorageLink(AppStorageKeys.LOGIN_REQUIRED) loginRequired: boolean = false;
  @StorageLink(AppStorageKeys.CROP_OPEN) cropOpen: boolean = false;
  @StorageLink(AppStorageKeys.CROP_URI) cropUri: string = '';
  @StorageLink(AppStorageKeys.SHELL_TOP_INSET) safeTop: number = 0;
  @State splashVisible: boolean = true;
  private win: window.Window | undefined = undefined;
  private rootBackAt: number = 0;

  aboutToAppear(): void {
    this.applyDisplayMode();
    this.listenWindow();
    this.boot();
    SystemBars.apply();
    setTimeout(() => {
      animateTo({ duration: 320, curve: Curve.EaseOut }, () => {
        this.splashVisible = false;
      });
    }, 1300);
  }

  private onThemeTick(): void {
    SystemBars.apply();
    this.applyDisplayMode();
  }

  /** 裁剪完成：写入当前用户头像并通知全局刷新，路径已带时间戳避免图片缓存。 */
  private finishCrop(path: string): void {
    const profile = this.store.currentProfile();
    profile.avatarPath = path;
    this.store.save();
    this.store.notify();
    this.cropOpen = false;
    AppStorage.setOrCreate(AppStorageKeys.CROP_URI, '');
    toast('头像已更新');
  }

  /** 列表卡片直接播放：消费 Nav.openDrama 写入的 dramaId。 */
  private onPlayNow(): void {
    const dramaId: string = this.playNowId;
    if (dramaId.length === 0) {
      return;
    }
    AppStorage.setOrCreate(AppStorageKeys.PLAY_NOW, '');
    const resume = this.store.resumeFor(dramaId);
    PlayerManager.instance.open(dramaId, resume === undefined ? 1 : resume.episode);
  }

  private async boot(): Promise<void> {
    const context = AppContext.context;
    if (context !== undefined) {
      try {
        await AppStore.instance.init(context);
        await HomeCache.instance.init(context);
        // 设置加载完成后同步一次应用深浅色与界面模式，覆盖系统默认。
        SystemBars.apply();
        this.applyDisplayMode();
        const settings = this.store.data.settings;
        AppStorage.setOrCreate(AppStorageKeys.COVER_BLUR_MANUAL, false);
        AppStorage.setOrCreate(AppStorageKeys.COVER_BLUR_ON,
          settings.blurCoversButton && settings.blurCoversLaunch !== 'off');
        const profile = this.store.currentProfile();
        AppStorage.setOrCreate(AppStorageKeys.LOGIN_REQUIRED,
          settings.forceLogin && (profile.pinHash.length > 0 || this.store.data.profiles.length > 1));
      } catch (error) {
        // 缓存初始化失败不阻塞启动
      }
    }
    await SourceManager.instance.init();
    await DownloadManager.instance.init();
    await this.hydrateLibrary();
  }

  /** 重启后为追剧/记录里的旧剧集补全资料（封面、集数）。 */
  private async hydrateLibrary(): Promise<void> {
    const ids: string[] = [];
    const installed: string[] = this.store.data.settings.installedSources;
    // 追剧优先，其次观看记录；只补已安装站源的条目，避免用错站源取回错误资料。
    for (const entry of this.store.data.follows) {
      this.addHydrateId(ids, entry.dramaId, installed);
    }
    for (const entry of this.store.data.history) {
      this.addHydrateId(ids, entry.dramaId, installed);
    }
    for (const id of ids.slice(0, 30)) {
      if (this.store.drama(id) !== undefined) {
        continue;
      }
      try {
        await SourceManager.instance.detail(id);
      } catch (error) {
        // 单个旧剧集失效不影响启动。
      }
    }
  }

  private addHydrateId(ids: string[], dramaId: string, installed: string[]): void {
    const separator: number = dramaId.indexOf(':');
    if (separator <= 0 ||
      !installed.includes(dramaId.substring(0, separator))) {
      return;
    }
    if (!ids.includes(dramaId)) {
      ids.push(dramaId);
    }
  }

  aboutToDisappear(): void {
    if (this.win !== undefined) {
      this.win.off('windowSizeChange');
    }
  }

  private isWideScreen(widthVp: number = -1): boolean {
    try {
      const width: number = widthVp >= 0 ? widthVp :
        px2vp(display.getDefaultDisplaySync().width);
      const mode: string = this.store.data.settings.displayMode;
      if (mode === 'phone') {
        return false;
      }
      if (mode === 'pad' || mode === 'television' || mode === 'window') {
        return true;
      }
      const type: string = deviceInfo.deviceType.toLowerCase();
      if (type === 'tablet' || type === '2in1' || type === 'tv') {
        return true;
      }
      if (type === 'phone') {
        return false;
      }
      return width >= 720;
    } catch (error) {
      return this.store.data.settings.displayMode === 'pad';
    }
  }

  private applyDisplayMode(): void {
    AppStorage.setOrCreate(AppStorageKeys.IS_WIDE, this.isWideScreen());
  }

  private listenWindow(): void {
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      this.win = win;
      win.on('windowSizeChange', (size: window.Size) => {
        AppStorage.setOrCreate(AppStorageKeys.IS_WIDE, this.isWideScreen(px2vp(size.width)));
        SystemBars.apply();
      });
    }).catch(() => {
    });
  }

  build() {
    Stack() {
      // 主题（含跟随系统）切换时整体重建页面树，保证所有静态取色的组件立即刷新。
      ForEach([this.themeRevision], (value: number) => {
        this.shellContent()
      }, (value: number) => 'shell' + value + (this.systemDark ? 'd' : 'l'))

      // 播放页与模块宿主不参与主题重建，避免切换系统深浅色打断播放。
      if (this.session) {
        PlayerPage({ manager: PlayerManager.instance })
      }
      ModuleHostView()

      if (this.loginRequired) {
        Column() {
          LoginPage()
        }
        .width('100%')
        .height('100%')
        .padding({ top: this.safeTop })
        .backgroundColor(Theme.colors().bg)
      }

      if (this.splashVisible) {
        this.splashView()
      }

      // 头像裁剪提升到全屏层，盖住底部导航栏，裁剪期间不留入口。
      if (this.cropOpen) {
        AvatarCropper({
          uri: this.cropUri,
          cropKey: this.store.currentProfile().id,
          onDone: (path: string) => {
            this.finishCrop(path);
          },
          onCancel: () => {
            this.cropOpen = false;
            AppStorage.setOrCreate(AppStorageKeys.CROP_URI, '');
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.colors().bg)
    .accessibilityText('鸿果短剧 ' + this.revision)
  }

  /** HarmonyOS 风格启动页：居中图标 + 品牌标语，启动完成后淡出。 */
  @Builder
  splashView() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(Theme.isDark() ? '#0A0B0D' : '#F3F4F6')

      Column() {
        Blank()
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width(168)
            .height(168)
            .borderRadius(84)
            .backgroundColor(Theme.colors().primarySoft)
          Column() {
            Text('果')
              .fontSize(56)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
          }
          .width(108)
          .height(108)
          .borderRadius(26)
          .justifyContent(FlexAlign.Center)
          .linearGradient({
            angle: 135,
            colors: [[Theme.colors().primary, 0.0], ['#8E2D5B', 1.0]]
          })
          .shadow({ radius: 24, color: Theme.colors().glow, offsetY: 10 })
        }
        .width(168)
        .height(168)

        Text('鸿果短剧')
          .fontSize(27)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().text)
          .letterSpacing(2)
          .margin({ top: 26 })

        Text('在一起 向未来')
          .fontSize(14)
          .fontColor(Theme.colors().secondary)
          .letterSpacing(5)
          .margin({ top: 10 })

        Row({ space: 6 }) {
          Column()
            .width(5)
            .height(5)
            .borderRadius(3)
            .backgroundColor(Theme.colors().primary)
          Column()
            .width(5)
            .height(5)
            .borderRadius(3)
            .backgroundColor(Theme.colors().primary)
            .opacity(0.5)
          Column()
            .width(5)
            .height(5)
            .borderRadius(3)
            .backgroundColor(Theme.colors().primary)
            .opacity(0.25)
        }
        .margin({ top: 22 })

        Blank()

        Text('Powered by HarmonyOS')
          .fontSize(10)
          .fontColor(Theme.colors().secondary)
          .letterSpacing(1)
        Text('鸿蒙原生 · 在线站源 · 实时取流')
          .fontSize(9)
          .fontColor(Theme.colors().divider)
          .margin({ top: 6 })
      }
      .width('100%')
      .height('100%')
      .padding({ top: 80, bottom: 44 })
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .height('100%')
    .zIndex(99)
    .accessibilityText('启动页 在一起 向未来')
  }

  @Builder
  shellContent() {
    Stack() {
      MainShell()

      // 全面屏下二级页面同样需要顶部避让，避免标题压到状态栏图标。
      if (this.route !== 'shell') {
        Column() {
          if (this.route === 'detail') {
            DetailPage()
          } else if (this.route === 'search') {
            SearchPage()
          } else if (this.route === 'settings') {
            SettingsPage()
          } else if (this.route.indexOf('settings-') === 0) {
            // 按路由重建分区页，确保 section 参数变化时页面内容立即切换。
            ForEach([this.route], (route: string) => {
              SettingsSectionPage({ section: route.substring('settings-'.length) })
            }, (route: string) => 'sec' + route)
          } else if (this.route === 'sources') {
            SourcesPage()
          } else if (this.route === 'downloads') {
            DownloadsPage()
          } else if (this.route === 'users') {
            UsersPage()
          } else if (this.route === 'backup') {
            BackupPage()
          } else if (this.route === 'history') {
            HistoryPage({ showBack: true })
          }
        }
        .width('100%')
        .height('100%')
        .padding({ top: this.safeTop })
        .backgroundColor(Theme.colors().bg)
      }
    }
    .width('100%')
    .height('100%')
  }

  onBackPress(): boolean {
    if (this.session) {
      if (this.pip) {
        // 画中画状态按返回：结束会话并回主页。
        PlayerManager.instance.close();
        Nav.home();
        return true;
      }
      if (this.playerVisible) {
        // 先关闭选集面板 / 退出横屏，再退出播放页。
        if (PlayerManager.instance.handleBack()) {
          return true;
        }
        // 返回键退出播放页并结束会话；退到桌面由系统自动进入画中画。
        PlayerManager.instance.close();
        return true;
      }
    }
    if (this.route !== 'shell') {
      Nav.back();
      return true;
    }
    const now: number = Date.now();
    if (now - this.rootBackAt < 2200) {
      this.rootBackAt = 0;
      return false;
    }
    this.rootBackAt = now;
    toast('再返回一次就退出咯');
    return true;
  }
}
