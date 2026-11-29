import { image } from '@kit.ImageKit';
import { NovelEmojiRun, splitNovelEmojiRuns } from '../common/entity/NovelModel';

/**
 * 表情位图仓库：novel 正文 [pixivemoji:name] 的 PixelMap 缓存
 * （s.pximg.net 被运营商 SNI 阻断，统一经 imageCache 直连链路拉取后本地持有）。
 * @Trace Map：任意表情 put 后依赖该仓库的组件自动重渲染。
 */
@ObservedV2
export class EmojiBitmapStore {
  @Trace bitmaps: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();

  has(name: string): boolean {
    return this.bitmaps.has(name);
  }

  get(name: string): image.PixelMap | undefined {
    return this.bitmaps.get(name);
  }

  put(name: string, pixelMap: image.PixelMap): void {
    this.bitmaps.set(name, pixelMap);
  }
}

/**
 * 含 [pixivemoji] 行内表情的富文本（Text + Span/ImageSpan 交替）：
 * text 中 PUA 占位符（0xE000 + 段内表情下标）经 splitNovelEmojiRuns 切分，
 * 表情位图未就绪时降级为空 Span（位图入仓后经 @Trace Map 触发重渲染补上）。
 * 滚动模式整段渲染 / 分页画布逐行渲染（maxLinesLimit=1）共用。
 */
@ComponentV2
export struct NovelEmojiText {
  /** 含 PUA 表情占位符的文本 */
  @Param text: string = '';
  @Param fontSizeFp: number = 18;
  @Param lineHeightFp: number = 32;
  @Param fontColor: string = '#1F2329';
  @Param bold: boolean = false;
  /** 分页画布逐行渲染传 1；滚动模式整段渲染用默认 */
  @Param maxLinesLimit: number = 999;
  /** 首行缩进（滚动模式透传 textIndent；分页画布文本已含全角空格前缀，保持 0） */
  @Param textIndentFp: number = 0;
  /** 表情名表（下标 = PUA 占位符 - 0xE000） */
  @Param emojiNames: string[] = [];
  @Param emojiStore: EmojiBitmapStore | null = null;

  build() {
    Text() {
      ForEach(splitNovelEmojiRuns(this.text), (run: NovelEmojiRun) => {
        if (this.bitmapOf(run) !== undefined) {
          ImageSpan(this.bitmapOf(run))
            .width(`${this.fontSizeFp}fp`)
            .height(`${this.fontSizeFp}fp`)
            .objectFit(ImageFit.Contain)
            .verticalAlign(ImageSpanAlignment.CENTER)
        } else {
          Span(run.text)
        }
      }, (run: NovelEmojiRun): string => `${run.emojiIdx}_${run.text}_${this.bitmapOf(run) !== undefined ? 1 : 0}`)
    }
    .fontSize(this.fontSizeFp)
    .fontWeight(this.bold ? FontWeight.Bold : FontWeight.Normal)
    .lineHeight(this.lineHeightFp)
    .fontColor(this.fontColor)
    .maxLines(this.maxLinesLimit)
    .textIndent(this.textIndentFp)
    .width('100%')
  }

  /** 表情片段 → 位图（越界/未就绪返回 undefined） */
  private bitmapOf(run: NovelEmojiRun): image.PixelMap | undefined {
    if (run.emojiIdx < 0 || this.emojiStore === null || run.emojiIdx >= this.emojiNames.length) {
      return undefined;
    }
    return this.emojiStore.get(this.emojiNames[run.emojiIdx]);
  }
}
