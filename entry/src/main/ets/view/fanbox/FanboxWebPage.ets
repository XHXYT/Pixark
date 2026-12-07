import { webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { createLogger } from '../../common/utils/Logger';
import { NaviContainer } from '../../components/NaviContainer';
import { FanboxWebPageParams } from '../../services/fanbox/FanboxModels';
import { FANBOX_UA } from '../../services/fanbox/FanboxService';
import { installWebSchemeHandler } from '../../services/direct/WebDirect';

const logger = createLogger('FanboxWebPage');

@Builder
export function FanboxWebPage() {
  FanboxWebPageComponent()
}

/**
 * 通用 FANBOX WebView 页（fanbox_web，param: FanboxWebPageParams）：
 * App 内打开 fanbox.cc 网页（与登录 WebView 同 cookie 存储，自带登录态），
 * 承载赞助支付等 App 内无法完成的流程；无代理环境主文档加载失败时
 * 回退应用直连管道（与 FanboxLoginPage 同款）。
 */
@ComponentV2
struct FanboxWebPageComponent {
  @Local pageTitle: string = '';
  @Local pageUrl: string = '';
  private webviewController: webview.WebviewController = new webview.WebviewController();
  private directFallbackInstalled: boolean = false;

  private handleReady(ctx: NavDestinationContext): void {
    const p = ctx.pathInfo.param as FanboxWebPageParams | undefined;
    if (p instanceof FanboxWebPageParams) {
      this.pageTitle = p.title;
      this.pageUrl = p.url;
    }
  }

  build() {
    NaviContainer({
      title: this.pageTitle,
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
    if (this.pageUrl.length > 0) {
      Web({ src: this.pageUrl, controller: this.webviewController })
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
        .onErrorReceive((event) => {
          // 无代理环境：主文档加载失败 → 接管为应用直连重载（仅一次）
          if (event.request?.isMainFrame() && !this.directFallbackInstalled) {
            this.directFallbackInstalled = true;
            try {
              installWebSchemeHandler(this.webviewController);
              this.webviewController.loadUrl(this.pageUrl);
            } catch (e) {
              const err = e as BusinessError;
              logger.error(`direct fallback reload failed: ${err.message}`);
            }
          }
        })
        .width('100%')
        .height('100%')
    }
  }
}
