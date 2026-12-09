import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { AppContext, AppStorageKeys, AppStore } from '../store/AppStore';
import { Diary } from '../store/Diary';
import { PlayerManager } from '../player/PlayerManager';
import { BackupManager } from '../store/BackupManager';
import { PlaybackCache } from '../source/PlaybackCache';

const DOMAIN: number = 0x0001;
const TAG: string = 'guoapp';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    AppContext.context = this.context;
    AppContext.systemDark =
      this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    AppStorage.setOrCreate(AppStorageKeys.SYSTEM_DARK, AppContext.systemDark);
    this.readPlayParams(want);
    Diary.instance.info('app', 'Ability onCreate');
    hilog.info(DOMAIN, TAG, 'Ability onCreate');
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.readPlayParams(want);
    this.startPendingPlay();
  }

  private readPlayParams(want: Want): void {
    const params: Record<string, Object> | undefined = want.parameters;
    if (params === undefined) {
      return;
    }
    const dramaId: Object | undefined = params['dramaId'];
    if (dramaId !== undefined && dramaId !== null) {
      AppContext.pendingDramaId = dramaId.toString();
      const episode: Object | undefined = params['episode'];
      AppContext.pendingEpisode = episode === undefined ? 1 : Number(episode);
    }
  }

  private async startPendingPlay(): Promise<void> {
    if (AppContext.pendingDramaId.length === 0 || AppContext.context === undefined) {
      return;
    }
    const dramaId: string = AppContext.pendingDramaId;
    const episode: number = AppContext.pendingEpisode;
    AppContext.pendingDramaId = '';
    await AppStore.instance.init(AppContext.context);
    PlayerManager.instance.open(dramaId, episode > 0 ? episode : 1);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    AppContext.windowStage = windowStage;
    try {
      AppContext.mainWindow = windowStage.getMainWindowSync();
      AppContext.mainWindow.setWindowLayoutFullScreen(true).catch(() => {
      });
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'get main window failed');
    }
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'load content failed: %{public}s', JSON.stringify(err));
        return;
      }
      this.startPendingPlay();
    });
  }

  onConfigurationUpdate(config: Configuration): void {
    const dark: boolean =
      config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    AppContext.systemDark = dark;
    // 显式深/浅色时系统颜色被应用覆盖，只有跟随系统时系统深浅色才是有效来源。
    if (AppStore.instance.data.settings.themeMode === 'system') {
      AppStorage.setOrCreate(AppStorageKeys.SYSTEM_DARK, dark);
    }
    AppStore.instance.notify();
  }

  onBackground(): void {
    Diary.instance.info('app', 'Ability onBackground');
    Diary.instance.flush();
    PlayerManager.instance.onAppBackground();
    PlaybackCache.instance.enforceLimit();
    const settings = AppStore.instance.data.settings;
    if (settings.autoBackup && settings.webdavUrl.length > 0) {
      BackupManager.instance.upload(AppStore.instance.exportBackup()).then((result: string) => {
        Diary.instance.info('backup', result);
      });
    }
  }

  onForeground(): void {
    Diary.instance.info('app', 'Ability onForeground');
    PlayerManager.instance.onAppForeground();
    hilog.info(DOMAIN, TAG, 'Ability onForeground');
  }
}
