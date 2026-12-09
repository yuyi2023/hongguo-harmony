import { Theme } from '../model/Theme';
import { picker } from '@kit.CoreFileKit';
import { AppContext, AppStorageKeys, AppStore, Nav } from '../store/AppStore';
import { SourceManager } from '../source/SourceManager';
import { SourceEntry } from '../source/SourceTypes';
import { RemoteModule, Repository } from '../source/Repository';
import { LanTransfer } from '../source/LanTransfer';
import { PillChip, toast } from '../components/Common';

const TAB_INSTALLED: string = 'installed';
const TAB_ONLINE: string = 'online';
const TAB_MANUAL: string = 'manual';

@Component
export struct SourcesPage {
  @Consume('store') store: AppStore;
  @StorageLink(AppStorageKeys.IS_WIDE) isWide: boolean = false;
  @StorageLink(AppStorageKeys.SOURCE_REVISION) @Watch('onSourceRevision') sourceRevision: number = 0;
  @State activeTab: string = TAB_INSTALLED;
  @State entries: SourceEntry[] = [];
  @State remote: RemoteModule[] = [];
  @State repoLoading: boolean = false;
  @State repoError: string = '';
  @State repoBusy: boolean = false;
  @State repoStatus: string = '';
  @State busyId: string = '';
  @State checking: boolean = false;
  @State manualBusy: boolean = false;
  @State manualStatus: string = '';
  @State zipUrl: string = '';
  @State lanOn: boolean = false;
  @State lanUrl: string = '';
  @State lanBusy: boolean = false;

  aboutToAppear(): void {
    this.loadSourceState();
  }

  aboutToDisappear(): void {
    if (this.lanOn) {
      this.lanOn = false;
      LanTransfer.instance.stop();
    }
  }

  private async loadSourceState(): Promise<void> {
    await SourceManager.instance.init();
    this.refreshEntries();
    const cached: RemoteModule[] = SourceManager.instance.remoteModules();
    if (cached.length > 0) {
      this.remote = cached;
    }
  }

  private refreshEntries(): void {
    this.entries = SourceManager.instance.entries();
  }

  onSourceRevision(): void {
    this.refreshEntries();
    const cached: RemoteModule[] = SourceManager.instance.remoteModules();
    if (cached.length > 0) {
      this.remote = cached;
    }
  }

  private installedEntries(): SourceEntry[] {
    return this.entries.filter((entry: SourceEntry) => entry.installed);
  }

  /** 当前生效层为手动的模块（覆盖在线后只显示手动版本）。 */
  private manualEntries(): SourceEntry[] {
    return this.entries.filter((entry: SourceEntry) => entry.layer === 'manual');
  }

  private tabCount(tab: string): string {
    if (tab === TAB_INSTALLED) {
      return ' ' + this.installedEntries().length;
    }
    return '';
  }

  private selectTab(tab: string): void {
    if (this.activeTab === tab) {
      return;
    }
    this.activeTab = tab;
    if (tab === TAB_ONLINE && this.remote.length === 0) {
      this.loadRepo(false);
    }
  }

  build() {
    Column() {
      this.header()
      this.tabBar()
      Scroll() {
        Column({ space: 12 }) {
          if (this.activeTab === TAB_INSTALLED) {
            this.installedView()
          } else if (this.activeTab === TAB_ONLINE) {
            this.onlineView()
          } else {
            this.manualView()
          }
        }
        .width('100%')
        .padding({
          left: this.isWide ? 28 : 14,
          right: this.isWide ? 28 : 14,
          top: 6,
          bottom: 40
        })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.colors().bg)
    .accessibilityText('站源模块 ' + this.sourceRevision)
  }

  @Builder
  header() {
    Row({ space: 10 }) {
      Text('‹')
        .fontSize(26)
        .fontColor(Theme.colors().text)
        .width(38)
        .height(38)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          Nav.back();
        })
      Column({ space: 2 }) {
        Text('站源模块')
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().text)
        Text('已安装 ' + this.installedEntries().length + ' 个 · 在线 ' +
          this.remote.length + ' 个')
          .fontSize(11)
          .fontColor(Theme.colors().secondary)
      }
      .alignItems(HorizontalAlign.Start)
      Blank()
      Text(this.checking ? '检查中…' : '检查更新')
        .fontSize(12)
        .fontColor(Theme.colors().primary)
        .padding({ left: 12, right: 12, top: 7, bottom: 7 })
        .backgroundColor(Theme.colors().elevated)
        .borderRadius(999)
        .onClick(() => {
          this.checkUpdates();
        })
    }
    .width('100%')
    .padding({ left: this.isWide ? 28 : 12, right: this.isWide ? 28 : 12, top: 10, bottom: 10 })
  }

  @Builder
  tabBar() {
    Row({ space: 8 }) {
      PillChip({
        label: '已安装' + this.tabCount(TAB_INSTALLED),
        selected: this.activeTab === TAB_INSTALLED,
        onTap: () => {
          this.selectTab(TAB_INSTALLED);
        }
      })
      PillChip({
        label: '在线仓库',
        selected: this.activeTab === TAB_ONLINE,
        onTap: () => {
          this.selectTab(TAB_ONLINE);
        }
      })
      PillChip({
        label: '手动',
        selected: this.activeTab === TAB_MANUAL,
        onTap: () => {
          this.selectTab(TAB_MANUAL);
        }
      })
    }
    .width('100%')
    .padding({ left: this.isWide ? 28 : 14, right: this.isWide ? 28 : 14, top: 2, bottom: 8 })
  }

  // ---------- 已安装 ----------
  @Builder
  installedView() {
    if (this.installedEntries().length === 0) {
      this.emptyCard('暂无已安装站源', '到「在线仓库」或「手动」页安装模块')
    }
    ForEach(this.installedEntries(), (entry: SourceEntry) => {
      this.installedCard(entry)
    }, (entry: SourceEntry) => entry.id + ':' + entry.layer + ':' + entry.version + ':' +
      (entry.installed ? '1' : '0') + (entry.enabled ? '1' : '0') + (entry.active ? '1' : '0') +
      (entry.updateAvailable ? '1' : '0'))
  }

  @Builder
  installedCard(entry: SourceEntry) {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Column({ space: 4 }) {
          Row({ space: 6 }) {
            Text(entry.name)
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(Theme.colors().text)
            Text('v' + entry.version)
              .fontSize(10)
              .fontColor(Theme.colors().secondary)
              .backgroundColor(Theme.colors().elevated)
              .borderRadius(999)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            this.layerBadge(entry.layer)
            if (entry.active) {
              Text('当前使用')
                .fontSize(9)
                .fontColor(Theme.colors().onPrimary)
                .backgroundColor(Theme.colors().primary)
                .borderRadius(999)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            }
            if (!entry.enabled) {
              Text('已停用')
                .fontSize(9)
                .fontColor('#FFB86B')
                .backgroundColor('#1AFFB86B')
                .borderRadius(999)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            }
          }
          Text(entry.description)
            .fontSize(11)
            .fontColor(Theme.colors().secondary)
            .lineHeight(16)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (entry.native) {
          Text('原生')
            .fontSize(10)
            .fontColor(Theme.colors().secondary)
            .padding({ left: 8, right: 8, top: 5, bottom: 5 })
        } else {
          Toggle({ type: ToggleType.Switch, isOn: entry.enabled })
            .selectedColor(Theme.colors().primary)
            .onChange((isOn: boolean) => {
              this.toggleEnabled(entry, isOn);
            })
        }
      }
      .width('100%')

      Row({ space: 12 }) {
        Blank()
        if (entry.updateAvailable) {
          Text('更新到 v' + entry.remoteVersion)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.colors().onPrimary)
            .padding({ left: 14, right: 14, top: 8, bottom: 8 })
            .backgroundColor(Theme.colors().primary)
            .borderRadius(999)
            .onClick(() => {
              this.updateEntry(entry);
            })
        }
        if (!entry.active && entry.enabled) {
          Text('切换到此')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.colors().primary)
            .padding({ left: 14, right: 14, top: 8, bottom: 8 })
            .backgroundColor(Theme.colors().primarySoft)
            .borderRadius(999)
            .onClick(() => {
              this.activate(entry);
            })
        }
        if (!entry.native) {
          Text(this.busyId === entry.id ? '处理中…' : '卸载')
            .fontSize(12)
            .fontColor(Theme.colors().secondary)
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .backgroundColor(Theme.colors().elevated)
            .borderRadius(999)
            .onClick(() => {
              this.uninstall(entry);
            })
        }
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)
    .opacity(entry.enabled ? 1 : 0.75)
  }

  @Builder
  layerBadge(layer: string) {
    Text(layer === 'manual' ? '手动' : '在线')
      .fontSize(9)
      .fontColor(layer === 'manual' ? '#C6A8FF' : '#7CC7FF')
      .backgroundColor(layer === 'manual' ? '#1AC6A8FF' : '#1A7CC7FF')
      .borderRadius(999)
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
  }

  // ---------- 在线仓库 ----------
  @Builder
  onlineView() {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Column({ space: 3 }) {
          Text('在线站源仓库')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.colors().text)
          Text('来自 guoapp-modules 索引，下载后校验 SHA-256 再安装。')
            .fontSize(11)
            .fontColor(Theme.colors().secondary)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Text(this.repoBusy ? '安装中…' : '一键全装')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.colors().onPrimary)
          .padding({ left: 14, right: 14, top: 8, bottom: 8 })
          .backgroundColor(Theme.colors().primary)
          .borderRadius(999)
          .onClick(() => {
            this.installAll();
          })
      }
      .width('100%')
      if (this.repoStatus.length > 0) {
        Text(this.repoStatus)
          .fontSize(11)
          .fontColor(Theme.colors().primary)
          .width('100%')
      }
      if (this.repoError.length > 0) {
        Text(this.repoError)
          .fontSize(11)
          .fontColor('#FF7B72')
          .width('100%')
      }
      if (this.repoLoading) {
        Row({ space: 8 }) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(Theme.colors().primary)
          Text('正在获取在线索引…')
            .fontSize(12)
            .fontColor(Theme.colors().secondary)
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 20, bottom: 20 })
      }
    }
    .width('100%')
    .padding(14)
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)

    ForEach(this.remote, (module: RemoteModule) => {
      this.remoteCard(module)
    }, (module: RemoteModule) => module.id + ':' + module.version)
  }

  @Builder
  remoteCard(module: RemoteModule) {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        Text(module.name)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().text)
        Text('v' + module.version)
          .fontSize(10)
          .fontColor(Theme.colors().secondary)
          .backgroundColor(Theme.colors().elevated)
          .borderRadius(999)
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        if (module.adult) {
          Text('限制级')
            .fontSize(9)
            .fontColor('#FF9E9E')
            .backgroundColor('#1AFF7B72')
            .borderRadius(999)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        }
        Blank()
      }
      .width('100%')
      Text(module.description.length > 0 ? module.description : '在线站源模块')
        .fontSize(11)
        .fontColor(Theme.colors().secondary)
        .lineHeight(16)
        .width('100%')
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Row({ space: 12 }) {
        if (this.localVersionOf(module.id).length > 0) {
          Text('本地 v' + this.localVersionOf(module.id))
            .fontSize(10)
            .fontColor(Theme.colors().secondary)
        }
        Blank()
        if (this.busyId === module.id) {
          Text('安装中…')
            .fontSize(12)
            .fontColor(Theme.colors().secondary)
        } else if (this.needsUpdate(module)) {
          Text('更新')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.colors().onPrimary)
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            .backgroundColor(Theme.colors().primary)
            .borderRadius(999)
            .onClick(() => {
              this.installRemote(module.id);
            })
        } else if (this.isInstalled(module.id)) {
          Text('已安装')
            .fontSize(12)
            .fontColor(Theme.colors().secondary)
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .backgroundColor(Theme.colors().elevated)
            .borderRadius(999)
        } else {
          Text('安装')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.colors().primary)
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            .backgroundColor(Theme.colors().primarySoft)
            .borderRadius(999)
            .onClick(() => {
              this.installRemote(module.id);
            })
        }
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)
  }

  // ---------- 手动 ----------
  @Builder
  manualView() {
    Column({ space: 8 }) {
      Row() {
        Text('手动层已安装')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.colors().text)
        Blank()
        Text(this.manualEntries().length + ' 个')
          .fontSize(11)
          .fontColor(Theme.colors().secondary)
      }
      .width('100%')
      if (this.manualEntries().length === 0) {
        Text('暂无手动安装的模块。通过下方本地文件、在线 zip 或局域网传入后会出现在这里。')
          .fontSize(11)
          .lineHeight(17)
          .fontColor(Theme.colors().secondary)
          .width('100%')
      } else {
        ForEach(this.manualEntries(), (entry: SourceEntry) => {
          Row({ space: 10 }) {
            Column({ space: 4 }) {
              Row({ space: 6 }) {
                Text(entry.name)
                  .fontSize(15)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(Theme.colors().text)
                Text('v' + entry.version)
                  .fontSize(10)
                  .fontColor(Theme.colors().secondary)
                  .backgroundColor(Theme.colors().elevated)
                  .borderRadius(999)
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                if (entry.enabled) {
                  Text(entry.active ? '使用中' : '已启用')
                    .fontSize(9)
                    .fontColor(Theme.colors().primary)
                    .backgroundColor(Theme.colors().primarySoft)
                    .borderRadius(999)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                }
              }
              Text(entry.description)
                .fontSize(11)
                .fontColor(Theme.colors().secondary)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Text('卸载')
              .fontSize(12)
              .fontColor(Theme.colors().secondary)
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .backgroundColor(Theme.colors().elevated)
              .borderRadius(999)
              .onClick(() => {
                this.uninstall(entry);
              })
          }
          .width('100%')
          .padding({ top: 6, bottom: 6 })
        }, (entry: SourceEntry) => 'mancard' + entry.id + ':' + entry.version + ':' + entry.enabled)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(14)
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)

    Column({ space: 12 }) {
      Text('本地文件')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.colors().text)
        .width('100%')
      Text('选择包含 manifest.json 与 main.js 的 zip 包，安装到「手动」层。手动层优先级最高，会覆盖同名在线模块。')
        .fontSize(11)
        .fontColor(Theme.colors().secondary)
        .lineHeight(17)
        .width('100%')
      Text(this.manualBusy ? '正在安装…' : '＋ 选择 zip 文件安装')
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.colors().primary)
        .padding({ left: 14, right: 14, top: 9, bottom: 9 })
        .backgroundColor(Theme.colors().primarySoft)
        .borderRadius(999)
        .onClick(() => {
          this.pickModulePackage();
        })
      if (this.manualStatus.length > 0) {
        Text(this.manualStatus)
          .fontSize(11)
          .fontColor(this.manualStatus.indexOf('失败') >= 0 ? '#FF7B72' : '#3ED598')
          .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(14)
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)

    Column({ space: 10 }) {
      Text('在线 zip 地址')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.colors().text)
        .width('100%')
      Row({ space: 8 }) {
        TextInput({ text: this.zipUrl, placeholder: 'https://example.com/module.zip' })
          .layoutWeight(1)
          .height(40)
          .fontSize(12)
          .fontColor(Theme.colors().text)
          .placeholderColor(Theme.colors().secondary)
          .caretColor(Theme.colors().primary)
          .backgroundColor(Theme.colors().elevated)
          .borderRadius(10)
          .onChange((value: string) => {
            this.zipUrl = value;
          })
        Text(this.manualBusy ? '…' : '安装')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.colors().onPrimary)
          .backgroundColor(Theme.colors().primary)
          .borderRadius(10)
          .padding({ left: 16, right: 16, top: 10, bottom: 10 })
          .onClick(() => {
            this.installFromUrl();
          })
      }
      .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(14)
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)

    Column({ space: 10 }) {
      Row() {
        Column({ space: 2 }) {
          Text('局域网传输')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.colors().text)
          Text('同一 Wi-Fi 下用电脑浏览器打开下方地址上传 zip')
            .fontSize(10)
            .fontColor(Theme.colors().secondary)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.lanOn })
          .selectedColor(Theme.colors().primary)
          .onChange((isOn: boolean) => {
            this.toggleLan(isOn);
          })
      }
      .width('100%')
      if (this.lanOn && this.lanUrl.length > 0) {
        Text(this.lanUrl)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().primary)
          .width('100%')
          .copyOption(CopyOptions.LocalDevice)
        Text('在电脑浏览器输入上面的地址，选择 zip 上传即可自动安装。')
          .fontSize(10)
          .fontColor(Theme.colors().secondary)
          .width('100%')
      }
      if (this.lanBusy) {
        Text('正在启动局域网服务…')
          .fontSize(10)
          .fontColor(Theme.colors().secondary)
          .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(14)
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)

    Text('优先级：手动 > 在线仓库。卸载手动版本会自动回退到在线版本。')
      .fontSize(10)
      .fontColor(Theme.colors().secondary)
      .lineHeight(16)
      .width('100%')
      .padding({ left: 2, top: 2 })
  }

  @Builder
  emptyCard(title: string, subtitle: string) {
    Column({ space: 6 }) {
      Text(title)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.colors().text)
      Text(subtitle)
        .fontSize(11)
        .fontColor(Theme.colors().secondary)
    }
    .width('100%')
    .padding(24)
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)
    .alignItems(HorizontalAlign.Center)
  }

  // ---------- 数据与操作 ----------
  private localVersionOf(id: string): string {
    const entry: SourceEntry | undefined = this.entries.find((item: SourceEntry) => item.id === id);
    return entry === undefined ? '' : entry.version;
  }

  private isInstalled(id: string): boolean {
    const entry: SourceEntry | undefined = this.entries.find((item: SourceEntry) => item.id === id);
    return entry !== undefined && entry.installed;
  }

  private needsUpdate(module: RemoteModule): boolean {
    const entry: SourceEntry | undefined =
      this.entries.find((item: SourceEntry) => item.id === module.id);
    if (entry === undefined || !entry.installed) {
      return false;
    }
    return Repository.compareVersion(module.version, entry.version) > 0;
  }

  private async loadRepo(force: boolean): Promise<void> {
    if (this.repoLoading) {
      return;
    }
    this.repoLoading = true;
    this.repoError = '';
    try {
      await SourceManager.instance.checkUpdates(force);
      this.remote = SourceManager.instance.remoteModules();
      this.refreshEntries();
      if (this.remote.length === 0) {
        this.repoError = '在线索引为空';
      }
    } catch (error) {
      this.repoError = '获取在线索引失败：' + (error as Error).message;
    } finally {
      this.repoLoading = false;
    }
  }

  private async checkUpdates(): Promise<void> {
    if (this.checking || this.repoBusy) {
      return;
    }
    this.checking = true;
    try {
      const count: number = await SourceManager.instance.checkUpdates(true);
      this.remote = SourceManager.instance.remoteModules();
      this.refreshEntries();
      toast(count > 0 ? '有 ' + count + ' 个站源可更新' : '全部站源已是最新');
    } catch (error) {
      toast('检查更新失败：' + (error as Error).message);
    } finally {
      this.checking = false;
    }
  }

  private async installRemote(id: string): Promise<void> {
    if (this.busyId.length > 0 || this.repoBusy) {
      return;
    }
    this.busyId = id;
    try {
      const meta = await SourceManager.instance.installOnline(id);
      this.refreshEntries();
      this.remote = SourceManager.instance.remoteModules();
      toast('已安装「' + meta.name + '」v' + meta.version);
    } catch (error) {
      toast('安装失败：' + (error as Error).message);
    } finally {
      this.busyId = '';
    }
  }

  private async installAll(): Promise<void> {
    if (this.repoBusy || this.repoLoading) {
      return;
    }
    this.repoBusy = true;
    this.repoStatus = '准备安装…';
    try {
      const result = await SourceManager.instance.installAllOnline((text: string) => {
        this.repoStatus = text;
      });
      const failed: string = result.failed.length > 0 ? '；失败：' + result.failed.join('，') : '';
      this.repoStatus = result.message + failed;
      this.refreshEntries();
      this.remote = SourceManager.instance.remoteModules();
      toast(result.message);
    } catch (error) {
      this.repoStatus = '一键全装失败：' + (error as Error).message;
      toast(this.repoStatus);
    } finally {
      this.repoBusy = false;
    }
  }

  private updateEntry(entry: SourceEntry): void {
    this.installRemote(entry.id);
  }

  private activate(entry: SourceEntry): void {
    SourceManager.instance.setActive(entry.id);
    this.refreshEntries();
    toast('已切换到「' + entry.name + '」');
  }

  private toggleEnabled(entry: SourceEntry, enabled: boolean): void {
    SourceManager.instance.setEnabled(entry.id, enabled);
    this.refreshEntries();
    toast((enabled ? '已启用「' : '已停用「') + entry.name + '」');
  }

  private uninstall(entry: SourceEntry): void {
    const layer: string = entry.layer;
    const fallbackOnline: boolean = entry.hasOnline && layer === 'manual';
    SourceManager.instance.uninstall(entry.id);
    this.refreshEntries();
    if (layer === 'manual' && fallbackOnline) {
      toast('已移除手动版本，回退到在线版本');
    } else {
      toast('已卸载「' + entry.name + '」，可在在线仓库重新安装');
    }
  }

  private async pickModulePackage(): Promise<void> {
    if (this.manualBusy) {
      return;
    }
    try {
      const context = AppContext.context;
      if (context === undefined) {
        throw new Error('应用上下文未就绪');
      }
      const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      options.fileSuffixFilters = ['.zip'];
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
      const uris: string[] = await documentPicker.select(options);
      if (uris.length === 0) {
        return;
      }
      this.manualBusy = true;
      this.manualStatus = '正在解包并校验模块…';
      const meta = await SourceManager.instance.installCustom(uris[0]);
      this.refreshEntries();
      this.manualStatus = '安装成功：「' + meta.name + '」v' + meta.version;
      toast('已安装「' + meta.name + '」v' + meta.version);
    } catch (error) {
      this.manualStatus = '安装失败：' + (error as Error).message;
      toast(this.manualStatus);
    } finally {
      this.manualBusy = false;
    }
  }

  private async installFromUrl(): Promise<void> {
    if (this.manualBusy) {
      return;
    }
    const url: string = this.zipUrl.trim();
    if (url.length === 0) {
      toast('请输入 zip 地址');
      return;
    }
    this.manualBusy = true;
    this.manualStatus = '正在下载并校验模块…';
    try {
      const meta = await SourceManager.instance.installFromUrl(url);
      this.refreshEntries();
      this.manualStatus = '安装成功：「' + meta.name + '」v' + meta.version;
      this.zipUrl = '';
      toast('已安装「' + meta.name + '」v' + meta.version);
    } catch (error) {
      this.manualStatus = '安装失败：' + (error as Error).message;
      toast(this.manualStatus);
    } finally {
      this.manualBusy = false;
    }
  }

  private async toggleLan(isOn: boolean): Promise<void> {
    if (isOn === this.lanOn) {
      return;
    }
    if (isOn) {
      this.lanBusy = true;
      try {
        const url: string = await LanTransfer.instance.start();
        this.lanUrl = url;
        this.lanOn = true;
        if (url.length === 0) {
          toast('未获取到局域网地址，请检查 Wi-Fi 连接');
        }
      } catch (error) {
        this.lanOn = false;
        this.lanUrl = '';
        toast('启动局域网服务失败：' + (error as Error).message);
      } finally {
        this.lanBusy = false;
      }
    } else {
      this.lanOn = false;
      this.lanUrl = '';
      await LanTransfer.instance.stop();
    }
  }
}
