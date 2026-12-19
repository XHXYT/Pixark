import { webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { PixState, _PixState } from '../../entryability/AppState';
import { NaviContainer } from '../../components/NaviContainer';
import { PixivImageComponent } from '../../components/PixivImage';
import { createLogger } from '../../common/utils/Logger';
import {
  fanboxService,
  FANBOX_HOME,
  FANBOX_API_BASE,
  FANBOX_UA
} from '../../services/fanbox/FanboxService';
import {
  FanboxPostItem,
  FanboxApiPostDetailRespRaw,
  FanboxApiErrorRespRaw,
  isFanboxImageUrl,
  FanboxWebPageParams
} from '../../services/fanbox/FanboxModels';
import { FanboxBodySegment, FanboxSegmentKind, parseFanboxBody } from '../../services/fanbox/FanboxBodyParser';
import { fanboxPageFetch, fanboxWebFetchBinary } from '../../services/fanbox/FanboxWebBridge';
import { imageCache } from '../../services/direct/ImageCache';
import { installWebSchemeHandler } from '../../services/direct/WebDirect';
import { toastUtil } from '../../common/utils/ToastUtils';
import { JumpUtil } from '../../common/utils/JumpUtils';
import { openFanboxImageViewer } from '../../common/utils/FanboxImageUtils';
import { FanboxCommentPanel } from './FanboxCommentPanel';
import { pixiv } from '../../services/PixivService';
import { historyVM } from '../../viewmodel/HistoryViewModel';
import { downloaderVM } from '../../viewmodel/DownloadsViewModel';
import { ContinuationUtil } from '../../common/utils/ContinuationUtil';

const logger = createLogger('FanboxPostDetail');

/** Web 就绪兜底时限：超时按正文不可用降级（无代理时 fanbox.cc 打不开） */
const WEB_READY_TIMEOUT_MS = 25000;

/** pop_signature_required：FANBOX 风控验证页重试上限 / 看门狗 / 验证后重试延时 */
const POP_MAX_RETRIES = 2;
const POP_VERIFY_WATCHDOG_MS = 10000;
const POP_RETRY_DELAY_MS = 1500;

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
  /** FANBOX 未登录（含应用接续落到无会话端）：展示登录引导而非误导性加载失败 */
  @Local needLogin: boolean = false;
  /** 正文抓取状态（idle=Web 未就绪） */
  @Local bodyState: 'idle' | 'loading' | 'ok' | 'restricted' | 'blocked' = 'idle';
  /** 评论区半屏 Sheet */
  @Local showCommentPanel: boolean = false;

  private postId: string = '';
  private webviewController: webview.WebviewController = new webview.WebviewController();

  /** 原生加载失败后已接管直连（防重复安装/重载） */
  private directFallbackInstalled: boolean = false;

  private webReady: boolean = false;
  private fetchStarted: boolean = false;
  /** pop 验证页重试计数、等待标记与代数（隔离多轮看门狗） */
  private popRetries: number = 0;
  private popVerifyPending: boolean = false;
  private popVerifyGen: number = 0;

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
    // FANBOX 未登录边界：不发注定失败的请求，直接展示登录引导（含应用接续场景）
    if (!fanboxService.hasSession()) {
      this.needLogin = true;
      return;
    }
    // 应用接续：登记当前 FANBOX 投稿详情为可接续页面
    ContinuationUtil.updateCurrent(ContinuationUtil.buildFanboxPostPayload(this.postId));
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
    // 浏览历史：元数据就绪即记录（DAO 按 postId 判重，重复浏览只刷新时间）
    if (this.post !== null) {
      historyVM.addFanboxPostHistory(this.post);
    }
    setTimeout((): void => {
      if (this.bodyState === 'idle') {
        logger.warn(`web not ready in ${WEB_READY_TIMEOUT_MS}ms, degrade body to blocked`);
        this.bodyState = 'blocked';
      }
    }, WEB_READY_TIMEOUT_MS);
  }

  private onWebPageEnd(): void {
    // pop 验证页加载完成：解除等待，稍候重试正文抓取
    if (this.popVerifyPending) {
      this.popVerifyPending = false;
      setTimeout((): void => {
        this.doFetchBody();
      }, POP_RETRY_DELAY_MS);
      return;
    }
    if (this.webReady) {
      return;
    }
    this.webReady = true;
    this.fetchBody();
  }

  /** 页面内 fetch post.info（正文唯一来源）入口（仅首次触发） */
  private async fetchBody(): Promise<void> {
    if (this.fetchStarted || this.postId.length === 0) {
      return;
    }
    this.fetchStarted = true;
    await this.doFetchBody();
  }

  /**
   * pop_signature_required 处理：FANBOX 风控要求先访问 redirectTo 验证页。
   * 隐藏 WebView 跳转验证页 → onPageEnd 解除等待 → 延时重试页内 fetch；
   * 看门狗兜底（验证页重定向可能不触发 onPageEnd），超限降级为正文不可用。
   */
  private handlePopVerify(redirectTo: string): void {
    if (this.popRetries >= POP_MAX_RETRIES) {
      logger.warn(`pop verify retries exhausted (${this.popRetries})`);
      this.bodyState = 'blocked';
      return;
    }
    this.popRetries++;
    this.popVerifyPending = true;
    const gen = ++this.popVerifyGen;
    logger.info(`pop_signature_required, visit verify page (try ${this.popRetries}): ${redirectTo}`);
    setTimeout((): void => {
      if (this.popVerifyPending && this.popVerifyGen === gen) {
        logger.warn('pop verify watchdog fired, retry fetch anyway');
        this.popVerifyPending = false;
        this.doFetchBody();
      }
    }, POP_VERIFY_WATCHDOG_MS);
    try {
      this.webviewController.loadUrl(redirectTo);
    } catch (e) {
      const err = e as BusinessError;
      logger.error(`pop verify loadUrl failed: ${err.message}`);
      this.popVerifyPending = false;
      this.bodyState = 'blocked';
    }
  }

  /** 页面内 fetch post.info 并解析渲染段落（pop 验证后可重入） */
  private async doFetchBody(): Promise<void> {
    this.bodyState = 'loading';
    try {
      const text = await fanboxPageFetch(this.webviewController,
        `${FANBOX_API_BASE}/post.info?postId=${this.postId}`, 30000);
      // 风控拦截：HTTP 200 但 error=pop_signature_required（正常响应无 error 字段）
      const errPeek = JSON.parse(text) as FanboxApiErrorRespRaw;
      if (errPeek.error !== undefined && errPeek.error.length > 0) {
        const redirectTo = errPeek.body?.redirectTo ?? '';
        logger.warn(`post.info error: ${errPeek.error}, redirectTo=${redirectTo}`);
        if (errPeek.error === 'pop_signature_required' && redirectTo.length > 0) {
          this.handlePopVerify(redirectTo);
        } else {
          this.bodyState = 'blocked';
        }
        return;
      }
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

  /**
   * 附件下载：进下载管理（与图片下载一致的进度/暂停/恢复链路）：
   * 媒体类型（mp4 等）完成后弹相册保存，其余类型（zip/psd 等）在下载列表手动另存
   */
  private downloadFileSegment(segment: FanboxBodySegment): void {
    if (segment.fileUrl.length === 0) {
      toastUtil.showToast({ message: $r('app.string.fanbox_attachment_unavailable') });
      return;
    }
    downloaderVM.addFanboxFileTask(_PixState.Context, segment.fileUrl, segment.fileName,
      this.post?.title ?? '', this.post?.creatorName ?? '', this.postId, this.post?.creatorId ?? '');
  }

  private feeText(): ResourceStr {
    const fee = this.post?.feeRequired ?? 0;
    return fee > 0 ? `¥${fee}` : $r('app.string.fanbox_free');
  }

  private segmentRatio(segment: FanboxBodySegment): number {
    if (segment.imageWidth > 0 && segment.imageHeight > 0) {
      return segment.imageWidth / segment.imageHeight;
    }
    return 1.4;
  }

  /** 大图查看器图集：封面在前 + 正文图片段（去重保序），点击哪张从哪张起 */
  private viewerUrls(): string[] {
    const urls: string[] = [];
    if (this.post !== null && this.post.coverUrl.length > 0) {
      urls.push(this.post.coverUrl);
    }
    for (const seg of this.bodySegments) {
      if (seg.kind === FanboxSegmentKind.Image && seg.imageUrl.length > 0 && !urls.includes(seg.imageUrl)) {
        urls.push(seg.imageUrl);
      }
    }
    return urls;
  }

  private openCoverViewer(): void {
    openFanboxImageViewer(this.viewerUrls(), 0, this.post?.title ?? '', this.post?.creatorName ?? '',
      this.postId, this.post?.creatorId ?? '');
  }

  private openBodyImageViewer(url: string): void {
    if (url.length === 0) {
      return;
    }
    const urls = this.viewerUrls();
    openFanboxImageViewer(urls, urls.indexOf(url), this.post?.title ?? '', this.post?.creatorName ?? '',
      this.postId, this.post?.creatorId ?? '');
  }

  /** 点击头像/名称跳转创作者主页 */
  private openCreatorPage(creatorId: string): void {
    if (creatorId.length === 0) {
      return;
    }
    PixState.pushPage('fanbox_creator', creatorId, true);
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
      title: this.post !== null && this.post.title.length > 0 ? this.post.title : $r('app.string.fanbox_post_title'),
      content: () => {
        this.Content()
      },
      onReady: (ctx: NavDestinationContext) => {
        this.handleReady(ctx)
      },
      onNaviShown: () => {
        // FANBOX 登录返回：已有会话则撤下引导并重新加载详情
        if (this.needLogin && fanboxService.hasSession()) {
          this.needLogin = false;
          this.startDetailLoad();
        }
        // 应用接续：页面（重新）显示时刷新登记并声明可接续（如从创作者页返回）
        ContinuationUtil.enterContinuable(ContinuationUtil.buildFanboxPostPayload(this.postId));
      },
      onNaviHidden: () => {
        // 应用接续：页面隐藏（被覆盖/返回）撤销可接续声明
        ContinuationUtil.leaveContinuable();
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
      if (this.post !== null) {
        this.DetailView(this.post)
      } else if (this.needLogin) {
        this.NeedLoginGuide()
      } else if (this.metaState === 'failed') {
        this.MetaFailed()
      } else {
        this.MetaLoading()
      }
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
    .backgroundColor($r('sys.color.background_primary'))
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
    .backgroundColor($r('sys.color.background_primary'))
  }

  /** FANBOX 未登录引导（应用接续/直接进入且本端无会话时兜底） */
  @Builder
  NeedLoginGuide() {
    Column({ space: 10 }) {
      Text($r('app.string.fanbox_not_logged_in'))
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
      Text($r('app.string.fanbox_login_hint'))
        .fontSize(12)
        .fontColor($r('sys.color.font_secondary'))
      Button($r('app.string.fanbox_go_login'))
        .fontSize(14)
        .height(36)
        .margin({ top: 4 })
        .onClick(() => {
          PixState.pushPage('fanbox_login', null, true);
        })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('sys.color.background_primary'))
  }

  @Builder
  DetailView(post: FanboxPostItem) {
    List({ space: 12 }) {
      // 头部：封面 + 标题 + 作者
      if (post.coverUrl.length > 0) {
        ListItem() {
          PixivImageComponent({
            imageUrl: post.coverUrl,
            imageObjectFit: ImageFit.Cover,
            imageBorder: { radius: 14 }
          })
            .width('100%')
            .aspectRatio(1.75)
            .onClick(() => {
              this.openCoverViewer();
            })
        }
      }
      ListItem() {
        Text(post.title.length > 0 ? post.title : $r('app.string.fanbox_untitled'))
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
          .width('100%')
      }
      ListItem() {
        Row({ space: 8 }) {
          PixivImageComponent({
            imageUrl: post.creatorIconUrl,
            imageObjectFit: ImageFit.Cover,
            imageBorder: { radius: 18 }
          })
            .width(36)
            .height(36)
            .onClick(() => {
              this.openCreatorPage(post.creatorId);
            })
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
          .onClick(() => {
            this.openCreatorPage(post.creatorId);
          })

          Text(this.dateText())
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .width('100%')
      }

      // 元信息：费用 / 受限 / 互动数
      ListItem() {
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
              Text($r('app.string.fanbox_sponsors_only_badge'))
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
      }

      // 标签
      if (post.tags.length > 0) {
        ListItem() {
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(post.tags, (tag: string) => {
              Text(`#${tag}`)
                .fontSize(11)
                .fontColor($r('sys.color.font_secondary'))
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                .margin({ right: 6, bottom: 6 })
                .borderRadius(10)
                .backgroundColor($r('sys.color.comp_background_tertiary'))
                // 点击标签：跳转该标签的投稿列表页
                .onClick(() => {
                  PixState.pushPage('fanbox_tagged', tag, true)
                })
            }, (tag: string) => tag)
          }
          .width('100%')
        }
      }

      // 正文
      ListItem() {
        this.BodyArea(post)
      }

      // 评论区入口（半屏 Sheet，交互对齐 pixiv 详情页）
      ListItem() {
        Row() {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.ellipsis_message_1'))
              .fontColor([$r('sys.color.font_primary')])
              .fontSize(19)
            Text($r('app.string.comment_area'))
              .fontSize(16)
              .fontColor($r('sys.color.font_primary'))
          }
          Blank()
          if (post.commentCount > 0) {
            Text(`${post.commentCount}`)
              .fontSize(14)
              .fontColor($r('sys.color.font_tertiary'))
          }
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontColor([$r('sys.color.font_tertiary')])
            .fontSize(19)
        }
        .width('100%')
        .padding({ top: 10, bottom: 10 })
        .borderRadius(12)
        .onClick(() => {
          this.showCommentPanel = true;
        })
      }
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .backgroundColor($r('sys.color.background_primary'))
    .padding({ left: 16, right: 16, top: 8 })
    .contentEndOffset(PixState.bottomRectHeight + 12)
    .bindSheet(this.showCommentPanel!!, this.CommentSheetBuilder(), {
      height: '70%',
      dragBar: true
    })
  }

  @Builder
  CommentSheetBuilder() {
    FanboxCommentPanel({ postId: this.postId })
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
          Text($r('app.string.fanbox_body_loading'))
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
        Text($r('app.string.fanbox_post_sponsors_only'))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
      }
      .width('100%')
      Text(post.feeRequired > 0 ? $r('app.string.fanbox_sponsor_to_unlock_fee', post.feeRequired)
        : $r('app.string.fanbox_sponsor_to_unlock'))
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
      // 赞助解锁：App 内 WebView 打开创作者方案页（共享登录态完成支付）
      Button(post.feeRequired > 0 ? $r('app.string.fanbox_sponsor_unlock_fee', post.feeRequired)
        : $r('app.string.fanbox_sponsor_unlock'))
        .fontSize(13)
        .height(34)
        .backgroundColor(PixState.currentThemeColor)
        .onClick(() => {
          PixState.pushPage('fanbox_web',
            new FanboxWebPageParams(post.creatorName.length > 0 ? post.creatorName
              : toastUtil.getResourceString($r('app.string.fanbox_sponsor_web_title')),
              `https://www.fanbox.cc/@${post.creatorId}/plans`), true);
        })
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
      Text($r('app.string.fanbox_body_unavailable'))
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
      Text($r('app.string.fanbox_body_unavailable_hint'))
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
        .onClick(() => {
          this.openBodyImageViewer(segment.imageUrl);
        })
    } else if (segment.kind === FanboxSegmentKind.File) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.doc_text'))
          .fontSize(18)
          .fontColor([$r('sys.color.font_secondary')])
        Column({ space: 1 }) {
          Text(segment.fileName.length > 0 ? segment.fileName : $r('app.string.fanbox_attachment'))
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
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(14)
          .fontColor([$r('sys.color.font_tertiary')])
      }
      .width('100%')
      .padding(10)
      .borderRadius(10)
      .backgroundColor($r('sys.color.background_secondary'))
      .onClick(() => {
        this.downloadFileSegment(segment);
      })
    } else if (segment.kind === FanboxSegmentKind.Embed) {
      Row({ space: 8 }) {
        if (segment.thumbnailUrl.length > 0) {
          PixivImageComponent({
            imageUrl: segment.thumbnailUrl,
            imageObjectFit: ImageFit.Cover
          })
            .width(48)
            .height(48)
            .borderRadius(8)
            .clip(true)
        } else {
          SymbolGlyph($r('sys.symbol.doc_text'))
            .fontSize(18)
            .fontColor([$r('sys.color.font_secondary')])
        }
        Text(segment.text)
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (segment.linkUrl.length > 0) {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(14)
            .fontColor([$r('sys.color.font_tertiary')])
        }
      }
      .width('100%')
      .padding(10)
      .borderRadius(10)
      .backgroundColor($r('sys.color.background_secondary'))
      .onClick(() => {
        if (segment.linkUrl.length > 0) {
          JumpUtil.goToWeb(segment.linkUrl);
        }
      })
    } else {
      Text(segment.text)
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
        .lineHeight(22)
    }
  }
}
