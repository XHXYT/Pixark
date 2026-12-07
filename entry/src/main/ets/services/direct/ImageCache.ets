import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { createLogger } from '../../common/utils/Logger';
import { _PixState } from '../../entryability/AppState';
import { pixiv } from '../PixivService';
import { appSettings } from '../../common/entity/SettingsModel';
import { isFanboxImageUrl } from '../fanbox/FanboxModels';

const logger = createLogger('ImageCache');

/** 缓存文件条目（LRU 淘汰用） */
interface CacheFileEntry {
  path: string;
  size: number;
  /** 最后访问/写入时间（秒，statSync.mtime） */
  mtime: number;
}

/** 内存缓存上限（张），超出入队最早者淘汰（不主动 release，可能仍在显示中，交由 GC 回收） */
const MEMORY_LIMIT = 24;

/**
 * 缓存解码结果
 */
export interface CachedImage {
  pixelMap: image.PixelMap;
  /** 原图宽度（px） */
  width: number;
  /** 原图高度（px） */
  height: number;
}

/**
 * pximg 图片缓存服务
 *
 * 背景：i.pximg.net / s.pximg.net 被运营商 SNI 阻断（真实 SNI 即 RST），
 * ImageKnife 等通用图片库走系统网络栈必然失败，因此图片统一经
 * DirectHttpClient.fetchBytes（SNI-less 直连 + Referer 防盗链）拉取字节，
 * 再本地解码为 PixelMap 交给组件渲染。
 *
 * 三级结构：
 * 1. 内存 LRU：url@目标解码宽度 → 解码后的 PixelMap；
 * 2. 磁盘缓存：filesDir/imgcache/<hash>.img 存原始字节（跨启动复用）；
 * 3. in-flight 合并：同 key 并发请求只发一次网络。
 */
class ImageCacheService {
  /** 内存 LRU（Map 插入序即访问序，命中时 delete+set 移到队尾） */
  private readonly memCache: Map<string, CachedImage> = new Map();
  /** 进行中的请求（同 key 合并） */
  private readonly inflight: Map<string, Promise<CachedImage>> = new Map();

  /**
   * 加载图片（内存 → 磁盘 → 网络），返回解码后的 PixelMap
   * @param url pximg 图片地址
   * @param targetWidthPx 期望解码宽度（px），按原图宽高比等比降采样，不会放大
   */
  async load(url: string, targetWidthPx: number): Promise<CachedImage> {
    const key = `${url}@${Math.round(targetWidthPx)}`;
    const cached = this.memCache.get(key);
    if (cached !== undefined) {
      // LRU touch：移到队尾
      this.memCache.delete(key);
      this.memCache.set(key, cached);
      return cached;
    }
    const running = this.inflight.get(key);
    if (running !== undefined) {
      return running;
    }
    const task = this.doLoad(url, targetWidthPx, key);
    this.inflight.set(key, task);
    try {
      return await task;
    } finally {
      this.inflight.delete(key);
    }
  }

  /**
   * 内存缓存同步探测（不触发磁盘/网络加载，未命中返回 null）：
   * 分页翻页组件重建时首帧直出已缓存图片，消除占位图闪一下。
   */
  peek(url: string, targetWidthPx: number): CachedImage | null {
    const key = `${url}@${Math.round(targetWidthPx)}`;
    const cached = this.memCache.get(key);
    if (cached !== undefined) {
      // LRU touch：移到队尾
      this.memCache.delete(key);
      this.memCache.set(key, cached);
      return cached;
    }
    return null;
  }

  /**
   * 原始字节级访问（不解码）：磁盘命中直接返回，未命中拉取并写盘后返回，失败返回 null。
   * EPUB 导出 / 小说下载预取等字节消费方使用；写盘走统一 LRU 限额管理。
   */
  async fetchBytesCached(url: string): Promise<ArrayBuffer | null> {
    const disk = await this.readDisk(url);
    if (disk !== null) {
      return disk;
    }
    try {
      const bytes = await pixiv.fetchBytes(url, this.refererForUrl(url));
      await this.writeDisk(url, bytes);
      return bytes;
    } catch (e) {
      logger.warn(`fetchBytesCached failed: ${url}`);
      return null;
    }
  }

  /** 图片防盗链 Referer：FANBOX 图床用 fanbox.cc，其余不传（DirectHttp 默认 app-api） */
  private refererForUrl(url: string): string | undefined {
    return isFanboxImageUrl(url) ? 'https://www.fanbox.cc' : undefined;
  }

  /**
   * 磁盘缓存是否已有该 URL 且可解码为图片（FANBOX 正文图 WebView 预取前探测）；
   * 不可解码（曾被写入错误页字节）顺手清除并返回 false
   */
  async diskImageValid(url: string): Promise<boolean> {
    const buf = await this.readDisk(url);
    if (buf === null) {
      return false;
    }
    try {
      await this.decode(buf, 720);
      return true;
    } catch (e) {
      logger.warn(`disk cache not decodable, remove: ${url}`);
      this.removeDisk(url);
      return false;
    }
  }

  /** 外部取回的图片字节直接写磁盘缓存（FANBOX 正文图经 WebView 通道取回后写入） */
  async putBytes(url: string, buf: ArrayBuffer): Promise<void> {
    await this.writeDisk(url, buf);
  }

  private async doLoad(url: string, targetWidthPx: number, key: string): Promise<CachedImage> {
    // 1. 磁盘命中：直接解码；解码失败（缓存损坏）则删除文件走网络
    const disk = await this.readDisk(url);
    if (disk !== null) {
      try {
        const fromDisk = await this.decode(disk, targetWidthPx);
        this.putMemory(key, fromDisk);
        return fromDisk;
      } catch (e) {
        logger.warn(`disk cache corrupt, refetch: ${url}`);
        this.removeDisk(url);
      }
    }
    // 2. 网络拉取 + 写磁盘
    const bytes = await pixiv.fetchBytes(url, this.refererForUrl(url));
    await this.writeDisk(url, bytes);
    // 3. 解码 + 内存缓存
    const result = await this.decode(bytes, targetWidthPx);
    this.putMemory(key, result);
    return result;
  }

  /**
   * 解码为 PixelMap，按 targetWidthPx 等比降采样（不超过原始尺寸）
   */
  private async decode(buf: ArrayBuffer, targetWidthPx: number): Promise<CachedImage> {
    const source = image.createImageSource(buf);
    try {
      const info = await source.getImageInfo();
      const srcW = info.size.width;
      const srcH = info.size.height;
      if (srcW <= 0 || srcH <= 0) {
        throw new Error(`invalid image size ${srcW}x${srcH}`);
      }
      const scale = Math.min(1, targetWidthPx / srcW);
      const options: image.DecodingOptions = {
        desiredSize: {
          width: Math.max(1, Math.round(srcW * scale)),
          height: Math.max(1, Math.round(srcH * scale))
        }
      };
      const pixelMap = await source.createPixelMap(options);
      return { pixelMap: pixelMap, width: srcW, height: srcH };
    } finally {
      source.release();
    }
  }

  private putMemory(key: string, value: CachedImage): void {
    this.memCache.set(key, value);
    while (this.memCache.size > MEMORY_LIMIT) {
      const oldest = this.memCache.keys().next();
      if (oldest.done) {
        break;
      }
      this.memCache.delete(oldest.value);
    }
  }

  private getCacheDir(): string {
    return `${_PixState.Context.filesDir}/imgcache`;
  }

  private diskPath(url: string): string {
    return `${this.getCacheDir()}/${hashUrl(url)}.img`;
  }

  private async ensureDir(): Promise<void> {
    const dir = this.getCacheDir();
    try {
      if (!await fileIo.access(dir)) {
        await fileIo.mkdir(dir, true);
      }
    } catch (e) {
      // 目录已存在等并发冲突忽略
    }
  }

  private async readDisk(url: string): Promise<ArrayBuffer | null> {
    const path = this.diskPath(url);
    const buf = await this.readFileAt(path);
    if (buf !== null) {
      // LRU touch：刷新 mtime 为当前时间，淘汰时按最久未用排序（SDK 仅有同步 void 形式，单次轻量调用）
      try {
        fileIo.utimes(path, Math.floor(Date.now() / 1000));
      } catch (e) { /* touch 失败不影响命中 */ }
      return buf;
    }
    // 下载小说资产目录回退（离线显示/导出命中共用；未注册或文件不存在自然跳过）
    for (const dir of this.assetDirs) {
      const assetBuf = await this.readFileAt(`${dir}/${assetFileName(url)}`);
      if (assetBuf !== null) {
        return assetBuf;
      }
    }
    return null;
  }

  /** 读单个文件字节，不存在/失败返回 null */
  private async readFileAt(path: string): Promise<ArrayBuffer | null> {
    try {
      if (!await fileIo.access(path)) {
        return null;
      }
      const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
      try {
        const stat = await fileIo.stat(file.fd);
        const buf = new ArrayBuffer(stat.size);
        await fileIo.read(file.fd, buf);
        return buf;
      } finally {
        await fileIo.close(file);
      }
    } catch (e) {
      logger.warn(`read file failed: ${path}`);
      return null;
    }
  }

  private async writeDisk(url: string, buf: ArrayBuffer): Promise<void> {
    // 同一 URL 并发写（不同解码宽度）按 path 串行化，防止异步交错写坏文件
    const running = this.diskWrites.get(url);
    if (running !== undefined) {
      await running;
      return;
    }
    const task = this.doWriteDisk(url, buf);
    this.diskWrites.set(url, task);
    try {
      await task;
    } finally {
      this.diskWrites.delete(url);
    }
  }

  private async doWriteDisk(url: string, buf: ArrayBuffer): Promise<void> {
    try {
      await this.ensureDir();
      const path = this.diskPath(url);
      if (await fileIo.access(path)) {
        return;
      }
      const file = await fileIo.open(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        await fileIo.write(file.fd, buf);
      } finally {
        await fileIo.close(file);
      }
      // 写盘后防抖触发限额淘汰
      this.bytesWrittenSinceCheck += buf.byteLength;
      this.maybeEvict(path);
    } catch (e) {
      // 磁盘缓存写失败不影响显示
      logger.warn(`write disk cache failed: ${e}`);
    }
  }

  private removeDisk(url: string): void {
    fileIo.unlink(this.diskPath(url)).catch((e: BusinessError) => {
      logger.warn(`remove disk cache failed: ${e.message}`);
    });
  }

  // ---------- 图片缓存总限额（imgcache + ImageKnife 合计，LRU 淘汰） ----------

  /** 上次淘汰检查时间戳（ms），用于防抖 */
  private lastEvictCheckMs: number = 0;
  /** 距上次检查累计写入字节数 */
  private bytesWrittenSinceCheck: number = 0;
  /** 进行中的磁盘写入（同 URL 串行化） */
  private readonly diskWrites: Map<string, Promise<void>> = new Map();

  /**
   * 图片缓存总上限（字节），0 表示不限制
   */
  private limitBytes(): number {
    const mb = Number(appSettings.image_cache_limit_mb);
    if (!mb || mb <= 0 || isNaN(mb)) {
      return 0;
    }
    return mb * 1024 * 1024;
  }

  /**
   * 写盘后防抖触发限额淘汰（距上次检查 ≥30s 或累计写入 ≥32MB 才真正扫描一次）
   */
  private maybeEvict(justWrittenPath: string): void {
    const now = Date.now();
    if (now - this.lastEvictCheckMs < 30000 && this.bytesWrittenSinceCheck < 32 * 1024 * 1024) {
      return;
    }
    this.lastEvictCheckMs = now;
    this.bytesWrittenSinceCheck = 0;
    this.evictOverLimit(justWrittenPath);
  }

  /**
   * 立即执行一次限额淘汰（设置变更 / 应用启动时调用）
   */
  async enforceLimitNow(): Promise<void> {
    this.lastEvictCheckMs = Date.now();
    this.bytesWrittenSinceCheck = 0;
    await this.evictOverLimit('');
  }

  // ---------- 下载小说资产目录回退（字节随小说持久存放，imgcache 回归纯缓存） ----------

  /** 已注册的小说资产目录（novel_cache/{id}.assets，VM 打开小说时注册） */
  private readonly assetDirs: Set<string> = new Set<string>();

  /** 注册下载小说资产目录：load/fetchBytesCached 磁盘层回退查找，离线显示/导出命中 */
  registerAssetDir(dir: string): void {
    this.assetDirs.add(dir);
  }

  /** 注销资产目录（VM dispose 时调用） */
  unregisterAssetDir(dir: string): void {
    this.assetDirs.delete(dir);
  }

  /** 磁盘字节只读访问（imgcache → 已注册资产目录；不写盘不触发网络），未命中返回 null */
  async readDiskBytes(url: string): Promise<ArrayBuffer | null> {
    return this.readDisk(url);
  }

  /**
   * 扫描 imgcache + ImageKnife 两个目录，总量超出上限时按 mtime（最久未用）优先淘汰到上限的 90%
   * 全程 fileIo 异步 API，不阻塞 UI 线程
   * @param skipPath 跳过不删的文件（刚写入的文件），空串表示不跳过
   */
  private async evictOverLimit(skipPath: string): Promise<void> {
    const limit = this.limitBytes();
    if (limit <= 0) {
      return;
    }
    try {
      const filesDir = _PixState.Context.filesDir;
      const entries: CacheFileEntry[] = [];

      const scanDir = async (dir: string): Promise<void> => {
        try {
          if (!await fileIo.access(dir)) {
            return;
          }
          const names = await fileIo.listFile(dir);
          for (const name of names) {
            const path = `${dir}/${name}`;
            try {
              const stat = await fileIo.stat(path);
              if (stat.isDirectory()) {
                await scanDir(path);
              } else {
                entries.push({ path: path, size: stat.size, mtime: stat.mtime });
              }
            } catch (e) { /* 单文件 stat 失败跳过 */ }
          }
        } catch (e) { /* 目录不可读跳过 */ }
      };
      await scanDir(`${filesDir}/imgcache`);
      await scanDir(`${filesDir}/ImageKnife`);

      let total = 0;
      for (const entry of entries) {
        total += entry.size;
      }
      if (total <= limit) {
        return;
      }
      // 预留 10% 余量，避免每次写盘都触发淘汰
      const target = limit * 0.9;
      entries.sort((a: CacheFileEntry, b: CacheFileEntry) => a.mtime - b.mtime);
      for (const entry of entries) {
        if (total <= target) {
          break;
        }
        if (entry.path === skipPath) {
          continue;
        }
        try {
          await fileIo.unlink(entry.path);
          total -= entry.size;
        } catch (e) { /* 删除失败继续下一个 */ }
      }
      logger.info(`evictOverLimit: 淘汰完成，剩余约 ${(total / 1024 / 1024).toFixed(1)}MB / 上限 ${(limit / 1024 / 1024).toFixed(0)}MB`);
    } catch (e) {
      logger.warn(`evictOverLimit failed: ${e}`);
    }
  }
}

/**
 * cyrb53 哈希（53-bit），用于磁盘缓存文件名
 */
function hashUrl(url: string): string {
  let h1 = 0xdeadbeef;
  let h2 = 0x41c6ce57;
  for (let i = 0; i < url.length; i++) {
    const ch = url.charCodeAt(i);
    h1 = Math.imul(h1 ^ ch, 2654435761);
    h2 = Math.imul(h2 ^ ch, 1597334677);
  }
  h1 = Math.imul(h1 ^ (h1 >>> 16), 2246822507) ^ Math.imul(h2 ^ (h2 >>> 13), 3266489909);
  h2 = Math.imul(h2 ^ (h2 >>> 16), 2246822507) ^ Math.imul(h1 ^ (h1 >>> 13), 3266489909);
  return (4294967296 * (2097151 & h2) + (h1 >>> 0)).toString(16);
}

/** 小说资产目录内文件名（novel_cache/{id}.assets/a_{hash}.img，与 ImageCache 回退查找共用） */
export function assetFileName(url: string): string {
  return `a_${hashUrl(url)}.img`;
}

export const imageCache = new ImageCacheService();
