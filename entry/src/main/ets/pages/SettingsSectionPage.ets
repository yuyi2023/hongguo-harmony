import { Theme } from '../model/Theme';
import { common, Want } from '@kit.AbilityKit';
import { fileIo, fileShare, picker } from '@kit.CoreFileKit';
import { Settings, SourceProxySetting } from '../model/Models';
import { AppContext, AppStorageKeys, AppStore, Nav } from '../store/AppStore';
import { Diary } from '../store/Diary';
import { PlayerManager } from '../player/PlayerManager';
import { DownloadManager } from '../download/DownloadManager';
import { ChoiceOption, ChoiceSheet, OptionRow, SettingRow, ToggleRow, toast } from '../components/Common';
import { CoverStore } from '../source/CoverStore';
import { HomeCache } from '../source/HomeCache';
import { SourceManager } from '../source/SourceManager';
import { FeedRecommender } from '../source/FeedRecommender';
import { PlaybackCache } from '../source/PlaybackCache';
import { ProjectInfo } from '../model/ProjectInfo';

/** 设置行参数：按对象传递，@Builder 内的数值才能随设置快照刷新。 */
class ChoiceRowParams {
  title: string;
  subtitle: string;
  value: string;
  action: string;
  options: ChoiceOption[];

  constructor(title: string, subtitle: string, value: string, action: string,
    options: ChoiceOption[]) {
    this.title = title;
    this.subtitle = subtitle;
    this.value = value;
    this.action = action;
    this.options = options;
  }
}

class ToggleRowParams {
  title: string;
  subtitle: string;
  value: boolean;
  onChanged: (value: boolean) => void;

  constructor(title: string, subtitle: string, value: boolean,
    onChanged: (value: boolean) => void) {
    this.title = title;
    this.subtitle = subtitle;
    this.value = value;
    this.onChanged = onChanged;
  }
}

class ActionRowParams {
  title: string;
  subtitle: string;
  onTap: () => void;

  constructor(title: string, subtitle: string, onTap: () => void) {
    this.title = title;
    this.subtitle = subtitle;
    this.onTap = onTap;
  }
}

class SliderRowParams {
  title: string;
  subtitle: string;
  value: number;
  min: number;
  max: number;
  step: number;
  kind: string;
  onChanged: (value: number) => void;

  constructor(title: string, subtitle: string, value: number, min: number, max: number,
    step: number, kind: string, onChanged: (value: number) => void) {
    this.title = title;
    this.subtitle = subtitle;
    this.value = value;
    this.min = min;
    this.max = max;
    this.step = step;
    this.kind = kind;
    this.onChanged = onChanged;
  }
}

/** 滑块独立组件：拖动时只刷新自身数值，松手后再写回设置，避免拖动被整页刷新打断。 */
@Component
struct SettingsSlider {
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop initialValue: number = 0;
  @Prop min: number = 0;
  @Prop max: number = 1;
  @Prop step: number = 0.05;
  @Prop kind: string = 'opacity';
  onChanged: (value: number) => void = () => {
  };
  @State current: number = 0;

  aboutToAppear(): void {
    this.current = this.initialValue;
  }

  private hint(): string {
    if (this.kind === 'opacity') {
      return this.subtitle;
    }
    return this.current <= 0 ? '关闭' : this.subtitle;
  }

  private label(): string {
    if (this.kind === 'opacity') {
      return Math.round(this.current * 100) + '%';
    }
    if (this.kind === 'stroke') {
      return this.current <= 0 ? '关闭' : this.current.toFixed(1);
    }
    return this.current <= 0 ? '关闭' : this.current.toFixed(0);
  }

  build() {
    Row({ space: 10 }) {
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(14)
          .fontColor(Theme.colors().text)
        Text(this.hint())
          .fontSize(10)
          .fontColor(Theme.colors().secondary)
      }
      .alignItems(HorizontalAlign.Start)
      .width(112)
      Slider({
        value: this.current,
        min: this.min,
        max: this.max,
        step: this.step,
        style: SliderStyle.OutSet
      })
        .layoutWeight(1)
        .trackThickness(3)
        .selectedColor(Theme.colors().primary)
        .trackColor(Theme.colors().elevated)
        .blockColor(Theme.colors().primary)
        .onChange((next: number, mode: SliderChangeMode) => {
          this.current = next;
          if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
            this.onChanged(next);
          }
        })
      Text(this.label())
        .fontSize(10)
        .fontColor(Theme.colors().secondary)
        .width(44)
        .textAlign(TextAlign.End)
    }
    .width('100%')
  }
}

@Component
export struct SettingsSectionPage {
  @Consume('store') store: AppStore;
  @StorageLink(AppStorageKeys.IS_WIDE) isWide: boolean = false;
  /** 设置快照：所有控件直接绑定状态快照，DATA_REVISION 变化时整体刷新。 */
  @StorageLink(AppStorageKeys.DATA_REVISION) @Watch('onDataChanged') dataRevision: number = 0;
  @State settings: Settings = new Settings();
  @State proxyText: string = '';
  @State proxySourceId: string = '';
  @State proxySourceMode: string = 'follow';
  @State proxySourceText: string = '';
  @State proxyModeOpen: boolean = false;
  @State proxySheetOpen: boolean = false;
  @State proxyManualOpen: boolean = false;
  @State newWord: string = '';
  @State logText: string = '';
  @State playbackCacheText: string = '';
  /** 统一底部选择面板状态。 */
  @State pickerOpen: boolean = false;
  @State pickerTitle: string = '';
  @State pickerOptions: ChoiceOption[] = [];
  @State pickerValue: string = '';
  private pickerAction: string = '';
  /** 当前渲染的分区：appearance / playback / download / danmaku / network / storage / diagnostics / about。 */
  @Prop @Watch('onSectionChanged') section: string = 'appearance';

  aboutToAppear(): void {
    this.syncSettings();
    this.proxyText = this.settings.proxyUrl;
    this.proxySourceId = this.settings.sourceId;
    this.loadSourceProxy(this.proxySourceId);
    if (this.section === 'diagnostics') {
      this.refreshLog();
    }
    if (this.section === 'storage') {
      this.refreshPlaybackCache();
    }
  }

  private syncSettings(): void {
    this.settings = this.store.data.settings.clone();
  }

  /** 写回设置后立刻刷新本地快照，保证当前页面控件同步显示新值。 */
  private commit(update: (settings: Settings) => void): void {
    this.store.updateSettings(update);
    this.syncSettings();
  }

  onDataChanged(): void {
    this.syncSettings();
  }

  onSectionChanged(): void {
    if (this.section === 'diagnostics') {
      this.refreshLog();
    }
    if (this.section === 'storage') {
      this.refreshPlaybackCache();
    }
  }

  // ---------- 统一底部选择面板 ----------
  private openPicker(title: string, action: string, value: string, options: ChoiceOption[]): void {
    this.pickerTitle = title;
    this.pickerAction = action;
    this.pickerValue = value;
    this.pickerOptions = options;
    this.pickerOpen = true;
  }

  private optionList(labels: string[], values: string[]): ChoiceOption[] {
    const result: ChoiceOption[] = [];
    for (let index = 0; index < labels.length; index++) {
      result.push(new ChoiceOption(labels[index], index < values.length ? values[index] : labels[index]));
    }
    return result;
  }

  private textOptions(values: string[], suffix: string = ''): ChoiceOption[] {
    const result: ChoiceOption[] = [];
    for (const value of values) {
      result.push(new ChoiceOption(value + suffix, value));
    }
    return result;
  }

  /** 按 action 写回设置，关闭面板后由 DATA_REVISION 驱动整页刷新。 */
  private applyPicker(value: string): void {
    const action: string = this.pickerAction;
    this.pickerOpen = false;
    this.commit((settings) => {
      if (action === 'themeMode') {
        settings.themeMode = value;
      } else if (action === 'themeColor') {
        settings.themeColor = value;
      } else if (action === 'blurLaunch') {
        settings.blurCoversLaunch = value;
      } else if (action === 'displayMode') {
        settings.displayMode = value;
      } else if (action === 'defaultSpeed') {
        settings.defaultSpeed = Number(value);
      } else if (action === 'boostSpeed') {
        settings.boostSpeed = Number(value);
      } else if (action === 'playQuality') {
        settings.defaultPlayQuality = value;
      } else if (action === 'downloadQuality') {
        settings.defaultDownloadQuality = value;
      } else if (action === 'sleepMinutes') {
        settings.sleepTimerMinutes = Number(value);
      } else if (action === 'decoder') {
        settings.decoderMode = value;
      } else if (action === 'concurrency') {
        settings.downloadConcurrency = Number(value);
      } else if (action === 'playbackCacheLimit') {
        settings.playbackCacheLimitGb = Number(value);
      } else if (action === 'followLimit') {
        settings.followLimit = Number(value);
      } else if (action === 'danmakuSpeed') {
        settings.danmakuSpeed = Number(value);
      } else if (action === 'danmakuLines') {
        settings.danmakuLines = Number(value);
      } else if (action === 'danmakuLimit') {
        settings.danmakuLimit = Number(value);
      } else if (action === 'danmakuFont') {
        settings.danmakuFontSize = Number(value);
      } else if (action === 'danmakuColor') {
        settings.danmakuColor = value;
      } else if (action === 'danmakuMerge') {
        settings.danmakuMerge = Number(value);
      }
    });
    // 当前页立即刷新快照，避免依赖全局版本号在后台页面被合并。
    this.syncSettings();
    if (action === 'themeMode' || action === 'themeColor') {
      this.bumpTheme();
    }
    if (action === 'concurrency') {
      DownloadManager.instance.applyConcurrency();
    }
    if (action === 'playbackCacheLimit') {
      PlaybackCache.instance.enforceLimit();
      this.refreshPlaybackCache();
    }
    if (action === 'followLimit') {
      this.store.enforceFollowLimit();
    }
  }

  @Builder
  choiceRow(row: ChoiceRowParams) {
    SettingRow({
      title: row.title,
      subtitle: row.subtitle,
      value: row.value,
      onTap: () => {
        this.openPicker(row.title, row.action, row.value, row.options);
      }
    })
  }

  private themeColorOptions(): ChoiceOption[] {
    const result: ChoiceOption[] = [];
    for (const item of Theme.accentColors()) {
      result.push(new ChoiceOption(item[2], item[0], item[1]));
    }
    return result;
  }

  private themeColorLabel(): string {
    const row: string[] | undefined =
      Theme.accentColors().find((item: string[]) => item[0] === this.settings.themeColor);
    return row === undefined ? '暖橙' : row[2];
  }

  private themeModeLabel(): string {
    if (this.settings.themeMode === 'dark') {
      return '深色';
    }
    if (this.settings.themeMode === 'light') {
      return '浅色';
    }
    return '跟随系统';
  }

  private blurLaunchLabel(): string {
    if (this.settings.blurCoversLaunch === 'off') {
      return '关闭';
    }
    if (this.settings.blurCoversLaunch === 'all') {
      return '全部';
    }
    return '仅限制级';
  }

  private displayModeLabel(): string {
    if (this.settings.displayMode === 'phone') {
      return '手机';
    }
    if (this.settings.displayMode === 'pad') {
      return '平板';
    }
    if (this.settings.displayMode === 'television') {
      return '电视';
    }
    if (this.settings.displayMode === 'window') {
      return '窗口';
    }
    return '自动';
  }

  private decoderLabel(): string {
    if (this.settings.decoderMode === 'hardware') {
      return '硬解兼容';
    }
    if (this.settings.decoderMode === 'software') {
      return '软解兼容';
    }
    return '默认';
  }

  private qualityLabelOf(value: string): string {
    return value.length === 0 ? '自动' : value;
  }

  private danmakuColorOptions(): ChoiceOption[] {
    const result: ChoiceOption[] = [];
    for (const item of [['#FFFFFF', '白'], ['#FFE45C', '黄'], ['#FF7B72', '红'],
      ['#7BE3A3', '绿'], ['#7CC7FF', '蓝'], ['#C6A8FF', '紫']]) {
      result.push(new ChoiceOption(item[1], item[0], item[0]));
    }
    return result;
  }

  private danmakuColorLabel(): string {
    for (const item of [['#FFFFFF', '白'], ['#FFE45C', '黄'], ['#FF7B72', '红'],
      ['#7BE3A3', '绿'], ['#7CC7FF', '蓝'], ['#C6A8FF', '紫']]) {
      if (item[0] === this.settings.danmakuColor) {
        return item[1];
      }
    }
    return this.settings.danmakuColor;
  }

  private danmakuMergeOptions(): ChoiceOption[] {
    return [new ChoiceOption('关闭', '0'), new ChoiceOption('10 秒', '10'),
      new ChoiceOption('20 秒', '20'), new ChoiceOption('30 秒', '30')];
  }

  private danmakuMergeLabel(): string {
    const seconds: number = this.settings.danmakuMerge;
    return seconds <= 0 ? '关闭' : seconds + ' 秒';
  }

  private title(): string {
    if (this.section === 'playback') {
      return '播放';
    }
    if (this.section === 'download') {
      return '下载';
    }
    if (this.section === 'danmaku') {
      return '弹幕';
    }
    if (this.section === 'network') {
      return '代理';
    }
    if (this.section === 'storage') {
      return '存储与数据';
    }
    if (this.section === 'diagnostics') {
      return '诊断';
    }
    if (this.section === 'about') {
      return '关于';
    }
    return '外观';
  }

  private refreshLog(): void {
    this.logText = Diary.instance.fullText();
  }

  /** 主题相关设置变化：递增版本号，让整棵页面树用新配色重建。 */
  private bumpTheme(): void {
    const current: number = AppStorage.get<number>(AppStorageKeys.THEME_REVISION) ?? 0;
    AppStorage.setOrCreate(AppStorageKeys.THEME_REVISION, current + 1);
  }

  build() {
    Stack() {
      Column() {
      Row({ space: 10 }) {
        Text('‹')
          .fontSize(24)
          .fontColor(Theme.colors().text)
          .width(34)
          .height(34)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            Nav.go('settings');
          })
        Text(this.title())
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().text)
        Blank()
      }
      .width('100%')
      .padding({ left: this.isWide ? 24 : 12, right: 16, top: 10, bottom: 6 })

      Scroll() {
        Column({ space: 14 }) {
          // 设置快照变化时重建分区内容：If 分支不会被 settings 直接标记刷新，
          // 用 revision 作为 key 重新生成，保证行内数值即时同步。
          ForEach([this.dataRevision], (revision: number) => {
            if (this.section === 'appearance') {
              this.appearanceSection()
            } else if (this.section === 'playback') {
              this.playbackSection()
            } else if (this.section === 'download') {
              this.downloadSection()
            } else if (this.section === 'danmaku') {
              this.danmakuSection()
            } else if (this.section === 'network') {
              this.networkSection()
            } else if (this.section === 'storage') {
              this.storageSection()
            } else if (this.section === 'diagnostics') {
              this.diagnosticsSection()
            } else {
              this.aboutSection()
            }
          }, (revision: number) => 'section-' + this.section + '-' + revision)
        }
        .width('100%')
        .padding({ left: this.isWide ? 28 : 14, right: this.isWide ? 28 : 14, bottom: 30 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Theme.colors().bg)
      .accessibilityText(this.title() + '设置 ' + this.store.revision)

      if (this.proxyModeOpen) {
        this.proxyModeDialog()
      }
      if (this.proxySheetOpen) {
        this.proxySourceDialog()
      }
      if (this.pickerOpen) {
        ChoiceSheet({
          title: this.pickerTitle,
          options: this.pickerOptions,
          current: this.pickerValue,
          onPick: (value: string) => {
            this.applyPicker(value);
          },
          onClose: () => {
            this.pickerOpen = false;
          }
        })
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  sectionTitle(title: string) {
    Text(title)
      .fontSize(12)
      .fontWeight(FontWeight.Bold)
      .fontColor(Theme.colors().secondary)
      .width('100%')
      .padding({ top: 4, bottom: 2, left: 2 })
  }

  @Builder
  appearanceSection() {
    this.sectionTitle('外观')
    Column() {
      this.choiceRow(new ChoiceRowParams('深色模式', '跟随系统时随系统深浅色自动切换',
        this.themeModeLabel(), 'themeMode',
        this.optionList(['跟随系统', '浅色', '深色'], ['system', 'light', 'dark'])))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.choiceRow(new ChoiceRowParams('主题色', '用于按钮、选中态与品牌元素',
        this.themeColorLabel(), 'themeColor', this.themeColorOptions()))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.toggleRow(new ToggleRowParams('纯黑背景', '深色模式下使用纯黑，适合 OLED',
        this.settings.pureBlack, (value: boolean) => {
          this.commit((settings) => {
            settings.pureBlack = value;
          });
          this.bumpTheme();
        }))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.toggleRow(new ToggleRowParams('主页显示模糊封面按钮', '在搜索旁显示眼睛按钮，临时遮住封面',
        this.settings.blurCoversButton, (value: boolean) => {
          this.commit((settings) => {
            settings.blurCoversButton = value;
          });
          if (!value) {
            AppStorage.setOrCreate(AppStorageKeys.COVER_BLUR_ON, false);
          }
        }))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.choiceRow(new ChoiceRowParams('开屏自动模糊封面', '进入发现页时遮住限制级封面',
        this.blurLaunchLabel(), 'blurLaunch',
        this.optionList(['关闭', '仅限制级', '全部'], ['off', 'adult', 'all'])))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      Row() {
        Column({ space: 3 }) {
          Text('模糊所有界面封面')
            .fontSize(15)
            .fontColor(Theme.colors().text)
          Text(this.settings.blurCoversButton ? '详情、记录、追剧等界面统一模糊' :
            '需先开启「主页显示模糊封面按钮」')
            .fontSize(11)
            .lineHeight(16)
            .fontColor(Theme.colors().secondary)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.settings.blurAllCovers })
          .selectedColor(Theme.colors().primary)
          .enabled(this.settings.blurCoversButton)
          .onChange((value: boolean) => {
            this.commit((settings) => {
              settings.blurAllCovers = value;
            });
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })
      .opacity(this.settings.blurCoversButton ? 1 : 0.5)
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.choiceRow(new ChoiceRowParams('界面模式', '自动按屏幕尺寸选择手机或平板布局',
        this.displayModeLabel(), 'displayMode',
        this.optionList(['自动', '手机', '平板', '电视', '窗口'],
          ['auto', 'phone', 'pad', 'television', 'window'])))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.toggleRow(new ToggleRowParams('智感握姿', '播放时按左右手握持自动把操作栏移到同侧',
        this.settings.handAware, (value: boolean) => {
          this.commit((settings) => {
            settings.handAware = value;
          });
        }))
    }
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)
    .clip(true)
  }

  @Builder
  playbackSection() {
    this.sectionTitle('播放')
    Column() {
      this.choiceRow(new ChoiceRowParams('默认倍速', '新开播放时使用的初始倍速',
        this.settings.defaultSpeed + 'x', 'defaultSpeed',
        this.textOptions(['0.5', '0.75', '1', '1.25', '1.5', '2', '3'], 'x')))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.choiceRow(new ChoiceRowParams('长按临时倍速', '长按画面时临时加速，松开恢复',
        this.settings.boostSpeed + 'x', 'boostSpeed',
        this.textOptions(['1.5', '2', '2.5', '3'], 'x')))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.choiceRow(new ChoiceRowParams('默认播放清晰度', '播放时优先选择的画质',
        this.qualityLabelOf(this.settings.defaultPlayQuality), 'playQuality',
        this.optionList(['自动', '1080P', '720P', '480P'], ['', '1080P', '720P', '480P'])))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.choiceRow(new ChoiceRowParams('默认下载清晰度', '离线下载时优先选择的画质',
        this.qualityLabelOf(this.settings.defaultDownloadQuality), 'downloadQuality',
        this.optionList(['自动', '1080P', '720P', '480P'], ['', '1080P', '720P', '480P'])))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.toggleRow(new ToggleRowParams('自动连播下一集', '播放结束后自动切换下一集',
        this.settings.autoNext, (value: boolean) => {
          this.commit((settings) => {
            settings.autoNext = value;
          });
        }))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.toggleRow(new ToggleRowParams('自动小窗', '切到后台时自动进入系统小窗播放',
        this.settings.autoPip, (value: boolean) => {
          this.commit((settings) => {
            settings.autoPip = value;
          });
          PlayerManager.instance.updateAutoPip(value);
        }))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.toggleRow(new ToggleRowParams('后台播放', '退到后台继续播放声音，锁屏可控制',
        this.settings.backgroundPlayback, (value: boolean) => {
          this.commit((settings) => {
            settings.backgroundPlayback = value;
          });
        }))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.choiceRow(new ChoiceRowParams('定时关闭默认时长', '播放页定时关闭的默认时长',
        this.settings.sleepTimerMinutes + ' 分钟', 'sleepMinutes',
        this.optionList(['15 分钟', '30 分钟', '60 分钟', '90 分钟'], ['15', '30', '60', '90'])))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.toggleRow(new ToggleRowParams('预开下一集', '提前解析下一集，切换时更快起播',
        this.settings.preopen, (value: boolean) => {
          this.commit((settings) => {
            settings.preopen = value;
          });
        }))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.toggleRow(new ToggleRowParams('点开剧集直接播放', '跳过详情页；默认关闭，保留选集与剧情介绍',
        this.settings.directPlay, (value: boolean) => {
          this.commit((settings) => {
            settings.directPlay = value;
          });
        }))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.choiceRow(new ChoiceRowParams('解码方式', '硬解/软解仅保存偏好，鸿蒙由系统自动选择',
        this.decoderLabel(), 'decoder',
        this.optionList(['默认', '硬解兼容', '软解兼容'],
          ['optimized', 'hardware', 'software'])))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      Row({ space: 10 }) {
        Column({ space: 3 }) {
          Text('后台小窗能力')
            .fontSize(15)
            .fontColor(Theme.colors().text)
          Text(PlayerManager.instance.canUsePiP() ?
            '当前设备支持系统画中画（PiP）' : '当前设备不支持系统画中画')
            .fontSize(11)
            .fontColor(Theme.colors().secondary)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Text(PlayerManager.instance.canUsePiP() ? '已就绪' : '不可用')
          .fontSize(12)
          .fontColor(PlayerManager.instance.canUsePiP() ?
            Theme.colors().primary : Theme.colors().secondary)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    }
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)
    .clip(true)
  }

  @Builder
  downloadSection() {
    this.sectionTitle('下载')
    Column() {
      this.choiceRow(new ChoiceRowParams('同时下载任务数', '1 - 8 个任务并发下载，数值越大占用带宽越多',
        this.settings.downloadConcurrency + ' 个', 'concurrency',
        this.textOptions(['1', '2', '3', '4', '5', '6', '7', '8'], ' 个')))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.toggleRow(new ToggleRowParams('默认包含 VIP 集', '关闭后选集下载自动跳过 VIP 集',
        this.settings.downloadIncludeVip, (value: boolean) => {
          this.commit((settings) => {
            settings.downloadIncludeVip = value;
          });
        }))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.toggleRow(new ToggleRowParams('下载时同时缓存弹幕', '离线播放时仍显示弹幕',
        this.settings.downloadDanmaku, (value: boolean) => {
          this.commit((settings) => {
            settings.downloadDanmaku = value;
          });
        }))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.toggleRow(new ToggleRowParams('按站源分类保存', '不同站源的下载文件放入独立目录',
        this.settings.downloadBySource, (value: boolean) => {
          this.commit((settings) => {
            settings.downloadBySource = value;
          });
        }))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.toggleRow(new ToggleRowParams('仅 Wi-Fi 下载', '移动网络下暂停下载任务',
        this.settings.downloadWifiOnly, (value: boolean) => {
          this.commit((settings) => {
            settings.downloadWifiOnly = value;
          });
          DownloadManager.instance.refreshNetwork();
        }))
    }
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)
    .clip(true)
  }

  @Builder
  danmakuSection() {
    this.sectionTitle('弹幕')
    Column() {
      this.toggleRow(new ToggleRowParams('显示弹幕', '在线播放时叠加真实弹幕', this.settings.danmaku,
        (value: boolean) => {
          this.commit((settings) => {
            settings.danmaku = value;
          });
        }))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.choiceRow(new ChoiceRowParams('滚动速度', '弹幕横向移动的速度',
        this.settings.danmakuSpeed + 'x', 'danmakuSpeed',
        this.textOptions(['0.5', '0.75', '1', '1.25', '1.5', '2'], 'x')))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.choiceRow(new ChoiceRowParams('合并重复', this.settings.danmakuMerge <= 0 ?
        '关闭时每条弹幕单独滚动' : '时间相近、文字完全相同的弹幕并成一条并标出次数',
        this.danmakuMergeLabel(), 'danmakuMerge', this.danmakuMergeOptions()))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.choiceRow(new ChoiceRowParams('显示行数', '屏幕上同时容纳的轨道数',
        this.settings.danmakuLines + ' 行', 'danmakuLines',
        this.textOptions(['2', '3', '4', '6', '8'], ' 行')))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.choiceRow(new ChoiceRowParams('同时显示条数', '达到上限后新弹幕会延后出现',
        this.settings.danmakuLimit.toString(), 'danmakuLimit',
        this.textOptions(['10', '20', '30', '40', '60'])))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.choiceRow(new ChoiceRowParams('字号', '弹幕文字大小',
        this.settings.danmakuFontSize.toString(), 'danmakuFont',
        this.textOptions(['12', '14', '16', '18', '20'])))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      this.choiceRow(new ChoiceRowParams('颜色', '弹幕文字颜色',
        this.danmakuColorLabel(), 'danmakuColor', this.danmakuColorOptions()))
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })

      Column({ space: 14 }) {
      this.sliderRow(new SliderRowParams('透明度', '调低后弹幕更透，不挡画面',
        this.settings.danmakuOpacity, 0.1, 1, 0.05, 'opacity',
        (value: number) => {
          this.commit((settings) => {
            settings.danmakuOpacity = Math.round(value * 100) / 100;
          });
        }))
      this.sliderRow(new SliderRowParams('描边', '描边越粗字越突出',
        this.settings.danmakuStroke, 0, 6, 0.5, 'stroke',
        (value: number) => {
          this.commit((settings) => {
            settings.danmakuStroke = value;
          });
        }))
      this.sliderRow(new SliderRowParams('阴影', '阴影越浓字越清晰',
        this.settings.danmakuShadow, 0, 12, 1, 'shadow',
        (value: number) => {
          this.commit((settings) => {
            settings.danmakuShadow = value;
          });
        }))
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 4 })

      Column({ space: 8 }) {
        Row() {
          Text('屏蔽词')
            .fontSize(14)
            .fontColor(Theme.colors().text)
          Blank()
          Text(this.settings.danmakuWords.length === 0 ? '未设置' :
            '已屏蔽 ' + this.settings.danmakuWords.length + ' 个')
            .fontSize(10)
            .fontColor(Theme.colors().secondary)
        }
        .width('100%')
        Text('含屏蔽词的弹幕会直接不显示，最多 60 个，单个最多 40 字。')
          .fontSize(10)
          .fontColor(Theme.colors().secondary)
          .width('100%')
        Row({ space: 8 }) {
          TextInput({ text: this.newWord, placeholder: '输入要屏蔽的词' })
            .layoutWeight(1)
            .height(38)
            .fontSize(13)
            .fontColor(Theme.colors().text)
            .placeholderColor(Theme.colors().secondary)
            .caretColor(Theme.colors().primary)
            .backgroundColor(Theme.colors().elevated)
            .borderRadius(10)
            .onChange((value: string) => {
              this.newWord = value;
            })
            .onSubmit(() => {
              this.addBlockWord();
            })
          Text('添加')
            .fontSize(13)
            .fontColor(Theme.colors().onPrimary)
            .backgroundColor(Theme.colors().primary)
            .borderRadius(10)
            .padding({ left: 16, right: 16, top: 9, bottom: 9 })
            .onClick(() => {
              this.addBlockWord();
            })
        }
        .width('100%')
        if (this.settings.danmakuWords.length > 0) {
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.settings.danmakuWords, (word: string) => {
              Row({ space: 4 }) {
                Text(word)
                  .fontSize(11)
                  .fontColor(Theme.colors().text)
                Text('×')
                  .fontSize(12)
                  .fontColor(Theme.colors().secondary)
              }
              .padding({ left: 10, right: 8, top: 6, bottom: 6 })
              .backgroundColor(Theme.colors().elevated)
              .borderRadius(999)
              .margin({ right: 8, bottom: 8 })
              .onClick(() => {
                this.removeBlockWord(word);
              })
            }, (word: string) => 'word' + word)
          }
          .width('100%')
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 4, bottom: 16 })
    }
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)
    .clip(true)
  }

  private addBlockWord(): void {
    const word: string = this.newWord.trim();
    if (word.length === 0) {
      return;
    }
    if (word.length > 40) {
      toast('单个屏蔽词最多 40 个字');
      return;
    }
    const words: string[] = this.settings.danmakuWords.slice();
    if (words.some((item: string) => item.toLowerCase() === word.toLowerCase())) {
      toast('这个词已经在列表里了');
      return;
    }
    if (words.length >= 60) {
      toast('最多只能添加 60 个屏蔽词');
      return;
    }
    words.push(word);
    this.commit((settings) => {
      settings.danmakuWords = words;
    });
    this.newWord = '';
  }

  private removeBlockWord(word: string): void {
    this.commit((settings) => {
      settings.danmakuWords = settings.danmakuWords.filter((item: string) => item !== word);
    });
  }

  private directoryLabel(): string {
    const uri: string = this.settings.downloadDirectory;
    if (uri.length === 0) {
      return '应用内部存储';
    }
    const slash: number = uri.lastIndexOf('/');
    const raw: string = slash >= 0 ? uri.substring(slash + 1) : uri;
    let name: string = raw;
    try {
      // picker 返回的目录名可能是百分号编码，展示前解码。
      name = decodeURIComponent(raw);
    } catch (error) {
    }
    if (name.length === 0) {
      return uri;
    }
    // 应用会在所选目录下自动创建「鸿果短剧」子目录，让展示与实际落盘一致。
    return name === '鸿果短剧' ? name : name + '/鸿果短剧';
  }

  private async chooseDownloadDir(): Promise<void> {
    const context = AppContext.context;
    if (context === undefined) {
      toast('应用上下文未就绪');
      return;
    }
    try {
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
      const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      options.selectMode = picker.DocumentSelectMode.FOLDER;
      const uris: string[] = await documentPicker.select(options);
      if (uris.length === 0) {
        return;
      }
      const policy: fileShare.PolicyInfo = {
        uri: uris[0],
        operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
      };
      try {
        // 持久化目录授权，重启后仍可读写；随后立刻激活，保证本次迁移生效。
        await fileShare.persistPermission([policy]);
      } catch (error) {
        Diary.instance.warn('download', '下载目录持久化授权失败：' + (error as Error).message);
      }
      try {
        await fileShare.activatePermission([policy]);
      } catch (error) {
        Diary.instance.warn('download', '下载目录授权激活失败：' + (error as Error).message);
      }
      const result: string = await DownloadManager.instance.changeDirectory(uris[0]);
      // 迁移完成后立即同步页面快照，避免停留在「应用内部存储」。
      this.syncSettings();
      toast(result);
    } catch (error) {
      toast('未更改下载目录：' + (error as Error).message);
    }
  }

  private clearCache(): void {
    CoverStore.instance.clear();
    HomeCache.instance.clear();
    toast('缓存已清理');
  }

  private refreshPlaybackCache(): void {
    this.playbackCacheText = PlaybackCache.instance.sizeText();
  }

  private playbackCacheOptions(): ChoiceOption[] {
    const result: ChoiceOption[] = [];
    for (let gb = 1; gb <= 10; gb++) {
      result.push(new ChoiceOption(gb + ' GB', gb.toString()));
    }
    return result;
  }

  private followLimitOptions(): ChoiceOption[] {
    return [new ChoiceOption('30 条', '30'), new ChoiceOption('100 条', '100'),
      new ChoiceOption('200 条', '200'), new ChoiceOption('不限制', '0')];
  }

  private followLimitLabel(): string {
    return this.settings.followLimit <= 0 ? '不限制' : this.settings.followLimit + ' 条';
  }

  private clearAppData(): void {
    DownloadManager.instance.clearAll();
    CoverStore.instance.clear();
    HomeCache.instance.clear();
    PlaybackCache.instance.clear();
    FeedRecommender.instance.clear();
    this.store.clearAllData();
    toast('应用数据已清除');
    Nav.home();
  }

  @Builder
  sliderRow(row: SliderRowParams) {
    SettingsSlider({
      title: row.title,
      subtitle: row.subtitle,
      initialValue: row.value,
      min: row.min,
      max: row.max,
      step: row.step,
      kind: row.kind,
      onChanged: row.onChanged
    })
  }

  @Builder
  toggleRow(row: ToggleRowParams) {
    ToggleRow({ title: row.title, subtitle: row.subtitle, isOn: row.value,
      onChange: row.onChanged })
  }

  private loadSourceProxy(id: string): void {
    const setting = this.settings.sourceProxies[id];
    this.proxySourceMode = setting === undefined ? 'follow' : setting.mode;
    this.proxySourceText = setting === undefined ? '' : setting.url;
  }

  private proxyModeLabel(): string {
    if (this.settings.proxyMode === 'direct') {
      return '直连';
    }
    if (this.settings.proxyMode === 'manual') {
      return '手动代理';
    }
    return '自动';
  }

  private proxyModeDesc(): string {
    if (this.settings.proxyMode === 'direct') {
      return '不使用代理，直接连接站源';
    }
    if (this.settings.proxyMode === 'manual') {
      return this.settings.proxyUrl.length > 0 ? this.settings.proxyUrl : '未填写代理地址';
    }
    return '自动读取系统静态代理与环境变量';
  }

  /** 站源显示名：内部 id 保持不变，仅界面使用中文名。 */
  private sourceName(id: string): string {
    const meta = SourceManager.instance.metaOf(id);
    return meta === undefined ? id : meta.name;
  }

  private sourceModeLabel(id: string): string {
    const setting = this.settings.sourceProxies[id];
    if (setting === undefined || setting.mode === 'follow') {
      return '跟随全局';
    }
    if (setting.mode === 'direct') {
      return '直连';
    }
    if (setting.mode === 'manual') {
      return '手动代理';
    }
    return '自动';
  }

  private applyGlobalMode(mode: string): void {
    this.commit((settings) => {
      settings.proxyMode = mode;
    });
    if (mode !== 'manual') {
      this.proxyModeOpen = false;
      this.proxyManualOpen = false;
    }
  }

  private applySourceMode(mode: string): void {
    if (mode === 'follow') {
      this.commit((settings) => {
        settings.sourceProxies[this.proxySourceId] =
          new SourceProxySetting('follow', '');
      });
      this.proxySheetOpen = false;
      return;
    }
    this.proxySourceMode = mode;
    if (mode !== 'manual') {
      this.commit((settings) => {
        settings.sourceProxies[this.proxySourceId] =
          new SourceProxySetting(mode, '');
      });
      this.proxySheetOpen = false;
    }
  }

  private saveSourceProxy(): void {
    this.commit((settings) => {
      settings.sourceProxies[this.proxySourceId] =
        new SourceProxySetting(this.proxySourceMode, this.proxySourceText.trim());
    });
    this.proxySheetOpen = false;
    toast('已保存 ' + this.sourceName(this.proxySourceId) + ' 的代理');
  }

  @Builder
  networkSection() {
    Column() {
      SettingRow({
        title: '连接方式',
        subtitle: this.proxyModeDesc(),
        value: this.proxyModeLabel(),
        onTap: () => {
          this.proxyText = this.settings.proxyUrl;
          this.proxyManualOpen = this.settings.proxyMode === 'manual';
          this.proxyModeOpen = true;
        }
      })
    }
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)

    Text('站源单独设置后，该站源的请求、播放与下载优先使用这里的方式。')
      .fontSize(10)
      .lineHeight(17)
      .fontColor(Theme.colors().secondary)
      .width('100%')
      .padding({ left: 4, right: 4 })

    Column() {
      ForEach(this.store.data.settings.enabledSources, (id: string, index: number) => {
        SettingRow({
          title: this.sourceName(id),
          value: this.sourceModeLabel(id),
          onTap: () => {
            this.proxySourceId = id;
            this.loadSourceProxy(id);
            this.proxySheetOpen = true;
          }
        })
        if (index < this.store.data.settings.enabledSources.length - 1) {
          Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
        }
      }, (id: string) => 'proxyrow' + id + this.sourceModeLabel(id))
    }
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)
    .clip(true)
  }

  @Builder
  proxyOptionRow(label: string, selected: boolean, onTap: () => void) {
    OptionRow({ label: label, selected: selected, onTap: onTap })
  }

  @Builder
  proxyModeDialog() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => {
          this.proxyModeOpen = false;
          this.proxyManualOpen = false;
        })
      Column() {
        Text('连接方式')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().text)
          .width('100%')
          .padding({ left: 20, right: 20, top: 18, bottom: 8 })
        this.proxyOptionRow('自动', this.settings.proxyMode === 'auto', () => {
          this.applyGlobalMode('auto');
        })
        this.proxyOptionRow('直连', this.settings.proxyMode === 'direct', () => {
          this.applyGlobalMode('direct');
        })
        this.proxyOptionRow('手动代理', this.settings.proxyMode === 'manual', () => {
          this.applyGlobalMode('manual');
        })
        if (this.proxyManualOpen || this.settings.proxyMode === 'manual') {
          Row({ space: 8 }) {
            TextInput({ text: this.proxyText, placeholder: 'http://127.0.0.1:7890' })
              .layoutWeight(1)
              .height(40)
              .fontSize(13)
              .fontColor(Theme.colors().text)
              .placeholderColor(Theme.colors().secondary)
              .backgroundColor(Theme.colors().elevated)
              .borderRadius(10)
              .onChange((value: string) => {
                this.proxyText = value;
              })
            Text('保存')
              .fontSize(13)
              .fontColor(Theme.colors().onPrimary)
              .backgroundColor(Theme.colors().primary)
              .borderRadius(10)
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
              .onClick(() => {
                this.commit((settings) => {
                  settings.proxyMode = 'manual';
                  settings.proxyUrl = this.proxyText.trim();
                });
                this.proxyModeOpen = false;
                this.proxyManualOpen = false;
                toast('代理设置已保存');
              })
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 8, bottom: 18 })
        } else {
          Column().height(10)
        }
      }
      .width('100%')
      .backgroundColor(Theme.colors().elevated)
      .borderRadius({ topLeft: 20, topRight: 20 })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  proxySourceDialog() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => {
          this.proxySheetOpen = false;
        })
      Column() {
        Text(this.proxySourceId.length > 0 ? this.sourceName(this.proxySourceId) : '站源代理')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().text)
          .width('100%')
          .padding({ left: 20, right: 20, top: 18, bottom: 8 })
        this.proxyOptionRow('跟随全局', this.proxySourceMode === 'follow', () => {
          this.applySourceMode('follow');
        })
        this.proxyOptionRow('自动', this.proxySourceMode === 'auto', () => {
          this.applySourceMode('auto');
        })
        this.proxyOptionRow('直连', this.proxySourceMode === 'direct', () => {
          this.applySourceMode('direct');
        })
        this.proxyOptionRow('手动代理', this.proxySourceMode === 'manual', () => {
          this.applySourceMode('manual');
        })
        if (this.proxySourceMode === 'manual') {
          Row({ space: 8 }) {
            TextInput({ text: this.proxySourceText, placeholder: 'http://127.0.0.1:7890' })
              .layoutWeight(1)
              .height(40)
              .fontSize(13)
              .fontColor(Theme.colors().text)
              .placeholderColor(Theme.colors().secondary)
              .backgroundColor(Theme.colors().elevated)
              .borderRadius(10)
              .onChange((value: string) => {
                this.proxySourceText = value;
              })
            Text('保存')
              .fontSize(13)
              .fontColor(Theme.colors().onPrimary)
              .backgroundColor(Theme.colors().primary)
              .borderRadius(10)
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
              .onClick(() => {
                this.saveSourceProxy();
              })
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 8, bottom: 18 })
        } else {
          Column().height(10)
        }
      }
      .width('100%')
      .backgroundColor(Theme.colors().elevated)
      .borderRadius({ topLeft: 20, topRight: 20 })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  storageSection() {
    this.sectionTitle('存储与数据')
    Column() {
      this.actionRow(new ActionRowParams('下载目录', this.directoryLabel(), () => {
        this.chooseDownloadDir();
      }))
      Divider().color(Theme.colors().divider).margin({ left: 14 })
      this.actionRow(new ActionRowParams('清除缓存', '封面与首屏快照，可重新生成', () => {
        AlertDialog.show({
          backgroundColor: Theme.colors().card,
          title: '清除缓存',
          message: '将删除封面缓存和首屏快照，不会影响观看记录、追剧与下载。',
          primaryButton: {
            value: '取消',
            action: () => {
            }
          },
          secondaryButton: {
            value: '清除',
            action: () => {
              this.clearCache();
            }
          }
        });
      }))
      Divider().color(Theme.colors().divider).margin({ left: 14 })
      this.choiceRow(new ChoiceRowParams('播放缓存上限',
        '在线播放解密缓存超过上限时自动删除较早文件（1 - 10 GB）',
        this.settings.playbackCacheLimitGb + ' GB', 'playbackCacheLimit',
        this.playbackCacheOptions()))
      Divider().color(Theme.colors().divider).margin({ left: 14 })
      this.actionRow(new ActionRowParams('清除播放缓存',
        '当前 ' + (this.playbackCacheText.length > 0 ? this.playbackCacheText : '0 KB') +
          ' · 仅在线播放数据，不影响下载、封面与观看记录', () => {
          AlertDialog.show({
            backgroundColor: Theme.colors().card,
            title: '清除播放缓存',
            message: '将删除在线播放产生的解密缓存，不会影响已下载的视频、封面与观看记录。',
            primaryButton: {
              value: '取消',
              action: () => {
              }
            },
            secondaryButton: {
              value: '清除',
              fontColor: '#E5484D',
              action: () => {
                const result: string = PlaybackCache.instance.clear();
                this.refreshPlaybackCache();
                toast(result);
              }
            }
          });
        }))
      Divider().color(Theme.colors().divider).margin({ left: 14 })
      this.choiceRow(new ChoiceRowParams('追剧记录数量',
        '每个站源各自的上限，超出时自动删除该站源最早加入的追剧',
        this.followLimitLabel(), 'followLimit', this.followLimitOptions()))
      Divider().color(Theme.colors().divider).margin({ left: 14 })
      this.actionRow(new ActionRowParams('清除追剧数据',
        '共 ' + this.store.data.follows.length + ' 条 · 清除全部站源的追剧记录', () => {
          AlertDialog.show({
            backgroundColor: Theme.colors().card,
            title: '清除追剧数据',
            message: '将删除全部站源的追剧记录（共 ' + this.store.data.follows.length +
              ' 条），不会影响观看记录与下载。',
            primaryButton: {
              value: '取消',
              action: () => {
              }
            },
            secondaryButton: {
              value: '清除',
              fontColor: '#E5484D',
              action: () => {
                this.store.clearFollows();
                toast('已清除追剧数据');
              }
            }
          });
        }))
      Divider().color(Theme.colors().divider).margin({ left: 14 })
      this.actionRow(new ActionRowParams('清除应用数据', '观看记录、追剧、下载与设置，不可恢复', () => {
        AlertDialog.show({
          backgroundColor: Theme.colors().card,
          title: '清除应用数据',
          message: '将删除观看记录、追剧、搜索历史、全部下载文件和设置，且无法恢复。',
          primaryButton: {
            value: '取消',
            action: () => {
            }
          },
          secondaryButton: {
            value: '全部清除',
            fontColor: '#E5484D',
            action: () => {
              this.clearAppData();
            }
          }
        });
      }))
      Divider().color(Theme.colors().divider).margin({ left: 14 })
      this.actionRow(new ActionRowParams('清除观看记录', '不影响追剧与搜索', () => {
        AlertDialog.show({
          backgroundColor: Theme.colors().card,
          title: '清除观看记录',
          message: '确定要删除全部观看记录吗？',
          primaryButton: {
            value: '取消',
            action: () => {
            }
          },
          secondaryButton: {
            value: '清除',
            fontColor: '#E5484D',
            action: () => {
              this.store.clearHistory();
              toast('已清除观看记录');
            }
          }
        });
      }))
      Divider().color(Theme.colors().divider).margin({ left: 14 })
      this.actionRow(new ActionRowParams('清除搜索历史', '共 ' + this.store.data.searches.length + ' 条', () => {
        AlertDialog.show({
          backgroundColor: Theme.colors().card,
          title: '清除搜索历史',
          message: '将删除全部搜索历史，不会影响观看记录与追剧。',
          primaryButton: {
            value: '取消',
            action: () => {
            }
          },
          secondaryButton: {
            value: '清除',
            fontColor: '#E5484D',
            action: () => {
              this.store.clearSearches();
              toast('已清除搜索历史');
            }
          }
        });
      }))
      Divider().color(Theme.colors().divider).margin({ left: 14 })
      this.actionRow(new ActionRowParams('恢复默认设置', '外观与播放偏好恢复初始值', () => {
        AlertDialog.show({
          backgroundColor: Theme.colors().card,
          title: '恢复默认设置',
          message: '外观、播放、下载等偏好将恢复初始值，不会影响观看记录、追剧与下载。',
          primaryButton: {
            value: '取消',
            action: () => {
            }
          },
          secondaryButton: {
            value: '恢复',
            fontColor: '#E5484D',
            action: () => {
              this.commit((settings) => {
                settings.themeMode = 'system';
                settings.themeColor = 'orange';
                settings.pureBlack = false;
                settings.autoNext = true;
                settings.autoPip = true;
                settings.danmaku = true;
                settings.danmakuSpeed = 1;
                settings.danmakuLines = 4;
                settings.danmakuFontSize = 14;
                settings.danmakuColor = '#FFFFFF';
                settings.danmakuOpacity = 1;
                settings.danmakuStroke = 0;
                settings.danmakuShadow = 3;
                settings.danmakuWords = [];
                settings.danmakuMerge = 10;
                settings.defaultSpeed = 1;
                settings.defaultPlayQuality = '';
                settings.defaultDownloadQuality = '';
                settings.downloadConcurrency = 3;
              });
              this.bumpTheme();
              toast('已恢复默认设置');
            }
          }
        });
      }))
    }
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)
    .clip(true)
  }

  @Builder
  actionRow(row: ActionRowParams) {
    SettingRow({ title: row.title, subtitle: row.subtitle, onTap: row.onTap })
  }

  private clearLog(): void {
    Diary.instance.clear();
    this.refreshLog();
    toast('诊断日志已清空');
  }

  private async exportLog(): Promise<void> {
    const context = AppContext.context;
    if (context === undefined) {
      return;
    }
    try {
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      options.newFileNames = ['guoapp-diagnostics-' + Date.now() + '.log'];
      const uris: string[] = await documentPicker.save(options);
      if (uris.length === 0) {
        return;
      }
      const file = fileIo.openSync(uris[0],
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, this.logText);
      } finally {
        fileIo.closeSync(file);
      }
      toast('诊断日志已导出');
    } catch (error) {
      toast('导出诊断日志失败');
    }
  }

  @Builder
  diagnosticsSection() {
    this.sectionTitle('诊断')
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text('最近 ' + Diary.instance.all().length + ' 条运行日志')
          .fontSize(12)
          .fontColor(Theme.colors().secondary)
        Blank()
        Text('刷新')
          .fontSize(12)
          .fontColor(Theme.colors().primary)
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .onClick(() => {
            this.refreshLog();
          })
        Text('导出')
          .fontSize(12)
          .fontColor(Theme.colors().primary)
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .onClick(() => {
            this.exportLog();
          })
        Text('清空')
          .fontSize(12)
          .fontColor('#E5484D')
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .onClick(() => {
            AlertDialog.show({
              backgroundColor: Theme.colors().card,
              title: '清空诊断日志',
              message: '将删除已保存的运行与播放日志，不影响观看数据。',
              primaryButton: {
                value: '取消',
                action: () => {
                }
              },
              secondaryButton: {
                value: '清空',
                fontColor: '#E5484D',
                action: () => {
                  this.clearLog();
                }
              }
            });
          })
      }
      .width('100%')
      Scroll() {
        Text(this.logText.length > 0 ? this.logText : '暂无日志')
          .fontSize(10)
          .lineHeight(16)
          .fontColor(Theme.colors().text)
          .width('100%')
          .copyOption(CopyOptions.LocalDevice)
      }
      .width('100%')
      .height(420)
      .scrollBar(BarState.Auto)
      .align(Alignment.TopStart)
      .padding(10)
      .backgroundColor(Theme.colors().elevated)
      .borderRadius(10)
      Text('日志同时保存在应用沙箱 files/diagnostics.log，可用于播放、下载与异常排查。')
        .fontSize(10)
        .lineHeight(16)
        .fontColor(Theme.colors().secondary)
        .width('100%')
    }
    .padding(14)
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)
  }

  @Builder
  aboutSection() {
    this.sectionTitle('关于')
    Column({ space: 10 }) {
      Row() {
        Text('鸿果短剧')
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().text)
        Blank()
        Text('2.0.13 (HarmonyOS)')
          .fontSize(11)
          .fontColor(Theme.colors().secondary)
      }
      .width('100%')
      Text('鸿蒙原生 ArkTS/ArkUI 实现，播放内核为 HarmonyOS AVPlayer，后台小窗使用系统 PiPWindow 画中画能力。内容来自在线站源，按需加载目录并通过 HLS 实时取流。')
        .fontSize(11)
        .lineHeight(18)
        .fontColor(Theme.colors().secondary)
        .width('100%')
    }
    .padding(14)
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)

    Column() {
      SettingRow({
        title: '开源项目',
        subtitle: '源码、Issue 与版本更新',
        onTap: () => {
          this.openUrl(ProjectInfo.REPO_URL);
        }
      })
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      SettingRow({
        title: '使用条款与免责声明',
        subtitle: '内容来源、版权与使用限制',
        onTap: () => {
          this.openUrl(ProjectInfo.DISCLAIMER_URL);
        }
      })
      Divider().color(Theme.colors().divider).margin({ left: 16, right: 16 })
      SettingRow({
        title: '原项目 guoapp（GPL-3.0）',
        subtitle: '本项目为其 HarmonyOS 移植',
        onTap: () => {
          this.openUrl(ProjectInfo.UPSTREAM_URL);
        }
      })
    }
    .padding({ left: 4, right: 4, top: 2, bottom: 2 })
    .backgroundColor(Theme.colors().card)
    .borderRadius(14)
  }

  /** 用系统浏览器打开外部链接。 */
  private openUrl(url: string): void {
    const context: common.UIAbilityContext | undefined = AppContext.context;
    if (context === undefined) {
      return;
    }
    const want: Want = {
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: url
    };
    context.startAbility(want).catch(() => {
      toast('无法打开浏览器');
    });
  }
}
