/**
 * FANBOX 正文解析（post.info 的 body → 可渲染段落序列）
 *
 * 正文按 post.type 分家（schema 抄自网页 bundle 的 TypeBox 定义）：
 * - article：blocks + 四张 map，块里只存 id，资源去 map 里查
 * - image：text + images；file：text + files；text：只有 text
 * - video：text + 外链视频（原生播不了，占位提示）
 * - entry：html 整段富文本（v1 剥标签降级为纯文本）
 * 受限帖（未赞助）服务端整块给 null，调用方按付费墙处理，不算解析失败。
 */

import { FanboxApiPostBodyRaw, FanboxApiBlockRaw, FanboxApiEmbedRaw, FanboxApiUrlEmbedRaw } from './FanboxModels';

/** 段落种类 */
export enum FanboxSegmentKind {
  Header = 'header',
  Paragraph = 'paragraph',
  Image = 'image',
  File = 'file',
  Embed = 'embed',
}

/** 归一化正文段落（每种 kind 只填对应字段） */
export class FanboxBodySegment {
  /** ForEach 稳定 key（解析期赋值） */
  key: string = '';
  kind: FanboxSegmentKind = FanboxSegmentKind.Paragraph;
  text: string = '';
  imageUrl: string = '';
  imageWidth: number = 0;
  imageHeight: number = 0;
  fileName: string = '';
  fileSize: number = 0;
  fileUrl: string = '';
  /** Embed/File 卡片的跳转/下载目标 */
  linkUrl: string = '';
  /** url_embed 卡片缩略图 */
  thumbnailUrl: string = '';
}

/** 把 post.info 的 type + body 解析为渲染段落序列；body 缺失/受限返回空数组 */
export function parseFanboxBody(type: string, body: FanboxApiPostBodyRaw | undefined): FanboxBodySegment[] {
  const segments: FanboxBodySegment[] = [];
  if (!body) {
    return segments;
  }
  if (type === 'article') {
    const blocks = body.blocks ?? [];
    for (let i = 0; i < blocks.length; i++) {
      appendBlock(segments, blocks[i], i, body);
    }
    return segments;
  }
  if (type === 'image') {
    pushText(segments, FanboxSegmentKind.Paragraph, body.text ?? '');
    const images = body.images ?? [];
    for (let i = 0; i < images.length; i++) {
      const img = images[i];
      pushImage(segments, img.originalUrl ?? '', img.width ?? 0, img.height ?? 0);
    }
    return segments;
  }
  if (type === 'file') {
    pushText(segments, FanboxSegmentKind.Paragraph, body.text ?? '');
    const files = body.files ?? [];
    for (let i = 0; i < files.length; i++) {
      const f = files[i];
      pushFile(segments, withExtension(f.name ?? '', f.extension ?? ''), f.size ?? 0, f.url ?? '');
    }
    return segments;
  }
  if (type === 'text') {
    pushText(segments, FanboxSegmentKind.Paragraph, body.text ?? '');
    return segments;
  }
  if (type === 'video') {
    pushText(segments, FanboxSegmentKind.Paragraph, body.text ?? '');
    const videoId = body.videoId ?? '';
    if (videoId.length > 0) {
      pushLinkCard(segments, '视频投稿（YouTube）', `https://www.youtube.com/watch?v=${videoId}`, '');
    } else {
      pushText(segments, FanboxSegmentKind.Embed, '视频投稿（暂不支持播放）');
    }
    return segments;
  }
  if (type === 'entry') {
    pushText(segments, FanboxSegmentKind.Paragraph, stripHtml(body.html ?? ''));
    return segments;
  }
  return segments;
}

/** article 单块 → 段落（p/header 走文本，image/file 查 map，embed/url_embed 占位） */
function appendBlock(segments: FanboxBodySegment[], block: FanboxApiBlockRaw,
  index: number, body: FanboxApiPostBodyRaw): void {
  const kind = block.type ?? '';
  if (kind === 'p') {
    pushText(segments, FanboxSegmentKind.Paragraph, block.text ?? '');
    return;
  }
  if (kind === 'header') {
    pushText(segments, FanboxSegmentKind.Header, block.text ?? '');
    return;
  }
  if (kind === 'image') {
    const img = body.imageMap?.[block.imageId ?? ''];
    if (img) {
      pushImage(segments, img.originalUrl ?? '', img.width ?? 0, img.height ?? 0);
    }
    return;
  }
  if (kind === 'file') {
    const f = body.fileMap?.[block.fileId ?? ''];
    if (f) {
      pushFile(segments, withExtension(f.name ?? '', f.extension ?? ''), f.size ?? 0, f.url ?? '');
    }
    return;
  }
  if (kind === 'embed') {
    const embed = body.embedMap?.[block.embedId ?? ''];
    if (embed) {
      pushServiceEmbedCard(segments, embed);
    }
    return;
  }
  if (kind === 'url_embed') {
    const urlEmbed = body.urlEmbedMap?.[block.urlEmbedId ?? ''];
    if (urlEmbed) {
      pushUrlEmbedCard(segments, urlEmbed);
    }
  }
}

function pushText(segments: FanboxBodySegment[], kind: FanboxSegmentKind, text: string): void {
  if (text.length === 0) {
    return;
  }
  const segment = new FanboxBodySegment();
  segment.kind = kind;
  segment.text = text;
  segment.key = `${kind}-${segments.length}`;
  segments.push(segment);
}

function pushImage(segments: FanboxBodySegment[], url: string, width: number, height: number): void {
  if (url.length === 0) {
    return;
  }
  const segment = new FanboxBodySegment();
  segment.kind = FanboxSegmentKind.Image;
  segment.imageUrl = url;
  segment.imageWidth = width;
  segment.imageHeight = height;
  segment.key = `image-${segments.length}`;
  segments.push(segment);
}

/** 附件名兜底：无扩展名（或缺失文件名）时用 extension 补齐 */
function withExtension(name: string, ext: string): string {
  if (name.length === 0) {
    return ext.length > 0 ? `file.${ext}` : 'file';
  }
  if (ext.length > 0 && !name.toLowerCase().endsWith(`.${ext.toLowerCase()}`)) {
    return `${name}.${ext}`;
  }
  return name;
}

function pushFile(segments: FanboxBodySegment[], name: string, size: number, url: string): void {
  if (url.length === 0 && name.length === 0) {
    return;
  }
  const segment = new FanboxBodySegment();
  segment.kind = FanboxSegmentKind.File;
  segment.fileName = name;
  segment.fileSize = size;
  segment.fileUrl = url;
  segment.key = `file-${segments.length}`;
  segments.push(segment);
}

/** serviceProvider 嵌入（youtube/twitter）→ 外链卡片 */
function pushServiceEmbedCard(segments: FanboxBodySegment[], embed: FanboxApiEmbedRaw): void {
  const provider = embed.serviceProvider ?? '';
  const link = serviceProviderUrl(provider, embed.contentId ?? '');
  let label = '站外嵌入';
  if (provider === 'youtube') {
    label = 'YouTube 视频';
  } else if (provider === 'twitter') {
    label = 'X（Twitter）帖子';
  }
  pushLinkCard(segments, link.length > 0 ? `${label}（点击打开）` : `${label}（${provider}，暂不支持显示）`,
    link, '');
}

/** url_embed（外链卡片）→ 缩略图 + 标题 + 跳转 */
function pushUrlEmbedCard(segments: FanboxBodySegment[], urlEmbed: FanboxApiUrlEmbedRaw): void {
  const link = resolveUrlEmbedLink(urlEmbed);
  const title = urlEmbed.title ?? '';
  const host = urlEmbed.host ?? '';
  const text = title.length > 0 ? title : (host.length > 0 ? host : (link.length > 0 ? link : '嵌入链接'));
  pushLinkCard(segments, text, link, urlEmbed.thumbnailUrl ?? '');
}

/** url_embed 跳转目标：直链优先，html 内 YouTube embed 提取次之 */
function resolveUrlEmbedLink(urlEmbed: FanboxApiUrlEmbedRaw): string {
  const url = urlEmbed.url ?? '';
  if (url.length > 0) {
    return url;
  }
  const html = urlEmbed.html ?? '';
  if (html.length > 0) {
    const match = /youtube\.com\/embed\/([\w-]{6,})/.exec(html);
    if (match !== null) {
      return `https://www.youtube.com/watch?v=${match[1]}`;
    }
  }
  return '';
}

/** serviceProvider + contentId → 外链（无法构造返回空） */
function serviceProviderUrl(provider: string, contentId: string): string {
  if (contentId.length === 0) {
    return '';
  }
  if (provider === 'youtube') {
    return `https://www.youtube.com/watch?v=${contentId}`;
  }
  if (provider === 'twitter') {
    return `https://twitter.com/i/web/status/${contentId}`;
  }
  return '';
}

/** 可跳转的 Embed 卡片段落 */
function pushLinkCard(segments: FanboxBodySegment[], text: string, linkUrl: string, thumbnailUrl: string): void {
  if (text.length === 0 && linkUrl.length === 0) {
    return;
  }
  const segment = new FanboxBodySegment();
  segment.kind = FanboxSegmentKind.Embed;
  segment.text = text;
  segment.linkUrl = linkUrl;
  segment.thumbnailUrl = thumbnailUrl;
  segment.key = `embed-${segments.length}`;
  segments.push(segment);
}

/** 剥 HTML 标签为纯文本（entry 类型 v1 降级渲染） */
function stripHtml(html: string): string {
  return html
    .replace(/<br\s*\/?>/gi, '\n')
    .replace(/<\/p>/gi, '\n\n')
    .replace(/<[^>]+>/g, '')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&amp;/g, '&')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, '\'')
    .replace(/&nbsp;/g, ' ')
    .trim();
}
