import { PrevNovel, TextNovel } from '../../services/PixivTypes';


// 定义基础类型
export type ReadingTheme = 'light' | 'sepia' | 'dark';
export type ReadingMode = 'webview' | 'native';
/** 翻页模式：scroll 上下滚动 / slide 横向平移 / cover 覆盖 / simulation 仿真 */
export type ReadingFlipMode = 'scroll' | 'slide' | 'cover' | 'simulation';

/** 小说段落类型：text 正文 / image 插图段（[pixivimage:]/[uploadedimage:]）/ jump 页内跳转段（[jump:N]） */
export type NovelParagraphKind = 'text' | 'image' | 'jump';

/** 行内表情占位符基址（PUA-A：0xE000 + 段内表情下标，渲染端据此切分 Span/ImageSpan） */
export const NOVEL_EMOJI_BASE: number = 0xE000;

/** 判断字符是否为表情占位符（PUA-A 区段） */
export function isNovelEmojiPlaceholder(ch: string): boolean {
  const code: number = ch.charCodeAt(0);
  return ch.length === 1 && code >= 0xE000 && code <= 0xF8FF;
}

/** 判断文本是否包含表情占位符 */
export function hasNovelEmojiPlaceholder(text: string): boolean {
  for (let i: number = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    if (code >= 0xE000 && code <= 0xF8FF) {
      return true;
    }
  }
  return false;
}

/** 行内表情（[pixivemoji:name] 解析结果，text 内以 PUA 占位符对应 emojiSpans 下标） */
export class NovelEmojiSpan {
  readonly name: string;
  readonly url: string;

  constructor(name: string, url: string) {
    this.name = name;
    this.url = url;
  }
}

/** 表情/文本交替片段（渲染端 Span/ImageSpan 切分用） */
export class NovelEmojiRun {
  text: string = '';
  /** >= 0 表示该片段为表情（值 = 段内 emojiSpans 下标，text 为空） */
  emojiIdx: number = -1;
}

/** 把含 PUA 表情占位符的文本切分为文本/表情交替片段 */
export function splitNovelEmojiRuns(text: string): NovelEmojiRun[] {
  const runs: NovelEmojiRun[] = [];
  let current: NovelEmojiRun = new NovelEmojiRun();
  for (let i: number = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (isNovelEmojiPlaceholder(ch)) {
      if (current.text.length > 0) {
        runs.push(current);
      }
      const emoji: NovelEmojiRun = new NovelEmojiRun();
      emoji.emojiIdx = text.charCodeAt(i) - NOVEL_EMOJI_BASE;
      runs.push(emoji);
      current = new NovelEmojiRun();
    } else {
      current.text += ch;
    }
  }
  if (current.text.length > 0) {
    runs.push(current);
  }
  return runs;
}

/** 小说段落（pixiv 标签解析结果）：[chapter:] 命中段为标题，[newpage] 使段前强制起新页 */
export class NovelParagraph {
  text: string = '';
  isTitle: boolean = false;
  pageBreakBefore: boolean = false;
  /** 段落类型（text 正文 / image 插图 / jump 页内跳转） */
  kind: NovelParagraphKind = 'text';
  /** 插图段：直链 URL（空 = 无图） */
  imageUrl: string = '';
  /** 插图段：宽高比 w/h（0 = 未知，渲染端用默认比） */
  imageRatio: number = 0;
  /** jump 段：pixiv 页码（[jump:N] 的 N） */
  jumpPage: number = 0;
  /** jump 段：目标段落下标（-1 = 未解析/越界） */
  jumpTargetPara: number = -1;
  /** 行内表情（下标对应 text 内 PUA 占位符 - 0xE000） */
  emojiSpans: NovelEmojiSpan[] = [];
}

/** 分页阅读精确位置（段落下标 + 段内字符偏移） */
export class DomPos {
  para: number = 0;
  char: number = 0;
}

/** 编码精确位置为持久化格式（FQHouse domPos 格式：'p2:段下标:段内字符'） */
export function encodeDomPos(para: number, char: number): string {
  return `p2:${para}:${char}`;
}

/** 解析持久化位置串（非法/空串返回 null，调用方回退百分比进度） */
export function decodeDomPos(pos: string): DomPos | null {
  if (!pos) {
    return null;
  }
  const parts: string[] = pos.split(':');
  if (parts.length !== 3 || parts[0] !== 'p2') {
    return null;
  }
  const para: number = Number(parts[1]);
  const char: number = Number(parts[2]);
  if (!Number.isFinite(para) || !Number.isFinite(char) || para < 0 || char < 0) {
    return null;
  }
  const result: DomPos = new DomPos();
  result.para = para;
  result.char = char;
  return result;
}

// 阅读主题配置
export class ThemeConfig {
  bg: string = '';
  text: string = '';
  subtext: string = '';
  accent: string = '';
  divider: string = '';
  cardBg: string = '';
  topBarBg: string = '';

  constructor(data: ThemeConfig) {
    this.bg = data.bg;
    this.text = data.text;
    this.subtext = data.subtext;
    this.accent = data.accent;
    this.divider = data.divider;
    this.cardBg = data.cardBg;
    this.topBarBg = data.topBarBg;
  }
}

const THEME_MAP: Record<ReadingTheme, ThemeConfig> = {
  light: new ThemeConfig({
    bg: '#FFFFFF',
    text: '#333333',
    subtext: '#666666',
    accent: '#007DFF',
    divider: '#F0F0F0',
    cardBg: '#F8F8F8',
    topBarBg: '#F5F5F5'
  }),
  sepia: new ThemeConfig({
    bg: '#FBF5E5',
    text: '#5B4636',
    subtext: '#8B7355',
    accent: '#8B6914',
    divider: '#E8DCC8',
    cardBg: '#F5EDD5',
    topBarBg: '#EBE1C9'
  }),
  dark: new ThemeConfig({
    bg: '#1A1A2E',
    text: '#E0E0E0',
    subtext: '#999999',
    accent: '#4D8AFF',
    divider: '#2A2A3E',
    cardBg: '#222240',
    topBarBg: '#252540'
  })
};

/** 获取主题配置 */
export function getThemeConfig(theme: ReadingTheme): ThemeConfig {
  return THEME_MAP[theme];
}

/** 判断是否为 PrevNovel (带有 viewable 字段) */
export function isPrevNovel(obj: Object): obj is PrevNovel {
  return 'viewable' in obj && 'contentOrder' in obj;
}

/** 判断是否为 TextNovel (简单的 id/title 结构) */
export function isTextNovel(obj: Object): obj is TextNovel {
  return !isPrevNovel(obj) && 'id' in obj && 'title' in obj;
}
