import { fileIo } from '@kit.CoreFileKit';
import { AppContext } from './AppStore';

export class DiaryEntry {
  time: number;
  level: string;
  tag: string;
  message: string;

  constructor(time: number, level: string, tag: string, message: string) {
    this.time = time;
    this.level = level;
    this.tag = tag;
    this.message = message;
  }
}

/**
 * 播放调试日记：内存最多 500 条，并落盘到应用 filesDir/diagnostics.log。
 * B0 只负责采集与存储，诊断页的复制/清空界面在后续批次实现。
 */
export class Diary {
  static readonly instance: Diary = new Diary();
  private static readonly MAX_ENTRIES: number = 500;
  private static readonly MAX_MESSAGE: number = 2000;

  private entries: DiaryEntry[] = [];
  private loaded: boolean = false;
  private saveTimer: number = -1;
  private revision: number = 0;

  private filePath(): string {
    const context = AppContext.context;
    return context === undefined ? '' : context.filesDir + '/diagnostics.log';
  }

  init(): void {
    if (this.loaded) {
      return;
    }
    this.loaded = true;
    const path: string = this.filePath();
    if (path.length === 0) {
      return;
    }
    try {
      const raw: string = fileIo.readTextSync(path);
      if (raw.length === 0) {
        return;
      }
      const rows: DiaryEntry[] = JSON.parse(raw) as DiaryEntry[];
      if (!Array.isArray(rows)) {
        return;
      }
      for (const row of rows) {
        if (row === null || row === undefined) {
          continue;
        }
        this.entries.push(new DiaryEntry(Number(row.time) || 0, String(row.level ?? 'info'),
          String(row.tag ?? ''), String(row.message ?? '')));
      }
      if (this.entries.length > Diary.MAX_ENTRIES) {
        this.entries = this.entries.slice(this.entries.length - Diary.MAX_ENTRIES);
      }
    } catch (error) {
      // 日志文件损坏或首次启动，忽略即可，不能影响应用启动。
      this.entries = [];
    }
  }

  add(level: string, tag: string, message: string): void {
    this.init();
    const text: string = message.length > Diary.MAX_MESSAGE ?
      message.substring(0, Diary.MAX_MESSAGE) : message;
    const label: string = tag.length > 32 ? tag.substring(0, 32) : tag;
    this.entries.push(new DiaryEntry(Date.now(), level, label, text));
    if (this.entries.length > Diary.MAX_ENTRIES) {
      this.entries.splice(0, this.entries.length - Diary.MAX_ENTRIES);
    }
    this.revision++;
    this.scheduleSave();
  }

  info(tag: string, message: string): void {
    this.add('info', tag, message);
  }

  warn(tag: string, message: string): void {
    this.add('warn', tag, message);
  }

  error(tag: string, message: string): void {
    this.add('error', tag, message);
  }

  all(): DiaryEntry[] {
    this.init();
    return this.entries.slice();
  }

  fullText(): string {
    this.init();
    const lines: string[] = [];
    for (const entry of this.entries) {
      lines.push(this.format(entry));
    }
    return lines.join('\n');
  }

  currentRevision(): number {
    return this.revision;
  }

  clear(): void {
    this.init();
    this.entries = [];
    this.revision++;
    this.flush();
  }

  private format(entry: DiaryEntry): string {
    const date: Date = new Date(entry.time);
    const time: string = date.getFullYear() + '-' + this.pad(date.getMonth() + 1) + '-' +
      this.pad(date.getDate()) + ' ' + this.pad(date.getHours()) + ':' +
      this.pad(date.getMinutes()) + ':' + this.pad(date.getSeconds()) + '.' +
      this.pad(date.getMilliseconds(), 3);
    return '[' + time + '][' + entry.level.toUpperCase() + '][' + entry.tag + '] ' +
      entry.message;
  }

  private pad(value: number, length: number = 2): string {
    let text: string = value.toString();
    while (text.length < length) {
      text = '0' + text;
    }
    return text;
  }

  private scheduleSave(): void {
    if (this.saveTimer >= 0) {
      clearTimeout(this.saveTimer);
    }
    this.saveTimer = setTimeout(() => {
      this.saveTimer = -1;
      this.persist();
    }, 400);
  }

  flush(): void {
    if (this.saveTimer >= 0) {
      clearTimeout(this.saveTimer);
      this.saveTimer = -1;
    }
    this.persist();
  }

  private persist(): void {
    const path: string = this.filePath();
    if (path.length === 0) {
      return;
    }
    try {
      const file: fileIo.File = fileIo.openSync(path,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, JSON.stringify(this.entries));
      } finally {
        fileIo.closeSync(file);
      }
    } catch (error) {
      // 写日志失败不能影响业务。
    }
  }
}
