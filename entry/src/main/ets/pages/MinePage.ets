import { Drama, Settings, WatchEntry } from '../model/Models';
import { Theme } from '../model/Theme';
import { AppStorageKeys, AppStore, Nav } from '../store/AppStore';
import { AvatarStore } from '../store/AvatarStore';
import { PlayerManager } from '../player/PlayerManager';
import { CoverArt, SectionHeader, SettingRow } from '../components/Common';
import { DownloadManager, DownloadTask } from '../download/DownloadManager';

@Component
export struct MinePage {
  @Consume('store') store: AppStore;
  @StorageLink(AppStorageKeys.IS_WIDE) isWide: boolean = false;
  @StorageLink(AppStorageKeys.SHELL_BAR_SPACE) barSpace: number = Theme.defaultBarSpace();
  @StorageLink(AppStorageKeys.SOURCE_REVISION) @Watch('onDataChanged') sourceRevision: number = 0;
  @StorageLink(AppStorageKeys.DOWNLOAD_REVISION) @Watch('onDownloadChanged') downloadRevision: number = 0;
  @StorageLink(AppStorageKeys.DATA_REVISION) @Watch('onDataChanged') dataRevision: number = 0;
  /** 页面状态快照：避免直接读取嵌套对象导致文案与计数停留在初始值。 */
  @State settings: Settings = new Settings();
  @State historyRows: WatchEntry[] = [];
  @State followTotal: number = 0;
  @State historyTotal: number = 0;
  @State userName: string = '';
  @State userAdmin: boolean = true;
  @State avatarPath: string = '';
  @State downloadText: string = '';

  aboutToAppear(): void {
    this.refresh();
  }

  onDataChanged(): void {
    this.refresh();
  }

  onDownloadChanged(): void {
    this.downloadText = this.downloadSummary();
  }

  private refresh(): void {
    this.settings = this.store.data.settings.clone();
    this.historyRows = this.store.history();
    this.historyTotal = this.historyRows.length;
    this.followTotal = this.store.followCount();
    const profile = this.store.currentProfile();
    this.userName = profile.name;
    this.userAdmin = profile.admin;
    this.avatarPath = profile.avatarPath;
    this.downloadText = this.downloadSummary();
  }

  private async changeAvatar(): Promise<void> {
    const uri: string = await AvatarStore.pickImage();
    if (uri.length === 0) {
      return;
    }
    // 裁剪层由 Index 全屏渲染，避免底部导航栏出现在裁剪页上。
    AppStorage.setOrCreate(AppStorageKeys.CROP_URI, uri);
    AppStorage.setOrCreate(AppStorageKeys.CROP_OPEN, true);
  }

  build() {
    Scroll() {
      Column({ space: 28 }) {
        this.userCard()

        if (this.historyRows.length > 0) {
          Column({ space: 4 }) {
            SectionHeader({
              title: '最近观看',
              action: '全部记录',
              onAction: () => {
                Nav.go('history');
              }
            })
            Scroll() {
              Row({ space: 14 }) {
                ForEach(this.historyRows.slice(0, 6), (entry: WatchEntry) => {
                  Column({ space: 7 }) {
                    Stack({ alignContent: Alignment.BottomStart }) {
                      CoverArt({ drama: this.dramaOf(entry.dramaId), radius: 12 })
                        .width(98)
                        .height(140)
                      Text('第' + entry.episode + '集')
                        .fontSize(9)
                        .fontColor('#FFFFFF')
                        .backgroundColor('#99000000')
                        .padding({ left: 5, right: 5, top: 2, bottom: 2 })
                        .borderRadius(4)
                        .margin(6)
                    }
                    .width(98)
                    .height(140)
                    Text(this.dramaOf(entry.dramaId).title)
                      .fontSize(12)
                      .fontColor(Theme.colors().text)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width(98)
                  }
                  .onClick(() => {
                    PlayerManager.instance.open(entry.dramaId, entry.episode);
                  })
                }, (entry: WatchEntry) => 'mine' + entry.dramaId)
              }
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .align(Alignment.Start)
            .width('100%')
          }
          .width('100%')
        }

        SectionHeader({ title: '更多', action: '' })

        Column() {
          SettingRow({
            title: '下载管理',
            subtitle: this.downloadText,
            onTap: () => {
              Nav.go('downloads');
            }
          })
          Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
          SettingRow({
            title: '设置',
            subtitle: '外观 · 播放 · 弹幕 · 网络 · 存储 · 站源 · 关于',
            onTap: () => {
              Nav.go('settings');
            }
          })
        }
        .backgroundColor(Theme.colors().card)
        .borderRadius(16)
        .clip(true)

        Row({ space: 6 }) {
          Text('鸿果短剧 · 鸿蒙原生')
            .fontSize(10)
            .fontColor(Theme.colors().secondary)
          Text('·')
            .fontSize(10)
            .fontColor(Theme.colors().divider)
          Text('在线站源 · 实时取流')
            .fontSize(10)
            .fontColor(Theme.colors().secondary)
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 6, bottom: 42 })
      }
      .width('100%')
      .padding({
        left: this.isWide ? 34 : 18,
        right: this.isWide ? 34 : 18,
        top: 26,
        bottom: this.isWide ? 26 : this.barSpace
      })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.Top)
    .backgroundColor(Theme.colors().bg)
    .accessibilityText('我的 ' + this.dataRevision + ' ' + this.sourceRevision)
  }

  private downloadSummary(): string {
    let running: number = 0;
    let done: number = 0;
    for (const task of DownloadManager.instance.tasks as DownloadTask[]) {
      if (task.status === 'done') {
        done++;
      } else if (task.status === 'downloading' || task.status === 'queued') {
        running++;
      }
    }
    return running + ' 下载中 · ' + done + ' 已下载';
  }

  @Builder
  userCard() {
    Row({ space: 16 }) {
      Stack({ alignContent: Alignment.BottomEnd }) {
        if (this.avatarPath.length > 0) {
          Image(AvatarStore.display(this.avatarPath))
            .width(74)
            .height(74)
            .borderRadius(37)
            .objectFit(ImageFit.Cover)
        } else {
          Text(this.userName.substring(0, 1).toUpperCase())
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .width(74)
            .height(74)
            .textAlign(TextAlign.Center)
            .borderRadius(37)
            .linearGradient({
              angle: 135,
              colors: [[Theme.colors().primary, 0.0], ['#8E2D5B', 1.0]]
            })
        }
        Text('✎')
          .fontSize(10)
          .fontColor(Theme.colors().text)
          .width(22)
          .height(22)
          .textAlign(TextAlign.Center)
          .borderRadius(11)
          .backgroundColor(Theme.colors().card)
      }
      .width(74)
      .height(74)
      .onClick(() => {
        this.changeAvatar();
      })

      Column({ space: 8 }) {
        Row({ space: 7 }) {
          Text(this.userName)
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor(Theme.colors().text)
          Text(this.userAdmin ? '管理员' : '普通用户')
            .fontSize(9)
            .fontColor(Theme.colors().primary)
            .backgroundColor(Theme.colors().primarySoft)
            .borderRadius(999)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        }
        Text('追剧 ' + this.followTotal + ' 部 · 看过 ' + this.historyTotal + ' 部')
          .fontSize(12)
          .fontColor(Theme.colors().secondary)
        Text('轻点头像更换')
          .fontSize(10)
          .fontColor(Theme.colors().divider)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 22, right: 22, top: 22, bottom: 22 })
    .backgroundColor(Theme.colors().card)
    .borderRadius(20)
  }

  private dramaOf(id: string): Drama {
    const drama: Drama | undefined = this.store.drama(id);
    if (drama !== undefined) {
      return drama;
    }
    return new Drama(id, '已下架剧集', '', '', '', [], 0, '', '', '', '', false, ['#444444', '#222222']);
  }
}
