import { image } from '@kit.ImageKit';
import { Drama, WatchEntry } from '../model/Models';
import { Theme } from '../model/Theme';
import { AppStorageKeys, AppStore, Nav } from '../store/AppStore';
import { PlayerManager } from '../player/PlayerManager';
import { DownloadManager, DownloadTask } from '../download/DownloadManager';
import { CoverStore } from '../source/CoverStore';
import { SourceManager } from '../source/SourceManager';
import { toast } from '../components/Common';

/** 已完成下载按作品聚合。 */
class DownloadWork {
  dramaId: string;
  title: string;
  cover: string;
  tasks: DownloadTask[];

  constructor(dramaId: string, title: string, cover: string, tasks: DownloadTask[]) {
    this.dramaId = dramaId;
    this.title = title;
    this.cover = cover;
    this.tasks = tasks;
  }

  episodes(): number[] {
    return this.tasks.map((task: DownloadTask) => task.episode)
      .sort((a: number, b: number) => a - b);
  }

  firstEpisode(): number {
    const rows: number[] = this.episodes();
    return rows.length > 0 ? rows[0] : 1;
  }
}

@Component
struct DownloadCover {
  @Prop url: string = '';
  @Prop referer: string = '';
  @State pixel: image.PixelMap | undefined = undefined;

  aboutToAppear(): void {
    if (this.url.length === 0) {
      return;
    }
    CoverStore.instance.load(this.url, this.referer).then((value: image.PixelMap | undefined) => {
      if (value !== undefined) {
        this.pixel = value;
      }
    });
  }

  build() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(Theme.colors().elevated)
      if (this.pixel !== undefined) {
        Image(this.pixel)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
      }
    }
    .width(62)
    .height(84)
    .borderRadius(10)
    .clip(true)
  }
}

@Component
export struct DownloadsPage {
  @Consume('store') store: AppStore;
  @StorageLink(AppStorageKeys.DOWNLOAD_REVISION) @Watch('onRevision') revision: number = 0;
  @State renderTick: number = 0;
  @State filter: number = 0; // 0 全部 1 下载中 2 已完成
  @State expanded: string[] = [];
  @State managing: boolean = false;
  @State selectedTasks: string[] = [];

  onRevision(): void {
    // @StorageLink 未必能触达 ForEach 内部组件，独立 state 强制整页刷新。
    this.renderTick = this.revision;
  }

  private activeTasks(): DownloadTask[] {
    return DownloadManager.instance.tasks.filter((task: DownloadTask) => task.status !== 'done');
  }

  private works(): DownloadWork[] {
    const grouped: Map<string, DownloadWork> = new Map<string, DownloadWork>();
    for (const task of DownloadManager.instance.tasks) {
      if (task.status !== 'done') {
        continue;
      }
      let work: DownloadWork | undefined = grouped.get(task.dramaId);
      if (work === undefined) {
        work = new DownloadWork(task.dramaId, task.dramaTitle, task.cover, []);
        grouped.set(task.dramaId, work);
      }
      if (work.cover.length === 0 && task.cover.length > 0) {
        work.cover = task.cover;
      }
      if (work.title.length === 0) {
        work.title = task.dramaTitle;
      }
      work.tasks.push(task);
    }
    const result: DownloadWork[] = [];
    for (const key of grouped.keys()) {
      const work: DownloadWork | undefined = grouped.get(key);
      if (work !== undefined) {
        result.push(work);
      }
    }
    return result;
  }

  private visibleCount(): number {
    let count: number = 0;
    if (this.filter !== 2) {
      count += this.activeTasks().length;
    }
    if (this.filter !== 1) {
      count += this.works().length;
    }
    return count;
  }

  private isExpanded(dramaId: string): boolean {
    return this.expanded.includes(dramaId);
  }

  private toggleExpanded(dramaId: string): void {
    this.expanded = this.isExpanded(dramaId) ?
      this.expanded.filter((item: string) => item !== dramaId) :
      this.expanded.concat([dramaId]);
  }

  private isSelectedTask(id: string): boolean {
    return this.selectedTasks.includes(id);
  }

  private toggleTask(id: string): void {
    this.selectedTasks = this.isSelectedTask(id) ?
      this.selectedTasks.filter((item: string) => item !== id) :
      this.selectedTasks.concat([id]);
  }

  private isWorkSelected(work: DownloadWork): boolean {
    return work.tasks.length > 0 &&
      work.tasks.every((task: DownloadTask) => this.isSelectedTask(task.id));
  }

  private toggleWork(work: DownloadWork): void {
    const selected: boolean = this.isWorkSelected(work);
    const ids: string[] = work.tasks.map((task: DownloadTask) => task.id);
    const rest: string[] = this.selectedTasks.filter((id: string) => !ids.includes(id));
    this.selectedTasks = selected ? rest : rest.concat(ids);
  }

  private allDoneTasks(): DownloadTask[] {
    const result: DownloadTask[] = [];
    for (const work of this.works()) {
      for (const task of work.tasks) {
        result.push(task);
      }
    }
    return result;
  }

  private allSelected(): boolean {
    const tasks: DownloadTask[] = this.allDoneTasks();
    return tasks.length > 0 && tasks.every((task: DownloadTask) => this.isSelectedTask(task.id));
  }

  private toggleSelectAll(): void {
    if (this.allSelected()) {
      this.selectedTasks = [];
      return;
    }
    this.selectedTasks = this.allDoneTasks().map((task: DownloadTask) => task.id);
  }

  private toggleManage(): void {
    if (this.managing) {
      this.managing = false;
      this.selectedTasks = [];
      return;
    }
    this.managing = true;
    this.filter = 2;
    this.selectedTasks = [];
  }

  private confirmDelete(file: boolean): void {
    const count: number = this.selectedTasks.length;
    if (count === 0) {
      return;
    }
    AlertDialog.show({
      backgroundColor: Theme.colors().card,
      title: file ? '删除本地文件' : '删除下载记录',
      message: file ?
        '将删除所选 ' + count + ' 集的本地视频文件并移除记录，删除后无法恢复。' :
        '将把所选 ' + count + ' 集从下载列表移除，本地视频文件仍保留在下载目录，不会释放存储空间。',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: file ? Theme.colors().danger : Theme.colors().primary,
        action: () => {
          this.applyDelete(file);
        }
      }
    });
  }

  private applyDelete(file: boolean): void {
    const ids: string[] = this.selectedTasks.slice();
    if (file) {
      for (const id of ids) {
        DownloadManager.instance.removeFile(id);
      }
      toast('已删除 ' + ids.length + ' 集的本地文件');
    } else {
      for (const id of ids) {
        DownloadManager.instance.removeRecord(id);
      }
      toast('已删除 ' + ids.length + ' 集的记录，本地文件保留');
    }
    this.selectedTasks = [];
  }

  private workCover(work: DownloadWork): string {
    if (work.cover.length > 0) {
      return work.cover;
    }
    const drama: Drama | undefined = this.store.drama(work.dramaId);
    return drama === undefined ? '' : drama.cover;
  }

  private coverReferer(dramaId: string): string {
    const index: number = dramaId.indexOf(':');
    if (index <= 0) {
      return '';
    }
    const base: string = SourceManager.instance.baseUrlOf(dramaId.substring(0, index));
    if (base.length === 0) {
      return '';
    }
    return base.endsWith('/') ? base : base + '/';
  }

  private resumeEpisode(work: DownloadWork): number {
    const entry: WatchEntry | undefined = this.store.resumeFor(work.dramaId);
    if (entry !== undefined) {
      return entry.episode;
    }
    return work.firstEpisode();
  }

  private playWork(work: DownloadWork): void {
    PlayerManager.instance.open(work.dramaId, this.resumeEpisode(work));
  }

  private statusText(task: DownloadTask): string {
    if (task.status === 'done') {
      return DownloadManager.formatSize(task.received);
    }
    if (task.status === 'downloading') {
      if (task.total > 0) {
        return Math.round(task.progress() * 100) + '% · ' + DownloadManager.formatSize(task.received);
      }
      return '正在解析…';
    }
    if (task.status === 'queued') {
      return '排队中';
    }
    if (task.status === 'paused') {
      return '已暂停';
    }
    return task.error.length > 0 ? task.error : '下载失败';
  }

  build() {
    Column() {
      this.header()
      Row({ space: 8 }) {
        this.tab('全部', 0)
        this.tab('下载中', 1)
        this.tab('已完成', 2)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 4, bottom: 12 })

      if (this.managing) {
        this.manageBar()
      }

      if (!this.managing && this.filter !== 2 && this.activeTasks().length > 0) {
        this.activeBar()
      }

      if (this.visibleCount() === 0) {
        Column({ space: 10 }) {
          Text('暂无下载')
            .fontSize(15)
            .fontColor(Theme.colors().text)
          Text('在详情页或播放页勾选剧集即可离线缓存')
            .fontSize(12)
            .fontColor(Theme.colors().secondary)
            .textAlign(TextAlign.Center)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 10 }) {
          if (this.filter !== 2) {
            ForEach(this.activeTasks(), (task: DownloadTask) => {
              ListItem() {
                this.taskCard(task)
              }
            }, (task: DownloadTask) => task.id + ':' + task.status + ':' + task.received)
          }
          if (this.filter !== 1) {
            ForEach(this.works(), (work: DownloadWork) => {
              ListItem() {
                this.workCard(work)
              }
            }, (work: DownloadWork) => 'work' + work.dramaId + ':n' + work.tasks.length +
              ':' + work.episodes().join('-') +
              (this.isExpanded(work.dramaId) ? ':open' : ':closed') +
              (this.managing ? ':m' + (this.isWorkSelected(work) ? '1' : '0') : ''))
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 14, right: 14 })
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.colors().bg)
    .accessibilityText('下载页 ' + this.renderTick)
  }

  @Builder
  header() {
    Row({ space: 12 }) {
      Text('‹')
        .fontSize(26)
        .fontColor(Theme.colors().text)
        .width(36)
        .height(36)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          Nav.back();
        })
      Text('离线下载')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(Theme.colors().text)
      Blank()
      if (!this.managing) {
        Text(this.works().length + ' 部作品 · ' + this.activeTasks().length + ' 个进行中')
          .fontSize(11)
          .fontColor(Theme.colors().secondary)
      }
      if (this.works().length > 0 || this.managing) {
        Text(this.managing ? '完成' : '管理')
          .fontSize(12)
          .fontColor(this.managing ? Theme.colors().primary : Theme.colors().text)
          .backgroundColor(Theme.colors().elevated)
          .borderRadius(999)
          .padding({ left: 13, right: 13, top: 6, bottom: 6 })
          .onClick(() => {
            this.toggleManage();
          })
      }
    }
    .width('100%')
    .padding({ left: 12, right: 16, top: 10, bottom: 8 })
  }

  @Builder
  tab(label: string, value: number) {
    Text(label)
      .fontSize(12)
      .fontColor(this.filter === value ? Theme.colors().onPrimary : Theme.colors().text)
      .backgroundColor(this.filter === value ? Theme.colors().primary : Theme.colors().elevated)
      .borderRadius(999)
      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
      .onClick(() => {
        if (this.managing) {
          this.managing = false;
          this.selectedTasks = [];
        }
        this.filter = value;
      })
  }

  @Builder
  activeBar() {
    Row({ space: 8 }) {
      Text('共 ' + this.activeTasks().length + ' 个下载任务')
        .fontSize(11)
        .fontColor(Theme.colors().secondary)
        .layoutWeight(1)
      Text('全部暂停')
        .fontSize(12)
        .fontColor(Theme.colors().text)
        .backgroundColor(Theme.colors().elevated)
        .borderRadius(999)
        .padding({ left: 13, right: 13, top: 7, bottom: 7 })
        .onClick(() => {
          DownloadManager.instance.pauseAll();
          toast('已暂停全部下载');
        })
      Text('全部取消')
        .fontSize(12)
        .fontColor(Theme.colors().danger)
        .backgroundColor(Theme.colors().primarySoft)
        .borderRadius(999)
        .padding({ left: 13, right: 13, top: 7, bottom: 7 })
        .onClick(() => {
          AlertDialog.show({
            backgroundColor: Theme.colors().card,
            title: '取消全部下载',
            message: '将停止所有进行中的下载，并删除已下载的半成品文件。',
            primaryButton: {
              value: '再想想',
              action: () => {
              }
            },
            secondaryButton: {
              value: '全部取消',
              fontColor: Theme.colors().danger,
              action: () => {
                const count: number = DownloadManager.instance.cancelAllActive();
                toast('已取消 ' + count + ' 个下载任务');
              }
            }
          });
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 10 })
  }

  @Builder
  manageBar() {
    Row({ space: 8 }) {
      Text(this.allSelected() ? '取消全选' : '全选')
        .fontSize(12)
        .fontColor(Theme.colors().text)
        .backgroundColor(Theme.colors().elevated)
        .borderRadius(999)
        .padding({ left: 14, right: 14, top: 7, bottom: 7 })
        .onClick(() => {
          this.toggleSelectAll();
        })
      Text('已选 ' + this.selectedTasks.length + ' 集')
        .fontSize(11)
        .fontColor(Theme.colors().secondary)
      Blank()
      Text('删除记录')
        .fontSize(12)
        .fontColor(this.selectedTasks.length > 0 ? Theme.colors().text : Theme.colors().secondary)
        .opacity(this.selectedTasks.length > 0 ? 1 : 0.45)
        .backgroundColor(Theme.colors().elevated)
        .borderRadius(999)
        .padding({ left: 13, right: 13, top: 7, bottom: 7 })
        .onClick(() => {
          this.confirmDelete(false);
        })
      Text('删除文件')
        .fontSize(12)
        .fontColor(this.selectedTasks.length > 0 ? Theme.colors().danger : Theme.colors().secondary)
        .opacity(this.selectedTasks.length > 0 ? 1 : 0.45)
        .backgroundColor(Theme.colors().primarySoft)
        .borderRadius(999)
        .padding({ left: 13, right: 13, top: 7, bottom: 7 })
        .onClick(() => {
          this.confirmDelete(true);
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 10 })
  }

  private taskOf(work: DownloadWork, episode: number): DownloadTask | undefined {
    return work.tasks.find((task: DownloadTask) => task.episode === episode);
  }

  @Builder
  workCard(work: DownloadWork) {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        DownloadCover({ url: this.workCover(work), referer: this.coverReferer(work.dramaId) })
        Column({ space: 5 }) {
          Text(work.title)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.colors().text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text('已缓存 ' + work.tasks.length + ' 集')
            .fontSize(10)
            .fontColor(Theme.colors().secondary)
          Row({ space: 8 }) {
            if (!this.managing) {
              Text('续播第 ' + this.resumeEpisode(work) + ' 集')
                .fontSize(11)
                .fontColor(Theme.colors().onPrimary)
                .backgroundColor(Theme.colors().primary)
                .borderRadius(999)
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .onClick(() => {
                  this.playWork(work);
                })
            }
            Text(this.isExpanded(work.dramaId) ? '收起选集' : '展开选集')
              .fontSize(11)
              .fontColor(Theme.colors().text)
              .backgroundColor(Theme.colors().elevated)
              .borderRadius(999)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .onClick(() => {
                this.toggleExpanded(work.dramaId);
              })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.managing) {
          Stack({ alignContent: Alignment.Center }) {
            if (this.isWorkSelected(work)) {
              Text('✓')
                .fontSize(13)
                .fontWeight(FontWeight.Bold)
                .fontColor(Theme.colors().onPrimary)
            }
          }
          .width(22)
          .height(22)
          .borderRadius(11)
          .border({
            width: 1.5,
            color: this.isWorkSelected(work) ? Theme.colors().primary : Theme.colors().divider
          })
          .backgroundColor(this.isWorkSelected(work) ? Theme.colors().primary : '#00000000')
        }
      }
      .width('100%')
      .onClick(() => {
        if (this.managing) {
          this.toggleWork(work);
        }
      })

      if (this.isExpanded(work.dramaId)) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(work.episodes(), (numberValue: number) => {
            Text(numberValue.toString())
              .fontSize(12)
              .fontColor(this.managing && this.isSelectedTask(work.dramaId + '|' + numberValue) ?
                Theme.colors().onPrimary : Theme.colors().text)
              .width(40)
              .height(34)
              .textAlign(TextAlign.Center)
              .backgroundColor(this.managing &&
                this.isSelectedTask(work.dramaId + '|' + numberValue) ?
                Theme.colors().primary : Theme.colors().elevated)
              .borderRadius(8)
              .margin({ right: 8, bottom: 8 })
              .onClick(() => {
                if (this.managing) {
                  this.toggleTask(work.dramaId + '|' + numberValue);
                } else {
                  PlayerManager.instance.open(work.dramaId, numberValue);
                }
              })
          }, (numberValue: number) => 'ep' + numberValue +
            (this.managing && this.isSelectedTask(work.dramaId + '|' + numberValue) ? ':on' : ''))
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding(12)
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)
    .border({
      width: this.managing && this.isWorkSelected(work) ? 1.5 : 0,
      color: Theme.colors().primary
    })
  }

  @Builder
  taskCard(task: DownloadTask) {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Column({ space: 3 }) {
          Text(task.dramaTitle)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.colors().text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(task.episodeTitle + (task.quality.length > 0 ? ' · ' + task.quality : ''))
            .fontSize(10)
            .fontColor(Theme.colors().secondary)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Text(this.statusText(task))
          .fontSize(10)
          .fontColor(task.status === 'error' ? Theme.colors().danger : Theme.colors().secondary)
      }
      .width('100%')

      if (task.status === 'downloading' || task.status === 'paused') {
        Progress({
          value: task.total > 0 ? task.progress() * 100 : 0,
          total: 100,
          type: ProgressType.Linear
        })
          .width('100%')
          .height(4)
          .color(Theme.colors().primary)
          .backgroundColor(Theme.colors().divider)
      }

      Row({ space: 8 }) {
        if (task.status === 'downloading') {
          this.action('暂停', () => {
            DownloadManager.instance.pause(task.id);
          })
        } else if (task.status === 'paused' || task.status === 'queued') {
          this.action('继续', () => {
            DownloadManager.instance.resume(task.id);
          })
        } else if (task.status === 'error') {
          this.action('重试', () => {
            DownloadManager.instance.retry(task.id);
          })
        }
        Blank()
        this.action('删除', () => {
          DownloadManager.instance.remove(task.id);
          toast('已删除');
        })
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)
  }

  @Builder
  action(label: string, onTap: () => void) {
    Text(label)
      .fontSize(12)
      .fontColor(Theme.colors().text)
      .backgroundColor(Theme.colors().elevated)
      .borderRadius(999)
      .padding({ left: 14, right: 14, top: 6, bottom: 6 })
      .onClick(() => {
        onTap();
      })
  }
}
