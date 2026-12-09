import { Theme } from '../model/Theme';
import { Settings } from '../model/Models';
import { AppStorageKeys, AppStore, Nav } from '../store/AppStore';
import { SourceManager } from '../source/SourceManager';
import { SettingRow } from '../components/Common';

/** 设置中心：只做入口聚合，各分区在独立子页中修改。 */
@Component
export struct SettingsPage {
  @Consume('store') store: AppStore;
  @StorageLink(AppStorageKeys.IS_WIDE) isWide: boolean = false;
  @StorageLink(AppStorageKeys.DATA_REVISION) @Watch('onDataChanged') dataRevision: number = 0;
  @StorageLink(AppStorageKeys.SOURCE_REVISION) @Watch('onDataChanged') sourceRevision: number = 0;
  @State settings: Settings = new Settings();

  aboutToAppear(): void {
    this.syncSettings();
  }

  onDataChanged(): void {
    this.syncSettings();
  }

  private syncSettings(): void {
    this.settings = this.store.data.settings.clone();
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Text('‹')
          .fontSize(24)
          .fontColor(Theme.colors().text)
          .width(34)
          .height(34)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            Nav.back();
          })
        Text('设置')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().text)
        Blank()
      }
      .width('100%')
      .padding({ left: this.isWide ? 24 : 12, right: 16, top: 10, bottom: 6 })

      Scroll() {
        Column({ space: 14 }) {
          Column() {
            this.actionRow('外观', this.appearanceSummary(), () => {
              Nav.go('settings-appearance');
            })
            Divider().color(Theme.colors().divider).margin({ left: 14 })
            this.actionRow('播放', this.playbackSummary(), () => {
              Nav.go('settings-playback');
            })
            Divider().color(Theme.colors().divider).margin({ left: 14 })
            this.actionRow('下载', this.settings.downloadConcurrency + ' 个同时下载 · ' +
              (this.settings.downloadWifiOnly ? '仅 Wi-Fi' : '允许移动网络'), () => {
              Nav.go('settings-download');
            })
            Divider().color(Theme.colors().divider).margin({ left: 14 })
            this.actionRow('弹幕', this.settings.danmaku ? '已开启' : '已关闭', () => {
              Nav.go('settings-danmaku');
            })
            Divider().color(Theme.colors().divider).margin({ left: 14 })
            this.actionRow('网络', this.networkSummary(), () => {
              Nav.go('settings-network');
            })
            Divider().color(Theme.colors().divider).margin({ left: 14 })
            this.actionRow('存储与数据', '缓存 · 下载目录 · 清除数据', () => {
              Nav.go('settings-storage');
            })
            Divider().color(Theme.colors().divider).margin({ left: 14 })
            this.actionRow('备份与恢复', '本地 JSON · WebDAV · 自动备份', () => {
              Nav.go('backup');
            })
            Divider().color(Theme.colors().divider).margin({ left: 14 })
            this.actionRow('诊断', '运行日志 · 播放事件 · 错误排查', () => {
              Nav.go('settings-diagnostics');
            })
            Divider().color(Theme.colors().divider).margin({ left: 14 })
            this.actionRow('站源模块', SourceManager.instance.activeName() + ' · 安装 / 更新 / 卸载', () => {
              Nav.go('sources');
            })
            Divider().color(Theme.colors().divider).margin({ left: 14 })
            this.actionRow('用户', this.store.data.profiles.length + ' 个用户 · 头像 / PIN / 权限', () => {
              Nav.go('users');
            })
            Divider().color(Theme.colors().divider).margin({ left: 14 })
            this.actionRow('关于', '鸿果短剧 2.0.13 (HarmonyOS)', () => {
              Nav.go('settings-about');
            })
          }
          .backgroundColor(Theme.colors().card)
          .borderRadius(14)
          .clip(true)
        }
        .width('100%')
        .padding({ left: this.isWide ? 28 : 14, right: this.isWide ? 28 : 14, top: 6, bottom: 30 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.colors().bg)
    .accessibilityText('设置页 ' + this.dataRevision + ' ' + this.sourceRevision)
  }

  private networkSummary(): string {
    if (this.settings.proxyMode === 'direct') {
      return '直连';
    }
    if (this.settings.proxyMode === 'manual') {
      return this.settings.proxyUrl.length > 0 ? '代理 ' + this.settings.proxyUrl :
        '手动代理未配置';
    }
    return '自动（系统代理）';
  }

  private appearanceSummary(): string {
    const mode: string = this.settings.themeMode === 'dark' ? '深色模式' :
      (this.settings.themeMode === 'light' ? '浅色模式' : '跟随系统');
    return mode + (this.settings.pureBlack ? ' · 纯黑背景' : '');
  }

  private playbackSummary(): string {
    return '默认 ' + this.settings.defaultSpeed + 'x · ' +
      (this.settings.autoNext ? '自动连播' : '手动连播') +
      (this.settings.defaultPlayQuality.length > 0 ? ' · ' + this.settings.defaultPlayQuality : '');
  }

  @Builder
  actionRow(title: string, subtitle: string, onTap: () => void) {
    SettingRow({ title: title, subtitle: subtitle, onTap: onTap })
  }
}
