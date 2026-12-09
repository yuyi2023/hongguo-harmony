import { display, promptAction, uiMaterial } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { Drama, Settings } from '../model/Models';
import { Theme, ThemeColors, Material } from '../model/Theme';
import { AppStorageKeys, AppStore } from '../store/AppStore';
import { AvatarStore } from '../store/AvatarStore';
import { CoverStore } from '../source/CoverStore';
import { SourceManager } from '../source/SourceManager';

const EMPTY_DRAMA: Drama = new Drama('', '', '', '', '', [], 0, '', '', '', '', false,
  ['#FF664F', '#8E2D5B']);

/** 统一的封面模糊判断：限制级模式按剧集所属站源识别，手动开关按全部处理。 */
export function shouldBlurCover(drama: Drama, explore: boolean): boolean {
  const settings: Settings = AppStore.instance.data.settings;
  if (!settings.blurCoversButton) {
    return false;
  }
  const enabled: boolean = AppStorage.get<boolean>(AppStorageKeys.COVER_BLUR_ON) ?? false;
  if (!enabled) {
    return false;
  }
  if (!explore && !settings.blurAllCovers) {
    return false;
  }
  const manual: boolean = AppStorage.get<boolean>(AppStorageKeys.COVER_BLUR_MANUAL) ?? false;
  if (manual) {
    return true;
  }
  if (settings.blurCoversLaunch === 'adult') {
    const sourceId: string = drama.source.length > 0 ? drama.source : drama.sourceId;
    const meta = SourceManager.instance.metaOf(sourceId);
    return meta !== undefined && meta.adult;
  }
  return settings.blurCoversLaunch === 'all';
}

export function toast(message: string): void {
  try {
    promptAction.showToast({ message: message, duration: 1600, bottom: 96 });
  } catch (error) {
    // 忽略提示失败
  }
}

export function formatTime(milliseconds: number): string {
  if (milliseconds <= 0 || !Number.isFinite(milliseconds)) {
    return '00:00';
  }
  const totalSeconds: number = Math.floor(milliseconds / 1000);
  const minutes: number = Math.floor(totalSeconds / 60);
  const seconds: number = totalSeconds % 60;
  return (minutes < 10 ? '0' + minutes : minutes.toString()) + ':' +
    (seconds < 10 ? '0' + seconds : seconds.toString());
}

export function formatDuration(milliseconds: number): string {
  if (milliseconds <= 0) {
    return '--:--';
  }
  const totalSeconds: number = Math.floor(milliseconds / 1000);
  const minutes: number = Math.floor(totalSeconds / 60);
  const seconds: number = totalSeconds % 60;
  return (minutes < 10 ? '0' + minutes : minutes.toString()) + ':' +
    (seconds < 10 ? '0' + seconds : seconds.toString());
}

export function episodeLabel(episode: number): string {
  return '第 ' + episode + ' 集';
}

@Component
export struct CoverArt {
  drama: Drama = EMPTY_DRAMA;
  radius: number = 14;
  big: boolean = false;
  /** 发现页封面：即使关闭「模糊所有界面」也只模糊发现页。 */
  explore: boolean = false;
  @StorageLink(AppStorageKeys.COVER_BLUR_ON) coverBlurOn: boolean = false;
  @State pixelMap: image.PixelMap | undefined = undefined;

  aboutToAppear(): void {
    this.loadCover();
  }

  private shouldBlur(): boolean {
    return shouldBlurCover(this.drama, this.explore);
  }

  private async loadCover(): Promise<void> {
    if (this.drama.cover.length === 0) {
      return;
    }
    this.pixelMap = await CoverStore.instance.load(this.drama.cover,
      SourceManager.instance.coverReferer(this.drama));
  }

  build() {
    Stack({ alignContent: Alignment.BottomStart }) {
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 145,
          colors: [[Theme.posterGradient(this.drama.colors)[0], 0.0],
            [Theme.posterGradient(this.drama.colors)[1], 1.0]]
        })
      if (this.pixelMap !== undefined) {
        Image(this.pixelMap)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .blur(this.shouldBlur() ? 18 : 0)
      } else {
        Column()
          .width(this.big ? 180 : 110)
          .height(this.big ? 180 : 110)
          .borderRadius(this.big ? 90 : 55)
          .backgroundColor('#22FFFFFF')
          .position({ x: this.big ? 150 : 42, y: this.big ? -40 : -26 })
        Column()
          .width(this.big ? 120 : 70)
          .height(this.big ? 120 : 70)
          .borderRadius(this.big ? 60 : 35)
          .backgroundColor('#14FFFFFF')
          .position({ x: this.big ? -28 : -22, y: this.big ? 120 : 90 })
        Text(this.drama.title.substring(0, 1))
          .fontSize(this.big ? 120 : 58)
          .fontWeight(FontWeight.Bold)
          .fontColor('#33FFFFFF')
          .position({ x: this.big ? 24 : 10, y: this.big ? 30 : 8 })
      }
      Column()
        .width('100%')
        .height(this.big ? 150 : 96)
        .position({ x: 0, y: this.big ? 180 : 104 })
        .linearGradient({
          angle: 0,
          colors: [['#A6000000', 0.0], ['#00000000', 1.0]]
        })
      Column({ space: 4 }) {
        Text(this.drama.category)
          .fontSize(this.big ? 12 : 9)
          .fontColor('#CCFFFFFF')
          .letterSpacing(1)
        Text(this.drama.title)
          .fontSize(this.big ? 26 : 15)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.drama.episodes + ' 集')
          .fontSize(this.big ? 12 : 9)
          .fontColor('#B3FFFFFF')
      }
      .alignItems(HorizontalAlign.Start)
      .padding(this.big ? 18 : 10)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .borderRadius(this.radius)
    .clip(true)
  }
}

@Component
export struct PosterCard {
  drama: Drama = EMPTY_DRAMA;
  onOpen: (drama: Drama) => void = () => {
  };
  rank: number = 0;
  compact: boolean = false;
  explore: boolean = false;

  build() {
    Column({ space: this.compact ? 5 : 7 }) {
      Stack({ alignContent: Alignment.TopStart }) {
        CoverArt({ drama: this.drama, radius: 12, explore: this.explore })
          .width('100%')
          .aspectRatio(0.68)
        if (this.rank > 0) {
          Text(this.rank.toString())
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .backgroundColor(this.rank <= 3 ? Theme.colors().primary : '#99000000')
            .borderRadius(6)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .margin(6)
        } else if (this.drama.badge.length > 0) {
          Text(this.drama.badge)
            .fontSize(9)
            .fontColor('#FFFFFF')
            .backgroundColor('#CC000000')
            .borderRadius(5)
            .padding({ left: 5, right: 5, top: 2, bottom: 2 })
            .margin(6)
        }
        if (this.drama.vip) {
          Text('VIP')
            .fontSize(9)
            .fontWeight(FontWeight.Bold)
            .fontColor('#3B2A00')
            .backgroundColor('#F5C451')
            .borderRadius(5)
            .padding({ left: 5, right: 5, top: 2, bottom: 2 })
            .margin(6)
            .align(Alignment.TopEnd)
        }
      }
      .width('100%')

      Text(this.drama.title)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.colors().text)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      if (!this.compact) {
        Text(this.drama.category + ' · ' + this.drama.episodes + '集')
          .fontSize(10)
          .fontColor(Theme.colors().secondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .onClick(() => {
      this.onOpen(this.drama);
    })
  }
}

/** @Consume 的类型占位，避免组件间直接依赖单例。 */
@Component
export struct PillChip {
  @Prop label: string = '';
  @Prop selected: boolean = false;
  onTap: () => void = () => {
  };

  build() {
    Text(this.label)
      .fontSize(13)
      .fontWeight(this.selected ? FontWeight.Bold : FontWeight.Normal)
      .fontColor(this.selected ? Theme.colors().onPrimary : Theme.colors().secondary)
      .backgroundColor(this.selected ? Theme.colors().primary : Theme.colors().elevated)
      .borderRadius(999)
      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
      .onClick(() => {
        this.onTap();
      })
  }
}

@Component
export struct SectionHeader {
  @Prop title: string = '';
  @Prop action: string = '';
  onAction: () => void = () => {
  };

  build() {
    Row() {
      Text(this.title)
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor(Theme.colors().text)
      Blank()
      if (this.action.length > 0) {
        Text(this.action)
          .fontSize(12)
          .fontColor(Theme.colors().secondary)
          .onClick(() => {
            this.onAction();
          })
      }
    }
    .width('100%')
    .padding({ top: 18, bottom: 10 })
  }
}

@Component
export struct EmptyState {
  @Prop title: string = '暂无内容';
  @Prop subtitle: string = '';
  @Prop action: string = '';
  onAction: () => void = () => {
  };

  build() {
    Column({ space: 10 }) {
      Column()
        .width(64)
        .height(64)
        .borderRadius(32)
        .backgroundColor(Theme.colors().elevated)
        .border({ width: 1, color: Theme.colors().divider })
      Text(this.title)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.colors().text)
      if (this.subtitle.length > 0) {
        Text(this.subtitle)
          .fontSize(12)
          .fontColor(Theme.colors().secondary)
          .textAlign(TextAlign.Center)
      }
      if (this.action.length > 0) {
        Text(this.action)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.colors().onPrimary)
          .backgroundColor(Theme.colors().primary)
          .borderRadius(999)
          .padding({ left: 18, right: 18, top: 9, bottom: 9 })
          .margin({ top: 6 })
          .onClick(() => {
            this.onAction();
          })
      }
    }
    .width('100%')
    .padding({ top: 70, bottom: 70 })
    .alignItems(HorizontalAlign.Center)
  }
}

/** 统一悬浮玻璃表面：能用模糊时走通透材质，不支持时回退实色，外观尺寸不变。 */
@Component
export struct GlassSurface {
  @Prop radius: number = 20;
  @Prop shadowOn: boolean = true;
  @Prop tintOn: boolean = true;
  /** 系统材质等级：底栏用最薄，弹层用常规，强度由系统光感设置统一调节。 */
  @Prop blurStyle: BlurStyle = BlurStyle.COMPONENT_REGULAR;
  /** 底栏走系统组件材质：通透度与模糊由系统「沉浸光感」档位统一决定，自身只做极轻染色。 */
  @Prop effectOnly: boolean = false;
  /** 仅当组件位于 Navigation 标题栏 / Tabs 底部 TabBar 作用域内时才启用系统沉浸材质。 */
  @Prop immersive: boolean = false;
  @BuilderParam content: () => void = this.emptyContent;

  @Builder
  emptyContent() {
  }

  build() {
    if (Material.blurSupported()) {
      if (this.effectOnly) {
        if (this.immersive && Material.immersiveSupported()) {
          Stack() {
            if (this.tintOn && !Material.lowCompute()) {
              Image($r('app.media.glass_noise'))
                .width('100%')
                .height('100%')
                .objectFit(ImageFit.None)
                .objectRepeat(ImageRepeat.XY)
                .opacity(Theme.glassNoiseOpacity())
                .hitTestBehavior(HitTestMode.None)
            }
            this.content()
          }
          .width('100%')
          .height('100%')
          .borderRadius(this.radius)
          .clip(true)
          // 沉浸材质：模糊、透光、染色、描边、投影全部由系统按「沉浸光感」档位计算。
          .systemMaterial(new uiMaterial.ImmersiveMaterial({
            style: uiMaterial.ImmersiveStyle.THIN,
            applyShadow: this.shadowOn,
            interactive: !Material.lowCompute(),
            lightEffect: { color: 'rgba(255,255,255,0.18)' }
          }))
        } else {
          Stack() {
            if (this.tintOn) {
              Column()
                .width('100%')
                .height('100%')
                .linearGradient({
                  angle: 180,
                  colors: [[Theme.colors().glassHighlight, 0.0],
                    ['rgba(255,255,255,0.02)', 0.24],
                    ['rgba(255,255,255,0)', 1.0]]
                })
                .hitTestBehavior(HitTestMode.None)
              Image($r('app.media.glass_noise'))
                .width('100%')
                .height('100%')
                .objectFit(ImageFit.None)
                .objectRepeat(ImageRepeat.XY)
                .opacity(Theme.glassNoiseOpacity())
                .hitTestBehavior(HitTestMode.None)
            }
            this.content()
          }
          .width('100%')
          .height('100%')
          .borderRadius(this.radius)
          .backgroundColor(Theme.colors().glass)
          // 旧系统无沉浸材质时的回退：系统模糊材质 + 极轻染色。
          .backgroundBlurStyle(this.blurStyle, {
            colorMode: ThemeColorMode.SYSTEM,
            scale: Theme.glassMaterialScale()
          })
          .border({ width: 1, color: Theme.colors().glassBorder })
          .shadow({
            radius: this.shadowOn ? 24 : 0,
            color: this.shadowOn ? Theme.colors().shadow : '#00000000',
            offsetX: 0,
            offsetY: this.shadowOn ? 10 : 0
          })
          .clip(true)
        }
      } else {
        Stack() {
          if (this.tintOn) {
            Column()
              .width('100%')
              .height('100%')
              .linearGradient({
                angle: 135,
                colors: [[Theme.colors().glassHighlight, 0.0], ['rgba(255,255,255,0.02)', 1.0]]
              })
              .hitTestBehavior(HitTestMode.None)
          }
          this.content()
        }
        .width('100%')
        .height('100%')
        .borderRadius(this.radius)
        .backgroundColor(Theme.colors().glass)
        .backgroundBlurStyle(this.blurStyle)
        .border({ width: 1, color: Theme.colors().glassBorder })
        .shadow({
          radius: this.shadowOn ? 24 : 0,
          color: this.shadowOn ? Theme.colors().shadow : '#00000000',
          offsetX: 0,
          offsetY: this.shadowOn ? 10 : 0
        })
        .clip(true)
      }
    } else {
      Stack() {
        this.content()
      }
      .width('100%')
      .height('100%')
      .borderRadius(this.radius)
      .backgroundColor(Theme.colors().glassSolid)
      .border({ width: 1, color: Theme.colors().glassBorder })
      .shadow({
        radius: this.shadowOn ? 24 : 0,
        color: this.shadowOn ? Theme.colors().shadow : '#00000000',
        offsetX: 0,
        offsetY: this.shadowOn ? 10 : 0
      })
      .clip(true)
    }
  }
}

/** 统一设置/列表行：标题 + 副标题 + 右侧值 + 可选箭头。 */
@Component
export struct SettingRow {
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop value: string = '';
  @Prop chevron: boolean = true;
  @Prop danger: boolean = false;
  onTap: () => void = () => {
  };

  build() {
    Row({ space: 10 }) {
      Column({ space: 3 }) {
        Text(this.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.danger ? Theme.colors().danger : Theme.colors().text)
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(11)
            .lineHeight(16)
            .fontColor(Theme.colors().secondary)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.value.length > 0) {
        Text(this.value)
          .fontSize(12)
          .fontColor(Theme.colors().secondary)
      }
      if (this.chevron) {
        Text('›')
          .fontSize(20)
          .fontColor(Theme.colors().secondary)
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 15, bottom: 15 })
    .onClick(() => {
      this.onTap();
    })
  }
}

/** 统一开关行：标题 + 副标题 + 右侧开关。 */
@Component
export struct ToggleRow {
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop isOn: boolean = false;
  onChange: (value: boolean) => void = () => {
  };

  build() {
    Row({ space: 10 }) {
      Column({ space: 3 }) {
        Text(this.title)
          .fontSize(15)
          .fontColor(Theme.colors().text)
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(11)
            .lineHeight(16)
            .fontColor(Theme.colors().secondary)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.isOn })
        .selectedColor(Theme.colors().primary)
        .onChange((value: boolean) => {
          this.onChange(value);
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
  }
}

/** 统一底部选择单行：文案 + 右侧对勾。 */
@Component
export struct OptionRow {
  @Prop label: string = '';
  @Prop selected: boolean = false;
  onTap: () => void = () => {
  };

  build() {
    Row() {
      Text(this.label)
        .fontSize(15)
        .fontColor(Theme.colors().text)
      Blank()
      if (this.selected) {
        Text('✓')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().primary)
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 16, bottom: 16 })
    .onClick(() => {
      this.onTap();
    })
  }
}

/** 统一主按钮。 */
@Component
export struct PrimaryButton {
  @Prop label: string = '';
  @Prop active: boolean = true;
  onTap: () => void = () => {
  };

  build() {
    Text(this.label)
      .fontSize(15)
      .fontWeight(FontWeight.Medium)
      .fontColor(Theme.colors().onPrimary)
      .backgroundColor(Theme.colors().primary)
      .borderRadius(22)
      .padding({ left: 28, right: 28, top: 12, bottom: 12 })
      .shadow({ radius: 16, color: Theme.colors().glow, offsetX: 0, offsetY: 6 })
      .opacity(this.active ? 1 : 0.5)
      .onClick(() => {
        if (this.active) {
          this.onTap();
        }
      })
  }
}

/** 底部选择面板中的一个选项。 */
export class ChoiceOption {
  label: string;
  value: string;
  /** 可选色点（主题色/弹幕颜色）。 */
  dot: string;

  constructor(label: string, value: string = '', dot: string = '') {
    this.label = label;
    this.value = value;
    this.dot = dot;
  }
}

/**
 * 统一底部选择面板：列表只显示可选项，当前值打勾。
 * 设置页与播放页共用，替代平铺的胶囊/文字选项。
 */
@Component
export struct ChoiceSheet {
  @Prop title: string = '';
  @Prop options: ChoiceOption[] = [];
  @Prop current: string = '';
  onPick: (value: string) => void = () => {
  };
  onClose: () => void = () => {
  };

  aboutToAppear(): void {
    AppStorage.setOrCreate(AppStorageKeys.OVERLAY_OPEN, true);
  }

  aboutToDisappear(): void {
    AppStorage.setOrCreate(AppStorageKeys.OVERLAY_OPEN, false);
  }

  @Builder
  sheetBody() {
    Column() {
      Column()
        .width(36)
        .height(4)
        .borderRadius(2)
        .backgroundColor(Theme.colors().divider)
        .margin({ top: 8 })

      Row() {
        Text(this.title)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().text)
        Blank()
        Text('关闭')
          .fontSize(13)
          .fontColor(Theme.colors().secondary)
          .padding({ left: 12, right: 0, top: 6, bottom: 6 })
          .onClick(() => {
            this.onClose();
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 14, bottom: 10 })

      Scroll() {
        Column() {
          ForEach(this.options, (option: ChoiceOption) => {
            Row({ space: 10 }) {
              if (option.dot.length > 0) {
                Column()
                  .width(16)
                  .height(16)
                  .borderRadius(8)
                  .backgroundColor(option.dot)
              }
              Text(option.label)
                .fontSize(15)
                .fontColor(Theme.colors().text)
              Blank()
              if (option.value === this.current) {
                Text('✓')
                  .fontSize(18)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(Theme.colors().primary)
              }
            }
            .width('100%')
            .padding({ left: 20, right: 20, top: 16, bottom: 16 })
            .onClick(() => {
              this.onPick(option.value);
            })
          }, (option: ChoiceOption) => 'choice' + option.value + ':' + option.label +
            (option.value === this.current ? ':on' : ':off'))
        }
        .width('100%')
      }
      .constraintSize({ maxHeight: 430 })
      .scrollBar(BarState.Off)
      .align(Alignment.Top)

      Column().width('100%').height(14)
    }
    .width('100%')
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')
        .onClick(() => {
          this.onClose();
        })
      if (Material.blurSupported()) {
        Column() {
          this.sheetBody()
        }
        .width('100%')
        .backgroundColor(Theme.colors().glass)
        .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
        .border({ width: 1, color: Theme.colors().glassBorder })
        .borderRadius({ topLeft: Theme.radiusSheet(), topRight: Theme.radiusSheet() })
        .clip(true)
        .shadow({ radius: 28, color: Theme.colors().shadow, offsetX: 0, offsetY: -8 })
      } else {
        Column() {
          this.sheetBody()
        }
        .width('100%')
        .backgroundColor(Theme.colors().card)
        .borderRadius({ topLeft: Theme.radiusSheet(), topRight: Theme.radiusSheet() })
        .clip(true)
        .shadow({ radius: 28, color: Theme.colors().shadow, offsetX: 0, offsetY: -8 })
      }
    }
    .width('100%')
    .height('100%')
    .zIndex(60)
  }
}

/** 交互式方形头像裁剪：双指缩放、拖动取景，确认后写盘。 */
@Component
export struct AvatarCropper {
  uri: string = '';
  cropKey: string = 'draft';
  onDone: (path: string) => void = () => {
  };
  onCancel: () => void = () => {
  };
  @State srcW: number = 0;
  @State srcH: number = 0;
  @State viewSize: number = 280;
  @State zoom: number = 1;
  @State offsetX: number = 0;
  @State offsetY: number = 0;
  @State saving: boolean = false;
  @StorageLink(AppStorageKeys.SHELL_TOP_INSET) safeTop: number = 0;
  private pinchStart: number = 1;
  private panStartX: number = 0;
  private panStartY: number = 0;

  aboutToAppear(): void {
    try {
      const width: number = px2vp(display.getDefaultDisplaySync().width);
      this.viewSize = Math.max(220, Math.min(320, width - 64));
    } catch (error) {
      this.viewSize = 280;
    }
    this.loadInfo();
  }

  private async loadInfo(): Promise<void> {
    const size: number[] = await AvatarStore.imageSize(this.uri);
    this.srcW = size[0];
    this.srcH = size[1];
    this.zoom = 1;
    this.offsetX = 0;
    this.offsetY = 0;
  }

  private baseScale(): number {
    if (this.srcW <= 0 || this.srcH <= 0) {
      return 1;
    }
    return this.viewSize / Math.min(this.srcW, this.srcH);
  }

  private displayWidth(): number {
    return this.srcW * this.baseScale() * this.zoom;
  }

  private displayHeight(): number {
    return this.srcH * this.baseScale() * this.zoom;
  }

  private clampOffsets(): void {
    const maxX: number = Math.max(0, (this.displayWidth() - this.viewSize) / 2);
    const maxY: number = Math.max(0, (this.displayHeight() - this.viewSize) / 2);
    this.offsetX = Math.max(-maxX, Math.min(maxX, this.offsetX));
    this.offsetY = Math.max(-maxY, Math.min(maxY, this.offsetY));
  }

  private async confirm(): Promise<void> {
    if (this.saving || this.srcW <= 0 || this.srcH <= 0) {
      return;
    }
    this.saving = true;
    const factor: number = this.baseScale() * this.zoom;
    const left: number = (this.displayWidth() - this.viewSize) / 2 - this.offsetX;
    const top: number = (this.displayHeight() - this.viewSize) / 2 - this.offsetY;
    const side: number = this.viewSize / factor;
    const path: string = await AvatarStore.saveCrop(this.uri, this.cropKey,
      left / factor, top / factor, side);
    this.saving = false;
    if (path.length === 0) {
      toast('裁剪失败，请重试');
      return;
    }
    this.onDone(path);
  }

  build() {
    Column() {
      Row() {
        Text('取消')
          .fontSize(14)
          .fontColor('#B3FFFFFF')
          .padding({ left: 8, right: 8, top: 8, bottom: 8 })
          .onClick(() => {
            this.onCancel();
          })
        Blank()
        Text('裁剪头像')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
        Blank()
        Text(this.saving ? '保存中…' : '确定')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.colors().primary)
          .padding({ left: 8, right: 8, top: 8, bottom: 8 })
          .opacity(this.saving ? 0.6 : 1)
          .onClick(() => {
            this.confirm();
          })
      }
      .width('100%')
      .height(56)
      .padding({ left: 8, right: 8 })

      Blank()

      Stack({ alignContent: Alignment.Center }) {
        if (this.srcW > 0) {
          Image(AvatarStore.display(this.uri))
            .width(this.displayWidth())
            .height(this.displayHeight())
            .objectFit(ImageFit.Fill)
            .offset({ x: this.offsetX, y: this.offsetY })
            .draggable(false)
        } else {
          Text('正在载入…')
            .fontSize(13)
            .fontColor('#B3FFFFFF')
        }
        Column()
          .width(this.viewSize)
          .height(this.viewSize)
          .border({ width: 2, color: '#FFFFFF' })
          .borderRadius(6)
      }
      .width(this.viewSize)
      .height(this.viewSize)
      .clip(true)
      .backgroundColor('#000000')
      .gesture(
        GestureGroup(GestureMode.Parallel,
          PinchGesture()
            .onActionStart(() => {
              this.pinchStart = this.zoom;
            })
            .onActionUpdate((event: GestureEvent) => {
              this.zoom = Math.max(1, Math.min(3, this.pinchStart * event.scale));
              this.clampOffsets();
            }),
          PanGesture()
            .onActionStart(() => {
              this.panStartX = this.offsetX;
              this.panStartY = this.offsetY;
            })
            .onActionUpdate((event: GestureEvent) => {
              this.offsetX = this.panStartX + event.offsetX;
              this.offsetY = this.panStartY + event.offsetY;
              this.clampOffsets();
            })
        )
      )

      Text('双指缩放 · 拖动调整位置')
        .fontSize(12)
        .fontColor('#B3FFFFFF')
        .margin({ top: 16 })

      Blank()
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0B0C0F')
    .padding({ top: this.safeTop + 10, bottom: 24 })
  }
}

export function colors(): ThemeColors {
  return Theme.colors();
}
