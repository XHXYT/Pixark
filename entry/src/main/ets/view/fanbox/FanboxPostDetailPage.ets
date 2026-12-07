import { webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { PixState } from '../../entryability/AppState';
import { NaviContainer } from '../../components/NaviContainer';
import { PixivImageComponent } from '../../components/PixivImage';
import { createLogger } from '../../common/utils/Logger';
import {
  fanboxService,
  FANBOX_HOME,
  FANBOX_API_BASE,
  FANBOX_UA
} from '../../services/fanbox/FanboxService';
import { FanboxPostItem, FanboxApiPostDetailRespRaw, isFanboxImageUrl } from '../../services/fanbox/FanboxModels';
import { FanboxBodySegment, FanboxSegmentKind, parseFanboxBody } from '../../services/fanbox/FanboxBodyParser';
import { fanboxPageFetch, fanboxWebFetchBinary } from '../../services/fanbox/FanboxWebBridge';
import { imageCache } from '../../services/direct/ImageCache';
import { installWebSchemeHandler } from '../../services/direct/WebDirect';
import { pixiv } from '../../services/PixivService';

const logger = createLogger('FanboxPostDetail');

/** Web 就绪兜底时限：超时按正文不可用降级（无代理时 fanbox.cc 打不开） */
const WEB_READY_TIMEOUT_MS = 25000;

@Builder
export function FanboxPostDetailPage() {
  FanboxPostDetailPageComponent()
}

/**
 * FANBOX 投稿详情页（Phase 2 Step B）：
 * - 元数据：post.get 走 ECH 网关（全环境可用），列表页传入的条目先行渲染
 * - 正文：post.info 被 CF 拦非浏览器 TLS（403），唯一来源是页面内 fetch——
 *   底层隐藏 WebView 加载 fanbox.cc（SpotlightPage 同款覆盖层方案），
 *   onPageEnd 后经 FanboxWebBridge 在页面内 fetch 取正文
 * - 无代理环境 WebView 打不开 fanbox.cc → 25s 看门狗降级为「正文不可用」，
 *   保留元数据 + 摘要展示（WebView 网络层接管在下一阶段接入）
 */
@ComponentV2
struct FanboxPostDetailPageComponent {
  @Local post: FanboxPostItem | null = null;
  @Local bodySegments: FanboxBodySegment[] = [];
  /** 元数据加载状态 */
  @Local metaState: 'loading' | 'ok' | 'failed' = 'loading';
  /** 正文抓取状态（idle=Web 未就绪） */
  @Local bodyState: 'idle' | 'loading' | 'ok' | 'restricted' | 'blocked' = 'idle';

  private postId: string = '';
  private webviewController: webview.WebviewController = new webview.WebviewController();

  /** 原生加载失败后已接管直连（防重复安装/重载） */
  private directFallbackInstalled: boolean = false;
  private webReady: boolean = false;
  private fetchStarted: boolean = false;

  private handleReady(ctx: NavDestinationContext): void {
    // 路由参数不透明：单次 cast 后按类型收窄（首页传 FanboxPostItem，兼容裸 postId）
    const p = ctx.pathInfo.param as Object | undefined;
    if (p instanceof FanboxPostItem) {
      // 列表页传入：先行渲染头部，postGet 刷新元数据
      this.post = p;
      this.postId = p.id;
    } else if (typeof p === 'number') {
      this.postId = String(p);
    } else if (typeof p === 'string') {
      this.postId = p;
    }
    if (this.postId.length === 0) {
      logger.error('missing postId param');
      this.metaState = 'failed';
      return;
    }
    this.startDetailLoad();
  }

  /** 元数据加载（ECH post.get）+ 正文 Web 就绪看门狗 */
  private async startDetailLoad(): Promise<void> {
    this.metaState = this.post !== null ? 'ok' : 'loading';
    try {
      const fresh = await fanboxService.postGet(this.postId);
      if (fresh !== null) {
        this.post = fresh;
        this.metaState = 'ok';
      } else if (this.post === null) {
        this.metaState = 'failed';
      }
    } catch (e) {
      logger.warn(`postGet failed: ${(e as Error).message}`);
      // 列表传入的条目兜底展示；无传入条目才算失败
      if (this.post === null) {
        this.metaState = 'failed';
      }
    }
    setTimeout((): void => {
      if (this.bodyState === 'idle') {
        logger.warn(`web not ready in ${WEB_READY_TIMEOUT_MS}ms, degrade body to blocked`);
        this.bodyState = 'blocked';
      }
    }, WEB_READY_TIMEOUT_MS);
  }

  private onWebPageEnd(): void {
    if (this.webReady) {
      return;
    }
    this.webReady = true;
    this.fetchBody();
  }

  /** 页面内 fetch post.info（正文唯一来源）并解析渲染段落 */
  private async fetchBody(): Promise<void> {
    if (this.fetchStarted || this.postId.length === 0) {
      return;
    }
    this.fetchStarted = true;
    this.bodyState = 'loading';
    try {
      const text = await fanboxPageFetch(this.webviewController,
        `${FANBOX_API_BASE}/post.info?postId=${this.postId}`, 30000);
      const raw = JSON.parse(text) as FanboxApiPostDetailRespRaw;
      const postRaw = raw.body?.post;
      if (!postRaw) {
        logger.warn(`post.info missing body.post: ${text.substring(0, 120)}`);
        this.bodyState = 'blocked';
        return;
      }
      // 合并 post.info 元数据（title/type/封面平字段比列表更全）
      this.post = FanboxPostItem.fromRaw(postRaw);
      if (postRaw.body === undefined || postRaw.body === null) {
        this.bodyState = (postRaw.isRestricted ?? false) ? 'restricted' : 'blocked';
        return;
      }
      this.bodySegments = parseFanboxBody(postRaw.type ?? '', postRaw.body);
      if (this.bodySegments.length > 0) {
        // 正文图床（downloads.fanbox.cc）ECH/系统栈均不可用，经 WebView 通道预取写盘
        await this.stageBodyImages();
        this.bodyState = 'ok';
      } else {
        this.bodyState = 'blocked';
      }
      logger.info(`body loaded: ${this.bodySegments.length} segments, type=${postRaw.type ?? ''}`);
      for (const seg of this.bodySegments) {
        if (seg.kind === FanboxSegmentKind.Image) {
          logger.info(`body image: ${seg.imageUrl} (${seg.imageWidth}x${seg.imageHeight})`);
        }
      };
    } catch (e) {
      logger.warn(`body fetch failed: ${(e as Error).message}`);
      this.bodyState = 'blocked';
    }
  }

  /**
   * 单张正文图预取写盘（可解码缓存直接跳过）：
   * 1. 原生 fetchBytes（FANBOX 图床已路由为应用内代理 → ECH → 系统栈）
   * 2. WebView 页面内 fetch 兜底（downloads.fanbox.cc 实测被 CORS 拦截，仅同源内容可达）
   */
  private async stageOneImage(url: string): Promise<boolean> {
    if (await imageCache.diskImageValid(url)) {
      logger.info(`body image already cached: ${url}`);
      return true;
    }
    try {
      const bytes = await pixiv.fetchBytes(url, 'https://www.fanbox.cc');
      await imageCache.putBytes(url, bytes);
      logger.info(`body image staged via native: ${bytes.byteLength}B, ${url}`);
      return true;
    } catch (e) {
      logger.warn(`body image native stage failed: ${url}, ${e}`);
    }
    try {
      const bytes = await fanboxWebFetchBinary(this.webviewController, url, 30000);
      await imageCache.putBytes(url, bytes);
      logger.info(`body image staged via webview: ${bytes.byteLength}B, ${url}`);
      return true;
    } catch (e) {
      logger.warn(`body image stage failed: ${url}, ${e}`);
      return false;
    }
  }

  /** 正文全部图床图片并行预取（downloads.fanbox.cc 优先原生代理通道） */
  private async stageBodyImages(): Promise<void> {
    const urls: string[] = [];
    for (const seg of this.bodySegments) {
      if (seg.kind === FanboxSegmentKind.Image && seg.imageUrl.length > 0
        && isFanboxImageUrl(seg.imageUrl) && !urls.includes(seg.imageUrl)) {
        urls.push(seg.imageUrl);
      }
    }
    if (urls.length === 0) {
      return;
    }
    logger.info(`staging ${urls.length} body image(s)`);
    const tasks = urls.map((url: string): Promise<boolean> => {
      return this.stageOneImage(url);
    });
    const results = await Promise.all(tasks);
    const okCount = results.filter((r: boolean) => r).length;
    logger.info(`body images staged: ${okCount}/${urls.length}`);
  }

  private dateText(): string {
    const d = this.post?.publishedDatetime ?? '';
    return d.length >= 10 ? d.substring(0, 10) : d;
  }

  private feeText(): string {
    const fee = this.post?.feeRequired ?? 0;
    return fee > 0 ? `¥${fee}` : '免费';
  }

  private segmentRatio(segment: FanboxBodySegment): number {
    if (segment.imageWidth > 0 && segment.imageHeight > 0) {
      return segment.imageWidth / segment.imageHeight;
    }
    return 1.4;
  }

  private sizeText(bytes: number): string {
    if (bytes >= 1024 * 1024) {
      return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
    }
    if (bytes >= 1024) {
      return `${(bytes / 1024).toFixed(0)} KB`;
    }
    return `${bytes} B`;
  }

  build() {
    NaviContainer({
      title: this.post !== null && this.post.title.length > 0 ? this.post.title : 'FANBOX 投稿',
      content: () => {
        this.Content()
      },
      onReady: (ctx: NavDestinationContext) => {
        this.handleReady(ctx)
      }
    })
  }

  @Builder
  Content() {
    Stack() {
      // 底层：正文抓取用 Web（加载 fanbox.cc 后页面内 fetch post.info）
      Web({ src: FANBOX_HOME, controller: this.webviewController })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .cacheMode(CacheMode.Default)
        .onlineImageAccess(true)
        .onControllerAttached(() => {
          try {
            this.webviewController.setCustomUserAgent(FANBOX_UA);
          } catch (e) {
            const err = e as BusinessError;
            logger.error(`setCustomUserAgent failed: ${err.message}`);
          }
        })
        .onPageEnd(() => {
          this.onWebPageEnd();
        })
        .onErrorReceive((event) => {
          if (event.request?.isMainFrame()) {
            const errInfo = event.error;
            logger.error(`body web main frame error: ${errInfo.getErrorCode()} ${errInfo.getErrorInfo()}`);
            // 无代理环境：原生主文档加载失败 → 接管为 ECH 直连重载（仅一次）
            if (!this.directFallbackInstalled) {
              this.directFallbackInstalled = true;
              installWebSchemeHandler(this.webviewController);
              try {
                this.webviewController.loadUrl(FANBOX_HOME);
              } catch (e) {
                const err = e as BusinessError;
                logger.error(`direct fallback reload failed: ${err.message}`);
              }
            }
          }
        })
        .width('100%')
        .height('100%')

      // 覆盖层：原生详情（不透明背景盖住底层 Web）
      Scroll() {
        Column() {
          if (this.post !== null) {
            this.DetailView(this.post)
          } else if (this.metaState === 'failed') {
            this.MetaFailed()
          } else {
            this.MetaLoading()
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 16, right: 16, top: 8, bottom: 32 })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .backgroundColor($r('sys.color.background_primary'))
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  MetaLoading() {
    Column({ space: 12 }) {
      LoadingProgress()
        .width(36)
        .height(36)
        .color($r('sys.color.font_secondary'))
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  MetaFailed() {
    Column({ space: 16 }) {
      Text($r('app.string.load_failed_check_network'))
        .fontSize(14)
        .fontColor($r('sys.color.font_secondary'))
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  DetailView(post: FanboxPostItem) {
    Column({ space: 12 }) {
      // 头部：封面 + 标题 + 作者
      if (post.coverUrl.length > 0) {
        PixivImageComponent({
          imageUrl: post.coverUrl,
          imageObjectFit: ImageFit.Cover,
          imageBorder: { radius: 14 }
        })
          .width('100%')
          .aspectRatio(1.75)
      }
      Text(post.title.length > 0 ? post.title : '（无标题）')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')

      Row({ space: 8 }) {
        PixivImageComponent({
          imageUrl: post.creatorIconUrl,
          imageObjectFit: ImageFit.Cover,
          imageBorder: { radius: 18 }
        })
          .width(36)
          .height(36)
        Column({ space: 1 }) {
          Text(post.creatorName)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(`@${post.creatorId}`)
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
            .maxLines(1)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Text(this.dateText())
          .fontSize(12)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%')

      // 元信息：费用 / 受限 / 互动数
      Row({ space: 10 }) {
        Text(this.feeText())
          .fontSize(12)
          .fontColor(Color.White)
          .backgroundColor(PixState.currentThemeColor)
          .borderRadius(8)
          .padding({ left: 8, right: 8, top: 2, bottom: 2 })
        if (post.isRestricted) {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.lock'))
              .fontSize(13)
              .fontColor([$r('sys.color.font_secondary')])
            Text('仅赞助者可见')
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
          }
        }
        Blank()
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.heart'))
            .fontSize(14)
            .fontColor([$r('sys.color.font_secondary')])
          Text(`${post.likeCount}`)
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
        }
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.ellipsis_message_1'))
            .fontSize(14)
            .fontColor([$r('sys.color.font_secondary')])
          Text(`${post.commentCount}`)
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
        }
      }
      .width('100%')

      // 标签
      if (post.tags.length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(post.tags, (tag: string) => {
            Text(`#${tag}`)
              .fontSize(11)
              .fontColor($r('sys.color.font_secondary'))
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .margin({ right: 6, bottom: 6 })
              .borderRadius(10)
              .backgroundColor($r('sys.color.comp_background_tertiary'))
          }, (tag: string) => tag)
        }
        .width('100%')
      }

      // 正文
      this.BodyArea(post)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  BodyArea(post: FanboxPostItem) {
    Column({ space: 10 }) {
      if (this.bodyState === 'ok') {
        ForEach(this.bodySegments, (segment: FanboxBodySegment) => {
          this.SegmentView(segment)
        }, (segment: FanboxBodySegment) => segment.key)
      } else if (this.bodyState === 'loading' || this.bodyState === 'idle') {
        Row({ space: 8 }) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color($r('sys.color.font_secondary'))
          Text('正文加载中…')
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
        }
        .width('100%')
        .padding({ top: 8, bottom: 8 })
      } else if (this.bodyState === 'restricted') {
        this.PaywallCard(post)
      } else {
        this.BlockedCard(post)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 4 })
  }

  @Builder
  PaywallCard(post: FanboxPostItem) {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.lock'))
          .fontSize(16)
          .fontColor([$r('sys.color.font_secondary')])
        Text('该投稿仅赞助者可见')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
      }
      .width('100%')
      Text(post.feeRequired > 0 ? `赞助 ¥${post.feeRequired}/月 以上即可解锁` : '赞助创作者即可解锁')
        .fontSize(12)
        .fontColor($r('sys.color.font_secondary'))
      if (post.excerpt.length > 0) {
        Text(post.excerpt)
          .fontSize(12)
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(14)
    .backgroundColor($r('sys.color.background_secondary'))
  }

  @Builder
  BlockedCard(post: FanboxPostItem) {
    Column({ space: 8 }) {
      Text('正文暂不可用')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
      Text('正文需要经网页通道加载，当前网络环境无法打开 fanbox.cc（可尝试系统代理后重试）')
        .fontSize(12)
        .fontColor($r('sys.color.font_secondary'))
      if (post.excerpt.length > 0) {
        Text(post.excerpt)
          .fontSize(12)
          .fontColor($r('sys.color.font_tertiary'))
          .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(14)
    .backgroundColor($r('sys.color.background_secondary'))
  }

  @Builder
  SegmentView(segment: FanboxBodySegment) {
    if (segment.kind === FanboxSegmentKind.Header) {
      Text(segment.text)
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
        .margin({ top: 6 })
    } else if (segment.kind === FanboxSegmentKind.Image) {
      PixivImageComponent({
        imageUrl: segment.imageUrl,
        imageObjectFit: ImageFit.Cover,
        imageBorder: { radius: 10 }
      })
        .width('100%')
        .aspectRatio(this.segmentRatio(segment))
    } else if (segment.kind === FanboxSegmentKind.File) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.doc_text'))
          .fontSize(18)
          .fontColor([$r('sys.color.font_secondary')])
        Column({ space: 1 }) {
          Text(segment.fileName.length > 0 ? segment.fileName : '附件')
            .fontSize(13)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (segment.fileSize > 0) {
            Text(this.sizeText(segment.fileSize))
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .padding(10)
      .borderRadius(10)
      .backgroundColor($r('sys.color.background_secondary'))
    } else if (segment.kind === FanboxSegmentKind.Embed) {
      Text(segment.text)
        .fontSize(12)
        .fontColor($r('sys.color.font_secondary'))
        .width('100%')
        .padding(10)
        .borderRadius(10)
        .backgroundColor($r('sys.color.background_secondary'))
    } else {
      Text(segment.text)
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
        .lineHeight(22)
    }
  }
}
