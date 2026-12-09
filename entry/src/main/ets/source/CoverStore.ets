import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppContext } from '../store/AppStore';
import { HttpClient } from './HttpClient';

const TAG: string = 'guoapp-cover';
const CACHE_LIMIT: number = 80;
const COVER_AES_KEY: string = 'f5d965df75336270';
const COVER_AES_IV: string = '97b60394abc2fbe1';
const COVER_XOR_KEY: string = '2019ysapp7527';

/**
 * 封面加载器：用 HTTP 拉取网络图片（可带 Referer），解码为 PixelMap 并缓存。
 * ArkUI 的 Image 组件无法附加自定义请求头，因此统一走这里。
 */
export class CoverStore {
  static readonly instance: CoverStore = new CoverStore();

  /** 取图片地址的站点根，作为 Referer。 */
  static refererOf(url: string): string {
    const mark: number = url.indexOf('://');
    if (mark < 0) {
      return '';
    }
    const slash: number = url.indexOf('/', mark + 3);
    return slash > 0 ? url.substring(0, slash + 1) : url + '/';
  }

  private memory: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();
  private pending: Map<string, Promise<image.PixelMap | undefined>> = new Map<string, Promise<image.PixelMap | undefined>>();

  async load(url: string, referer: string = ''): Promise<image.PixelMap | undefined> {
    const address: string = url.trim();
    if (address.length === 0) {
      return undefined;
    }
    const known: image.PixelMap | undefined = this.memory.get(address);
    if (known !== undefined) {
      return known;
    }
    const running: Promise<image.PixelMap | undefined> | undefined = this.pending.get(address);
    if (running !== undefined) {
      return running;
    }
    const task: Promise<image.PixelMap | undefined> = this.fetchAndDecode(address, referer);
    this.pending.set(address, task);
    try {
      const pixelMap: image.PixelMap | undefined = await task;
      if (pixelMap !== undefined) {
        this.remember(address, pixelMap);
      }
      return pixelMap;
    } finally {
      this.pending.delete(address);
    }
  }

  /** 清空内存与磁盘封面缓存。 */
  clear(): void {
    for (const value of this.memory.values()) {
      try {
        value.release();
      } catch (error) {
      }
    }
    this.memory.clear();
    this.pending.clear();
    const context = AppContext.context;
    if (context === undefined) {
      return;
    }
    const directory: string = context.cacheDir + '/covers';
    try {
      if (fileIo.accessSync(directory)) {
        fileIo.rmdirSync(directory);
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'clear cover cache failed');
    }
  }

  private remember(url: string, pixelMap: image.PixelMap): void {
    if (this.memory.size >= CACHE_LIMIT) {
      const keys: string[] = Array.from(this.memory.keys());
      for (let index = 0; index < keys.length - CACHE_LIMIT + 1; index++) {
        const old: image.PixelMap | undefined = this.memory.get(keys[index]);
        if (old !== undefined) {
          old.release();
        }
        this.memory.delete(keys[index]);
      }
    }
    this.memory.set(url, pixelMap);
  }

  private async fetchAndDecode(url: string, referer: string): Promise<image.PixelMap | undefined> {
    const path: string = this.cachePath(url);
    const cached: ArrayBuffer | undefined = this.readFile(path);
    if (cached !== undefined) {
      const cachedCover: ArrayBuffer = await this.decodeCover(cached);
      const decoded: image.PixelMap | undefined = await this.decode(cachedCover);
      if (decoded !== undefined) {
        if (cachedCover !== cached) {
          this.writeFile(path, cachedCover);
        }
        return decoded;
      }
    }
    const headers: Record<string, string> = {
      'User-Agent': 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 ' +
        '(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1',
      'Accept': 'image/webp,image/jpeg,image/png,image/gif,*/*;q=0.5',
      'Sec-Fetch-Mode': 'no-cors',
      'Sec-Fetch-Dest': 'image'
    };
    if (referer.length > 0) {
      headers['Referer'] = referer;
    }
    let data: ArrayBuffer | undefined = await HttpClient.getBinary(url, headers);
    if (data === undefined && referer.length > 0) {
      const fallback: string = CoverStore.refererOf(url);
      if (fallback.length > 0 && fallback !== referer) {
        headers['Referer'] = fallback;
        data = await HttpClient.getBinary(url, headers);
      }
    }
    if (data === undefined) {
      hilog.warn(0x0001, TAG, 'cover fetch failed: %{public}s referer=%{public}s', url, referer);
      return undefined;
    }
    const cover: ArrayBuffer = await this.decodeCover(data);
    this.writeFile(path, cover);
    const decoded: image.PixelMap | undefined = await this.decode(cover);
    if (decoded === undefined) {
      hilog.warn(0x0001, TAG, 'cover decode failed: %{public}s bytes=%{public}d', url, cover.byteLength);
    }
    return decoded;
  }

  /** 对齐原版 nativeDecodeCover：识别明文图片、XOR 文本封面、AES-CBC 加密封面、XOR 头字节封面。 */
  private async decodeCover(data: ArrayBuffer): Promise<ArrayBuffer> {
    const bytes: Uint8Array = new Uint8Array(data);
    if (CoverStore.isCoverImage(bytes)) {
      return data;
    }
    const text: ArrayBuffer | undefined = this.decodeTextCover(bytes);
    if (text !== undefined) {
      hilog.info(0x0001, TAG, 'cover decoded as text');
      return text;
    }
    const plain: ArrayBuffer | undefined = await this.decodeAesCover(bytes);
    if (plain !== undefined) {
      hilog.info(0x0001, TAG, 'cover decoded as aes');
      return plain;
    }
    const xored: ArrayBuffer | undefined = this.decodeXorCover(bytes);
    if (xored !== undefined) {
      hilog.info(0x0001, TAG, 'cover decoded as xor');
      return xored;
    }
    return data;
  }

  private static isCoverImage(data: Uint8Array): boolean {
    const size: number = data.length;
    if (size >= 8 && data[0] === 0x89 && data[1] === 0x50 && data[2] === 0x4E && data[3] === 0x47 &&
      data[4] === 0x0D && data[5] === 0x0A && data[6] === 0x1A && data[7] === 0x0A) {
      return true;
    }
    if (size >= 3 && data[0] === 0xFF && data[1] === 0xD8 && data[2] === 0xFF) {
      return true;
    }
    if (size >= 6 && data[0] === 0x47 && data[1] === 0x49 && data[2] === 0x46 &&
      data[3] === 0x38 && (data[4] === 0x37 || data[4] === 0x39) && data[5] === 0x61) {
      return true;
    }
    if (size >= 12 && data[0] === 0x52 && data[1] === 0x49 && data[2] === 0x46 && data[3] === 0x46 &&
      data[8] === 0x57 && data[9] === 0x45 && data[10] === 0x42 && data[11] === 0x50) {
      return true;
    }
    if (size >= 16 && data[4] === 0x66 && data[5] === 0x74 && data[6] === 0x79 && data[7] === 0x70) {
      const brand: string = String.fromCharCode(data[8], data[9], data[10], data[11]);
      if (brand === 'avif' || brand === 'avis' || brand === 'heic' || brand === 'heix' ||
        brand === 'hevc' || brand === 'hevx' || brand === 'mif1') {
        return true;
      }
    }
    return false;
  }

  private decodeTextCover(bytes: Uint8Array): ArrayBuffer | undefined {
    if (bytes.length < 16) {
      return undefined;
    }
    const prefix: string = 'data:';
    for (let index = 0; index < prefix.length; index++) {
      if ((bytes[index] ^ 18) !== prefix.charCodeAt(index)) {
        return undefined;
      }
    }
    const decoded: Uint8Array = new Uint8Array(bytes);
    const limit: number = Math.min(4096, decoded.length);
    for (let index = 0; index < limit; index++) {
      decoded[index] ^= 18;
    }
    const text: string = util.TextDecoder.create('utf-8').decodeToString(decoded);
    const comma: number = text.indexOf(',');
    if (comma < 0) {
      return undefined;
    }
    const header: string = text.substring(0, comma).toLowerCase();
    if (!header.startsWith('data:image/') || !header.endsWith(';base64')) {
      return undefined;
    }
    let payload: string = text.substring(comma + 1);
    payload = payload.replace(/[\s]/g, '');
    try {
      const image: Uint8Array = new util.Base64Helper().decodeSync(payload);
      if (CoverStore.isCoverImage(image)) {
        return image.buffer as ArrayBuffer;
      }
    } catch (error) {
    }
    return undefined;
  }

  private async decodeAesCover(bytes: Uint8Array): Promise<ArrayBuffer | undefined> {
    let body: Uint8Array = bytes;
    if (bytes.length > 16 && bytes[0] === 0x53 && bytes[1] === 0x61 && bytes[2] === 0x6C &&
      bytes[3] === 0x74 && bytes[4] === 0x65 && bytes[5] === 0x64 && bytes[6] === 0x5F && bytes[7] === 0x5F) {
      body = bytes.subarray(16);
    }
    if (body.length === 0 || body.length % 16 !== 0) {
      return undefined;
    }
    try {
      const generator: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('AES128');
      const key: cryptoFramework.SymKey = await generator.convertKey({
        data: CoverStore.asciiBytes(COVER_AES_KEY)
      });
      const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher('AES128|CBC|PKCS7');
      const iv: cryptoFramework.IvParamsSpec = {
        algName: 'IvParamsSpec',
        iv: { data: CoverStore.asciiBytes(COVER_AES_IV) }
      };
      await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, key, iv);
      const output: cryptoFramework.DataBlob = await cipher.doFinal({ data: new Uint8Array(body) });
      if (CoverStore.isCoverImage(output.data)) {
        return output.data.buffer as ArrayBuffer;
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'aes cover decode failed: %{public}s', (error as Error).message);
    }
    return undefined;
  }

  private decodeXorCover(bytes: Uint8Array): ArrayBuffer | undefined {
    const plain: Uint8Array = new Uint8Array(bytes);
    const key: Uint8Array = CoverStore.asciiBytes(COVER_XOR_KEY);
    const limit: number = Math.min(100, plain.length);
    for (let index = 0; index < limit; index++) {
      plain[index] ^= key[index % key.length];
    }
    if (CoverStore.isCoverImage(plain)) {
      return plain.buffer as ArrayBuffer;
    }
    return undefined;
  }

  private static asciiBytes(text: string): Uint8Array {
    const bytes: Uint8Array = new Uint8Array(text.length);
    for (let index = 0; index < text.length; index++) {
      bytes[index] = text.charCodeAt(index);
    }
    return bytes;
  }

  private async decode(data: ArrayBuffer): Promise<image.PixelMap | undefined> {
    try {
      const source: image.ImageSource = image.createImageSource(data);
      try {
        const info: image.ImageInfo = await source.getImageInfo();
        const width: number = Math.max(1, info.size.width);
        const height: number = Math.max(1, info.size.height);
        const targetWidth: number = Math.min(360, width);
        const targetHeight: number = Math.max(1, Math.round(height * targetWidth / width));
        const options: image.DecodingOptions = {
          desiredSize: { width: targetWidth, height: targetHeight },
          editable: false
        };
        return await source.createPixelMap(options);
      } finally {
        source.release();
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'decode cover failed: %{public}s', JSON.stringify(error));
      return undefined;
    }
  }

  private cachePath(url: string): string {
    const context = AppContext.context;
    if (context === undefined) {
      return '';
    }
    const directory: string = context.cacheDir + '/covers';
    try {
      if (!fileIo.accessSync(directory)) {
        fileIo.mkdirSync(directory, true);
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'create cover cache failed');
      return '';
    }
    return directory + '/cover-' + this.hash(url) + '.img';
  }

  private readFile(path: string): ArrayBuffer | undefined {
    if (path.length === 0) {
      return undefined;
    }
    let file: fileIo.File | undefined = undefined;
    try {
      file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      const stat: fileIo.Stat = fileIo.statSync(file.fd);
      if (stat.size <= 0) {
        return undefined;
      }
      const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
      fileIo.readSync(file.fd, buffer);
      return buffer;
    } catch (error) {
      return undefined;
    } finally {
      if (file !== undefined) {
        try {
          fileIo.closeSync(file);
        } catch (error) {
          // 忽略关闭失败
        }
      }
    }
  }

  private writeFile(path: string, data: ArrayBuffer): void {
    if (path.length === 0) {
      return;
    }
    let file: fileIo.File | undefined = undefined;
    try {
      file = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      fileIo.writeSync(file.fd, data);
    } catch (error) {
      hilog.warn(0x0001, TAG, 'write cover cache failed');
    } finally {
      if (file !== undefined) {
        try {
          fileIo.closeSync(file);
        } catch (error) {
          // 忽略关闭失败
        }
      }
    }
  }

  private hash(text: string): string {
    let value: number = 2166136261;
    for (let index = 0; index < text.length; index++) {
      value = value ^ text.charCodeAt(index);
      value = Math.imul(value, 16777619);
    }
    const unsigned: number = value >>> 0;
    return unsigned.toString(16) + '-' + text.length;
  }
}
