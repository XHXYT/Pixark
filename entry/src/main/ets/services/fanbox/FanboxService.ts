/**
 * FANBOX 客户端（api.fanbox.cc，Phase 1 实测定型架构）
 *
 * 路由结论（Phase 1 三环境矩阵）：
 * - FANBOX API 元数据 ECH 优先（无代理 / 系统代理 / 本地代理端口全环境可用）；
 *   ECH 冷却/故障时回退用户配置的代理（fetchViaUserProxy），网络可达时不被 ECH 拦截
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
import { getSharedHttpClient } from '../direct/DirectHttp';
import {
  FanboxApiPostListRespRaw,
  FanboxApiCreatorListRespRaw,
  FanboxApiCreatorSearchRespRaw,
  FanboxApiFeaturedTagsRespRaw,
  FanboxCreatorSearchPage,
  FanboxFeaturedTag,
  FanboxApiPostDetailRespRaw,
  FanboxApiPlanListRespRaw,
  FanboxApiCreatorDetailRespRaw,
  FanboxApiCreatorPostsRespRaw,
  FanboxApiPaginateRespRaw,
  FanboxApiSimpleRespRaw,
  FanboxApiCommentListRespRaw,
  FanboxCommentCreateReq,
  FanboxFollowReq,
  BoothShopRespRaw,
  FanboxPostItem,
  FanboxCreatorItem,
  FanboxPlanItem,
  FanboxCreatorDetail,
  FanboxCommentItem,
  FanboxBoothShop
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

/** 投稿评论列表页（post.getComments） */
export interface FanboxCommentPage {
  items: FanboxCommentItem[];
  nextUrl: string;
  /** 评论可见模式（OPEN / LOGIN_REQUIRED / PLEDGE_INSUFFICIENT / OWNER）；受限投稿 commentList 为 null */
  viewMode: string;
}

/** 链式请求结果（ECH 或用户代理回退） */
interface FanboxFetchResult {
  status: number;
  text: string;
}

/** 关注关系变更回调（关注/取关成功后广播，关注列表等自动刷新用） */
type FollowChangeListener = () => void;

class FanboxService {
  /** 关注关系变更监听器（关注/取关成功后逐一回调） */
  private readonly followListeners: Set<FollowChangeListener> = new Set();

  /** 注册关注关系变更监听（页面 aboutToAppear 时调用） */
  addFollowListener(listener: FollowChangeListener): void {
    this.followListeners.add(listener);
  }

  /** 注销关注关系变更监听（页面 aboutToDisappear 时调用） */
  removeFollowListener(listener: FollowChangeListener): void {
    this.followListeners.delete(listener);
  }

  private notifyFollowChanged(): void {
    for (const listener of this.followListeners) {
      try {
        listener();
      } catch (e) {
        logger.warn(`follow listener failed: ${JSON.stringify(e)}`);
      }
    }
  }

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

  /**
   * ECH 优先请求；ECH 冷却/网络故障时回退用户配置的代理（无代理或代理也失败则抛原始 ECH 错误）。
   * 不进 DirectHttp 的多级回退链：避免再撞一次冷却闸门、再等系统栈超时。
   */
  private async requestViaChain(method: string, url: string, headers: Record<string, string>,
    body?: string): Promise<FanboxFetchResult> {
    try {
      const bytes = body === undefined ? undefined
        : new Uint8Array(util.TextEncoder.create('utf-8').encodeInto(body));
      const res = await echRequest(method, url, headers, bytes, REQUEST_TIMEOUT_MS);
      return { status: res.status, text: this.decodeUtf8(res.body) };
    } catch (e) {
      const raw = await getSharedHttpClient().fetchViaUserProxy(method, url, headers, body);
      if (raw === null) {
        throw e;
      }
      return { status: raw.status, text: this.decodeUtf8(new Uint8Array(raw.body)) };
    }
  }

  /** ECH 网关 GET（代理回退）+ 状态码校验，返回响应文本 */
  private async apiGetText(url: string): Promise<string> {
    const r = await this.requestViaChain('GET', url, this.buildHeaders());
    if (r.status === 401) {
      throw new FanboxApiError('未登录 FANBOX', 401, this.brief(r.text));
    }
    if (r.status !== 200) {
      throw new FanboxApiError(`HTTP ${r.status}`, r.status, this.brief(r.text));
    }
    return r.text;
  }

  /** ECH 网关 POST（JSON body，代理回退）+ 状态码与 error 标志校验，返回响应文本 */
  private async apiPostText(url: string, json: string, csrfToken: string): Promise<string> {
    const headers: Record<string, string> = this.buildHeaders();
    headers['Content-Type'] = 'application/json';
    if (csrfToken.length > 0) {
      headers['X-CSRF-Token'] = csrfToken;
    }
    const r = await this.requestViaChain('POST', url, headers, json);
    if (r.status === 401) {
      throw new FanboxApiError('未登录 FANBOX', 401, this.brief(r.text));
    }
    if (r.status !== 200) {
      throw new FanboxApiError(`HTTP ${r.status}`, r.status, this.brief(r.text));
    }
    const raw = JSON.parse(r.text) as FanboxApiSimpleRespRaw;
    if (raw.error === true) {
      throw new FanboxApiError(raw.message ?? '业务错误', 200, this.brief(r.text));
    }
    return r.text;
  }

  /** follow 等 POST 需要的 CSRF token（www.fanbox.cc 首页 meta#metadata 内嵌，会话级） */
  private csrfToken: string = '';
  private csrfInFlight: Promise<void> | null = null;

  /** 取 CSRF token（缓存 + 并发合并；失败抛 FanboxApiError） */
  private async fetchCsrfToken(): Promise<string> {
    if (this.csrfToken.length > 0) {
      return this.csrfToken;
    }
    if (this.csrfInFlight === null) {
      this.csrfInFlight = this.doFetchCsrf().finally(() => {
        this.csrfInFlight = null;
      });
    }
    await this.csrfInFlight;
    if (this.csrfToken.length === 0) {
      throw new FanboxApiError('未获取到 csrfToken', 0, '');
    }
    return this.csrfToken;
  }

  private async doFetchCsrf(): Promise<void> {
    const text = await this.apiGetText(FANBOX_HOME);
    const m = text.match(/"csrfToken":"([0-9a-fA-F]+)"/);
    this.csrfToken = m !== null ? m[1] : '';
    if (this.csrfToken.length === 0) {
      logger.warn(`csrfToken not found in www html: ${this.brief(text)}`);
    }
  }

  /** follow.create / follow.delete 公共流程：带 CSRF，401/403 时作废 token 重取重试一次 */
  private async followAction(userId: string, endpoint: string): Promise<void> {
    const req: FanboxFollowReq = { creatorUserId: userId };
    const url = `${FANBOX_API_BASE}/${endpoint}`;
    const token = await this.fetchCsrfToken();
    try {
      await this.apiPostText(url, JSON.stringify(req), token);
    } catch (e) {
      const err = e as FanboxApiError;
      if (err.statusCode === 401 || err.statusCode === 403) {
        this.csrfToken = '';
        const retryToken = await this.fetchCsrfToken();
        await this.apiPostText(url, JSON.stringify(req), retryToken);
      } else {
        throw e;
      }
    }
    logger.info(`${endpoint} ok: ${userId}`);
    this.notifyFollowChanged();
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

  /**
   * 搜索创作者（creator.search；page 从 0 起，nextPage 为空表示没有更多）
   * 网页端同款接口，未登录也可用
   */
  async searchCreators(query: string, page: number): Promise<FanboxCreatorSearchPage> {
    const url = `${FANBOX_API_BASE}/creator.search?q=${encodeURIComponent(query)}&page=${page}`;
    const text = await this.apiGetText(url);
    const raw = JSON.parse(text) as FanboxApiCreatorSearchRespRaw;
    const creators = raw.body?.creators ?? [];
    const result = new FanboxCreatorSearchPage();
    for (const creator of creators) {
      result.items.push(FanboxCreatorItem.fromRaw(creator));
    }
    const next = raw.body?.nextPage;
    result.nextPage = next !== undefined && next !== null ? next : -1;
    logger.info(`searchCreators '${query}' page ${page}: ${result.items.length} creators, next=${result.nextPage}`);
    return result;
  }

  /**
   * 创作者精选标签（tag.getFeatured；带封面图与投稿数，未登录可用）
   * 用于搜索页「推荐标签」网格的数据源（多个创作者合并）
   */
  async getFeaturedTags(creatorId: string): Promise<FanboxFeaturedTag[]> {
    const text = await this.apiGetText(`${FANBOX_API_BASE}/tag.getFeatured?creatorId=${encodeURIComponent(creatorId)}`);
    const raw = JSON.parse(text) as FanboxApiFeaturedTagsRespRaw;
    const items: FanboxFeaturedTag[] = [];
    for (const t of raw.body?.featuredTags ?? []) {
      if ((t.tag ?? '').length > 0) {
        items.push(FanboxFeaturedTag.fromRaw(t));
      }
    }
    return items;
  }

  /**
   * 标签投稿列表（post.listTagged；FANBOX 网页标签页同款，未登录可用）
   * 翻页走响应 body.nextUrl（绝对 URL，含 page 游标）
   */
  async listTaggedPosts(tag: string, nextUrl?: string): Promise<FanboxPostPage> {
    const url = nextUrl !== undefined && nextUrl.length > 0
      ? nextUrl
      : `${FANBOX_API_BASE}/post.listTagged?tag=${encodeURIComponent(tag)}`;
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
    logger.info(`listTaggedPosts '${tag}': ${items.length} items, hasNext=${(body.nextUrl ?? '').length > 0}`);
    return { items: items, nextUrl: body.nextUrl ?? '' };
  }

  /** 投稿元数据（响应 body.post；正文不在其中，正文走 WebView 通道） */
  async postGet(postId: string): Promise<FanboxPostItem | null> {
    const text = await this.apiGetText(`${FANBOX_API_BASE}/post.get?postId=${postId}`);
    const raw = JSON.parse(text) as FanboxApiPostDetailRespRaw;
    const post = raw.body?.post;
    return post ? FanboxPostItem.fromRaw(post) : null;
  }

  /**
   * 投稿评论列表（post.getComments；顶层评论 + 嵌套 replies）。
   * 受限投稿（未赞助，viewMode=PLEDGE_INSUFFICIENT）commentList 为 null：视为无可见评论不报错。
   */
  async listPostComments(postId: string, nextUrl?: string): Promise<FanboxCommentPage> {
    const url = nextUrl !== undefined && nextUrl.length > 0
      ? nextUrl
      : `${FANBOX_API_BASE}/post.getComments?postId=${postId}&limit=10&offset=0`;
    const text = await this.apiGetText(url);
    const raw = JSON.parse(text) as FanboxApiCommentListRespRaw;
    // 受限投稿（未赞助）commentList 为 JSON null（非 undefined），truthiness 一并兜住
    const list = raw.body?.commentList;
    const items: FanboxCommentItem[] = [];
    if (list) {
      for (const c of list.items ?? []) {
        items.push(FanboxCommentItem.fromRaw(c));
      }
    }
    const viewMode = raw.body?.viewMode ?? '';
    const pageNextUrl = list ? list.nextUrl ?? '' : '';
    logger.info(`listPostComments: ${postId}, ${items.length} items, viewMode=${viewMode}, ` +
      `hasNext=${pageNextUrl.length > 0}`);
    return {
      items: items,
      nextUrl: pageNextUrl,
      viewMode: viewMode
    };
  }

  /**
   * 发表投稿评论（post.addComment，带 CSRF；未登录 401）。
   * 顶层评论 parent/root 传 "0"；回复时 parent=目标评论 id、root=根评论 id；
   * 401/403 时作废 CSRF token 重取重试一次。
   */
  async createPostComment(postId: string, body: string, parentCommentId: string,
    rootCommentId: string): Promise<void> {
    const req: FanboxCommentCreateReq = {
      postId: postId,
      body: body,
      parentCommentId: parentCommentId.length > 0 ? parentCommentId : '0',
      rootCommentId: rootCommentId.length > 0 ? rootCommentId : '0'
    };
    const url = `${FANBOX_API_BASE}/post.addComment`;
    const token = await this.fetchCsrfToken();
    try {
      await this.apiPostText(url, JSON.stringify(req), token);
    } catch (e) {
      const err = e as FanboxApiError;
      if (err.statusCode === 401 || err.statusCode === 403) {
        this.csrfToken = '';
        const retryToken = await this.fetchCsrfToken();
        await this.apiPostText(url, JSON.stringify(req), retryToken);
      } else {
        throw e;
      }
    }
    logger.info(`createPostComment ok: post=${postId}, parent=${req.parentCommentId}, root=${req.rootCommentId}`);
  }

  /** 关注的创作者（未登录抛 FanboxApiError 401） */
  async listFollowing(limit: number): Promise<FanboxCreatorItem[]> {
    const text = await this.apiGetText(`${FANBOX_API_BASE}/creator.listFollowing?limit=${limit}`);
    const raw = JSON.parse(text) as FanboxApiCreatorListRespRaw;
    const creators = raw.body?.creators ?? [];
    const items: FanboxCreatorItem[] = [];
    for (const creator of creators) {
      items.push(FanboxCreatorItem.fromRaw(creator));
    }
    logger.info(`listFollowing: ${items.length} creators`);
    return items;
  }

  /**
   * Pixiv 关注中且已开通 FANBOX 的创作者（creator.listPixiv）：
   * 用于关注页「Pixiv 关注」区，引导把 Pixiv 关注转化为 FANBOX 关注。
   * 未登录/无会话时接口返回空列表（不抛 401）
   */
  async listPixivFollowing(): Promise<FanboxCreatorItem[]> {
    const text = await this.apiGetText(`${FANBOX_API_BASE}/creator.listPixiv`);
    const raw = JSON.parse(text) as FanboxApiCreatorListRespRaw;
    const creators = raw.body?.creators ?? [];
    const items: FanboxCreatorItem[] = [];
    for (const creator of creators) {
      items.push(FanboxCreatorItem.fromRaw(creator));
    }
    logger.info(`listPixivFollowing: ${items.length} creators`);
    return items;
  }

  /** 赞助中的方案（内嵌创作者；未登录抛 FanboxApiError 401） */
  async listSupporting(): Promise<FanboxPlanItem[]> {
    const text = await this.apiGetText(`${FANBOX_API_BASE}/plan.listSupporting`);
    const raw = JSON.parse(text) as FanboxApiPlanListRespRaw;
    const plans = raw.body?.plans ?? [];
    const items: FanboxPlanItem[] = [];
    for (const plan of plans) {
      items.push(FanboxPlanItem.fromRaw(plan));
    }
    logger.info(`listSupporting: ${items.length} plans`);
    return items;
  }

  /**
   * 创作者投稿分页索引：post.paginateCreator 返回每页 listCreator 绝对 URL
   * （索引即页序，pageUrls[0] 为最新一页；实测 51 页×10 条）
   */
  async listCreatorPageUrls(creatorId: string, limit: number): Promise<string[]> {
    const text = await this.apiGetText(
      `${FANBOX_API_BASE}/post.paginateCreator?creatorId=${encodeURIComponent(creatorId)}&limit=${limit}`);
    const raw = JSON.parse(text) as FanboxApiPaginateRespRaw;
    const urls = raw.body?.pageUrls ?? [];
    logger.info(`listCreatorPageUrls: ${creatorId}, ${urls.length} pages`);
    return urls;
  }

  /** 拉取一页创作者投稿（pageUrls[i]；响应 body.posts，无 nextUrl） */
  async listCreatorPosts(pageUrl: string): Promise<FanboxPostItem[]> {
    const text = await this.apiGetText(pageUrl);
    const raw = JSON.parse(text) as FanboxApiCreatorPostsRespRaw;
    const posts = raw.body?.posts ?? [];
    const items: FanboxPostItem[] = [];
    for (const post of posts) {
      items.push(FanboxPostItem.fromRaw(post));
    }
    logger.info(`listCreatorPosts: ${items.length} items`);
    return items;
  }

  /** 创作者主页元数据（creator.get；body 即创作者对象，无投稿数） */
  async getCreator(creatorId: string): Promise<FanboxCreatorDetail | null> {
    const text = await this.apiGetText(`${FANBOX_API_BASE}/creator.get?creatorId=${encodeURIComponent(creatorId)}`);
    const raw = JSON.parse(text) as FanboxApiCreatorDetailRespRaw;
    const body = raw.body;
    return body ? FanboxCreatorDetail.fromRaw(body) : null;
  }

  /** 创作者的赞助方案（plan.listCreator；与 plan.listSupporting 同构） */
  async listCreatorPlans(creatorId: string): Promise<FanboxPlanItem[]> {
    const text = await this.apiGetText(
      `${FANBOX_API_BASE}/plan.listCreator?creatorId=${encodeURIComponent(creatorId)}`);
    const raw = JSON.parse(text) as FanboxApiPlanListRespRaw;
    const plans = raw.body?.plans ?? [];
    const items: FanboxPlanItem[] = [];
    for (const plan of plans) {
      items.push(FanboxPlanItem.fromRaw(plan));
    }
    logger.info(`listCreatorPlans: ${creatorId}, ${items.length} plans`);
    return items;
  }

  /** Booth 商店页基准 URL（CF 后置，走 ECH 网关；FANBOX 网页端「商店」页签同源） */
  private static readonly BOOTH_SHOP_URL = 'https://api.booth.pm/pixiv/shops/show.json';

  /** 关注创作者（follow.create，creatorUserId 为 pixiv 用户 ID；未登录 401） */
  async followCreator(userId: string): Promise<void> {
    await this.followAction(userId, 'follow.create');
  }

  /** 取关创作者（follow.delete；未登录 401） */
  async unfollowCreator(userId: string): Promise<void> {
    await this.followAction(userId, 'follow.delete');
  }

  /**
   * Booth 商店（FANBOX 网页端「商店」页签数据源）。
   * 按 pixiv userId 查询；未开通/隐藏（404）返回 null。
   */
  async getBoothShop(userId: string, adult: boolean): Promise<FanboxBoothShop | null> {
    const url = `${FanboxService.BOOTH_SHOP_URL}?pixiv_user_id=${encodeURIComponent(userId)}` +
      (adult ? '&adult=include' : '');
    const headers: Record<string, string> = {
      'Accept': 'application/json',
      'User-Agent': FANBOX_UA,
      'Referer': FANBOX_HOME
    };
    const r = await this.requestViaChain('GET', url, headers);
    if (r.status === 404) {
      logger.info(`getBoothShop: no shop for user ${userId}`);
      return null;
    }
    if (r.status !== 200) {
      throw new FanboxApiError(`HTTP ${r.status}`, r.status, this.brief(r.text));
    }
    const raw = JSON.parse(r.text) as BoothShopRespRaw;
    if (raw.error === true || !raw.body) {
      logger.warn(`getBoothShop error response: ${this.brief(r.text)}`);
      return null;
    }
    const shop = FanboxBoothShop.fromRaw(raw.body);
    logger.info(`getBoothShop: ${userId}, ${shop.items.length} items, total=${shop.totalCount}`);
    return shop;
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
