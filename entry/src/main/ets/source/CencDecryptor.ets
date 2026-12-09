import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppContext } from '../store/AppStore';
import { PlaybackCache } from './PlaybackCache';

const TAG: string = 'guoapp-cenc';
const LAYOUT_ERROR: string = '加密视频的文件结构无法识别';
const MAX_VIDEO_BYTES: number = 64 * 1024 * 1024;

class Mp4Box {
  kind: string;
  start: number;
  body: number;
  end: number;

  constructor(kind: string, start: number, body: number, end: number) {
    this.kind = kind;
    this.start = start;
    this.body = body;
    this.end = end;
  }
}

class CencSample {
  offset: number = 0;
  size: number = 0;
  iv: Uint8Array = new Uint8Array(16);
  spans: number[] = [];
}

class CencLayout {
  key: Uint8Array;
  start: number;
  moov: Uint8Array;
  total: number;
  samples: CencSample[] = [];

  constructor(key: Uint8Array, start: number, moov: Uint8Array, total: number) {
    this.key = key;
    this.start = start;
    this.moov = moov;
    this.total = total;
  }
}

function readU16(data: Uint8Array, offset: number): number {
  return (data[offset] << 8) | data[offset + 1];
}

function readU32(data: Uint8Array, offset: number): number {
  return ((data[offset] << 24) | (data[offset + 1] << 16) |
    (data[offset + 2] << 8) | data[offset + 3]) >>> 0;
}

function readU64(data: Uint8Array, offset: number): number {
  return readU32(data, offset) * 4294967296 + readU32(data, offset + 4);
}

function writeU32(data: Uint8Array, offset: number, value: number): void {
  data[offset] = (value >>> 24) & 0xff;
  data[offset + 1] = (value >>> 16) & 0xff;
  data[offset + 2] = (value >>> 8) & 0xff;
  data[offset + 3] = value & 0xff;
}

function boxKind(data: Uint8Array, offset: number): string {
  return String.fromCharCode(data[offset], data[offset + 1], data[offset + 2], data[offset + 3]);
}

function mp4Boxes(data: Uint8Array, start: number, end: number): Mp4Box[] {
  const boxes: Mp4Box[] = [];
  let cursor = start;
  while (cursor < end) {
    if (end - cursor < 8) {
      throw new Error(LAYOUT_ERROR);
    }
    let size = readU32(data, cursor);
    let head = 8;
    if (size === 1) {
      if (end - cursor < 16) {
        throw new Error(LAYOUT_ERROR);
      }
      size = readU64(data, cursor + 8);
      head = 16;
    } else if (size === 0) {
      size = end - cursor;
    }
    if (size < head || size > end - cursor) {
      throw new Error(LAYOUT_ERROR);
    }
    boxes.push(new Mp4Box(boxKind(data, cursor + 4), cursor, cursor + head, cursor + size));
    cursor += size;
  }
  return boxes;
}

function mp4Child(data: Uint8Array, start: number, end: number, kind: string): Mp4Box | undefined {
  const boxes: Mp4Box[] = mp4Boxes(data, start, end);
  for (const box of boxes) {
    if (box.kind === kind) {
      return box;
    }
  }
  return undefined;
}

function mp4Table(data: Uint8Array, box: Mp4Box, skip: number, width: number): Uint8Array {
  if (box.end - box.body < skip + 4) {
    throw new Error(LAYOUT_ERROR);
  }
  const count = readU32(data, box.body + skip);
  const rows = data.subarray(box.body + skip + 4, box.end);
  if (count < 0 || (width > 0 && count > Math.floor(rows.length / width))) {
    throw new Error(LAYOUT_ERROR);
  }
  return rows;
}

function trackSamples(moov: Uint8Array, track: Mp4Box): CencSample[] {
  let table: Mp4Box = track;
  const path: string[] = ['mdia', 'minf', 'stbl'];
  for (const kind of path) {
    const child: Mp4Box | undefined = mp4Child(moov, table.body, table.end, kind);
    if (child === undefined) {
      throw new Error(LAYOUT_ERROR);
    }
    table = child;
  }
  const description: Mp4Box | undefined = mp4Child(moov, table.body, table.end, 'stsd');
  if (description === undefined || description.end - description.body < 8) {
    throw new Error(LAYOUT_ERROR);
  }
  const entries: Mp4Box[] = mp4Boxes(moov, description.body + 8, description.end);
  if (entries.length === 0) {
    throw new Error(LAYOUT_ERROR);
  }
  const entry: Mp4Box = entries[0];
  const fixed: number = entry.kind === 'encv' ? 78 : (entry.kind === 'enca' ? 28 : 0);
  if (fixed === 0) {
    return [];
  }
  if (entries.length !== 1 || entry.end - entry.body < fixed) {
    throw new Error(LAYOUT_ERROR);
  }
  const protection: Mp4Box | undefined = mp4Child(moov, entry.body + fixed, entry.end, 'sinf');
  if (protection === undefined) {
    throw new Error(LAYOUT_ERROR);
  }
  const format: Mp4Box | undefined = mp4Child(moov, protection.body, protection.end, 'frma');
  const scheme: Mp4Box | undefined = mp4Child(moov, protection.body, protection.end, 'schm');
  const information: Mp4Box | undefined = mp4Child(moov, protection.body, protection.end, 'schi');
  if (format === undefined || scheme === undefined || information === undefined ||
    format.end - format.body < 4 || scheme.end - scheme.body < 8) {
    throw new Error(LAYOUT_ERROR);
  }
  const schemeName: string = boxKind(moov, scheme.body + 4);
  if (schemeName !== 'cenc') {
    throw new Error('视频用了暂不支持的加密方式 ' + schemeName);
  }
  const encryption: Mp4Box | undefined = mp4Child(moov, information.body, information.end, 'tenc');
  if (encryption === undefined || encryption.end - encryption.body < 24) {
    throw new Error(LAYOUT_ERROR);
  }
  const vector: number = moov[encryption.body + 7];
  if (vector !== 8 && vector !== 16) {
    throw new Error(LAYOUT_ERROR);
  }
  const boxes: Map<string, Mp4Box> = new Map<string, Mp4Box>();
  const children: Mp4Box[] = mp4Boxes(moov, table.body, table.end);
  for (const child of children) {
    boxes.set(child.kind, child);
  }
  const sizes: Mp4Box | undefined = boxes.get('stsz');
  const runs: Mp4Box | undefined = boxes.get('stsc');
  const auxiliary: Mp4Box | undefined = boxes.get('senc');
  if (sizes === undefined || runs === undefined || auxiliary === undefined ||
    sizes.end - sizes.body < 12 || auxiliary.end - auxiliary.body < 8) {
    throw new Error(LAYOUT_ERROR);
  }
  const uniform: number = readU32(moov, sizes.body + 4);
  const sizeRows: Uint8Array = mp4Table(moov, sizes, 8, 0);
  const runRows: Uint8Array = mp4Table(moov, runs, 4, 12);
  let offsets: Mp4Box | undefined = boxes.get('stco');
  let wide: number = 4;
  const large: Mp4Box | undefined = boxes.get('co64');
  if (large !== undefined) {
    offsets = large;
    wide = 8;
  }
  if (offsets === undefined) {
    throw new Error(LAYOUT_ERROR);
  }
  const offsetRows: Uint8Array = mp4Table(moov, offsets, 4, wide);
  const chunkCount: number = readU32(moov, offsets.body + 4);
  const count: number = uniform === 0 ? readU32(moov, sizes.body + 8) : readU32(moov, sizes.body + 8);
  if (uniform === 0 && count > Math.floor(sizeRows.length / 4)) {
    throw new Error(LAYOUT_ERROR);
  }
  const runCount: number = readU32(moov, runs.body + 4);
  const subsamples: boolean = (moov[auxiliary.body + 3] & 2) !== 0;
  const auxiliaryCount: number = readU32(moov, auxiliary.body + 4);
  if (auxiliaryCount !== count) {
    throw new Error(LAYOUT_ERROR);
  }
  let auxiliaryRows: Uint8Array = mp4Table(moov, auxiliary, 4, 0);
  // mp4Table 已经跳过了 count，需要按剩余字节继续读取。
  const samples: CencSample[] = [];
  let run: number = 0;
  for (let chunk = 0; chunk < chunkCount && samples.length < count; chunk++) {
    while (run + 1 < runCount && readU32(runRows, (run + 1) * 12) <= chunk + 1) {
      run++;
    }
    if (runCount === 0) {
      throw new Error(LAYOUT_ERROR);
    }
    let offset: number = wide === 8 ? readU64(offsetRows, chunk * wide) : readU32(offsetRows, chunk * wide);
    const perChunk: number = readU32(runRows, run * 12 + 4);
    for (let index = 0; index < perChunk && samples.length < count; index++) {
      const sample: CencSample = new CencSample();
      sample.offset = offset;
      sample.size = uniform !== 0 ? uniform : readU32(sizeRows, samples.length * 4);
      if (auxiliaryRows.length < vector) {
        throw new Error(LAYOUT_ERROR);
      }
      sample.iv.set(auxiliaryRows.subarray(0, vector));
      auxiliaryRows = auxiliaryRows.subarray(vector);
      if (subsamples) {
        if (auxiliaryRows.length < 2) {
          throw new Error(LAYOUT_ERROR);
        }
        const spans: number = readU16(auxiliaryRows, 0);
        auxiliaryRows = auxiliaryRows.subarray(2);
        if (auxiliaryRows.length < spans * 6) {
          throw new Error(LAYOUT_ERROR);
        }
        for (let span = 0; span < spans; span++) {
          sample.spans.push(readU16(auxiliaryRows, 0));
          sample.spans.push(readU32(auxiliaryRows, 2));
          auxiliaryRows = auxiliaryRows.subarray(6);
        }
      } else {
        sample.spans.push(0);
        sample.spans.push(sample.size);
      }
      samples.push(sample);
      offset += sample.size;
    }
  }
  if (samples.length !== count) {
    throw new Error(LAYOUT_ERROR);
  }
  moov.set(moov.subarray(format.body, format.body + 4), entry.start + 4);
  const freeKinds: string[] = ['senc', 'saiz', 'saio'];
  for (const kind of freeKinds) {
    const box: Mp4Box | undefined = boxes.get(kind);
    if (box !== undefined) {
      const free: Uint8Array = new Uint8Array(4);
      free[0] = 0x66;
      free[1] = 0x72;
      free[2] = 0x65;
      free[3] = 0x65;
      moov.set(free, box.start + 4);
    }
  }
  const freeProtection: Uint8Array = new Uint8Array([0x66, 0x72, 0x65, 0x65]);
  moov.set(freeProtection, protection.start + 4);
  return samples;
}

function buildLayout(moov: Uint8Array, start: number, total: number, key: Uint8Array): CencLayout {
  if (key.length !== 16 && key.length !== 32) {
    throw new Error('视频解密密钥无效');
  }
  const boxes: Mp4Box[] = mp4Boxes(moov, 0, moov.length);
  if (boxes.length !== 1 || boxes[0].kind !== 'moov') {
    throw new Error(LAYOUT_ERROR);
  }
  const tracks: Mp4Box[] = mp4Boxes(moov, boxes[0].body, boxes[0].end);
  const layout: CencLayout = new CencLayout(key, start, moov, total);
  for (const track of tracks) {
    if (track.kind !== 'trak') {
      continue;
    }
    const samples: CencSample[] = trackSamples(moov, track);
    for (const sample of samples) {
      layout.samples.push(sample);
    }
  }
  if (layout.samples.length === 0) {
    throw new Error(LAYOUT_ERROR);
  }
  layout.samples.sort((left: CencSample, right: CencSample) => left.offset - right.offset);
  return layout;
}

function keystream(sample: CencSample, position: number, data: Uint8Array, key: Uint8Array): void {
  const iv: Uint8Array = new Uint8Array(16);
  iv.set(sample.iv);
  const blocks: number = Math.floor(position / 16);
  const high: number = readU32(iv, 8);
  const low: number = readU32(iv, 12);
  const summed: number = low + blocks;
  writeU32(iv, 12, summed >>> 0);
  const carry: number = Math.floor(summed / 4294967296);
  if (carry > 0) {
    writeU32(iv, 8, (high + carry) >>> 0);
  }
  const name: string = key.length === 32 ? 'AES256' : 'AES128';
  const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher(name + '|CTR');
  const generator: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator(name);
  const symKey: cryptoFramework.SymKey = generator.convertKeySync({ data: key });
  cipher.initSync(cryptoFramework.CryptoMode.DECRYPT_MODE, symKey,
    { algName: 'IvParamsSpec', iv: { data: iv } } as cryptoFramework.IvParamsSpec);
  const skip: number = position % 16;
  if (skip > 0) {
    cipher.updateSync({ data: new Uint8Array(skip) });
  }
  const output: cryptoFramework.DataBlob = cipher.updateSync({ data: data });
  cipher.doFinalSync(null);
  data.set(output.data);
}

function lowerBound(samples: CencSample[], offset: number): number {
  let low: number = 0;
  let high: number = samples.length;
  while (low < high) {
    const middle: number = (low + high) >>> 1;
    if (samples[middle].offset + samples[middle].size > offset) {
      high = middle;
    } else {
      low = middle + 1;
    }
  }
  return low;
}

function apply(layout: CencLayout, offset: number, data: Uint8Array): void {
  const end: number = offset + data.length;
  const moovEnd: number = layout.start + layout.moov.length;
  const low: number = Math.max(offset, layout.start);
  const high: number = Math.min(end, moovEnd);
  if (low < high) {
    data.set(layout.moov.subarray(low - layout.start, high - layout.start), low - offset);
  }
  let index: number = lowerBound(layout.samples, offset);
  while (index < layout.samples.length && layout.samples[index].offset < end) {
    const sample: CencSample = layout.samples[index];
    let position: number = sample.offset;
    let protectedBytes: number = 0;
    for (let span = 0; span + 1 < sample.spans.length; span += 2) {
      position += sample.spans[span];
      const length: number = sample.spans[span + 1];
      const start: number = Math.max(offset, position);
      const stop: number = Math.min(end, position + length);
      if (start < stop) {
        keystream(sample, protectedBytes + (start - position),
          data.subarray(start - offset, stop - offset), layout.key);
      }
      position += length;
      protectedBytes += length;
    }
    index++;
  }
}

export class CencDecryptor {
  private static hash(text: string): string {
    let value: number = 2166136261;
    for (let index = 0; index < text.length; index++) {
      value = value ^ text.charCodeAt(index);
      value = Math.imul(value, 16777619);
    }
    return (value >>> 0).toString(16);
  }

  private static cachePath(url: string, key: string): string {
    const context = AppContext.context;
    if (context === undefined) {
      throw new Error('应用上下文未就绪');
    }
    const dir: string = context.cacheDir + '/cenc';
    try {
      fileIo.mkdirSync(dir);
    } catch (error) {
    }
    return dir + '/' + CencDecryptor.hash(url + '|' + key) + '.mp4';
  }

  /** 下载 CENC 加密的 mp4，按 senc 布局解密后写入缓存文件并返回路径。 */
  static async decrypt(url: string, headers: Record<string, string>, keyBase64: string,
    onProgress?: (received: number, total: number) => void): Promise<string> {
    const path: string = CencDecryptor.cachePath(url, keyBase64);
    try {
      const stat: fileIo.Stat = fileIo.statSync(path);
      if (stat.size > 0) {
        PlaybackCache.instance.setActive(path);
        if (onProgress !== undefined) {
          onProgress(stat.size, stat.size);
        }
        return path;
      }
    } catch (error) {
    }
    const key: Uint8Array = new util.Base64Helper().decodeSync(keyBase64);
    const request: http.HttpRequest = http.createHttp();
    request.on('dataReceiveProgress', (info: http.DataReceiveProgressInfo) => {
      if (onProgress !== undefined) {
        onProgress(info.receiveSize, info.totalSize);
      }
    });
    let response: http.HttpResponse;
    try {
      response = await request.request(url, {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: 10000,
        readTimeout: 40000,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        usingCache: false
      });
    } catch (error) {
      throw new Error('视频下载失败：' + (error as Error).message);
    } finally {
      request.destroy();
    }
    if (response.responseCode < 200 || response.responseCode >= 300 ||
      !(response.result instanceof ArrayBuffer)) {
      throw new Error('视频下载失败，状态码 ' + response.responseCode);
    }
    const buffer: ArrayBuffer = response.result as ArrayBuffer;
    if (buffer.byteLength > MAX_VIDEO_BYTES) {
      throw new Error('视频文件过大，暂不支持解密播放');
    }
    const data: Uint8Array = new Uint8Array(buffer);
    if (onProgress !== undefined) {
      onProgress(buffer.byteLength, buffer.byteLength);
    }
    const boxes: Mp4Box[] = mp4Boxes(data, 0, data.length);
    let moovBox: Mp4Box | undefined = undefined;
    let moovStart: number = 0;
    for (const box of boxes) {
      if (box.kind === 'moov') {
        moovBox = box;
        moovStart = box.start;
        break;
      }
    }
    if (moovBox === undefined) {
      throw new Error('加密视频缺少 moov 信息');
    }
    const moov: Uint8Array = data.slice(moovStart, moovBox.end);
    const layout: CencLayout = buildLayout(moov, moovStart, data.length, key);
    hilog.info(0x0001, TAG, 'decrypting %{public}d bytes, %{public}d samples',
      data.length, layout.samples.length);
    apply(layout, 0, data);
    const file: fileIo.File = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, buffer);
    } finally {
      fileIo.closeSync(file);
    }
    hilog.info(0x0001, TAG, 'decrypted video cached: %{public}s', path);
    PlaybackCache.instance.setActive(path);
    setTimeout(() => {
      PlaybackCache.instance.enforceLimit();
    }, 3000);
    return path;
  }
}
