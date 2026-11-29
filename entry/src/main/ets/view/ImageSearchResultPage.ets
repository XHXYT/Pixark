import { NaviContainer } from "../components/NaviContainer";
import { SymbolGlyphModifier } from "@kit.ArkUI";
import { PixState } from "../entryability/AppState";
import { PixivImageComponent } from "../components/PixivImage";
import { pixiv } from "../services/PixivService";
import { PixivIllust } from "../services/PixivTypes";
import { createLogger } from "../common/utils/Logger";
import { toastUtil } from "../common/utils/ToastUtils";
import { webview } from "@kit.ArkWeb";
import { util } from "@kit.ArkTS";
import { BusinessError } from "@kit.BasicServicesKit";
import { DetailPageParams } from "../common/entity/DetailEntity";
import { JumpUtil } from "../common/utils/JumpUtils";
import { pickImageUri, compressToJpegBuffer, searchImageBySource, SauceNaoMatch, ImageSearchSource, parseAscii2dResults, sourceHome, buildAscii2dSubmitScript, buildFileFillScript, buildResultProbeScript, normalizeScriptResult } from "../services/SauceNaoService";
import { appSettings } from "../common/entity/SettingsModel";
import { ImageUtils } from "../common/utils/ImageUtils";
import { WaterFlowColumnsTemplate } from "../common/utils/breakpoint/BreakPoint";

const logger = createLogger('ImageSearchResultPage')

/** 以图搜图流程页入参：入口页选定的搜索源 + 图片 URI */
export class ImageSearchResultParams {
  source: ImageSearchSource = 'saucenao';
  pickedUri: string = '';
}

/** 以图搜图搜索流程页（SauceNAO / IQDB / ascii2d）：
 *  承担选图之后的全部流程——压缩上传、加载中、结果瀑布流、失败重试、页内重选重搜，
 *  以及 ascii2d CF 拦截时的全屏手动过盾/手动搜索兜底（返回键先取消手动模式再退页） */
@Builder
export function ImageSearchResultPageBuilder(name: string, param: Object) {
  ImageSearchResultPage()
}

@ComponentV2
struct ImageSearchResultPage {

  // 0 待开始 1 上传中 2 完成 3 失败
  @Local phase: number = 0;
  @Local matches: SauceNaoMatch[] = [];
  @Local errorMessage: string = '';
  @Local pickedUri: string = '';
  @Local source: ImageSearchSource = 'saucenao';

  private searching: boolean = false;

  // ascii2d 对 POST /search/file 启用 CF 质询（纯 HTTP 直传必 403）：
  // 用隐藏 WebView 加载首页过盾 → 注入填表脚本提交 → 取回结果页 HTML → 原生解析展示
  private ascii2dWebCtrl: webview.WebviewController = new webview.WebviewController();
  // 0 空闲 1 等首页就绪 2 已提交等结果页
  private a2dPhase: number = 0;
  private a2dRetry: number = 0;
  private a2dJpegB64: string = '';
  private a2dTimer: number = -1;
  // CF 风控：form.submit() 无 Turnstile token 会被 403，主文档 HTTP 错误回首页重提（≤3 次）
  private a2dHttpRetry: number = 0;
  private lastA2dHttpErrorAt: number = 0;
  private a2dInjecting: boolean = false;
  private a2dProbing: boolean = false;
  /** CF 拦截兜底：WebView 全屏转手动模式（自动填图 + 用户真实手势过盾/点搜索），返回键取消 */
  @Local a2dManual: boolean = false;
  // 手动模式首页就绪后自动把图填入 file input（不提交），搜索按钮留给用户真实手势
  @Local a2dManualFill: boolean = false;
  private fillRetry: number = 0;
  private manualProbing: boolean = false;

  aboutToDisappear(): void {
    this.clearA2dState();
  }

  build() {
    NaviContainer({
      title: $r('app.string.image_search_result_title'),
      buttons: this.titleBarButtons(),
      content: () => {
        this.Content()
      },
      onReady: (ctx: NavDestinationContext) => {
        const p = ctx.pathInfo.param as ImageSearchResultParams | null;
        if (p !== null) {
          this.source = p.source;
          this.pickedUri = p.pickedUri;
          this.startSearch();
        }
      },
      onBackPressed: () => {
        // 手动过盾/搜索期间：返回键先取消手动模式（回失败态可重试），再按返回才退出页面
        if (this.a2dManual) {
          this.exitManual();
          return true;
        }
        return false;
      }
    })
  }

  /** 开始/重新搜索（当前 pickedUri + source） */
  private async startSearch(): Promise<void> {
    if (this.searching) {
      return;
    }
    this.searching = true;
    this.phase = 1;
    this.matches = [];
    this.errorMessage = '';
    try {
      const jpeg = await compressToJpegBuffer(this.pickedUri);
      if (this.source === 'ascii2d') {
        // ascii2d CF 盾：隐藏 WebView 内填表提交，结果页 HTML 取回原生解析
        this.a2dJpegB64 = new util.Base64Helper().encodeToStringSync(new Uint8Array(jpeg));
        this.a2dPhase = 1;
        this.a2dRetry = 0;
        this.a2dHttpRetry = 0;
        this.a2dTimer = setTimeout(() => {
          if (this.a2dPhase !== 0) {
            this.failA2d('ascii2d 上传超时');
          }
        }, 45000);
        this.ascii2dWebCtrl.loadUrl(sourceHome('ascii2d'));
      } else {
        this.matches = await searchImageBySource(this.source, jpeg);
        this.phase = 2;
        logger.warn(`image search (${this.source}) done: ${this.matches.length} matches`);
      }
    } catch (e) {
      const err = e as BusinessError;
      this.errorMessage = err.message || JSON.stringify(e);
      this.phase = 3;
      logger.error(`image search (${this.source}) failed: ${this.errorMessage}`);
    } finally {
      this.searching = false;
    }
  }

  /** 页内重选图片：重新打开系统选图器，选完直接重新搜索（不退回入口页） */
  private async repickAndSearch(): Promise<void> {
    const uri = await pickImageUri();
    if (!uri) {
      return;
    }
    this.pickedUri = uri;
    this.startSearch();
  }

  /** 隐藏 WebView 页面加载完成：驱动 ascii2d 填表提交/取结果；手动模式驱动填图/探测结果页 */
  private handleA2dPageEnd(): void {
    if (this.source !== 'ascii2d') {
      return;
    }
    let url = '';
    try {
      url = this.ascii2dWebCtrl.getUrl();
    } catch (e) {
      return;
    }
    if (this.a2dManual) {
      this.handleManualPageEnd(url);
      return;
    }
    if (this.a2dPhase === 0) {
      return;
    }
    if (this.a2dPhase === 1) {
      // 首页就绪：延迟注入填表脚本（若命中 CF 质询页等它自动跳转后重试）
      setTimeout(() => {
        this.injectA2dUpload();
      }, 600);
    } else if (this.a2dPhase === 2 && url.includes('/search')) {
      this.extractA2dResult();
    }
  }

  /** 手动模式页面加载完成：结果 URL 探测解析；首页就绪自动填图 */
  private handleManualPageEnd(url: string): void {
    if (url.includes('/search')) {
      this.probeManual();
      return;
    }
    if (this.a2dManualFill) {
      setTimeout(() => {
        this.fillImage();
      }, 600);
    }
  }

  /** 注入填表脚本提交 ascii2d 上传表单 */
  private injectA2dUpload(): void {
    if (this.source !== 'ascii2d' || this.a2dPhase !== 1 || this.a2dInjecting) {
      return;
    }
    this.a2dInjecting = true;
    this.ascii2dWebCtrl.runJavaScript(buildAscii2dSubmitScript(this.a2dJpegB64)).then((result: string) => {
      this.a2dInjecting = false;
      const r = normalizeScriptResult(result);
      if (r === 'ok') {
        this.a2dPhase = 2;
      } else {
        this.retryA2dInject(r);
      }
    }).catch((e: BusinessError) => {
      this.a2dInjecting = false;
      this.retryA2dInject(`runjs: ${e.message}`);
    });
  }

  /** 填表失败重试（质询页未过/表单未就绪等），超限报错 */
  private retryA2dInject(reason: string): void {
    this.a2dRetry++;
    logger.warn(`ascii2d inject retry ${this.a2dRetry}: ${reason}`);
    if (this.a2dRetry >= 6) {
      this.failA2d(`ascii2d 上传失败: ${reason}`);
      return;
    }
    setTimeout(() => {
      this.injectA2dUpload();
    }, 1500);
  }

  /** 取回结果页 HTML 前先探测内容：CF 质询页/错误页不解算；
   *  质询需用户交互时转全屏手动模式，完成后继续原生解析 */
  private extractA2dResult(): void {
    if (this.a2dProbing) {
      return;
    }
    this.a2dProbing = true;
    this.ascii2dWebCtrl.runJavaScript(buildResultProbeScript('ascii2d')).then((result: string) => {
      this.a2dProbing = false;
      const r = normalizeScriptResult(result);
      if (r === 'ok') {
        this.grabA2dHtml();
        return;
      }
      if (this.a2dPhase !== 2) {
        return;
      }
      this.a2dRetry++;
      if (r === 'challenge') {
        // Turnstile 不会自动通过：转全屏手动模式让用户过盾/手动搜索，返回键取消
        if (this.a2dRetry >= 3) {
          this.enterManual();
          return;
        }
      } else if (this.a2dRetry >= 6) {
        this.failA2d(`ascii2d 结果页加载异常: ${r}`);
        return;
      }
      setTimeout(() => {
        this.extractA2dResult();
      }, 1500);
    }).catch((e: BusinessError) => {
      this.a2dProbing = false;
      this.failA2d(`取结果页失败: ${e.message}`);
    });
  }

  /** 探测通过后取回结果页 HTML → 原生解析展示（自动模式与手动模式共用） */
  private grabA2dHtml(): void {
    this.ascii2dWebCtrl.runJavaScript('document.documentElement.outerHTML').then((result: string) => {
      const html = normalizeScriptResult(result);
      let url = '';
      try {
        url = this.ascii2dWebCtrl.getUrl() || '';
      } catch (e) {
        logger.warn(`get result url failed: ${JSON.stringify(e)}`);
      }
      this.clearA2dState();
      this.matches = parseAscii2dResults(html);
      if (this.matches.length === 0) {
        // 诊断：0 条时记录落地 URL 与正文摘要，区分「真无匹配」与「解析器与页面结构不匹配」
        const text = html.replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 200);
        logger.warn(`ascii2d result page (${url}) parsed 0 matches, body: ${text}`);
      }
      this.phase = 2;
      logger.warn(`image search (ascii2d web) done: ${this.matches.length} matches`);
    }).catch((e: BusinessError) => {
      this.failA2d(`取结果页失败: ${e.message}`);
    });
  }

  /** 进入全屏手动模式：回首页 + 自动填图，用户真实手势过盾/点搜索（Turnstile token 由真实交互产生） */
  private enterManual(): void {
    if (this.a2dTimer >= 0) {
      clearTimeout(this.a2dTimer);
      this.a2dTimer = -1;
    }
    this.a2dPhase = 0;
    this.a2dInjecting = false;
    this.a2dProbing = false;
    this.manualProbing = false;
    this.a2dRetry = 0;
    this.a2dHttpRetry = 0;
    this.fillRetry = 0;
    this.a2dManual = true;
    this.a2dManualFill = true;
    logger.warn('ascii2d manual mode entered');
    try {
      this.ascii2dWebCtrl.loadUrl(sourceHome('ascii2d'));
    } catch (e) {
      this.failA2d(`重新加载失败: ${(e as BusinessError).message}`);
    }
  }

  /** 返回键取消手动模式：回失败态，可重试或页内重选 */
  private exitManual(): void {
    this.clearA2dState();
    this.errorMessage = '已取消网页验证';
    this.phase = 3;
    logger.warn('ascii2d manual mode cancelled by back');
  }

  /** 手动模式：探测结果页，真实结果页就绪后取回解析（质询页等用户操作，轮询等待） */
  private probeManual(): void {
    if (!this.a2dManual || this.manualProbing) {
      return;
    }
    this.manualProbing = true;
    this.ascii2dWebCtrl.runJavaScript(buildResultProbeScript('ascii2d')).then((result: string) => {
      this.manualProbing = false;
      if (!this.a2dManual) {
        return;
      }
      const r = normalizeScriptResult(result);
      if (r === 'ok') {
        this.grabA2dHtml();
        return;
      }
      setTimeout(() => {
        this.probeManual();
      }, 1500);
    }).catch((e: BusinessError) => {
      this.manualProbing = false;
      if (!this.a2dManual) {
        return;
      }
      setTimeout(() => {
        this.probeManual();
      }, 1500);
    });
  }

  /** 手动模式首页就绪：把图片自动填入 file input（不提交），失败重试 3 次后交给用户手动选图 */
  private fillImage(): void {
    if (!this.a2dManual || !this.a2dManualFill || this.a2dJpegB64 === '') {
      return;
    }
    this.ascii2dWebCtrl.runJavaScript(buildFileFillScript(this.a2dJpegB64)).then((result: string) => {
      if (!this.a2dManual) {
        return;
      }
      const r = normalizeScriptResult(result);
      if (r === 'ok') {
        this.a2dManualFill = false;
        this.fillRetry = 0;
        toastUtil.showToast({ message: $r('app.string.image_autofill_hint') });
        logger.warn('ascii2d image auto-filled for manual submit');
        return;
      }
      this.retryFill(r);
    }).catch((e: BusinessError) => {
      this.retryFill(`runjs: ${e.message}`);
    });
  }

  /** 自动填图失败重试（首页表单未就绪等）；超限放弃，用户仍可在网页内手动选图 */
  private retryFill(reason: string): void {
    this.fillRetry++;
    logger.warn(`ascii2d manual auto fill retry ${this.fillRetry}: ${reason}`);
    if (this.fillRetry >= 3) {
      this.a2dManualFill = false;
      this.fillRetry = 0;
      return;
    }
    setTimeout(() => {
      this.fillImage();
    }, 1500);
  }

  private failA2d(message: string): void {
    this.clearA2dState();
    this.errorMessage = message;
    this.phase = 3;
    logger.error(`image search (ascii2d hidden web) failed: ${message}`);
  }

  private clearA2dState(): void {
    if (this.a2dTimer >= 0) {
      clearTimeout(this.a2dTimer);
      this.a2dTimer = -1;
    }
    this.a2dPhase = 0;
    this.a2dJpegB64 = '';
    this.a2dInjecting = false;
    this.a2dProbing = false;
    this.manualProbing = false;
    this.a2dManual = false;
    this.a2dManualFill = false;
    this.fillRetry = 0;
  }

  /** WebView 主文档 HTTP 错误：
   *  自动模式（CF 403 拦截 form.submit）回首页重新注入提交，超限转手动模式；
   *  手动模式（用户点搜索仍被 403）回首页重新自动填图 */
  private handleA2dHttpError(event: OnHttpErrorReceiveEvent): void {
    if (!event.request.isMainFrame()) {
      return;
    }
    const now = Date.now();
    if (now - this.lastA2dHttpErrorAt < 2000) {
      return;
    }
    this.lastA2dHttpErrorAt = now;
    const code = event.response.getResponseCode();
    if (this.a2dManual) {
      logger.warn(`ascii2d manual main frame http ${code}`);
      this.a2dManualFill = true;
      this.fillRetry = 0;
      try {
        this.ascii2dWebCtrl.loadUrl(sourceHome('ascii2d'));
      } catch (e) {
        this.failA2d(`重新加载失败: ${(e as BusinessError).message}`);
      }
      return;
    }
    if (this.a2dPhase === 0) {
      return;
    }
    this.a2dHttpRetry++;
    logger.warn(`ascii2d hidden web main frame http ${code} retry ${this.a2dHttpRetry}`);
    if (this.a2dHttpRetry >= 3) {
      // POST 持续被 403（响应体被 ArkWeb 换成错误页，无验证界面可点）：
      // 转全屏手动模式，自动填图 + 用户真实手势点搜索过盾（Turnstile token 由真实交互产生）
      this.enterManual();
      return;
    }
    this.a2dPhase = 1;
    this.a2dRetry = 0;
    try {
      this.ascii2dWebCtrl.loadUrl(sourceHome('ascii2d'));
    } catch (e) {
      this.failA2d(`重新加载失败: ${(e as BusinessError).message}`);
    }
  }

  /** 标题栏右侧菜单：结果页显示浏览器打开按钮 */
  private titleBarButtons(): NavigationMenuItem[] {
    if (this.phase !== 2) {
      return [];
    }
    const btns: NavigationMenuItem[] = [
      {
        value: '',
        symbolIcon: new SymbolGlyphModifier($r('sys.symbol.link')),
        action: () => {
          this.openInExternalBrowser();
        }
      }
    ];
    return btns;
  }

  /** 浏览器打开：ascii2d 走隐藏 WebView 搜索，结果页 URL 真实可开；
   *  iqdb/saucenao 为 POST 上传拿 HTML，无结果页 URL，退回站点首页让用户手动重搜 */
  private openInExternalBrowser(): void {
    let url = sourceHome(this.source);
    if (this.source === 'ascii2d') {
      try {
        const cur = this.ascii2dWebCtrl.getUrl() || '';
        if (/^https?:\/\//.test(cur) && cur.includes('/search')) {
          url = cur;
        }
      } catch (e) {
        logger.warn(`get ascii2d result url failed: ${JSON.stringify(e)}`);
      }
    }
    JumpUtil.goToWeb(url);
  }

  @Builder
  Content() {
    Stack() {
      // ascii2d 隐藏上传 WebView（近透明小窗：CF 质询需要真实布局与 JS 环境，纯 HTTP 直传必被 403）
      // 被 CF 拦截时全屏转手动模式，结果就绪后自动收回继续原生解析
      Web({ src: '', controller: this.ascii2dWebCtrl })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .opacity(this.a2dManual ? 1 : 0.01)
        .width(this.a2dManual ? '100%' : 320)
        .height(this.a2dManual ? '100%' : 480)
        .onPageEnd(() => {
          this.handleA2dPageEnd();
        })
        .onHttpErrorReceive((event: OnHttpErrorReceiveEvent) => {
          this.handleA2dHttpError(event);
        })

      if (this.a2dManual) {
        // 手动过盾/搜索期间只渲染 WebView 与顶部提示，状态界面（加载/结果/失败）全部不渲染，避免浮在 WebView 上层拦截触摸
        Text(this.a2dManualFill
          ? $r('app.string.image_autofill_hint')
          : $r('app.string.a2d_challenge_hint'))
          .fontSize(12)
          .fontColor(Color.White)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .backgroundColor('rgba(0,0,0,0.65)')
          .borderRadius(14)
          .constraintSize({ maxWidth: '80%' })
          .position({ x: PixState.PageMarginValue, y: 8 })
      } else if (this.phase === 1) {
        Column({ space: 16 }) {
          Image(this.pickedUri)
            .width(120)
            .height(120)
            .borderRadius(12)
            .objectFit(ImageFit.Cover)
          LoadingProgress()
            .width(32)
            .height(32)
            .color($r('sys.color.font_secondary'))
          Text($r('app.string.uploading_search'))
            .fontSize(14)
            .fontColor($r('sys.color.font_secondary'))
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      } else if (this.phase === 3) {
        Column({ space: 16 }) {
          Text($r('app.string.search_failed'))
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text(this.errorMessage)
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(4)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .textAlign(TextAlign.Center)
            .constraintSize({ maxWidth: '80%' })
          Row({ space: 12 }) {
            Button($r('app.string.retry'))
              .onClick(() => {
                this.startSearch()
              })
            Button($r('app.string.repick_image'))
              .backgroundColor($r('sys.color.comp_background_tertiary'))
              .fontColor($r('sys.color.font_primary'))
              .onClick(() => {
                this.repickAndSearch()
              })
          }
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      } else if (this.phase === 2 && this.matches.length === 0) {
        Column({ space: 16 }) {
          Text($r('app.string.no_match_found'))
            .fontSize(15)
            .fontColor($r('sys.color.font_secondary'))
          Button($r('app.string.repick_image'))
            .onClick(() => {
              this.repickAndSearch()
            })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      } else if (this.phase === 2) {
        Column() {
          Row() {
            Text($r('app.string.match_result_count', this.matches.length))
              .fontSize(12)
              .fontColor($r('sys.color.font_tertiary'))
            Blank()
            Text($r('app.string.repick_image'))
              .fontSize(13)
              .fontColor(PixState.currentThemeColor)
              .onClick(() => {
                this.repickAndSearch()
              })
          }
          .width('100%')
          .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue, top: 8, bottom: 8 })

          WaterFlow() {
            ForEach(this.matches, (match: SauceNaoMatch) => {
              FlowItem() {
                SauceNaoResultItem({ match: match })
              }
            }, (match: SauceNaoMatch) => match.key())
          }
          .rowsGap(10)
          .columnsGap(10)
          .layoutWeight(1)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .contentEndOffset(PixState.bottomRectHeight)
          .columnsTemplate(WaterFlowColumnsTemplate(PixState.widthBp))
          .margin({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
          // WaterFlowView 同款：组件边界贴住卡片，关闭自身裁剪让卡片阴影画到边界之外，
          // 由外层 Stack 在内容区边缘兜底裁剪，右列/底部阴影不再被自身裁断
          .clip(false)
        }
        .width('100%')
        .height('100%')
      }
    }
    .width('100%')
    .height('100%')
    // 兜底裁剪：WaterFlow 关闭自身裁剪后，滚动内容与卡片阴影在内容区边缘（标题栏下方/屏幕左右）由此裁断
    .clip(true)
  }
}

/** 单条匹配结果：pixiv 匹配通过 pixiv API 按需拉取详情；非 pixiv 匹配展示来源信息，点击跳浏览器打开外链 */
@ComponentV2
struct SauceNaoResultItem {

  @Param @Require match: SauceNaoMatch = new SauceNaoMatch();
  @Local illust: PixivIllust | null = null;
  @Local failed: boolean = false;

  aboutToAppear(): void {
    if (this.match.illustId > 0) {
      this.fetchDetail();
    }
  }

  private async fetchDetail(): Promise<void> {
    try {
      this.illust = await pixiv.getIllustDetail(this.match.illustId);
    } catch (e) {
      const err = e as BusinessError;
      this.failed = true;
      logger.warn(`fetch illust ${this.match.illustId} failed: ${err.message}`);
    }
  }

  private subtitleText(): string {
    const parts: string[] = [];
    if (this.match.similarity) {
      parts.push(this.match.similarity);
    }
    if (this.illust?.user?.name) {
      parts.push(this.illust.user.name);
    }
    parts.push(`#${this.match.illustId}`);
    return parts.join(' · ');
  }

  /** 非 pixiv 匹配标题兜底：标题 → 来源名 → 外链 */
  private externalTitle(): string {
    if (this.match.title) {
      return this.match.title;
    }
    if (this.match.sourceName) {
      return this.match.sourceName;
    }
    return this.match.sourceUrl;
  }

  /** 非 pixiv 匹配副标题：相似度 · 来源名 · 作者 */
  private externalSubtitle(): string {
    const parts: string[] = [];
    if (this.match.similarity) {
      parts.push(this.match.similarity);
    }
    if (this.match.sourceName && this.match.title) {
      parts.push(this.match.sourceName);
    }
    if (this.match.author) {
      parts.push(this.match.author);
    }
    return parts.join(' · ');
  }

  build() {
    Column() {
      if (this.match.illustId > 0) {
        this.PixivCardImage()
      } else {
        this.ExternalCardImage()
      }

      // 信息区：标题 + 副标题
      Column({ space: 2 }) {
        Text(this.match.illustId > 0
          ? (this.illust ? this.illust.title : `Pixiv #${this.match.illustId}`)
          : this.externalTitle())
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        if (this.match.illustId > 0) {
          Text(this.subtitleText())
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        } else if (this.externalSubtitle()) {
          Text(this.externalSubtitle())
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
      }
      .width('100%')
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .borderRadius(16)
    .clip(true)
    .backgroundColor($r('sys.color.comp_background_tertiary'))
    // 卡片阴影（WaterFlowView 主页卡片同款）
    .shadow({
      radius: 14,
      color: $r('app.color.card_shadow_color'),
      offsetX: 6,
      offsetY: 6
    })
    .onClick(() => {
      if (this.match.illustId > 0) {
        const params: DetailPageParams = { id: this.match.illustId };
        PixState.pushPage('illust_detail', params, true);
      } else if (this.match.sourceUrl) {
        JumpUtil.goToWeb(this.match.sourceUrl);
      }
    })
  }

  /** pixiv 匹配卡片图：按详情页取预览图，宽高比来自 illust 尺寸 */
  @Builder
  PixivCardImage() {
    if (this.illust) {
      PixivImageComponent({
        imageUrl: ImageUtils.getImageUrlByQuality(this.illust.image_urls, appSettings.image_preview_quality),
        imageObjectFit: ImageFit.Cover,
        imageWidth: '100%',
        imageAspectRatio: this.illust.width > 0 && this.illust.height > 0
          ? this.illust.width / this.illust.height : 1
      })
    } else {
      Column() {
        if (this.failed) {
          Text(':(')
            .fontSize(18)
            .fontColor($r('sys.color.font_tertiary'))
        } else {
          LoadingProgress()
            .width(20)
            .height(20)
            .color($r('sys.color.font_tertiary'))
        }
      }
      .width('100%')
      .aspectRatio(1)
      .justifyContent(FlexAlign.Center)
    }
  }

  /** 非 pixiv 匹配卡片图：来源缩略图按原始比例显示（不裁切） */
  @Builder
  ExternalCardImage() {
    if (this.match.thumbnailUrl) {
      Image(this.match.thumbnailUrl)
        .width('100%')
        .objectFit(ImageFit.Cover)
        .draggable(false)
        .alt($r('sys.color.comp_background_tertiary'))
    } else {
      Column()
        .width('100%')
        .aspectRatio(1)
    }
  }
}
