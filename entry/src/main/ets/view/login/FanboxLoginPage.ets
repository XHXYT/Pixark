import { webview } from '@kit.ArkWeb';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { createLogger } from '../../common/utils/Logger';
import { NaviContainer } from '../../components/NaviContainer';
import { DirectHttpClient, HttpResponse } from '../../services/direct/DirectHttp';
import { installWebSchemeHandler } from '../../services/direct/WebDirect';
import { echRequest } from '../../services/direct/EchDirect';
import { normalizeScriptResult } from '../../services/SauceNaoService';

const logger = createLogger('FanboxLogin');

const FANBOX_HOME = 'https://www.fanbox.cc/';
const FANBOX_API = 'https://api.fanbox.cc';
const FANBOX_UA = 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Mobile Safari/537.36';

/** creator.listRecommended 响应原始结构（仅取验证所需字段） */
interface FanboxCreatorRespRaw {
  body?: FanboxCreatorListBodyRaw;
  error?: string;
}

interface FanboxCreatorListBodyRaw {
  creators?: FanboxCreatorRaw[];
}

interface FanboxCreatorRaw {
  creatorId?: string;
}

/** post.info / post.get 响应原始结构（body.post，仅取验证所需字段） */
interface FanboxInfoRespRaw {
  body?: FanboxPostWrapperRaw;
  error?: string;
}

interface FanboxPostWrapperRaw {
  post?: FanboxApiItemRaw;
}

interface FanboxApiItemRaw {
  id?: number;
  title?: string;
}

/** 页面内 fetch 轮询取回的状态结构 */
interface FanboxFetchStateRaw {
  done?: boolean;
  ok?: boolean;
  text?: string;
  err?: string;
}

/** 验证结果条目 */
@ObservedV2
class FanboxVerifyItem {
  @Trace name: string = '';
  @Trace status: string = '待运行';
  @Trace detail: string = '';

  constructor(name: string) {
    this.name = name;
  }
}

@Builder
export function FanboxLoginPage() {
  FanboxLoginPageComponent()
}

/**
 * FANBOX Phase 1 验证页（收尾轮）：
 * 前几轮已确认：ECH 网关可直连 api.fanbox.cc（C）、系统 DNS 污染导致系统栈全超时（D/E/F/G）、
 * 页面内 fetch 可过 CF（A/B）。本轮收敛为 4 项，补齐 ECH 通道下各端点的 CF 行为：
 * A 页面内 fetch post.info（WebView 通道，正文唯一来源）
 * B ECH 网关直连 creator.listRecommended（API 直连）
 * C ECH 网关直连 post.get（元数据端点）
 * D ECH 网关直连 post.info（对照 A：CF 是否拦非浏览器 TLS）
 * A/C/D 需要先在下方网页里点开任意一篇投稿（自动从 URL 捕获 postId）
 */
@ComponentV2
struct FanboxLoginPageComponent {
  webviewController: webview.WebviewController = new webview.WebviewController();
  private pageStack: NavPathStack = new NavPathStack();

  @Local cookieReady: boolean = false;
  @Local verifying: boolean = false;
  /** 兜底：上一轮真机实测有效的投稿（关代理时网页打不开，无法从 URL 捕获） */
  @Local detectedPostId: number = 11495059;
  @Local items: FanboxVerifyItem[] = [
    new FanboxVerifyItem('A. 页面内 fetch post.info（WebView 通道）'),
    new FanboxVerifyItem('B. ECH 网关直连 listRecommended'),
    new FanboxVerifyItem('C. ECH 网关直连 post.get（元数据）'),
    new FanboxVerifyItem('D. ECH 网关直连 post.info（CF 行为对照）'),
    new FanboxVerifyItem('E. rcp 直连 listRecommended（系统栈）'),
    new FanboxVerifyItem('F. http.createHttp 系统栈对照')
  ];

  /** fanbox.cc 域完整 cookie（含 FANBOXSESSID / cf_clearance） */
  private fanboxCookie: string = '';

  /** 原生加载失败后已接管直连（防重复安装/重载） */
  private directFallbackInstalled: boolean = false;

  aboutToAppear(): void {
    // 关代理时网页打不开、onPageEnd 不触发，进页即检测本地已存 cookie
    this.checkFanboxSession();
  }

  build() {
    NaviContainer({
      title: 'FANBOX 验证',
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
      // 登录态 + 验证按钮
      Row({ space: 12 }) {
        Text(this.cookieReady ? '已获取 FANBOXSESSID（登录态就绪）' : '未检测到登录态，请在下方网页中登录 FANBOX')
          .fontSize(13)
          .fontColor(this.cookieReady ? $r('sys.color.font_primary') : $r('sys.color.font_secondary'))
          .layoutWeight(1)

        Button(this.verifying ? '验证中…' : '开始验证')
          .fontSize(14)
          .height(36)
          .enabled(this.cookieReady && !this.verifying)
          .onClick(() => {
            this.startVerify();
          })
      }
      .width('100%')
      .padding({ left: 4, right: 4, top: 8, bottom: 4 })

      // postId 捕获提示（A/C/D 依赖）
      Text(this.detectedPostId > 0 ? `已捕获投稿 ID：${this.detectedPostId}（A/C/D 可用）`
        : '提示：在下方网页中点开任意一篇投稿，A/C/D 验证需要 postId')
        .fontSize(12)
        .fontColor(this.detectedPostId > 0 ? $r('sys.color.font_primary') : $r('sys.color.font_tertiary'))
        .width('100%')
        .padding({ left: 4, right: 4, bottom: 8 })

      // 验证结果
      List({ space: 8 }) {
        ForEach(this.items, (item: FanboxVerifyItem) => {
          ListItem() {
            this.VerifyRow(item)
          }
        }, (item: FanboxVerifyItem) => item.name)
      }
      .width('100%')
      .constraintSize({ maxHeight: 380 })
      .padding({ left: 4, right: 4 })
      .scrollBar(BarState.Off)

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
          this.checkFanboxSession();
          this.capturePostIdFromUrl();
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

  @Builder
  VerifyRow(item: FanboxVerifyItem) {
    Column({ space: 4 }) {
      Row() {
        Text(item.name)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .layoutWeight(1)

        Text(item.status)
          .fontSize(12)
          .fontColor(this.statusColor(item.status))
      }
      .width('100%')

      if (item.detail.length > 0) {
        Text(item.detail)
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(10)
    .borderRadius(12)
    .backgroundColor($r('sys.color.comp_background_tertiary'))
  }

  /** 启动四项验证（串行） */
  private async startVerify(): Promise<void> {
    if (this.verifying) {
      return;
    }
    this.checkFanboxSession();
    this.capturePostIdFromUrl();
    if (!this.cookieReady) {
      this.items[0].detail = '未检测到 FANBOXSESSID，请先在下方网页登录';
      return;
    }
    this.verifying = true;
    logger.info(`startVerify begin, postId=${this.detectedPostId}`);
    // 重置所有条目
    for (const item of this.items) {
      item.status = '待运行';
      item.detail = '';
    }
    try {
      await this.verifyWebPostInfo();
      await this.verifyEchListRecommended();
      await this.verifyEchPostGet();
      await this.verifyEchPostInfo();
      await this.verifyRcpListRecommended();
      await this.verifyPlainHttp();
      logger.info('startVerify done');
    } finally {
      this.verifying = false;
    }
  }

  /** 读取 fanbox.cc 域 cookie，检测 FANBOXSESSID */
  private checkFanboxSession(): void {
    try {
      const cookie = webview.WebCookieManager.fetchCookieSync(FANBOX_HOME);
      this.fanboxCookie = cookie;
      this.cookieReady = cookie.includes('FANBOXSESSID=');
      logger.info(`checkFanboxSession: ready=${this.cookieReady}, cookieLen=${cookie.length}`);
    } catch (e) {
      const err = e as BusinessError;
      logger.error(`fetchCookieSync failed: ${err.code} ${err.message}`);
    }
  }

  /** 从 WebView 当前 URL 捕获投稿 ID（https://www.fanbox.cc/@creator/posts/<id>） */
  private capturePostIdFromUrl(): void {
    try {
      const url = this.webviewController.getUrl() ?? '';
      const match = /\/posts\/(\d+)/.exec(url);
      if (match !== null && match.length > 1) {
        const id = parseInt(match[1]);
        if (!Number.isNaN(id) && id > 0 && id !== this.detectedPostId) {
          this.detectedPostId = id;
          logger.info(`captured postId=${id} from ${url}`);
        }
      }
    } catch (e) {
      // 页面未就绪等情况忽略
    }
  }

  /** FANBOX API 公共请求头（Origin 缺失会 400） */
  private fanboxHeaders(): Record<string, string> {
    const headers: Record<string, string> = {
      'Cookie': this.fanboxCookie,
      'Origin': 'https://www.fanbox.cc',
      'Referer': FANBOX_HOME,
      'Accept': 'application/json',
      'User-Agent': FANBOX_UA
    };
    return headers;
  }

  /** A. 页面内 fetch post.info（真 WebView 环境，CF 预期放行；正文唯一来源） */
  private async verifyWebPostInfo(): Promise<void> {
    const item = this.items[0];
    if (this.detectedPostId <= 0) {
      item.status = '跳过';
      item.detail = '未捕获 postId：先在下方网页点开任意一篇投稿';
      logger.warn('A skipped: no postId');
      return;
    }
    if (!this.onFanboxPage()) {
      item.status = '跳过';
      item.detail = '当前 WebView 页面不在 fanbox.cc';
      return;
    }
    item.status = '运行中';
    try {
      const text = await this.webFetchViaPage('a', `${FANBOX_API}/post.info?postId=${this.detectedPostId}`);
      const raw = JSON.parse(text) as FanboxInfoRespRaw;
      const post = raw.body?.post;
      if (post) {
        item.status = '成功';
        item.detail = `CF 放行，拿到投稿：「${post.title ?? ''}」(len=${text.length})`;
        logger.info(`A ok: post.info via page fetch, title=${post.title ?? ''}, len=${text.length}`);
      } else {
        item.status = '失败';
        item.detail = this.brief(text);
        logger.error(`A failed: ${this.brief(text)}`);
      }
    } catch (e) {
      item.status = '失败';
      item.detail = this.brief(e.message);
      logger.error(`A failed: ${e.message}`);
    }
  }

  /** B. ECH 网关直连 creator.listRecommended（Phase 2 无 VPN 直连方案的关键验证） */
  private async verifyEchListRecommended(): Promise<void> {
    const item = this.items[1];
    item.status = '运行中';
    try {
      const res = await echRequest('GET', `${FANBOX_API}/creator.listRecommended?limit=5`,
        this.fanboxHeaders(), undefined, 20000);
      const text = this.decodeBytes(res.body);
      if (res.status === 200) {
        const raw = JSON.parse(text) as FanboxCreatorRespRaw;
        const creators = raw.body?.creators ?? [];
        item.status = '成功';
        item.detail = `ECH 网关直连成功，拿到 ${creators.length} 个创作者`;
        logger.info(`B ok: ech gateway ${creators.length} creators, len=${text.length}`);
      } else {
        item.status = '失败';
        item.detail = `HTTP ${res.status}：${this.brief(text)}`;
        logger.error(`B failed: HTTP ${res.status}, body=${this.brief(text)}`);
      }
    } catch (e) {
      item.status = '失败';
      item.detail = `请求异常：${this.brief(e.message)}`;
      logger.error(`B failed: ${e.message}`);
    }
  }

  /** C. ECH 网关直连 post.get（元数据端点，Phase 2 直连数据源） */
  private async verifyEchPostGet(): Promise<void> {
    const item = this.items[2];
    if (this.detectedPostId <= 0) {
      item.status = '跳过';
      item.detail = '未捕获 postId：先在下方网页点开任意一篇投稿';
      logger.warn('C skipped: no postId');
      return;
    }
    item.status = '运行中';
    try {
      const res = await echRequest('GET', `${FANBOX_API}/post.get?postId=${this.detectedPostId}`,
        this.fanboxHeaders(), undefined, 20000);
      const text = this.decodeBytes(res.body);
      const raw = JSON.parse(text) as FanboxInfoRespRaw;
      const post = raw.body?.post;
      if (res.status === 200 && post) {
        item.status = '成功';
        item.detail = `ECH 直连拿到元数据：「${post.title ?? ''}」（响应无正文，正常）`;
        logger.info(`C ok: post.get via ech, title=${post.title ?? ''}`);
      } else {
        item.status = '失败';
        item.detail = `HTTP ${res.status}：${this.brief(text)}`;
        logger.error(`C failed: HTTP ${res.status}, body=${this.brief(text)}`);
      }
    } catch (e) {
      item.status = '失败';
      item.detail = `请求异常：${this.brief(e.message)}`;
      logger.error(`C failed: ${e.message}`);
    }
  }

  /** D. ECH 网关直连 post.info（对照 A：CF 是否拦非浏览器 TLS；拦了则正文必须走 WebView） */
  private async verifyEchPostInfo(): Promise<void> {
    const item = this.items[3];
    if (this.detectedPostId <= 0) {
      item.status = '跳过';
      item.detail = '未捕获 postId：先在下方网页点开任意一篇投稿';
      logger.warn('D skipped: no postId');
      return;
    }
    item.status = '运行中';
    try {
      const res = await echRequest('GET', `${FANBOX_API}/post.info?postId=${this.detectedPostId}`,
        this.fanboxHeaders(), undefined, 20000);
      const text = this.decodeBytes(res.body);
      const raw = JSON.parse(text) as FanboxInfoRespRaw;
      const post = raw.body?.post;
      if (res.status === 200 && post) {
        item.status = '成功';
        item.detail = `ECH 直连即拿到正文（CF 未拦！）：「${post.title ?? ''}」(len=${text.length})`;
        logger.info(`D ok: post.info via ech, title=${post.title ?? ''}, len=${text.length}`);
      } else if (res.status === 403) {
        item.status = '失败';
        item.detail = `HTTP 403（CF 拦截非浏览器 TLS，预期；正文走 A 通道）`;
        logger.info(`D blocked by CF as expected: 403, body=${this.brief(text)}`);
      } else {
        item.status = '失败';
        item.detail = `HTTP ${res.status}：${this.brief(text)}`;
        logger.error(`D failed: HTTP ${res.status}, body=${this.brief(text)}`);
      }
    } catch (e) {
      item.status = '失败';
      item.detail = `请求异常：${this.brief(e.message)}`;
      logger.error(`D failed: ${e.message}`);
    }
  }

  /** E. rcp 系统栈直连 creator.listRecommended（验证系统代理模式下 rcp 是否跟系统代理走） */
  private async verifyRcpListRecommended(): Promise<void> {
    const item = this.items[4];
    item.status = '运行中';
    const client = new DirectHttpClient({});
    try {
      const resp: HttpResponse<FanboxCreatorRespRaw> = await client.get<FanboxCreatorRespRaw>(
        `${FANBOX_API}/creator.listRecommended?limit=5`, { headers: this.fanboxHeaders() });
      if (resp.status !== 200) {
        item.status = '失败';
        item.detail = `HTTP ${resp.status}：${this.brief(this.dataText(resp.data))}`;
        logger.error(`E failed: HTTP ${resp.status}`);
        return;
      }
      const creators = resp.data.body?.creators ?? [];
      item.status = '成功';
      item.detail = `rcp 系统栈成功，拿到 ${creators.length} 个创作者`;
      logger.info(`E ok: rcp ${creators.length} creators`);
    } catch (e) {
      item.status = '失败';
      item.detail = `请求异常：${this.brief(e.message)}`;
      logger.error(`E failed: ${e.message}`);
    }
  }

  /** F. http.createHttp 系统栈对照（netstack 是否跟系统代理走） */
  private async verifyPlainHttp(): Promise<void> {
    const item = this.items[5];
    item.status = '运行中';
    const client = http.createHttp();
    try {
      const resp = await client.request(`${FANBOX_API}/creator.listRecommended?limit=5`, {
        method: http.RequestMethod.GET,
        header: this.fanboxHeaders(),
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 30000
      });
      if (resp.responseCode === 200) {
        item.status = '成功';
        item.detail = 'http.createHttp 系统栈成功，HTTP 200';
        logger.info('F ok: plain http 200');
      } else {
        item.status = '失败';
        item.detail = `HTTP ${resp.responseCode}：${this.brief(typeof resp.result === 'string' ? resp.result : '')}`;
        logger.error(`F failed: HTTP ${resp.responseCode}`);
      }
    } catch (e) {
      item.status = '失败';
      item.detail = `请求异常：${this.brief(e.message)}`;
      logger.error(`F failed: ${e.message}`);
    } finally {
      client.destroy();
    }
  }

  /**
   * 在当前 fanbox.cc 页面内执行 fetch（credentials:'include' 自动带 cookie），
   * 结果挂到 window.__fb_<tag>，runJavaScript 轮询取回（不依赖 javaScriptProxy 注入），30s 超时兜底
   */
  private webFetchViaPage(tag: string, url: string): Promise<string> {
    return new Promise<string>((resolve, reject) => {
      const varName = `__fb_${tag}`;
      const script = `(function(){try{` +
        `window.${varName}={done:false,ok:false,text:'',err:''};` +
        `fetch('${url}',{credentials:'include'})` +
        `.then(function(r){return r.text();})` +
        `.then(function(t){window.${varName}.done=true;window.${varName}.ok=true;window.${varName}.text=t;})` +
        `.catch(function(e){window.${varName}.done=true;window.${varName}.err=String(e);});` +
        `return 'started';}catch(e){return 'err:'+e;}})()`;
      try {
        this.webviewController.runJavaScript(script, (err: BusinessError, startResult: string) => {
          if (err) {
            reject(new Error(`runJavaScript: ${err.message}`));
            return;
          }
          const started = normalizeScriptResult(startResult);
          if (started.startsWith('err:')) {
            reject(new Error(`脚本启动失败: ${started}`));
            return;
          }
          // 500ms 轮询取结果，上限 60 次（30s）
          let polls = 0;
          const poll = (): void => {
            polls++;
            if (polls > 60) {
              reject(new Error('30s 超时未拿到结果'));
              return;
            }
            this.webviewController.runJavaScript(`JSON.stringify(window.${varName}||{done:false})`,
              (pollErr: BusinessError, pollResult: string) => {
                if (pollErr) {
                  reject(new Error(`轮询失败: ${pollErr.message}`));
                  return;
                }
                let state: FanboxFetchStateRaw;
                try {
                  state = JSON.parse(normalizeScriptResult(pollResult)) as FanboxFetchStateRaw;
                } catch (e) {
                  reject(new Error('轮询结果解析失败'));
                  return;
                }
                if (state.done === true) {
                  if (state.ok === true) {
                    resolve(state.text ?? '');
                  } else {
                    reject(new Error(state.err ?? 'fetch failed'));
                  }
                  return;
                }
                setTimeout(poll, 500);
              });
          };
          setTimeout(poll, 500);
        });
      } catch (e) {
        const err = e as BusinessError;
        reject(new Error(`runJavaScript 抛出: ${err.message}`));
      }
    });
  }

  /** 当前 WebView 页面是否在 fanbox.cc 域（页面内 fetch 的执行前提） */
  private onFanboxPage(): boolean {
    try {
      const url = this.webviewController.getUrl() ?? '';
      return url.includes('fanbox.cc');
    } catch (e) {
      return false;
    }
  }

  /** 长文本截断 */
  private brief(text: string): string {
    const t = text.replace(/\s+/g, ' ').trim();
    return t.length > 160 ? `${t.substring(0, 160)}…` : t;
  }

  /** ECH 响应字节转文本 */
  private decodeBytes(bytes: Uint8Array): string {
    if (bytes.length === 0) {
      return '';
    }
    return util.TextDecoder.create('utf-8').decodeToString(bytes);
  }

  /** DirectHttp 泛型数据可能是解析后对象或纯文本，统一转展示文本 */
  private dataText(data: Object): string {
    if (typeof data === 'string') {
      return data;
    }
    return JSON.stringify(data);
  }

  private statusColor(status: string): ResourceColor {
    if (status === '成功') {
      return '#FF4CAF50';
    }
    if (status === '失败') {
      return '#FFF44336';
    }
    if (status === '运行中') {
      return $r('sys.color.font_secondary');
    }
    return $r('sys.color.font_tertiary');
  }
}
