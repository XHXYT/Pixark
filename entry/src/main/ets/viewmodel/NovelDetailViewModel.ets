import { createLogger } from '../common/utils/Logger';
import { pixiv } from '../services/PixivService';
import { NovelImage, NovelIllusts, PixivNovel, PixivTag, PrevNovel, SeriesNavigation } from '../services/PixivTypes';
import { historyVM } from './HistoryViewModel';
import { UISettings } from '../common/entity/SettingsModel';
import { NOVEL_EMOJI_BASE, NovelEmojiSpan, NovelParagraph, ReadingFlipMode, ReadingMode, encodeDomPos } from '../common/entity/NovelModel';
import { EmojiBitmapStore } from '../reader/NovelEmojiText';
import { pixivEmojiUrl } from '../common/utils/PixivEmoji';
import { imageCache, CachedImage } from '../services/direct/ImageCache';
import { assetFileName } from '../services/direct/ImageCache';
import NovelBookmarkInfo from '../common/entity/NovelBookmarkInfo';
import { NovelBookmarkTable } from '../common/utils/database/impl/NovelBookmarkDao';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { _PixState } from '../entryability/AppState';
import { toastUtil } from '../common/utils/ToastUtils';
import { EpubBook, EpubChapter, EpubFragments, EpubImage, buildEpubBytes, escapeXml, guessImageExt, imageMimeOfExt } from '../services/EpubWriter';
import { PdfBlock, PdfBookData } from '../services/PdfWriter';
import { NovelInteraction } from '../common/entity/InteractionState';

/** PDF 插图可嵌入格式（addImageObject 仅支持 JPEG/PNG，gif/webp 上游过滤降级占位） */
const PDF_IMAGE_EXTS: string[] = ['jpg', 'png'];

/** url 是否为 PDF 可嵌入图片格式 */
function isPdfSupportedImage(url: string): boolean {
  return PDF_IMAGE_EXTS.indexOf(guessImageExt(url)) >= 0;
}

/** 剔除文本内行内表情 PUA 占位符（E000–F8FF，PDF/Markdown 无法内嵌小表情） */
function stripEmojiPlaceholders(text: string): string {
  let out = '';
  for (let i = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    if (code >= NOVEL_EMOJI_BASE && code <= 0xF8FF) {
      continue;
    }
    out += text.charAt(i);
  }
  return out;
}

/** 图片字节 → base64 data URI（Markdown 自包含插图；pixiv 图床有防盗链，远程链接不可用） */
function imageBase64DataUri(bytes: ArrayBuffer, url: string): string {
  const ext: string = guessImageExt(url);
  const b64: string = new util.Base64Helper().encodeToStringSync(new Uint8Array(bytes));
  return `data:${imageMimeOfExt(ext)};base64,${b64}`;
}

const logger = createLogger('NovelDetailVM');

/** imageMaps 持久化载荷（novel_cache/{id}.maps.json，离线阅读插图 URL / 离线导出依赖） */
class ImageMapsCache {
  images: Record<string, NovelImage> | null = null;
  illusts: Record<string, NovelIllusts | null> | null = null;
}

/** [pixivemoji] 行内替换结果（text 内 PUA 占位符 ↔ spans 下标） */
class NovelEmojiReplaceResult {
  text: string = '';
  spans: NovelEmojiSpan[] = [];
}

/** HTML 内嵌 JSON 片段（json 原文 + 源 HTML 区间，区间供后续同名键排除） */
class JsonFragment {
  json: string = '';
  start: number = 0;
  end: number = 0;
}


@ObservedV2
export class NovelDetailViewModel {
  @Trace novelInfo: PixivNovel | null = null;
  @Trace isLoading: boolean = true;
  /** 收藏交互状态（本地可观观测层，嵌套模型修改统一经它同步） */
  @Trace interaction: NovelInteraction = new NovelInteraction()
  get isBookmarked(): boolean {
    return this.interaction.isBookmarked
  }
  @Trace isBookmarkLoading: boolean = false;

  @Trace novelHtmlString: string = '';
  @Trace isTextLoading: boolean = false;
  @Trace hasTextLoaded: boolean = false;
  @Trace readingMode: ReadingMode = 'native'; // 默认使用原生渲染
  /** 当前正文来自离线缓存（网络加载失败时回退） */
  @Trace isOffline: boolean = false;

  // 存储解析出的系列导航信息
  @Trace seriesNavigation: SeriesNavigation | null = null;

  @Trace fontSize: number = 18;
  @Trace lineHeight: number = 1.8;

  /** 翻页模式（scroll 上下滚动为默认，保持既有行为） */
  @Trace flipMode: ReadingFlipMode = 'scroll';

  /** 正文段落（pixiv 标签解析结果：[chapter:] 标题段 / [newpage] 强制起新页 / 插图·跳转·行内表情富媒体段） */
  @Trace paragraphs: NovelParagraph[] = [];

  /** webview 响应内嵌的作者上传图映射（[uploadedimage:ID] 取图） */
  private novelImages: Record<string, NovelImage> | null = null;
  /** webview 响应内嵌的插画映射（[pixivimage:ID] 取图） */
  private novelIllusts: Record<string, NovelIllusts | null> | null = null;
  /** 行内表情位图仓库（[pixivemoji] 渲染用，滚动/分页共用） */
  readonly emojiBitmaps: EmojiBitmapStore = new EmojiBitmapStore();
  /** 表情位图在途请求去重 */
  private readonly emojiInflight: Set<string> = new Set<string>();

  /** 本书书签列表（分页模式书签 Sheet 用，懒加载刷新） */
  @Trace bookmarks: NovelBookmarkInfo[] = [];

  /** 上次阅读进度（0-100，0 表示未记录） */
  @Trace savedProgress: number = 0;

  private novelId: number = 0;

  /** 正文纯文本缓存（novelText getter 每次重解析正则开销大，加载后缓存） */
  private novelTextCache: string | null = null;

  /** 书签表懒加载，防止 Context 未初始化 */
  private bookmarkDb: NovelBookmarkTable | null = null;

  constructor(id: number) {
    this.novelId = id;
    // 阅读设置从持久化配置恢复（阅读模式固定原生渲染，webview 已下线）
    this.readingMode = 'native';
    this.fontSize = UISettings.reading_font_size;
    this.lineHeight = UISettings.reading_line_height;
    this.flipMode = this.normalizeFlipMode(UISettings.reading_flip_mode);
    // 注册本书资产目录（novel_cache/{id}.assets）：插图显示/EPUB 导出离线命中下载时缓存的字节
    imageCache.registerAssetDir(this.novelAssetDir());
    logger.info(`Constructor created with ID: ${id}`);
  }

  /** 本书资产目录（下载时插图/表情/封面字节持久存放，随下载记录生命周期管理，不占 imgcache 限额） */
  novelAssetDir(): string {
    return `${_PixState.Context.filesDir}/novel_cache/${this.novelId}.assets`;
  }

  /** 注销资产目录注册（页面销毁 / 临时 VM 用完时调用） */
  dispose(): void {
    imageCache.unregisterAssetDir(this.novelAssetDir());
  }

  /** 资产字节写盘（novel_cache/{id}.assets/a_{hash}.img，已存在跳过），失败仅记日志 */
  private writeNovelAsset(url: string, bytes: ArrayBuffer): void {
    try {
      const dir = this.novelAssetDir();
      const path = `${dir}/${assetFileName(url)}`;
      if (fs.accessSync(path)) {
        return;
      }
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir);
      }
      const file = fs.openSync(`${dir}/${assetFileName(url)}`,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, bytes);
      } finally {
        try {
          fs.closeSync(file);
        } catch (e) {
          logger.warn(`close novel asset failed: ${e}`);
        }
      }
    } catch (e) {
      logger.warn(`write novel asset failed: ${e}`);
    }
  }

  /** 翻页模式串归一化（兼容老配置/非法值，回退滚动） */
  private normalizeFlipMode(mode: string): ReadingFlipMode {
    if (mode === 'slide' || mode === 'cover' || mode === 'simulation') {
      return mode;
    }
    return 'scroll';
  }

  /** 切换翻页模式并持久化 */
  setFlipMode(mode: ReadingFlipMode): void {
    this.flipMode = mode;
    UISettings.reading_flip_mode = mode;
  }

  /** 设置字号并持久化 */
  setFontSize(size: number): void {
    this.fontSize = size;
    UISettings.reading_font_size = size;
  }

  /** 设置行高并持久化 */
  setLineHeight(lh: number): void {
    this.lineHeight = lh;
    UISettings.reading_line_height = lh;
  }

  /** 加载本地保存的阅读进度 */
  async loadSavedProgress(): Promise<void> {
    this.savedProgress = await historyVM.getNovelProgress(this.novelId);
  }

  /** 保存阅读进度（0-100） */
  saveProgress(progress: number): void {
    if (progress === this.savedProgress) return;
    this.savedProgress = progress;
    historyVM.saveNovelProgress(this.novelId, progress);
  }

  /** 保存分页模式精确阅读位置（'p2:段下标:段内字符'） */
  saveReadingPosition(para: number, char: number): void {
    historyVM.saveNovelReadingPosition(this.novelId, encodeDomPos(para, char));
  }

  /** 查询分页模式精确阅读位置（空串 = 未记录，调用方回退百分比） */
  async loadReadingPosition(): Promise<string> {
    return historyVM.getNovelReadingPosition(this.novelId);
  }

  private getBookmarkDB(): NovelBookmarkTable {
    if (!this.bookmarkDb) {
      this.bookmarkDb = new NovelBookmarkTable(_PixState.Context);
    }
    return this.bookmarkDb;
  }

  /** 拉取本书书签列表 */
  async loadBookmarks(): Promise<void> {
    try {
      this.bookmarks = await this.getBookmarkDB().queryByNovel(this.novelId);
    } catch (e) {
      logger.error('loadBookmarks error', e);
    }
  }

  /** 添加书签（摘录自动截断至 80 字） */
  async addBookmark(paraIndex: number, charOffset: number, excerpt: string): Promise<void> {
    try {
      const info: NovelBookmarkInfo = new NovelBookmarkInfo();
      info.novelId = this.novelId;
      info.paraIndex = paraIndex;
      info.charOffset = charOffset;
      info.domPos = encodeDomPos(paraIndex, charOffset);
      info.excerpt = excerpt.substring(0, 80);
      info.novelTitle = this.novelInfo?.title ?? '';
      info.createdAt = Date.now();
      await this.getBookmarkDB().addBookmark(info);
      await this.loadBookmarks();
    } catch (e) {
      logger.error('addBookmark error', e);
    }
  }

  /** 删除书签 */
  async deleteBookmark(id: number): Promise<void> {
    try {
      await this.getBookmarkDB().deleteById(id);
      await this.loadBookmarks();
    } catch (e) {
      logger.error('deleteBookmark error', e);
    }
  }

  async fetchDetail() {
    this.isLoading = true;
    // 1. 离线详情优先：有缓存先渲染（断网/弱网立即可见）
    await this.loadDetailCache();
    if (this.novelInfo) {
      this.isLoading = false;
    }
    this.loadSavedProgress();
    // 2. 网络刷新：成功则更新并回写缓存，失败保留离线数据
    try {
      const info = await pixiv.getNovelDetail(this.novelId);
      this.novelInfo = info;
      this.interaction.syncFrom(info);
      historyVM.addNovelHistory(info);
      this.saveDetailCache();
    } catch (e) {
      logger.error(`fetchDetail error:`, JSON.stringify(e));
    } finally {
      this.isLoading = false;
    }
  }

  async fetchNovelContent() {
    if (this.hasTextLoaded) return;
    this.isTextLoading = true;
    // 1. 离线正文优先：有缓存先渲染并立即结束加载态（断网/弱网立即可读）
    await this.loadOfflineCache(true);
    if (this.hasTextLoaded) {
      this.isTextLoading = false;
    }
    // 2. 网络刷新：成功则覆盖离线内容并回写缓存；失败保留离线内容
    try {
      logger.info(`Calling pixiv.webviewNovelHtml(${this.novelId})...`);
      const html = await pixiv.webviewNovelHtml(this.novelId);
      logger.info(`webviewNovelHtml SUCCESS. HTML length: ${html?.length || 0}`);
      this.novelHtmlString = html || '';
      this.parseImageMaps(this.novelHtmlString);
      this.refreshParagraphs();
      // 从 HTML 中解析系列导航
      this.seriesNavigation = this.parseSeriesNavigation(html);
      if (this.seriesNavigation) {
        logger.info(`Parsed seriesNavigation: prev=${this.seriesNavigation.prevNovel?.id}, next=${this.seriesNavigation.nextNovel?.id}`);
      }
      this.hasTextLoaded = true;
      this.isOffline = false;
      // 后台写入离线缓存（不阻塞加载）
      this.saveNovelCache();
    } catch (e) {
      logger.error('fetchNovelContent error:', e);
      // 网络失败：正展示离线内容则提示离线阅读，无缓存保持失败空态
      if (this.hasTextLoaded && this.isOffline) {
        toastUtil.showToast({ message: $r('app.string.novel_offline_reading') });
      }
    } finally {
      this.isTextLoading = false;
    }
  }

  /** 系列合并导出用：仅从磁盘缓存装载详情+正文（不联网）；详情/正文缓存缺失返回 false */
  async loadFromCacheOnly(): Promise<boolean> {
    await this.loadDetailCache();
    await this.loadOfflineCache(true);
    return this.novelInfo !== null && this.paragraphs.length > 0;
  }

  /** 缓存渲染前正文（离线阅读用），失败仅记日志；下载登记时也调用以确保缓存落盘 */
  saveNovelCache(): void {
    try {
      const text = this.novelText;
      if (!text) return;
      const dir = `${_PixState.Context.filesDir}/novel_cache`;
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir);
      }
      const file = fs.openSync(`${dir}/${this.novelId}.txt`,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
      } finally {
        try {
          fs.closeSync(file);
        } catch (e) {
          logger.warn(`close novel cache failed: ${e}`);
        }
      }
    } catch (e) {
      logger.warn(`save novel cache failed: ${e}`);
    }
    // imageMaps 一并落盘：离线阅读插图 URL / 离线 EPUB 导出依赖
    this.saveImageMapsCache();
  }

  /** imageMaps（novelImages/novelIllusts）落盘 novel_cache/{id}.maps.json，失败仅记日志 */
  private saveImageMapsCache(): void {
    try {
      const dir = `${_PixState.Context.filesDir}/novel_cache`;
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir);
      }
      const payload: ImageMapsCache = new ImageMapsCache();
      payload.images = this.novelImages;
      payload.illusts = this.novelIllusts;
      const file = fs.openSync(`${dir}/${this.novelId}.maps.json`,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, JSON.stringify(payload));
      } finally {
        try {
          fs.closeSync(file);
        } catch (e) {
          logger.warn(`close maps cache failed: ${e}`);
        }
      }
    } catch (e) {
      logger.warn(`save image maps cache failed: ${e}`);
    }
  }

  /** 恢复 imageMaps（离线阅读/离线导出用），读取失败静默跳过（插图段退化为占位） */
  private loadImageMapsCache(): void {
    try {
      const path = `${_PixState.Context.filesDir}/novel_cache/${this.novelId}.maps.json`;
      if (!fs.accessSync(path)) return;
      const stat = fs.statSync(path);
      if (stat.size <= 0) return;
      const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      try {
        const buf = new ArrayBuffer(stat.size);
        fs.readSync(file.fd, buf);
        const raw: string = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
        const parsed: ImageMapsCache = JSON.parse(raw) as ImageMapsCache;
        this.novelImages = parsed.images ?? null;
        this.novelIllusts = parsed.illusts ?? null;
      } finally {
        try {
          fs.closeSync(file);
        } catch (e) {
          logger.warn(`close maps cache failed: ${e}`);
        }
      }
    } catch (e) {
      logger.warn(`load image maps cache failed: ${e}`);
    }
  }

  /** 离线回退：读取缓存正文，成功则进入离线阅读态（强制原生渲染）。silent=true 不弹提示（缓存优先快速渲染用） */
  private async loadOfflineCache(silent: boolean = false): Promise<void> {
    try {
      const path = `${_PixState.Context.filesDir}/novel_cache/${this.novelId}.txt`;
      if (!fs.accessSync(path)) return;
      const stat = fs.statSync(path);
      if (stat.size <= 0) return;
      const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      let text = '';
      try {
        const buf = new ArrayBuffer(stat.size);
        fs.readSync(file.fd, buf);
        text = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
      } finally {
        try {
          fs.closeSync(file);
        } catch (e) {
          logger.warn(`close novel cache failed: ${e}`);
        }
      }
      if (!text.trim()) return;
      this.novelHtmlString = text;
      // 恢复 imageMaps（离线阅读插图 URL；缺映射时插图段 imageUrl 为空 → 占位）
      this.loadImageMapsCache();
      this.refreshParagraphs();
      this.hasTextLoaded = true;
      this.isOffline = true;
      // 离线缓存无系列导航信息；纯文本走原生渲染
      this.seriesNavigation = null;
      this.readingMode = 'native';
      if (!silent) {
        toastUtil.showToast({ message: $r('app.string.novel_offline_reading') });
      }
    } catch (e) {
      logger.warn(`load novel cache failed: ${e}`);
    }
  }

  /** 缓存小说详情 JSON（离线查看详情用），失败仅记日志 */
  saveDetailCache(): void {
    const info = this.novelInfo;
    if (!info) return;
    try {
      const dir = `${_PixState.Context.filesDir}/novel_cache`;
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir);
      }
      const file = fs.openSync(`${dir}/${this.novelId}.json`,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, JSON.stringify(info));
      } finally {
        try {
          fs.closeSync(file);
        } catch (e) {
          logger.warn(`close novel detail cache failed: ${e}`);
        }
      }
    } catch (e) {
      logger.warn(`save novel detail cache failed: ${e}`);
    }
  }

  /** 离线回退：读取详情 JSON 缓存，成功则用缓存详情渲染 */
  private async loadDetailCache(): Promise<void> {
    try {
      const path = `${_PixState.Context.filesDir}/novel_cache/${this.novelId}.json`;
      if (!fs.accessSync(path)) return;
      const stat = fs.statSync(path);
      if (stat.size <= 0) return;
      const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      let raw = '';
      try {
        const buf = new ArrayBuffer(stat.size);
        fs.readSync(file.fd, buf);
        raw = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
      } finally {
        try {
          fs.closeSync(file);
        } catch (e) {
          logger.warn(`close novel detail cache failed: ${e}`);
        }
      }
      if (!raw.trim()) return;
      this.novelInfo = JSON.parse(raw) as PixivNovel;
      this.interaction.syncFrom(this.novelInfo);
      logger.info(`loaded novel detail from cache: ${this.novelId}`);
    } catch (e) {
      logger.warn(`load novel detail cache failed: ${e}`);
    }
  }

  get novelHtml(): string {
    return this.novelHtmlString ?? '';
  }
  get novelText(): string {
    if (this.novelTextCache !== null) {
      return this.novelTextCache;
    }
    const text: string = this.computeNovelText();
    this.novelTextCache = text;
    return text;
  }

  /** 详情页正文预览：剔除富媒体标签后取前 200 字；纯图小说回退提示文案 */
  get novelPreviewText(): string {
    const text: string = this.novelText;
    if (!text) {
      return '';
    }
    const cleaned: string = NovelDetailViewModel.stripRichMediaTags(text)
      .replace(/\n{2,}/g, '\n')
      .trim();
    if (!cleaned) {
      return '（图文小说：正文以插图为主）';
    }
    return cleaned.substring(0, 200);
  }

  /** 正文变化后重建纯文本缓存与段落列表（pixiv 富媒体标签解析） */
  private refreshParagraphs(): void {
    this.novelTextCache = null;
    this.paragraphs = this.parseParagraphs(this.novelText);
    this.ensureEmojiBitmaps();
    let imageCount: number = 0;
    let jumpCount: number = 0;
    let titleCount: number = 0;
    for (const para of this.paragraphs) {
      if (para.kind === 'image') {
        imageCount++;
      } else if (para.kind === 'jump') {
        jumpCount++;
      }
      if (para.isTitle) {
        titleCount++;
      }
    }
    logger.info(`refreshParagraphs: total=${this.paragraphs.length} image=${imageCount} jump=${jumpCount} title=${titleCount}; rawTags: pixivimage=${this.novelText.split('[pixivimage:').length - 1} uploadedimage=${this.novelText.split('[uploadedimage:').length - 1} newpage=${this.novelText.split('[newpage]').length - 1} emoji=${this.novelText.split('[pixivemoji:').length - 1}`);
  }

  /** 段落解析（pixiv 标签）：
   *  [chapter:xxx] → 标题段（空章题回退小说标题）；[newpage] → 下一段前强制起新页；
   *  [pixivimage:ID/ID-N/URL] / [uploadedimage:ID] → 插图段（映射缺失解析失败则丢弃，同旧过滤行为）；
   *  [jump:N] → pixiv 页内跳转段；行内 [[rb:...]] / [[jumpuri:...]] / [pixivemoji:...] 原位替换；
   *  空行与 [pixivembed:] 丢弃 */
  private parseParagraphs(text: string): NovelParagraph[] {
    const result: NovelParagraph[] = [];
    if (!text) {
      return result;
    }
    const lines: string[] = text.split('\n');
    let pendingBreak: boolean = false;
    for (let i = 0; i < lines.length; i++) {
      const line: string = lines[i].trim();
      if (line.length === 0) {
        continue;
      }
      if (line === '[newpage]') {
        pendingBreak = true;
        continue;
      }
      if (line.startsWith('[pixivembed:')) {
        continue;
      }
      const chapterMatch: RegExpMatchArray | null = line.match(/^\[chapter:\s*(.*?)\s*\]$/);
      if (chapterMatch !== null) {
        const para: NovelParagraph = new NovelParagraph();
        para.isTitle = true;
        para.text = (chapterMatch[1] ?? '').trim();
        if (para.text.length === 0) {
          para.text = this.novelInfo?.title ?? '';
        }
        para.pageBreakBefore = pendingBreak;
        pendingBreak = false;
        result.push(para);
        continue;
      }
      const jumpMatch: RegExpMatchArray | null = line.match(/^\[jump:(\d+)\]$/);
      if (jumpMatch !== null) {
        const para: NovelParagraph = new NovelParagraph();
        para.kind = 'jump';
        para.jumpPage = Number(jumpMatch[1]);
        para.text = `→ 第 ${para.jumpPage} 页`;
        para.pageBreakBefore = pendingBreak;
        pendingBreak = false;
        result.push(para);
        continue;
      }
      // 行内图片标签切分：一行可连排多个 [pixivimage:]/[uploadedimage:]（作者不换行），逐段解析
      if (line.includes('[pixivimage:') || line.includes('[uploadedimage:')) {
        const segRegex = /\[(pixivimage|uploadedimage):([^\]]+)\]/g;
        let last: number = 0;
        let segMatch: RegExpExecArray | null = segRegex.exec(line);
        while (segMatch !== null) {
          const before: string = line.substring(last, segMatch.index).trim();
          if (before.length > 0) {
            const textPara: NovelParagraph = this.buildTextParagraph(before);
            textPara.pageBreakBefore = pendingBreak;
            pendingBreak = false;
            result.push(textPara);
          }
          const imgPara: NovelParagraph | null =
            this.resolveImageParagraph(segMatch[1] ?? '', (segMatch[2] ?? '').trim());
          if (imgPara !== null) {
            imgPara.pageBreakBefore = pendingBreak;
            pendingBreak = false;
            result.push(imgPara);
          }
          last = segMatch.index + segMatch[0].length;
          segMatch = segRegex.exec(line);
        }
        const tail: string = line.substring(last).trim();
        if (tail.length > 0) {
          const tailPara: NovelParagraph = this.buildTextParagraph(tail);
          tailPara.pageBreakBefore = pendingBreak;
          pendingBreak = false;
          result.push(tailPara);
        }
        continue;
      }
      // 普通文本段：行内富媒体标签原位替换（注音/外链文字化，表情 → PUA 占位符）
      const para: NovelParagraph = this.buildTextParagraph(line);
      para.pageBreakBefore = pendingBreak;
      pendingBreak = false;
      result.push(para);
    }
    this.resolveJumpTargets(result);
    return result;
  }

  /** 普通文本段构建：行内富媒体标签原位替换（注音/外链文字化，表情 → PUA 占位符） */
  private buildTextParagraph(text: string): NovelParagraph {
    const para: NovelParagraph = new NovelParagraph();
    let processed: string = NovelDetailViewModel.replaceRuby(text);
    processed = NovelDetailViewModel.replaceJumpUri(processed);
    const emojiResult: NovelEmojiReplaceResult = NovelDetailViewModel.replacePixivEmoji(processed);
    para.text = emojiResult.text;
    para.emojiSpans = emojiResult.spans;
    return para;
  }

  /** 插图段解析：
   *  uploadedimage → images 映射（novelImageId 键）；
   *  pixivimage → illusts 映射（插画 ID 键，ID-N 换页码改写 _p0 → _pN）/ http 直链原样 */
  private resolveImageParagraph(tag: string, content: string): NovelParagraph | null {
    let url: string = '';
    if (tag === 'uploadedimage') {
      const img: NovelImage | undefined =
        this.novelImages !== null ? this.novelImages[content] : undefined;
      if (img !== undefined && img !== null) {
        url = img.urls['1200x1200'] ?? img.urls.original
          ?? img.urls['480mw'] ?? img.urls['240mw'] ?? '';
      }
    } else if (content.startsWith('http')) {
      url = content;
    } else {
      const idMatch: RegExpMatchArray | null = content.match(/^(\d+)(?:-(\d+))?$/);
      if (idMatch !== null) {
        const illustId: string = idMatch[1] ?? '';
        const page: number = idMatch[2] !== undefined ? Number(idMatch[2]) : 0;
        const entry: NovelIllusts | null | undefined =
          this.novelIllusts !== null ? this.novelIllusts[illustId] : undefined;
        if (entry !== undefined && entry !== null) {
          url = entry.illust.images.medium ?? entry.illust.images.original
            ?? entry.illust.images.small ?? '';
          if (url !== '' && page > 0) {
            url = url.replace('_p0', `_p${page}`);
          }
        }
      }
    }
    if (url === '') {
      logger.warn(`resolveImage FAILED: tag=${tag} content=${content} illusts=${this.novelIllusts === null ? 'null' : 'present'} images=${this.novelImages === null ? 'null' : 'present'}`);
      return null;
    }
    const para: NovelParagraph = new NovelParagraph();
    para.kind = 'image';
    para.imageUrl = url;
    return para;
  }

  /** [jump:N] 目标段落解析：pixiv 页码 N = 第 N 个 [newpage] 分节（页 1 起自首段），越界钳制末段 */
  private resolveJumpTargets(paragraphs: NovelParagraph[]): void {
    if (paragraphs.length === 0) {
      return;
    }
    const pageStartPara: Map<number, number> = new Map<number, number>();
    let page: number = 1;
    pageStartPara.set(1, 0);
    for (let i = 0; i < paragraphs.length; i++) {
      if (paragraphs[i].pageBreakBefore) {
        page += 1;
        if (!pageStartPara.has(page)) {
          pageStartPara.set(page, i);
        }
      }
    }
    const lastPara: number = paragraphs.length - 1;
    paragraphs.forEach((para: NovelParagraph) => {
      if (para.kind !== 'jump') {
        return;
      }
      const target: number | undefined = pageStartPara.get(para.jumpPage);
      para.jumpTargetPara = target !== undefined ? Math.min(target, lastPara) : lastPara;
    });
  }

  /** 预载正文用到的 [pixivemoji] 表情位图（s.pximg.net 直连拉取；@Trace Map 入仓驱动界面重渲染） */
  private ensureEmojiBitmaps(): void {
    const names: Set<string> = new Set<string>();
    this.paragraphs.forEach((para: NovelParagraph) => {
      para.emojiSpans.forEach((span: NovelEmojiSpan) => {
        names.add(span.name);
      });
    });
    names.forEach((name: string) => {
      if (this.emojiBitmaps.has(name) || this.emojiInflight.has(name)) {
        return;
      }
      const url: string = pixivEmojiUrl(name);
      if (url === '') {
        return;
      }
      this.emojiInflight.add(name);
      imageCache.load(url, 120)
        .then((cached: CachedImage) => {
          this.emojiBitmaps.put(name, cached.pixelMap);
          this.emojiInflight.delete(name);
        })
        .catch((e: Error) => {
          logger.warn(`load emoji ${name} failed: ${e}`);
          this.emojiInflight.delete(name);
        });
    });
  }

  /** [[rb:漢字>かんじ]] → 漢字（かんじ）（注音文字化，滚动/分页共用） */
  private static replaceRuby(text: string): string {
    return text.replace(/\[\[rb:([^>\]]*)>([^\]]*)\]\]/g,
      (_match: string, base: string, ruby: string): string => `${base}（${ruby}）`);
  }

  /** [[jumpuri:标题>URL]] → 标题（URL）（外链文字化） */
  private static replaceJumpUri(text: string): string {
    return text.replace(/\[\[jumpuri:([^>\]]*)>([^\]]*)\]\]/g,
      (_match: string, title: string, uri: string): string => `${title}（${uri}）`);
  }

  /** [pixivemoji:name] → PUA 占位符（0xE000 + 段内表情下标），未知表情保留原文 */
  private static replacePixivEmoji(text: string): NovelEmojiReplaceResult {
    const result: NovelEmojiReplaceResult = new NovelEmojiReplaceResult();
    const parts: string[] = [];
    const reg: RegExp = /\[pixivemoji:([a-zA-Z0-9_]+)\]/g;
    let last: number = 0;
    let m: RegExpExecArray | null = reg.exec(text);
    while (m !== null) {
      const name: string = m[1] ?? '';
      const url: string = pixivEmojiUrl(name);
      parts.push(text.substring(last, m.index));
      if (url !== '') {
        parts.push(String.fromCharCode(NOVEL_EMOJI_BASE + result.spans.length));
        result.spans.push(new NovelEmojiSpan(name, url));
      } else {
        parts.push(m[0]);
      }
      last = m.index + m[0].length;
      m = reg.exec(text);
    }
    parts.push(text.substring(last));
    result.text = parts.join('');
    return result;
  }

  /** 富媒体标签清理（详情页预览等纯文本场景）：插图/表情/换页/跳转段删除，注音与外链保留基础文字，章题保留文字 */
  static stripRichMediaTags(text: string): string {
    return text
      .replace(/\[\[rb:([^>\]]*)>([^\]]*)\]\]/g, '$1')
      .replace(/\[\[jumpuri:([^>\]]*)>[^\]]*\]\]/g, '$1')
      .replace(/\[(?:pixivimage|uploadedimage):[^\]]*\]/g, '')
      .replace(/\[pixivemoji:[^\]]*\]/g, '')
      .replace(/\[pixivembed:[^\]]*\]/g, '')
      .replace(/\[newpage\]/g, '')
      .replace(/\[jump:\d+\]/g, '')
      .replace(/\[chapter:\s*([^\]]*)\]/g, '$1');
  }

  private computeNovelText(): string {
    const html = this.novelHtmlString;
    if (!html) return '';

    try {
      const match = html.match(/"text"\s*:\s*"([\s\S]*?)"\s*[,}]/);
      if (match && match[1]) {
        const textHtml = JSON.parse(`"${match[1]}"`) as string;
        return textHtml
          .replace(/<br\s*\/?>/gi, '\n')
          .replace(/<p>/gi, '\n')
          .replace(/<\/p>/gi, '')
          .replace(/<[^>]+>/g, '')
          .replace(/&nbsp;/g, ' ')
          .replace(/&lt;/g, '<')
          .replace(/&gt;/g, '>')
          .replace(/&amp;/g, '&')
          .trim();
      }
    } catch (e) {
      logger.warn('Failed to parse novel text from JSON, fallback to regex.', e);
    }

    return html
      .replace(/<br\s*\/?>/gi, '\n')
      .replace(/<p>/gi, '\n')
      .replace(/<\/p>/gi, '')
      .replace(/<[^>]+>/g, '')
      .replace(/&nbsp;/g, ' ')
      .replace(/&lt;/g, '<')
      .replace(/&gt;/g, '>')
      .replace(/&amp;/g, '&')
      .trim();
  }

  get prevNovel(): PrevNovel | null {
    return this.seriesNavigation?.prevNovel || null;
  }

  get hasPrev(): boolean {
    const prev = this.prevNovel;
    // 不仅要存在，还要有阅读权限 (viewable)
    return prev !== null && prev.viewable;
  }

  get hasNext(): boolean {
    const next = this.nextNovel;
    return next !== null;
  }

  get nextNovel(): PrevNovel | null {
    return this.seriesNavigation?.nextNovel || null;
  }

  get prevTitle(): ResourceStr {
    return this.prevNovel?.title || $r('app.string.prev_page');
  }

  get nextTitle(): ResourceStr {
    return $r('app.string.next_page');
  }

  get isInSeries(): boolean {
    return !!this.novelInfo?.series?.id;
  }

  get estimatedReadTime(): string {
    const len = this.novelInfo?.text_length || 0;
    const minutes = Math.ceil(len / 500);
    if (minutes < 60) return `约 ${minutes} 分钟`;
    return `约 ${Math.floor(minutes / 60)} 小时 ${minutes % 60} 分钟`;
  }

  // 从 HTML 字符串中提取 seriesNavigation 的 JSON
  private parseSeriesNavigation(html: string): SeriesNavigation | null {
    if (!html) return null;

    const key = '"seriesNavigation"';
    const startIndex = html.indexOf(key);
    if (startIndex === -1) return null;

    let braceStart = html.indexOf('{', startIndex + key.length);
    if (braceStart === -1) return null;

    let level = 0;
    let inString = false;
    let escape = false;

    for (let i = braceStart; i < html.length; i++) {
      const char = html[i];

      if (char === '\\' && !escape) {
        escape = true;
        continue;
      }

      if (char === '"' && !escape) {
        inString = !inString;
      }

      escape = false;

      if (!inString) {
        if (char === '{') {
          level++;
        } else if (char === '}') {
          level--;
          if (level === 0) {
            const jsonStr = html.substring(braceStart, i + 1);
            try {
              return JSON.parse(jsonStr) as SeriesNavigation;
            } catch (e) {
              logger.warn('Failed to parse seriesNavigation JSON string', e);
              return null;
            }
          }
        }
      }
    }

    return null;
  }

  /** 解析 webview 响应内嵌 JSON 的 images/illusts 映射（插图段取图用）：
   *  illusts 键无歧义先提取；images 顶层键与 illusts 条目内嵌 "images" 同名，
   *  以 illusts 对象区间排除后取顶层 images。 */
  private parseImageMaps(html: string): void {
    const illustsPos: number = html.indexOf('"illusts"');
    const imagesPos: number = html.indexOf('"images"');
    const illustsFrag: JsonFragment | null = this.extractJsonFragment(html, 'illusts', null);
    const excluded: Array<number[]> = [];
    if (illustsFrag !== null) {
      excluded.push([illustsFrag.start, illustsFrag.end]);
    }
    const imagesFrag: JsonFragment | null = this.extractJsonFragment(html, 'images', excluded);
    logger.info(`parseImageMaps: htmlLen=${html.length} illustsPos=${illustsPos} imagesPos=${imagesPos}`);
    if (illustsFrag !== null) {
      logger.info(`parseImageMaps: illustsFrag len=${illustsFrag.json.length} head=${illustsFrag.json.substring(0, 300)}`);
    } else {
      logger.warn('parseImageMaps: illustsFrag NOT FOUND');
    }
    if (imagesFrag !== null) {
      logger.info(`parseImageMaps: imagesFrag len=${imagesFrag.json.length} head=${imagesFrag.json.substring(0, 300)}`);
    } else {
      logger.warn('parseImageMaps: imagesFrag NOT FOUND');
    }
    try {
      this.novelIllusts = illustsFrag !== null
        ? JSON.parse(illustsFrag.json) as Record<string, NovelIllusts | null> : null;
    } catch (e) {
      logger.warn(`parse novel illusts failed: ${e}`);
      this.novelIllusts = null;
    }
    try {
      this.novelImages = imagesFrag !== null
        ? JSON.parse(imagesFrag.json) as Record<string, NovelImage> : null;
    } catch (e) {
      logger.warn(`parse novel images failed: ${e}`);
      this.novelImages = null;
    }
    logger.info(`parseImageMaps: novelIllusts=${this.novelIllusts === null ? 'null' : 'parsed'} novelImages=${this.novelImages === null ? 'null' : 'parsed'}`);
  }

  /** 从 HTML 内嵌 JSON 中按 key 提取对象原始 JSON 串（字符串感知 brace 匹配，同 parseSeriesNavigation）；
   *  键后必须为冒号 + 对象值，值非对象（null/数组等）或非键值位置时跳过找下一处；
   *  excludeRanges：命中区间排除列表（[(start, end)]，排除嵌套同名键）。 */
  private extractJsonFragment(html: string, key: string, excludeRanges: Array<number[]> | null): JsonFragment | null {
    const keyToken: string = `"${key}"`;
    let searchFrom: number = 0;
    for (; ;) {
      const startIndex: number = html.indexOf(keyToken, searchFrom);
      if (startIndex === -1) {
        return null;
      }
      searchFrom = startIndex + keyToken.length;
      if (excludeRanges !== null) {
        let excluded: boolean = false;
        for (const range of excludeRanges) {
          if (startIndex > range[0] && startIndex < range[1]) {
            excluded = true;
            break;
          }
        }
        if (excluded) {
          continue;
        }
      }
      let pos: number = startIndex + keyToken.length;
      while (pos < html.length && NovelDetailViewModel.isJsonSpace(html[pos])) {
        pos++;
      }
      if (pos >= html.length || html[pos] !== ':') {
        continue;
      }
      pos++;
      while (pos < html.length && NovelDetailViewModel.isJsonSpace(html[pos])) {
        pos++;
      }
      if (pos >= html.length || html[pos] !== '{') {
        continue;
      }
      const braceStart: number = pos;
      let level: number = 0;
      let inString: boolean = false;
      let escape: boolean = false;
      for (let i = braceStart; i < html.length; i++) {
        const char = html[i];
        if (escape) {
          escape = false;
          continue;
        }
        if (char === '\\' && inString) {
          escape = true;
          continue;
        }
        if (char === '"') {
          inString = !inString;
          continue;
        }
        if (!inString) {
          if (char === '{') {
            level++;
          } else if (char === '}') {
            level--;
            if (level === 0) {
              const frag: JsonFragment = new JsonFragment();
              frag.json = html.substring(braceStart, i + 1);
              frag.start = braceStart;
              frag.end = i + 1;
              return frag;
            }
          }
        }
      }
      return null;
    }
  }

  /** JSON 键值间隔空白判断（extractJsonFragment 值定位用） */
  private static isJsonSpace(ch: string): boolean {
    return ch === ' ' || ch === '\n' || ch === '\r' || ch === '\t';
  }

  formatDate(dateStr: string | undefined): string {
    if (!dateStr) return '';
    const date = new Date(dateStr);
    return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`;
  }

  formatWordCount(count: number): ResourceStr {
    if (count < 1000) return `${count}字`;
    if (count < 10000) return `${(count / 1000).toFixed(1)}千字`;
    return `${(count / 10000).toFixed(1)}万字`;
  }

  /** 收藏小说（带公开/私密与收藏标签） */
  async bookmark(restrict: 'public' | 'private', tags: string[] = []) {
    if (this.isBookmarkLoading) return;
    this.isBookmarkLoading = true;
    try {
      await pixiv.addNovelBookmark(this.novelId, restrict, tags);
      this.interaction.setBookmarked(this.novelInfo, true);
    } catch (e) {
      logger.error(e);
    } finally {
      this.isBookmarkLoading = false;
    }
  }

  /** 取消收藏小说 */
  async unbookmark() {
    if (this.isBookmarkLoading) return;
    this.isBookmarkLoading = true;
    try {
      await pixiv.deleteNovelBookmark(this.novelId);
      this.interaction.setBookmarked(this.novelInfo, false);
    } catch (e) {
      logger.error(e);
    } finally {
      this.isBookmarkLoading = false;
    }
  }

  /** 候选收藏标签：作品自身标签 */
  get tagCandidates(): string[] {
    return (this.novelInfo?.tags || []).map((tag: PixivTag): string => tag.name);
  }

  /**
   * 组装单本 EPUB 片段（章节/图片/封面/元数据）。
   * filePrefix：系列合并导出时传各话前缀，避免包内资源/章节路径冲突；单本导出传空。
   * 返回 null 表示正文未就绪；个别资源拉取失败仅降级（跳过该图）。
   */
  async buildEpubFragments(filePrefix: string = ''): Promise<EpubFragments | null> {
    const info: PixivNovel | null = this.novelInfo;
    if (info === null || this.paragraphs.length === 0) {
      return null;
    }
    const paras: NovelParagraph[] = this.paragraphs;

    // —— pass1: 收集全书资源 URL（插图/表情）——
    const assetUrls: Set<string> = new Set<string>();
    for (const p of paras) {
      if (p.kind === 'image' && p.imageUrl !== '') {
        assetUrls.add(p.imageUrl);
      }
      for (const span of p.emojiSpans) {
        if (span.url !== '') {
          assetUrls.add(span.url);
        }
      }
    }

    // —— pass2: 拉取资源字节（imgcache 磁盘优先，未命中在线拉取并写盘；并发 3），成功集 okUrls ——
    const okUrls: Set<string> = new Set<string>();
    const okBytes: Record<string, ArrayBuffer> = {};
    const urlList: string[] = Array.from(assetUrls);
    let next: number = 0;
    const fetchWorker = async (): Promise<void> => {
      while (next < urlList.length) {
        const url: string = urlList[next++];
        const bytes: ArrayBuffer | null = await imageCache.fetchBytesCached(url);
        if (bytes !== null) {
          okBytes[url] = bytes;
          okUrls.add(url);
        } else {
          logger.warn(`epub asset unavailable: ${url}`);
        }
      }
    };
    const workers: Promise<void>[] = [];
    const workerCount: number = Math.min(3, urlList.length);
    for (let w: number = 0; w < workerCount; w++) {
      workers.push(fetchWorker());
    }
    await Promise.all(workers);

    // —— 资源登记（成功资源 url 去重 → 包内文件名 + 字节）——
    const images: EpubImage[] = [];
    const assetByUrl: Record<string, EpubImage> = {};
    let imgSeq: number = 0;
    let emojiSeq: number = 0;
    const registerAsset = (url: string, isEmoji: boolean): string => {
      const existed: EpubImage | undefined = assetByUrl[url];
      if (existed !== undefined) {
        return existed.name;
      }
      const ext: string = guessImageExt(url);
      const img: EpubImage = new EpubImage();
      img.name = `images/${filePrefix}${isEmoji ? 'emoji' : 'img'}${String(isEmoji ? emojiSeq++ : imgSeq++).padStart(3, '0')}.${ext}`;
      img.mime = imageMimeOfExt(ext);
      img.bytes = okBytes[url];
      images.push(img);
      assetByUrl[url] = img;
      return img.name;
    };

    // —— 章节划分（[chapter:] 标题段切章；无章题前缀归首章，章题 = 小说标题）——
    const chapterFileOfPara: string[] = [];
    let fileSeq: number = 1;
    for (let i: number = 0; i < paras.length; i++) {
      if (paras[i].isTitle && i > 0) {
        fileSeq++;
      }
      chapterFileOfPara.push(`text/${filePrefix}ch${String(fileSeq).padStart(3, '0')}.xhtml`);
    }

    // —— pass3: body 组装（成功资源才生成引用，失败插图降级占位、失败表情剔除）——
    const chapters: EpubChapter[] = [];
    let currentFile: string = chapterFileOfPara[0];
    let chapterTitle: string = info.title;
    let bodyLines: string[] = [];
    for (let i: number = 0; i < paras.length; i++) {
      if (chapterFileOfPara[i] !== currentFile) {
        NovelDetailViewModel.epubFlushChapter(chapters, currentFile, chapterTitle, bodyLines);
        currentFile = chapterFileOfPara[i];
        bodyLines = [];
        chapterTitle = info.title;
      }
      const p: NovelParagraph = paras[i];
      if (p.isTitle) {
        chapterTitle = p.text;
      }
      bodyLines.push(this.epubParagraphHtml(p, i, chapterFileOfPara, registerAsset, okUrls));
    }
    NovelDetailViewModel.epubFlushChapter(chapters, currentFile, chapterTitle, bodyLines);

    // —— 封面（novel image_urls，纯文本小说同样有封面；磁盘缓存优先）——
    let cover: EpubImage | null = null;
    const coverUrl: string = info.image_urls?.large || info.image_urls?.medium || '';
    if (coverUrl !== '') {
      const coverBytes: ArrayBuffer | null = await imageCache.fetchBytesCached(coverUrl);
      if (coverBytes !== null) {
        const ext: string = guessImageExt(coverUrl);
        cover = new EpubImage();
        cover.name = `images/${filePrefix}cover.${ext}`;
        cover.mime = imageMimeOfExt(ext);
        cover.bytes = coverBytes;
      } else {
        logger.warn(`epub cover unavailable: ${coverUrl}`);
      }
    }

    const frag: EpubFragments = new EpubFragments();
    frag.title = info.title;
    frag.author = info.user?.name ?? '';
    frag.identifier = `pixiv-novel-${info.id}`;
    frag.cover = cover;
    frag.chapters = chapters;
    frag.images = images;
    return frag;
  }

  /**
   * 生成整本 EPUB 字节流（EPUB 3.0，插图/表情/封面全嵌入）。
   * 返回 null 表示正文未就绪；个别资源拉取失败仅降级（跳过该图）。
   */
  async buildEpubBytes(): Promise<Uint8Array | null> {
    const frag: EpubFragments | null = await this.buildEpubFragments();
    if (frag === null) {
      return null;
    }
    const book: EpubBook = new EpubBook();
    book.title = frag.title;
    book.author = frag.author;
    book.language = 'ja';
    book.identifier = frag.identifier;
    book.cover = frag.cover;
    book.chapters = frag.chapters;
    book.images = frag.images;
    return buildEpubBytes(book);
  }

  /** 拉取段落插图字节（imgcache 磁盘优先，未命中在线拉取并写盘；并发 3）：url → bytes */
  private async fetchParagraphImageBytes(urls: string[]): Promise<Record<string, ArrayBuffer>> {
    const result: Record<string, ArrayBuffer> = {};
    const uniq: string[] = Array.from(new Set(urls));
    let next = 0;
    const worker = async (): Promise<void> => {
      while (next < uniq.length) {
        const url: string = uniq[next++];
        const bytes: ArrayBuffer | null = await imageCache.fetchBytesCached(url);
        if (bytes !== null) {
          result[url] = bytes;
        } else {
          logger.warn(`paragraph image unavailable: ${url}`);
        }
      }
    };
    const workers: Promise<void>[] = [];
    const workerCount: number = Math.min(3, uniq.length);
    for (let w = 0; w < workerCount; w++) {
      workers.push(worker());
    }
    await Promise.all(workers);
    return result;
  }

  /**
   * 组装 PDF 书稿数据（块级：标题/正文/插图/跳转/换页标记 + 封面字节）。
   * 插图拉取失败或格式不支持降级占位文本；行内表情 PUA 剔除。
   * 返回 null 表示正文未就绪。
   */
  async buildPdfBookData(): Promise<PdfBookData | null> {
    const info: PixivNovel | null = this.novelInfo;
    if (info === null || this.paragraphs.length === 0) {
      return null;
    }
    const paras: NovelParagraph[] = this.paragraphs;

    // —— 插图字节预取（磁盘优先，并发 3）——
    const imgUrls: string[] = [];
    for (const p of paras) {
      if (p.kind === 'image' && p.imageUrl !== '' && isPdfSupportedImage(p.imageUrl)) {
        imgUrls.push(p.imageUrl);
      }
    }
    const imageBytes: Record<string, ArrayBuffer> = await this.fetchParagraphImageBytes(imgUrls);

    const book: PdfBookData = new PdfBookData();
    book.title = info.title;
    book.author = info.user?.name ?? '';

    // —— 封面（novel image_urls；磁盘缓存优先）——
    const coverUrl: string = info.image_urls?.large || info.image_urls?.medium || '';
    if (coverUrl !== '' && isPdfSupportedImage(coverUrl)) {
      const coverBytes: ArrayBuffer | null = await imageCache.fetchBytesCached(coverUrl);
      if (coverBytes !== null) {
        book.coverBytes = coverBytes;
        book.coverExt = guessImageExt(coverUrl);
      } else {
        logger.warn(`pdf cover unavailable: ${coverUrl}`);
      }
    }

    // —— 段落 → 块（插图字节可得才生成 image 块，失败降级占位文本）——
    for (const p of paras) {
      if (p.kind === 'image') {
        const bytes: ArrayBuffer | undefined = p.imageUrl !== '' ? imageBytes[p.imageUrl] : undefined;
        if (bytes !== undefined) {
          const img: PdfBlock = new PdfBlock();
          img.kind = 'image';
          img.imageBytes = bytes;
          img.imageExt = guessImageExt(p.imageUrl);
          book.blocks.push(img);
        } else {
          const ph: PdfBlock = new PdfBlock();
          ph.text = '[image]';
          ph.isAux = true;
          book.blocks.push(ph);
        }
        continue;
      }
      const block: PdfBlock = new PdfBlock();
      block.text = stripEmojiPlaceholders(p.text);
      block.isTitle = p.isTitle;
      block.pageBreakBefore = p.pageBreakBefore;
      block.isAux = p.kind === 'jump';
      if (block.text === '' && !block.isTitle) {
        continue;
      }
      book.blocks.push(block);
    }
    return book.blocks.length > 0 ? book : null;
  }

  /**
   * 组装 Markdown 文本（标题/正文/插图 base64 data URI 自包含；行内表情 PUA 剔除）。
   * 返回 null 表示正文未就绪。
   */
  async buildNovelMarkdown(): Promise<string | null> {
    const info: PixivNovel | null = this.novelInfo;
    if (info === null || this.paragraphs.length === 0) {
      return null;
    }
    const paras: NovelParagraph[] = this.paragraphs;

    // —— 插图字节预取（含 gif/webp，data URI 均可承载）——
    const imgUrls: string[] = [];
    for (const p of paras) {
      if (p.kind === 'image' && p.imageUrl !== '') {
        imgUrls.push(p.imageUrl);
      }
    }
    const imageBytes: Record<string, ArrayBuffer> = await this.fetchParagraphImageBytes(imgUrls);

    const parts: string[] = [];
    parts.push(`# ${info.title}`);
    const author: string = info.user?.name ?? '';
    if (author !== '') {
      parts.push(author);
    }
    const coverUrl: string = info.image_urls?.large || info.image_urls?.medium || '';
    if (coverUrl !== '') {
      const coverBytes: ArrayBuffer | null = await imageCache.fetchBytesCached(coverUrl);
      if (coverBytes !== null) {
        parts.push(`![cover](${imageBase64DataUri(coverBytes, coverUrl)})`);
      }
    }
    for (const p of paras) {
      if (p.kind === 'image') {
        const bytes: ArrayBuffer | undefined = p.imageUrl !== '' ? imageBytes[p.imageUrl] : undefined;
        if (bytes !== undefined) {
          parts.push(`![image](${imageBase64DataUri(bytes, p.imageUrl)})`);
        } else {
          parts.push('[image]');
        }
        continue;
      }
      const text: string = stripEmojiPlaceholders(p.text);
      if (text === '') {
        continue;
      }
      if (p.isTitle) {
        parts.push(`## ${text}`);
      } else {
        parts.push(text);
      }
    }
    return parts.join('\n\n');
  }

  /** 下载时预取全书资源字节（插图/表情/封面）到本书资产目录：离线图文阅读与离线 EPUB 导出依赖；磁盘已有自动跳过 */
  async prefetchNovelAssets(): Promise<void> {
    const urls: string[] = [];
    for (const p of this.paragraphs) {
      if (p.kind === 'image' && p.imageUrl !== '') {
        urls.push(p.imageUrl);
      }
      for (const span of p.emojiSpans) {
        if (span.url !== '') {
          urls.push(span.url);
        }
      }
    }
    const info: PixivNovel | null = this.novelInfo;
    const coverUrl: string = info !== null ? (info.image_urls?.large || info.image_urls?.medium || '') : '';
    if (coverUrl !== '') {
      urls.push(coverUrl);
    }
    const uniq: string[] = Array.from(new Set(urls));
    let next: number = 0;
    let okCount: number = 0;
    const worker = async (): Promise<void> => {
      while (next < uniq.length) {
        const url: string = uniq[next++];
        // 磁盘优先（imgcache / 本书资产目录），未命中在线拉取；统一写入本书资产目录（持久，不占 imgcache 限额）
        let bytes: ArrayBuffer | null = await imageCache.readDiskBytes(url);
        if (bytes === null) {
          try {
            const fetched: ArrayBuffer = await pixiv.fetchBytes(url);
            bytes = fetched;
          } catch (e) {
            logger.warn(`prefetch novel asset fetch failed: ${url}`);
          }
        }
        if (bytes !== null) {
          this.writeNovelAsset(url, bytes);
          okCount++;
        }
      }
    };
    const workers: Promise<void>[] = [];
    const workerCount: number = Math.min(3, uniq.length);
    for (let w: number = 0; w < workerCount; w++) {
      workers.push(worker());
    }
    await Promise.all(workers);
    logger.info(`prefetchNovelAssets done: ${okCount}/${uniq.length} urls`);
  }

  /** 单段落 → XHTML 片段（段 id=p{下标} 供 jump 锚点；插图/表情仅引用拉取成功的资源） */
  private epubParagraphHtml(p: NovelParagraph, idx: number, chapterFileOfPara: string[],
    registerAsset: (url: string, isEmoji: boolean) => string, okUrls: Set<string>): string {
    if (p.kind === 'image') {
      // 离线缓存正文无图片映射（imageUrl 空）或字节不可得：降级为占位文本而非坏 <img> 引用
      if (p.imageUrl === '' || !okUrls.has(p.imageUrl)) {
        return `<p class="jump" id="p${idx}">[image]</p>`;
      }
      const name: string = registerAsset(p.imageUrl, false);
      return `<div class="illust"><img src="../${name}" alt=""/></div>`;
    }
    if (p.kind === 'jump') {
      let inner: string = escapeXml(p.text);
      const target: number = p.jumpTargetPara;
      if (target >= 0 && target < chapterFileOfPara.length) {
        inner = `<a href="${chapterFileOfPara[target]}#p${target}">${escapeXml(p.text)}</a>`;
      }
      return `<p class="jump" id="p${idx}">${inner}</p>`;
    }
    if (p.isTitle) {
      return `<h2 id="p${idx}">${escapeXml(p.text)}</h2>`;
    }
    // 文本段（行内表情 PUA 占位符 → <img class="emoji">；字节不可得的表情静默剔除）
    let innerHtml: string = '';
    if (p.emojiSpans.length > 0) {
      for (let c: number = 0; c < p.text.length; c++) {
        const code: number = p.text.charCodeAt(c);
        const spanIdx: number = code - NOVEL_EMOJI_BASE;
        if (code >= NOVEL_EMOJI_BASE && spanIdx < p.emojiSpans.length) {
          const span: NovelEmojiSpan = p.emojiSpans[spanIdx];
          if (okUrls.has(span.url)) {
            const name: string = registerAsset(span.url, true);
            innerHtml += `<img class="emoji" src="../${name}" alt="${escapeXml(span.name)}"/>`;
          }
        } else {
          innerHtml += escapeXml(p.text.charAt(c));
        }
      }
    } else {
      innerHtml = escapeXml(p.text);
    }
    const cls: string = p.pageBreakBefore ? ' class="newpage"' : '';
    return `<p${cls} id="p${idx}">${innerHtml}</p>`;
  }

  /** 收尾单章（空 body 丢弃） */
  private static epubFlushChapter(chapters: EpubChapter[], fileName: string, title: string, bodyLines: string[]): void {
    if (bodyLines.length === 0) {
      return;
    }
    const ch: EpubChapter = new EpubChapter();
    ch.fileName = fileName;
    ch.title = title;
    ch.bodyHtml = bodyLines.join('\n');
    chapters.push(ch);
  }

}
