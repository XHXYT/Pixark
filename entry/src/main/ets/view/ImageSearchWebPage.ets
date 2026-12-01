import { NaviContainer } from "../components/NaviContainer";
import { SymbolGlyphModifier } from "@kit.ArkUI";
import { PixState } from "../entryability/AppState";
import { createLogger } from "../common/utils/Logger";
import { toastUtil } from "../common/utils/ToastUtils";
import { webview } from "@kit.ArkWeb";
import { util } from "@kit.ArkTS";
import { BusinessError } from "@kit.BasicServicesKit";
import { DetailPageParams } from "../common/entity/DetailEntity";
import { UserDetailParams } from "../common/entity/UserDetailEntity";
import { pickImageUri, compressToJpegBuffer, uploadImageBySource, injectBaseHref, sourceHome, buildAscii2dSubmitScript, buildResultProbeScript, buildFileFillScript, normalizeScriptResult, ImageSearchSource, parseImageSearchSource } from "../services/SauceNaoService";
import { SourcePill, sourceDesc } from "./ImageSearchPage";
import { appSettings } from "../common/entity/SettingsModel";
import { JumpUtil } from "../common/utils/JumpUtils";

const logger = createLogger('ImageSearchWebPage')

/** 以图搜图 WebView 模式（SauceNAO / IQDB / ascii2d 多源：上传后渲染结果页，拦截 pixiv 链接跳原生） */
@Builder
export function ImageSearchWebPageBuilder(name: string, param: Object) {
  ImageSearchWebPage()
}

@ComponentV2
struct ImageSearchWebPage {

  webviewController: webview.WebviewController = new webview.WebviewController();

  // 0 待选图 1 上传中 2 网页展示
  @Local loadState: number = 0;
  @Local pickedUri: string = '';
  /** 搜索源（SauceNAO / IQDB / ascii2d），与 appSettings.image_search_source 双向同步（持久化） */
  @Local source: ImageSearchSource = 'saucenao';

  aboutToAppear(): void {
    this.source = parseImageSearchSource(appSettings.image_search_source);
  }

  /** 切换搜索源并持久化 */
  private setSource(source: ImageSearchSource): void {
    this.source = source;
    appSettings.image_search_source = source;
  }

  // saucenao/ascii2d 走 ClashBox 等代理出口（数据中心 IP）时纯 HTTP 上传会被 Cloudflare
  // 返回质询页（CF 对非浏览器客户端尤其严格），改为在 WebView 内加载首页后注入脚本
  // 填表提交（浏览器引擎指纹与真人上传一致，可过盾）
  // 流程阶段：0 空闲 1 等首页就绪 2 已提交等结果页
  private webPhase: number = 0;
  private injectRetry: number = 0;
  private webJpegB64: string = '';
  private probeCount: number = 0;
  private probing: boolean = false;
  private mainRetry: number = 0;
  private lastHttpErrorAt: number = 0;
  /** CF 持续拦截后待自动填入网页 file input 的图片 base64（空串表示无待填） */
  private pendingAutoFill: string = '';
  private autoFillRetry: number = 0;

  /** 当前页面是否为真实 http(s) 页面（决定外部浏览器按钮显隐；loadData 的 data: 页面无法外部打开） */
  @Local canOpenExternal: boolean = false;

  private searching: boolean = false;

  build() {
    NaviContainer({
      title: $r('app.string.image_search'),
      buttons: this.titleBarButtons(),
      content: () => {
        this.Content()
      },
      onReady: (ctx: NavDestinationContext) => {
      },
      onBackPressed: () => {
        // 结果网页：流程空闲时优先回退网页历史（跳过初始空白页），无历史则回选图界面，再按返回才退出页面
        if (this.loadState === 2) {
          if (this.webPhase === 0) {
            try {
              if (this.webviewController.accessBackward()) {
                const list: webview.BackForwardList = this.webviewController.getBackForwardEntries();
                const prevUrl: string = list.getItemAtIndex(list.currentIndex - 1).historyUrl;
                if (prevUrl !== '' && !prevUrl.startsWith('about:') && !prevUrl.startsWith('data:')) {
                  this.webviewController.backward();
                  return true;
                }
              }
            } catch (e) {
              logger.warn(`web back check failed: ${JSON.stringify(e)}`);
            }
          }
          this.loadState = 0;
          this.webPhase = 0;
          this.webJpegB64 = '';
          this.pendingAutoFill = '';
          return true;
        }
        return false;
      }
    })
  }

  private async pickAndSearch(): Promise<void> {
    if (this.searching) {
      return;
    }
    try {
      const uri = await pickImageUri();
      if (!uri) {
        return;
      }
      this.pickedUri = uri;
      this.loadState = 1;
      this.searching = true;
      const jpeg = await compressToJpegBuffer(uri);
      if (this.source === 'ascii2d' || this.source === 'saucenao') {
        // CF 质询站点：纯 HTTP 上传拿到的是质询页，WebView 加载首页后注入填表提交
        this.webJpegB64 = new util.Base64Helper().encodeToStringSync(new Uint8Array(jpeg));
        this.webPhase = 1;
        this.injectRetry = 0;
        this.probeCount = 0;
        this.mainRetry = 0;
        this.pendingAutoFill = '';
        this.webviewController.loadUrl(sourceHome(this.source));
        return;
      }
      const html = await uploadImageBySource(this.source, jpeg);
      this.webviewController.loadData(injectBaseHref(html, this.source), 'text/html', 'utf-8');
      this.loadState = 2;
      logger.warn(`image search web (${this.source}) done`);
    } catch (e) {
      const err = e as BusinessError;
      logger.error(`image search web (${this.source}) failed: ${err.message}`);
      // 上传失败：退回真实网页让用户手动传图（浏览器引擎可过 CF）
      toastUtil.showToast({ message: $r('app.string.upload_failed_open_web') });
      try {
        this.webviewController.loadUrl(sourceHome(this.source));
        this.loadState = 2;
      } catch (error) {
        const e2 = error as BusinessError;
        logger.error(`loadUrl failed: ${e2.message}`);
      }
    } finally {
      this.searching = false;
    }
  }

  /** 拦截 pixiv 链接转原生页面 */
  private interceptLink(url: string): boolean {
    // 仅拦真实 http(s) 导航：data:/about: 等放行（loadData 的 data URL 内嵌 HTML 全文，会误命中 pixiv 字样）
    if (!/^https?:\/\//i.test(url)) {
      return false;
    }
    // 严格匹配 pixiv 域名，避免误伤 URL 查询参数等处携带的 pixiv 字样
    if (!/^https?:\/\/([a-zA-Z0-9-]+\.)*pixiv\.net\//i.test(url)) {
      return false;
    }
    const art = url.match(/artworks\/(\d+)/) || url.match(/illust_id=(\d+)/);
    if (art) {
      const params: DetailPageParams = { id: parseInt(art[1], 10) };
      PixState.pushPage('illust_detail', params, true);
      return true;
    }
    const usr = url.match(/users\/(\d+)/) || url.match(/member\.php\?id=(\d+)/);
    if (usr) {
      const params: UserDetailParams = { id: parseInt(usr[1], 10) };
      PixState.pushPage('user_detail', params, true);
      return true;
    }
    return false;
  }

  /** WebView 页面加载完成回调：驱动表单提交流程与结果页探测 */
  private handlePageEnd(): void {
    if (this.webPhase === 0) {
      // CF 拦截回退后的首页就绪：自动把图片填进 file input，用户只点搜索按钮
      if (this.pendingAutoFill !== '') {
        this.autoFillRetry = 0;
        setTimeout(() => {
          this.autoFillImage();
        }, 600);
      }
      return;
    }
    if (this.webPhase === 1) {
      // 首页就绪：重置本轮注入重试（CF 质询页自动跳转会再次触发本回调，每轮给足机会），延迟注入填表
      this.injectRetry = 0;
      setTimeout(() => {
        this.injectFormUpload();
      }, 600);
    } else if (this.webPhase === 2) {
      this.probeResultPage();
    }
  }

  /** 注入脚本：base64 还原成 File 塞进 file input（DataTransfer）后提交表单 */
  private injectFormUpload(): void {
    if (this.webPhase !== 1) {
      return;
    }
    this.webviewController.runJavaScript(buildAscii2dSubmitScript(this.webJpegB64)).then((result: string) => {
      if (this.webPhase !== 1) {
        return;
      }
      const r = normalizeScriptResult(result);
      if (r === 'ok') {
        this.webPhase = 2;
        this.probeCount = 0;
        logger.warn(`image search web (${this.source}) in-web form submitted`);
      } else {
        this.retryFormInject(r);
      }
    }).catch((e: BusinessError) => {
      this.retryFormInject(`runjs: ${e.message}`);
    });
  }

  /** 填表失败重试（质询页未过/表单未就绪等）；超限撤掉遮罩让用户手动过盾，
   *  webPhase 保持 1，过盾完成触发 onPageEnd 后会自动重新注入 */
  private retryFormInject(reason: string): void {
    this.injectRetry++;
    logger.warn(`form inject retry ${this.injectRetry}: ${reason}`);
    if (this.injectRetry >= 6) {
      this.injectRetry = 0;
      this.loadState = 2;
      toastUtil.showToast({ message: $r('app.string.upload_failed_open_web') });
      return;
    }
    setTimeout(() => {
      this.injectFormUpload();
    }, 1500);
  }

  /** 探测结果页：质询页 URL 与结果页相同（如 ascii2d /search 上弹盾），
   *  用「到达结果 URL 且无质询标志」判定；未就绪则轮询等待，超时展示当前页面 */
  private probeResultPage(): void {
    if (this.webPhase !== 2 || this.probing) {
      return;
    }
    this.probing = true;
    this.webviewController.runJavaScript(buildResultProbeScript(this.source)).then((result: string) => {
      this.probing = false;
      if (this.webPhase !== 2) {
        return;
      }
      const r = normalizeScriptResult(result);
      if (r === 'ok') {
        this.finishWebSearch();
        return;
      }
      this.probeCount++;
      if (this.probeCount >= 20) {
        this.finishWebSearch();
        return;
      }
      setTimeout(() => {
        this.probeResultPage();
      }, 1500);
    }).catch((e: BusinessError) => {
      this.probing = false;
      if (this.webPhase !== 2) {
        return;
      }
      this.probeCount++;
      if (this.probeCount >= 20) {
        this.finishWebSearch();
        return;
      }
      setTimeout(() => {
        this.probeResultPage();
      }, 1500);
    });
  }

  /** 结束本轮 WebView 搜索：撤遮罩展示结果页 */
  private finishWebSearch(): void {
    this.webPhase = 0;
    this.webJpegB64 = '';
    this.probeCount = 0;
    this.loadState = 2;
    this.updateExternalFlag();
    logger.warn(`image search web (${this.source}) done`);
  }

  /** 主文档加载失败（如 CF 质询后重放 403）：回首页重新走填表提交（CF cookie 已种，重试大概率直过） */
  private handleMainFrameError(event: OnErrorReceiveEvent): void {
    if (!event.request.isMainFrame() || this.webPhase === 0) {
      return;
    }
    this.mainRetry++;
    logger.warn(`web search main frame retry ${this.mainRetry}: ${event.error.getErrorInfo()}`);
    if (this.mainRetry >= 3) {
      this.finishWebSearch();
      return;
    }
    this.webPhase = 1;
    this.injectRetry = 0;
    this.probeCount = 0;
    try {
      this.webviewController.loadUrl(sourceHome(this.source));
    } catch (e) {
      const err = e as BusinessError;
      logger.error(`reload home failed: ${err.message}`);
      this.finishWebSearch();
    }
  }

  /** 主文档收到 HTTP 错误（CF 风控 403 等，ArkWeb 对状态码错误只触发本事件不触发 onErrorReceive）：回首页重新走填表提交 */
  private handleMainFrameHttpError(event: OnHttpErrorReceiveEvent): void {
    if (!event.request.isMainFrame() || this.webPhase === 0) {
      return;
    }
    const now = Date.now();
    if (now - this.lastHttpErrorAt < 2000) {
      return;
    }
    this.lastHttpErrorAt = now;
    this.mainRetry++;
    const code = event.response.getResponseCode();
    logger.warn(`web search main frame http ${code} retry ${this.mainRetry}`);
    if (this.mainRetry >= 3) {
      // 出口 IP 被 CF 持续拦截：撤遮罩回首页，自动把图片填入 file input，
      // 搜索按钮留给用户真实手势点击（Turnstile token 由真实交互产生，合成提交必被拒）
      const b64 = this.webJpegB64;
      this.finishWebSearch();
      if (b64 !== '') {
        this.pendingAutoFill = b64;
      } else {
        toastUtil.showToast({ message: $r('app.string.upload_failed_open_web') });
      }
      try {
        this.webviewController.loadUrl(sourceHome(this.source));
      } catch (e) {
        const err = e as BusinessError;
        logger.error(`reload home failed: ${err.message}`);
      }
      return;
    }
    this.webPhase = 1;
    this.injectRetry = 0;
    this.probeCount = 0;
    try {
      this.webviewController.loadUrl(sourceHome(this.source));
    } catch (e) {
      const err = e as BusinessError;
      logger.error(`reload home failed: ${err.message}`);
      this.finishWebSearch();
    }
  }

  /** CF 拦截回退：把图片自动填入网页 file input（不提交），搜索按钮留给用户点击 */
  private autoFillImage(): void {
    if (this.pendingAutoFill === '') {
      return;
    }
    this.webviewController.runJavaScript(buildFileFillScript(this.pendingAutoFill)).then((result: string) => {
      const r = normalizeScriptResult(result);
      if (r === 'ok') {
        this.pendingAutoFill = '';
        this.autoFillRetry = 0;
        logger.warn(`image search web (${this.source}) image auto-filled`);
        toastUtil.showToast({ message: $r('app.string.image_autofill_hint') });
        return;
      }
      this.retryAutoFill(r);
    }).catch((e: BusinessError) => {
      this.retryAutoFill(`runjs: ${e.message}`);
    });
  }

  /** 自动填图失败重试（首页表单未就绪等）；超限放弃，用户仍可在网页内手动选图 */
  private retryAutoFill(reason: string): void {
    this.autoFillRetry++;
    logger.warn(`auto fill retry ${this.autoFillRetry}: ${reason}`);
    if (this.autoFillRetry >= 3) {
      this.pendingAutoFill = '';
      this.autoFillRetry = 0;
      return;
    }
    setTimeout(() => {
      this.autoFillImage();
    }, 1500);
  }

  /** 刷新外部浏览器按钮显隐（仅真实 http(s) 页面可打开） */
  private updateExternalFlag(): void {
    try {
      this.canOpenExternal = /^https?:\/\//.test(this.webviewController.getUrl() || '');
    } catch (e) {
      this.canOpenExternal = false;
    }
  }

  /** 右上角按钮：当前页面交给系统浏览器打开 */
  private openInExternalBrowser(): void {
    try {
      const url = this.webviewController.getUrl();
      if (url && /^https?:\/\//.test(url)) {
        JumpUtil.goToWeb(url);
      }
    } catch (e) {
      logger.warn(`open in browser failed: ${JSON.stringify(e)}`);
    }
  }

  /** 标题栏右侧菜单：结果页为真实 http(s) 页面时显示浏览器打开按钮 */
  private titleBarButtons(): NavigationMenuItem[] {
    if (this.loadState !== 2 || !this.canOpenExternal) {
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

  @Builder
  Content() {
    Stack() {
      Web({ src: '', controller: this.webviewController })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .mixedMode(MixedMode.All)
        .onLoadIntercept((event: OnLoadInterceptEvent) => {
          return this.interceptLink(event.data.getRequestUrl());
        })
        .onPageEnd(() => {
          this.updateExternalFlag();
          this.handlePageEnd();
        })
        .onErrorReceive((event: OnErrorReceiveEvent) => {
          this.handleMainFrameError(event);
        })
        .onHttpErrorReceive((event: OnHttpErrorReceiveEvent) => {
          this.handleMainFrameHttpError(event);
        })
        .width('100%')
        .height('100%')

      if (this.loadState === 0) {
        Column({ space: 20 }) {
          SymbolGlyph($r('sys.symbol.picture_star_fill'))
            .fontSize(64)
            .fontColor([$r('sys.color.font_tertiary')])
          Text($r('app.string.image_search'))
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('sys.color.font_primary'))
          Text(sourceDesc(this.source))
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
            .textAlign(TextAlign.Center)
            .constraintSize({ maxWidth: '80%' })
          // 搜索源选择
          Row({ space: 10 }) {
            SourcePill({
              text: 'SauceNAO',
              selected: this.source === 'saucenao',
              onPillClick: () => {
                this.setSource('saucenao')
              }
            })
            SourcePill({
              text: 'IQDB',
              selected: this.source === 'iqdb',
              onPillClick: () => {
                this.setSource('iqdb')
              }
            })
            SourcePill({
              text: 'ascii2d',
              selected: this.source === 'ascii2d',
              onPillClick: () => {
                this.setSource('ascii2d')
              }
            })
          }
          Button($r('app.string.pick_image'))
            .backgroundColor(PixState.currentThemeColor)
            .onClick(() => {
              this.pickAndSearch()
            })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('sys.color.background_primary'))
      } else if (this.loadState === 1) {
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
        .backgroundColor($r('sys.color.background_primary'))
      }
    }
    .width('100%')
    .height('100%')
  }
}
