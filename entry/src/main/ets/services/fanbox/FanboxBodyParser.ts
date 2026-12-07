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

import { FanboxApiPostBodyRaw, FanboxApiBlockRaw } from './FanboxModels';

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
      pushFile(segments, f.name ?? '', f.size ?? 0, f.url ?? '');
    }
    return segments;
  }
  if (type === 'text') {
    pushText(segments, FanboxSegmentKind.Paragraph, body.text ?? '');
    return segments;
  }
  if (type === 'video') {
    pushText(segments, FanboxSegmentKind.Paragraph, body.text ?? '');
    pushText(segments, FanboxSegmentKind.Embed, '视频投稿（暂不支持播放）');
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
      pushFile(segments, f.name ?? '', f.size ?? 0, f.url ?? '');
    }
    return;
  }
  if (kind === 'embed') {
    const embed = body.embedMap?.[block.embedId ?? ''];
    if (embed) {
      pushText(segments, FanboxSegmentKind.Embed, `站外嵌入（${embed.serviceProvider ?? '外部内容'}，暂不支持显示）`);
    }
    return;
  }
  if (kind === 'url_embed') {
    const urlEmbed = body.urlEmbedMap?.[block.urlEmbedId ?? ''];
    if (urlEmbed) {
      pushText(segments, FanboxSegmentKind.Embed, `嵌入链接：${urlEmbed.url ?? '（无法解析）'}`);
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
