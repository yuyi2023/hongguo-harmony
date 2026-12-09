import { display, window } from '@kit.ArkUI';
import { Theme } from '../model/Theme';
import { AppContext, AppStorageKeys, AppStore, Nav } from '../store/AppStore';
import { GlassSurface } from '../components/Common';
import { SystemBars } from '../components/SystemBars';
import { ExplorePage } from './ExplorePage';
import { FeedPage } from './FeedPage';
import { FollowPage } from './FollowPage';
import { MinePage } from './MinePage';

class ShellTab {
  label: string;
  hint: string;

  constructor(label: string, hint: string) {
    this.label = label;
    this.hint = hint;
  }
}

@Component
export struct MainShell {
  @Consume('store') store: AppStore;
  @StorageLink(AppStorageKeys.SHELL_TAB) @Watch('onTabChanged') tabKey: string = 'discover';
  @StorageLink(AppStorageKeys.IS_WIDE) isWide: boolean = false;
  @StorageLink(AppStorageKeys.DATA_REVISION) @Watch('onSettingsChanged') dataRevision: number = 0;
  @StorageLink(AppStorageKeys.PLAYER_VISIBLE) playerVisible: boolean = false;
  @StorageLink(AppStorageKeys.OVERLAY_OPEN) overlayOpen: boolean = false;
  @StorageLink(AppStorageKeys.CROP_OPEN) cropOpen: boolean = false;
  @StorageLink(AppStorageKeys.ROUTE) route: string = 'shell';
  @State safeBottom: number = 0;
  @State safeTop: number = 0;
  @State screenWidth: number = 360;
  @State railHeight: number = 440;
  @State keyboardHeight: number = 0;
  private keyboardListener: ((height: number) => void) | undefined = undefined;
  private boundWindow: window.Window | undefined = undefined;
  /** 访问过的页签保持挂载：返回主页时不重建、不重复请求，滚动位置也保留。 */
  @State visited: boolean[] = [true, false, false, false];

  private tab(): number {
    const index: number = this.keys().indexOf(this.tabKey);
    return index >= 0 ? index : 0;
  }

  private keys(): string[] {
    return ['discover', 'feed', 'follow', 'mine'];
  }

  private setTab(index: number): void {
    this.tabKey = this.keys()[index];
  }

  aboutToAppear(): void {
    // 主题切换会重建组件树，挂载时恢复当前页签的访问标记。
    this.ensureVisited(this.tab());
    this.dropHiddenTab();
    this.bindWindow();
  }

  aboutToDisappear(): void {
    const win: window.Window | undefined = this.boundWindow;
    if (win !== undefined && this.keyboardListener !== undefined) {
      try {
        win.off('keyboardHeightChange', this.keyboardListener);
      } catch (error) {
        // 窗口已销毁时忽略
      }
    }
    this.boundWindow = undefined;
    this.keyboardListener = undefined;
  }

  private bindWindow(): void {
    AppStorage.setOrCreate(AppStorageKeys.SHELL_BAR_SPACE, Theme.defaultBarSpace());
    AppStorage.setOrCreate(AppStorageKeys.SHELL_TOP_INSET, 0);
    try {
      const displayInfo = display.getDefaultDisplaySync();
      this.screenWidth = px2vp(displayInfo.width);
      this.railHeight = Math.min(560, Math.max(360, px2vp(displayInfo.height) * 0.62));
    } catch (error) {
      this.screenWidth = 360;
      this.railHeight = 440;
    }
    const win: window.Window | undefined = AppContext.mainWindow;
    if (win === undefined) {
      return;
    }
    this.boundWindow = win;
    try {
      const system: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      this.safeBottom = px2vp(system.bottomRect.height);
      this.safeTop = px2vp(system.topRect.height);
      AppStorage.setOrCreate(AppStorageKeys.SHELL_TOP_INSET, this.safeTop);
      AppStorage.setOrCreate(AppStorageKeys.SHELL_BAR_SPACE,
        Theme.barSpace(this.safeBottom, this.screenWidth));
    } catch (error) {
      this.safeBottom = 0;
      this.safeTop = 0;
    }
    this.keyboardListener = (height: number) => {
      this.keyboardHeight = px2vp(height);
    };
    try {
      win.on('keyboardHeightChange', this.keyboardListener);
    } catch (error) {
      this.keyboardListener = undefined;
    }
  }

  private onTabChanged(): void {
    this.ensureVisited(this.tab());
    if (this.tabKey === 'feed') {
      SystemBars.applyFeed();
    } else {
      SystemBars.apply();
    }
  }

  private onSettingsChanged(): void {
    this.dropHiddenTab();
  }

  /** 首页被隐藏时，若正停在首页则退回发现（短视频流）。 */
  private dropHiddenTab(): void {
    if (!this.browseVisible() && this.tab() === 0) {
      this.setTab(1);
      this.ensureVisited(1);
    }
  }

  private browseVisible(): boolean {
    return this.store.currentProfile().browse;
  }

  private visibleTabIndexes(): number[] {
    const base: number[] = [0, 1, 2, 3];
    return this.browseVisible() ? base : base.filter((index: number) => index !== 0);
  }

  private ensureVisited(index: number): void {
    if (index < 0 || index >= this.visited.length || this.visited[index]) {
      return;
    }
    const next: boolean[] = this.visited.slice();
    next[index] = true;
    this.visited = next;
  }

  private select(index: number): void {
    if (this.tab() !== index) {
      this.setTab(index);
    }
    this.ensureVisited(index);
  }

  private tabs: ShellTab[] = [
    new ShellTab('首页', 'HOME'),
    new ShellTab('发现', 'FEED'),
    new ShellTab('追剧', 'FOLLOW'),
    new ShellTab('我的', 'MINE')
  ];

  private iconOf(index: number): Resource {
    if (index === 0) {
      return $r('app.media.ic_tab_discover');
    }
    if (index === 1) {
      return $r('app.media.ic_tab_feed');
    }
    if (index === 2) {
      return $r('app.media.ic_tab_follow');
    }
    return $r('app.media.ic_tab_mine');
  }

  /** 键盘、底部面板、播放页、裁剪层或二级页面出现时，悬浮底栏下沉淡出。 */
  private barHidden(): boolean {
    return this.keyboardHeight > 0 || this.overlayOpen || this.playerVisible ||
      this.cropOpen || this.route !== 'shell';
  }

  build() {
    if (this.isWide) {
      Row() {
        this.sideBar()
        Column() {
          this.content()
        }
        .layoutWeight(1)
        .height('100%')
        .padding({ top: this.tabKey === 'feed' ? 0 : this.safeTop })
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Theme.colors().bg)
    } else {
      Stack({ alignContent: Alignment.Bottom }) {
        Column() {
          this.content()
        }
        .width('100%')
        .height('100%')
        .padding({ top: this.tabKey === 'feed' ? 0 : this.safeTop })
        this.bottomBar()
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Theme.colors().bg)
    }
  }

  @Builder
  content() {
    Stack() {
      if (this.visited[0]) {
        Column() {
          ExplorePage()
        }
        .width('100%')
        .height('100%')
        .visibility(this.tab() === 0 ? Visibility.Visible : Visibility.None)
      }
      if (this.visited[1]) {
        Column() {
          FeedPage()
        }
        .width('100%')
        .height('100%')
        .visibility(this.tab() === 1 ? Visibility.Visible : Visibility.None)
      }
      if (this.visited[2]) {
        Column() {
          FollowPage()
        }
        .width('100%')
        .height('100%')
        .visibility(this.tab() === 2 ? Visibility.Visible : Visibility.None)
      }
      if (this.visited[3]) {
        Column() {
          MinePage()
        }
        .width('100%')
        .height('100%')
        .visibility(this.tab() === 3 ? Visibility.Visible : Visibility.None)
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 宽屏：左侧悬浮玻璃栏，整体是短胶囊而不是顶天立地的长条。 */
  @Builder
  sideBar() {
    Row() {
      Column() {
        GlassSurface({ radius: 28, blurStyle: BlurStyle.COMPONENT_ULTRA_THIN, effectOnly: true }) {
          Column() {
          Column() {
            Text('果')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
          }
          .width(36)
          .height(36)
          .borderRadius(12)
          .justifyContent(FlexAlign.Center)
          .linearGradient({
            angle: 135,
            colors: [[Theme.colors().primary, 0.0], ['#8E2D5B', 1.0]]
          })
          .shadow({ radius: 12, color: Theme.colors().glow, offsetY: 4 })
          .margin({ top: 10, bottom: 12 })

          ForEach(this.visibleTabIndexes(), (index: number) => {
            Column({ space: 2 }) {
              Image(this.iconOf(index))
                .width(Theme.railIcon())
                .height(Theme.railIcon())
                .fillColor(this.tab() === index ? Theme.colors().primary : Theme.colors().barText)
              Text(this.tabs[index].label)
                .fontSize(Theme.railFont())
                .fontWeight(this.tab() === index ? FontWeight.Medium : FontWeight.Normal)
                .fontColor(this.tab() === index ? Theme.colors().primary : Theme.colors().barText)
            }
            .width(Theme.railItemWidth())
            .height(Theme.railItemHeight())
            .justifyContent(FlexAlign.Center)
            .borderRadius(14)
            .backgroundColor(this.tab() === index ? Theme.colors().selectedCapsule : '#00000000')
            .margin({ bottom: 3 })
            .onClick(() => {
              this.select(index);
            })
          }, (index: number) => this.tabs[index].hint + (this.tab() === index ? ':on' : ':off'))

          Blank()

          Column() {
            Text('设置')
              .fontSize(9.5)
              .fontColor(Theme.colors().barText)
          }
          .width(Theme.railItemWidth())
          .height(40)
          .justifyContent(FlexAlign.Center)
          .borderRadius(14)
          .backgroundColor(Theme.colors().elevated)
          .margin({ bottom: 8 })
          .onClick(() => {
            Nav.go('settings');
          })
        }
        .width(Theme.railWidth())
        .height('100%')
        .alignItems(HorizontalAlign.Center)
        .padding({ top: 2, bottom: 2 })
        }
      }
      .width(Theme.railWidth())
      .height(this.railHeight)
    }
    .width(84)
    .height('100%')
    .padding({ left: 10, right: 10, top: 12, bottom: 12 })
    .alignItems(VerticalAlign.Center)
  }

  /** 手机：悬浮玻璃胶囊底栏，内容从其后真实滚过。 */
  @Builder
  bottomBar() {
    // 沉浸光感只在 Navigation 标题栏或横向 Tabs 底部 TabBar 作用域生效；
    // 这里用单页 Tabs 的底部 TabBar 承载胶囊，以接入系统材质。
    Tabs({ barPosition: BarPosition.End, index: 0 }) {
      TabContent() {
        Column()
      }
      .tabBar(this.barCapsule)
    }
    .width('100%')
    .height(Theme.barSpace(this.safeBottom, this.screenWidth))
    .barHeight(Theme.barSpace(this.safeBottom, this.screenWidth))
    .barMode(BarMode.Fixed)
    .barBackgroundColor('#00000000')
    .barBackgroundBlurStyle(BlurStyle.NONE)
    .scrollable(false)
    .translate({ y: this.barHidden() ? 96 : 0 })
    .opacity(this.barHidden() ? 0 : 1)
    .animation({ duration: Theme.durationBase(), curve: Curve.EaseOut })
  }

  @Builder
  barCapsule() {
    Column() {
      Column() {
        GlassSurface({
          radius: Theme.barHeightFor(this.screenWidth) / 2,
          blurStyle: BlurStyle.COMPONENT_ULTRA_THIN,
          effectOnly: true,
          immersive: true
        }) {
          Row() {
            ForEach(this.visibleTabIndexes(), (index: number) => {
              Column({ space: 4 }) {
                Image(this.iconOf(index))
                  .width(Theme.barIconFor(this.screenWidth))
                  .height(Theme.barIconFor(this.screenWidth))
                  .fillColor(this.tab() === index ? Theme.colors().primary : Theme.colors().barText)
                Text(this.tabs[index].label)
                  .fontSize(Theme.barFontFor(this.screenWidth))
                  .fontWeight(this.tab() === index ? FontWeight.Medium : FontWeight.Normal)
                  .fontColor(this.tab() === index ? Theme.colors().primary : Theme.colors().barText)
                  .animation({ duration: Theme.durationFast(), curve: Curve.EaseOut })
              }
              .layoutWeight(1)
              .height(Theme.barHeightFor(this.screenWidth) - 6)
              .justifyContent(FlexAlign.Center)
              .onClick(() => {
                this.select(index);
              })
            }, (index: number) => 'bar' + this.tabs[index].hint + (this.tab() === index ? ':on' : ':off'))
          }
          .width('100%')
          .height('100%')
          .alignItems(VerticalAlign.Center)
          .padding({ left: 3, right: 3 })
        }
      }
      .width(Theme.barWidth(this.screenWidth))
      .height(Theme.barHeightFor(this.screenWidth))
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
    .justifyContent(FlexAlign.End)
    .padding({ bottom: this.safeBottom + Theme.barGap(this.screenWidth) })
  }
}
