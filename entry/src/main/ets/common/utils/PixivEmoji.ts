/**
 * pixiv 官方小说表情（[pixivemoji:name]）取图：
 * URL 规律 https://s.pximg.net/common/images/emoji/{id}.png，
 * name → id 映射为固定 38 枚官方表情（对齐 pixiv Web 评论贴图 stampList）。
 */

/** 表情名 → 静态资源 id（s.pximg.net/common/images/emoji/{id}.png） */
export const PIXIV_EMOJI_IDS: Record<string, number> = {
  'normal': 101,
  'surprise': 102,
  'serious': 103,
  'heaven': 104,
  'happy': 105,
  'excited': 106,
  'sing': 107,
  'cry': 108,
  'normal2': 201,
  'shame2': 202,
  'love2': 203,
  'interesting2': 204,
  'blush2': 205,
  'fire2': 206,
  'angry2': 207,
  'shine2': 208,
  'panic2': 209,
  'normal3': 301,
  'satisfaction3': 302,
  'surprise3': 303,
  'smile3': 304,
  'shock3': 305,
  'gaze3': 306,
  'wink3': 307,
  'happy3': 308,
  'excited3': 309,
  'love3': 310,
  'normal4': 401,
  'surprise4': 402,
  'serious4': 403,
  'love4': 404,
  'shine4': 405,
  'sweat4': 406,
  'shame4': 407,
  'sleep4': 408,
  'heart': 501,
  'teardrop': 502,
  'star': 503
};

/** 表情名 → 取图 URL（未知表情返回空串） */
export function pixivEmojiUrl(name: string): string {
  const id: number | undefined = PIXIV_EMOJI_IDS[name];
  if (id === undefined) {
    return '';
  }
  return `https://s.pximg.net/common/images/emoji/${id}.png`;
}

/** 评论富文本片段：stampName 非空表示行内表情（text 保留原始 `(name)` 字面量，用于位图未就绪时降级） */
export class StampRun {
  text: string = '';
  stampName: string = '';
}

/**
 * 把评论文本按行内表情 `(name)` 切分为文本/表情交替片段
 * （name 必须命中 PIXIV_EMOJI_IDS；其余括号内容按普通文本处理）。
 */
export function splitCommentStampRuns(text: string): StampRun[] {
  const runs: StampRun[] = [];
  let current: StampRun = new StampRun();
  for (let i: number = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (ch === '(') {
      const close: number = text.indexOf(')', i + 1);
      if (close > i + 1) {
        const name: string = text.substring(i + 1, close);
        if (PIXIV_EMOJI_IDS[name] !== undefined) {
          if (current.text.length > 0) {
            runs.push(current);
          }
          const stamp: StampRun = new StampRun();
          stamp.stampName = name;
          stamp.text = text.substring(i, close + 1);
          runs.push(stamp);
          current = new StampRun();
          i = close;
          continue;
        }
      }
    }
    current.text += ch;
  }
  if (current.text.length > 0) {
    runs.push(current);
  }
  return runs;
}
