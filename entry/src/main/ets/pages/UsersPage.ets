import { Theme } from '../model/Theme';
import { ProfileLibrary, UserProfile } from '../model/Models';
import { AppStorageKeys, AppStore, Nav } from '../store/AppStore';
import { AvatarStore } from '../store/AvatarStore';
import { PinCrypto } from '../store/PinCrypto';
import { PrimaryButton, ToggleRow, toast } from '../components/Common';
import { SourceManager } from '../source/SourceManager';

@Component
export struct UsersPage {
  @StorageLink(AppStorageKeys.DATA_REVISION) @Watch('onDataChanged') revision: number = 0;
  /** list：用户列表；edit：编辑/新增用户。 */
  @State mode: string = 'list';
  @State editingId: string = '';
  @State editingAdmin: boolean = false;
  @State name: string = '';
  @State pin: string = '';
  @State pin2: string = '';
  @State allowedSources: string[] = [];
  @State forceLogin: boolean = false;

  private store: AppStore = AppStore.instance;

  aboutToAppear(): void {
    this.syncSettings();
  }

  onDataChanged(): void {
    this.syncSettings();
  }

  private syncSettings(): void {
    this.forceLogin = this.store.data.settings.forceLogin;
  }

  /** 站源显示名：内部 id 不变。 */
  private sourceName(id: string): string {
    const meta = SourceManager.instance.metaOf(id);
    return meta === undefined ? id : meta.name;
  }

  private isEditing(): boolean {
    return this.mode === 'edit';
  }

  private editTitle(): string {
    if (this.editingId.length === 0) {
      return '添加用户';
    }
    return this.editingAdmin ? '编辑管理员' : '编辑用户';
  }

  private profileSummary(profile: UserProfile): string {
    if (profile.admin) {
      return '管理员 · 全部权限';
    }
    const names: string[] = profile.sources.map((id: string) => this.sourceName(id));
    let text: string = '未授权站源';
    if (names.length === 1) {
      text = names[0];
    } else if (names.length > 1) {
      text = names[0] + ' 等 ' + names.length + ' 个站源';
    }
    if (profile.download) {
      text += ' · 可下载';
    }
    return text;
  }

  private startAdd(): void {
    this.editingId = '';
    this.editingAdmin = false;
    this.name = '';
    this.pin = '';
    this.pin2 = '';
    this.allowedSources = this.store.data.settings.enabledSources.slice();
    this.mode = 'edit';
  }

  private startEdit(profile: UserProfile): void {
    this.editingId = profile.id;
    this.editingAdmin = profile.admin;
    this.name = profile.name;
    this.pin = '';
    this.pin2 = '';
    this.allowedSources = profile.sources.slice();
    this.mode = 'edit';
  }

  private back(): void {
    if (this.isEditing()) {
      this.mode = 'list';
      return;
    }
    Nav.go('settings');
  }

  private toggleSource(id: string): void {
    const index: number = this.allowedSources.indexOf(id);
    this.allowedSources = index >= 0 ?
      this.allowedSources.filter((item: string) => item !== id) :
      this.allowedSources.concat([id]);
  }

  private async saveProfile(): Promise<void> {
    const name: string = this.name.trim();
    if (name.length === 0) {
      toast('请输入用户名');
      return;
    }
    if (this.pin.length > 0 && this.pin.length < 6) {
      toast('密码至少 6 位');
      return;
    }
    if (this.pin !== this.pin2) {
      toast('两次输入的密码不一致');
      return;
    }
    const existing: UserProfile | undefined =
      this.store.data.profiles.find((item: UserProfile) => item.id === this.editingId);
    if (existing === undefined) {
      const id: string = 'u' + Date.now().toString(36);
      const salt: string = this.pin.length > 0 ? PinCrypto.randomSalt() : '';
      const hash: string = this.pin.length > 0 ? await PinCrypto.hash(this.pin, salt) : '';
      const profile: UserProfile = new UserProfile(id, name, false,
        this.allowedSources.slice(), true, true, salt, hash);
      this.store.data.profiles.push(profile);
      this.store.libraryFor(id);
      this.store.save();
      this.store.notify();
      toast('已添加用户');
    } else {
      existing.name = name;
      existing.sources = this.allowedSources.slice();
      if (this.pin.length > 0) {
        existing.salt = PinCrypto.randomSalt();
        existing.pinHash = await PinCrypto.hash(this.pin, existing.salt);
      }
      this.store.save();
      this.store.notify();
      toast('用户已更新');
    }
    this.mode = 'list';
  }

  private switchTo(profile: UserProfile): void {
    if (profile.id === this.store.data.currentProfileId) {
      return;
    }
    if (this.store.switchProfile(profile.id)) {
      if (profile.pinHash.length > 0) {
        AppStorage.setOrCreate(AppStorageKeys.LOGIN_REQUIRED, true);
      }
      toast('已切换到 ' + profile.name);
      Nav.home();
    }
  }

  private removeById(id: string): void {
    const profile: UserProfile | undefined =
      this.store.data.profiles.find((item: UserProfile) => item.id === id);
    if (profile !== undefined) {
      this.remove(profile);
    }
  }

  private remove(profile: UserProfile): void {
    if (profile.admin) {
      toast('管理员用户不能删除');
      return;
    }
    if (profile.id === this.store.data.currentProfileId) {
      toast('不能删除当前用户');
      return;
    }
    this.store.data.profiles =
      this.store.data.profiles.filter((item: UserProfile) => item.id !== profile.id);
    const next: Record<string, ProfileLibrary> = {};
    Object.keys(this.store.data.libraries).forEach((id: string) => {
      if (id !== profile.id) {
        next[id] = this.store.data.libraries[id];
      }
    });
    this.store.data.libraries = next;
    this.store.save();
    this.store.notify();
    this.mode = 'list';
    toast('用户已删除');
  }

  private setForceLogin(value: boolean): void {
    this.forceLogin = value;
    this.store.updateSettings((settings) => {
      settings.forceLogin = value;
    });
  }

  @Builder
  topBar() {
    Row({ space: 8 }) {
      Text('‹')
        .fontSize(30)
        .fontColor(Theme.colors().text)
        .width(36)
        .height(36)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.back();
        })
      Text(this.isEditing() ? this.editTitle() : '用户')
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .fontColor(Theme.colors().text)
      Blank()
    }
    .width('100%')
    .height(52)
    .padding({ left: 12, right: 16 })
  }

  @Builder
  avatar(profile: UserProfile, size: number) {
    if (profile.avatarPath.length > 0) {
      Image(AvatarStore.display(profile.avatarPath))
        .width(size)
        .height(size)
        .borderRadius(size / 2)
        .objectFit(ImageFit.Cover)
    } else {
      Text(profile.name.substring(0, 1).toUpperCase())
        .fontSize(size * 0.42)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
        .width(size)
        .height(size)
        .textAlign(TextAlign.Center)
        .borderRadius(size / 2)
        .linearGradient({
          angle: 135,
          colors: [[Theme.colors().primary, 0.0], ['#8E2D5B', 1.0]]
        })
    }
  }

  @Builder
  profileRow(profile: UserProfile) {
    Row({ space: 12 }) {
      Row({ space: 12 }) {
        this.avatar(profile, 44)
        Column({ space: 4 }) {
          Row({ space: 6 }) {
            Text(profile.name)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.colors().text)
            if (profile.id === this.store.data.currentProfileId) {
              Text('当前')
                .fontSize(9)
                .fontColor(Theme.colors().secondary)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .backgroundColor(Theme.colors().elevated)
                .borderRadius(999)
            }
            if (profile.pinHash.length > 0) {
              Text('🔒')
                .fontSize(10)
            }
          }
          Text(this.profileSummary(profile))
            .fontSize(11)
            .fontColor(Theme.colors().secondary)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .layoutWeight(1)
      .onClick(() => {
        this.switchTo(profile);
      })

      Text('编辑')
        .fontSize(12)
        .fontColor(Theme.colors().secondary)
        .padding({ left: 8, right: 4, top: 8, bottom: 8 })
        .onClick(() => {
          this.startEdit(profile);
        })
    }
    .width('100%')
    .padding({ left: 16, right: 12, top: 12, bottom: 12 })
  }

  @Builder
  addRow() {
    Row({ space: 12 }) {
      Stack() {
        Text('＋')
          .fontSize(22)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.colors().secondary)
      }
      .width(44)
      .height(44)
      .borderRadius(22)
      .backgroundColor(Theme.colors().elevated)

      Text('添加用户')
        .fontSize(16)
        .fontColor(Theme.colors().text)
      Blank()
      Text('›')
        .fontSize(18)
        .fontColor(Theme.colors().secondary)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .onClick(() => {
      this.startAdd();
    })
  }

  @Builder
  listView() {
    Scroll() {
      Column({ space: 14 }) {
        Column() {
          ForEach(this.store.data.profiles, (profile: UserProfile, index: number) => {
            this.profileRow(profile)
            Divider().color(Theme.colors().divider).margin({ left: 72, right: 16 })
          }, (profile: UserProfile) => 'user' + profile.id + profile.name + profile.admin.toString() +
            profile.pinHash.length + this.revision)
          this.addRow()
        }
        .backgroundColor(Theme.colors().card)
        .borderRadius(14)
        .clip(true)

        Column() {
          ToggleRow({
            title: '启动时需要登录',
            subtitle: '每次打开应用先选择用户并输入密码',
            isOn: this.forceLogin,
            onChange: (value: boolean) => {
              this.setForceLogin(value);
            }
          })
          Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
          this.lockRow()
        }
        .backgroundColor(Theme.colors().card)
        .borderRadius(14)
        .clip(true)

        Text('各用户的追剧和观看记录独立保存，下载文件由本机共享。轻点用户即可切换，有密码的用户需要先验证。')
          .fontSize(11)
          .lineHeight(18)
          .fontColor(Theme.colors().secondary)
          .width('100%')
          .padding({ left: 4, right: 4, top: 2 })
      }
      .padding({ left: 14, right: 14, top: 4, bottom: 30 })
    }
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .align(Alignment.Top)
  }

  @Builder
  lockRow() {
    Row({ space: 10 }) {
      Column({ space: 3 }) {
        Text('锁定当前用户')
          .fontSize(15)
          .fontColor(Theme.colors().text)
        Text('回到登录页，再次使用需要输入密码')
          .fontSize(11)
          .fontColor(Theme.colors().secondary)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Text('🔒')
        .fontSize(18)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 16, bottom: 16 })
    .onClick(() => {
      AppStorage.setOrCreate(AppStorageKeys.LOGIN_REQUIRED, true);
    })
  }

  @Builder
  field(label: string, value: string, placeholder: string, password: boolean,
    onChange: (value: string) => void) {
    Column({ space: 7 }) {
      Text(label)
        .fontSize(12)
        .fontColor(Theme.colors().secondary)
        .width('100%')
      TextInput({ text: value, placeholder: placeholder })
        .type(password ? InputType.Password : InputType.Normal)
        .height(46)
        .fontSize(15)
        .fontColor(Theme.colors().text)
        .placeholderColor(Theme.colors().secondary)
        .backgroundColor('#00000000')
        .border({ width: 1, color: Theme.colors().divider })
        .borderRadius(12)
        .padding({ left: 14, right: 14 })
        .onChange((text: string) => {
          onChange(text);
        })
    }
    .width('100%')
  }

  @Builder
  sourceCheckRow(id: string, index: number) {
    Row({ space: 12 }) {
      Stack() {
        if (this.allowedSources.includes(id)) {
          Text('✓')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor(Theme.colors().onPrimary)
        }
      }
      .width(20)
      .height(20)
      .borderRadius(6)
      .backgroundColor(this.allowedSources.includes(id) ?
        Theme.colors().primary : '#00000000')
      .border({
        width: 1,
        color: this.allowedSources.includes(id) ? Theme.colors().primary : Theme.colors().secondary
      })

      Text(this.sourceName(id))
        .fontSize(15)
        .fontColor(Theme.colors().text)
      Blank()
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .onClick(() => {
      this.toggleSource(id);
    })
  }

  @Builder
  editView() {
    Scroll() {
      Column({ space: 14 }) {
        Column({ space: 14 }) {
          this.field('用户名', this.name, '请输入用户名', false, (value: string) => {
            this.name = value;
          })
          this.field(this.editingAdmin && this.editingId.length > 0 ? '新密码' : '设置密码',
            this.pin, '至少 6 位', true, (value: string) => {
              this.pin = value;
            })
          this.field('再次输入密码', this.pin2, '', true, (value: string) => {
            this.pin2 = value;
          })
          Text(this.editingAdmin && this.editingId.length > 0 ?
            '留空保留原密码' : '不设密码时切换到该用户无需验证')
            .fontSize(11)
            .fontColor(Theme.colors().secondary)
            .width('100%')
        }
        .padding(16)
        .backgroundColor(Theme.colors().card)
        .borderRadius(14)

        if (this.editingAdmin && this.editingId.length > 0) {
          Text('管理员可以访问全部站源和功能。')
            .fontSize(11)
            .lineHeight(18)
            .fontColor(Theme.colors().secondary)
            .width('100%')
            .padding({ left: 4, right: 4 })
        } else {
          Column() {
            Row() {
              Text('允许访问的站源')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(Theme.colors().text)
              Blank()
              Text('已选 ' + this.allowedSources.length + ' 个')
                .fontSize(12)
                .fontColor(Theme.colors().secondary)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 6 })

            ForEach(this.store.data.settings.enabledSources, (id: string, index: number) => {
              this.sourceCheckRow(id, index)
              if (index < this.store.data.settings.enabledSources.length - 1) {
                Divider().color(Theme.colors().divider).margin({ left: 48, right: 16 })
              }
            }, (id: string) => 'useredit-src' + id +
              (this.allowedSources.includes(id) ? ':on' : ':off'))
          }
          .backgroundColor(Theme.colors().card)
          .borderRadius(14)
          .clip(true)
        }

        Row({ space: 16 }) {
          if (this.editingId.length > 0 && !this.editingAdmin) {
            Text('删除该用户')
              .fontSize(14)
              .fontColor(Theme.colors().danger)
              .onClick(() => {
                this.removeById(this.editingId);
              })
          }
          Blank()
          PrimaryButton({
            label: '保存',
            onTap: () => {
              this.saveProfile();
            }
          })
        }
        .width('100%')
        .padding({ left: 4, right: 4, top: 4 })
      }
      .padding({ left: 14, right: 14, top: 4, bottom: 30 })
    }
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .align(Alignment.Top)
  }

  build() {
    Column() {
      this.topBar()
      if (this.isEditing()) {
        this.editView()
      } else {
        this.listView()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.colors().bg)
  }
}
