import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { createLogger } from '../common/utils/Logger';

const logger = createLogger('SauceNaoService');

/** 以图搜图单条匹配：pixiv 作品（illustId>0，可进详情）或非 pixiv 外链来源 */
export class SauceNaoMatch {
  /** pixiv 作品 ID，>0 表示 pixiv 匹配 */
  illustId: number = 0;
  similarity: string = '';
  /** 非 pixiv 匹配：标题 / 作者 / 来源名 / 外链 / 缩略图（pixiv 匹配留空，展示时用 API 数据） */
  title: string = '';
  author: string = '';
  sourceName: string = '';
  sourceUrl: string = '';
  thumbnailUrl: string = '';

  /** 去重/列表 key */
  key(): string {
    if (this.illustId > 0) {
      return `p${this.illustId}`;
    }
    return `e${this.sourceUrl}|${this.title}|${this.thumbnailUrl}`;
  }
}

const SAUCENAO_URL = 'https://saucenao.com/search.php';
const SAUCENAO_HOME = 'https://saucenao.com/';
const IQDB_URL = 'https://iqdb.org/';
const ASCII2D_URL = 'https://ascii2d.net/search/file';
const SAUCENAO_UA = 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Mobile Safari/537.36';

/** 以图搜图源 */
export type ImageSearchSource = 'saucenao' | 'iqdb' | 'ascii2d';

/** 字符串 → 搜索源（持久化读取用），非法值回退 saucenao */
export function parseImageSearchSource(value: string): ImageSearchSource {
  if (value === 'iqdb') {
    return 'iqdb';
  }
  if (value === 'ascii2d') {
    return 'ascii2d';
  }
  return 'saucenao';
}

/** 拉起系统相册选择器选一张图，返回 uri（取消返回 null） */
export async function pickImageUri(): Promise<string | null> {
  const picker = new photoAccessHelper.PhotoViewPicker();
  const options: photoAccessHelper.PhotoSelectOptions = {
    MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
    maxSelectNumber: 1
  };
  let result: photoAccessHelper.PhotoSelectResult;
  try {
    result = await picker.select(options);
  } catch (e) {
    const err = e as BusinessError;
    logger.error(`pickImageUri: select failed: ${err.code} ${err.message}`);
    return null;
  }
  if (!result.photoUris || result.photoUris.length === 0) {
    return null;
  }
  return result.photoUris[0];
}

/**
 * 读取并压缩图片：长边超过 720 时等比缩到 720，JPEG 75%（对齐 pixez）
 * 返回压缩后的 JPEG 字节
 */
export async function compressToJpegBuffer(uri: string): Promise<ArrayBuffer> {
  let file: fileIo.File;
  try {
    file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
  } catch (e) {
    const err = e as BusinessError;
    logger.error(`compressToJpegBuffer: open ${uri} failed: ${err.code} ${err.message}`);
    throw e;
  }
  try {
    const source = image.createImageSource(file.fd);
    const info = await source.getImageInfo();
    const w = info.size.width;
    const h = info.size.height;
    let tw = w;
    let th = h;
    if (w >= 720 || h >= 720) {
      if (w > h) {
        th = 720;
        tw = Math.round(w * 720 / h);
      } else {
        tw = 720;
        th = Math.round(h * 720 / w);
      }
    }
    const decodeOptions: image.DecodingOptions = {
      desiredSize: { width: tw, height: th }
    };
    const pixelMap = await source.createPixelMap(decodeOptions);
    const packer = image.createImagePacker();
    const data: ArrayBuffer = await packer.packToData(pixelMap, { format: 'image/jpeg', quality: 75 });
    packer.release();
    pixelMap.release();
    source.release();
    return data;
  } catch (e) {
    const err = e as BusinessError;
    logger.error(`compressToJpegBuffer: compress ${uri} failed: ${err.code} ${err.message}`);
    throw e;
  } finally {
    try {
      fileIo.closeSync(file);
    } catch (e) {
      const err = e as BusinessError;
      logger.warn(`compressToJpegBuffer: close ${uri} failed: ${err.code} ${err.message}`);
    }
  }
}

/**
 * 通用 multipart 图片上传，返回响应 HTML（SauceNAO/IQDB/ascii2d 共用）
 */
async function multipartUpload(url: string, jpeg: ArrayBuffer): Promise<string> {
  const boundary = '----PixarkBoundary' + Date.now().toString();
  const encoder = new util.TextEncoder();
  const head = `--${boundary}\r\nContent-Disposition: form-data; name="file"; filename="image.jpg"\r\nContent-Type: image/jpeg\r\n\r\n`;
  const tail = `\r\n--${boundary}--\r\n`;
  const headBytes: Uint8Array = encoder.encodeInto(head);
  const tailBytes: Uint8Array = encoder.encodeInto(tail);
  const body = new ArrayBuffer(headBytes.byteLength + jpeg.byteLength + tailBytes.byteLength);
  const bodyView = new Uint8Array(body);
  bodyView.set(headBytes, 0);
  bodyView.set(new Uint8Array(jpeg), headBytes.byteLength);
  bodyView.set(tailBytes, headBytes.byteLength + jpeg.byteLength);

  const client = http.createHttp();
  try {
    const response = await client.request(url, {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': `multipart/form-data; boundary=${boundary}`,
        'User-Agent': SAUCENAO_UA
      },
      extraData: body,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 20000,
      readTimeout: 60000
    });
    if (response.responseCode !== 200) {
      throw new Error(`HTTP ${response.responseCode}`);
    }
    return response.result as string;
  } catch (e) {
    const err = e as BusinessError;
    logger.error(`multipartUpload: ${url} request failed: ${err.code} ${err.message}`);
    throw e;
  } finally {
    client.destroy();
  }
}

/**
 * multipart 上传图片到 SauceNAO 搜索，返回结果页 HTML
 */
export async function uploadToSauceNao(jpeg: ArrayBuffer): Promise<string> {
  return multipartUpload(SAUCENAO_URL, jpeg);
}

/** 上传图片到 IQDB，返回结果页 HTML */
export async function uploadToIqdb(jpeg: ArrayBuffer): Promise<string> {
  return multipartUpload(IQDB_URL, jpeg);
}

/** 上传图片到 ascii2d，返回结果页 HTML */
export async function uploadToAscii2d(jpeg: ArrayBuffer): Promise<string> {
  return multipartUpload(ASCII2D_URL, jpeg);
}

/** 从文本中提取 pixiv 作品 ID（artworks/ 链接、illust_id 参数、pixiv_id 字段），无则 -1 */
function extractPixivId(text: string): number {
  const patterns: RegExp[] = [
    /pixiv\.net\/artworks\/(\d+)/,
    /pixiv\.net\/member_illust\.php[^"'\s]*illust_id=(\d+)/,
    /"pixiv_id"\s*:\s*"?(\d+)"?/
  ];
  for (const pattern of patterns) {
    const m = text.match(pattern);
    if (m) {
      return parseInt(m[1], 10);
    }
  }
  return -1;
}

/** HTML 实体解码（常见字符） */
function decodeEntities(text: string): string {
  return text
    .replace(/&quot;/g, '"')
    .replace(/&#0?39;/g, "'")
    .replace(/&apos;/g, "'")
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&')
    .trim();
}

/** 相对 URL 补全（协议相对 // 补 https:），非法返回空串 */
function absoluteUrl(url: string): string {
  if (url.startsWith('//')) {
    return `https:${url}`;
  }
  if (/^https?:\/\//.test(url)) {
    return url;
  }
  return '';
}

/** 主机名 → 来源显示名（已知站点友好名，其余用主机名） */
function hostToName(url: string): string {
  const m = url.match(/^https?:\/\/([^/?#]+)/);
  if (!m) {
    return '';
  }
  let host = m[1];
  if (host.startsWith('www.')) {
    host = host.slice(4);
  }
  if (host === 'danbooru.donmai.us') {
    return 'Danbooru';
  }
  if (host === 'gelbooru.com') {
    return 'Gelbooru';
  }
  if (host === 'yande.re') {
    return 'yande.re';
  }
  if (host === 'konachan.com' || host === 'konachan.net') {
    return 'Konachan';
  }
  if (host === 'chan.sankakucomplex.com') {
    return 'Sankaku';
  }
  if (host === 'anime-pictures.net') {
    return 'Anime Pictures';
  }
  if (host === 'seiga.nicovideo.jp') {
    return 'Niconico Seiga';
  }
  if (host === 'twitter.com' || host === 'x.com') {
    return 'X (Twitter)';
  }
  if (host === 'anidb.net') {
    return 'AniDB';
  }
  if (host === 'myanimelist.net') {
    return 'MyAnimeList';
  }
  if (host === 'zerochan.net') {
    return 'Zerochan';
  }
  if (host === 'e-shuushuu.net') {
    return 'e-shuushuu';
  }
  return host;
}

/** 块内外部锚点信息 */
interface AnchorInfo {
  url: string;
  text: string;
}

/** 块内外部锚点（排除搜索源自身与 pixiv），最多 max 个；锚点文本取紧跟开标签的文本（嵌套图片等则为空） */
function externalAnchors(block: string, max: number): AnchorInfo[] {
  const out: AnchorInfo[] = [];
  const re = /<a[^>]*href=["']([^"']+)["'][^>]*>/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(block)) !== null && out.length < max) {
    const url = absoluteUrl(m[1]);
    if (!url) {
      continue;
    }
    if (url.includes('saucenao.com') || url.includes('iqdb.org') || url.includes('ascii2d.net') || url.includes('pixiv.net')) {
      continue;
    }
    const rest = block.substring(m.index + m[0].length);
    const tm = rest.match(/^\s*([^<]{1,300})/);
    out.push({ url: url, text: tm ? tm[1] : '' });
  }
  return out;
}

/** 块内第一个外部锚点（排除搜索源自身与 pixiv），无则 null */
function firstExternalAnchor(block: string): AnchorInfo | null {
  const list = externalAnchors(block, 1);
  return list.length > 0 ? list[0] : null;
}

/** 块内第一张 http(s) 图片地址，无则空串 */
function extractFirstImage(block: string): string {
  const m = block.match(/<img[^>]+src=["']([^"']+)["']/);
  if (!m) {
    return '';
  }
  return absoluteUrl(m[1]);
}

/**
 * 解析 SauceNAO 结果页 HTML（按 result 容器块，去重，保持顺序）：
 * pixiv 匹配提取作品 ID；非 pixiv 匹配（Danbooru/Twitter/H-Misc 等）提取标题/作者/缩略图/外链
 */
export function parseSauceNaoResults(html: string): SauceNaoMatch[] {
  const results: SauceNaoMatch[] = [];
  const seen = new Set<string>();
  const blocks = html.split('<div class="result"');
  for (let i = 1; i < blocks.length; i++) {
    const block = blocks[i];
    const simMatch = block.match(/class="resultsimilarityinfo">\s*([\d.]+)\s*%/);
    const illustId = extractPixivId(block);
    if (illustId > 0) {
      const key = `p${illustId}`;
      if (seen.has(key)) {
        continue;
      }
      seen.add(key);
      const item = new SauceNaoMatch();
      item.illustId = illustId;
      item.similarity = simMatch ? `${simMatch[1]}%` : '';
      results.push(item);
      continue;
    }
    // 非 pixiv 匹配
    const titleMatch = block.match(/class="resulttitle">\s*(?:<strong>)?\s*([^<]+)/);
    const title = titleMatch ? decodeEntities(titleMatch[1]) : '';
    const anchor = firstExternalAnchor(block);
    const thumbnail = extractFirstImage(block);
    if (!title && !anchor && !thumbnail) {
      continue;
    }
    const item = new SauceNaoMatch();
    item.similarity = simMatch ? `${simMatch[1]}%` : '';
    item.title = title;
    item.thumbnailUrl = thumbnail;
    if (anchor) {
      item.sourceUrl = anchor.url;
      item.sourceName = hostToName(anchor.url);
      if (!title && anchor.text) {
        item.title = decodeEntities(anchor.text);
      }
    }
    if (!item.sourceName) {
      // 无外链时用索引名兜底（img title="Index #18: H-Misc (nhentai) - xxx.jpg"）
      const idx = block.match(/Index #\d+:\s*([^"]+)/);
      if (idx) {
        let name = idx[1];
        const dash = name.indexOf(' - ');
        if (dash > 0) {
          name = name.substring(0, dash);
        }
        item.sourceName = name.trim();
      }
    }
    const creator = block.match(/Creator(?:\(s\))?:\s*<\/strong>\s*([^<]+)/);
    if (creator) {
      item.author = decodeEntities(creator[1]);
    }
    const dedup = item.key();
    if (seen.has(dedup)) {
      continue;
    }
    seen.add(dedup);
    results.push(item);
  }
  return results;
}

/**
 * 解析 IQDB 结果页 HTML（按 <td class='image'> 块，去重，保持顺序）：
 * IQDB 索引的是 Danbooru/Sankaku/e-shuushuu 等图站（不含 pixiv），非 pixiv 匹配提取服务名/相似度/缩略图/外链
 */
export function parseIqdbResults(html: string): SauceNaoMatch[] {
  const results: SauceNaoMatch[] = [];
  const seen = new Set<string>();
  const normalized = html.split('class="image"').join("class='image'");
  const blocks = normalized.split("<td class='image'>");
  for (let i = 1; i < blocks.length; i++) {
    const block = blocks[i];
    const simMatch = block.match(/([\d.]+)\s*%\s*similarity/);
    const illustId = extractPixivId(block);
    if (illustId > 0) {
      const key = `p${illustId}`;
      if (seen.has(key)) {
        continue;
      }
      seen.add(key);
      const item = new SauceNaoMatch();
      item.illustId = illustId;
      item.similarity = simMatch ? `${simMatch[1]}%` : '';
      results.push(item);
      continue;
    }
    // 非 pixiv 匹配：必须有外链与相似度（排除"你的图片"块）
    const anchor = firstExternalAnchor(block);
    if (!anchor || !simMatch) {
      continue;
    }
    const item = new SauceNaoMatch();
    item.similarity = `${simMatch[1]}%`;
    item.sourceUrl = anchor.url;
    item.sourceName = hostToName(anchor.url);
    item.title = anchor.text ? decodeEntities(anchor.text) : '';
    const svc = block.match(/class=["']service-icon["'][^>]*>\s*([^<]+)/);
    if (svc) {
      // 服务名优先（e-shuushuu / Sankaku Channel / Danbooru 等）
      item.sourceName = decodeEntities(svc[1]);
    }
    const thumb = block.match(/<img[^>]+src=["']([^"']+)["']/);
    if (thumb) {
      const src = thumb[1];
      // iqdb 缩略图为根相对路径（/e-shuushuu/...），补站点前缀
      item.thumbnailUrl = src.startsWith('/') ? `https://iqdb.org${src}` : absoluteUrl(src);
    }
    const dedup = item.key();
    if (seen.has(dedup)) {
      continue;
    }
    seen.add(dedup);
    results.push(item);
  }
  return results;
}

/**
 * 解析 ascii2d 结果页 HTML（去重，保持顺序；ascii2d 无相似度）：
 * 当前结构为 <div class="row item-box">（兼容旧 <div class="item-box"），
 * detail-box 内第一外链为原作品（pixiv 作品 ID / Twitter / ニコニコ静画等），第二外链为作者
 */
export function parseAscii2dResults(html: string): SauceNaoMatch[] {
  const results: SauceNaoMatch[] = [];
  const seen = new Set<string>();
  let blocks = html.split('<div class="row item-box"');
  if (blocks.length <= 1) {
    blocks = html.split('<div class="item-box');
  }
  for (let i = 1; i < blocks.length; i++) {
    const block = blocks[i];
    const illustId = extractPixivId(block);
    if (illustId > 0) {
      const key = `p${illustId}`;
      if (seen.has(key)) {
        continue;
      }
      seen.add(key);
      const item = new SauceNaoMatch();
      item.illustId = illustId;
      results.push(item);
      continue;
    }
    // 非 pixiv 匹配：必须有外链
    const anchors = externalAnchors(block, 2);
    if (anchors.length === 0) {
      continue;
    }
    const item = new SauceNaoMatch();
    item.sourceUrl = anchors[0].url;
    item.sourceName = hostToName(anchors[0].url);
    item.title = anchors[0].text ? decodeEntities(anchors[0].text) : '';
    if (anchors.length > 1 && anchors[1].text) {
      item.author = decodeEntities(anchors[1].text);
    }
    const thumb = block.match(/<img[^>]+src=["']([^"']+)["']/);
    if (thumb) {
      const src = thumb[1];
      // ascii2d 缩略图为根相对路径（/thumbnail/...），补站点前缀
      item.thumbnailUrl = src.startsWith('/') ? `https://ascii2d.net${src}` : absoluteUrl(src);
    }
    const dedup = item.key();
    if (seen.has(dedup)) {
      continue;
    }
    seen.add(dedup);
    results.push(item);
  }
  return results;
}

/** 统一入口：按源上传并解析，返回 pixiv 匹配列表 */
export async function searchImageBySource(source: ImageSearchSource, jpeg: ArrayBuffer): Promise<SauceNaoMatch[]> {
  if (source === 'iqdb') {
    return parseIqdbResults(await uploadToIqdb(jpeg));
  }
  if (source === 'ascii2d') {
    return parseAscii2dResults(await uploadToAscii2d(jpeg));
  }
  return parseSauceNaoResults(await uploadToSauceNao(jpeg));
}

/** 统一上传入口（WebView 模式用）：按源上传，返回结果页原始 HTML（不解析） */
export async function uploadImageBySource(source: ImageSearchSource, jpeg: ArrayBuffer): Promise<string> {
  if (source === 'iqdb') {
    return uploadToIqdb(jpeg);
  }
  if (source === 'ascii2d') {
    return uploadToAscii2d(jpeg);
  }
  return uploadToSauceNao(jpeg);
}

/** 源主页地址（WebView 模式回退、相对资源 base 用） */
export function sourceHome(source: ImageSearchSource): string {
  if (source === 'iqdb') {
    return 'https://iqdb.org/';
  }
  if (source === 'ascii2d') {
    return 'https://ascii2d.net/';
  }
  return SAUCENAO_HOME;
}

/** 给返回的 HTML 注入对应源的 base，使相对资源仍解析到源站点 */
export function injectBaseHref(html: string, source: ImageSearchSource = 'saucenao'): string {
  if (html.includes('<base ')) {
    return html;
  }
  const baseTag = '<base href="' + sourceHome(source) + '">';
  if (html.includes('<head>')) {
    return html.replace('<head>', '<head>' + baseTag);
  }
  if (html.includes('<HEAD>')) {
    return html.replace('<HEAD>', '<HEAD>' + baseTag);
  }
  return baseTag + html;
}

/** ascii2d 页内填表提交脚本（隐藏/可见 WebView 共用）：
 *  base64 还原 File → DataTransfer 塞入 file input → form.submit()，
 *  与真人浏览器上传一致（Chromium 指纹 + Rails token），可过 CF 盾；
 *  form.submit() 不触发 onsubmit 校验，saucenao/ascii2d 通用（file input 均为 name=file） */
export function buildAscii2dSubmitScript(jpegB64: string): string {
  return `(function(){try{var input=document.querySelector("input[name=file]");` +
    `if(!input||!input.form){return "noinput";}` +
    `var bin=atob("${jpegB64}");var arr=new Uint8Array(bin.length);` +
    `for(var i=0;i<bin.length;i++){arr[i]=bin.charCodeAt(i);}` +
    `var file=new File([arr],"image.jpg",{type:"image/jpeg"});` +
    `var dt=new DataTransfer();dt.items.add(file);input.files=dt.files;` +
    `input.form.submit();return "ok";}catch(e){return "err:"+e;}})()`;
}

/** 自动提交被 CF 拦截（403）后的回退脚本：仅把图片填入 file input 不提交，
 *  搜索按钮留给用户真实手势点击（触发 Turnstile 人机校验，合成提交不带 token 会被拒） */
export function buildFileFillScript(jpegB64: string): string {
  return `(function(){try{var input=document.querySelector("input[name=file]");` +
    `if(!input){return "noinput";}` +
    `var bin=atob("${jpegB64}");var arr=new Uint8Array(bin.length);` +
    `for(var i=0;i<bin.length;i++){arr[i]=bin.charCodeAt(i);}` +
    `var file=new File([arr],"image.jpg",{type:"image/jpeg"});` +
    `var dt=new DataTransfer();dt.items.add(file);input.files=dt.files;` +
    `input.dispatchEvent(new Event("change",{bubbles:true}));return "ok";}` +
    `catch(e){return "err:"+e;}})()`;
}

/** 结果页探测脚本：区分真实结果页与 CF 质询页/中转页。
 *  质询页 URL 与结果页相同（如 ascii2d /search 上弹盾），不能靠 URL 匹配判定，
 *  用「已到达结果 URL 且无质询标志元素」判定（返回 ok / wait / challenge） */
export function buildResultProbeScript(source: ImageSearchSource): string {
  const urlMark = source === 'ascii2d' ? '/search' : 'search.php';
  return `(function(){try{` +
    `if(location.href.indexOf("${urlMark}")<0){return "wait";}` +
    // Turnstile 质询元素多在 iframe 内，主文档探测需覆盖 chl_page 编排脚本与多语种文案
    `if(document.querySelector("#challenge-form,#challenge-error-text,#challenge-running,.cf-turnstile,#cf-please-wait,script[src*='/cdn-cgi/challenge-platform/']")){return "challenge";}` +
    `var t=((document.title||'')+' '+(document.body?document.body.innerText.substring(0,120):'')).toLowerCase();` +
    `if(t.indexOf('请稍候')>=0||t.indexOf('just a moment')>=0||t.indexOf('attention required')>=0){return "challenge";}` +
    `return "ok";}` +
    `catch(e){return "err:"+e;}})()`;
}

/** 规整 runJavaScript 返回值（部分内核对字符串结果做 JSON 编码，带引号/转义需还原） */
export function normalizeScriptResult(result: string): string {
  if (result.startsWith('"')) {
    try {
      return JSON.parse(result) as string;
    } catch (e) {
      logger.warn('normalizeScriptResult: JSON.parse failed');
    }
  }
  return result;
}

export { SAUCENAO_URL, SAUCENAO_HOME }
