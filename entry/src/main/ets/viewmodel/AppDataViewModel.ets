import { Context } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { request } from '@kit.BasicServicesKit';
import { createLogger } from '../common/utils/Logger';
import { _PixState } from '../entryability/AppState';
import { SearchHistoryTable } from '../common/utils/database/impl/SearchHistoryDao';
import { IllustHistoryTable } from '../common/utils/database/impl/IllustHistoryDao';
import { NovelHistoryTable } from '../common/utils/database/impl/NovelHistoryDao';
import { NovelBookmarkTable } from '../common/utils/database/impl/NovelBookmarkDao';
import { DownloadRecordTable, getDownloadRecordTable } from '../common/utils/database/impl/DownloadRecordTable';
import { toastUtil } from '../common/utils/ToastUtils';
import { AppSettings, appSettings } from '../common/entity/SettingsModel';
import IllustHistoryInfo from '../common/entity/IllustHistoryInfo';
import SearchHistoryInfo from '../common/entity/SearchHistoryInfo';
import DownloadRecordInfo from '../common/entity/DownloadRecordInfo';
import NovelHistoryInfo from '../common/entity/NovelHistoryInfo';
import NovelBookmarkInfo from '../common/entity/NovelBookmarkInfo';
import { util } from '@kit.ArkTS';

const logger = createLogger('AppDataViewModel');

/** 定义导入数据结构 */
interface ImportDataStructure {
  illustHistory?: Array<IllustHistoryInfo>;
  searchHistory?: Array<SearchHistoryInfo>;
  downloadRecords?: Array<DownloadRecordInfo>;
  novelHistory?: Array<NovelHistoryInfo>;
  novelBookmarks?: Array<NovelBookmarkInfo>;
  settings?: AppSettings;
}

@ObservedV2
export class AppDataViewModel {
  private ctxCache: Context | null = null;
  private searchHistoryDB: SearchHistoryTable | null = null;
  private illustHistoryDB: IllustHistoryTable | null = null;
  private novelHistoryDB: NovelHistoryTable | null = null;
  private novelBookmarkDB: NovelBookmarkTable | null = null;
  private downloadRecordDB: DownloadRecordTable | null = null;

  /** 上下文懒获取：避免模块导入期 _PixState.Context 尚未注入导致建库失败 */
  private getCtx(): Context {
    if (!this.ctxCache) {
      this.ctxCache = _PixState.Context;
    }
    return this.ctxCache;
  }

  private getSearchHistoryDB(): SearchHistoryTable {
    if (!this.searchHistoryDB) this.searchHistoryDB = new SearchHistoryTable(this.getCtx());
    return this.searchHistoryDB;
  }

  private getIllustHistoryDB(): IllustHistoryTable {
    if (!this.illustHistoryDB) this.illustHistoryDB = new IllustHistoryTable(this.getCtx());
    return this.illustHistoryDB;
  }

  private getNovelHistoryDB(): NovelHistoryTable {
    if (!this.novelHistoryDB) this.novelHistoryDB = new NovelHistoryTable(this.getCtx());
    return this.novelHistoryDB;
  }

  private getNovelBookmarkDB(): NovelBookmarkTable {
    if (!this.novelBookmarkDB) this.novelBookmarkDB = new NovelBookmarkTable(this.getCtx());
    return this.novelBookmarkDB;
  }

  private getDownloadRecordDB(): DownloadRecordTable {
    if (!this.downloadRecordDB) this.downloadRecordDB = getDownloadRecordTable(this.getCtx());
    return this.downloadRecordDB;
  }

  @Trace imageCacheSize: string = '计算中...';
  @Trace pictureCacheSize: string = '计算中...';
  @Trace novelCacheSize: string = '计算中...';

  private getDateStr(): string {
    const d = new Date();
    return `${d.getFullYear()}${(d.getMonth() + 1).toString().padStart(2, '0')}${d.getDate().toString().padStart(2, '0')}`;
  }

  /** 格式化文件大小 */
  private formatSize(totalSize: number): string {
    if (totalSize < 1024) return `${totalSize} B`;
    else if (totalSize < 1024 * 1024) return `${(totalSize / 1024).toFixed(1)} KB`;
    else return `${(totalSize / 1024 / 1024).toFixed(1)} MB`;
  }

  /** 读取文件并解析为严格的 ImportDataStructure */
  private async readJsonFile(uri: string): Promise<ImportDataStructure | null> {
    try {
      const file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      const stat = fs.statSync(file.fd);
      const buffer = new ArrayBuffer(stat.size);
      fs.readSync(file.fd, buffer);
      fs.closeSync(file);
      const textDecoder = util.TextDecoder.create('utf-8');
      const jsonStr = textDecoder.decodeToString(new Uint8Array(buffer));
      logger.info(`[Import] Read JSON start: ${jsonStr.substring(0, 200)}`);
      const parsedObj = JSON.parse(jsonStr) as ImportDataStructure;
      if (parsedObj instanceof Object) {
        logger.info(`[Import] Parsed keys: ${Object.keys(parsedObj).join(',')}`);
        return parsedObj as ImportDataStructure;
      }
      logger.error('[Import] Parsed object is not an Object');
      return null;
    } catch (e) {
      logger.error('ReadJsonFile failed', e);
      return null;
    }
  }

  /** 保存数据到文件 */
  private async saveFile<T>(data: T, defaultFileName: string) {
    let file: fs.File | null = null;
    try {
      const documentSaveOptions = new picker.DocumentSaveOptions();
      documentSaveOptions.newFileNames = [defaultFileName];
      const documentViewPicker = new picker.DocumentViewPicker(this.getCtx());
      const uris: Array<string> = await documentViewPicker.save(documentSaveOptions);
      if (uris && uris.length > 0) {
        // 使用TRUNC，覆盖写入时清空文件旧内容，防止旧数据尾巴拼接！
        file = fs.openSync(uris[0], fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);

        let datas = JSON.stringify(data as Object, null, 2);
        datas = AppDataViewModel.cleanAndFixJson(datas);

        const textEncoder = new util.TextEncoder();
        const uint8Array = textEncoder.encodeInto(datas);
        const safeBuffer = uint8Array.buffer.slice(0, uint8Array.byteLength);
        fs.writeSync(file.fd, safeBuffer);
        fs.fsyncSync(file.fd);
        toastUtil.showToast({ message: '导出成功' });
      }
    } catch (e) {
      logger.error('SaveFile cancelled or failed', e);
    } finally {
      if (file) {
        try {
          fs.closeSync(file);
        } catch (e) {
          logger.warn(`close exported file failed: ${JSON.stringify(e)}`);
        }
      }
    }
  }

  private async pickAndReadFile(): Promise<ImportDataStructure | null> {
    try {
      const documentSelectOptions = new picker.DocumentSelectOptions();
      documentSelectOptions.maxSelectNumber = 1;
      documentSelectOptions.fileSuffixFilters = ['.json'];
      const documentViewPicker = new picker.DocumentViewPicker(this.getCtx());
      const uris: Array<string> = await documentViewPicker.select(documentSelectOptions);
      if (uris && uris.length > 0) {
        return await this.readJsonFile(uris[0]);
      }
    } catch (e) {
      logger.error('PickFile cancelled or failed', e);
      toastUtil.showToast({ message: '导入取消或文件读取失败' });
    }
    return null;
  }

  // 浏览历史（插画 + 小说，附带小说书签）
  async exportIllustHistory() {
    const illust = await this.getIllustHistoryDB().queryAllByAccessTimeDesc();
    const novel = await this.getNovelHistoryDB().queryAll();
    const bookmarks = await this.getNovelBookmarkDB().queryAll();
    await this.saveFile({
      illustHistory: illust,
      novelHistory: novel,
      novelBookmarks: bookmarks
    } as Partial<ImportDataStructure>, `PixArk_浏览历史_${this.getDateStr()}.json`);
  }

  async importIllustHistory() {
    const data = await this.pickAndReadFile();
    if (!data) return;

    let hasAnySection = false;
    const parts: string[] = [];

    // 插画浏览记录
    if (data.illustHistory && Array.isArray(data.illustHistory)) {
      hasAnySection = true;
      let updateCount = 0;
      let insertCount = 0;
      const list = data.illustHistory;
      // 整段导入包事务：中途失败回滚，避免半成品数据
      await this.getIllustHistoryDB().runInTransaction(async () => {
        for (const item of list) {
          // 它内部会根据 pid 查询，存在则更新，不存在则新增
          const existingItems = await this.getIllustHistoryDB().queryByPid(item.pid);
          if (existingItems.length > 0) {
            updateCount++;
          } else {
            insertCount++;
          }
          item.id = existingItems.length > 0 ? existingItems[0].id : null;
          await this.getIllustHistoryDB().save(item);
        }
      });
      parts.push(`插画记录 新增${insertCount} 更新${updateCount}`);
    }

    // 小说浏览记录
    if (data.novelHistory && Array.isArray(data.novelHistory)) {
      hasAnySection = true;
      let updateCount = 0;
      let insertCount = 0;
      const list = data.novelHistory;
      await this.getNovelHistoryDB().runInTransaction(async () => {
        for (const item of list) {
          // novel_id 唯一：本地已有则覆盖更新（保留导入的进度/位置），否则新增
          const existingItems = await this.getNovelHistoryDB().query(
            this.getNovelHistoryDB().getPredicates().equalTo('novel_id', item.novelId)
          );
          if (existingItems.length > 0) {
            item.id = existingItems[0].id;
            await this.getNovelHistoryDB().update(item);
            updateCount++;
          } else {
            item.id = null;
            await this.getNovelHistoryDB().insert(item);
            insertCount++;
          }
        }
      });
      parts.push(`小说记录 新增${insertCount} 更新${updateCount}`);
    }

    // 小说书签
    if (data.novelBookmarks && Array.isArray(data.novelBookmarks)) {
      hasAnySection = true;
      let insertCount = 0;
      let skipCount = 0;
      const list = data.novelBookmarks;
      await this.getNovelBookmarkDB().runInTransaction(async () => {
        for (const item of list) {
          // 同一小说同位置（domPos）的书签视为重复，跳过
          const existing = await this.getNovelBookmarkDB().queryByNovel(item.novelId);
          const dup = existing.some((b: NovelBookmarkInfo): boolean => b.domPos === item.domPos);
          if (dup) {
            skipCount++;
            continue;
          }
          item.id = null;
          await this.getNovelBookmarkDB().addBookmark(item);
          insertCount++;
        }
      });
      parts.push(`书签 新增${insertCount} 跳过${skipCount}`);
    }

    if (hasAnySection) {
      toastUtil.showToast({ message: `导入完成：${parts.join('，')}` });
    } else {
      toastUtil.showToast({ message: '文件格式不正确' });
    }
  }

  // 搜索记录
  async exportSearchHistory() {
    const data = await this.getSearchHistoryDB().queryAll();
    await this.saveFile({ searchHistory: data } as Partial<ImportDataStructure>, `PixArk_搜索记录_${this.getDateStr()}.json`);
  }

  async importSearchHistory() {
    const data = await this.pickAndReadFile();
    if (data?.searchHistory && Array.isArray(data.searchHistory)) {
      let insertCount = 0;
      let updateCount = 0;
      const list = data.searchHistory;

      await this.getSearchHistoryDB().runInTransaction(async () => {
        for (const item of list) {
          // 查询本地是否已有该关键词
          const existing = await this.getSearchHistoryDB().query(
            this.getSearchHistoryDB().getPredicates().equalTo('keyword', item.keyword)
          );
          if (existing.length > 0) {
            // 已存在：如果导入的访问时间更新，则更新本地记录的时间
            const localItem = existing[0];
            if (item.accessTime > localItem.accessTime) {
              localItem.accessTime = item.accessTime;
              await this.getSearchHistoryDB().update(localItem);
              updateCount++;
            }
          } else {
            // 不存在：直接插入，保留原始时间
            item.id = null;
            await this.getSearchHistoryDB().insert(item);
            insertCount++;
          }
        }
      });

      toastUtil.showToast({ message: `导入完成：新增 ${insertCount} 条，更新${updateCount} 条` });
    } else {
      toastUtil.showToast({ message: '文件格式不正确' });
    }
  }

  // 下载记录
  async exportDownloadRecords() {
    const data = await this.getDownloadRecordDB().queryAllDesc();
    await this.saveFile({ downloadRecords: data } as Partial<ImportDataStructure>, `PixArk_下载记录_${this.getDateStr()}.json`);
  }

  async importDownloadRecords() {
    const data = await this.pickAndReadFile();
    if (data?.downloadRecords && Array.isArray(data.downloadRecords)) {
      let insertCount = 0;
      let skipCount = 0;
      const list = data.downloadRecords;

      await this.getDownloadRecordDB().runInTransaction(async () => {
        for (const item of list) {
          // 兼容旧导出文件缺少 page 字段的情况，统一按 0 处理
          item.page = item.page ?? 0;
          // novel_id 与 illust_id 命名空间独立（数值可能撞号），必须按 work_type 区分判重：
          // - novel 记录：按 illust_id 列（存 novel_id）+ work_type='novel' 判断
          // - illust 记录：按 作品ID+分P 判断
          let existing: DownloadRecordInfo | null = null;
          if (item.work_type === 'novel') {
            const records = await this.getDownloadRecordDB().queryByIllustId(item.illust_id);
            existing = records.find((r: DownloadRecordInfo): boolean =>
              r.work_type === 'novel' || (r.task_id ?? '').startsWith('novel-')) ?? null;
          } else {
            existing = await this.getDownloadRecordDB().queryByIllustAndPage(item.illust_id, item.page);
          }

          if (existing) {
            skipCount++;
            continue; // 跳过重复项
          }
          // 不存在则新增：导入的是下载历史，置为已完成（绿色对勾）；文件不在本机沙箱，不显示保存按钮
          item.id = null;
          if (item.work_type === 'novel') {
            // 小说记录保留 novel- 前缀 task_id（下载管理跳转/离线阅读/导出 TXT 依赖前缀识别）
            item.task_id = `novel-${item.illust_id}`;
          } else {
            item.task_id = `imported_${Date.now()}_${Math.random()}`;
          }
          item.status = request.agent.State.COMPLETED;
          item.progress = 0;
          item.filePath = '';
          await this.getDownloadRecordDB().insert(item);
          insertCount++;
        }
      });
      toastUtil.showToast({ message: `导入完成：新增 ${insertCount} 条，跳过${skipCount} 条重复` });
    } else {
      toastUtil.showToast({ message: '文件格式不正确' });
    }
  }

  // 偏好设置
  async exportSettings() {
    await this.saveFile({ settings: appSettings } as Partial<ImportDataStructure>, `PixArk_偏好设置_${this.getDateStr()}.json`);
  }

  async importSettings() {
    const data = await this.pickAndReadFile();
    if (data?.settings && typeof data.settings === 'object') {
      // 导出的 settings 就是 AppSettings 的 JSON 形态；经 JSON 往返转为普通 Record 后逐字段应用并持久化
      const json: Record<string, Object> = JSON.parse(JSON.stringify(data.settings)) as Record<string, Object>;
      appSettings.applyImported(json);
      toastUtil.showToast({ message: '偏好设置导入成功' });
    } else {
      toastUtil.showToast({ message: '文件格式不正确' });
    }
  }

  // 缓存管理
  /**
   * 计算缓存大小
   * @param dir 不传则计算全部，传 'ImageKnife'、'Pixiv/Pictures' 或 'novel_cache' 计算指定目录
   */
  async calculateCacheSize(dir?: string) {
    if (!dir) {
      // 并发计算
      await Promise.all([
        this.calculateCacheSize('ImageKnife'),
        this.calculateCacheSize('Pixiv/Pictures'),
        this.calculateCacheSize('novel_cache')
      ]);
      return;
    }

    try {
      let totalSize = 0;
      // "图片缓存" = ImageKnife 磁盘缓存 + pximg 直连缓存(imgcache，无上限增长，通常是最大头)
      const targetDirs: string[] = dir === 'ImageKnife'
        ? [`${this.getCtx().filesDir}/ImageKnife`, `${this.getCtx().filesDir}/imgcache`]
        : [`${this.getCtx().filesDir}/${dir}`];

      const calculateDirSize = (currentDir: string) => {
        try {
          // 目录不存在则跳过
          if (!fs.accessSync(currentDir)) return;
          const files = fs.listFileSync(currentDir);
          for (const file of files) {
            const path = `${currentDir}/${file}`;
            const stat = fs.statSync(path);
            if (stat.isDirectory()) {
              calculateDirSize(path);
            } else {
              totalSize += stat.size;
            }
          }
        } catch (e) { /* 忽略无权限目录 */ }
      };

      for (const targetDir of targetDirs) {
        calculateDirSize(targetDir);
      }
      const sizeStr = this.formatSize(totalSize);

      if (dir === 'ImageKnife') {
        this.imageCacheSize = sizeStr;
      } else if (dir === 'Pixiv/Pictures') {
        this.pictureCacheSize = sizeStr;
      } else if (dir === 'novel_cache') {
        this.novelCacheSize = sizeStr;
      }
    } catch (e) {
      if (dir === 'ImageKnife') {
        this.imageCacheSize = '未知';
      } else if (dir === 'Pixiv/Pictures') {
        this.pictureCacheSize = '未知';
      } else if (dir === 'novel_cache') {
        this.novelCacheSize = '未知';
      }
    }
  }

  /**
   * 清理缓存
   * @param dir 不传则清理全部，传 'ImageKnife' 或 'Pixiv/Pictures' 清理指定目录
   */
  async clearCache(dir?: string) {
    if (!dir) {
      await Promise.all([
        this.clearCache('ImageKnife'),
        this.clearCache('Pixiv/Pictures')
      ]);
      return;
    }

    try {
      // "图片缓存" = ImageKnife 磁盘缓存 + pximg 直连缓存(imgcache)
      const cacheDirs: string[] = dir === 'ImageKnife'
        ? [`${this.getCtx().filesDir}/ImageKnife`, `${this.getCtx().filesDir}/imgcache`]
        : [`${this.getCtx().filesDir}/${dir}`];
      let existed = false;

      for (const cacheDir of cacheDirs) {
        if (!fs.accessSync(cacheDir)) {
          continue;
        }
        existed = true;

        const files = fs.listFileSync(cacheDir);
        for (const file of files) {
          const filePath = `${cacheDir}/${file}`;
          try {
            const stat = fs.statSync(filePath);
            // ImageKnife 等库可能会有子目录，如果是目录需递归删除，否则直接删文件
            if (stat.isDirectory()) {
              // 简易递归删除子目录内容
              const subFiles = fs.listFileSync(filePath);
              for (const subFile of subFiles) {
                fs.unlinkSync(`${filePath}/${subFile}`);
              }
            }
            fs.unlinkSync(filePath);
          } catch (e) {
            logger.warn(`清理子文件失败: ${filePath}`, e);
          }
        }
      }

      if (existed) {
        toastUtil.showToast({ message: '缓存已清理' });
      } else {
        toastUtil.showToast({ message: '目录不存在，无需清理' });
      }
      await this.calculateCacheSize(dir);
    } catch (e) {
      toastUtil.showToast({ message: '清理失败' });
    }
  }

  /**
   * 清理小说缓存（novel_cache 下的正文/详情缓存文件）。
   * 已通过「下载管理」下载的小说（work_type='novel' 的下载记录）其缓存文件会被保留，
   * 其余浏览产生的缓存全部删除。
   */
  async clearNovelCache(): Promise<void> {
    const dir = `${this.getCtx().filesDir}/novel_cache`;
    try {
      if (!fs.accessSync(dir)) {
        toastUtil.showToast({ message: '目录不存在，无需清理' });
        return;
      }

      // 已下载小说 ID 集合（下载记录中 work_type='novel' 或 task_id 带 novel- 前缀，兼容旧数据）
      const records = await this.getDownloadRecordDB().queryAllDesc();
      const downloadedIds = new Set<number>();
      records.forEach((r: DownloadRecordInfo) => {
        if (r.work_type === 'novel' || (r.task_id ?? '').startsWith('novel-')) {
          downloadedIds.add(r.illust_id);
        }
      });

      let clearedCount = 0;
      let keptCount = 0;
      const files = fs.listFileSync(dir);
      for (const file of files) {
        // 资产目录 {novelId}.assets（下载时插图/表情/封面字节）：未下载的整目录删除
        const dirMatch = /^(\d+)\.assets$/.exec(file);
        if (dirMatch) {
          if (downloadedIds.has(Number(dirMatch[1]))) {
            keptCount++;
          } else {
            try {
              fs.rmdirSync(`${dir}/${file}`);
              clearedCount++;
            } catch (e) {
              logger.warn(`清理小说资产目录失败: ${file}`, e);
            }
          }
          continue;
        }
        // 文件名形如 {novelId}.txt / {novelId}.json / {novelId}.maps.json
        const match = /^(\d+)\.(txt|json|maps\.json)$/.exec(file);
        if (match && downloadedIds.has(Number(match[1]))) {
          keptCount++;
          continue;
        }
        try {
          fs.unlinkSync(`${dir}/${file}`);
          clearedCount++;
        } catch (e) {
          logger.warn(`清理小说缓存失败: ${file}`, e);
        }
      }

      if (clearedCount > 0) {
        toastUtil.showToast({
          message: keptCount > 0 ? `已清理 ${clearedCount} 个文件，保留 ${keptCount} 个已下载小说`
            : `已清理 ${clearedCount} 个文件`
        });
      } else {
        toastUtil.showToast({ message: '没有可清理的小说缓存' });
      }
      await this.calculateCacheSize('novel_cache');
    } catch (e) {
      logger.error('clearNovelCache failed', e);
      toastUtil.showToast({ message: '清理失败' });
    }
  }

  // 清理和修复JSON字符串的方法
  private static cleanAndFixJson(jsonStr: string): string {
    // 去除响应式属性
    let cleanedStr = jsonStr
      .replace(/"__ob_/g, '"')  // 移除 "__ob_" 前缀
      .replace(/"___watch__obj_":\{[^}]*\},?/g, ''); // 移除 "___watch__obj_{...}" 键值对
    // 修复多余的逗号
    cleanedStr = cleanedStr.replace(/,(\s*[}\]])/g, '$1');

    return cleanedStr;
  }

}

export const appDataVM = new AppDataViewModel();
