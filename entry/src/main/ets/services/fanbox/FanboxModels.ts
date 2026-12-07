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

export interface FanboxApiCreatorListRespRaw {
  body?: FanboxApiCreatorListBodyRaw;
}

export interface FanboxApiCreatorListBodyRaw {
  creators?: FanboxApiCreatorRaw[];
}

export interface FanboxApiPostDetailRespRaw {
  body?: FanboxApiPostBodyRaw;
}

export interface FanboxApiPostBodyRaw {
  post?: FanboxApiPostRaw;
}

export interface FanboxApiPostRaw {
  id?: number;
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
  name: string = '';
  iconUrl: string = '';
  description: string = '';
  coverImageUrl: string = '';
  isFollowed: boolean = false;
  isSupported: boolean = false;
  hasAdultContent: boolean = false;
  hasPublishedPost: boolean = false;

  static fromRaw(raw: FanboxApiCreatorRaw): FanboxCreatorItem {
    const item = new FanboxCreatorItem();
    item.creatorId = raw.creatorId ?? '';
    item.name = raw.user?.name ?? '';
    item.iconUrl = raw.user?.iconUrl ?? '';
    item.description = raw.description ?? '';
    item.coverImageUrl = raw.coverImageUrl ?? '';
    item.isFollowed = raw.isFollowed ?? false;
    item.isSupported = raw.isSupported ?? false;
    item.hasAdultContent = raw.hasAdultContent ?? false;
    item.hasPublishedPost = raw.hasPublishedPost ?? false;
    return item;
  }
}

/** FANBOX 正文图床域名（originalUrl / thumbnailUrl 所在 host） */
export const FANBOX_IMAGE_HOSTS: string[] = ['downloads.fanbox.cc', 'fanbox.pixiv.net'];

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
