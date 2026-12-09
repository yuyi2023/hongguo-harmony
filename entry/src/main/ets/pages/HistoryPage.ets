import { Drama, WatchEntry } from '../model/Models';
import { Theme } from '../model/Theme';
import { AppStorageKeys, AppStore, Nav } from '../store/AppStore';
import { PlayerManager } from '../player/PlayerManager';
import { CoverArt, EmptyState } from '../components/Common';

class HistoryRow {
  entry: WatchEntry;
  title: string;
  subtitle: string;
  period: string;
  time: string;

  constructor(entry: WatchEntry, title: string, subtitle: string, period: string, time: string) {
    this.entry = entry;
    this.title = title;
    this.subtitle = subtitle;
    this.period = period;
    this.time = time;
  }
}

@Component
export struct HistoryPage {
  @Consume('store') store: AppStore;
  @StorageLink(AppStorageKeys.IS_WIDE) isWide: boolean = false;
  @StorageLink(AppStorageKeys.SHELL_BAR_SPACE) barSpace: number = Theme.defaultBarSpace();
  /** 作为二级页从「我的-全部记录」进入时显示返回键。 */
  @Prop showBack: boolean = false;

  private rows(): HistoryRow[] {
    const now: Date = new Date();
    const todayStart: number = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
    const yesterdayStart: number = todayStart - 86400000;
    const result: HistoryRow[] = [];
    this.store.history().forEach((entry: WatchEntry) => {
      const drama: Drama | undefined = this.store.drama(entry.dramaId);
      if (drama === undefined) {
        return;
      }
      let period: string = '更早';
      if (entry.updatedAt >= todayStart) {
        period = '今天';
      } else if (entry.updatedAt >= yesterdayStart) {
        period = '昨天';
      }
      const date: Date = new Date(entry.updatedAt);
      const hour: string = date.getHours() < 10 ? '0' + date.getHours() : date.getHours().toString();
      const minute: string = date.getMinutes() < 10 ? '0' + date.getMinutes() : date.getMinutes().toString();
      result.push(new HistoryRow(entry, drama.title,
        '第 ' + entry.episode + ' 集 · 已看 ' + Math.round(entry.progress() * 100) + '%',
        period, hour + ':' + minute));
    });
    return result;
  }

  private confirmClear(): void {
    AlertDialog.show({
      backgroundColor: Theme.colors().card,
      title: '清空观看记录',
      message: '将删除全部观看记录（不影响追剧和下载）。',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '清空',
        fontColor: '#E5484D',
        action: () => {
          this.store.clearHistory();
        }
      }
    });
  }

  build() {
    Column() {
      Row() {
        if (this.showBack) {
          Text('‹')
            .fontSize(26)
            .fontColor(Theme.colors().text)
            .width(34)
            .height(34)
            .textAlign(TextAlign.Center)
            .margin({ right: 4 })
            .onClick(() => {
              Nav.go('shell');
            })
        }
        Text('观看记录')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().text)
        Blank()
        if (this.rows().length > 0) {
          Text('清空')
            .fontSize(13)
            .fontColor(Theme.colors().secondary)
            .onClick(() => {
              this.confirmClear();
            })
        }
      }
      .width('100%')
      .padding({ left: this.isWide ? 28 : 16, right: this.isWide ? 28 : 16, top: 14, bottom: 8 })

      if (this.rows().length === 0) {
        EmptyState({ title: '还没有观看记录', subtitle: '看过的短剧会出现在这里，支持继续播放' })
      } else {
        List() {
          ForEach(this.rows(), (row: HistoryRow, index: number) => {
            ListItem() {
              Column() {
                if (this.showHeader(row, index)) {
                  Text(row.period)
                    .fontSize(12)
                    .fontColor(Theme.colors().secondary)
                    .width('100%')
                    .padding({ top: 10, bottom: 8 })
                }
                Row({ space: 12 }) {
                  CoverArt({ drama: this.dramaOf(row.entry.dramaId), radius: 9 })
                    .width(62)
                    .height(88)
                  Column({ space: 6 }) {
                    Text(row.title)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(Theme.colors().text)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(row.subtitle)
                      .fontSize(11)
                      .fontColor(Theme.colors().secondary)
                    Row() {
                      Column() {
                        Column()
                          .height(3)
                          .width(Math.max(4, Math.round(row.entry.progress() * 120)))
                          .backgroundColor(Theme.colors().primary)
                          .borderRadius(2)
                      }
                      .width(120)
                      .height(3)
                      .backgroundColor(Theme.colors().divider)
                      .borderRadius(2)
                    }
                    Row({ space: 8 }) {
                      Text('继续播放')
                        .fontSize(11)
                        .fontColor(Theme.colors().primary)
                        .onClick(() => {
                          PlayerManager.instance.open(row.entry.dramaId, row.entry.episode);
                        })
                      Text(row.time)
                        .fontSize(10)
                        .fontColor(Theme.colors().secondary)
                    }
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  Text('✕')
                    .fontSize(12)
                    .fontColor(Theme.colors().secondary)
                    .padding(6)
                    .onClick(() => {
                      this.store.removeHistory([row.entry.dramaId]);
                    })
                }
                .width('100%')
                .padding(10)
                .backgroundColor(Theme.colors().card)
                .borderRadius(14)
                .onClick(() => {
                  Nav.openDrama(row.entry.dramaId);
                })
              }
              .width('100%')
            }
          }, (row: HistoryRow) => row.entry.dramaId + row.entry.updatedAt)
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .padding({
          left: this.isWide ? 24 : 12,
          right: this.isWide ? 24 : 12,
          bottom: this.isWide ? 12 : this.barSpace
        })
        .divider({ strokeWidth: 0, color: '#00000000' })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.colors().bg)
    .accessibilityText('观看记录 ' + this.store.revision)
  }

  private showHeader(row: HistoryRow, index: number): boolean {
    return index === 0 || this.rows()[index - 1].period !== row.period;
  }

  private dramaOf(id: string): Drama {
    const drama: Drama | undefined = this.store.drama(id);
    if (drama !== undefined) {
      return drama;
    }
    return new Drama(id, '已下架剧集', '', '', '', [], 0, '', '', '', '', false, ['#444444', '#222222']);
  }
}
