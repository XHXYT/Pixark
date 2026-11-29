/**
 * EPUB 3.0 生成器（纯 ArkTS，无三方依赖）
 *
 * 职责：接收结构化书稿（章节 XHTML body + 图片字节 + 元数据），
 * 生成符合规范的 .epub 字节流（本质为带约定的 ZIP，STORE 不压缩，
 * mimetype 首个且不压缩），交由调用方经文档选择器写出。
 *
 * ZIP 结构：本地文件头 → 数据 → 中央目录 → EOCD，全部 STORE（method 0），
 * 文件名 UTF-8（flag 0x0800，mimetype 为纯 ASCII 用 0）。
 */
import { util } from '@kit.ArkTS';
import { createLogger } from '../common/utils/Logger';

const logger = createLogger('EpubWriter');

/** EPUB 内嵌图片/资源文件 */
export class EpubImage {
  /** 包内路径，如 'images/img001.jpg'（相对 OEBPS/） */
  name: string = '';
  /** MIME 类型，如 'image/jpeg' */
  mime: string = '';
  /** 原始字节（图片不重编码，原样嵌入） */
  bytes: ArrayBuffer = new ArrayBuffer(0);
}

/** EPUB 章节（XHTML 文档） */
export class EpubChapter {
  /** 包内路径，如 'text/ch001.xhtml'（相对 OEBPS/） */
  fileName: string = '';
  /** 章题（XHTML <title> 与目录用） */
  title: string = '';
  /** body 内部 XHTML（不含 <body> 标签，段落/插图/跳转由调用方组装） */
  bodyHtml: string = '';
}

/** 单本 EPUB 组装片段（系列合并导出：多本片段合并进同一 EpubBook） */
export class EpubFragments {
  title: string = '';
  author: string = '';
  identifier: string = '';
  cover: EpubImage | null = null;
  chapters: EpubChapter[] = [];
  images: EpubImage[] = [];
}

/** EPUB 书稿输入 */
export class EpubBook {
  title: string = '';
  author: string = '';
  language: string = 'ja';
  /** 唯一标识（如 'pixiv-novel-12345'） */
  identifier: string = '';
  /** 封面图（可选；缺失时仅省略 cover meta） */
  cover: EpubImage | null = null;
  chapters: EpubChapter[] = [];
  images: EpubImage[] = [];
}

/** CRC32（IEEE 802.3，ZIP 标准） */
const CRC_TABLE: number[] = buildCrcTable();

function buildCrcTable(): number[] {
  const table: number[] = [];
  for (let n: number = 0; n < 256; n++) {
    let c: number = n;
    for (let k: number = 0; k < 8; k++) {
      c = (c & 1) !== 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table.push(c);
  }
  return table;
}

function crc32(bytes: Uint8Array): number {
  let crc: number = 0xFFFFFFFF;
  for (let i: number = 0; i < bytes.length; i++) {
    crc = (crc >>> 8) ^ CRC_TABLE[(crc ^ bytes[i]) & 0xFF];
  }
  return (crc ^ 0xFFFFFFFF) >>> 0;
}

/** 可增长字节缓冲（小端写入） */
class ByteWriter {
  private buf: Uint8Array;
  private len: number = 0;

  constructor(capacity: number = 65536) {
    this.buf = new Uint8Array(Math.max(capacity, 1024));
  }

  private ensure(extra: number): void {
    if (this.len + extra <= this.buf.length) {
      return;
    }
    let newSize: number = this.buf.length * 2;
    while (newSize < this.len + extra) {
      newSize *= 2;
    }
    const grown: Uint8Array = new Uint8Array(newSize);
    grown.set(this.buf.subarray(0, this.len));
    this.buf = grown;
  }

  u8(v: number): void {
    this.ensure(1);
    this.buf[this.len++] = v & 0xFF;
  }

  u16(v: number): void {
    this.ensure(2);
    this.buf[this.len++] = v & 0xFF;
    this.buf[this.len++] = (v >>> 8) & 0xFF;
  }

  u32(v: number): void {
    this.ensure(4);
    this.buf[this.len++] = v & 0xFF;
    this.buf[this.len++] = (v >>> 8) & 0xFF;
    this.buf[this.len++] = (v >>> 16) & 0xFF;
    this.buf[this.len++] = (v >>> 24) & 0xFF;
  }

  bytes(data: Uint8Array): void {
    this.ensure(data.length);
    this.buf.set(data, this.len);
    this.len += data.length;
  }

  text(s: string, encoder: util.TextEncoder): void {
    this.bytes(encoder.encodeInto(s));
  }

  length(): number {
    return this.len;
  }

  toUint8Array(): Uint8Array {
    return this.buf.slice(0, this.len);
  }
}

/** ZIP 条目 */
class ZipEntry {
  name: string = '';
  data: Uint8Array = new Uint8Array(0);
  crc: number = 0;
  offset: number = 0;
}

/** 简易 STORE ZIP 打包器（EPUB 专用：mimetype 必须首个且 STORE） */
class ZipStoreWriter {
  private entries: ZipEntry[] = [];
  private encoder: util.TextEncoder = util.TextEncoder.create('utf-8');

  add(name: string, data: Uint8Array): void {
    const entry: ZipEntry = new ZipEntry();
    entry.name = name;
    entry.data = data;
    entry.crc = crc32(data);
    this.entries.push(entry);
  }

  addText(name: string, text: string): void {
    this.add(name, this.encoder.encodeInto(text));
  }

  /** DOS 时间/日期（本地时间） */
  private static dosDateTime(now: Date): number[] {
    const year: number = Math.max(now.getFullYear(), 1980);
    const time: number = (now.getHours() << 11) | (now.getMinutes() << 5) | Math.floor(now.getSeconds() / 2);
    const date: number = ((year - 1980) << 9) | ((now.getMonth() + 1) << 5) | now.getDate();
    return [time & 0xFFFF, date & 0xFFFF];
  }

  build(): Uint8Array {
    const out: ByteWriter = new ByteWriter();
    const now: Date = new Date();
    const dos: number[] = ZipStoreWriter.dosDateTime(now);
    const dosTime: number = dos[0];
    const dosDate: number = dos[1];
    const central: ByteWriter = new ByteWriter();
    for (const entry of this.entries) {
      entry.offset = out.length();
      const nameBytes: Uint8Array = this.encoder.encodeInto(entry.name);
      const isMimetype: boolean = entry.name === 'mimetype';
      const flags: number = isMimetype ? 0 : 0x0800;
      // 本地文件头
      out.u32(0x04034B50);
      out.u16(20); // version needed
      out.u16(flags);
      out.u16(0); // method: STORE
      out.u16(dosTime);
      out.u16(dosDate);
      out.u32(entry.crc);
      out.u32(entry.data.length); // compressed
      out.u32(entry.data.length); // uncompressed
      out.u16(nameBytes.length);
      out.u16(0); // extra len
      out.bytes(nameBytes);
      out.bytes(entry.data);
      // 中央目录条目
      central.u32(0x02014B50);
      central.u16(20); // version made by
      central.u16(20); // version needed
      central.u16(flags);
      central.u16(0);
      central.u16(dosTime);
      central.u16(dosDate);
      central.u32(entry.crc);
      central.u32(entry.data.length);
      central.u32(entry.data.length);
      central.u16(nameBytes.length);
      central.u16(0); // extra
      central.u16(0); // comment
      central.u16(0); // disk start
      central.u16(0); // internal attrs
      central.u32(0); // external attrs
      central.u32(entry.offset);
      central.bytes(nameBytes);
    }
    const centralOffset: number = out.length();
    const centralBytes: Uint8Array = central.toUint8Array();
    out.bytes(centralBytes);
    // EOCD
    out.u32(0x06054B50);
    out.u16(0);
    out.u16(0);
    out.u16(this.entries.length);
    out.u16(this.entries.length);
    out.u32(centralBytes.length);
    out.u32(centralOffset);
    out.u16(0);
    return out.toUint8Array();
  }
}

/** XML 转义（文本节点/属性值通用） */
export function escapeXml(s: string): string {
  return s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

/** 从 URL 推断图片扩展名（默认 jpg） */
export function guessImageExt(url: string): string {
  const path: string = url.split('?')[0].split('#')[0];
  const dot: number = path.lastIndexOf('.');
  if (dot >= 0 && dot > path.lastIndexOf('/')) {
    const ext: string = path.substring(dot + 1).toLowerCase();
    if (ext === 'png' || ext === 'gif' || ext === 'webp') {
      return ext;
    }
    if (ext === 'jpg' || ext === 'jpeg') {
      return 'jpg';
    }
  }
  return 'jpg';
}

/** 扩展名 → MIME */
export function imageMimeOfExt(ext: string): string {
  if (ext === 'png') {
    return 'image/png';
  }
  if (ext === 'gif') {
    return 'image/gif';
  }
  if (ext === 'webp') {
    return 'image/webp';
  }
  return 'image/jpeg';
}

/** XHTML 文档骨架 */
function xhtmlDoc(title: string, bodyHtml: string, lang: string): string {
  return '<?xml version="1.0" encoding="UTF-8"?>\n' +
    '<!DOCTYPE html>\n' +
    `<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="${lang}" xml:lang="${lang}">\n` +
    '<head>\n' +
    `<title>${escapeXml(title)}</title>\n` +
    '<meta charset="UTF-8"/>\n' +
    '<link rel="stylesheet" type="text/css" href="../style.css"/>\n' +
    '</head>\n' +
    `<body>\n${bodyHtml}\n</body>\n</html>\n`;
}

const EPUB_CSS: string = 'body { line-height: 1.8; margin: 0 6%; }\n' +
  'p { margin: 0 0 0.6em 0; text-indent: 2em; }\n' +
  'h2 { text-align: center; margin: 1.5em 0 1em 0; text-indent: 0; font-size: 1.3em; }\n' +
  'div.illust { text-align: center; margin: 1em 0; page-break-inside: avoid; text-indent: 0; }\n' +
  'div.illust img { max-width: 100%; }\n' +
  'img.emoji { height: 1.2em; vertical-align: middle; }\n' +
  'p.jump { text-align: center; }\n' +
  'p.newpage { page-break-before: always; }\n';

function containerXml(): string {
  return '<?xml version="1.0" encoding="UTF-8"?>\n' +
    '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">\n' +
    '  <rootfiles>\n' +
    '    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>\n' +
    '  </rootfiles>\n' +
    '</container>\n';
}

function contentOpf(book: EpubBook): string {
  const now: Date = new Date();
  const pad: (n: number) => string = (n: number): string => String(n).padStart(2, '0');
  const modified: string = `${now.getUTCFullYear()}-${pad(now.getUTCMonth() + 1)}-${pad(now.getUTCDate())}T` +
    `${pad(now.getUTCHours())}:${pad(now.getUTCMinutes())}:${pad(now.getUTCSeconds())}Z`;
  let manifest: string = '    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>\n' +
    '    <item id="css" href="style.css" media-type="text/css"/>\n';
  let spine: string = '';
  if (book.cover !== null) {
    manifest += `    <item id="cover-image" href="${escapeXml(book.cover.name)}" media-type="${escapeXml(book.cover.mime)}" properties="cover-image"/>\n`;
  }
  for (const image of book.images) {
    manifest += `    <item id="${escapeXml(itemIdOf(image.name))}" href="${escapeXml(image.name)}" media-type="${escapeXml(image.mime)}"/>\n`;
  }
  for (const chapter of book.chapters) {
    manifest += `    <item id="${escapeXml(itemIdOf(chapter.fileName))}" href="${escapeXml(chapter.fileName)}" media-type="application/xhtml+xml"/>\n`;
    spine += `    <itemref idref="${escapeXml(itemIdOf(chapter.fileName))}"/>\n`;
  }
  return '<?xml version="1.0" encoding="UTF-8"?>\n' +
    `<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="pub-id" xml:lang="${escapeXml(book.language)}">\n` +
    '  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\n' +
    `    <dc:identifier id="pub-id">${escapeXml(book.identifier)}</dc:identifier>\n` +
    `    <dc:title>${escapeXml(book.title)}</dc:title>\n` +
    `    <dc:creator>${escapeXml(book.author)}</dc:creator>\n` +
    `    <dc:language>${escapeXml(book.language)}</dc:language>\n` +
    `    <meta property="dcterms:modified">${modified}</meta>\n` +
    (book.cover !== null ? '    <meta name="cover" content="cover-image"/>\n' : '') +
    '  </metadata>\n' +
    '  <manifest>\n' +
    manifest +
    '  </manifest>\n' +
    '  <spine>\n' +
    spine +
    '  </spine>\n' +
    '</package>\n';
}

/** 路径 → manifest id：'text/ch001.xhtml' → 'ch001'（取文件名去扩展名，安全字符替换） */
function itemIdOf(path: string): string {
  const base: string = path.split('/').pop() ?? path;
  const id: string = base.replace(/\.[^.]*$/, '').replace(/[^A-Za-z0-9_-]/g, '_');
  return id.length > 0 ? id : 'item';
}

function navXhtml(book: EpubBook): string {
  let list: string = '';
  for (const chapter of book.chapters) {
    list += `      <li><a href="${escapeXml(chapter.fileName)}">${escapeXml(chapter.title)}</a></li>\n`;
  }
  const body: string = '  <nav epub:type="toc" id="toc">\n' +
    '    <h2>目录</h2>\n' +
    '    <ol>\n' +
    list +
    '    </ol>\n' +
    '  </nav>\n';
  return '<?xml version="1.0" encoding="UTF-8"?>\n' +
    '<!DOCTYPE html>\n' +
    `<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="${escapeXml(book.language)}" xml:lang="${escapeXml(book.language)}">\n` +
    '<head>\n' +
    `<title>${escapeXml(book.title)}</title>\n` +
    '<meta charset="UTF-8"/>\n' +
    '</head>\n' +
    `<body>\n${body}</body>\n</html>\n`;
}

/**
 * 生成 EPUB 字节流。
 *
 * 条目顺序（规范要求）：mimetype（STORE，不压缩）→ META-INF/container.xml → OEBPS/*。
 */
export function buildEpubBytes(book: EpubBook): Uint8Array {
  const zip: ZipStoreWriter = new ZipStoreWriter();
  zip.addText('mimetype', 'application/epub+zip');
  zip.addText('META-INF/container.xml', containerXml());
  zip.addText('OEBPS/content.opf', contentOpf(book));
  zip.addText('OEBPS/nav.xhtml', navXhtml(book));
  zip.addText('OEBPS/style.css', EPUB_CSS);
  for (const image of book.images) {
    zip.add(`OEBPS/${image.name}`, new Uint8Array(image.bytes));
  }
  if (book.cover !== null) {
    zip.add(`OEBPS/${book.cover.name}`, new Uint8Array(book.cover.bytes));
  }
  for (const chapter of book.chapters) {
    zip.addText(`OEBPS/${chapter.fileName}`, xhtmlDoc(chapter.title, chapter.bodyHtml, book.language));
  }
  const bytes: Uint8Array = zip.build();
  logger.info(`epub built: ${bytes.length} bytes, ${book.chapters.length} chapters, ${book.images.length} images`);
  return bytes;
}
