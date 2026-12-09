import { fileIo, picker } from '@kit.CoreFileKit';
import { Theme } from '../model/Theme';
import { Settings } from '../model/Models';
import { AppContext, AppStore, Nav } from '../store/AppStore';
import { BackupManager } from '../store/BackupManager';
import { LanTransfer } from '../source/LanTransfer';
import { toast } from '../components/Common';
import { Diary } from '../store/Diary';

@Component
export struct BackupPage {
  @State webdavUrl: string = '';
  @State webdavUser: string = '';
  @State webdavPassword: string = '';
  @State busy: string = '';
  @State lanUrl: string = '';
  @State webdavOpen: boolean = false;
  @State lanOpen: boolean = false;

  private store: AppStore = AppStore.instance;

  aboutToAppear(): void {
    this.webdavUrl = this.store.data.settings.webdavUrl;
    this.webdavUser = this.store.data.settings.webdavUser;
    this.webdavPassword = this.store.data.settings.webdavPassword;
  }

  aboutToDisappear(): void {
    if (this.lanUrl.length > 0) {
      LanTransfer.instance.stop();
      this.lanUrl = '';
    }
  }

  private saveConfig(): void {
    this.store.updateSettings((settings: Settings) => {
      settings.webdavUrl = this.webdavUrl.trim();
      settings.webdavUser = this.webdavUser.trim();
      settings.webdavPassword = this.webdavPassword;
    });
  }

  private webdavStatus(): string {
    if (this.store.data.settings.webdavUrl.trim().length > 0) {
      return this.store.data.settings.autoBackup ? '自动同步' : '已配置';
    }
    return '未配置';
  }

  private async exportLocal(): Promise<void> {
    const context = AppContext.context;
    if (context === undefined) {
      return;
    }
    try {
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      options.newFileNames = ['guoapp-backup-' + Date.now() + '.json'];
      const uris: string[] = await documentPicker.save(options);
      if (uris.length === 0) {
        return;
      }
      const file = fileIo.openSync(uris[0],
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, this.store.exportBackup());
      } finally {
        fileIo.closeSync(file);
      }
      Diary.instance.info('backup', 'local export');
      toast('备份已导出');
    } catch (error) {
      toast('导出失败');
    }
  }

  private async importLocal(): Promise<void> {
    const context = AppContext.context;
    if (context === undefined) {
      return;
    }
    try {
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
      const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      const uris: string[] = await documentPicker.select(options);
      if (uris.length === 0) {
        return;
      }
      const raw: string = fileIo.readTextSync(uris[0]);
      Diary.instance.info('backup', 'local import');
      toast(this.store.importBackup(raw));
      Nav.home();
    } catch (error) {
      toast('读取备份失败');
    }
  }

  /** 轻击「局域网扫码配置」直接进入二维码页并自动启动服务，电视端无需二次点击。 */
  private async openLan(): Promise<void> {
    this.lanOpen = true;
    if (this.lanUrl.length > 0) {
      return;
    }
    await this.startLan();
  }

  private async startLan(): Promise<void> {
    try {
      const url: string = await LanTransfer.instance.start();
      this.lanUrl = url;
      if (url.length === 0) {
        toast('未获取到局域网地址，请检查 Wi-Fi 连接');
      }
    } catch (error) {
      toast('启动局域网服务失败：' + (error as Error).message);
    }
  }

  private closeLan(): void {
    this.lanOpen = false;
    this.lanUrl = '';
    LanTransfer.instance.stop();
  }

  private async test(): Promise<void> {
    if (this.busy.length > 0) {
      return;
    }
    this.saveConfig();
    this.busy = '测试中';
    const result: string = await BackupManager.instance.testConnection();
    this.busy = '';
    toast(result);
  }

  private async upload(): Promise<void> {
    if (this.busy.length > 0) {
      return;
    }
    this.saveConfig();
    this.busy = '上传中';
    const result: string = await BackupManager.instance.upload(this.store.exportBackup());
    this.busy = '';
    toast(result);
  }

  private async restore(): Promise<void> {
    if (this.busy.length > 0) {
      return;
    }
    this.saveConfig();
    this.busy = '恢复中';
    const result: string = await BackupManager.instance.restoreFromWebdav();
    this.busy = '';
    toast(result);
    if (result === '备份已恢复') {
      Nav.home();
    }
  }

  @Builder
  topBar() {
    Row({ space: 10 }) {
      Text('‹')
        .fontSize(26)
        .fontColor(Theme.colors().text)
        .width(34)
        .height(34)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          Nav.go('settings');
        })
      Text('备份')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(Theme.colors().text)
      Blank()
    }
    .width('100%')
    .padding({ left: 12, right: 16, top: 10, bottom: 8 })
  }

  @Builder
  linkRow(title: string, subtitle: string, right: string, onTap: () => void) {
    Row({ space: 10 }) {
      Column({ space: 4 }) {
        Text(title)
          .fontSize(15)
          .fontColor(Theme.colors().text)
        Text(subtitle)
          .fontSize(10)
          .lineHeight(16)
          .fontColor(Theme.colors().secondary)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (right.length > 0) {
        Text(right)
          .fontSize(10)
          .fontColor(Theme.colors().secondary)
      }
      Text('›')
        .fontSize(18)
        .fontColor(Theme.colors().secondary)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .onClick(onTap)
  }

  @Builder
  field(label: string, value: string, placeholder: string, password: boolean,
    onChange: (value: string) => void) {
    Column({ space: 4 }) {
      Text(label)
        .fontSize(11)
        .fontColor(Theme.colors().secondary)
        .width('100%')
      TextInput({ text: value, placeholder: placeholder })
        .type(password ? InputType.Password : InputType.Normal)
        .height(38)
        .fontSize(13)
        .fontColor(Theme.colors().text)
        .placeholderColor(Theme.colors().divider)
        .backgroundColor(Color.Transparent)
        .padding(0)
        .onChange(onChange)
      Divider().color(Theme.colors().divider)
    }
    .width('100%')
  }

  @Builder
  webdavDialog() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => {
          this.webdavOpen = false;
        })
      Column({ space: 12 }) {
        Text('WebDAV 服务器配置')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().text)
          .width('100%')
        this.field('服务器地址', this.webdavUrl, 'https://dav.example.com/guoapp',
          false, (value: string) => {
            this.webdavUrl = value;
          })
        this.field('用户名', this.webdavUser, '用户名', false, (value: string) => {
          this.webdavUser = value;
        })
        this.field('密码 / 应用密码', this.webdavPassword, '密码', true, (value: string) => {
          this.webdavPassword = value;
        })
        Row() {
          Column({ space: 2 }) {
            Text('自动备份')
              .fontSize(13)
              .fontColor(Theme.colors().text)
            Text('退出应用后上传一次备份')
              .fontSize(10)
              .fontColor(Theme.colors().secondary)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.store.data.settings.autoBackup })
            .selectedColor(Theme.colors().primary)
            .onChange((value: boolean) => {
              this.store.updateSettings((settings: Settings) => {
                settings.autoBackup = value;
              });
            })
        }
        .width('100%')

        Row({ space: 18 }) {
          Text(this.busy.length > 0 ? this.busy : '上传备份')
            .fontSize(12)
            .fontColor(Theme.colors().primary)
            .onClick(() => {
              this.upload();
            })
          Text('从云端恢复')
            .fontSize(12)
            .fontColor(Theme.colors().primary)
            .onClick(() => {
              this.restore();
            })
        }
        .width('100%')

        Row({ space: 10 }) {
          Text('测试连接')
            .fontSize(13)
            .fontColor(Theme.colors().primary)
            .onClick(() => {
              this.test();
            })
          Blank()
          Text('取消')
            .fontSize(13)
            .fontColor(Theme.colors().secondary)
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .onClick(() => {
              this.webdavOpen = false;
            })
          Text('保存')
            .fontSize(13)
            .fontColor(Theme.colors().onPrimary)
            .backgroundColor(Theme.colors().primary)
            .borderRadius(999)
            .padding({ left: 18, right: 18, top: 8, bottom: 8 })
            .onClick(() => {
              this.saveConfig();
              this.webdavOpen = false;
              toast('WebDAV 配置已保存');
            })
        }
        .width('100%')
      }
      .width('88%')
      .padding(20)
      .backgroundColor(Theme.colors().card)
      .borderRadius(20)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  lanDialog() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => {
          this.closeLan();
        })
      Column({ space: 12 }) {
        Text('局域网扫码配置')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().text)
          .width('100%')
        if (this.lanUrl.length === 0) {
          Row({ space: 8 }) {
            LoadingProgress()
              .width(18)
              .height(18)
              .color(Theme.colors().primary)
            Text('正在启动局域网服务…')
              .fontSize(12)
              .fontColor(Theme.colors().secondary)
          }
          .width('100%')
          Text('启动后，同一局域网下的手机或电脑扫码，或在浏览器打开地址，即可填写并发送 WebDAV 配置。')
            .fontSize(11)
            .lineHeight(18)
            .fontColor(Theme.colors().secondary)
            .width('100%')
          Row({ space: 12 }) {
            Text('重新启动')
              .fontSize(13)
              .fontColor(Theme.colors().primary)
              .onClick(() => {
                this.startLan();
              })
            Blank()
            Text('取消')
              .fontSize(13)
              .fontColor(Theme.colors().secondary)
              .onClick(() => {
                this.closeLan();
              })
          }
          .width('100%')
        } else {
          Column() {
            QRCode(this.lanUrl + '/webdav')
              .width(210)
              .height(210)
              .color('#000000')
              .backgroundColor('#FFFFFF')
          }
          .padding(10)
          .backgroundColor('#FFFFFF')
          .borderRadius(12)
          Text('用同一局域网下的手机或电脑扫码，或在浏览器打开下方地址，即可填写并发送 WebDAV 配置。')
            .fontSize(11)
            .lineHeight(18)
            .fontColor(Theme.colors().secondary)
            .width('100%')
          Text(this.lanUrl + '/webdav')
            .fontSize(11)
            .fontColor(Theme.colors().text)
            .copyOption(CopyOptions.LocalDevice)
            .width('100%')
          Text('提交后会在此界面弹出确认，配置仅在当前局域网内传输；关闭窗口将停止接收。')
            .fontSize(10)
            .lineHeight(16)
            .fontColor(Theme.colors().secondary)
            .width('100%')
          Row({ space: 12 }) {
            Text('停止服务')
              .fontSize(12)
              .fontColor(Theme.colors().primary)
              .onClick(async () => {
                await LanTransfer.instance.stop();
                this.lanUrl = '';
              })
            Blank()
            Text('关闭')
              .fontSize(13)
              .fontColor(Theme.colors().secondary)
              .onClick(() => {
                this.closeLan();
              })
          }
          .width('100%')
        }
      }
      .width('88%')
      .padding(20)
      .backgroundColor(Theme.colors().card)
      .borderRadius(20)
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Stack() {
      Column() {
        this.topBar()
        Scroll() {
          Column({ space: 14 }) {
            Column() {
              this.linkRow('WebDAV 云同步',
                '同步追剧、更新状态、观看记录、搜索历史与发现页推荐偏好，多端自动双向合并',
                this.webdavStatus(), () => {
                  this.webdavOpen = true;
                })
              Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
              this.linkRow('局域网扫码配置',
                '同一局域网下用手机或电脑扫码填写服务器与密码，适合电视端',
                '', () => {
                  this.openLan();
                })
            }
            .backgroundColor(Theme.colors().card)
            .borderRadius(14)
            .clip(true)

            Column() {
              this.linkRow('导出备份',
                '包含本地用户、追剧、观看记录、设置、站源开关、已安装模块与发现页推荐偏好，不含视频文件',
                '', () => {
                  this.exportLocal();
                })
              Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
              this.linkRow('恢复备份',
                '替换本机的用户、追剧、观看记录、设置、站源开关与推荐偏好，已下载视频保留，完成后可安装备份里的模块',
                '', () => {
                  this.importLocal();
                })
            }
            .backgroundColor(Theme.colors().card)
            .borderRadius(14)
            .clip(true)

            Text('WebDAV 同步当前用户的追剧、追剧更新状态、观看记录、搜索历史与发现页推荐偏好，密码仅保存在本机，不会进入备份文件。')
              .fontSize(10)
              .lineHeight(17)
              .fontColor(Theme.colors().secondary)
              .width('100%')
              .padding({ left: 4, right: 4, top: 2 })
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 6, bottom: 30 })
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Theme.colors().bg)

      if (this.webdavOpen) {
        this.webdavDialog()
      }
      if (this.lanOpen) {
        this.lanDialog()
      }
    }
    .width('100%')
    .height('100%')
  }
}
