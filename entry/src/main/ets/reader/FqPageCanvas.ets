// Ported from FQHouseOH (https://github.com/crazypig321/FQHouseOH), GPL-3.0.
// 裁剪说明：剥离段评气泡（fqBubbleIcon）与对话高亮（FqDialogue），保留双栏渲染、
// 逐行 Text + 行尾 letterSpacing 拉伸与段落高亮。
// Pixark 扩展：pixiv 小说富媒体渲染——插图段（[pixivimage:]/[uploadedimage:]，引擎
// 预留显示盒后此处组件渲染）、[jump:N] 跳转行（主题色 + 点击回调翻页）、
// [pixivemoji] 行内表情（PUA 占位符切分 Span/ImageSpan）。
import { FqPageFragment, FqReaderLayoutMetrics, FqReaderPageData } from './ReaderTypes';
import { hasNovelEmojiPlaceholder } from '../common/entity/NovelModel';
import { EmojiBitmapStore, NovelEmojiText } from './NovelEmojiText';
import { PixivImageComponent } from '../components/PixivImage';

/**
 * 仿真/覆盖翻页正文画布：引擎切好的行逐行 Text 呈现（maxLines(1)，行数与装页记账
 * 零分歧——章中页填满、页底不裁不空）；满行行尾空隙按引擎 lineSpaceFp 以 letterSpacing
 * 补齐右边（段末末行/章题行不拉伸，同上下滚动 JUSTIFY 视觉：左边齐、右边满行齐右边）。
 * 双页模式（metrics.columns > 1）：左 Row 双栏 + 栏间 1vp 分隔线（文字色 8% 透明），
 * 片段按 frag.column 分栏渲染，间距/栏宽与引擎记账一致；单栏路径维持原渲染不动。
 */
@ComponentV2
export struct FqPageCanvas {
  @Param page: FqReaderPageData | null = null;
  @Param metrics: FqReaderLayoutMetrics = new FqReaderLayoutMetrics();
  @Param fontColor: string = '#1F2329';
  @Param pageBgColor: string = '#F6F4EF';
  @Param fontFamily: string = '';
  @Param highlightParaIndex: number = -1;
  /** 段落高亮底色（主题色 10% 透明派生，阅读页传入）。 */
  @Param highlightColor: ResourceColor = Color.Transparent;
  /** 插图段 → 直链 URL（空 = 无图段） */
  @Param imageResolver: (paraIndex: number) => string = (_paraIndex: number): string => '';
  /** 表情位图仓库（[pixivemoji] 行内表情） */
  @Param emojiStore: EmojiBitmapStore | null = null;
  /** 段落 → 表情名表（下标 = PUA 占位符 - 0xE000） */
  @Param emojiNamesResolver: (paraIndex: number) => string[] =
    (_paraIndex: number): string[] => [];
  /** 段落 → [jump] 目标段落下标（-1 = 非跳转段） */
  @Param jumpResolver: (paraIndex: number) => number = (_paraIndex: number): number => -1;
  /** 跳转行主题色 */
  @Param linkColor: string = '#007DFF';
  /** [jump] 行点击（宿主翻到目标段落所在页） */
  @Event onJumpTap: (targetPara: number) => void = (_targetPara: number): void => {};

  /** 双页模式取指定栏的片段（单栏路径不经此，渲染与引擎装页同序）。 */
  private fragsOfColumn(column: number): FqPageFragment[] {
    const frags: FqPageFragment[] = [];
    if (this.page !== null) {
      for (const frag of this.page.fragments) {
        if (frag.column === column) {
          frags.push(frag);
        }
      }
    }
    return frags;
  }

  build() {
    if (this.page !== null && this.metrics.columns > 1) {
      // 双页：Row space = (栏间距 - 分隔线 1vp) / 2，两栏 layoutWeight 均分，宽度与引擎栏宽一致
      Row({
        space: (this.metrics.columnGapPx / this.metrics.density - 1) / 2,
      }) {
        FqPageColumnCanvas({
          frags: this.fragsOfColumn(0),
          metrics: this.metrics,
          fontColor: this.fontColor,
          fontFamily: this.fontFamily,
          highlightParaIndex: this.highlightParaIndex,
          highlightColor: this.highlightColor,
          imageResolver: this.imageResolver,
          emojiStore: this.emojiStore,
          emojiNamesResolver: this.emojiNamesResolver,
          jumpResolver: this.jumpResolver,
          linkColor: this.linkColor,
          onJumpTap: (targetPara: number): void => {
            this.onJumpTap(targetPara);
          },
        })
          .layoutWeight(1)
          .height('100%')
        Column()
          .width(1)
          .height('100%')
          .backgroundColor(FqPageCanvas.withAlpha(this.fontColor, 0.08))
        FqPageColumnCanvas({
          frags: this.fragsOfColumn(1),
          metrics: this.metrics,
          fontColor: this.fontColor,
          fontFamily: this.fontFamily,
          highlightParaIndex: this.highlightParaIndex,
          highlightColor: this.highlightColor,
          imageResolver: this.imageResolver,
          emojiStore: this.emojiStore,
          emojiNamesResolver: this.emojiNamesResolver,
          jumpResolver: this.jumpResolver,
          linkColor: this.linkColor,
          onJumpTap: (targetPara: number): void => {
            this.onJumpTap(targetPara);
          },
        })
          .layoutWeight(1)
          .height('100%')
      }
      .padding({
        left: this.metrics.sidePaddingVp,
        right: this.metrics.sidePaddingVp,
        top: this.metrics.contentTopVp,
        bottom: this.metrics.contentBottomVp,
      })
      .width('100%')
      .height('100%')
      .backgroundColor(this.pageBgColor)
      .clip(true)
    } else {
      Flex({ direction: FlexDirection.Column, justifyContent: FlexAlign.Start, alignItems: ItemAlign.Center }) {
        if (this.page !== null) {
          ForEach(this.page.fragments, (frag: FqPageFragment) => {
            if (frag.imageHeightPx > 0) {
              // 插图片段：引擎预留显示盒（px），此处组件按同尺寸渲染（Contain 兜底比例差）
              Column() {
                PixivImageComponent({
                  imageUrl: this.imageResolver(frag.paraIndex),
                  imageWidth: frag.imageWidthPx / this.metrics.density,
                  imageHeight: frag.imageHeightPx / this.metrics.density,
                  imageObjectFit: ImageFit.Contain,
                  imageBorder: { radius: 8 },
                })
              }
              .width('100%')
              .margin({ top: this.topMarginVp(frag), bottom: frag.isTitle ? this.metrics.titleBottomVp : 0 })
            } else {
              Column() {
                ForEach(frag.lines, (line: string, lineIdx: number) => {
                  if (this.jumpResolver(frag.paraIndex) >= 0) {
                    // [jump:N] 跳转行：主题色整行可点（子级 onClick 优先，不触发翻页触区）
                    Text() {
                      Span(line)
                    }
                    .fontSize(frag.isTitle ? this.metrics.titleFontFp : this.metrics.fontSizeFp)
                    .fontWeight(frag.isTitle ? FontWeight.Bold : FontWeight.Normal)
                    .lineHeight(frag.isTitle ? this.metrics.titleLineFp : this.metrics.lineHeightFp)
                    .fontColor(this.linkColor)
                    .fontFamily(this.fontFamily)
                    .textAlign(TextAlign.Start)
                    .maxLines(1)
                    .width('100%')
                    .onClick(() => {
                      this.onJumpTap(this.jumpResolver(frag.paraIndex));
                    })
                  } else if (hasNovelEmojiPlaceholder(line)) {
                    // 表情行：PUA 占位符切分 Span/ImageSpan（letterSpacing 恒 0，与引擎记账一致）
                    NovelEmojiText({
                      text: line,
                      fontSizeFp: frag.isTitle ? this.metrics.titleFontFp : this.metrics.fontSizeFp,
                      lineHeightFp: frag.isTitle ? this.metrics.titleLineFp : this.metrics.lineHeightFp,
                      fontColor: this.fontColor,
                      bold: frag.isTitle,
                      maxLinesLimit: 1,
                      emojiNames: this.emojiNamesResolver(frag.paraIndex),
                      emojiStore: this.emojiStore,
                    })
                    .width('100%')
                  } else {
                    Text() {
                      Span(line)
                    }
                    .fontSize(frag.isTitle ? this.metrics.titleFontFp : this.metrics.fontSizeFp)
                    .fontWeight(frag.isTitle ? FontWeight.Bold : FontWeight.Normal)
                    .lineHeight(frag.isTitle ? this.metrics.titleLineFp : this.metrics.lineHeightFp)
                    .fontColor(this.fontColor)
                    .fontFamily(this.fontFamily)
                    // 行尾空隙由引擎逐行预算的 letterSpacing 补齐（满行贴右边，段末行自然收尾）
                    .letterSpacing(this.lineStretchText(frag, lineIdx))
                    .textAlign(TextAlign.Start)
                    .maxLines(1)
                    .width('100%')
                  }
                }, (line: string, lineIdx: number): string => `${lineIdx}_${line.length}_${line}_${this.lineStretchText(frag, lineIdx)}_${this.fontFamily}`)
              }
              .width('100%')
              .margin({ top: this.topMarginVp(frag), bottom: frag.isTitle ? this.metrics.titleBottomVp : 0 })
              .borderRadius(this.paraHighlighted(frag) ? 6 : 0)
              .backgroundColor(this.paraHighlighted(frag) ? this.highlightColor : 'transparent')
            }
          }, (frag: FqPageFragment): string =>
            `f_${frag.paraIndex}_${frag.startChar}_${frag.endChar}_${frag.lines.length}_${frag.text.length}_${frag.imageWidthPx}x${frag.imageHeightPx}_${this.metrics.fontSizeFp}_${this.metrics.contentWidthPx}_${this.metrics.textDensity}_${this.fontFamily}`)
        }
      }
      .padding({
        left: this.metrics.sidePaddingVp,
        right: this.metrics.sidePaddingVp,
        top: this.metrics.contentTopVp,
        bottom: this.metrics.contentBottomVp,
      })
      .width('100%')
      .height('100%')
      .backgroundColor(this.pageBgColor)
      .clip(true)
    }
  }

  /** '#RRGGBB' 叠加透明度 → '#AARRGGBB'（双栏分隔线用；替代 FqColorUtils.withOpacity）。 */
  private static withAlpha(hex: string, alpha: number): string {
    let raw: string = hex.trim();
    if (raw.startsWith('#')) {
      raw = raw.substring(1);
    }
    if (raw.length === 8) {
      raw = raw.substring(2);
    }
    if (raw.length !== 6) {
      return '#14808080';
    }
    const a: number = Math.round(Math.max(0, Math.min(1, alpha)) * 255);
    const prefix: string = a < 16 ? `0${a.toString(16)}` : a.toString(16);
    return `#${prefix}${raw}`;
  }

  private paraHighlighted(frag: FqPageFragment): boolean {
    return this.highlightParaIndex >= 0 && frag.paraIndex === this.highlightParaIndex;
  }

  private topMarginVp(frag: FqPageFragment): number {
    if (frag.startChar > 0) {
      return 0;
    }
    return frag.isTitle ? this.metrics.titleTopVp : this.metrics.paraGapVp;
  }

  /** 行尾拉伸字符串（带显式 fp 单位，规避 number 的 fp/vp 歧义；越界回退 '0fp'）。 */
  private lineStretchText(frag: FqPageFragment, lineIdx: number): string {
    if (lineIdx >= 0 && lineIdx < frag.lineSpaceFp.length) {
      return `${frag.lineSpaceFp[lineIdx]}fp`;
    }
    return '0fp';
  }
}

/**
 * 双页单栏画布（FqPageCanvas 双页分支专用）：渲染引擎按栏切好的片段，
 * 片段渲染逻辑与单栏路径一致（逐行 Text maxLines(1) + 行尾拉伸 + 富媒体分支）；
 * 外层 FqPageCanvas Row 负责左右边距/栏宽均分，本组件不再加 padding。
 */
@ComponentV2
struct FqPageColumnCanvas {
  @Param frags: FqPageFragment[] = [];
  @Param metrics: FqReaderLayoutMetrics = new FqReaderLayoutMetrics();
  @Param fontColor: string = '#1F2329';
  @Param fontFamily: string = '';
  @Param highlightParaIndex: number = -1;
  @Param highlightColor: ResourceColor = Color.Transparent;
  @Param imageResolver: (paraIndex: number) => string = (_paraIndex: number): string => '';
  @Param emojiStore: EmojiBitmapStore | null = null;
  @Param emojiNamesResolver: (paraIndex: number) => string[] =
    (_paraIndex: number): string[] => [];
  @Param jumpResolver: (paraIndex: number) => number = (_paraIndex: number): number => -1;
  @Param linkColor: string = '#007DFF';
  @Event onJumpTap: (targetPara: number) => void = (_targetPara: number): void => {};

  build() {
    Flex({ direction: FlexDirection.Column, justifyContent: FlexAlign.Start, alignItems: ItemAlign.Center }) {
      ForEach(this.frags, (frag: FqPageFragment) => {
        if (frag.imageHeightPx > 0) {
          Column() {
            PixivImageComponent({
              imageUrl: this.imageResolver(frag.paraIndex),
              imageWidth: frag.imageWidthPx / this.metrics.density,
              imageHeight: frag.imageHeightPx / this.metrics.density,
              imageObjectFit: ImageFit.Contain,
              imageBorder: { radius: 8 },
            })
          }
          .width('100%')
          .margin({ top: this.topMarginVp(frag), bottom: frag.isTitle ? this.metrics.titleBottomVp : 0 })
        } else {
          Column() {
            ForEach(frag.lines, (line: string, lineIdx: number) => {
              if (this.jumpResolver(frag.paraIndex) >= 0) {
                Text() {
                  Span(line)
                }
                .fontSize(frag.isTitle ? this.metrics.titleFontFp : this.metrics.fontSizeFp)
                .fontWeight(frag.isTitle ? FontWeight.Bold : FontWeight.Normal)
                .lineHeight(frag.isTitle ? this.metrics.titleLineFp : this.metrics.lineHeightFp)
                .fontColor(this.linkColor)
                .fontFamily(this.fontFamily)
                .textAlign(TextAlign.Start)
                .maxLines(1)
                .width('100%')
                .onClick(() => {
                  this.onJumpTap(this.jumpResolver(frag.paraIndex));
                })
              } else if (hasNovelEmojiPlaceholder(line)) {
                NovelEmojiText({
                  text: line,
                  fontSizeFp: frag.isTitle ? this.metrics.titleFontFp : this.metrics.fontSizeFp,
                  lineHeightFp: frag.isTitle ? this.metrics.titleLineFp : this.metrics.lineHeightFp,
                  fontColor: this.fontColor,
                  bold: frag.isTitle,
                  maxLinesLimit: 1,
                  emojiNames: this.emojiNamesResolver(frag.paraIndex),
                  emojiStore: this.emojiStore,
                })
                .width('100%')
              } else {
                Text() {
                  Span(line)
                }
                .fontSize(frag.isTitle ? this.metrics.titleFontFp : this.metrics.fontSizeFp)
                .fontWeight(frag.isTitle ? FontWeight.Bold : FontWeight.Normal)
                .lineHeight(frag.isTitle ? this.metrics.titleLineFp : this.metrics.lineHeightFp)
                .fontColor(this.fontColor)
                .fontFamily(this.fontFamily)
                .letterSpacing(this.lineStretchText(frag, lineIdx))
                .textAlign(TextAlign.Start)
                .maxLines(1)
                .width('100%')
              }
            }, (line: string, lineIdx: number): string => `${lineIdx}_${line.length}_${line}_${this.lineStretchText(frag, lineIdx)}_${this.fontFamily}`)
          }
          .width('100%')
          .margin({ top: this.topMarginVp(frag), bottom: frag.isTitle ? this.metrics.titleBottomVp : 0 })
          .borderRadius(this.paraHighlighted(frag) ? 6 : 0)
          .backgroundColor(this.paraHighlighted(frag) ? this.highlightColor : 'transparent')
        }
      }, (frag: FqPageFragment): string =>
        `f_${frag.paraIndex}_${frag.startChar}_${frag.endChar}_${frag.lines.length}_${frag.text.length}_${frag.imageWidthPx}x${frag.imageHeightPx}_${this.metrics.fontSizeFp}_${this.metrics.columnWidthPx}_${this.metrics.textDensity}_${this.fontFamily}`)
    }
    .width('100%')
    .height('100%')
  }

  private paraHighlighted(frag: FqPageFragment): boolean {
    return this.highlightParaIndex >= 0 && frag.paraIndex === this.highlightParaIndex;
  }

  private topMarginVp(frag: FqPageFragment): number {
    if (frag.startChar > 0) {
      return 0;
    }
    return frag.isTitle ? this.metrics.titleTopVp : this.metrics.paraGapVp;
  }

  /** 行尾拉伸字符串（带显式 fp 单位，规避 number 的 fp/vp 歧义；越界回退 '0fp'）。 */
  private lineStretchText(frag: FqPageFragment, lineIdx: number): string {
    if (lineIdx >= 0 && lineIdx < frag.lineSpaceFp.length) {
      return `${frag.lineSpaceFp[lineIdx]}fp`;
    }
    return '0fp';
  }
}
