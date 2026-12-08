import { webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { createLogger } from '../../common/utils/Logger';
import { NaviContainer } from '../../components/NaviContainer';
import { installWebSchemeHandler } from '../../services/direct/WebDirect';
import { FANBOX_HOME, FANBOX_UA, fanboxService, FanboxApiError } from '../../services/fanbox/FanboxService';
import { homeViewModel } from '../../viewmodel/HomeViewModel';

const logger = createLogger('FanboxLogin');

@Builder
export function FanboxLoginPage() {
  FanboxLoginPageComponent()
}

/**
 * FANBOX 登录页（登录获取凭证）：
 * 内嵌 fanbox.cc 网页，登录成功后从 WebView cookie 获取访问凭证（FANBOXSESSID）。
 * 注意：cookie 存在 ≠ 已登录（匿名访问也会种 FANBOXSESSID、旧凭证可能已过期），
 * 故检测到 cookie 后调用需登录接口（post.listHome）实际验证；
 * 验证通过后后台刷新首页 FANBOX 数据，返回即可见最新状态。
 * 无代理环境主文档加载失败时接管为直连通道重载（仅一次）。
 */
@ComponentV2
struct FanboxLoginPageComponent {
  webviewController: webview.WebviewController = new webview.WebviewController();
  private pageStack: NavPathStack = new NavPathStack();

  /** 是否已通过需登录接口验证（cookie 存在且 post.listHome 非 401） */
  @Local credentialReady: boolean = false;
  /** 正在通过接口验证登录 */
  @Local verifying: boolean = false;
  /** cookie 存在但已失效（接口 401），提示重新登录 */
  @Local sessionInvalid: boolean = false;

  /** 原生加载失败后已接管直连（防重复安装/重载） */
  private directFallbackInstalled: boolean = false;

  /** 登录验证通过后已触发首页刷新（防重复） */
  private refreshNotified: boolean = false;

  aboutToAppear(): void {
    // 关代理时网页打不开、onPageEnd 不触发，进页即检测本地已存 cookie
    this.checkFanboxCookie();
  }

  build() {
    NaviContainer({
      title: '登录 FANBOX',
      content: () => {
        this.Content()
      },
      onReady: (ctx) => {
        this.pageStack = ctx.pathStack
      }
    })
  }

  @Builder
  Content() {
    Column() {
      // 凭证状态
      Row({ space: 8 }) {
        SymbolGlyph(this.credentialReady ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.lock'))
          .fontSize(20)
          .fontColor([this.credentialReady ? '#FF4CAF50' : $r('sys.color.font_tertiary')])
        Text(this.statusText())
          .fontSize(13)
          .fontColor(this.credentialReady ? $r('sys.color.font_primary') : $r('sys.color.font_secondary'))
          .layoutWeight(1)
        if (this.credentialReady) {
          Button('完成')
            .fontSize(14)
            .height(32)
            .onClick(() => {
              this.pageStack.pop();
            })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 10 })

      // 登录 WebView
      Web({ src: FANBOX_HOME, controller: this.webviewController })
        .domStorageAccess(true)
        .javaScriptAccess(true)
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
          this.checkFanboxCookie();
        })
        .onErrorReceive((event) => {
          // 无代理环境：原生主文档加载失败 → 接管为 ECH 直连重载（仅一次）
          if (event.request?.isMainFrame() && !this.directFallbackInstalled) {
            this.directFallbackInstalled = true;
            logger.warn(`main frame load failed (${event.error.getErrorCode()} ${event.error.getErrorInfo()}), retry via direct pipeline`);
            installWebSchemeHandler(this.webviewController);
            try {
              this.webviewController.loadUrl(FANBOX_HOME);
            } catch (e) {
              const err = e as BusinessError;
              logger.error(`direct fallback reload failed: ${err.message}`);
            }
          }
        })
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
  }

  /** 凭证状态文案 */
  private statusText(): string {
    if (this.credentialReady) {
      return '已获取访问凭证，返回即可使用 FANBOX 功能';
    }
    if (this.verifying) {
      return '正在验证登录凭证…';
    }
    if (this.sessionInvalid) {
      return '登录凭证已失效，请在下方网页中重新登录';
    }
    return '在下方网页中登录 FANBOX，成功后自动获取访问凭证';
  }

  /** 检测 WebView cookie：存在 FANBOXSESSID 才可能已登录，再经接口实际验证 */
  private checkFanboxCookie(): void {
    if (this.credentialReady || this.verifying) {
      return;
    }
    let cookie = '';
    try {
      cookie = webview.WebCookieManager.fetchCookieSync(FANBOX_HOME);
    } catch (e) {
      const err = e as BusinessError;
      logger.error(`fetchCookieSync failed: ${err.code} ${err.message}`);
      return;
    }
    if (!cookie.includes('FANBOXSESSID=')) {
      this.sessionInvalid = false;
      return;
    }
    this.verifyCredential();
  }

  /** 调用需登录接口实际验证（cookie 存在也可能是匿名会话或已过期凭证） */
  private async verifyCredential(): Promise<void> {
    if (this.verifying || this.credentialReady) {
      return;
    }
    this.verifying = true;
    try {
      await fanboxService.listHome(1);
      this.credentialReady = true;
      this.sessionInvalid = false;
      logger.info('credential verified: logged in');
      // 登录成功瞬间：后台预取首页数据，返回时即为最新状态
      if (!this.refreshNotified) {
        this.refreshNotified = true;
        homeViewModel.loadHomeData(true);
      }
    } catch (e) {
      const err = e as FanboxApiError;
      if (err.statusCode === 401) {
        this.sessionInvalid = true;
        logger.info('credential invalid: not logged in (401)');
      } else {
        // 网络等其他错误：不改变状态，待下次页面加载重试
        logger.warn(`credential verify failed: ${err.statusCode} ${err.message}`);
      }
    } finally {
      this.verifying = false;
    }
  }
}
