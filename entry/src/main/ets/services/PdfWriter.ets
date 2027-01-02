/**
 * 小说 PDF 生成器（基于系统 PDF Kit pdfService）
 *
 * 职责：接收块级书稿（标题/正文/插图/跳转/换页标记 + 封面字节），
 * A4 版式排版（measureText 断行、插图等比缩放、分页），
 * saveDocument 到沙箱临时文件后回读字节，交由调用方经文档选择器写出。
 *
 * 约束：PDF Kit 仅支持中国大陆（港澳台除外）设备，失败时返回 null 由调用方降级提示；
 * addTextObject 只支持按行添加，断行/分页由本模块完成；
 * addImageObject 仅接受 JPEG/PNG 沙箱文件路径，不支持格式由调用方在上游过滤。
 */
import { pdfService } from '@kit.PDFKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { display } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { _PixState } from '../entryability/AppState';
import { createLogger } from '../common/utils/Logger';

const logger = createLogger('PdfWriter');

// —— A4 版式常量（单位 pt，1 英寸 = 72 pt）——
const PAGE_W = 595.28;
const PAGE_H = 841.89;
const MARGIN_X = 56;
const MARGIN_TOP = 60;
const MARGIN_BOTTOM = 60;
const CONTENT_W = PAGE_W - MARGIN_X * 2;
const BODY_SIZE = 10.5;
const BODY_LINE = 19;
const TITLE_SIZE = 14;
const TITLE_LINE = 24;
const PARA_GAP = 8;
const MAX_IMG_H = 320;
const COLOR_BODY = 0x000000;
const COLOR_TITLE = 0x000000;
const COLOR_AUX = 0x666666;
const MEASURE_VP = 20;

/** 书稿块：文本（正文/标题/跳转/占位）或插图 */
export class PdfBlock {
  /** 'text' 文本块 / 'image' 插图块 */
  kind: 'text' | 'image' = 'text';
  /** 文本内容（text 块；image 字节不可得时的占位文本也走 text 块） */
  text: string = '';
  /** 章内标题（居中加粗） */
  isTitle: boolean = false;
  /** 块前强制换页（[newpage] / 系列新章） */
  pageBreakBefore: boolean = false;
  /** 辅助文字（跳转/占位，灰色弱化） */
  isAux: boolean = false;
  /** 插图原始字节（image 块） */
  imageBytes: ArrayBuffer = new ArrayBuffer(0);
  /** 插图扩展名（jpg/png） */
  imageExt: string = 'jpg';
}

/** PDF 书稿输入（单本；系列合并导出由调用方合并 blocks） */
export class PdfBookData {
  title: string = '';
  author: string = '';
  /** 封面原始字节（无封面时为空数组） */
  coverBytes: ArrayBuffer = new ArrayBuffer(0);
  coverExt: string = 'jpg';
  blocks: PdfBlock[] = [];
}

/** 图片像素尺寸 */
class ImagePixelSize {
  width: number = 0;
  height: number = 0;
}

/** 页面游标：当前页 + 纵向写入位置 */
class PageCursor {
  private doc: pdfService.PdfDocument;
  page: pdfService.PdfPage | null = null;
  y: number = MARGIN_TOP;
  /** createDocument 自带的初始空白页（第 0 页）是否已被复用 */
  private initialPageUsed: boolean = false;

  constructor(doc: pdfService.PdfDocument) {
    this.doc = doc;
  }

  /** 换新页：第一页复用 createDocument 自带初始页，之后插到文档末尾 */
  newPage(): void {
    if (!this.initialPageUsed && this.doc.getPageCount() > 0) {
      this.initialPageUsed = true;
      this.page = this.doc.getPage(0);
    } else {
      this.initialPageUsed = true;
      this.page = this.doc.insertBlankPage(this.doc.getPageCount(), PAGE_W, PAGE_H);
    }
    this.y = MARGIN_TOP;
  }

  /** 无页先开页；剩余高度不足 h 时换页 */
  ensureSpace(h: number): void {
    if (this.page === null) {
      this.newPage();
    }
    if (this.y + h > PAGE_H - MARGIN_BOTTOM) {
      this.newPage();
    }
  }

  /** 当前页是否已有内容（页首判断用） */
  atPageTop(): boolean {
    return this.page === null || this.y <= MARGIN_TOP;
  }
}

/** scaledDensity（px/vp，含系统字体缩放），断行测量换算用；取不到回退 3 */
function screenScaledDensity(): number {
  try {
    const d = display.getDefaultDisplaySync().scaledDensity;
    if (d > 0) {
      return d;
    }
  } catch (e) {
    logger.warn(`get scaledDensity failed: ${JSON.stringify(e)}`);
  }
  return 3;
}

/** 文本宽度测量（getMeasureUtils 返回 px 且含字体缩放 → pt 换算：px * sizePt / (测量字号 * scaledDensity) */
function measureWidthPt(text: string, sizePt: number, scaledDensity: number): number {
  if (text === '') {
    return 0;
  }
  try {
    const px: number = _PixState.UIContext.getMeasureUtils()
      .measureText({ textContent: text, fontSize: MEASURE_VP });
    return px * sizePt / (MEASURE_VP * scaledDensity);
  } catch (e) {
    // 测量失败按全角近似
    return text.length * sizePt;
  }
}

/** 文本分词：ASCII 连续字母数字为一个词（避免拉丁词中断行），其余单字成词 */
function tokenize(text: string): string[] {
  const tokens: string[] = [];
  let word = '';
  for (let i = 0; i < text.length; i++) {
    const ch = text.charAt(i);
    const isWordChar = (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9');
    if (isWordChar) {
      word += ch;
    } else {
      if (word !== '') {
        tokens.push(word);
        word = '';
      }
      tokens.push(ch);
    }
  }
  if (word !== '') {
    tokens.push(word);
  }
  return tokens;
}

/** 贪心断行：按词测量累计宽度，超出行宽换行 */
function wrapText(text: string, sizePt: number, maxWidthPt: number, density: number): string[] {
  const trimmed = text.replace(/[\r\n\t]/g, ' ').trim();
  if (trimmed === '') {
    return [];
  }
  const tokens = tokenize(trimmed);
  const lines: string[] = [];
  let line = '';
  let lineW = 0;
  for (const tok of tokens) {
    const w = measureWidthPt(tok, sizePt, density);
    if (line !== '' && lineW + w > maxWidthPt) {
      lines.push(line);
      if (tok === ' ') {
        line = '';
        lineW = 0;
      } else {
        line = tok;
        lineW = w;
      }
    } else {
      line += tok;
      lineW += w;
    }
  }
  if (line !== '') {
    lines.push(line);
  }
  return lines;
}

/** 读取图片像素尺寸（内存字节解码，不落盘） */
async function imagePixelSize(bytes: ArrayBuffer): Promise<ImagePixelSize | null> {
  const source = image.createImageSource(bytes);
  try {
    const info = await source.getImageInfo();
    if (info.size.width > 0 && info.size.height > 0) {
      const s = new ImagePixelSize();
      s.width = info.size.width;
      s.height = info.size.height;
      return s;
    }
    return null;
  } catch (e) {
    logger.warn(`decode image size failed: ${JSON.stringify(e)}`);
    return null;
  } finally {
    source.release();
  }
}

/** 系统字体路径（HarmonyOS Sans 简体，PDF 内嵌渲染用；找不到返回空串走 TextStyle 默认字体） */
let cachedFontPath: string | null = null;

function resolveFontPath(): string {
  if (cachedFontPath !== null) {
    return cachedFontPath;
  }
  const candidates: string[] = [
    '/system/fonts/HarmonyOS_Sans_SC.ttf',
    '/system/fonts/HarmonyOS_Sans.ttf'
  ];
  for (const p of candidates) {
    try {
      if (fs.accessSync(p)) {
        cachedFontPath = p;
        return p;
      }
    } catch (e) {
      // 继续尝试下一候选
    }
  }
  cachedFontPath = '';
  return '';
}

/** 构造文本样式（字号/颜色/粗体 + 字体路径命中时显式指定） */
function makeTextStyle(sizePt: number, color: number, bold: boolean): pdfService.TextStyle {
  const style = new pdfService.TextStyle();
  const fontPath = resolveFontPath();
  if (fontPath !== '') {
    const fontInfo = new pdfService.FontInfo();
    fontInfo.fontPath = fontPath;
    fontInfo.fontName = '';
    style.fontInfo = fontInfo;
  }
  style.textSize = sizePt;
  style.textColor = color;
  style.isBold = bold;
  return style;
}

/** 写入单行文本 */
function addLine(cursor: PageCursor, text: string, x: number, style: pdfService.TextStyle, lineH: number): void {
  const page = cursor.page;
  if (page === null || text === '') {
    return;
  }
  page.addTextObject(text, x, cursor.y, style);
  cursor.y += lineH;
}

// 并发导出时，各次写入使用独立的临时图片路径。
let tempImageSeq: number = 0;

async function writeTempImage(bytes: ArrayBuffer, ext: string, tempFiles: string[]): Promise<string> {
  const path: string = `${_PixState.Context.cacheDir}/pdfwriter_img_${tempImageSeq++}.${ext}`;
  const file: fs.File = await fs.open(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
  try {
    tempFiles.push(path);
    // fs.write 可能短写（只写入部分字节），循环续写剩余部分直到全部写完
    let written: number = await fs.write(file.fd, bytes);
    while (written > 0 && written < bytes.byteLength) {
      const rest: ArrayBuffer = bytes.slice(written);
      const n: number = await fs.write(file.fd, rest);
      if (n <= 0) {
        break;
      }
      written += n;
    }
    if (written !== bytes.byteLength) {
      throw new Error('Incomplete PDF image write');
    }
  } finally {
    try {
      await fs.close(file);
    } catch (e) {
      // 关闭失败不视为导出失败（字节已写完即可交给 PDF Kit 读取）
      logger.warn(`PDF temp image close failed: ${JSON.stringify(e)}`);
    }
  }
  return path;
}

/** 写入等比缩放插图（字节先落临时文件再 addImageObject），返回实际占用高度 */
async function addImage(cursor: PageCursor, bytes: ArrayBuffer, ext: string,
  tempFiles: string[]): Promise<number> {
  const size: ImagePixelSize | null = await imagePixelSize(bytes);
  if (size === null) {
    return 0;
  }
  let w = CONTENT_W;
  let h = CONTENT_W * size.height / size.width;
  if (h > MAX_IMG_H) {
    h = MAX_IMG_H;
    w = MAX_IMG_H * size.width / size.height;
  }
  cursor.ensureSpace(h + 12);
  let path: string = '';
  try {
    path = await writeTempImage(bytes, ext, tempFiles);
  } catch (e) {
    // 临时文件写入失败：降级占位文本，不中断整本导出
    logger.warn(`PDF image write failed: ${JSON.stringify(e)}`);
    return 0;
  }
  const page = cursor.page;
  if (page !== null) {
    page.addImageObject(path, (PAGE_W - w) / 2, cursor.y, w, h);
    cursor.y += h + 12;
  }
  return h;
}

/** 渲染封面页（封面图等比缩放 + 标题 + 作者） */
async function renderCover(cursor: PageCursor, book: PdfBookData, tempFiles: string[]): Promise<number> {
  cursor.newPage();
  let y = 100;
  if (book.coverBytes.byteLength > 0) {
    const size: ImagePixelSize | null = await imagePixelSize(book.coverBytes);
    if (size !== null) {
      let w = 320;
      let h = 320 * size.height / size.width;
      if (h > 430) {
        h = 430;
        w = 430 * size.width / size.height;
      }
      let path: string = '';
      try {
        path = await writeTempImage(book.coverBytes, book.coverExt, tempFiles);
      } catch (e) {
        // 封面写入失败：跳过封面图，不中断整本导出
        logger.warn(`PDF cover write failed: ${JSON.stringify(e)}`);
      }
      const page = cursor.page;
      if (path !== '' && page !== null) {
        page.addImageObject(path, (PAGE_W - w) / 2, y, w, h);
        y += h + 44;
      }
    }
  } else {
    y = 240;
  }
  cursor.y = y;
  const density = screenScaledDensity();
  const titleLines = wrapText(book.title, 20, CONTENT_W, density);
  const titleStyle = makeTextStyle(20, COLOR_TITLE, true);
  for (const line of titleLines) {
    cursor.ensureSpace(28);
    const w = measureWidthPt(line, 20, density);
    addLine(cursor, line, (PAGE_W - w) / 2, titleStyle, 28);
  }
  if (book.author !== '') {
    cursor.ensureSpace(18);
    cursor.y += 12;
    const authorStyle = makeTextStyle(12, COLOR_AUX, false);
    const w = measureWidthPt(book.author, 12, density);
    addLine(cursor, book.author, (PAGE_W - w) / 2, authorStyle, 18);
  }
  return 0;
}

/** 渲染单个书稿块（文本断行分页 / 插图缩放，失败插图降级占位文本） */
async function renderBlock(cursor: PageCursor, block: PdfBlock, tempFiles: string[]): Promise<void> {
  if (block.pageBreakBefore && !cursor.atPageTop()) {
    cursor.newPage();
  }
  if (block.kind === 'image') {
    const h = await addImage(cursor, block.imageBytes, block.imageExt, tempFiles);
    if (h === 0) {
      // 尺寸解码失败降级占位
      cursor.ensureSpace(BODY_LINE);
      const style = makeTextStyle(BODY_SIZE, COLOR_AUX, false);
      addLine(cursor, '[image]', MARGIN_X, style, BODY_LINE);
    }
    return;
  }
  const density = screenScaledDensity();
  if (block.isTitle) {
    if (!cursor.atPageTop()) {
      cursor.ensureSpace(TITLE_LINE + PARA_GAP);
      cursor.y += PARA_GAP;
    }
    const lines = wrapText(block.text, TITLE_SIZE, CONTENT_W, density);
    const style = makeTextStyle(TITLE_SIZE, COLOR_TITLE, true);
    for (const line of lines) {
      cursor.ensureSpace(TITLE_LINE);
      const w = measureWidthPt(line, TITLE_SIZE, density);
      addLine(cursor, line, (PAGE_W - w) / 2, style, TITLE_LINE);
    }
    cursor.y += 8;
    return;
  }
  if (!cursor.atPageTop()) {
    cursor.ensureSpace(BODY_LINE + PARA_GAP);
    cursor.y += PARA_GAP;
  }
  const style = makeTextStyle(BODY_SIZE, block.isAux ? COLOR_AUX : COLOR_BODY, false);
  const lines = wrapText(block.text, BODY_SIZE, CONTENT_W, density);
  for (const line of lines) {
    cursor.ensureSpace(BODY_LINE);
    addLine(cursor, line, MARGIN_X, style, BODY_LINE);
  }
}

/** 读取沙箱文件全部字节（异步 IO，避免同步读盘阻塞 UI 线程） */
async function readFileBytes(path: string): Promise<Uint8Array | null> {
  let file: fs.File | null = null;
  try {
    const stat = await fs.stat(path);
    if (stat.size <= 0) {
      return new Uint8Array(0);
    }
    file = await fs.open(path, fs.OpenMode.READ_ONLY);
    const total: number = stat.size;
    const buf: ArrayBuffer = new ArrayBuffer(total);
    const first: number = await fs.read(file.fd, buf);
    if (first >= total) {
      return new Uint8Array(buf, 0, total);
    }
    // 短读兜底：从当前文件偏移续读剩余部分再拼接
    const gotFirst: number = Math.max(first, 0);
    const parts: ArrayBuffer[] = [buf.slice(0, gotFirst)];
    let got: number = gotFirst;
    while (got < total) {
      const part: ArrayBuffer = new ArrayBuffer(total - got);
      const n: number = await fs.read(file.fd, part);
      if (n <= 0) {
        break;
      }
      parts.push(n === part.byteLength ? part : part.slice(0, n));
      got += n;
    }
    if (got !== total) {
      logger.error(`read pdf bytes incomplete: ${got}/${total}`);
      return null;
    }
    const out: Uint8Array = new Uint8Array(total);
    let off: number = 0;
    for (const p of parts) {
      out.set(new Uint8Array(p), off);
      off += p.byteLength;
    }
    return out;
  } catch (e) {
    logger.error(`read pdf bytes failed: ${JSON.stringify(e)}`);
    return null;
  } finally {
    if (file !== null) {
      try {
        await fs.close(file);
      } catch (e) {
        logger.warn(`close pdf temp file failed: ${JSON.stringify(e)}`);
      }
    }
  }
}

/**
 * 生成整本 PDF 字节流（A4，封面页 + 块级排版）。
 * 返回 null 表示生成失败（PDF Kit 不可用/排版异常）。
 */
export async function buildNovelPdfBytes(book: PdfBookData): Promise<Uint8Array | null> {
  const doc = new pdfService.PdfDocument();
  const tempFiles: string[] = [];
  const outPath = `${_PixState.Context.cacheDir}/pdfwriter_${Date.now()}.pdf`;
  try {
    if (!doc.createDocument(PAGE_W, PAGE_H)) {
      logger.error('createDocument failed');
      return null;
    }
    const cursor = new PageCursor(doc);
    await renderCover(cursor, book, tempFiles);
    cursor.newPage();
    for (const block of book.blocks) {
      await renderBlock(cursor, block, tempFiles);
    }
    if (!doc.saveDocument(outPath)) {
      logger.error('saveDocument failed');
      return null;
    }
    return await readFileBytes(outPath);
  } catch (e) {
    logger.error(`build novel pdf failed: ${JSON.stringify(e)}`);
    return null;
  } finally {
    for (const p of tempFiles) {
      try {
        fs.unlinkSync(p);
      } catch (e) {
        // ignore
      }
    }
    try {
      fs.unlinkSync(outPath);
    } catch (e) {
      // ignore
    }
    try {
      doc.releaseDocument();
    } catch (e) {
      // ignore
    }
  }
}
