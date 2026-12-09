import { fileIo, picker } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppContext } from './AppStore';

/** 头像选择、居中方形裁剪并保存到应用沙箱，保证重启后仍可读取。 */
export class AvatarStore {
  static display(path: string): string {
    if (path.length === 0) {
      return '';
    }
    if (path.indexOf('file://') === 0) {
      return path;
    }
    if (path.indexOf('/') === 0) {
      return 'file://' + path;
    }
    return path;
  }

  /** 选择一张图片，返回相册 uri 供交互式裁剪；取消返回空串。 */
  static async pickImage(): Promise<string> {
    try {
      const photoPicker: picker.PhotoViewPicker = new picker.PhotoViewPicker();
      const options: picker.PhotoSelectOptions = new picker.PhotoSelectOptions();
      options.maxSelectNumber = 1;
      options.MIMEType = picker.PhotoViewMIMETypes.IMAGE_TYPE;
      const result: picker.PhotoSelectResult = await photoPicker.select(options);
      if (result.photoUris.length === 0) {
        return '';
      }
      return AvatarStore.copyToCache(result.photoUris[0]);
    } catch (error) {
      return '';
    }
  }

  /** 把相册/相机返回的临时 uri 复制进沙箱，后续裁剪与显示都使用稳定的本地路径。 */
  private static copyToCache(uri: string): string {
    const context = AppContext.context;
    if (context === undefined) {
      return uri;
    }
    let src: fileIo.File | undefined = undefined;
    try {
      const target: string = context.filesDir + '/avatar_src_' + Date.now() + '.jpg';
      src = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      fileIo.copyFileSync(src.fd, target);
      return target;
    } catch (error) {
      return uri;
    } finally {
      if (src !== undefined) {
        fileIo.closeSync(src);
      }
    }
  }

  /** 读取源图宽高（像素），失败返回 [0, 0]。 */
  static async imageSize(uri: string): Promise<number[]> {
    let source: image.ImageSource | undefined = undefined;
    try {
      source = image.createImageSource(uri);
      if (source === undefined) {
        return [0, 0];
      }
      const info: image.ImageInfo = await source.getImageInfo();
      return [info.size.width, info.size.height];
    } catch (error) {
      return [0, 0];
    } finally {
      if (source !== undefined) {
        source.release();
      }
    }
  }

  /**
   * 按裁剪框换算出的源图像素区域保存为 512x512 JPEG。
   * sx/sy/side 均为源图像素坐标，会自动收敛到图片边界内。
   */
  static async saveCrop(uri: string, key: string, sx: number, sy: number,
    side: number): Promise<string> {
    const context = AppContext.context;
    if (context === undefined) {
      return '';
    }
    let source: image.ImageSource | undefined = undefined;
    try {
      source = image.createImageSource(uri);
      if (source === undefined) {
        return '';
      }
      const info: image.ImageInfo = await source.getImageInfo();
      const width: number = info.size.width;
      const height: number = info.size.height;
      if (width <= 0 || height <= 0) {
        return '';
      }
      const safeSide: number = Math.max(1, Math.min(side, Math.min(width, height)));
      const x: number = Math.max(0, Math.min(width - safeSide, Math.round(sx)));
      const y: number = Math.max(0, Math.min(height - safeSide, Math.round(sy)));
      const region: image.Region = {
        x: x,
        y: y,
        size: { width: Math.round(safeSide), height: Math.round(safeSide) }
      };
      // 只指定裁剪区域，按源图分辨率取出；随后单独缩放到 512×512。
      // 同时传 desiredRegion + desiredSize 时系统可能先缩放再裁剪或先降采样，
      // 导致保存区域与取景框错位，这里分开两步执行保证所见即所得。
      const pixels: image.PixelMap = await source.createPixelMap({ desiredRegion: region });
      const cropped: image.ImageInfo = await pixels.getImageInfo();
      const cropW: number = Math.max(1, cropped.size.width);
      const cropH: number = Math.max(1, cropped.size.height);
      await pixels.scale(512 / cropW, 512 / cropH);
      const packer: image.ImagePacker = image.createImagePacker();
      let target: string = '';
      try {
        const data: ArrayBuffer = await packer.packToData(pixels,
          { format: 'image/jpeg', quality: 90 });
        // 文件名带时间戳：每次裁剪都产生新路径，Image 不会命中旧文件缓存。
        target = context.filesDir + '/avatar_' + key + '_' + Date.now() + '.jpg';
        const file = fileIo.openSync(target,
          fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
        try {
          fileIo.writeSync(file.fd, data);
        } finally {
          fileIo.closeSync(file);
        }
      } finally {
        pixels.release();
        packer.release();
      }
      return target;
    } catch (error) {
      hilog.error(0x0001, 'guoapp', 'avatar crop failed: %{public}s', (error as Error).message);
      return '';
    } finally {
      if (source !== undefined) {
        source.release();
      }
    }
  }

  /** 新增用户时把 draft 头像重命名成最终用户 id 对应的文件。 */
  static persistDraft(path: string, profileId: string): string {
    const context = AppContext.context;
    if (path.length === 0 || context === undefined) {
      return path;
    }
    const target: string = context.filesDir + '/avatar_' + profileId + '.jpg';
    if (path === target) {
      return target;
    }
    try {
      fileIo.copyFileSync(path, target);
      return target;
    } catch (error) {
      return path;
    }
  }
}
