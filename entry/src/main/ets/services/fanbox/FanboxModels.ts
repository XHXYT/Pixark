/**
 * FANBOX 数据模型（api.fanbox.cc）
 *
 * 原始响应结构（JSON 镜像，字段全部可选）+ 归一化模型（页面直接使用）。
 * 端点行为（Phase 1 真机实测 + Shaft 对照）：
 * - post.listHome：关注流，未登录 401；翻页游标在 body.nextUrl（api.fanbox.cc 绝对 URL）
 * - creator.listRecommended：未登录也返回通用推荐，单页无翻页
 * - post.get：投稿元数据（无正文；正文在 post.info，被 CF 拦非浏览器 TLS，走 WebView 通道）
 *
 * 注意：列表接口封面是结构化 cover.url，post.info 是平的 coverImageUrl（详情页阶段接入）。
 */

/** 响应外壳：{ body: ... }，出错时 body 为 null（error 字段形状不稳定，不做强建模） */
export interface FanboxApiPostListRespRaw {
  body?: FanboxApiPostListBodyRaw;
}

export interface FanboxApiPostListBodyRaw {
  items?: FanboxApiPostRaw[];
  nextUrl?: string;
}

/**
 * post.listCreator 响应：body.posts（实测 offset/maxId/maxPublishedDatetime 游标
 * 全被服务端忽略、无 nextUrl；翻页必须走 post.paginateCreator 的 pageUrls）
 */
export interface FanboxApiCreatorPostsRespRaw {
  body?: FanboxApiCreatorPostsBodyRaw;
}

export interface FanboxApiCreatorPostsBodyRaw {
  posts?: FanboxApiPostRaw[];
}

/** post.paginateCreator 响应：body.pageUrls（每页为 listCreator 绝对 URL，索引即页序） */
export interface FanboxApiPaginateRespRaw {
  body?: FanboxApiPaginateBodyRaw;
}

export interface FanboxApiPaginateBodyRaw {
  pageUrls?: string[];
}

/**
 * FANBOX API 错误外壳：{"error":"pop_signature_required","body":{"redirectTo":"…"}}
 * HTTP 200 返回，需先访问 redirectTo 验证页再重试原请求
 */
export interface FanboxApiErrorRespRaw {
  error?: string;
  body?: FanboxApiErrorBodyRaw;
}

export interface FanboxApiErrorBodyRaw {
  redirectTo?: string;
}

export interface FanboxApiCreatorListRespRaw {
  body?: FanboxApiCreatorListBodyRaw;
}

export interface FanboxApiCreatorListBodyRaw {
  creators?: FanboxApiCreatorRaw[];
}

/** creator.search 响应（page 从 0 起；nextPage 为空表示没有更多） */
export interface FanboxApiCreatorSearchRespRaw {
  body?: FanboxApiCreatorSearchBodyRaw;
}

export interface FanboxApiCreatorSearchBodyRaw {
  creators?: FanboxApiCreatorRaw[];
  count?: number;
  nextPage?: number | null;
}

/** 创作者搜索结果页 */
export class FanboxCreatorSearchPage {
  items: FanboxCreatorItem[] = [];
  /** 下一页页码（-1 表示没有更多） */
  nextPage: number = -1;
}

/** tag.getFeatured 响应：body.featuredTags（创作者精选标签，带封面图） */
export interface FanboxApiFeaturedTagsRespRaw {
  body?: FanboxApiFeaturedTagsBodyRaw;
}

export interface FanboxApiFeaturedTagsBodyRaw {
  featuredTags?: FanboxApiFeaturedTagRaw[];
}

export interface FanboxApiFeaturedTagRaw {
  tag?: string;
  count?: number;
  coverImageUrl?: string;
}

/** 归一化 FANBOX 标签（tag=标签名，count=投稿数，coverUrl=封面；兜底词无封面/计数） */
export class FanboxFeaturedTag {
  tag: string = '';
  count: number = 0;
  coverUrl: string = '';

  static fromRaw(raw: FanboxApiFeaturedTagRaw): FanboxFeaturedTag {
    const item = new FanboxFeaturedTag();
    item.tag = raw.tag ?? '';
    item.count = raw.count ?? 0;
    item.coverUrl = raw.coverImageUrl ?? '';
    return item;
  }
}

/** plan.listSupporting 响应：body.plans（赞助中的方案，内嵌创作者） */
export interface FanboxApiPlanListRespRaw {
  body?: FanboxApiPlanListBodyRaw;
}

export interface FanboxApiPlanListBodyRaw {
  plans?: FanboxApiPlanRaw[];
}

export interface FanboxApiPlanRaw {
  id?: string;
  title?: string;
  fee?: number;
  description?: string;
  coverImageUrl?: string;
  creatorId?: string;
  hasAdultContent?: boolean;
  creator?: FanboxApiCreatorRaw;
}

/**
 * creator.get 响应：body 即创作者对象（user/creatorId/description/isFollowed/
 * isSupported/isStopped/profileItems；实测无 postCount，端点 getCreator 已废弃 404）
 */
export interface FanboxApiCreatorDetailRespRaw {
  body?: FanboxApiCreatorDetailBodyRaw;
}

export interface FanboxApiCreatorDetailBodyRaw extends FanboxApiCreatorRaw {
  isStopped?: boolean;
  /** 外部链接（纯 URL 字符串数组） */
  profileLinks?: string[];
  hasBoothShop?: boolean;
  isAcceptingRequest?: boolean;
}

/** 创作者主页展示图（横滑一排缩略图） */
export interface FanboxApiProfileItemRaw {
  id?: string;
  type?: string;
  imageUrl?: string;
  thumbnailUrl?: string;
}

export interface FanboxApiPostDetailRespRaw {
  body?: FanboxApiPostBodyRaw;
}

export interface FanboxApiPostBodyRaw {
  post?: FanboxApiPostRaw;
}

export interface FanboxApiPostRaw {
  /** 列表接口多为字符串，post.info 为数字 */
  id?: number | string;
  title?: string;
  feeRequired?: number;
  publishedDatetime?: string;
  tags?: string[];
  likeCount?: number;
  commentCount?: number;
  isRestricted?: boolean;
  user?: FanboxApiUserRaw;
  creatorId?: string;
  hasAdultContent?: boolean;
  cover?: FanboxApiCoverRaw;
  excerpt?: string;
  /** 仅 post.info 返回（列表接口/post.get 无）：article/image/file/text/video/entry */
  type?: string;
  /** 仅 post.info 返回：正文（受限帖为 null） */
  body?: FanboxApiPostBodyRaw;
  /** 仅 post.info 返回：平的封面字段（列表接口是结构化 cover.url） */
  coverImageUrl?: string;
}

/** 正文结构（schema 抄自网页 bundle 的 TypeBox 定义，按 type 分家） */
export interface FanboxApiPostBodyRaw {
  text?: string;
  html?: string;
  videoId?: string;
  images?: FanboxApiImageRaw[];
  files?: FanboxApiFileRaw[];
  blocks?: FanboxApiBlockRaw[];
  imageMap?: Record<string, FanboxApiImageRaw>;
  fileMap?: Record<string, FanboxApiFileRaw>;
  embedMap?: Record<string, FanboxApiEmbedRaw>;
  urlEmbedMap?: Record<string, FanboxApiUrlEmbedRaw>;
}

export interface FanboxApiImageRaw {
  id?: string;
  extension?: string;
  width?: number;
  height?: number;
  originalUrl?: string;
  thumbnailUrl?: string;
}

export interface FanboxApiFileRaw {
  id?: string;
  name?: string;
  extension?: string;
  size?: number;
  url?: string;
}

/** 正文块：type 取值 p/header/image/file/embed/url_embed，每种只填自己那一个字段 */
export interface FanboxApiBlockRaw {
  type?: string;
  text?: string;
  imageId?: string;
  fileId?: string;
  embedId?: string;
  urlEmbedId?: string;
}

export interface FanboxApiEmbedRaw {
  id?: string;
  serviceProvider?: string;
  contentId?: string;
}

export interface FanboxApiUrlEmbedRaw {
  id?: string;
  type?: string;
  url?: string;
  host?: string;
  title?: string;
  description?: string;
  thumbnailUrl?: string;
  html?: string;
}

export interface FanboxApiUserRaw {
  userId?: string;
  name?: string;
  iconUrl?: string;
}

export interface FanboxApiCoverRaw {
  type?: string;
  url?: string;
}

export interface FanboxApiCreatorRaw {
  user?: FanboxApiUserRaw;
  creatorId?: string;
  description?: string;
  hasAdultContent?: boolean;
  coverImageUrl?: string;
  isFollowed?: boolean;
  isSupported?: boolean;
  hasPublishedPost?: boolean;
  /** 展示图（creator.get / creator.listRecommended 均返回） */
  profileItems?: FanboxApiProfileItemRaw[];
  category?: string;
}

/** 归一化投稿条目（列表卡片 / 详情页头部共用） */
export class FanboxPostItem {
  id: string = '';
  title: string = '';
  excerpt: string = '';
  coverUrl: string = '';
  creatorId: string = '';
  creatorName: string = '';
  creatorIconUrl: string = '';
  publishedDatetime: string = '';
  feeRequired: number = 0;
  likeCount: number = 0;
  commentCount: number = 0;
  isRestricted: boolean = false;
  hasAdultContent: boolean = false;
  /** 仅 post.info 有（article/image/file/text/video/entry） */
  type: string = '';
  tags: string[] = [];

  static fromRaw(raw: FanboxApiPostRaw): FanboxPostItem {
    const item = new FanboxPostItem();
    item.id = raw.id !== undefined ? String(raw.id) : '';
    item.title = raw.title ?? '';
    item.excerpt = raw.excerpt ?? '';
    // 列表接口给结构化 cover.url，post.info 给平的 coverImageUrl，同源两种取法
    item.coverUrl = raw.cover?.url ?? raw.coverImageUrl ?? '';
    item.creatorId = raw.creatorId ?? '';
    item.creatorName = raw.user?.name ?? '';
    item.creatorIconUrl = raw.user?.iconUrl ?? '';
    item.publishedDatetime = raw.publishedDatetime ?? '';
    item.feeRequired = raw.feeRequired ?? 0;
    item.likeCount = raw.likeCount ?? 0;
    item.commentCount = raw.commentCount ?? 0;
    item.isRestricted = raw.isRestricted ?? false;
    item.hasAdultContent = raw.hasAdultContent ?? false;
    item.type = raw.type ?? '';
    item.tags = raw.tags ?? [];
    return item;
  }
}

/** 归一化推荐创作者条目 */
export class FanboxCreatorItem {
  creatorId: string = '';
  /** pixiv 用户 ID（follow.create/delete 传它，不是 creatorId） */
  userId: string = '';
  name: string = '';
  iconUrl: string = '';
  description: string = '';
  coverImageUrl: string = '';
  isFollowed: boolean = false;
  isSupported: boolean = false;
  hasAdultContent: boolean = false;
  hasPublishedPost: boolean = false;
  /** 创作类型 slug（网页端创作者卡片副标，如 illustrations/manga） */
  category: string = '';
  /** 展示图（横滑一排，可能为空） */
  profileImages: string[] = [];

  static fromRaw(raw: FanboxApiCreatorRaw): FanboxCreatorItem {
    const item = new FanboxCreatorItem();
    item.creatorId = raw.creatorId ?? '';
    item.userId = raw.user?.userId ?? '';
    item.name = raw.user?.name ?? '';
    item.iconUrl = raw.user?.iconUrl ?? '';
    item.description = raw.description ?? '';
    item.coverImageUrl = raw.coverImageUrl ?? '';
    item.isFollowed = raw.isFollowed ?? false;
    item.isSupported = raw.isSupported ?? false;
    item.hasAdultContent = raw.hasAdultContent ?? false;
    item.hasPublishedPost = raw.hasPublishedPost ?? false;
    item.category = raw.category ?? '';
    const images: string[] = [];
    for (const pi of raw.profileItems ?? []) {
      // 列表展示图用缩略图（原图可达数 MB，148×100 槽位解码原图严重浪费）
      const url = pi.thumbnailUrl ?? pi.imageUrl ?? '';
      if (url.length > 0) {
        images.push(url);
      }
    }
    item.profileImages = images;
    return item;
  }
}

/** follow.create / follow.delete 请求体（creatorUserId 为 pixiv 用户 ID） */
export interface FanboxFollowReq {
  creatorUserId: string;
}

/** 通用响应封套（error 标志校验用） */
export interface FanboxApiSimpleRespRaw {
  error?: boolean;
  message?: string;
}

/** 归一化赞助方案条目（plan.listSupporting / plan.listCreator 共用） */
export class FanboxPlanItem {
  planId: string = '';
  title: string = '';
  fee: number = 0;
  description: string = '';
  coverImageUrl: string = '';
  creator: FanboxCreatorItem = new FanboxCreatorItem();

  static fromRaw(raw: FanboxApiPlanRaw): FanboxPlanItem {
    const item = new FanboxPlanItem();
    item.planId = raw.id ?? '';
    item.title = raw.title ?? '';
    item.fee = raw.fee ?? 0;
    item.description = raw.description ?? '';
    item.coverImageUrl = raw.coverImageUrl ?? '';
    // plan 内嵌 creator 缺失/缺 creatorId 时回退 plan 顶层字段
    const creatorRaw: FanboxApiCreatorRaw = raw.creator ?? { creatorId: raw.creatorId ?? '' };
    if (!creatorRaw.creatorId) {
      creatorRaw.creatorId = raw.creatorId ?? '';
    }
    item.creator = FanboxCreatorItem.fromRaw(creatorRaw);
    return item;
  }
}

/** 归一化创作者主页（creator.get；body 即创作者，无投稿数） */
export class FanboxCreatorDetail {
  creator: FanboxCreatorItem = new FanboxCreatorItem();
  /** pixiv 用户 ID（Booth 商店查询键） */
  userId: string = '';
  isFollowing: boolean = false;
  isSupported: boolean = false;
  isStopped: boolean = false;
  hasBoothShop: boolean = false;
  isAcceptingRequest: boolean = false;
  /** 创作者分类（如 插画/漫画/声音） */
  category: string = '';
  profileImages: string[] = [];
  /** 外部链接（URL 原文） */
  profileLinks: string[] = [];

  static fromRaw(raw: FanboxApiCreatorDetailBodyRaw): FanboxCreatorDetail {
    const item = new FanboxCreatorDetail();
    item.creator = FanboxCreatorItem.fromRaw(raw);
    item.userId = raw.user?.userId ?? '';
    item.isFollowing = raw.isFollowed ?? false;
    item.isSupported = raw.isSupported ?? false;
    item.isStopped = raw.isStopped ?? false;
    item.hasBoothShop = raw.hasBoothShop ?? false;
    item.isAcceptingRequest = raw.isAcceptingRequest ?? false;
    item.category = raw.category ?? '';
    item.profileLinks = raw.profileLinks ?? [];
    const images: string[] = [];
    for (const pi of raw.profileItems ?? []) {
      const url = pi.thumbnailUrl ?? pi.imageUrl ?? '';
      if (url.length > 0) {
        images.push(url);
      }
    }
    item.profileImages = images;
    return item;
  }
}

/**
 * Booth（pixiv 旗下电商）商店：api.booth.pm/pixiv/shops/show.json
 * FANBOX 网页端「商店」页签即此数据源；按 pixiv userId 查询，无店返回 404
 */
export interface BoothShopRespRaw {
  error?: boolean;
  message?: string;
  body?: BoothShopBodyRaw;
}

export interface BoothShopBodyRaw {
  account_name?: string;
  url?: string;
  items?: BoothItemRaw[];
  total_count?: number;
  next_page?: string;
  total_pages?: number;
}

export interface BoothItemRaw {
  id?: number;
  name?: string;
  url?: string;
  image?: string;
  price_str?: string;
  adult?: boolean;
  published_at?: string;
}

/** 归一化 Booth 商品条目 */
export class FanboxBoothItem {
  id: string = '';
  name: string = '';
  url: string = '';
  imageUrl: string = '';
  priceText: string = '';
  isAdult: boolean = false;

  static fromRaw(raw: BoothItemRaw): FanboxBoothItem {
    const item = new FanboxBoothItem();
    item.id = raw.id !== undefined ? String(raw.id) : '';
    item.name = raw.name ?? '';
    item.url = raw.url ?? '';
    item.imageUrl = raw.image ?? '';
    item.priceText = raw.price_str ?? '';
    item.isAdult = raw.adult ?? false;
    return item;
  }
}

/** 归一化 Booth 商店 */
export class FanboxBoothShop {
  accountName: string = '';
  shopUrl: string = '';
  totalCount: number = 0;
  items: FanboxBoothItem[] = [];

  static fromRaw(raw: BoothShopBodyRaw): FanboxBoothShop {
    const shop = new FanboxBoothShop();
    shop.accountName = raw.account_name ?? '';
    shop.shopUrl = raw.url ?? '';
    shop.totalCount = raw.total_count ?? 0;
    const items: FanboxBoothItem[] = [];
    for (const it of raw.items ?? []) {
      items.push(FanboxBoothItem.fromRaw(it));
    }
    shop.items = items;
    return shop;
  }
}

/**
 * 创作者页路由参数：初始页签按入口动态——
 * 投稿流入口（首页卡片头像/昵称）postsFirst=true 直达投稿页签；
 * 创作者/关注等其余入口默认个人资料页签
 */
export class FanboxCreatorRouteParams {
  creatorId: string = '';
  /** true 初始展示投稿页签；false 展示个人资料页签 */
  postsFirst: boolean = false;

  constructor(creatorId: string, postsFirst: boolean) {
    this.creatorId = creatorId;
    this.postsFirst = postsFirst;
  }
}

/**
 * FANBOX 图床域名（originalUrl / thumbnailUrl / 创作者封面头像 / Booth 商品图所在 host）：
 * - downloads.fanbox.cc / fanbox.pixiv.net：正文图
 * - pixiv.pximg.net：FANBOX 创作者封面/头像/展示图（独立于普通 i.pximg.net 图床）
 * - booth.pximg.net：Booth 商品缩略图（独立于普通 i.pximg.net 图床）
 * 这些域 ImageKnife 系统栈渲染异常（超时/不显示），由 PixivImageComponent
 * 转入应用直连缓存链（imageCache）渲染，取回走应用代理 CONNECT 隧道。
 */
export const FANBOX_IMAGE_HOSTS: string[] =
  ['downloads.fanbox.cc', 'fanbox.pixiv.net', 'pixiv.pximg.net', 'booth.pximg.net'];

/** FANBOX 网页/接口域（www 页面与 api 元数据；WebDirect 反应式接管范围） */
export const FANBOX_WEB_HOSTS: string[] = ['www.fanbox.cc', 'api.fanbox.cc'];

/**
 * 是否 FANBOX 图床图片 URL：
 * ImageKnife 系统栈渲染该域异常（V2 状态管理报错不显示），
 * 由 PixivImageComponent 转入应用直连缓存链（imageCache）渲染。
 */
export function isFanboxImageUrl(url: string): boolean {
  for (const host of FANBOX_IMAGE_HOSTS) {
    if (url.indexOf(`://${host}/`) >= 0 || url.endsWith(`://${host}`)) {
      return true;
    }
  }
  return false;
}

/** 方案详情页路由参数（fanbox_plan_detail；plan 内嵌创作者） */
export class FanboxPlanDetailParams {
  plan: FanboxPlanItem = new FanboxPlanItem();

  constructor(plan: FanboxPlanItem) {
    this.plan = plan;
  }
}

/** 通用 FANBOX WebView 页路由参数（fanbox_web；赞助支付等 App 内无法完成的流程） */
export class FanboxWebPageParams {
  title: string = '';
  url: string = '';

  constructor(title: string, url: string) {
    this.title = title;
    this.url = url;
  }
}

/** FANBOX 网页方案详情/赞助页 URL（App 内 WebView 打开，共享登录态完成支付） */
export function fanboxPlanWebUrl(creatorId: string, planId: string): string {
  return `https://www.fanbox.cc/@${creatorId}/plans/${planId}`;
}

/** 方案月费展示文本（与关注流 plan.fee 格式一致） */
export function fanboxPlanFeeText(fee: number): string {
  return fee > 0 ? `¥${fee}/月` : '免费';
}

/** post.getComments 响应（body.commentList.items + nextUrl 偏移翻页） */
export interface FanboxApiCommentListRespRaw {
  body?: FanboxApiCommentListBodyRaw;
}

export interface FanboxApiCommentListBodyRaw {
  /** 评论可见模式（OPEN / LOGIN_REQUIRED / OWNER） */
  viewMode?: string;
  commentList?: FanboxApiCommentListRaw;
}

export interface FanboxApiCommentListRaw {
  /** 顶层评论（回复嵌套在 replies 内） */
  items?: FanboxApiCommentRaw[];
  nextUrl?: string;
}

/** post.getComments 单条评论（顶层 parentCommentId/rootCommentId 为 "0"；回复嵌套 replies） */
export interface FanboxApiCommentRaw {
  id?: string;
  parentCommentId?: string;
  rootCommentId?: string;
  body?: string;
  createdDatetime?: string;
  likeCount?: number;
  isLiked?: boolean;
  isOwn?: boolean;
  isRestricted?: boolean;
  user?: FanboxApiUserRaw;
  replies?: FanboxApiCommentRaw[];
}

/** post.addComment 请求体（顶层评论 parent/root 为 "0"） */
export interface FanboxCommentCreateReq {
  postId: string;
  body: string;
  parentCommentId: string;
  rootCommentId: string;
}

/** 归一化评论条目（含一层楼中楼回复） */
export class FanboxCommentItem {
  id: string = '';
  parentCommentId: string = '0';
  rootCommentId: string = '0';
  body: string = '';
  createdDatetime: string = '';
  likeCount: number = 0;
  isLiked: boolean = false;
  isOwn: boolean = false;
  authorUserId: string = '';
  authorName: string = '';
  authorIconUrl: string = '';
  replies: FanboxCommentItem[] = [];

  static fromRaw(raw: FanboxApiCommentRaw): FanboxCommentItem {
    const item = new FanboxCommentItem();
    item.id = raw.id ?? '';
    item.parentCommentId = raw.parentCommentId ?? '0';
    item.rootCommentId = raw.rootCommentId ?? '0';
    item.body = raw.body ?? '';
    item.createdDatetime = raw.createdDatetime ?? '';
    item.likeCount = raw.likeCount ?? 0;
    item.isLiked = raw.isLiked ?? false;
    item.isOwn = raw.isOwn ?? false;
    item.authorUserId = raw.user?.userId ?? '';
    item.authorName = raw.user?.name ?? '';
    item.authorIconUrl = raw.user?.iconUrl ?? '';
    for (const r of raw.replies ?? []) {
      item.replies.push(FanboxCommentItem.fromRaw(r));
    }
    return item;
  }
}
