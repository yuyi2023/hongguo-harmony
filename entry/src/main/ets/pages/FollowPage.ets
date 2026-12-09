import { Drama, FollowEntry } from '../model/Models';
import { Theme } from '../model/Theme';
import { AppStorageKeys, AppStore, Nav } from '../store/AppStore';
import { CoverArt, EmptyState, PillChip, toast } from '../components/Common';
import { SourceManager } from '../source/SourceManager';

@Component
export struct FollowPage {
  @Consume('store') store: AppStore;
  @StorageLink(AppStorageKeys.IS_WIDE) isWide: boolean = false;
  @StorageLink(AppStorageKeys.SHELL_BAR_SPACE) barSpace: number = Theme.defaultBarSpace();
  @StorageLink(AppStorageKeys.DATA_REVISION) dataRevision: number = 0;
  @State onlyUpdates: boolean = false;
  @State managing: boolean = false;
  @State selected: string[] = [];

  aboutToAppear(): void {
    this.repairMissing();
  }

  /** 旧追剧记录缺少剧集资料时按站源补拉，避免一直显示“已下架剧集”。 */
  private repairMissing(): void {
    const installed: string[] = this.store.data.settings.installedSources;
    const missing: string[] = [];
    for (const entry of this.rows()) {
      if (missing.length >= 8) {
        break;
      }
      if (this.store.drama(entry.dramaId) !== undefined) {
        continue;
      }
      const separator: number = entry.dramaId.indexOf(':');
      if (separator <= 0 ||
        !installed.includes(entry.dramaId.substring(0, separator))) {
        continue;
      }
      if (!missing.includes(entry.dramaId)) {
        missing.push(entry.dramaId);
      }
    }
    if (missing.length === 0) {
      return;
    }
    const run = async (): Promise<void> => {
      for (const id of missing) {
        try {
          await SourceManager.instance.detail(id);
        } catch (error) {
          // 单条失败不影响其它追剧记录。
        }
      }
    };
    run();
  }

  private rows(): FollowEntry[] {
    return this.store.follows(this.onlyUpdates);
  }

  private allSelected(): boolean {
    const rows: FollowEntry[] = this.rows();
    return rows.length > 0 && this.selected.length === rows.length;
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Text('追剧')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().text)
        Text(this.store.followCount().toString())
          .fontSize(11)
          .fontColor(Theme.colors().secondary)
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          .backgroundColor(Theme.colors().elevated)
          .borderRadius(999)
        Blank()
        if (this.managing) {
          Text(this.allSelected() ? '取消全选' : '全选')
            .fontSize(13)
            .fontColor(Theme.colors().secondary)
            .margin({ right: 16 })
            .onClick(() => {
              this.selected = this.allSelected() ? [] :
                this.rows().map((entry: FollowEntry) => entry.dramaId);
            })
        }
        Text(this.managing ? '完成' : '管理')
          .fontSize(13)
          .fontColor(this.managing ? Theme.colors().primary : Theme.colors().secondary)
          .onClick(() => {
            this.managing = !this.managing;
            this.selected = [];
          })
      }
      .width('100%')
      .padding({ left: this.isWide ? 28 : 16, right: this.isWide ? 28 : 16, top: 14, bottom: 10 })

      Row({ space: 8 }) {
        PillChip({
          label: '有更新 ' + this.store.updateCount(),
          selected: this.onlyUpdates,
          onTap: () => {
            this.onlyUpdates = true;
          }
        })
        PillChip({
          label: '全部 ' + this.store.followCount(),
          selected: !this.onlyUpdates,
          onTap: () => {
            this.onlyUpdates = false;
          }
        })
      }
      .width('100%')
      .padding({ left: this.isWide ? 28 : 16, right: this.isWide ? 28 : 16, bottom: 8 })

      if (this.rows().length === 0) {
        EmptyState({
          title: this.onlyUpdates ? '暂时没有更新' : '还没有追剧',
          subtitle: this.onlyUpdates ? '追的剧有新集时会出现在这里' : '在详情页点「追剧」，有新集时优先提醒',
          action: '去发现',
          onAction: () => {
            AppStorage.setOrCreate(AppStorageKeys.SHELL_TAB, 'discover');
          }
        })
      } else {
        List({ space: 10 }) {
          ForEach(this.rows(), (entry: FollowEntry, index: number) => {
            ListItem() {
              this.followRow(entry)
            }
          }, (entry: FollowEntry, index: number) => entry.dramaId + '-' + index)
          // 底部留白参与滚动，最后一条能完整滚到底栏上方。
          ListItem() {
            Row()
              .width('100%')
              .height(this.isWide ? 12 : this.barSpace)
          }
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .padding({
          left: this.isWide ? 24 : 12,
          right: this.isWide ? 24 : 12
        })
      }

      if (this.managing && this.selected.length > 0) {
        Text('取消追剧（' + this.selected.length + '）')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.colors().onPrimary)
          .backgroundColor(Theme.colors().danger)
          .borderRadius(999)
          .padding({ left: 24, right: 24, top: 10, bottom: 10 })
          .margin({ bottom: this.isWide ? 14 : this.barSpace })
          .onClick(() => {
            this.store.removeFollows(this.selected);
            this.selected = [];
            this.managing = false;
            toast('已取消追剧');
          })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.colors().bg)
    .accessibilityText('追剧页 ' + this.store.revision)
  }

  @Builder
  followRow(entry: FollowEntry) {
    Row({ space: 12 }) {
      if (this.managing) {
        Text(this.selected.includes(entry.dramaId) ? '✓' : '')
          .fontSize(14)
          .fontColor(Theme.colors().onPrimary)
          .width(22)
          .height(22)
          .textAlign(TextAlign.Center)
          .backgroundColor(this.selected.includes(entry.dramaId) ?
            Theme.colors().primary : Theme.colors().elevated)
          .borderRadius(11)
      }
      Column() {
        CoverArt({ drama: this.dramaOf(entry.dramaId), radius: 10 })
          .width(62)
          .height(88)
      }
      .width(62)
      .height(88)

      Column({ space: 6 }) {
        Row({ space: 6 }) {
          Text(this.dramaOf(entry.dramaId).title)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.colors().text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (entry.updateEpisodes > 0) {
            Text('更新 ' + entry.updateEpisodes + ' 集')
              .fontSize(9)
              .fontColor('#FFFFFF')
              .backgroundColor(Theme.colors().primary)
              .borderRadius(999)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          }
        }
        .width('100%')
        Text(this.dramaOf(entry.dramaId).subtitle)
          .fontSize(11)
          .fontColor(Theme.colors().secondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Row({ space: 6 }) {
          Text(this.dramaOf(entry.dramaId).releaseLabel())
            .fontSize(10)
            .fontColor(Theme.colors().secondary)
          Text('·')
            .fontSize(10)
            .fontColor(Theme.colors().divider)
          Text('共 ' + this.dramaOf(entry.dramaId).episodes + ' 集')
            .fontSize(10)
            .fontColor(Theme.colors().secondary)
        }
        Row({ space: 8 }) {
          Text('看更新')
            .fontSize(11)
            .fontColor(Theme.colors().onPrimary)
            .backgroundColor(Theme.colors().primary)
            .borderRadius(999)
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .onClick(() => {
              Nav.openDrama(entry.dramaId);
            })
          Text('取消追剧')
            .fontSize(11)
            .fontColor(Theme.colors().secondary)
            .onClick(() => {
              this.store.toggleFollow(this.dramaOf(entry.dramaId));
              toast('已取消追剧');
            })
        }
        .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(10)
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)
    .onClick(() => {
      if (this.managing) {
        if (this.selected.includes(entry.dramaId)) {
          this.selected = this.selected.filter((id: string) => id !== entry.dramaId);
        } else {
          this.selected = this.selected.concat([entry.dramaId]);
        }
      } else {
        Nav.openDrama(entry.dramaId);
      }
    })
  }

  private dramaOf(id: string): Drama {
    const drama: Drama | undefined = this.store.drama(id);
    if (drama !== undefined) {
      return drama;
    }
    return new Drama(id, '已下架剧集', '', '', '', [], 0, '', '', '', '', false, ['#444444', '#222222']);
  }
}
