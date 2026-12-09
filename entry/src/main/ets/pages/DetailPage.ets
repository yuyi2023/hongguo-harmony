import { image } from '@kit.ImageKit';
import { Drama, DramaDetail, Episode, WatchEntry } from '../model/Models';
import { Theme } from '../model/Theme';
import { AppStorageKeys, AppStore, Nav } from '../store/AppStore';
import { PlayerManager } from '../player/PlayerManager';
import { PillChip, SectionHeader, shouldBlurCover, toast } from '../components/Common';
import { CoverStore } from '../source/CoverStore';
import { SourceManager } from '../source/SourceManager';
import { DownloadManager, DownloadTask } from '../download/DownloadManager';

@Component
export struct DetailPage {
  @Consume('store') store: AppStore;
  @StorageLink(AppStorageKeys.DETAIL_ID) detailId: string = '';
  @StorageLink(AppStorageKeys.IS_WIDE) isWide: boolean = false;
  @StorageLink(AppStorageKeys.DATA_REVISION) @Watch('onDataChanged') dataRevision: number = 0;
  @StorageLink(AppStorageKeys.DOWNLOAD_REVISION) downloadRevision: number = 0;
  @StorageLink(AppStorageKeys.COVER_BLUR_ON) coverBlurOn: boolean = false;
  @State expanded: boolean = false;
  @State groupIndex: number = 0;
  @State selecting: boolean = false;
  @State selectedEpisodes: number[] = [];
  @State followed: boolean = false;
  @State data: DramaDetail | undefined = undefined;
  @State loading: boolean = true;
  @State errorText: string = '';
  @State cover: image.PixelMap | undefined = undefined;

  private groupSize: number = 30;
  private lastResumeEpisode: number = -1;
  /** 选集网格宽度/位置（vp），用于滑动多选时把手指坐标映射到具体集。 */
  private gridWidthVp: number = 0;
  private gridGlobalX: number = 0;
  private gridGlobalY: number = 0;
  /** 上一次滑动经过的格子，避免同一格反复切换。 */
  private brushLastIndex: number = -1;
  /** 滑动手势结束后短暂屏蔽格子点击，避免抬手那一下把勾选又取消。 */
  private suppressCellClickUntil: number = 0;
  private brushMoved: boolean = false;
  private brushApplied: boolean = false;
  private brushAnchorX: number = 0;
  private brushAnchorY: number = 0;

  aboutToAppear(): void {
    this.syncState(true);
    this.load();
  }

  /** 播放进度变化时同步高亮集与所在分组，返回详情页也能定位到当前集。 */
  onDataChanged(): void {
    this.syncState(false);
  }

  private async load(): Promise<void> {
    this.loading = true;
    this.errorText = '';
    try {
      const detail: DramaDetail = await SourceManager.instance.detail(this.detailId);
      this.data = detail;
      this.loading = false;
      this.syncState(false);
      this.loadCover(detail.drama);
    } catch (error) {
      this.loading = false;
      this.errorText = (error as Error).message;
    }
  }

  private async loadCover(drama: Drama): Promise<void> {
    if (drama.cover.length === 0) {
      return;
    }
    this.cover = await CoverStore.instance.load(drama.cover,
      SourceManager.instance.coverReferer(drama));
  }

  private syncState(forceGroup: boolean): void {
    this.followed = this.store.isFollowed(this.detailId);
    const resume: WatchEntry | undefined = this.store.resumeFor(this.detailId);
    const episode: number = resume === undefined ? 0 : resume.episode;
    if (episode > 0 && (forceGroup || episode !== this.lastResumeEpisode)) {
      this.groupIndex = Math.floor((episode - 1) / this.groupSize);
    }
    this.lastResumeEpisode = episode;
  }

  private detail(): DramaDetail | undefined {
    return this.data;
  }

  private groups(): number[][] {
    const detail: DramaDetail | undefined = this.detail();
    if (detail === undefined) {
      return [];
    }
    const result: number[][] = [];
    for (let start = 0; start < detail.episodes.length; start += this.groupSize) {
      const group: number[] = [];
      for (let index = start; index < Math.min(start + this.groupSize, detail.episodes.length); index++) {
        group.push(detail.episodes[index].number);
      }
      result.push(group);
    }
    return result;
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.detail() !== undefined) {
        Scroll() {
          Column() {
            this.coverHeader()
            this.infoSection()
            this.actionRow()
            if (this.selecting) {
              this.downloadBar()
            }
            this.episodeSection()
          }
          .width('100%')
          .padding({ bottom: 40 })
        }
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
        .edgeEffect(EdgeEffect.Spring)
        .enableScrollInteraction(!this.selecting)
        .width('100%')
        .height('100%')
      } else {
        Column({ space: 12 }) {
          if (this.loading) {
            LoadingProgress()
              .width(34)
              .height(34)
              .color(Theme.colors().primary)
            Text('正在加载剧集详情…')
              .fontSize(12)
              .fontColor(Theme.colors().secondary)
          } else {
            Text(this.errorText.length > 0 ? this.errorText : '剧集不存在')
              .fontSize(13)
              .fontColor(Theme.colors().secondary)
              .textAlign(TextAlign.Center)
              .padding({ left: 32, right: 32 })
            Text('重试')
              .fontSize(13)
              .fontColor(Theme.colors().primary)
              .onClick(() => {
                this.load();
              })
          }
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      }

      Row() {
        Text('‹')
          .fontSize(26)
          .fontColor('#FFFFFF')
          .width(38)
          .height(38)
          .textAlign(TextAlign.Center)
          .backgroundColor('#66000000')
          .borderRadius(19)
          .onClick(() => {
            Nav.back();
          })
        Blank()
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 10 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.colors().bg)
    .accessibilityText('详情页 ' + this.store.revision)
  }

  @Builder
  coverHeader() {
    Stack({ alignContent: Alignment.BottomStart }) {
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 160,
          colors: [[Theme.posterGradient(this.detail()!.drama.colors)[0], 0.0],
            [Theme.posterGradient(this.detail()!.drama.colors)[1], 1.0]]
        })
      if (this.cover !== undefined) {
        Image(this.cover)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .blur(shouldBlurCover(this.detail()!.drama, false) ? 24 : 0)
      }
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 0,
          colors: [['#55000000', 0.0], [Theme.colors().bg, 1.0]]
        })
      // 顶部压暗，保证状态栏与返回键在明亮海报上仍可读。
      Column() {
        Column()
          .width('100%')
          .height(130)
          .linearGradient({
            angle: 180,
            colors: [['#7A000000', 0.0], ['#00000000', 1.0]]
          })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Start)
      .hitTestBehavior(HitTestMode.None)
      Row({ space: 16 }) {
        Column() {
          Stack({ alignContent: Alignment.Center }) {
            Column()
              .width('100%')
              .height('100%')
              .linearGradient({
                angle: 145,
                colors: [[Theme.posterGradient(this.detail()!.drama.colors)[0], 0.0],
                  [Theme.posterGradient(this.detail()!.drama.colors)[1], 1.0]]
              })
            if (this.cover !== undefined) {
              Image(this.cover)
                .width('100%')
                .height('100%')
                .objectFit(ImageFit.Cover)
                .blur(shouldBlurCover(this.detail()!.drama, false) ? 24 : 0)
            } else {
              Text(this.detail()!.drama.title.substring(0, 1))
                .fontSize(64)
                .fontWeight(FontWeight.Bold)
                .fontColor('#33FFFFFF')
            }
          }
          .width(112)
          .height(160)
          .borderRadius(12)
          .clip(true)
          .shadow({ radius: 18, color: '#66000000', offsetY: 8 })
        }

        Column({ space: 8 }) {
          Text(this.detail()!.drama.title)
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.detail()!.drama.subtitle)
            .fontSize(12)
            .fontColor('#CCFFFFFF')
            .maxLines(2)
          Row({ space: 6 }) {
            Text(this.detail()!.drama.category)
              .fontSize(10)
              .fontColor('#FFFFFF')
              .backgroundColor('#33FFFFFF')
              .borderRadius(999)
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            Text(this.detail()!.drama.releaseLabel())
              .fontSize(10)
              .fontColor('#FFFFFF')
              .backgroundColor('#33FFFFFF')
              .borderRadius(999)
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            Text(this.detail()!.drama.score)
              .fontSize(11)
              .fontWeight(FontWeight.Bold)
              .fontColor('#F5C451')
          }
          Text('共 ' + this.detail()!.drama.episodes + ' 集 · ' + this.detail()!.drama.views + '播放')
            .fontSize(11)
            .fontColor('#B3FFFFFF')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .padding({ left: 18, right: 18, bottom: 16 })
      .alignItems(VerticalAlign.Bottom)
      .width('100%')
    }
    .width('100%')
    .height(this.isWide ? 330 : 280)
    .clip(true)
  }

  @Builder
  infoSection() {
    Column({ space: 10 }) {
      if (this.detail()!.drama.tags.length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.detail()!.drama.tags, (tag: string) => {
            Text('#' + tag)
              .fontSize(11)
              .fontColor(Theme.colors().secondary)
              .margin({ right: 10, bottom: 4 })
          }, (tag: string) => tag)
        }
        .width('100%')
      }
      Text(this.detail()!.drama.description)
        .fontSize(13)
        .lineHeight(21)
        .fontColor(Theme.colors().secondary)
        .maxLines(this.expanded ? 30 : 3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .onClick(() => {
          this.expanded = !this.expanded;
        })
      if (this.detail()!.drama.description.length > 40) {
        Text(this.expanded ? '收起' : '展开')
          .fontSize(12)
          .fontColor(Theme.colors().primary)
          .onClick(() => {
            this.expanded = !this.expanded;
          })
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding({ left: this.isWide ? 28 : 16, right: this.isWide ? 28 : 16 })
  }

  @Builder
  actionRow() {
    Row({ space: 10 }) {
      Row({ space: 7 }) {
        Text(this.resumeLabel())
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().onPrimary)
      }
      .layoutWeight(1)
      .height(46)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(Theme.colors().primary)
      .borderRadius(12)
      .onClick(() => {
        this.play(this.resumeEpisode());
      })

      Text(this.followed ? '已追剧' : '追剧')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.followed ? Theme.colors().primary : Theme.colors().text)
        .height(44)
        .padding({ left: 20, right: 20 })
        .borderRadius(12)
        .backgroundColor(this.followed ? Theme.colors().primarySoft : Theme.colors().elevated)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.store.toggleFollow(this.detail()!.drama);
          this.followed = this.store.isFollowed(this.detailId);
        })

      Text(this.selecting ? '取消' : '下载')
        .fontSize(13)
        .fontColor(this.selecting ? Theme.colors().primary : Theme.colors().secondary)
        .height(44)
        .padding({ left: 18, right: 18 })
        .borderRadius(12)
        .backgroundColor(this.selecting ? Theme.colors().primarySoft : Theme.colors().elevated)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.selecting = !this.selecting;
          this.selectedEpisodes = [];
        })
    }
    .width('100%')
    .padding({ left: this.isWide ? 28 : 16, right: this.isWide ? 28 : 16, top: 16, bottom: 4 })
  }

  private resumeEpisode(): number {
    const resume: WatchEntry | undefined = this.store.resumeFor(this.detailId);
    return resume === undefined ? 1 : resume.episode;
  }

  private resumeLabel(): string {
    const resume: WatchEntry | undefined = this.store.resumeFor(this.detailId);
    return resume === undefined ? '立即播放' : '继续观看 第 ' + resume.episode + ' 集';
  }

  private allEpisodeNumbers(): number[] {
    const detail: DramaDetail | undefined = this.detail();
    if (detail === undefined) {
      return [];
    }
    const includeVip: boolean = this.store.data.settings.downloadIncludeVip;
    return detail.episodes.slice(0, 200)
      .filter((episode: Episode) => includeVip || !episode.vip)
      .map((episode: Episode) => episode.number);
  }

  private toggleSelectAll(): void {
    const all: number[] = this.allEpisodeNumbers();
    this.selectedEpisodes = this.selectedEpisodes.length >= all.length ? [] : all;
  }

  private toggleEpisode(numberValue: number): void {
    const index: number = this.selectedEpisodes.indexOf(numberValue);
    if (index < 0 && !this.store.data.settings.downloadIncludeVip) {
      const detail: DramaDetail | undefined = this.detail();
      const episode: Episode | undefined = detail === undefined ? undefined :
        detail.episodes.find((item: Episode) => item.number === numberValue);
      if (episode !== undefined && episode.vip) {
        toast('VIP 集未包含在当前下载设置');
        return;
      }
    }
    this.selectedEpisodes = index >= 0 ?
      this.selectedEpisodes.filter((item: number) => item !== numberValue) :
      this.selectedEpisodes.concat([numberValue]);
  }

  /** 把选集网格内坐标换算成集号；落在间隙或越界时返回 -1。 */
  private episodeAt(localX: number, localY: number): number {
    const group: number[] = this.currentGroup();
    if (this.gridWidthVp <= 0 || group.length === 0 || localX < 0 || localY < 0) {
      return -1;
    }
    const cellPct: number = this.isWide ? 9 : 17.5;
    const gapPct: number = 1.5;
    const cellW: number = this.gridWidthVp * cellPct / 100;
    const gapW: number = this.gridWidthVp * gapPct / 100;
    const step: number = cellW + gapW;
    if (step <= 0) {
      return -1;
    }
    const perRow: number = Math.max(1, Math.floor((this.gridWidthVp + gapW) / step));
    const col: number = Math.floor(localX / step);
    const row: number = Math.floor(localY / 54);
    if (col < 0 || col >= perRow) {
      return -1;
    }
    const index: number = row * perRow + col;
    return index >= 0 && index < group.length ? group[index] : -1;
  }

  /** 手指划过某格时切换该集，滑回已经过的格子会再次切换（取消勾选）。 */
  private brushAt(localX: number, localY: number): void {
    if (!this.selecting) {
      return;
    }
    const episode: number = this.episodeAt(localX, localY);
    if (episode < 1) {
      return;
    }
    const index: number = this.currentGroup().indexOf(episode);
    if (index === this.brushLastIndex) {
      return;
    }
    this.brushLastIndex = index;
    this.toggleEpisode(episode);
  }

  /** 滑动多选：触摸按下/移动时按窗口坐标换算到选集网格。 */
  private onCellTouch(event: TouchEvent): void {
    if (!this.selecting) {
      return;
    }
    if (event.type === TouchType.Down) {
      // 按下只记录起点，不立刻切换，避免单击时 onTouch 与 onClick 各切一次相互抵消。
      this.brushMoved = false;
      this.brushApplied = false;
      this.brushLastIndex = -1;
      if (event.touches.length > 0) {
        this.brushAnchorX = event.touches[0].windowX;
        this.brushAnchorY = event.touches[0].windowY;
      }
    } else if (event.type === TouchType.Move) {
      this.brushMoved = true;
      if (!this.brushApplied) {
        this.brushApplied = true;
        this.brushAt(this.brushAnchorX - this.gridGlobalX, this.brushAnchorY - this.gridGlobalY);
      }
      this.brushWindow(event);
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.brushLastIndex = -1;
      if (this.brushMoved) {
        this.suppressCellClickUntil = Date.now() + 250;
      }
      this.brushMoved = false;
      this.brushApplied = false;
    }
  }

  private brushWindow(event: TouchEvent): void {
    if (event.touches.length === 0) {
      return;
    }
    const touch: TouchObject = event.touches[0];
    this.brushAt(touch.windowX - this.gridGlobalX, touch.windowY - this.gridGlobalY);
  }

  private downloadSelected(): void {
    const detail: DramaDetail | undefined = this.detail();
    if (detail === undefined) {
      return;
    }
    const includeVip: boolean = this.store.data.settings.downloadIncludeVip;
    const numbers: number[] = this.selectedEpisodes.filter((numberValue: number) => {
      if (includeVip) {
        return true;
      }
      const episode: Episode | undefined =
        detail.episodes.find((item: Episode) => item.number === numberValue);
      return episode === undefined || !episode.vip;
    });
    if (numbers.length === 0) {
      toast('所选为 VIP 集，已按下载设置跳过');
      return;
    }
    toast(DownloadManager.instance.enqueueEpisodes(detail.drama.id, detail.drama.title,
      detail.drama.cover, '', detail.episodes, numbers, detail.drama.sourceId));
    this.selecting = false;
    this.selectedEpisodes = [];
  }

  private downloadMark(numberValue: number): string {
    const task: DownloadTask | undefined = DownloadManager.instance.find(this.detailId, numberValue);
    if (task === undefined) {
      return '';
    }
    if (task.status === 'done') {
      return '已下';
    }
    if (task.status === 'downloading') {
      return '下载中';
    }
    if (task.status === 'queued' || task.status === 'paused') {
      return '队列';
    }
    return '';
  }

  @Builder
  downloadBar() {
    Row({ space: 8 }) {
      Text('已选 ' + this.selectedEpisodes.length + ' 集')
        .fontSize(12)
        .fontColor(Theme.colors().text)
      Blank()
      Text(this.selectedEpisodes.length >= this.allEpisodeNumbers().length ? '取消全选' : '全选')
        .fontSize(12)
        .fontColor(Theme.colors().primary)
        .padding({ left: 12, right: 12, top: 7, bottom: 7 })
        .backgroundColor(Theme.colors().elevated)
        .borderRadius(999)
        .onClick(() => {
          this.toggleSelectAll();
        })
      Text('下载所选')
        .fontSize(12)
        .fontColor(Theme.colors().onPrimary)
        .padding({ left: 14, right: 14, top: 7, bottom: 7 })
        .backgroundColor(Theme.colors().primary)
        .borderRadius(999)
        .onClick(() => {
          this.downloadSelected();
        })
    }
    .width('100%')
    .padding({ left: this.isWide ? 28 : 16, right: this.isWide ? 28 : 16, top: 8 })
  }

  @Builder
  episodeSection() {
    Column() {
      SectionHeader({ title: '选集', action: '共 ' + this.detail()!.episodes.length + ' 集' })
      if (this.groups().length > 1) {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.groups(), (group: number[], index: number) => {
              PillChip({
                label: group[0] + ' - ' + group[group.length - 1],
                selected: this.groupIndex === index,
                onTap: () => {
                  this.groupIndex = index;
                }
              })
            }, (group: number[], index: number) => 'g' + index)
          }
          .padding({ bottom: 12 })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .align(Alignment.Start)
        .width('100%')
      }
      if (this.selecting) {
        // 下载选中模式：手指划过哪几集就勾选哪几集，滑回去再经过会取消勾选。
        Flex({ wrap: FlexWrap.Wrap }) {
          this.episodeCells()
        }
        .width('100%')
        .onAreaChange((oldArea: Area, newArea: Area) => {
          const width: number = Number(newArea.width);
          if (width > 0) {
            this.gridWidthVp = width;
          }
          this.gridGlobalX = Number(newArea.globalPosition.x);
          this.gridGlobalY = Number(newArea.globalPosition.y);
        })
        .onTouch((event: TouchEvent) => {
          this.onCellTouch(event);
        })
      } else {
        Flex({ wrap: FlexWrap.Wrap }) {
          this.episodeCells()
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding({ left: this.isWide ? 28 : 16, right: this.isWide ? 28 : 16 })
  }

  @Builder
  episodeCells() {
    ForEach(this.currentGroup(), (numberValue: number) => {
      this.episodeCell(numberValue)
    }, (numberValue: number) => 'ep' + numberValue +
      (this.isSelected(numberValue) ? ':on' : ''))
  }

  private currentGroup(): number[] {
    const groups: number[][] = this.groups();
    if (groups.length === 0) {
      return [];
    }
    const index: number = Math.min(this.groupIndex, groups.length - 1);
    return groups[index];
  }

  @Builder
  episodeCell(numberValue: number) {
    Column({ space: 2 }) {
      Text(numberValue.toString())
        .fontSize(14)
        .fontWeight(this.isCurrent(numberValue) ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.isSelected(numberValue) ? Theme.colors().primary :
          (this.isCurrent(numberValue) ? Theme.colors().onPrimary :
            (this.isWatched(numberValue) ? Theme.colors().secondary : Theme.colors().text)))
      if (this.downloadMark(numberValue).length > 0) {
        Text(this.downloadMark(numberValue))
          .fontSize(7)
          .fontColor(Theme.colors().primary)
      } else if (this.isVip(numberValue)) {
        Text('VIP')
          .fontSize(7)
          .fontColor('#8A6200')
      }
    }
    .width(this.isWide ? '9%' : '17.5%')
    .height(46)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.isSelected(numberValue) ? Theme.colors().primarySoft :
      (this.isCurrent(numberValue) ? Theme.colors().primary : Theme.colors().elevated))
    .border({ width: this.isSelected(numberValue) ? 1.5 : 0, color: Theme.colors().primary })
    .borderRadius(9)
    .margin({ right: '1.5%', bottom: 8 })
    .onTouch((event: TouchEvent) => {
      this.onCellTouch(event);
    })
    .onClick(() => {
      if (this.selecting) {
        if (Date.now() < this.suppressCellClickUntil) {
          return;
        }
        this.toggleEpisode(numberValue);
      } else {
        this.play(numberValue);
      }
    })
  }

  private isSelected(numberValue: number): boolean {
    return this.selecting && this.selectedEpisodes.includes(numberValue);
  }

  private isCurrent(numberValue: number): boolean {
    const resume: WatchEntry | undefined = this.store.resumeFor(this.detailId);
    return resume !== undefined && resume.episode === numberValue;
  }

  private isWatched(numberValue: number): boolean {
    const resume: WatchEntry | undefined = this.store.resumeFor(this.detailId);
    return resume !== undefined && numberValue < resume.episode;
  }

  private isVip(numberValue: number): boolean {
    const detail: DramaDetail | undefined = this.detail();
    if (detail === undefined) {
      return false;
    }
    const episode: Episode | undefined =
      detail.episodes.find((item: Episode) => item.number === numberValue);
    return episode !== undefined && episode.vip;
  }

  private play(episode: number): void {
    PlayerManager.instance.open(this.detailId, episode);
  }
}
