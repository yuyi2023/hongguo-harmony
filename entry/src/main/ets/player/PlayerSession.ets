import { avSession } from '@kit.AVSessionKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { Diary } from '../store/Diary';

export interface PlayerSessionHandlers {
  play: () => void;
  pause: () => void;
  stop: () => void;
  next: () => void;
  previous: () => void;
  seek: (time: number) => void;
}

/**
 * 媒体会话与长时任务：锁屏/通知栏控制、后台音频播放。
 * 播放器只关心状态上报，控制命令通过回调回传，避免循环依赖。
 */
export class PlayerSession {
  private session: avSession.AVSession | undefined = undefined;
  private context: common.UIAbilityContext | undefined = undefined;
  private backgroundRunning: boolean = false;
  private ready: boolean = false;
  private onPlay: () => void = () => {};
  private onPause: () => void = () => {};
  private onStop: () => void = () => {};
  private onNext: () => void = () => {};
  private onPrevious: () => void = () => {};
  private onSeek: (time: number) => void = () => {};

  bind(handlers: PlayerSessionHandlers): void {
    this.onPlay = handlers.play;
    this.onPause = handlers.pause;
    this.onStop = handlers.stop;
    this.onNext = handlers.next;
    this.onPrevious = handlers.previous;
    this.onSeek = handlers.seek;
  }

  async ensure(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    if (this.session !== undefined) {
      return;
    }
    try {
      const session: avSession.AVSession = await avSession.createAVSession(
        context, 'guoapp-player', 'video');
      session.on('play', () => {
        this.onPlay();
      });
      session.on('pause', () => {
        this.onPause();
      });
      session.on('stop', () => {
        this.onStop();
      });
      session.on('playNext', () => {
        this.onNext();
      });
      session.on('playPrevious', () => {
        this.onPrevious();
      });
      session.on('seek', (time: number) => {
        this.onSeek(time);
      });
      await session.activate();
      this.session = session;
      Diary.instance.info('player', 'AVSession activated');
    } catch (error) {
      Diary.instance.warn('player', 'AVSession unavailable: ' + JSON.stringify(error));
    }
  }

  async update(title: string, episode: number, playing: boolean,
    positionMs: number, speed: number): Promise<void> {
    const session: avSession.AVSession | undefined = this.session;
    if (session === undefined) {
      return;
    }
    try {
      const metadata: avSession.AVMetadata = {
        assetId: 'guoapp:' + title + ':' + episode,
        title: title,
        artist: '第 ' + episode + ' 集',
        avQueueName: title
      };
      await session.setAVMetadata(metadata);
      const state: avSession.AVPlaybackState = {
        state: playing ? avSession.PlaybackState.PLAYBACK_STATE_PLAY :
          avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
        speed: speed,
        position: {
          elapsedTime: Math.max(0, Math.round(positionMs)),
          updateTime: Date.now()
        }
      };
      await session.setAVPlaybackState(state);
      this.ready = true;
    } catch (error) {
      Diary.instance.warn('player', 'AVSession update failed: ' + JSON.stringify(error));
    }
  }

  /** 只在上报过有效媒体状态后启动长时任务，避免空会话占用后台。 */
  async startBackground(): Promise<void> {
    if (this.backgroundRunning || !this.ready || this.context === undefined) {
      return;
    }
    try {
      const agent: WantAgent = await this.launchAgent();
      await backgroundTaskManager.startBackgroundRunning(this.context,
        backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK, agent);
      this.backgroundRunning = true;
      Diary.instance.info('player', 'background playback started');
    } catch (error) {
      Diary.instance.warn('player', 'background task unavailable: ' + JSON.stringify(error));
    }
  }

  async stopBackground(): Promise<void> {
    if (!this.backgroundRunning || this.context === undefined) {
      return;
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
      Diary.instance.info('player', 'background playback stopped');
    } catch (error) {
      Diary.instance.warn('player', 'background stop failed: ' + JSON.stringify(error));
    }
    this.backgroundRunning = false;
  }

  private async launchAgent(): Promise<WantAgent> {
    const context: common.UIAbilityContext = this.context as common.UIAbilityContext;
    const info: wantAgent.WantAgentInfo = {
      wants: [{
        bundleName: context.abilityInfo.bundleName,
        abilityName: context.abilityInfo.name
      }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    return await wantAgent.getWantAgent(info);
  }

  /** 投屏：系统选择器选好设备后，把当前媒体交给远端播放器。 */
  async cast(uri: string, title: string, episode: number): Promise<boolean> {
    const session: avSession.AVSession | undefined = this.session;
    if (session === undefined || uri.length === 0) {
      return false;
    }
    try {
      const controller: avSession.AVCastController = await session.getAVCastController();
      const item: avSession.AVQueueItem = {
        itemId: episode,
        description: {
          assetId: 'guoapp:' + title + ':' + episode,
          title: title,
          subtitle: '第 ' + episode + ' 集',
          mediaUri: uri,
          mediaType: 'video'
        }
      };
      await controller.prepare(item);
      await controller.start(item);
      Diary.instance.info('player', 'cast started episode=' + episode);
      return true;
    } catch (error) {
      Diary.instance.warn('player', 'cast failed: ' + JSON.stringify(error));
      return false;
    }
  }

  async release(): Promise<void> {
    await this.stopBackground();
    const session: avSession.AVSession | undefined = this.session;
    if (session !== undefined) {
      try {
        await session.deactivate();
        await session.destroy();
      } catch (error) {
        Diary.instance.warn('player', 'AVSession release failed: ' + JSON.stringify(error));
      }
    }
    this.session = undefined;
    this.ready = false;
  }
}
