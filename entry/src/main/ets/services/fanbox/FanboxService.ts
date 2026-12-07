/**
 * FANBOX 客户端（api.fanbox.cc，Phase 1 实测定型架构）
 *
 * 路由结论（Phase 1 三环境矩阵）：
 * - FANBOX API 元数据一律走 ECH 网关：无代理 / 系统代理 / 本地代理端口全环境可用，
 *   不按应用网络模式分叉（ECH 是唯一全环境可用通道）
 * - 系统栈不可依赖：系统 DNS 解析 api.fanbox.cc 为污染 IP，无代理时 rcp/netstack 全超时
 * - post.info 正文被 CF 拦非浏览器 TLS（403 快速失败），唯一来源是 WebView 页面内
 *   fetch（详情页阶段接入 FanboxWebBridge）
 *
 * 认证：cookie（FANBOXSESSID），直接从 WebView cookie 存储现取（登录页登录后即生效，
 * 不另存一份）；Origin: https://www.fanbox.cc 为硬性要求，缺失一律 400。
 */

import { webview } from '@kit.ArkWeb';
import { util } from '@kit.ArkTS';
import { createLogger } from '../../common/utils/Logger';
import { echRequest } from '../direct/EchDirect';
import {
  FanboxApiPostListRespRaw,
  FanboxApiCreatorListRespRaw,
  FanboxApiPostDetailRespRaw,
  FanboxPostItem,
  FanboxCreatorItem
} from './FanboxModels';

const logger = createLogger('FanboxService');

export const FANBOX_HOME = 'https://www.fanbox.cc/';
export const FANBOX_API_BASE = 'https://api.fanbox.cc';
/** 与 FanboxLoginPage WebView 一致的 UA（cf_clearance 绑 UA，两侧必须保持相同） */
export const FANBOX_UA = 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Mobile Safari/537.36';

const REQUEST_TIMEOUT_MS = 20000;
const SESSION_COOKIE_KEY = 'FANBOXSESSID=';

/** FANBOX API 业务错误（401 未登录 / 4xx 5xx / 响应缺 body 等） */
export class FanboxApiError extends Error {
  readonly statusCode: number;
  readonly detail: string;

  constructor(message: string, statusCode: number, detail: string) {
    super(message);
    this.statusCode = statusCode;
    this.detail = detail;
  }
}

/** 投稿列表页（关注流） */
export interface FanboxPostPage {
  items: FanboxPostItem[];
  nextUrl: string;
}

class FanboxService {
  /** WebView cookie 存储中的 fanbox.cc 域完整 cookie（含 FANBOXSESSID / cf_clearance） */
  fetchCookie(): string {
    try {
      return webview.WebCookieManager.fetchCookieSync(FANBOX_HOME);
    } catch (e) {
      logger.warn(`fetchCookieSync failed: ${JSON.stringify(e)}`);
      return '';
    }
  }

  /** 是否已登录 FANBOX（未登录时 post.listHome 返回 401） */
  hasSession(): boolean {
    return this.fetchCookie().includes(SESSION_COOKIE_KEY);
  }

  /** 公共请求头（Origin 缺失 400；UA 与登录 WebView 一致，防 cf_clearance 失配） */
  private buildHeaders(): Record<string, string> {
    const headers: Record<string, string> = {
      'Cookie': this.fetchCookie(),
      'Origin': 'https://www.fanbox.cc',
      'Referer': FANBOX_HOME,
      'Accept': 'application/json',
      'User-Agent': FANBOX_UA
    };
    return headers;
  }

  /** ECH 网关 GET + 状态码校验，返回响应文本 */
  private async apiGetText(url: string): Promise<string> {
    const res = await echRequest('GET', url, this.buildHeaders(), undefined, REQUEST_TIMEOUT_MS);
    const text = this.decodeUtf8(res.body);
    if (res.status === 401) {
      throw new FanboxApiError('未登录 FANBOX', 401, this.brief(text));
    }
    if (res.status !== 200) {
      throw new FanboxApiError(`HTTP ${res.status}`, res.status, this.brief(text));
    }
    return text;
  }

  /** 首页关注流（未登录抛 FanboxApiError 401） */
  async listHome(limit: number, nextUrl?: string): Promise<FanboxPostPage> {
    const url = nextUrl !== undefined && nextUrl.length > 0
      ? nextUrl
      : `${FANBOX_API_BASE}/post.listHome?limit=${limit}`;
    const text = await this.apiGetText(url);
    const raw = JSON.parse(text) as FanboxApiPostListRespRaw;
    const body = raw.body;
    if (!body) {
      throw new FanboxApiError('响应缺少 body', 200, this.brief(text));
    }
    const items: FanboxPostItem[] = [];
    for (const post of body.items ?? []) {
      items.push(FanboxPostItem.fromRaw(post));
    }
    logger.info(`listHome: ${items.length} items, hasNext=${(body.nextUrl ?? '').length > 0}`);
    return { items: items, nextUrl: body.nextUrl ?? '' };
  }

  /** 推荐创作者（未登录返回通用推荐，单页无翻页） */
  async listRecommended(limit: number): Promise<FanboxCreatorItem[]> {
    const text = await this.apiGetText(`${FANBOX_API_BASE}/creator.listRecommended?limit=${limit}`);
    const raw = JSON.parse(text) as FanboxApiCreatorListRespRaw;
    const creators = raw.body?.creators ?? [];
    const items: FanboxCreatorItem[] = [];
    for (const creator of creators) {
      items.push(FanboxCreatorItem.fromRaw(creator));
    }
    logger.info(`listRecommended: ${items.length} creators`);
    return items;
  }

  /** 投稿元数据（响应 body.post；正文不在其中，正文走 WebView 通道） */
  async postGet(postId: string): Promise<FanboxPostItem | null> {
    const text = await this.apiGetText(`${FANBOX_API_BASE}/post.get?postId=${postId}`);
    const raw = JSON.parse(text) as FanboxApiPostDetailRespRaw;
    const post = raw.body?.post;
    return post ? FanboxPostItem.fromRaw(post) : null;
  }

  private decodeUtf8(bytes: Uint8Array): string {
    if (bytes.length === 0) {
      return '';
    }
    return util.TextDecoder.create('utf-8').decodeToString(bytes);
  }

  private brief(text: string): string {
    const t = text.replace(/\s+/g, ' ').trim();
    return t.length > 200 ? `${t.substring(0, 200)}…` : t;
  }
}

export const fanboxService = new FanboxService();
