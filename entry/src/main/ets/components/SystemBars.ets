import { window } from '@kit.ArkUI';
import { ConfigurationConstant } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Theme } from '../model/Theme';
import { AppContext, AppStore } from '../store/AppStore';

/** 统一状态栏 / 底部导航栏配色，使其与当前页面主题一致。 */
export class SystemBars {
  private static appliedColorMode: number = -999;
  private static syncingColorMode: boolean = false;
  private static layoutApplied: boolean = false;

  /** 应用窗口全面屏：内容绘制到手势条区域，系统栏仅作为透明浮层存在。 */
  static ensureLayoutFullScreen(): void {
    if (SystemBars.layoutApplied) {
      return;
    }
    const win: window.Window | undefined = AppContext.mainWindow;
    if (win === undefined) {
      return;
    }
    try {
      win.setWindowLayoutFullScreen(true).then(() => {
        SystemBars.layoutApplied = true;
      }).catch(() => {
      });
    } catch (error) {
      hilog.warn(0x0001, 'guoapp-ui', 'set layout full screen failed');
    }
  }

  /**
   * 把 Ability 的深浅色模式同步为应用设置：
   * 显式深/浅色时强制对应模式，只有「跟随系统」才交还给系统。
   * 这样 TextInput、AlertDialog 等系统组件不会单独跟随系统而与应用主题冲突。
   */
  static syncColorMode(): void {
    const context = AppContext.context;
    if (context === undefined || SystemBars.syncingColorMode) {
      return;
    }
    const mode: string = AppStore.instance.data.settings.themeMode;
    const target: ConfigurationConstant.ColorMode = mode === 'dark' ?
      ConfigurationConstant.ColorMode.COLOR_MODE_DARK :
      (mode === 'light' ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT :
        ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    if (target === SystemBars.appliedColorMode) {
      return;
    }
    // 先记录目标值再调用，避免 setColorMode 同步触发配置变更导致递归。
    SystemBars.syncingColorMode = true;
    SystemBars.appliedColorMode = target;
    try {
      context.setColorMode(target);
      hilog.info(0x0001, 'guoapp-ui', 'color mode applied: %{public}d', target);
    } catch (error) {
      hilog.warn(0x0001, 'guoapp-ui', 'sync color mode failed: %{public}s',
        JSON.stringify(error));
    }
    SystemBars.syncingColorMode = false;
  }

  /** 普通页面：系统栏透明，让画布与悬浮内容延伸到手势区；图标色随深浅色切换。 */
  static apply(): void {
    SystemBars.syncColorMode();
    // 播放页打开时，窗口尺寸/主题变化仍以播放页为准，避免状态栏被页面色覆盖。
    if (AppStorage.get<boolean>('playerVisible') === true) {
      SystemBars.applyPlayer();
      return;
    }
    const win: window.Window | undefined = AppContext.mainWindow;
    if (win === undefined) {
      return;
    }
    SystemBars.ensureLayoutFullScreen();
    const colors = Theme.colors();
    const content: string = colors.dark ? '#FFFFFF' : '#000000';
    try {
      win.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: content,
        navigationBarColor: '#00000000',
        navigationBarContentColor: content
      }).catch(() => {
      });
    } catch (error) {
      hilog.warn(0x0001, 'guoapp-ui', 'apply system bar colors failed');
    }
  }

  /** 发现页：透明系统栏 + 白色图标，让视频延伸到状态栏下方。 */
  static applyFeed(): void {
    SystemBars.ensureLayoutFullScreen();
    const win: window.Window | undefined = AppContext.mainWindow;
    if (win === undefined) {
      return;
    }
    try {
      win.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: '#FFFFFF',
        navigationBarColor: '#00000000',
        navigationBarContentColor: '#FFFFFF'
      }).catch(() => {
      });
    } catch (error) {
      hilog.warn(0x0001, 'guoapp-ui', 'apply feed system bar colors failed');
    }
  }

  /** 播放页：固定黑底 + 白色图标，避免浅色主题下出现状态栏白条。 */
  static applyPlayer(): void {
    const win: window.Window | undefined = AppContext.mainWindow;
    if (win === undefined) {
      return;
    }
    try {
      win.setWindowSystemBarProperties({
        statusBarColor: '#000000',
        statusBarContentColor: '#FFFFFF',
        navigationBarColor: '#000000',
        navigationBarContentColor: '#FFFFFF'
      }).catch(() => {
      });
    } catch (error) {
      hilog.warn(0x0001, 'guoapp-ui', 'apply player system bar colors failed');
    }
  }
}
