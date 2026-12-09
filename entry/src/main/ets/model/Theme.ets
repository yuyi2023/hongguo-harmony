import { AppStorageKeys, AppStore } from '../store/AppStore';
import { deviceInfo } from '@kit.BasicServicesKit';
import { uiMaterial } from '@kit.ArkUI';

export class ThemeColors {
  dark: boolean;
  bg: string;
  surface: string;
  card: string;
  elevated: string;
  text: string;
  secondary: string;
  divider: string;
  primary: string;
  primarySoft: string;
  onPrimary: string;
  danger: string;
  pip: string;
  /** 悬浮材质的半透明填充。 */
  glass: string;
  /** 系统组件材质上只叠极轻的一层染色，透光程度交给系统「沉浸光感」。 */
  glassTint: string;
  /** 设备不支持模糊时的实色回退。 */
  glassSolid: string;
  glassBorder: string;
  glassHighlight: string;
  glow: string;
  accentText: string;
  shadow: string;
  /** 选中胶囊底色：浅色白胶囊、深色 10% 白。 */
  selectedCapsule: string;
  /** 底栏未选中文字/图标：浅色纯黑、深色纯白。 */
  barText: string;

  constructor(dark: boolean, bg: string, surface: string, card: string, elevated: string,
    text: string, secondary: string, divider: string, primary: string, primarySoft: string,
    onPrimary: string, danger: string) {
    this.dark = dark;
    this.bg = bg;
    this.surface = surface;
    this.card = card;
    this.elevated = elevated;
    this.text = text;
    this.secondary = secondary;
    this.divider = divider;
    this.primary = primary;
    this.primarySoft = primarySoft;
    this.onPrimary = onPrimary;
    this.danger = danger;
    this.pip = '#000000';
    // 玻璃自身染色保持很轻，透明度交给系统材质决定，确保能透出下层画面。
    this.glass = dark ? 'rgba(16,18,24,0.15)' : 'rgba(255,255,255,0.26)';
    this.glassTint = dark ? 'rgba(0,0,0,0.06)' : 'rgba(255,255,255,0.06)';
    this.glassSolid = dark ? '#15171C' : '#F3F4F6';
    this.glassBorder = dark ? 'rgba(255,255,255,0.10)' : 'rgba(255,255,255,0.32)';
    this.glassHighlight = dark ? 'rgba(255,255,255,0.02)' : 'rgba(255,255,255,0.05)';
    this.glow = dark ? 'rgba(255,120,90,0.30)' : 'rgba(255,138,92,0.35)';
    this.accentText = dark ? Theme.lighten(primary, 1.18) : Theme.darken(primary, 0.78);
    this.shadow = dark ? 'rgba(0,0,0,0.55)' : 'rgba(17,24,39,0.12)';
    this.selectedCapsule = dark ? 'rgba(255,255,255,0.10)' : 'rgba(255,255,255,0.85)';
    this.barText = dark ? '#FFFFFF' : '#000000';
  }
}

/** 模糊材质能力探测：低版本或能力缺失时统一回退为实色表面。 */
export class Material {
  private static blurCached: boolean | undefined = undefined;
  private static immersiveCached: boolean | undefined = undefined;
  private static lowCached: boolean | undefined = undefined;

  static blurSupported(): boolean {
    if (Material.blurCached === undefined) {
      try {
        Material.blurCached = deviceInfo.sdkApiVersion >= 11;
      } catch (error) {
        Material.blurCached = false;
      }
    }
    return Material.blurCached;
  }

  /** API 26 起的系统沉浸材质：透光与模糊由系统「沉浸光感」档位决定。 */
  static immersiveSupported(): boolean {
    if (Material.immersiveCached === undefined) {
      let supported: boolean = false;
      try {
        supported = deviceInfo.sdkApiVersion >= 26 && uiMaterial.isImmersiveMaterialSupported();
      } catch (error) {
        supported = false;
      }
      Material.immersiveCached = supported;
    }
    return Material.immersiveCached;
  }

  /** 低算力设备：关闭噪点/交互形变等附加效果，材质本身交给系统自适应降级。 */
  static lowCompute(): boolean {
    if (Material.lowCached === undefined) {
      try {
        Material.lowCached = Material.immersiveSupported() &&
          uiMaterial.getGlobalMaterialLevel() === uiMaterial.MaterialLevel.SMOOTH;
      } catch (error) {
        Material.lowCached = false;
      }
    }
    return Material.lowCached;
  }
}

export class Theme {
  static accentColors(): string[][] {
    return [
      ['orange', '#FF664F', '暖橙'],
      ['rose', '#C25485', '玫红'],
      ['amber', '#B37000', '琥珀'],
      ['teal', '#009C84', '青绿'],
      ['blue', '#0089D0', '海蓝'],
      ['violet', '#7970D5', '蓝紫']
    ];
  }

  static accent(name: string): string {
    const row: string[] | undefined = Theme.accentColors().find((item: string[]) => item[0] === name);
    return row === undefined ? '#FF664F' : row[1];
  }

  static isDark(): boolean {
    const mode: string = AppStore.instance.data.settings.themeMode;
    if (mode === 'dark') {
      return true;
    }
    if (mode === 'light') {
      return false;
    }
    return AppStorage.get<boolean>(AppStorageKeys.SYSTEM_DARK) ?? false;
  }

  static colors(): ThemeColors {
    const dark: boolean = Theme.isDark();
    const pure: boolean = AppStore.instance.data.settings.pureBlack && dark;
    const accent: string = Theme.accent(AppStore.instance.data.settings.themeColor);
    const soft: string = '#26' + accent.substring(1);
    if (dark) {
      return new ThemeColors(true,
        pure ? '#000000' : '#0B0C0F',
        pure ? '#0A0A0A' : '#14161B',
        pure ? '#111111' : '#1A1D23',
        pure ? '#1C1C1C' : '#24272E',
        '#F4F5F7', '#979DA8', '#2A2E36', accent, soft, '#FFFFFF', '#FF5A5F');
    }
    return new ThemeColors(false, '#F6F7F9', '#FFFFFF', '#FFFFFF', '#EFF1F5',
      '#171A1F', '#6B7280', '#E4E7EC', accent, soft, '#FFFFFF', '#E5484D');
  }

  static radiusCard(): number {
    return 16;
  }

  static radiusLarge(): number {
    return 20;
  }

  static radiusSheet(): number {
    return 28;
  }

  static radiusBar(): number {
    return 28;
  }

  static radiusImage(): number {
    return 14;
  }

  static spacePage(): number {
    return 16;
  }

  static spaceSection(): number {
    return 24;
  }

  static spaceCard(): number {
    return 16;
  }

  static gapCard(): number {
    return 12;
  }

  static durationFast(): number {
    return 120;
  }

  static durationBase(): number {
    return 180;
  }

  static durationEmphasis(): number {
    return 260;
  }

  static barMargin(): number {
    return 10;
  }

  /**
   * 参考图实测（1280×2832）：底栏 982×167px，占屏宽 76.7%、高占屏宽 13.0%，
   * 离屏底 99px（7.7% 屏宽）。下列数值按屏宽等比换算，宽屏沿用侧栏不受影响。
   */
  static barWidth(screenWidth: number): number {
    return screenWidth * 0.767;
  }

  static barHeightFor(screenWidth: number): number {
    return Math.max(44, Math.min(56, screenWidth * 0.13));
  }

  static barGap(screenWidth: number): number {
    return Math.max(24, Math.min(36, screenWidth * 0.077));
  }

  /** 参考图图标约 60px（18.5vp）。 */
  static barIconFor(screenWidth: number): number {
    return Math.max(17, Math.min(21, Theme.barHeightFor(screenWidth) * 0.36));
  }

  /** 参考图文字约 35px（11vp）。 */
  static barFontFor(screenWidth: number): number {
    return Math.max(10, Math.min(12, screenWidth * 0.028));
  }

  /**
   * 系统材质基础倍率。真正的模糊与透光由「沉浸光感」档位（强/均衡/弱）决定，
   * 这里不再传固定 radius / 饱和度 / 染色，避免三档观感完全一致。
   */
  static glassMaterialScale(): number {
    return 1;
  }

  static glassNoiseOpacity(): number {
    return 0.08;
  }

  static barHeight(): number {
    return 56;
  }

  static barBottomGap(): number {
    return 10;
  }

  static barItemHeight(): number {
    return 48;
  }

  static barItemRadius(): number {
    return 24;
  }

  static barIcon(): number {
    return 20;
  }

  static barFont(): number {
    return 10;
  }

  static barMaxWidth(): number {
    return 520;
  }

  static railWidth(): number {
    return 56;
  }

  static railItemWidth(): number {
    return 46;
  }

  static railItemHeight(): number {
    return 44;
  }

  static railIcon(): number {
    return 18;
  }

  static railFont(): number {
    return 9.5;
  }

  /** 悬浮底栏占用的总高度，页面据此在列表底部留白。 */
  static barSpace(safeBottom: number, screenWidth: number): number {
    return Theme.barHeightFor(screenWidth) + Theme.barGap(screenWidth) + safeBottom + 10;
  }

  /** 未拿到真实安全区前的底部默认留白，页面首帧不遮内容。 */
  static defaultBarSpace(): number {
    return 92;
  }

  /** 按比例加深/提亮 6 位十六进制色，用于小字号强调色与深色高光。 */
  static shade(hex: string, factor: number): string {
    if (hex.length !== 7 || hex.substring(0, 1) !== '#') {
      return hex;
    }
    const r: number = Math.max(0, Math.min(255, Math.round(parseInt(hex.substring(1, 3), 16) * factor)));
    const g: number = Math.max(0, Math.min(255, Math.round(parseInt(hex.substring(3, 5), 16) * factor)));
    const b: number = Math.max(0, Math.min(255, Math.round(parseInt(hex.substring(5, 7), 16) * factor)));
    return '#' + (r < 16 ? '0' : '') + r.toString(16) + (g < 16 ? '0' : '') + g.toString(16) +
      (b < 16 ? '0' : '') + b.toString(16);
  }

  static darken(hex: string, factor: number): string {
    return Theme.shade(hex, factor);
  }

  static lighten(hex: string, factor: number): string {
    return Theme.shade(hex, factor);
  }

  static radiusPill(): number {
    return 999;
  }

  /** 封面兜底渐变：用剧集自带配色，保持与移动端一致的“海报感”。 */
  static posterGradient(colors: string[]): string[] {
    if (colors.length >= 2) {
      return [colors[0], colors[1]];
    }
    return ['#FF664F', '#8E2D5B'];
  }
}
