import { Theme } from '../model/Theme';
import { UserProfile } from '../model/Models';
import { AppStorageKeys, AppStore } from '../store/AppStore';
import { PinCrypto } from '../store/PinCrypto';
import { toast } from '../components/Common';

@Component
export struct LoginPage {
  @StorageLink(AppStorageKeys.DATA_REVISION) revision: number = 0;
  @State selectedId: string = '';
  @State pin: string = '';
  @State checking: boolean = false;

  private store: AppStore = AppStore.instance;

  aboutToAppear(): void {
    const current: UserProfile = this.store.currentProfile();
    this.selectedId = current.id;
  }

  private selected(): UserProfile {
    const found: UserProfile | undefined =
      this.store.data.profiles.find((item: UserProfile) => item.id === this.selectedId);
    return found === undefined ? this.store.currentProfile() : found;
  }

  private async unlock(): Promise<void> {
    if (this.checking) {
      return;
    }
    const profile: UserProfile = this.selected();
    if (profile.id !== this.store.data.currentProfileId) {
      this.store.switchProfile(profile.id);
    }
    if (profile.pinHash.length === 0) {
      AppStorage.setOrCreate(AppStorageKeys.LOGIN_REQUIRED, false);
      return;
    }
    this.checking = true;
    const ok: boolean = await PinCrypto.verify(this.pin, profile.salt, profile.pinHash);
    this.checking = false;
    if (!ok) {
      toast('PIN 不正确');
      this.pin = '';
      return;
    }
    AppStorage.setOrCreate(AppStorageKeys.LOGIN_REQUIRED, false);
  }

  build() {
    Column() {
      Blank()
      Text('鸿果短剧')
        .fontSize(28)
        .fontWeight(FontWeight.Bold)
        .fontColor(Theme.colors().text)
      Text('选择用户并输入 PIN')
        .fontSize(12)
        .fontColor(Theme.colors().secondary)
        .margin({ top: 6, bottom: 22 })

      Row({ space: 12 }) {
        ForEach(this.store.data.profiles, (profile: UserProfile) => {
          Column({ space: 6 }) {
            Text(profile.name.substring(0, 1).toUpperCase())
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.selectedId === profile.id ?
                Theme.colors().onPrimary : Theme.colors().text)
              .width(46)
              .height(46)
              .textAlign(TextAlign.Center)
              .backgroundColor(this.selectedId === profile.id ?
                Theme.colors().primary : Theme.colors().elevated)
              .borderRadius(23)
            Text(profile.name)
              .fontSize(11)
              .fontColor(Theme.colors().text)
              .maxLines(1)
          }
          .width(72)
          .padding({ top: 8, bottom: 8 })
          .borderRadius(12)
          .backgroundColor(this.selectedId === profile.id ?
            Theme.colors().card : '#00000000')
          .onClick(() => {
            this.selectedId = profile.id;
            this.pin = '';
          })
        }, (profile: UserProfile) => 'login-' + profile.id + this.revision)
      }
      .justifyContent(FlexAlign.Center)
      .width('100%')

      if (this.selected().pinHash.length > 0) {
        TextInput({ text: this.pin, placeholder: 'PIN' })
          .type(InputType.Password)
          .width(220)
          .height(44)
          .fontSize(16)
          .textAlign(TextAlign.Center)
          .fontColor(Theme.colors().text)
          .placeholderColor(Theme.colors().secondary)
          .backgroundColor(Theme.colors().card)
          .borderRadius(12)
          .margin({ top: 22 })
          .onChange((value: string) => {
            this.pin = value;
          })
          .onSubmit(() => {
            this.unlock();
          })
      }

      Text(this.checking ? '验证中…' : '进入')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.colors().onPrimary)
        .width(220)
        .height(44)
        .textAlign(TextAlign.Center)
        .backgroundColor(Theme.colors().primary)
        .borderRadius(12)
        .margin({ top: 18 })
        .opacity(this.checking ? 0.6 : 1)
        .onClick(() => {
          this.unlock();
        })
      Blank()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.colors().bg)
    .padding({ left: 20, right: 20 })
  }
}
