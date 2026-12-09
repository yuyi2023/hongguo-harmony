import { DanmakuItem } from '../source/SourceTypes';

/** 红果弹幕表情码（如 [微笑]）到系统 emoji 的映射，与原项目 danmaku_emoji.dart 对齐。 */
const DANMAKU_EMOJIS: Record<string, string> = {
  '爽': '😌',
  '偷笑': '😏',
  '没看够': '🥺',
  '笑': '😄',
  '笑哭': '😂',
  '尬笑': '😅',
  '奸笑': '😼',
  '捂脸': '🤦',
  '爱慕': '😍',
  '飞吻': '😘',
  '鼓掌': '👏',
  '赞': '👍',
  '送花': '💐',
  '震惊': '😱',
  '思考': '🤔',
  '抓狂': '😫',
  '怒': '😠',
  '害羞': '😊',
  '哭': '😢',
  '快哭了': '🥹',
  '求爆更': '🙏',
  'OK': '👌',
  '什么': '❓',
  '流泪': '😭',
  '大笑': '😆',
  '微笑': '🙂',
  '坏笑': '😈',
  '白眼': '🙄',
  '疑问': '❔',
  '闭嘴': '🤐',
  '色': '😛',
  '调皮': '😜',
  '难过': '😔',
  '馋': '🤤',
  '晕': '😵',
  '流汗': '😓',
  '生病': '🤒',
  '睡着': '😴',
  '狗头': '🐶',
  '比心': '🤟',
  '火': '🔥',
  '加油': '💪',
  '抱抱': '🤗',
  '吃瓜': '🍉',
  '无语': '😑',
  '666': '👌',
  '爱心': '❤️',
  '拳头': '👊',
  '狂笑': '🤣',
  '惊喜': '🤩'
};

/** 把弹幕中的 [表情名] 替换为 emoji 字符，未收录的保持原样。 */
export function danmakuDisplayText(text: string): string {
  if (text.indexOf('[') < 0) {
    return text;
  }
  let result: string = '';
  let cursor: number = 0;
  while (cursor < text.length) {
    const start: number = text.indexOf('[', cursor);
    if (start < 0) {
      result += text.substring(cursor);
      break;
    }
    const end: number = text.indexOf(']', start + 1);
    if (end < 0 || end - start - 1 > 8) {
      result += text.substring(cursor, start + 1);
      cursor = start + 1;
      continue;
    }
    const name: string = text.substring(start + 1, end);
    const emoji: string | undefined = DANMAKU_EMOJIS[name];
    result += text.substring(cursor, start);
    result += emoji === undefined ? text.substring(start, end + 1) : emoji;
    cursor = end + 1;
  }
  return result;
}

/** 估算弹幕宽度：emoji 与中文按一个字宽，保证飞出屏幕后能及时回收。 */
function danmakuTextWidth(text: string, fontSize: number): number {
  let units: number = 0;
  for (let index = 0; index < text.length; index++) {
    const code: number = text.charCodeAt(index);
    if (code >= 0xD800 && code <= 0xDBFF) {
      units += 1.15;
      index++;
    } else {
      units += 1;
    }
  }
  return units * fontSize + 28;
}

/**
 * 合并同一时间窗内文字完全相同的弹幕：保留第一条出现时间，后续计数并用 ` ×N` 标注。
 * windowSeconds 为 0 时只做去重和排序。
 */
export function mergeDanmakuItems(items: DanmakuItem[], windowSeconds: number): DanmakuItem[] {
  const seen: Set<string> = new Set<string>();
  const sorted: DanmakuItem[] = [];
  for (const item of items) {
    if (!seen.has(item.id)) {
      seen.add(item.id);
      sorted.push(item);
    }
  }
  sorted.sort((a: DanmakuItem, b: DanmakuItem) => a.timeMs - b.timeMs);
  const windowMs: number = windowSeconds * 1000;
  if (windowMs <= 0) {
    return sorted;
  }
  const result: DanmakuItem[] = [];
  const slots: Map<string, number> = new Map<string, number>();
  const starts: Map<string, number> = new Map<string, number>();
  const counts: Map<string, number> = new Map<string, number>();
  const bases: Map<string, string> = new Map<string, string>();
  for (const item of sorted) {
    const slot: number | undefined = slots.get(item.text);
    const start: number | undefined = starts.get(item.text);
    if (slot !== undefined && start !== undefined && item.timeMs - start < windowMs) {
      const count: number = (counts.get(item.text) ?? 1) + 1;
      counts.set(item.text, count);
      const base: string = bases.get(item.text) ?? result[slot].text;
      result[slot] = new DanmakuItem(result[slot].id, base + ' ×' + count, result[slot].timeMs);
      continue;
    }
    slots.set(item.text, result.length);
    starts.set(item.text, item.timeMs);
    counts.set(item.text, 1);
    bases.set(item.text, item.text);
    result.push(item);
  }
  return result;
}

/** 一条正在飞行的弹幕：位置由统一时钟推进，暂停时停住、恢复后继续。 */
@Observed
class DanmakuFlight {
  key: string = '';
  text: string = '';
  lane: number = 0;
  fontSize: number = 14;
  color: string = '#FFFFFF';
  travel: number = 0;
  endX: number = 0;
  durationMs: number = 8000;
  startedAt: number = 0;
  x: number = 0;
}

@Component
struct DanmakuText {
  @ObjectLink row: DanmakuFlight;
  lineHeight: number = 26;
  @Prop fontSize: number = 14;
  @Prop color: string = '#FFFFFF';
  @Prop textOpacity: number = 1;
  @Prop stroke: number = 0;
  @Prop shadowRadius: number = 3;

  /** 描边用八向零模糊阴影模拟，阴影按设置的浓度叠加。 */
  private textShadows(): ShadowOptions[] {
    const result: ShadowOptions[] = [];
    if (this.stroke > 0) {
      const s: number = this.stroke;
      const offsets: number[][] = [[-s, 0], [s, 0], [0, -s], [0, s],
        [-s, -s], [s, -s], [-s, s], [s, s]];
      for (const offset of offsets) {
        result.push({ radius: 0, color: '#E6000000', offsetX: offset[0], offsetY: offset[1] });
      }
    }
    if (this.shadowRadius > 0) {
      result.push({
        radius: this.shadowRadius,
        color: '#B3000000',
        offsetX: 0,
        offsetY: Math.max(1, this.shadowRadius / 3)
      });
    }
    return result;
  }

  build() {
    Text(this.row.text)
      .fontSize(this.fontSize)
      .fontColor(this.color)
      .opacity(this.textOpacity)
      .textShadow(this.textShadows())
      .maxLines(1)
      .position({ x: this.row.x, y: this.row.lane * this.lineHeight })
  }
}

@Component
export struct DanmakuLayer {
  @Prop @Watch('onItemsChanged') items: DanmakuItem[] = [];
  @Prop @Watch('onItemsChanged') positionMs: number = 0;
  @Prop @Watch('onEpisodeChanged') episode: number = 1;
  @Prop @Watch('onPausedChanged') paused: boolean = false;
  @Prop speed: number = 1;
  @Prop @Watch('onLinesChanged') lines: number = 4;
  @Prop limit: number = 20;
  @Prop fontSize: number = 14;
  @Prop color: string = '#FFFFFF';
  @Prop textOpacity: number = 1;
  @Prop stroke: number = 0;
  @Prop shadowRadius: number = 3;
  @Prop @Watch('onItemsChanged') words: string[] = [];
  @State rows: DanmakuFlight[] = [];
  @State widthVp: number = 360;
  private scheduled: Set<string> = new Set<string>();
  private busyLanes: Set<number> = new Set<number>();
  private disposed: boolean = false;
  private timer: number = -1;
  private pausedAt: number = 0;

  aboutToAppear(): void {
    this.timer = setInterval(() => {
      this.tick();
    }, 16);
    this.onItemsChanged();
  }

  aboutToDisappear(): void {
    this.disposed = true;
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private lineHeight(): number {
    return this.fontSize + 12;
  }

  private onEpisodeChanged(): void {
    this.resetRows();
  }

  private onLinesChanged(): void {
    this.resetRows();
  }

  private onPausedChanged(): void {
    const now: number = Date.now();
    if (this.paused) {
      this.pausedAt = now;
      return;
    }
    if (this.pausedAt <= 0) {
      return;
    }
    const delta: number = now - this.pausedAt;
    this.pausedAt = 0;
    for (const row of this.rows) {
      row.startedAt += delta;
    }
  }

  /** 统一推进所有弹幕；暂停时直接跳过，恢复后按暂停时长整体顺延。 */
  private tick(): void {
    if (this.disposed || this.paused) {
      return;
    }
    if (this.rows.length === 0) {
      return;
    }
    const now: number = Date.now();
    const kept: DanmakuFlight[] = [];
    for (const row of this.rows) {
      const progress: number = Math.min(1, (now - row.startedAt) / row.durationMs);
      row.x = row.travel + (row.endX - row.travel) * progress;
      if (progress < 1) {
        kept.push(row);
      } else {
        this.busyLanes.delete(row.lane);
      }
    }
    if (kept.length !== this.rows.length) {
      this.rows = kept;
    }
  }

  private resetRows(): void {
    this.scheduled.clear();
    this.busyLanes.clear();
    this.rows = [];
  }

  /** 只把新到时间点的弹幕放入飞行队列；位置由 tick 统一推进。 */
  private onItemsChanged(): void {
    if (this.items.length === 0) {
      return;
    }
    const lanes: number = Math.max(1, this.lines);
    const cap: number = Math.max(1, this.limit);
    const added: DanmakuFlight[] = [];
    for (const item of this.items) {
      const key: string = item.id + ':' + item.timeMs;
      if (this.scheduled.has(key) || this.isBlocked(item.text)) {
        continue;
      }
      // 达到同时显示上限后不再加入，后续刷新仍有空闲时再补。
      if (this.rows.length + added.length >= cap) {
        break;
      }
      let lane: number = -1;
      for (let index = 0; index < lanes; index++) {
        if (!this.busyLanes.has(index)) {
          lane = index;
          break;
        }
      }
      // 同一轨道同一时间只允许一条弹幕，避免上下重叠。
      if (lane < 0) {
        continue;
      }
      this.scheduled.add(key);
      this.busyLanes.add(lane);
      const row: DanmakuFlight = new DanmakuFlight();
      row.key = key;
      row.text = danmakuDisplayText(item.text);
      row.fontSize = this.fontSize;
      row.color = this.color;
      row.lane = lane;
      const textWidth: number = danmakuTextWidth(row.text, this.fontSize);
      row.travel = this.widthVp;
      row.endX = -textWidth;
      row.durationMs = Math.max(2200, Math.round(9000 / Math.max(0.3, this.speed)));
      row.startedAt = Date.now();
      row.x = row.travel;
      added.push(row);
    }
    if (added.length > 0) {
      this.rows = this.rows.concat(added);
    }
  }

  private isBlocked(text: string): boolean {
    if (this.words.length === 0) {
      return false;
    }
    const lower: string = text.toLowerCase();
    for (const word of this.words) {
      const target: string = word.trim().toLowerCase();
      if (target.length > 0 && lower.indexOf(target) >= 0) {
        return true;
      }
    }
    return false;
  }

  build() {
    Stack() {
      ForEach(this.rows, (row: DanmakuFlight) => {
        DanmakuText({
          row: row,
          lineHeight: this.lineHeight(),
          fontSize: this.fontSize,
          color: this.color,
          textOpacity: this.textOpacity,
          stroke: this.stroke,
          shadowRadius: this.shadowRadius
        })
      }, (row: DanmakuFlight) => row.key)
    }
    .width('100%')
    .height(Math.max(1, this.lines) * this.lineHeight() + 10)
    .clip(true)
    .hitTestBehavior(HitTestMode.None)
    .onAreaChange((oldArea: Area, newArea: Area) => {
      const width: number = Number(newArea.width);
      if (width > 0 && Math.abs(width - this.widthVp) > 1) {
        this.widthVp = width;
      }
    })
  }
}
