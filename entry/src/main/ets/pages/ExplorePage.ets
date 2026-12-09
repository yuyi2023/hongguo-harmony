import { image } from '@kit.ImageKit';
import { CategoryTab, Drama, WatchEntry } from '../model/Models';
import { Theme, Material } from '../model/Theme';
import { AppContext, AppStorageKeys, AppStore, Nav } from '../store/AppStore';
import { PlayerManager } from '../player/PlayerManager';
import { CoverStore } from '../source/CoverStore';
import { HomeCache, HomeSnapshot } from '../source/HomeCache';
import { SourceManager } from '../source/SourceManager';
import { SourcePage, SourceEntry } from '../source/SourceTypes';
import { PillChip, PosterCard, SectionHeader, shouldBlurCover, toast } from '../components/Common';

/** 单个标签页的已加载内容，切换榜单时直接复用，避免清空列表转圈。 */
class TabState {
  items: Drama[] = [];
  hasMore: boolean = false;
  page: number = 1;
  at: number = 0;
}

/** 首屏至少缓冲的条数：约两屏，慢站源也能边滚边出。 */
const BUFFER_PHONE: number = 21;
const BUFFER_WIDE: number = 30;
const TAB_CACHE_TTL: number = 3 * 60 * 1000;

@Component
export struct ExplorePage {
  @Consume('store') store: AppStore;
  @StorageLink(AppStorageKeys.IS_WIDE) isWide: boolean = false;
  @StorageLink(AppStorageKeys.SHELL_BAR_SPACE) barSpace: number = Theme.defaultBarSpace();
  @StorageLink(AppStorageKeys.SOURCE_REVISION) @Watch('onSourceChanged') sourceRevision: number = 0;
  @StorageLink(AppStorageKeys.DATA_REVISION) @Watch('onDataChanged') dataRevision: number = 0;
  @StorageLink(AppStorageKeys.COVER_BLUR_ON) coverBlurOn: boolean = false;
  @State selectedTab: string = 'home';
  @State sourceName: string = '';
  @State refreshing: boolean = false;
  @State tabs: CategoryTab[] = [];
  @State items: Drama[] = [];
  @State loading: boolean = true;
  @State hasMore: boolean = false;
  @State errorText: string = '';
  @State resumeHint: string = '今日推荐';
  @State heroCover: image.PixelMap | undefined = undefined;
  @State sourcePanel: boolean = false;
  @State sourceEntries: SourceEntry[] = [];

  private page: number = 1;
  private requestToken: number = 0;
  private refreshSeq: number = 0;
  private tabStates: Map<string, TabState> = new Map<string, TabState>();
  private prefetching: boolean = false;
  private loadingMore: boolean = false;
  private revalidating: boolean = false;
  private contentHeight: number = 0;
  private viewportHeight: number = 0;

  aboutToAppear(): void {
    this.bootstrap();
  }

  onSourceChanged(): void {
    this.selectedTab = 'home';
    this.tabs = [];
    this.items = [];
    this.hasMore = false;
    this.errorText = '';
    this.tabStates.clear();
    this.prefetching = false;
    this.revalidating = false;
    this.requestToken++;
    this.bootstrap();
  }

  /** 观看记录变化后刷新“继续观看”文案，避免停留在首次渲染的初始值。 */
  onDataChanged(): void {
    this.refreshResumeHint();
  }

  private refreshResumeHint(): void {
    this.resumeHint = this.resumeText();
  }

  private async bootstrap(): Promise<void> {
    this.errorText = '';
    await this.restoreCache();
    if (this.items.length > 0) {
      // 冷启动：先直出本地缓存，随后后台静默刷新。
      this.loading = false;
      this.backgroundRefresh();
      return;
    }
    this.loading = true;
    try {
      await SourceManager.instance.init();
      this.sourceName = SourceManager.instance.activeName();
      const tabs: CategoryTab[] = await SourceManager.instance.categories();
      this.tabs = tabs;
      if (!tabs.some((tab: CategoryTab) => tab.id === this.selectedTab) && tabs.length > 0) {
        this.selectedTab = tabs[0].id;
      }
      await this.loadItems(true, false);
    } catch (error) {
      this.loading = false;
      this.errorText = (error as Error).message;
    }
  }

  /** 读取上次成功的主页快照，命中后立即渲染。 */
  private async restoreCache(): Promise<void> {
    try {
      const context = AppContext.context;
      if (context === undefined) {
        return;
      }
      await AppStore.instance.init(context);
      await HomeCache.instance.init(context);
      const snapshot: HomeSnapshot | undefined = HomeCache.instance.get();
      if (snapshot === undefined || snapshot.items.length === 0) {
        return;
      }
      const sourceId: string = AppStore.instance.data.settings.sourceId;
      if (snapshot.sourceId !== sourceId) {
        return;
      }
      this.sourceName = snapshot.sourceName.length > 0 ? snapshot.sourceName : snapshot.sourceId;
      this.tabs = snapshot.tabs;
      // 保留原始 tabId：有的站源首个分类 id 就是空串，不能替换成不存在的 home。
      this.selectedTab = snapshot.tabId;
      this.items = snapshot.items;
      this.hasMore = snapshot.hasMore;
      this.page = 2;
      this.remember(this.selectedTab);
      this.refreshHeroCover();
      this.refreshResumeHint();
    } catch (error) {
      // 缓存损坏时走正常加载流程
    }
  }

  /** 后台刷新首屏数据，成功后替换缓存内容；失败保留旧缓存。 */
  private async backgroundRefresh(): Promise<void> {
    try {
      await SourceManager.instance.init();
      this.sourceName = SourceManager.instance.activeName();
      const tabs: CategoryTab[] = await SourceManager.instance.categories();
      if (tabs.length > 0) {
        this.tabs = tabs;
        if (!tabs.some((tab: CategoryTab) => tab.id === this.selectedTab)) {
          this.selectedTab = tabs[0].id;
        }
      }
      const token: number = ++this.requestToken;
      const tabId: string = this.selectedTab;
      const page: SourcePage = await this.fetchPage(tabId, 1, false);
      if (token !== this.requestToken || page.items.length === 0) {
        return;
      }
      // 保留已缓冲的旧内容，只把新首屏排在最前，避免冷启动后列表突然变短。
      this.items = this.mergeUnique(page.items, this.items);
      this.hasMore = page.hasMore;
      this.page = 2;
      this.loading = false;
      this.remember(tabId);
      this.refreshHeroCover();
      this.refreshResumeHint();
      this.persistCache();
      this.fillBuffer();
    } catch (error) {
      // 静默失败，保留缓存首屏
    }
  }

  private persistCache(): void {
    if (this.items.length === 0) {
      return;
    }
    HomeCache.instance.save(SourceManager.instance.activeId, this.sourceName, this.selectedTab,
      this.tabs, this.items, this.hasMore);
  }

  private async loadItems(reset: boolean, force: boolean): Promise<void> {
    const tabId: string = this.selectedTab;
    const token: number = ++this.requestToken;
    if (reset) {
      this.page = 1;
      this.items = [];
      this.hasMore = false;
    }
    if (!reset && (!this.hasMore || this.loading || this.loadingMore)) {
      return;
    }
    this.loading = true;
    this.loadingMore = !reset;
    this.errorText = '';
    try {
      const page: SourcePage = await this.fetchPage(tabId, this.page, force);
      if (token !== this.requestToken || tabId !== this.selectedTab) {
        return;
      }
      this.items = reset ? this.dedupe(page.items) : this.mergeUnique(this.items, page.items);
      this.hasMore = page.hasMore;
      this.page = this.page + 1;
      this.loading = false;
      this.loadingMore = false;
      this.remember(tabId);
      this.refreshHeroCover();
      this.refreshResumeHint();
      if (reset) {
        this.persistCache();
      }
      if (!this.hasMore || page.items.length === 0) {
        return;
      }
      // 首屏或翻页成功后继续补缓冲，用户滚到底之前下一页已经在路上。
      this.fillBuffer();
    } catch (error) {
      if (token !== this.requestToken) {
        return;
      }
      this.loading = false;
      this.loadingMore = false;
      // 已有内容时翻页/预加载失败不打断浏览，静默等待下一次滚动或下拉重试。
      if (reset || this.items.length === 0) {
        this.errorText = (error as Error).message;
      }
    }
  }

  /** 带一次重试的目录请求；失败保留已有内容由调用方决定如何提示。 */
  private async fetchPage(tabId: string, page: number, force: boolean): Promise<SourcePage> {
    let lastError: Error | undefined = undefined;
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        return await SourceManager.instance.catalog(tabId, page, force);
      } catch (error) {
        lastError = error as Error;
        if (attempt === 0) {
          await new Promise<void>((resolve: () => void) => {
            setTimeout(() => {
              resolve();
            }, 250);
          });
        }
      }
    }
    throw lastError ?? new Error('加载失败');
  }

  /** 后台串行补齐到目标条数，失败静默停止，下次加载会再次尝试。 */
  private fillBuffer(): void {
    if (this.prefetching || !this.hasMore) {
      return;
    }
    const tabId: string = this.selectedTab;
    const token: number = this.requestToken;
    this.prefetching = true;
    this.runFillBuffer(tabId, token);
  }

  private async runFillBuffer(tabId: string, token: number): Promise<void> {
    try {
      const target: number = this.isWide ? BUFFER_WIDE : BUFFER_PHONE;
      for (let attempt = 0; attempt < 6; attempt++) {
        if (token !== this.requestToken || tabId !== this.selectedTab || !this.hasMore) {
          return;
        }
        if (this.items.length >= target) {
          return;
        }
        const page: SourcePage = await this.fetchPage(tabId, this.page, false);
        if (token !== this.requestToken || tabId !== this.selectedTab) {
          return;
        }
        this.page = this.page + 1;
        this.hasMore = page.hasMore;
        this.items = this.mergeUnique(this.items, page.items);
        this.remember(tabId);
        if (!page.hasMore || page.items.length === 0) {
          return;
        }
      }
    } catch (error) {
      // 预加载失败保留当前内容，用户下拉或继续滚动时会再次补拉。
    } finally {
      this.prefetching = false;
      if (tabId !== this.selectedTab && !this.revalidating) {
        // 预加载途中切换了榜单，旧任务让位后为新榜单补缓冲。
        setTimeout(() => {
          if (!this.loading && !this.loadingMore) {
            this.fillBuffer();
          }
        }, 0);
      }
    }
  }

  private loadMore(): void {
    if (this.prefetching || this.loading || this.refreshing || !this.hasMore) {
      return;
    }
    this.loadItems(false, false);
  }

  /** 距离底部不足约两屏时提前拉下一页，快速滚动也不用等网络。 */
  private maybePrefetch(yOffset: number): void {
    if (!this.hasMore || this.loading || this.loadingMore || this.prefetching) {
      return;
    }
    if (this.contentHeight <= 0 || this.viewportHeight <= 0) {
      return;
    }
    const remaining: number = this.contentHeight - this.viewportHeight - Math.max(0, yOffset);
    if (remaining < 2000) {
      this.loadMore();
    }
  }

  private selectTab(id: string): void {
    if (this.selectedTab === id) {
      return;
    }
    this.remember(this.selectedTab);
    this.selectedTab = id;
    const cached: TabState | undefined = this.tabStates.get(id);
    if (cached !== undefined && cached.items.length > 0) {
      // 先直接渲染缓存内容，不出现空列表和转圈。
      this.items = cached.items;
      this.hasMore = cached.hasMore;
      this.page = cached.page;
      this.loading = false;
      this.loadingMore = false;
      this.errorText = '';
      this.refreshHeroCover();
      this.refreshResumeHint();
      if (Date.now() - cached.at > TAB_CACHE_TTL) {
        this.revalidateTab(id);
      } else {
        this.fillBuffer();
      }
      return;
    }
    this.loadItems(true, false);
  }

  /** 缓存过期后静默重取首屏并继续补缓冲，失败时保留缓存内容。 */
  private async revalidateTab(tabId: string): Promise<void> {
    const token: number = ++this.requestToken;
    this.revalidating = true;
    try {
      const page: SourcePage = await this.fetchPage(tabId, 1, false);
      if (token !== this.requestToken || tabId !== this.selectedTab || page.items.length === 0) {
        return;
      }
      this.items = this.dedupe(page.items);
      this.hasMore = page.hasMore;
      this.page = 2;
      this.loading = false;
      this.remember(tabId);
      this.refreshHeroCover();
      this.refreshResumeHint();
    } catch (error) {
      // 后台刷新失败：继续展示已有缓存。
    } finally {
      this.revalidating = false;
      if (token === this.requestToken && tabId === this.selectedTab) {
        this.fillBuffer();
      }
    }
  }

  private remember(tabId: string): void {
    if (this.items.length === 0) {
      return;
    }
    const state: TabState = new TabState();
    state.items = this.items;
    state.hasMore = this.hasMore;
    state.page = this.page;
    state.at = Date.now();
    this.tabStates.set(tabId, state);
  }

  private dedupe(items: Drama[]): Drama[] {
    return this.mergeUnique([], items);
  }

  private mergeUnique(base: Drama[], incoming: Drama[]): Drama[] {
    const seen: Set<string> = new Set<string>();
    const result: Drama[] = [];
    for (const item of base) {
      if (seen.has(item.id)) {
        continue;
      }
      seen.add(item.id);
      result.push(item);
    }
    for (const item of incoming) {
      if (seen.has(item.id)) {
        continue;
      }
      seen.add(item.id);
      result.push(item);
    }
    return result;
  }

  private cardWidth(): string {
    // 手机 3 列、宽屏 6 列；宽度与列间距相加正好铺满行宽。
    return this.isWide ? '15.5%' : '31%';
  }

  private cardGap(): string {
    return this.isWide ? '1.4%' : '3.5%';
  }

  private tabKind(id: string = this.selectedTab): string {
    const tab: CategoryTab | undefined = this.tabs.find((item: CategoryTab) => item.id === id);
    return tab === undefined ? '' : tab.kind;
  }

  private sectionTitle(): string {
    const label: string = this.tabLabel(this.selectedTab);
    const kind: string = this.tabKind();
    if (kind === 'recommend') {
      return '为你推荐';
    }
    if (kind === 'rank') {
      return label.length > 0 ? label : '榜单';
    }
    if (kind === 'all') {
      return '全部短剧';
    }
    if (kind === 'genre') {
      return '题材 · ' + label;
    }
    return label.length > 0 ? label : '为你推荐';
  }

  private tabLabel(id: string): string {
    const tab: CategoryTab | undefined = this.tabs.find((item: CategoryTab) => item.id === id);
    return tab === undefined ? '' : tab.label;
  }

  build() {
    Stack() {
      Column() {
        this.header()
      this.tabBar()
      Refresh({ refreshing: $$this.refreshing }) {
        Scroll() {
          Column() {
            if (this.heroDrama() !== undefined) {
              this.hero()
            }
            if (this.errorText.length > 0) {
              this.errorBanner()
            }
            SectionHeader({
              title: this.sectionTitle()
            })
            if (this.items.length === 0 && this.loading) {
              this.loadingBlock()
            }
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
              ForEach(this.items, (item: Drama, index: number) => {
                Column() {
                  PosterCard({
                    drama: item,
                    rank: this.tabKind() === 'rank' ? index + 1 : 0,
                    explore: true,
                    onOpen: (drama: Drama) => {
                      Nav.openDrama(drama.id);
                    }
                  })
                }
                .width(this.cardWidth())
                .margin({
                  right: (index + 1) % (this.isWide ? 6 : 3) === 0 ? 0 : this.cardGap(),
                  bottom: 16
                })
              }, (item: Drama) => item.id + this.selectedTab)
            }
            .width('100%')

            Text(this.footerText())
              .fontSize(11)
              .fontColor(Theme.colors().secondary)
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 8, bottom: 28 })
              .onClick(() => {
                this.loadMore();
              })
          }
          .width('100%')
          .padding({
            left: this.isWide ? 28 : 14,
            right: this.isWide ? 28 : 14,
            bottom: this.isWide ? 28 : this.barSpace
          })
          .onAreaChange((oldArea: Area, newArea: Area) => {
            this.contentHeight = Number(newArea.height);
          })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
        .edgeEffect(EdgeEffect.Spring)
        .onAreaChange((oldArea: Area, newArea: Area) => {
          this.viewportHeight = Number(newArea.height);
        })
        .onScroll((xOffset: number, yOffset: number) => {
          this.maybePrefetch(yOffset);
        })
        .onScrollEdge((side: Edge) => {
          if (side === Edge.Bottom) {
            this.loadMore();
          }
        })
        .accessibilityText('发现页 ' + this.store.revision)
      }
      .onRefreshing(() => {
        this.doRefresh();
      })
      .layoutWeight(1)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Theme.colors().bg)

      if (this.sourcePanel) {
        this.sourcePanelView()
      }
    }
    .width('100%')
    .height('100%')
  }

  private openSourcePanel(): void {
    this.sourceEntries = SourceManager.instance.entries()
      .filter((entry: SourceEntry) => entry.installed);
    this.sourcePanel = true;
    AppStorage.setOrCreate(AppStorageKeys.OVERLAY_OPEN, true);
  }

  private closeSourcePanel(): void {
    this.sourcePanel = false;
    AppStorage.setOrCreate(AppStorageKeys.OVERLAY_OPEN, false);
  }

  private switchSource(entry: SourceEntry): void {
    if (!entry.active) {
      SourceManager.instance.setActive(entry.id);
      this.sourceName = entry.name;
    }
    this.sourcePanel = false;
    AppStorage.setOrCreate(AppStorageKeys.OVERLAY_OPEN, false);
  }

  @Builder
  sourcePanelView() {
    Column() {
      // 上半屏保留主页内容，仅做轻微遮罩，点击关闭面板。
      Column()
        .width('100%')
        .layoutWeight(1)
        .backgroundColor('#33000000')
        .onClick(() => {
          this.closeSourcePanel();
        })

      Column({ space: 10 }) {
        Row() {
          Column({ space: 2 }) {
            Text('切换站源')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(Theme.colors().text)
            Text('已安装 ' + this.sourceEntries.length + ' 个站源')
              .fontSize(11)
              .fontColor(Theme.colors().secondary)
          }
          .alignItems(HorizontalAlign.Start)
          Blank()
          Text('关闭')
            .fontSize(12)
            .fontColor(Theme.colors().secondary)
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .onClick(() => {
              this.closeSourcePanel();
            })
        }
        .width('100%')

        Scroll() {
          Column({ space: 8 }) {
            ForEach(this.sourceEntries, (entry: SourceEntry) => {
              Row({ space: 10 }) {
                Column({ space: 2 }) {
                  Row({ space: 6 }) {
                    Text(entry.name)
                      .fontSize(14)
                      .fontWeight(entry.active ? FontWeight.Bold : FontWeight.Normal)
                      .fontColor(entry.active ? Theme.colors().primary : Theme.colors().text)
                    Text('v' + entry.version)
                      .fontSize(9)
                      .fontColor(Theme.colors().secondary)
                  }
                  if (entry.description.length > 0) {
                    Text(entry.description)
                      .fontSize(10)
                      .fontColor(Theme.colors().secondary)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                if (entry.active) {
                  Text('使用中')
                    .fontSize(10)
                    .fontColor(Theme.colors().onPrimary)
                    .backgroundColor(Theme.colors().primary)
                    .borderRadius(999)
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                }
              }
              .width('100%')
              .padding({ left: 12, right: 12, top: 10, bottom: 10 })
              .backgroundColor(entry.active ? Theme.colors().primarySoft : Theme.colors().elevated)
              .borderRadius(12)
              .onClick(() => {
                this.switchSource(entry);
              })
            }, (entry: SourceEntry) => entry.id + ':' + entry.version + ':' + (entry.active ? '1' : '0'))
          }
          .width('100%')
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
        .edgeEffect(EdgeEffect.Spring)

        Text('管理站源')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.colors().primary)
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 10, bottom: 6 })
          .onClick(() => {
            this.sourcePanel = false;
            AppStorage.setOrCreate(AppStorageKeys.OVERLAY_OPEN, false);
            Nav.go('sources');
          })
      }
      .width('100%')
      .height('50%')
      .padding({
        left: this.isWide ? 28 : 14,
        right: this.isWide ? 28 : 14,
        top: 14,
        bottom: 18
      })
      .backgroundColor(Material.blurSupported() ? Theme.colors().glass : Theme.colors().card)
      .backgroundBlurStyle(BlurStyle.COMPONENT_REGULAR)
      .border({ width: 1, color: Theme.colors().glassBorder })
      .borderRadius({ topLeft: 20, topRight: 20 })
    }
    .width('100%')
    .height('100%')
  }

  private footerText(): string {
    if (this.loading) {
      return '正在加载…';
    }
    if (this.errorText.length > 0) {
      return '加载失败，点击重试';
    }
    if (this.hasMore) {
      return '上拉加载更多';
    }
    return '已经到底啦 · 共 ' + this.items.length + ' 部';
  }

  @Builder
  loadingBlock() {
    Column({ space: 10 }) {
      LoadingProgress()
        .width(32)
        .height(32)
        .color(Theme.colors().primary)
      Text('正在从 ' + this.sourceName + ' 获取内容…')
        .fontSize(12)
        .fontColor(Theme.colors().secondary)
    }
    .width('100%')
    .padding({ top: 48, bottom: 48 })
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  errorBanner() {
    Row({ space: 8 }) {
      Text(this.errorText)
        .fontSize(12)
        .fontColor('#FF7B72')
        .layoutWeight(1)
        .maxLines(2)
      if (this.errorText.indexOf('安装站源') >= 0) {
        Text('去安装')
          .fontSize(12)
          .fontColor(Theme.colors().primary)
          .onClick(() => {
            Nav.go('sources');
          })
      } else {
        Text('重试')
          .fontSize(12)
          .fontColor(Theme.colors().primary)
          .onClick(() => {
            this.loadItems(true, true);
          })
      }
    }
    .width('100%')
    .padding(12)
    .backgroundColor(Theme.colors().elevated)
    .borderRadius(12)
    .margin({ bottom: 12 })
  }

  @Builder
  header() {
    Column() {
      Row({ space: 10 }) {
        Column({ space: 1 }) {
          Text('鸿果短剧')
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(Theme.colors().text)
          Row({ space: 4 }) {
            Text(this.sourceName)
              .fontSize(11)
              .fontColor(Theme.colors().primary)
            Text('▾')
              .fontSize(10)
              .fontColor(Theme.colors().primary)
          }
          .onClick(() => {
            this.openSourcePanel();
          })
        }
        .alignItems(HorizontalAlign.Start)

        Blank()

        if (this.store.data.settings.blurCoversButton) {
          Text(this.coverBlurOn ? '◉' : '◎')
            .fontSize(16)
            .fontColor(this.coverBlurOn ? Theme.colors().primary : Theme.colors().secondary)
            .width(34)
            .height(34)
            .textAlign(TextAlign.Center)
            .backgroundColor(Theme.colors().elevated)
            .borderRadius(17)
            .accessibilityText('切换封面模糊')
            .onClick(() => {
              AppStorage.setOrCreate(AppStorageKeys.COVER_BLUR_MANUAL, true);
              AppStorage.setOrCreate(AppStorageKeys.COVER_BLUR_ON, !this.coverBlurOn);
            })
        }

        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass'))
            .fontSize(20)
            .fontColor([Theme.colors().text])
        }
        .width(34)
        .height(34)
        .borderRadius(17)
        .backgroundColor(Theme.colors().elevated)
        .accessibilityText('搜索')
        .onClick(() => {
          Nav.go('search');
        })
      }
      .width('100%')
      .padding({ left: this.isWide ? 28 : 14, right: this.isWide ? 28 : 14, top: 10, bottom: 8 })
    }
    .width('100%')
    .backgroundColor(Theme.colors().bg)
  }

  @Builder
  tabBar() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.tabs, (tab: CategoryTab) => {
          PillChip({
            label: tab.label,
            selected: this.selectedTab === tab.id,
            onTap: () => {
              this.selectTab(tab.id);
            }
          })
        }, (tab: CategoryTab) => tab.id + (this.selectedTab === tab.id ? ':on' : ':off'))
      }
      .padding({ left: this.isWide ? 28 : 14, right: this.isWide ? 28 : 14, top: 4, bottom: 8 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .align(Alignment.Start)
    .width('100%')
  }

  @Builder
  hero() {
    Stack({ alignContent: Alignment.BottomStart }) {
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 120,
          colors: [[Theme.posterGradient(this.heroDrama()!.colors)[0], 0.0],
            [Theme.posterGradient(this.heroDrama()!.colors)[1], 1.0]]
        })
      if (this.heroCover !== undefined) {
        Image(this.heroCover)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .blur(shouldBlurCover(this.heroDrama()!, true) ? 22 : 0)
      }
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 0,
          colors: [['#DD000000', 0.35], ['#00000000', 1.0]]
        })
      // 透明点击层：封面与空白区域整卡续播；按钮在其上层，各自响应。
      Column()
        .width('100%')
        .height('100%')
        .onClick(() => {
          this.playHero();
        })
      Column({ space: 7 }) {
        // 文字区整体可点续播；按钮在其外层，避免点击冒泡冲突。
        Column({ space: 7 }) {
          Text(this.resumeHint)
            .fontSize(11)
            .fontColor(Theme.colors().onPrimary)
            .backgroundColor(Theme.colors().primary)
            .borderRadius(999)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          Text(this.heroDrama()!.title)
            .fontSize(28)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Text(this.heroDrama()!.subtitle)
            .fontSize(12)
            .fontColor('#CCFFFFFF')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .onClick(() => {
          this.playHero();
        })
        Row({ space: 8 }) {
          Text('播放')
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor('#1B1D22')
            .backgroundColor('#FFFFFF')
            .borderRadius(999)
            .padding({ left: 24, right: 24, top: 12, bottom: 12 })
            .onClick(() => {
              this.playHero();
            })
          Text('详情')
            .fontSize(14)
            .fontColor('#FFFFFF')
            .border({ width: 1, color: '#66FFFFFF' })
            .borderRadius(999)
            .padding({ left: 18, right: 18, top: 11, bottom: 11 })
            .onClick(() => {
              Nav.openDrama(this.heroDrama()!.id);
            })
        }
        .margin({ top: 4 })
      }
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 18, right: 18, top: 0, bottom: 18 })
      .width('100%')
    }
    .width('100%')
    .height(this.isWide ? 250 : 200)
    .borderRadius(20)
    .clip(true)
    .margin({ bottom: 4 })
    .accessibilityText('推荐 ' + this.heroDrama()!.title)
  }

  private resumeText(): string {
    const drama: Drama | undefined = this.heroDrama();
    if (drama === undefined) {
      return '今日推荐';
    }
    const entry: WatchEntry | undefined = this.store.resumeFor(drama.id);
    if (entry !== undefined) {
      return '继续观看 · 第 ' + entry.episode + ' 集';
    }
    const latest: WatchEntry | undefined = this.store.latestHistory();
    if (latest !== undefined && this.tabKind() === 'recommend') {
      return '最近观看 · ' + this.store.dramaTitle(latest.dramaId);
    }
    return '今日推荐';
  }

  private heroDrama(): Drama | undefined {
    const latest: WatchEntry | undefined = this.store.latestHistory();
    if (latest !== undefined) {
      const drama: Drama | undefined = this.store.drama(latest.dramaId);
      if (drama !== undefined) {
        return drama;
      }
    }
    return this.items.length > 0 ? this.items[0] : undefined;
  }

  private refreshHeroCover(): void {
    const drama: Drama | undefined = this.heroDrama();
    if (drama === undefined || drama.cover.length === 0) {
      this.heroCover = undefined;
      return;
    }
    CoverStore.instance.load(drama.cover, SourceManager.instance.coverReferer(drama))
      .then((pixelMap: image.PixelMap | undefined) => {
        this.heroCover = pixelMap;
      });
  }

  private playHero(): void {
    const drama: Drama | undefined = this.heroDrama();
    if (drama === undefined) {
      return;
    }
    const resume: WatchEntry | undefined = this.store.resumeFor(drama.id);
    const episode: number = resume === undefined ? 1 : resume.episode;
    PlayerManager.instance.open(drama.id, episode);
  }

  private doRefresh(): void {
    this.refreshNow();
  }

  /**
   * 下拉刷新：先拿新数据，成功后再整体替换，失败保留当前内容。
   * 不能依赖 this.refreshing 作为“是否已有请求”的守卫，因为 Refresh 组件
   * 会先把绑定值置为 true 再回调 onRefreshing，那样会直接跳过刷新。
   */
  private async refreshNow(): Promise<void> {
    const seq: number = ++this.refreshSeq;
    this.refreshing = true;
    const token: number = ++this.requestToken;
    // 兜底：无论底层请求多久，20 秒内一定收起刷新指示器，避免卡死。
    setTimeout(() => {
      if (seq === this.refreshSeq) {
        this.refreshing = false;
      }
    }, 20000);
    try {
      await SourceManager.instance.init();
      const tabId: string = this.selectedTab;
      const page: SourcePage = await this.fetchPage(tabId, 1, true);
      if (seq !== this.refreshSeq || token !== this.requestToken) {
        return;
      }
      if (page.items.length === 0) {
        this.errorText = '没有获取到新内容，请稍后重试';
        toast('刷新失败，请稍后重试');
        return;
      }
      this.items = this.dedupe(page.items);
      this.hasMore = page.hasMore;
      this.page = 2;
      this.errorText = '';
      this.loading = false;
      this.remember(tabId);
      this.refreshHeroCover();
      this.refreshResumeHint();
      this.persistCache();
      this.fillBuffer();
      toast('已刷新');
    } catch (error) {
      if (seq === this.refreshSeq) {
        this.errorText = (error as Error).message;
        toast('刷新失败：' + (error as Error).message);
      }
    } finally {
      if (seq === this.refreshSeq) {
        this.refreshing = false;
      }
    }
  }
}
