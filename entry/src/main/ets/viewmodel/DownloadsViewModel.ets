import { request } from "@kit.BasicServicesKit";
import { common } from '@kit.AbilityKit';
import { fileUri, fileIo as fs, picker } from "@kit.CoreFileKit";
import { util } from "@kit.ArkTS";
import { getDownloadRecordTable, DownloadRecordTable } from "../common/utils/database/impl/DownloadRecordTable";
import DownloadRecordInfo from "../common/entity/DownloadRecordInfo";
import { PixivIllust, PixivNovel, PixivTag } from "../services/PixivTypes";
import { createLogger } from "../common/utils/Logger";
import { photoAccessHelper } from "@kit.MediaLibraryKit";
import { toastUtil } from "../common/utils/ToastUtils";
import { appSettings, AppMode } from "../common/entity/SettingsModel";
import { ImageUtils } from "../common/utils/ImageUtils";
import { DEFAULT_IMAGE_HOST } from "../services/direct/NetworkModeState";
import { pixiv } from "../services/PixivService";
import { ugoiraCache } from "../services/direct/UgoiraCache";
import { encodeAnimatedGif } from "../common/utils/GifEncoder";
import { _PixState, PixState } from "../entryability/AppState";
import { downloadNotifier } from "../common/utils/DownloadNotifier";
import { NovelDetailViewModel } from "./NovelDetailViewModel";
import { EpubBook, EpubFragments, buildEpubBytes } from "../services/EpubWriter";
import { PdfBlock, PdfBookData, buildNovelPdfBytes } from "../services/PdfWriter";

const logger = createLogger('DownloadsViewModel')

/** 直连下载任务 ID 前缀（区分 request.agent 系统任务与应用内托管任务） */
const DIRECT_TASK_PREFIX = 'direct-';
/** 小说缓存记录任务 ID 前缀（novel_id 与 illust_id 命名空间独立，以前缀区分防撞号） */
const NOVEL_TASK_PREFIX = 'novel-';
/** 直连下载分段大小：1MB（单连接限速实测可低至 ~10KB/s，小块降低 90s 传输上限内的超时重试尾部） */
const DIRECT_CHUNK_SIZE = 1024 * 1024;
/** 直连下载分段并发数：限速按连接计，10 连接聚合实测数百 KB/s（停滞靠 30s 看门狗换线） */
const DIRECT_CHUNK_CONCURRENCY = 10;

/** 系列章节排序装饰（create_date + 原下标稳定排序） */
class SeriesChapterSortItem {
  record: DownloadRecordInfo;
  dateMs: number = 0;
  idx: number = 0;

  constructor(record: DownloadRecordInfo, dateMs: number, idx: number) {
    this.record = record;
    this.dateMs = dateMs;
    this.idx = idx;
  }
}

/** addIllustBatchTask 结果：added 新增任务数，skipped 查重跳过的页数 */
export class IllustBatchResult {
  added: number = 0;
  skipped: number = 0;
}

@ObservedV2
export class DownloadsViewModel {

  @Trace selectedIds: Set<string> = new Set()

  @Trace tasks: DownloadRecordInfo[] = []

  @Trace isEditMode: boolean = false
  @Trace currentPage: number = 0

  private downloadDir = ""
  private context: common.Context | null = null
  // 已完成任务去重
  private completedHandled: Set<string> = new Set()
  // 应用内直连下载：进行中/已取消任务集合（fetchBytes 不支持中断，取消靠标记丢弃结果）
  private directRunning: Set<string> = new Set()
  private directCancelled: Set<string> = new Set()
  // 相册保存串行队列：多个任务相继完成时保存弹窗依次弹出，不互相叠加
  private saveChain: Promise<void> = Promise.resolve()
  // 动图（ugoira）转 GIF 导出进行中标记（合成占 CPU，同一时间只允许一个）
  private ugoiraGifRunning: boolean = false

  /** 初始化下载目录 */
  async initDownLoad(context: common.Context) {
    this.context = context
    try {
      this.downloadDir = `${context.filesDir}/Pixiv/Pictures`;
      if (!fs.accessSync(this.downloadDir)) fs.mkdirSync(this.downloadDir);
    } catch (e) {
      logger.error("initDownLoad Error:", e)
    }
  }

  /**
   * V2 计算属性：直接依赖 tasks（增删）、currentPage（切页）以及每条记录的 @Trace status（状态流转），
   * 任何一处变化都会自动重算并驱动 UI 刷新，无需 @Monitor 或手动刷新。
   */
  @Computed
  get displayList(): DownloadRecordInfo[] {
    const statusList: (number[] | null)[] = [
      null, // 0: 所有
      [request.agent.State.RUNNING, request.agent.State.RETRYING], // 1: 下载中
      [request.agent.State.COMPLETED], // 2: 已完成
      [request.agent.State.STOPPED, request.agent.State.FAILED] // 3: 失败
    ];
    // 模式过滤：FANBOX 模式只显示 FANBOX 图片下载记录（FANBOX 仅图片可触发下载）；
    // 小说模式显示小说记录+小说封面图记录+小说模式下下载的插画（带「插画」标记），
    // 插画模式只显示插画/图片记录（novel_mode/fanbox_mode 为 @Trace，切换模式自动刷新）
    const modeFiltered = appSettings.app_mode === AppMode.FANBOX
      ? this.tasks.filter(d => this.isFanboxRecord(d))
      : appSettings.app_mode === AppMode.NOVEL
        ? this.tasks.filter(d => this.isNovelSideRecord(d))
        : this.tasks.filter(d => !this.isNovelRecord(d) && !this.isNovelCoverRecord(d) && !this.isFanboxRecord(d));
    const targetStatus = statusList[this.currentPage] ?? null;
    return targetStatus
      ? modeFiltered.filter(d => targetStatus.includes(d.status))
      : modeFiltered;
  }

  /** 当前模式下可见的任务（批量操作范围与列表一致） */
  private get modeVisibleTasks(): DownloadRecordInfo[] {
    return appSettings.app_mode === AppMode.FANBOX
      ? this.tasks.filter(d => this.isFanboxRecord(d))
      : appSettings.app_mode === AppMode.NOVEL
        ? this.tasks.filter(d => this.isNovelSideRecord(d))
        : this.tasks.filter(d => !this.isNovelRecord(d) && !this.isNovelCoverRecord(d) && !this.isFanboxRecord(d));
  }

  /** 切换编辑模式 */
  toggleEditMode() {
    this.isEditMode = !this.isEditMode;
    this.selectedIds.clear();
  }

  /** 切换选中状态 */
  toggleSelect(task_id: string) {
    if (this.selectedIds.has(task_id)) {
      this.selectedIds.delete(task_id);
    } else {
      this.selectedIds.add(task_id);
    }
  }

  /** 切换缩略图显示 */
  toggleThumbnail() {
    appSettings.show_thumbnail = !appSettings.show_thumbnail;
  }

  /** 是否为应用内直连下载任务（非 request.agent 系统任务） */
  private isDirectTaskId(task_id: string): boolean {
    return task_id.startsWith(DIRECT_TASK_PREFIX);
  }

  /** 是否为小说缓存记录（正文来自 novel_cache，删除记录不动缓存文件） */
  isNovelTaskId(task_id: string): boolean {
    return task_id.startsWith(NOVEL_TASK_PREFIX);
  }

  /** 是否为小说类型记录（旧数据 work_type 为空按 illust 处理） */
  isNovelRecord(record: DownloadRecordInfo): boolean {
    return record.work_type === 'novel' || this.isNovelTaskId(record.task_id);
  }

  /** 是否为小说封面图记录（illust_id 列存 novel_id，点击跳小说详情而非插画详情） */
  isNovelCoverRecord(record: DownloadRecordInfo): boolean {
    return record.work_type === 'novel_cover';
  }

  /** 小说侧列表可见：小说/封面记录，以及小说模式下下载的插画（source_mode 标记） */
  isNovelSideRecord(record: DownloadRecordInfo): boolean {
    return this.isNovelRecord(record) || this.isNovelCoverRecord(record) || record.source_mode === 'novel';
  }

  /** 是否为 FANBOX 下载记录（图片/附件，仅 FANBOX 模式列表可见） */
  isFanboxRecord(record: DownloadRecordInfo): boolean {
    return record.work_type === 'fanbox' || record.work_type === 'fanbox_file';
  }

  /** 是否为 FANBOX 附件文件下载记录（投稿正文 file 块，mp4/zip 等；完成后按媒体类型分流保存） */
  isFanboxFileRecord(record: DownloadRecordInfo): boolean {
    return record.work_type === 'fanbox_file';
  }

  /** 是否为 FANBOX 封面图下载记录（投稿封面，URL 含 /cover/ 段区分正文图） */
  isFanboxCoverRecord(record: DownloadRecordInfo): boolean {
    return record.work_type === 'fanbox' && record.url.indexOf('/cover/') >= 0;
  }

  /** 是否为 FANBOX 创作者资料图下载记录（个人资料页展示图，URL 含 /images/creator/ 段） */
  isFanboxProfileImageRecord(record: DownloadRecordInfo): boolean {
    return record.work_type === 'fanbox' && record.url.indexOf('/images/creator/') >= 0;
  }

  /**
   * 老系统下载任务转直连（遗留记录迁移的必经转换）：
   * 系统下载器走系统服务网络栈，应用进程外的流量不受应用内网络方案控制，已全面弃用；
   * 换 direct- 前缀 task_id 落库使转换持久化（重启后 fetchSysTask 按 direct- 分支自动补跑），
   * 并尽力清理系统侧旧任务，避免残留幽灵任务被反复发现。
   */
  private async adoptSysTaskToDirect(record: DownloadRecordInfo): Promise<void> {
    const oldId = record.task_id;
    try {
      await request.agent.remove(oldId);
    } catch (e) {
      logger.warn(`adopt: sys task remove failed: ${oldId}`);
    }
    const newId = `${DIRECT_TASK_PREFIX}${Date.now()}-${Math.floor(Math.random() * 100000)}`;
    record.task_id = newId;
    if (this.context) {
      await getDownloadRecordTable(this.context).update(record);
    }
    logger.info(`adopted sys task ${oldId} -> direct task ${newId}`);
  }

  /** 直连下载通知所需的 UIAbilityContext（授权弹窗要求，能力未就绪时返回 null 静默跳过） */
  private notifierContext(): common.UIAbilityContext | null {
    return _PixState.Context ?? null;
  }

  /** 发布直连下载进度通知（内部去重/节流/静默失败，不阻塞下载主流程） */
  private notifyDirectProgress(record: DownloadRecordInfo, progress: number, receivedBytes: number, totalBytes: number) {
    const ctx = this.notifierContext();
    if (!ctx || !record.filePath) return;
    const fileName = record.filePath.split('/').pop() ?? record.filePath;
    downloadNotifier.notifyProgress(ctx, record.task_id, fileName, receivedBytes, totalBytes, progress);
  }

  /** 直连下载收尾通知（完成/失败） */
  private notifyDirectFinished(record: DownloadRecordInfo, success: boolean) {
    const ctx = this.notifierContext();
    if (!ctx || !record.filePath) return;
    const fileName = record.filePath.split('/').pop() ?? record.filePath;
    downloadNotifier.notifyFinished(ctx, record.task_id, fileName, success);
  }

  /** 判断是否选中 */
  isSelected(task_id: string): boolean {
    return this.selectedIds.has(task_id); // O(1) 复杂度
  }

  /** 全选当前页面 */
  selectAllVisible() {
    this.selectedIds.clear();
    this.displayList.forEach(task => this.selectedIds.add(task.task_id));
  }

  /** 取消全选 */
  deselectAll() {
    this.selectedIds.clear();
  }

  /** 获取选中数量 */
  getSelectedCount(): number {
    return this.selectedIds.size;
  }

  editDelete() {
    // 筛选出当前选中的任务对象数组
    const selectedTasks = this.tasks.filter(t => this.selectedIds.has(t.task_id));
    const count = selectedTasks.length;
    // 根据数量动态生成提示文案
    let message = '';
    if (count === 1) {
      // 只选了一个：显示具体作品名
      const title = selectedTasks[0].title || '未知作品';
      message = `确定要删除「${title}」吗？此操作不可恢复。`;
    } else if (count > 1) {
      // 选了多个：显示数量
      message = `确定要删除选中的 ${count} 个任务吗？此操作不可恢复。`;
    }

    // 召唤弹窗
    if (message) {
      toastUtil.showAlertDialog({
        title: '确认删除',
        message: message,
        alignment: DialogAlignment.Center,
        primaryButton: {
          value: '删除',
          fontColor: Color.Red,
          action: async () => {
            await this.batchRemoveSelectedTasks();
          }
        },
        secondaryButton: {
          value: '取消',
          action: () => {}
        }
      })
    }
  }

  /** 多选后批量删除 */
  async batchRemoveSelectedTasks() {
    if (this.selectedIds.size === 0) return;
    // 获取待删除 ID
    const idsToDelete = Array.from(this.selectedIds);
    // 调用底层删除
    await this.batchDeleteTasksByIds(idsToDelete);
    // 清空勾选、退出编辑模式
    this.toggleEditMode();
  }

  async getFileUri(filePath: string | undefined): Promise<string> {
    return filePath ? fileUri.getUriFromPath(filePath) : '';
  }

  /** 任务完成的统一入口：完成回调统一走到这里，completedHandled 防止重复保存 */
  private async onTaskCompleted(record: DownloadRecordInfo) {
    record.status = request.agent.State.COMPLETED;
    record.progress = 100;
    if (this.completedHandled.has(record.task_id)) return;
    this.completedHandled.add(record.task_id);
    await this.persistStatus(record.task_id, request.agent.State.COMPLETED);
    // FANBOX 自动导出开关（设置页「FANBOX 下载自动导出」）：关闭后所有 FANBOX
    // 下载完成不弹导出弹窗，文件留沙箱由下载列表「保存」按钮手动导出
    if (this.isFanboxRecord(record) && !appSettings.fanbox_auto_export) {
      logger.info(`fanbox auto export disabled, skip save chain: ${record.task_id}`);
      this.TryRunNextTask();
      return;
    }
    // 相册保存弹窗会阻塞等待用户操作：转后台串行执行，
    // 避免占住下载并发额度、卡住排队任务的补位调度（保存取消/失败不影响记录状态，文件留在沙箱可手动保存）
    this.saveChain = this.saveChain.then((): Promise<void> => this.saveImageToGallery(record))
      .catch((e: Error): void => logger.warn(`auto save to gallery failed: ${record.task_id}`, e));
    this.TryRunNextTask();
  }

  private async persistStatus(task_id: string, status: number) {
    if (!this.context) return;
    try {
      await getDownloadRecordTable(this.context).updateStatus(task_id, status);
    } catch (e) {
      logger.warn(`persistStatus failed, tid: ${task_id}`, e);
    }
  }

  /** 进度落库节流时间戳（task_id -> 上次写库时间） */
  private progressPersistAt: Map<string, number> = new Map<string, number>();

  /** 进度落库（同任务 2s 内最多写一次，避免高频写盘） */
  private persistProgressThrottled(record: DownloadRecordInfo): void {
    const last = this.progressPersistAt.get(record.task_id) ?? 0;
    const now = Date.now();
    if (now - last < 2000) return;
    this.progressPersistAt.set(record.task_id, now);
    if (!this.context) return;
    getDownloadRecordTable(this.context).updateProgress(record.task_id, Math.round(record.progress))
      .catch((e: Error): void => logger.warn(`persistProgress failed, tid: ${record.task_id}`, e));
  }

  /** 获取任务列表 */
  async fetchSysTask() {
    if (!this.context) return;
    const db = getDownloadRecordTable(this.context);
    // 从数据库获取记录（普通对象数组）
    let dbRecords = await db.queryAllDesc();
    // 旧版本下载的小说记录无系列归属：从 novel_cache 详情缓存离线回填（下载过的小说必有该缓存）
    await this.backfillLegacySeries(dbRecords);

    try {
      // 在途直连任务沿用原内存对象：下载闭包持有该引用，重建会切断进度/完成状态的响应式更新
      const runningDirect = new Map<string, DownloadRecordInfo>();
      this.tasks.forEach(t => {
        if (this.isDirectTaskId(t.task_id) && this.directRunning.has(t.task_id)) {
          runningDirect.set(t.task_id, t);
        }
      });

      // 手动将普通对象转换为响应式类实例
      this.tasks = dbRecords.map(rawRecord => {
        // 在途直连任务直接复用（状态为 RUNNING，进度由下载闭包实时驱动）
        const running = runningDirect.get(rawRecord.task_id);
        if (running) {
          return running;
        }
        // A. 创建响应式实例
        const record = new DownloadRecordInfo();
        // B. 逐个属性赋值
        record.id = rawRecord.id;
        record.task_id = rawRecord.task_id;
        record.illust_id = rawRecord.illust_id;
        // 处理旧数据可能没有 page 字段的情况，给个默认值 0
        record.page = rawRecord.page ?? 0;
        record.title = rawRecord.title;
        record.artistName = rawRecord.artistName;
        record.artist_avatar = rawRecord.artist_avatar;
        record.thumbnail = rawRecord.thumbnail;
        record.filePath = rawRecord.filePath;
        record.url = rawRecord.url;
        record.status = rawRecord.status;
        record.progress = rawRecord.progress || 0;
        record.savedToGallery = rawRecord.savedToGallery ?? false;
        record.work_type = rawRecord.work_type ?? 'illust';
        record.series_id = rawRecord.series_id ?? 0;
        record.series_title = rawRecord.series_title ?? '';
        record.source_mode = rawRecord.source_mode ?? '';
        record.fanbox_post_id = rawRecord.fanbox_post_id ?? '';
        record.fanbox_creator_id = rawRecord.fanbox_creator_id ?? '';
        record.create_time = rawRecord.create_time;
        // 直连任务：未完成的重新入队等待调度（重启恢复）；
        // 进度保留落库值供列表展示，真正开跑时由 tryRunDirectTask 归零
        if (this.isDirectTaskId(record.task_id) && record.status !== request.agent.State.COMPLETED) {
          record.status = request.agent.State.INITIALIZED;
        }

        return record;
      }).sort((a, b) => b.create_time - a.create_time);

      // 沙箱补删：已保存到相册的记录若沙箱文件仍残留（上次删文件失败/保存中途应用被杀），启动时补删
      this.tasks.forEach(record => {
        if (record.savedToGallery && record.filePath && fs.accessSync(record.filePath)) {
          logger.info(`cleanup residual sandbox file for saved record: ${record.task_id}`);
          this.deleteFile(record.filePath);
        }
      });

      // 老系统下载任务迁移：未完成的一律转为直连任务重新排队（系统下载通道已全面弃用）
      for (const record of this.tasks) {
        if (this.isDirectTaskId(record.task_id) || this.isNovelTaskId(record.task_id)) continue;
        if (record.task_id.startsWith('ugoiragif-')) continue;
        if (record.status === request.agent.State.COMPLETED) continue;
        logger.info(`migrating legacy system task to direct: ${record.task_id} (${record.url})`);
        await this.adoptSysTaskToDirect(record);
        record.status = request.agent.State.INITIALIZED;
        record.progress = 0;
        await this.persistStatus(record.task_id, request.agent.State.INITIALIZED);
      }

      // 清理系统侧遗留任务（系统下载通道弃用，防止幽灵任务驻留系统与通知栏）
      try {
        const sysIds = await request.agent.search();
        for (const tid of sysIds) {
          try {
            await request.agent.remove(tid);
          } catch (e) { /* ignore */ }
        }
        if (sysIds.length > 0) {
          logger.info(`cleaned ${sysIds.length} legacy system download tasks`);
        }
      } catch (e) {
        logger.warn(`clean legacy system tasks failed: ${JSON.stringify(e)}`);
      }

      // 恢复等待中的直连任务（TryRunNextTask 内部含并发上限校验）
      await this.TryRunNextTask();

    } catch (e) {
      logger.error("fetchSysTask failed", e);
    }
  }

  /** 旧版本小说记录无系列归属：从 novel_cache/{id}.json 详情缓存离线回填（失败静默跳过，不发起网络请求） */
  private async backfillLegacySeries(records: DownloadRecordInfo[]): Promise<void> {
    if (!this.context) return;
    const db = getDownloadRecordTable(this.context);
    const dir = `${this.context.filesDir}/novel_cache`;
    for (const record of records) {
      if (!this.isNovelRecord(record) || record.series_id > 0) {
        continue;
      }
      const path = `${dir}/${record.illust_id}.json`;
      try {
        if (!fs.accessSync(path)) continue;
        const stat = fs.statSync(path);
        if (stat.size <= 0) continue;
        const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
        let raw = '';
        try {
          const buf = new ArrayBuffer(stat.size);
          fs.readSync(file.fd, buf);
          raw = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
        } finally {
          try { fs.closeSync(file); } catch (e) { /* ignore */ }
        }
        if (!raw.trim()) continue;
        const info = JSON.parse(raw) as PixivNovel;
        const seriesId = info.series?.id ?? 0;
        if (seriesId > 0) {
          record.series_id = seriesId;
          record.series_title = info.series?.title ?? '';
          await db.update(record);
          logger.info(`backfill novel series: novel=${record.illust_id} series=${seriesId}`);
        }
      } catch (e) {
        logger.warn(`backfill novel series failed: novel=${record.illust_id}`);
      }
    }
  }

  /** 检查沙箱文件是否真实存在 */
  isFileInSandbox(filePath: string | undefined): boolean {
    if (!filePath) return false;
    try {
      // accessSync 是微秒级的本地校验，在这里使用不会卡 UI
      return fs.accessSync(filePath);
    } catch (e) {
      return false;
    }
  }

  /** 手动保存到相册 */
  async manualSaveToGallery(record: DownloadRecordInfo) {
    // 小说记录：按导出格式分流（文档选择器，EPUB/PDF/Markdown/TXT）
    if (this.isNovelRecord(record)) {
      const fmt: string = appSettings.novel_export_format;
      if (fmt === 'epub') {
        await this.exportNovelEpub(record);
      } else if (fmt === 'pdf') {
        await this.exportNovelPdf(record);
      } else if (fmt === 'md') {
        await this.exportNovelMarkdown(record);
      } else {
        await this.exportNovelRecord(record);
      }
      return;
    }
    if (!this.isFileInSandbox(record.filePath)) {
      toastUtil.showToast({ message: $r('app.string.fanbox_file_not_found_or_saved') });
      return;
    }
    // FANBOX 非媒体附件（zip/psd 等）：相册无对应类型，走文档选择器另存为
    if (this.isFanboxFileRecord(record) && record.filePath) {
      const fileName = record.filePath.split('/').pop() ?? '';
      const dot = fileName.lastIndexOf('.');
      const ext = dot > 0 ? fileName.substring(dot + 1) : '';
      if (DownloadsViewModel.mediaPhotoType(ext) === null) {
        await this.saveFanboxFileToDocuments(record);
        return;
      }
    }
    toastUtil.showToast({ message: `正在导出 ${record.title || '未命名作品'}` })
    // 复用保存逻辑，保存成功后它会自动 deleteFile 删除沙箱文件并置位 savedToGallery
    await this.saveImageToGallery(record);
  }

  /**
   * FANBOX 非媒体附件另存为文档（zip/psd 等，从沙箱文件拷贝，无网络请求）：
   * 保存成功标记 savedToGallery 并清理沙箱（与相册保存语义一致，按钮随之消失）
   */
  private async saveFanboxFileToDocuments(record: DownloadRecordInfo) {
    const localPath = record.filePath;
    if (!localPath || !this.isFileInSandbox(localPath)) {
      toastUtil.showToast({ message: $r('app.string.fanbox_file_not_found_or_saved') });
      return;
    }
    const fileName = localPath.split('/').pop() ?? 'fanbox_file';
    try {
      const saveOptions = new picker.DocumentSaveOptions();
      saveOptions.newFileNames = [fileName];
      const savePicker = new picker.DocumentViewPicker();
      const uris: Array<string> = await savePicker.save(saveOptions);
      if (!uris || uris.length === 0) {
        return; // 用户取消
      }
      const src = fs.openSync(localPath, fs.OpenMode.READ_ONLY);
      let dst: fs.File | null = null;
      try {
        dst = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        fs.copyFile(src.fd, dst.fd);
      } finally {
        fs.closeSync(src);
        if (dst !== null) {
          fs.closeSync(dst);
        }
      }
      if (this.context) {
        try {
          await getDownloadRecordTable(this.context).updateSavedToGallery(record.task_id, true);
        } catch (e) {
          logger.warn(`persist savedToGallery failed: ${record.task_id}`, e);
        }
      }
      record.savedToGallery = true;
      await this.deleteFile(localPath);
      toastUtil.showToast({ message: $r('app.string.save_success', record.title || fileName) });
      logger.info(`fanbox file saved to documents: ${fileName}`);
    } catch (e) {
      logger.warn(`fanbox file save to documents failed: ${record.task_id}`, e);
      toastUtil.showToast({ message: `「${record.title || fileName}」保存失败` });
    }
  }

  async pauseTask(id: string) {
    // 直连任务：标记取消，在途请求结束后丢弃结果（非直连记录无在途下载，直接忽略）
    if (!this.isDirectTaskId(id)) return;
    const record = this.tasks.find(d => d.task_id === id);
    if (record && record.status === request.agent.State.RUNNING) {
      this.directCancelled.add(id);
      record.status = request.agent.State.PAUSED;
      await this.persistStatus(id, request.agent.State.PAUSED);
      // 通知栏置为已暂停（在途请求结束后结果丢弃，不会触发完成通知）
      const pauseCtx = this.notifierContext();
      if (pauseCtx && record.filePath) {
        const pauseFile = record.filePath.split('/').pop() ?? record.filePath;
        downloadNotifier.notifyPaused(pauseCtx, id, pauseFile);
      }
      logger.info(`direct task paused: ${id}（在途请求结束后释放并发额度）`);
    }
  }

  // 恢复任务
  async resumeTask(id: string) {
    // 直连任务：重新入队（无断点续传，恢复即整包重下）；非直连记录无在途下载，直接忽略
    if (!this.isDirectTaskId(id)) return;
    const record = this.tasks.find(d => d.task_id === id);
    if (record && record.status === request.agent.State.PAUSED) {
      // 注意：不可清除 directCancelled——该标志属于仍在收尾的旧运行，
      // 提前清除会让旧运行「复活」继续下载（实测事故：恢复后 UI 卡排队中，旧运行却跑完并弹保存）
      record.status = request.agent.State.INITIALIZED;
      await this.persistStatus(id, request.agent.State.INITIALIZED);
      if (!this.directRunning.has(id)) {
        await this.tryRunDirectTask(record);
      }
      // 在途请求尚未收尾（directRunning 未释放）：保持 INITIALIZED 排队，
      // 旧运行 finally 里的 TryRunNextTask 会自动补位重启本任务
    }
  }

  // 重启任务
  async restartTask(id: string) {
    if (!this.context) return;
    const record = this.tasks.find(d => d.task_id === id);
    if (!record) {
      toastUtil.showToast({ message: `未查询到下载记录` })
      return;
    }
    // 小说/动图 GIF 等非图片下载记录不支持重试（正文/帧缓存不走下载器）
    if (this.isNovelRecord(record) || record.url.startsWith('ugoira://')) {
      toastUtil.showToast({ message: `该记录不支持重试，请重新下载` })
      return;
    }
    toastUtil.showToast({ message: `开始重试「${record.title}」任务` })
    // 老系统下载任务：先转为直连（系统下载通道已弃用）
    if (!this.isDirectTaskId(id)) {
      await this.adoptSysTaskToDirect(record);
    }
    if (this.directRunning.has(record.task_id)) return; // 在途任务不可重启
    this.directCancelled.delete(record.task_id);
    await this.deleteFile(record.filePath);
    record.status = request.agent.State.INITIALIZED;
    record.progress = 0;
    await this.persistStatus(record.task_id, request.agent.State.INITIALIZED);
    await this.tryRunDirectTask(record);
  }

  async deleteOneTask(task: DownloadRecordInfo) {
    await this.removeTask(task)
  }

  async pauseAllTask() {
    // 直连任务逐个暂停
    const directRunningIds = this.tasks
      .filter(d => this.isDirectTaskId(d.task_id) && d.status === request.agent.State.RUNNING)
      .map(d => d.task_id);
    for (let id of directRunningIds) {
      await this.pauseTask(id);
    }
  }

  async resumeAllTask() {
    // 直连任务逐个恢复
    const pausedDirect = this.tasks
      .filter(d => this.isDirectTaskId(d.task_id) && d.status === request.agent.State.PAUSED)
      .map(d => d.task_id);
    for (let id of pausedDirect) {
      await this.resumeTask(id);
    }
  }

  async restartAllTask() {
    // 找出当前模式下所有处于 失败 或 停止 状态的任务
    const failedTasks = this.modeVisibleTasks.filter(d =>
    d.status === request.agent.State.FAILED ||
      d.status === request.agent.State.STOPPED
    );
    if (failedTasks.length === 0) return;

    logger.debug(`restartAllSysTask: 发现 ${failedTasks.length} 个失败/停止任务，开始批量重试`);
    // 遍历并直接调用单个重试逻辑
    for (const task of failedTasks) {
      try {
        // 复用完善后的单个重试方法
        await this.restartTask(task.task_id);
      } catch (e) {
        toastUtil.showToast({ message: `任务 ${task.title} 重试失败`})
        // 防止某一个任务重试时抛出异常中断了整个批量循环
        logger.error(`restartAllSysTask: 单个任务重试异常 task_id: ${task.task_id}, err: ${JSON.stringify(e)}`);
      }
    }
  }

  /** 清空当前模式下所有已完成的任务 */
  async clearAllCompletedTasks() {
    // 筛选当前模式下已完成任务
    const completedTasks = this.modeVisibleTasks.filter(d => d.status === request.agent.State.COMPLETED);
    if (completedTasks.length === 0) {
      logger.warn("clearAllCompletedTasks: 没有已完成的任务需要清理");
      return;
    }
    // 提取 ID
    const ids = completedTasks.map(task => task.task_id);
    // 调用底层删除
    await this.batchDeleteTasksByIds(ids);
  }

  /**
   * 动图（ugoira）转 GIF 导出：
   * 复用 ugoiraCache 磁盘帧序列 → GIF89a 编码 → 写入下载目录 →
   * 以“已完成”状态进下载管理列表，并串行走相册保存弹窗（与普通下载完成一致）
   */
  async addUgoiraGifTask(context: common.Context, illustInfo: PixivIllust) {
    if (!this.context) this.context = context;
    if (this.ugoiraGifRunning) {
      toastUtil.showToast({ message: $r('app.string.ugoira_gif_busy') });
      return;
    }
    this.ugoiraGifRunning = true;
    try {
      if (!this.downloadDir) await this.initDownLoad(context);
      toastUtil.showToast({ message: $r('app.string.ugoira_gif_processing') });
      // 等一帧让 toast 先渲染（GIF 编码是同步 CPU 任务，会短暂占住 UI 线程）
      await new Promise<void>(res => setTimeout(res, 50));
      const frames = await ugoiraCache.loadGifFrames(illustInfo.id);
      const gifBytes = encodeAnimatedGif(frames);
      const fileName = this._generateSafeFileName(illustInfo, `ugoira_p0_${illustInfo.id}.gif`);
      const filePath = `${this.downloadDir}/${fileName}`;
      // 模板含 '/' 时先建子目录
      this.ensureParentDir(filePath);
      const file = fs.openSync(filePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, gifBytes);
      } finally {
        fs.closeSync(file);
      }
      // 已完成状态入下载管理列表（page=0 与静态首帧下载共用查重键位）
      const record = new DownloadRecordInfo();
      record.task_id = `ugoiragif-${Date.now()}-${Math.floor(Math.random() * 100000)}`;
      record.illust_id = illustInfo.id;
      record.page = 0;
      record.title = illustInfo.title;
      record.artistName = illustInfo.user?.name;
      record.artist_avatar = illustInfo.user?.profile_image_urls?.medium;
      record.thumbnail = illustInfo.image_urls?.medium || illustInfo.image_urls?.large;
      record.filePath = filePath;
      record.url = `ugoira://${illustInfo.id}`;
      record.status = request.agent.State.COMPLETED;
      record.progress = 100;
      record.create_time = Date.now();
      record.source_mode = appSettings.app_mode === AppMode.NOVEL ? 'novel' : '';
      await getDownloadRecordTable(this.context).insert(record);
      this.tasks.unshift(record);
      this.completedHandled.add(record.task_id);
      this.saveChain = this.saveChain.then((): Promise<void> => this.saveImageToGallery(record))
        .catch((e: Error): void => logger.warn(`ugoira gif save to gallery failed: ${record.task_id}`, e));
    } catch (e) {
      logger.error(`ugoira gif export failed: ${illustInfo.id}`, e);
      toastUtil.showToast({ message: $r('app.string.ugoira_gif_failed') });
    } finally {
      this.ugoiraGifRunning = false;
    }
  }

  /**
   * 动图（ugoira）原始帧 ZIP 导出：
   * 官方 zip（metadata.zip_urls，含全部原始帧 jpg）直接经文档选择器另存，
   * 无损、不转码、不占 CPU；不入下载管理列表（zip 无法进相册）。
   */
  async exportUgoiraZip(illustInfo: PixivIllust): Promise<void> {
    try {
      toastUtil.showToast({ message: $r('app.string.ugoira_zip_processing') });
      const meta = await pixiv.getUgoiraMetadata(illustInfo.id);
      const zipBytes = await pixiv.fetchBytes(meta.zip_urls.medium);
      const fileName = this._generateSafeFileName(illustInfo, `ugoira_p0_${illustInfo.id}.zip`);
      const saveOptions = new picker.DocumentSaveOptions();
      saveOptions.newFileNames = [fileName];
      const documentViewPicker = new picker.DocumentViewPicker();
      const uris: Array<string> = await documentViewPicker.save(saveOptions);
      if (!uris || uris.length === 0) {
        return;
      }
      const out = fs.openSync(uris[0], fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(out.fd, zipBytes);
        fs.fsyncSync(out.fd);
      } finally {
        try { fs.closeSync(out); } catch (e) { /* ignore */ }
      }
      toastUtil.showToast({ message: $r('app.string.ugoira_zip_success') });
    } catch (e) {
      logger.error(`export ugoira zip failed: ${illustInfo.id}`, e);
      toastUtil.showToast({ message: $r('app.string.ugoira_zip_failed') });
    }
  }

  /**
   * 小说下载登记：正文/详情缓存已由调用方写盘（novel_cache），
   * 这里写一条“已完成”的下载管理记录（点击可回小说详情离线阅读）。
   * 已有同小说记录时仅提示不重复入库。
   * @return 是否新增成功（重复时 false）
   */
  async addNovelTask(context: common.Context, novelInfo: PixivNovel): Promise<boolean> {
    const added: boolean = await this.addNovelBatchTask(context, novelInfo);
    toastUtil.showToast({
      message: added ? $r('app.string.novel_download_success') : $r('app.string.novel_already_downloaded')
    });
    return added;
  }

  /**
   * 批量下载小说入队（系列全量下载用）：登记正文缓存记录，静默查重不弹提示
   * @return true 新增记录；false 该小说已存在
   */
  async addNovelBatchTask(context: common.Context, novelInfo: PixivNovel): Promise<boolean> {
    if (!this.context) this.context = context;
    const db = getDownloadRecordTable(context);
    // 查重（illust_id 列存 novel_id，按 work_type 过滤防 illust 撞号）
    const records = await db.queryByIllustId(novelInfo.id);
    if (records.some((r: DownloadRecordInfo): boolean => this.isNovelRecord(r))) {
      return false;
    }
    const record = new DownloadRecordInfo();
    record.task_id = `${NOVEL_TASK_PREFIX}${novelInfo.id}`;
    record.illust_id = novelInfo.id;
    record.page = 0;
    record.title = novelInfo.title;
    record.artistName = novelInfo.user?.name;
    record.artist_avatar = novelInfo.user?.profile_image_urls?.medium;
    record.thumbnail = novelInfo.image_urls?.medium || novelInfo.image_urls?.large;
    // 正文缓存路径（与离线阅读共用 novel_cache，删除记录不删该文件）
    record.filePath = `${context.filesDir}/novel_cache/${novelInfo.id}.txt`;
    record.url = `novel://${novelInfo.id}`;
    record.status = request.agent.State.COMPLETED;
    record.progress = 100;
    record.work_type = 'novel';
    record.source_mode = 'novel';
    // 系列归属（同系列小说在下载管理中折叠展示）
    record.series_id = novelInfo.series?.id ?? 0;
    record.series_title = novelInfo.series?.title ?? '';
    record.create_time = Date.now();
    await db.insert(record);
    this.tasks.unshift(record);
    this.completedHandled.add(record.task_id);
    return true;
  }

  /** 读取小说缓存正文并过滤 pixiv 标签行；路径无效/读取失败/正文为空返回 '' */
  private readNovelFilteredText(record: DownloadRecordInfo): string {
    const path = record.filePath;
    if (!path || !this.isFileInSandbox(path)) {
      return '';
    }
    try {
      const stat = fs.statSync(path);
      const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      let raw = '';
      try {
        const buf = new ArrayBuffer(stat.size);
        fs.readSync(file.fd, buf);
        raw = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
      } finally {
        try { fs.closeSync(file); } catch (e) { /* ignore */ }
      }
      const lines: string[] = raw.split('\n').map((line: string): string => line.trim())
        .filter((line: string): boolean => line.length > 0 && !line.startsWith('[chapter:')
          && !line.startsWith('[newpage]') && !line.startsWith('[pixivimage:')
          && !line.startsWith('[pixivembed:') && !line.startsWith('[jump:'));
      return lines.join('\n\n');
    } catch (e) {
      logger.error(`read novel cache failed: ${JSON.stringify(e)}`);
      return '';
    }
  }

  /** 导出小说缓存 TXT：读取 novel_cache 正文，过滤 pixiv 标签行后经文档选择器写出 */
  async exportNovelRecord(record: DownloadRecordInfo): Promise<void> {
    const text = this.readNovelFilteredText(record);
    if (!text) {
      toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
      return;
    }
    try {
      const fileName = `${(record.title || 'novel').replace(/[\\/:*?"<>|]/g, '_').trim() || 'novel'}.txt`;
      const saveOptions = new picker.DocumentSaveOptions();
      saveOptions.newFileNames = [fileName];
      const documentViewPicker = new picker.DocumentViewPicker();
      const uris: Array<string> = await documentViewPicker.save(saveOptions);
      if (!uris || uris.length === 0) {
        return;
      }
      const out = fs.openSync(uris[0], fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(out.fd, text);
        fs.fsyncSync(out.fd);
      } finally {
        try { fs.closeSync(out); } catch (e) { /* ignore */ }
      }
      toastUtil.showToast({ message: $r('app.string.save_txt_success') });
    } catch (e) {
      logger.error(`export novel txt failed: ${JSON.stringify(e)}`);
      toastUtil.showToast({ message: $r('app.string.save_txt_failed') });
    }
  }

  /** 导出小说缓存 EPUB：临时 VM 在线拉详情/插图映射（断网回退缓存正文），组装 EPUB 3.0 后经文档选择器写出 */
  async exportNovelEpub(record: DownloadRecordInfo): Promise<void> {
    toastUtil.showToast({ message: $r('app.string.save_epub_building') });
    const vm = new NovelDetailViewModel(record.illust_id);
    try {
      try {
        // 详情（元数据/封面）+ 正文（段落/插图映射）；失败时 VM 内部回退缓存
        await vm.fetchDetail();
        await vm.fetchNovelContent();
      } catch (e) {
        logger.warn(`export novel epub load failed: ${JSON.stringify(e)}`);
      }
      const bytes: Uint8Array | null = await vm.buildEpubBytes();
      if (bytes === null) {
        toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
        return;
      }
      const fileName = `${(record.title || 'novel').replace(/[\\/:*?"<>|]/g, '_').trim() || 'novel'}.epub`;
      const saveOptions = new picker.DocumentSaveOptions();
      saveOptions.newFileNames = [fileName];
      const documentViewPicker = new picker.DocumentViewPicker();
      const uris: Array<string> = await documentViewPicker.save(saveOptions);
      if (!uris || uris.length === 0) {
        return;
      }
      try {
        const out = fs.openSync(uris[0], fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        try {
          fs.writeSync(out.fd, bytes.buffer);
          fs.fsyncSync(out.fd);
        } finally {
          try { fs.closeSync(out); } catch (e) { /* ignore */ }
        }
        toastUtil.showToast({ message: $r('app.string.save_epub_success') });
      } catch (e) {
        logger.error(`export novel epub failed: ${JSON.stringify(e)}`);
        toastUtil.showToast({ message: $r('app.string.save_epub_failed') });
      }
    } finally {
      // 临时 VM：注销资产目录注册
      vm.dispose();
    }
  }

  /** 导出字节经文档选择器写出（PDF/Markdown 等新格式公共收尾） */
  private async saveExportBytes(bytes: Uint8Array, fileName: string,
    successMsg: Resource, failMsg: Resource): Promise<void> {
    try {
      const saveOptions = new picker.DocumentSaveOptions();
      saveOptions.newFileNames = [fileName];
      const documentViewPicker = new picker.DocumentViewPicker();
      const uris: Array<string> = await documentViewPicker.save(saveOptions);
      if (!uris || uris.length === 0) {
        return;
      }
      const out = fs.openSync(uris[0], fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(out.fd, bytes.buffer);
        fs.fsyncSync(out.fd);
      } finally {
        try { fs.closeSync(out); } catch (e) { /* ignore */ }
      }
      toastUtil.showToast({ message: successMsg });
    } catch (e) {
      logger.error(`export bytes failed: ${JSON.stringify(e)}`);
      toastUtil.showToast({ message: failMsg });
    }
  }

  /** 导出小说 PDF：临时 VM 在线拉详情/插图映射（断网回退缓存正文），PDF Kit A4 排版后经文档选择器写出 */
  async exportNovelPdf(record: DownloadRecordInfo): Promise<void> {
    toastUtil.showToast({ message: $r('app.string.save_pdf_building') });
    const vm = new NovelDetailViewModel(record.illust_id);
    try {
      try {
        await vm.fetchDetail();
        await vm.fetchNovelContent();
      } catch (e) {
        logger.warn(`export novel pdf load failed: ${JSON.stringify(e)}`);
      }
      const book: PdfBookData | null = await vm.buildPdfBookData();
      if (book === null) {
        toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
        return;
      }
      const bytes: Uint8Array | null = await buildNovelPdfBytes(book);
      if (bytes === null) {
        toastUtil.showToast({ message: $r('app.string.save_pdf_failed') });
        return;
      }
      const fileName = `${(record.title || 'novel').replace(/[\\/:*?"<>|]/g, '_').trim() || 'novel'}.pdf`;
      await this.saveExportBytes(bytes, fileName, $r('app.string.save_pdf_success'), $r('app.string.save_pdf_failed'));
    } finally {
      // 临时 VM：注销资产目录注册
      vm.dispose();
    }
  }

  /** 导出小说 Markdown：临时 VM 在线拉详情/插图映射（断网回退缓存正文），插图 base64 data URI 自包含 */
  async exportNovelMarkdown(record: DownloadRecordInfo): Promise<void> {
    toastUtil.showToast({ message: $r('app.string.save_md_building') });
    const vm = new NovelDetailViewModel(record.illust_id);
    try {
      try {
        await vm.fetchDetail();
        await vm.fetchNovelContent();
      } catch (e) {
        logger.warn(`export novel markdown load failed: ${JSON.stringify(e)}`);
      }
      const md: string | null = await vm.buildNovelMarkdown();
      if (md === null) {
        toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
        return;
      }
      const bytes = new Uint8Array(util.TextEncoder.create('utf-8').encodeInto(md));
      const fileName = `${(record.title || 'novel').replace(/[\\/:*?"<>|]/g, '_').trim() || 'novel'}.md`;
      await this.saveExportBytes(bytes, fileName, $r('app.string.save_md_success'), $r('app.string.save_md_failed'));
    } finally {
      // 临时 VM：注销资产目录注册
      vm.dispose();
    }
  }

  /** 读取小说详情缓存 create_date（系列章节排序用）；无缓存/解析失败回退 0 */
  private readNovelCreateDateMs(novelId: number): number {
    try {
      const path = `${_PixState.Context.filesDir}/novel_cache/${novelId}.json`;
      if (!fs.accessSync(path)) {
        return 0;
      }
      const stat = fs.statSync(path);
      const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      try {
        const buf = new ArrayBuffer(stat.size);
        fs.readSync(file.fd, buf);
        const raw = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
        const info: PixivNovel = JSON.parse(raw) as PixivNovel;
        const ms: number = Date.parse(info.create_date);
        return Number.isNaN(ms) ? 0 : ms;
      } finally {
        try { fs.closeSync(file); } catch (e) { /* ignore */ }
      }
    } catch (e) {
      logger.warn(`read novel create_date failed: ${novelId}`);
      return 0;
    }
  }

  /** 系列章节排序：详情缓存 create_date 升序（缓存缺失回退 0，保持原相对顺序） */
  private sortSeriesChapters(records: DownloadRecordInfo[]): DownloadRecordInfo[] {
    const items: SeriesChapterSortItem[] = [];
    for (let i: number = 0; i < records.length; i++) {
      items.push(new SeriesChapterSortItem(records[i], this.readNovelCreateDateMs(records[i].illust_id), i));
    }
    items.sort((a: SeriesChapterSortItem, b: SeriesChapterSortItem): number => {
      if (a.dateMs !== b.dateMs) {
        return a.dateMs - b.dateMs;
      }
      return a.idx - b.idx;
    });
    const sorted: DownloadRecordInfo[] = [];
    for (const item of items) {
      sorted.push(item.record);
    }
    return sorted;
  }

  /** 整系列合并导出（下载管理同系列折叠组头部按钮触发；records 为该系列全部已下载章节记录） */
  async exportNovelSeries(seriesTitle: string, records: DownloadRecordInfo[]): Promise<void> {
    const chapters: DownloadRecordInfo[] =
      records.filter((record: DownloadRecordInfo): boolean => this.isNovelRecord(record));
    if (chapters.length === 0) {
      return;
    }
    logger.info(`exportNovelSeries: ${seriesTitle}, ${chapters.length} chapters`);
    const fmt: string = appSettings.novel_export_format;
    if (fmt === 'epub') {
      await this.exportNovelSeriesEpub(seriesTitle, chapters);
    } else if (fmt === 'pdf') {
      await this.exportNovelSeriesPdf(seriesTitle, chapters);
    } else if (fmt === 'md') {
      await this.exportNovelSeriesMarkdown(seriesTitle, chapters);
    } else {
      await this.exportNovelSeriesTxt(seriesTitle, chapters);
    }
  }

  /** 系列合并导出 TXT：按 create_date 升序逐章拼接（章题 = 各话标题）后经文档选择器写出 */
  private async exportNovelSeriesTxt(seriesTitle: string, records: DownloadRecordInfo[]): Promise<void> {
    const sorted: DownloadRecordInfo[] = this.sortSeriesChapters(records);
    const parts: string[] = [];
    for (const record of sorted) {
      const text: string = this.readNovelFilteredText(record);
      if (text === '') {
        logger.warn(`series txt chapter empty: ${record.illust_id}`);
        continue;
      }
      const title: string = (record.title || '').trim();
      parts.push(title !== '' ? `${title}\n\n${text}` : text);
    }
    if (parts.length === 0) {
      toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
      return;
    }
    const merged: string = parts.join('\n\n\n');
    const baseName: string = (seriesTitle || 'novel_series').replace(/[\\/:*?"<>|]/g, '_').trim() || 'novel_series';
    try {
      const saveOptions = new picker.DocumentSaveOptions();
      saveOptions.newFileNames = [`${baseName}.txt`];
      const documentViewPicker = new picker.DocumentViewPicker();
      const uris: Array<string> = await documentViewPicker.save(saveOptions);
      if (!uris || uris.length === 0) {
        return;
      }
      const out = fs.openSync(uris[0], fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(out.fd, merged);
        fs.fsyncSync(out.fd);
      } finally {
        try { fs.closeSync(out); } catch (e) { /* ignore */ }
      }
      toastUtil.showToast({ message: $r('app.string.save_txt_success') });
    } catch (e) {
      logger.error(`export novel series txt failed: ${JSON.stringify(e)}`);
      toastUtil.showToast({ message: $r('app.string.save_txt_failed') });
    }
  }

  /** 系列合并导出 EPUB：逐章临时 VM 组装片段（缓存优先，缺失回退在线），资源/章节路径加前缀防冲突，合并为单本 EPUB 3.0 */
  private async exportNovelSeriesEpub(seriesTitle: string, records: DownloadRecordInfo[]): Promise<void> {
    toastUtil.showToast({ message: $r('app.string.save_epub_building') });
    const sorted: DownloadRecordInfo[] = this.sortSeriesChapters(records);
    const book: EpubBook = new EpubBook();
    book.title = seriesTitle;
    book.language = 'ja';
    const firstRecord: DownloadRecordInfo = sorted[0];
    book.identifier = `pixiv-novel-series-${firstRecord.series_id || firstRecord.illust_id}`;
    let author: string = '';
    let okCount: number = 0;
    for (let i: number = 0; i < sorted.length; i++) {
      const record: DownloadRecordInfo = sorted[i];
      const vm: NovelDetailViewModel = new NovelDetailViewModel(record.illust_id);
      try {
        // 已下载章节缓存必齐：纯缓存装载最快；缺失才回退在线刷新（与单本导出一致）
        const cacheOk: boolean = await vm.loadFromCacheOnly();
        if (!cacheOk) {
          try {
            await vm.fetchDetail();
            await vm.fetchNovelContent();
          } catch (e) {
            logger.warn(`series epub chapter load failed: ${JSON.stringify(e)}`);
          }
        }
        const prefix: string = `n${String(i + 1).padStart(3, '0')}_`;
        const frag: EpubFragments | null = await vm.buildEpubFragments(prefix);
        if (frag === null) {
          logger.warn(`series epub chapter skip: ${record.illust_id}`);
          continue;
        }
        if (okCount === 0) {
          author = frag.author;
          book.cover = frag.cover;
        }
        for (const ch of frag.chapters) {
          book.chapters.push(ch);
        }
        for (const img of frag.images) {
          book.images.push(img);
        }
        okCount++;
      } finally {
        // 临时 VM：注销资产目录注册
        vm.dispose();
      }
    }
    if (okCount === 0) {
      toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
      return;
    }
    book.author = author;
    const bytes: Uint8Array = buildEpubBytes(book);
    const baseName: string = (seriesTitle || 'novel_series').replace(/[\\/:*?"<>|]/g, '_').trim() || 'novel_series';
    const saveOptions = new picker.DocumentSaveOptions();
    saveOptions.newFileNames = [`${baseName}.epub`];
    const documentViewPicker = new picker.DocumentViewPicker();
    const uris: Array<string> = await documentViewPicker.save(saveOptions);
    if (!uris || uris.length === 0) {
      return;
    }
    try {
      const out = fs.openSync(uris[0], fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(out.fd, bytes.buffer);
        fs.fsyncSync(out.fd);
      } finally {
        try { fs.closeSync(out); } catch (e) { /* ignore */ }
      }
      toastUtil.showToast({ message: $r('app.string.save_epub_success') });
    } catch (e) {
      logger.error(`export novel series epub failed: ${JSON.stringify(e)}`);
      toastUtil.showToast({ message: $r('app.string.save_epub_failed') });
    }
  }

  /** 系列合并导出 PDF：逐章临时 VM 组装 PDF 书稿（缓存优先，缺失回退在线），章题块 + 换页分隔，合并为单本 A4 PDF */
  private async exportNovelSeriesPdf(seriesTitle: string, records: DownloadRecordInfo[]): Promise<void> {
    toastUtil.showToast({ message: $r('app.string.save_pdf_building') });
    const sorted: DownloadRecordInfo[] = this.sortSeriesChapters(records);
    const book: PdfBookData = new PdfBookData();
    book.title = seriesTitle;
    let author: string = '';
    let okCount: number = 0;
    for (let i = 0; i < sorted.length; i++) {
      const record: DownloadRecordInfo = sorted[i];
      const vm: NovelDetailViewModel = new NovelDetailViewModel(record.illust_id);
      try {
        // 已下载章节缓存必齐：纯缓存装载最快；缺失才回退在线刷新（与单本导出一致）
        const cacheOk: boolean = await vm.loadFromCacheOnly();
        if (!cacheOk) {
          try {
            await vm.fetchDetail();
            await vm.fetchNovelContent();
          } catch (e) {
            logger.warn(`series pdf chapter load failed: ${JSON.stringify(e)}`);
          }
        }
        const data: PdfBookData | null = await vm.buildPdfBookData();
        if (data === null) {
          logger.warn(`series pdf chapter skip: ${record.illust_id}`);
          continue;
        }
        if (okCount === 0) {
          author = data.author;
          book.coverBytes = data.coverBytes;
          book.coverExt = data.coverExt;
        }
        const chapterTitle: string = (record.title || '').trim();
        if (chapterTitle !== '') {
          const header: PdfBlock = new PdfBlock();
          header.text = chapterTitle;
          header.isTitle = true;
          header.pageBreakBefore = okCount > 0;
          book.blocks.push(header);
        }
        for (const b of data.blocks) {
          book.blocks.push(b);
        }
        okCount++;
      } finally {
        // 临时 VM：注销资产目录注册
        vm.dispose();
      }
    }
    if (okCount === 0) {
      toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
      return;
    }
    book.author = author;
    const bytes: Uint8Array | null = await buildNovelPdfBytes(book);
    if (bytes === null) {
      toastUtil.showToast({ message: $r('app.string.save_pdf_failed') });
      return;
    }
    const baseName: string = (seriesTitle || 'novel_series').replace(/[\\/:*?"<>|]/g, '_').trim() || 'novel_series';
    await this.saveExportBytes(bytes, `${baseName}.pdf`, $r('app.string.save_pdf_success'), $r('app.string.save_pdf_failed'));
  }

  /** 系列合并导出 Markdown：逐章临时 VM 组装 Markdown（缓存优先，缺失回退在线），'---' 分隔合并为单本 */
  private async exportNovelSeriesMarkdown(seriesTitle: string, records: DownloadRecordInfo[]): Promise<void> {
    toastUtil.showToast({ message: $r('app.string.save_md_building') });
    const sorted: DownloadRecordInfo[] = this.sortSeriesChapters(records);
    const parts: string[] = [];
    let okCount: number = 0;
    for (const record of sorted) {
      const vm: NovelDetailViewModel = new NovelDetailViewModel(record.illust_id);
      try {
        const cacheOk: boolean = await vm.loadFromCacheOnly();
        if (!cacheOk) {
          try {
            await vm.fetchDetail();
            await vm.fetchNovelContent();
          } catch (e) {
            logger.warn(`series markdown chapter load failed: ${JSON.stringify(e)}`);
          }
        }
        const md: string | null = await vm.buildNovelMarkdown();
        if (md === null) {
          logger.warn(`series markdown chapter skip: ${record.illust_id}`);
          continue;
        }
        parts.push(md);
        okCount++;
      } finally {
        // 临时 VM：注销资产目录注册
        vm.dispose();
      }
    }
    if (okCount === 0) {
      toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
      return;
    }
    const merged: string = parts.join('\n\n---\n\n');
    const bytes = new Uint8Array(util.TextEncoder.create('utf-8').encodeInto(merged));
    const baseName: string = (seriesTitle || 'novel_series').replace(/[\\/:*?"<>|]/g, '_').trim() || 'novel_series';
    await this.saveExportBytes(bytes, `${baseName}.md`, $r('app.string.save_md_success'), $r('app.string.save_md_failed'));
  }

  /**
   * 添加 Pixiv 图片下载任务
   * 基于数据库 + (illust_id + page) 查重, 兼容无page数据查重逻辑
   */
  async addTask(context: common.Context, illustInfo: PixivIllust, url: string, workType: string = 'illust') {
    if (!this.context) this.context = context;
    const db = getDownloadRecordTable(this.context);

    // 提取当前图片的分 P 索引
    const pageIndex = this.getPageFromUrl(url);

    // 查询数据库中该 PID 的所有记录
    const records = await db.queryByIllustId(illustInfo.id);

    // 在结果中筛选：寻找“完全匹配”或“旧数据兼容匹配”
    const existingRecord = records.find(record => {
      // 小说记录的 illust_id 列存 novel_id（命名空间独立），不参与插画查重
      if (this.isNovelRecord(record)) {
        return false;
      }
      // 小说封面记录同样存 novel_id，也不参与插画查重（防 novel_id 与 illust_id 撞号误拦截）
      if (this.isNovelCoverRecord(record)) {
        return false;
      }
      // FANBOX 图片记录 illust_id 恒为 0，不参与插画查重
      if (this.isFanboxRecord(record)) {
        return false;
      }
      // 情况 A: 完全匹配 (page 一致)
      if (record.page === pageIndex) {
        return true;
      }
      // 情况 B: 兼容旧数据 (数据库里没有 page 字段，或 page 为 null/undefined)
      // 此时认为它是历史数据，为了防止重复，只要 PID 对上了就拦截
      if (record.page === null || record.page === undefined) {
        return true;
      }
      return false;
    });

    // 如果存在记录，进行拦截提示
    if (existingRecord) {
      // 根据是否为旧数据，优化提示语
      const isOldRecord = existingRecord.page === null || existingRecord.page === undefined;
      const statusMsg = existingRecord.status === request.agent.State.COMPLETED
        ? (isOldRecord ? '该作品已有历史下载记录' : '该图片已下载过')
        : '该图片已在下载列表中';
      const shouldContinue = await new Promise<boolean>((resolve) => {
        toastUtil.showAlertDialog({
          title: '重复提示',
          message: `${statusMsg}：「${existingRecord.title || '未命名'}」，是否重新下载？`,
          alignment: DialogAlignment.Center,
          primaryButton: {
            value: '重新下载',
            fontColor: PixState.currentThemeColor,
            action: () => resolve(true)
          },
          secondaryButton: {
            value: '取消',
            fontColor: PixState.currentThemeColor,
            action: () => resolve(false)
          }
        });
      });

      if (!shouldContinue) return; // 用户取消

      // 执行清理逻辑 (如果是旧数据，清理掉；如果是精确匹配，也清理掉)
      try {
        await request.agent.remove(existingRecord.task_id);
      } catch (e) { /* 忽略任务不存在（含 direct- 前缀的应用内任务） */ }
      // 在途直连任务同步标记取消，防止完成后写入已删除的记录
      if (this.isDirectTaskId(existingRecord.task_id) && this.directRunning.has(existingRecord.task_id)) {
        this.directCancelled.add(existingRecord.task_id);
      }
      await this.deleteFile(existingRecord.filePath);
      if (existingRecord.id) await db.deleteByID(existingRecord.id);
      // 同步内存
      this.tasks = this.tasks.filter(t => t.task_id !== existingRecord.task_id);
    }

    // 无重复或用户选择重新下载，执行下载
    await this._createDownloadTask(context, illustInfo, url, pageIndex, false, workType);
  }

  /**
   * 批量下载入队（列表多选用）：下载该作品全部页（单图/多图/动图静帧）
   * 静默查重——已存在的页直接跳过，不弹交互对话框
   * @return added 本次新增任务数；skipped 命中查重跳过的页数
   */
  async addIllustBatchTask(context: common.Context, illustInfo: PixivIllust): Promise<IllustBatchResult> {
    if (!this.context) this.context = context;
    const db = getDownloadRecordTable(context);

    // 已有记录的页集合（排除小说记录；旧数据无 page 时视为整作品已存在）
    const records = await db.queryByIllustId(illustInfo.id);
    const existingPages = new Set<number>();
    for (const record of records) {
      if (this.isNovelRecord(record)) continue;
      // 小说封面记录 illust_id 存 novel_id，不算作插画已下载页（防撞号误跳页）
      if (this.isNovelCoverRecord(record)) continue;
      // FANBOX 图片记录 illust_id 恒为 0，不算作插画已下载页
      if (this.isFanboxRecord(record)) continue;
      if (record.page === null || record.page === undefined) {
        existingPages.add(-1);
      } else {
        existingPages.add(record.page);
      }
    }

    // 组装 (url, page) 列表：多图取 meta_pages，单图/动图取 meta_single_page
    const pageUrls: string[] = [];
    const pageIdx: number[] = [];
    if (illustInfo.meta_pages && illustInfo.meta_pages.length > 0) {
      for (let i = 0; i < illustInfo.meta_pages.length; i++) {
        const page = illustInfo.meta_pages[i];
        const url = page.image_urls?.original || page.image_urls?.large;
        if (url) {
          pageUrls.push(url);
          pageIdx.push(i);
        }
      }
    } else {
      const url = illustInfo.meta_single_page?.original_image_url || illustInfo.image_urls?.large;
      if (url) {
        pageUrls.push(url);
        pageIdx.push(0);
      }
    }

    let added = 0;
    // 查重命中的记录（刷新时间并挪到列表头部，用户能在下载列表前面看到它们）
    const touched: DownloadRecordInfo[] = [];
    // 无 page 的旧数据记录：拦截整个作品，只找一次
    const legacyRecord = existingPages.has(-1)
      ? records.find(r => !this.isNovelRecord(r) && (r.page === null || r.page === undefined))
      : undefined;
    for (let i = 0; i < pageUrls.length; i++) {
      const idx = pageIdx[i];
      if (legacyRecord) {
        if (touched.indexOf(legacyRecord) < 0) {
          touched.push(legacyRecord);
        }
        continue;
      }
      if (existingPages.has(idx)) {
        const rec = records.find(r => !this.isNovelRecord(r) && r.page === idx);
        if (rec && touched.indexOf(rec) < 0) {
          touched.push(rec);
        }
        continue;
      }
      await this._createDownloadTask(context, illustInfo, pageUrls[i], idx, true);
      added++;
    }
    // 查重命中：更新记录时间并挪到内存列表头部（下次启动加载时按 create_time 也排在前面）
    if (touched.length > 0) {
      const now = Date.now();
      for (const rec of touched) {
        rec.create_time = now;
        await db.update(rec);
        this.tasks = this.tasks.filter(t => t !== rec);
        this.tasks.unshift(rec);
      }
    }
    logger.info(`batch add illust=${illustInfo.id}: pages=${pageUrls.length}, existing=${existingPages.size}, added=${added}, refreshed=${touched.length}`);
    const result = new IllustBatchResult();
    result.added = added;
    result.skipped = pageUrls.length - added;
    return result;
  }

  /** 补位调度：把排队中（INITIALIZED）的直连任务按并发额度拉起（额度满时留在队列等下一轮） */
  private async TryRunNextTask() {
    const waitingDirect = this.tasks.filter(d =>
      this.isDirectTaskId(d.task_id) && d.status === request.agent.State.INITIALIZED);
    for (const record of waitingDirect) {
      await this.tryRunDirectTask(record);
    }
  }

  /** 按扩展名判断媒体类型：图片/视频返回相册 PhotoType，其余（zip/psd/pdf 等）返回 null */
  private static mediaPhotoType(ext: string): photoAccessHelper.PhotoType | null {
    const e = ext.toLowerCase();
    if (['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic'].indexOf(e) >= 0) {
      return photoAccessHelper.PhotoType.IMAGE;
    }
    if (['mp4', 'mov', 'm4v', '3gp', 'webm', 'mkv'].indexOf(e) >= 0) {
      return photoAccessHelper.PhotoType.VIDEO;
    }
    return null;
  }

  /** 将沙箱文件保存到系统相册 */
  private async saveImageToGallery(record: DownloadRecordInfo) {
    const localPath = record.filePath;
    const title = record.title || '未命名作品';
    if (!localPath || !this.context) return;

    try {
      // 文件存在性校验
      logger.info(`[SaveDebug] 准备保存. 路径: ${localPath}`);
      const isExist = fs.accessSync(localPath);
      logger.info(`[SaveDebug] 文件是否存在: ${isExist}`);
      if (!isExist) return;
      // 解析文件名参数
      const phAccessHelper = photoAccessHelper.getPhotoAccessHelper(this.context);
      const fileName = localPath.substring(localPath.lastIndexOf('/') + 1);
      const dotIndex = fileName.lastIndexOf('.');
      let safeTitle = dotIndex > 0 ? fileName.substring(0, dotIndex) : fileName;
      const extension = dotIndex > 0 ? fileName.substring(dotIndex + 1) : 'jpg';
      logger.info(`[SaveDebug] 文件名: ${fileName}, 标题: ${safeTitle}, 后缀: ${extension}`);
      // FANBOX 附件：按扩展名分流相册类型（mp4 入视频相册）；
      // 非媒体类型（zip/psd 等）相册无对应类型，改走文档选择器另存（沙箱拷贝）
      let galleryPhotoType = photoAccessHelper.PhotoType.IMAGE;
      if (this.isFanboxFileRecord(record)) {
        const mediaType = DownloadsViewModel.mediaPhotoType(extension);
        if (mediaType === null) {
          logger.info(`fanbox file is not media type (${extension}), save via document picker: ${record.task_id}`);
          await this.saveFanboxFileToDocuments(record);
          return;
        }
        galleryPhotoType = mediaType;
      }
      // 系统媒体库 CheckTitleCompatible 黑名单字符：. \ / : * ? " ' ` < > | { } [ ]，命中会导致保存弹窗静默自毁（Promise 永不结算）
      safeTitle = safeTitle.replace(/[.\\/:*?"'`<>|{}[\]]/g, '_');
      // 生成 URI
      const srcUri = fileUri.getUriFromPath(localPath);
      logger.info(`[SaveDebug] >>> 生成的系统 URI: ${srcUri} <<<`);
      // 调起保存弹窗
      logger.info(`[SaveDebug] 准备调起 showAssetsCreationDialog...`);
      let desFileUris = await phAccessHelper.showAssetsCreationDialog(
        [srcUri],
        [{ title: safeTitle, fileNameExtension: extension, photoType: galleryPhotoType, subtype: photoAccessHelper.PhotoSubtype.DEFAULT }]
      );
      logger.info(`[SaveDebug] 弹窗返回结果: ${JSON.stringify(desFileUris)}`);
      // 拷贝逻辑
      if (desFileUris && desFileUris.length > 0) {
        const destUri = desFileUris[0];
        logger.info(`[SaveDebug] 目标相册 URI: ${destUri}, 开始拷贝...`);
        const srcFd = fs.openSync(localPath, fs.OpenMode.READ_ONLY);
        const destFd = await fs.open(destUri, fs.OpenMode.WRITE_ONLY);
        await fs.copyFile(srcFd.fd, destFd.fd);
        fs.closeSync(srcFd);
        await fs.close(destFd.fd);
        logger.info(`[SaveDebug] 拷贝成功，准备删除沙箱文件`);
        // 先持久化已保存标记再删文件：即使删除失败/应用被杀，下次启动也会按标记补删沙箱文件
        if (this.context) {
          try {
            await getDownloadRecordTable(this.context).updateSavedToGallery(record.task_id, true);
          } catch (e) {
            logger.warn(`persist savedToGallery failed: ${record.task_id}`, e);
          }
        }
        record.savedToGallery = true;
        await this.deleteFile(localPath);
        toastUtil.showToast({ message: $r('app.string.save_success', title) });
      } else {
        // 用户点击取消，或者弹窗莫名返回空数组
        logger.warn(`[SaveDebug] 弹窗返回为空，大概率是用户取消了保存`);
      }
    } catch (e) {
      // 抛异常，非用户取消
      logger.error(`[SaveDebug] ❌ 发生异常！错误码: ${e.code}, 错误信息: ${e.message}`);
      logger.error(`[SaveDebug] 完整错误堆栈: ${JSON.stringify(e)}`);
    }
  }

  private async removeTask(task: DownloadRecordInfo) {
    if (!this.context) return;
    const db = getDownloadRecordTable(this.context);
    // 在途直连任务：标记取消，结果到达后丢弃
    if (this.isDirectTaskId(task.task_id) && this.directRunning.has(task.task_id)) {
      this.directCancelled.add(task.task_id);
    }
    // 直连任务：撤销通知栏通知
    if (this.isDirectTaskId(task.task_id)) {
      await downloadNotifier.cancel(task.task_id);
    }
    // 遗留系统任务清理（direct-/novel- 等应用内 ID 必然抛错，静默忽略）
    try { await request.agent.remove(task.task_id); } catch (e) { /* ignore */ }
    // 小说正文缓存与离线阅读共用（novel_cache），仅删记录不删文件；
    // 本书资产目录（{id}.assets 插图/表情/封面字节）随记录释放
    if (this.isNovelRecord(task)) {
      try {
        const assetDir = `${this.context.filesDir}/novel_cache/${task.illust_id}.assets`;
        if (fs.accessSync(assetDir)) {
          await fs.rmdir(assetDir);
        }
      } catch (e) {
        logger.warn(`remove novel assets failed: ${e}`);
      }
    } else {
      await this.deleteFile(task.filePath);
    }
    if (task.id) await db.deleteByID(task.id);
    this.tasks = this.tasks.filter(f => f.task_id !== task.task_id);
  }

  private async deleteFile(filePath: string | undefined) {
    if (!filePath) return;
    try {
      if (fs.accessSync(filePath)) await fs.unlink(filePath);
    } catch (e) {
      logger.warn("Delete file failed", e);
    }
  }

  /**
   * 从 URL 中提取分 P 索引
   * 例如: https://.../xxx_p0.jpg -> 0, https://.../xxx_p12.jpg -> 12
   */
  private getPageFromUrl(url: string): number {
    const pageMatch = url.match(/_p(\d+)/);
    return pageMatch ? parseInt(pageMatch[1]) : 0;
  }

  /**
   * @param ids 待删除的任务ID列表
   * 底层辅助函数：根据 任务ID 列表批量删除任务
   * 负责删文件、删数据库、更新内存列表
   */
  private async batchDeleteTasksByIds(ids: string[]) {
    if (ids.length === 0) return;

    logger.info(`batchDeleteTasksByIds: 开始批量删除 ${ids.length} 个任务`);

    for (const id of ids) {
      const task = this.tasks.find(d => d.task_id === id);
      if (task) {
        try {
          // 复用单条删除（里面包含了删系统任务、删文件、删DB、更新 this.tasks）
          await this.removeTask(task);
        } catch (e) {
          logger.error(`batchDeleteTasksByIds: 删除任务失败 id: ${id}, err:${JSON.stringify(e)}`);
        }
      }
    }
  }

  /**
   * 执行实际的下载任务创建逻辑
   * 统一走应用内直连下载器（DirectHttp 按网络模式自动路由会话：
   * ECH/COMPAT+pximg 走 SNI-less 直连，PROXY 走代理会话，标准模式/镜像图床走系统网络会话）
   */
  private async _createDownloadTask(context: common.Context, illustInfo: PixivIllust, rawUrl: string, pageIndex: number, silent: boolean = false, workType: string = 'illust') {
    if (!this.downloadDir) await this.initDownLoad(context);
    const db = getDownloadRecordTable(context);
    // 配置了自定义图床源时改写 URL
    const url = appSettings.picture_source === DEFAULT_IMAGE_HOST
      ? rawUrl : ImageUtils.rewriteImageUrl(rawUrl, appSettings.picture_source);
    const fileName = this._generateSafeFileName(illustInfo, url);
    const filePath = `${this.downloadDir}/${fileName}`;
    // 模板含 '/' 时先建子目录（按作者/系列归目录）
    this.ensureParentDir(filePath);

    try {
      await this._createDirectTask(db, illustInfo, url, pageIndex, filePath, silent, workType);
    } catch (e) {
      logger.error("Add Task Error", e);
    }
  }

  /**
   * 创建应用内直连下载任务
   * 复用同一套 DownloadRecordInfo 记录与状态枚举，UI/数据库无感知
   */
  private async _createDirectTask(
    db: DownloadRecordTable,
    illustInfo: PixivIllust,
    url: string,
    pageIndex: number,
    filePath: string,
    silent: boolean = false,
    workType: string = 'illust'
  ) {
    const record = new DownloadRecordInfo();
    record.task_id = `${DIRECT_TASK_PREFIX}${Date.now()}-${Math.floor(Math.random() * 100000)}`;
    record.illust_id = illustInfo.id;
    record.work_type = workType;
    record.source_mode = appSettings.app_mode === AppMode.NOVEL ? 'novel' : '';
    record.page = pageIndex;
    record.title = illustInfo.title;
    record.artistName = illustInfo.user?.name;
    record.artist_avatar = illustInfo.user?.profile_image_urls?.medium;
    record.thumbnail = illustInfo.image_urls?.medium || illustInfo.image_urls?.large;
    record.filePath = filePath;
    record.url = url;
    record.status = request.agent.State.INITIALIZED;
    record.progress = 0;
    record.create_time = Date.now();

    await db.insert(record);
    this.tasks.unshift(record);
    if (!silent) {
      toastUtil.showToast({ message: $r('app.string.download_now', illustInfo.title) });
    }
    logger.info(`direct download task created: ${record.task_id} -> ${url}`);

    await this.tryRunDirectTask(record);
  }

  /**
   * 重复下载确认弹窗：确认后删除旧记录（含在途取消/沙箱清理），返回是否继续重新下载
   * FANBOX 图片/附件任务共用（无 illust_id，URL 即唯一键）
   */
  private async confirmAndRemoveDuplicate(existing: DownloadRecordInfo): Promise<boolean> {
    const statusMsg = existing.status === request.agent.State.COMPLETED
      ? '该内容已下载过'
      : '该内容已在下载列表中';
    const shouldContinue = await new Promise<boolean>((resolve) => {
      toastUtil.showAlertDialog({
        title: '重复提示',
        message: `${statusMsg}：「${existing.title || '未命名'}」，是否重新下载？`,
        alignment: DialogAlignment.Center,
        primaryButton: {
          value: '重新下载',
          fontColor: PixState.currentThemeColor,
          action: () => resolve(true)
        },
        secondaryButton: {
          value: '取消',
          fontColor: PixState.currentThemeColor,
          action: () => resolve(false)
        }
      });
    });
    if (!shouldContinue) return false;

    try {
      await request.agent.remove(existing.task_id);
    } catch (e) { /* 忽略任务不存在（含 direct- 前缀的应用内任务） */ }
    // 在途直连任务同步标记取消，防止完成后写入已删除的记录
    if (this.isDirectTaskId(existing.task_id) && this.directRunning.has(existing.task_id)) {
      this.directCancelled.add(existing.task_id);
    }
    await this.deleteFile(existing.filePath);
    if (existing.id && this.context !== null) {
      await getDownloadRecordTable(this.context).deleteByID(existing.id);
    }
    this.tasks = this.tasks.filter(t => t.task_id !== existing.task_id);
    return true;
  }

  /**
   * 添加 FANBOX 图片下载任务（FANBOX 模式大图查看器触发，FANBOX 仅图片可下载）
   * 按 URL 查重；referer 走 fanbox.cc（runDirectDownload 按记录 work_type 路由）
   * postId/creatorId 记录图片来源，供下载列表跳转投稿/创作者详情
   */
  async addFanboxImageTask(context: common.Context, url: string, title: string, creatorName: string,
    postId: string = '', creatorId: string = '') {
    if (!this.context) this.context = context;
    if (!this.downloadDir) await this.initDownLoad(context);

    // 按 URL 查重（FANBOX 图片无 illust_id，URL 即唯一键）
    const existing = this.tasks.find(t => this.isFanboxRecord(t) && t.url === url);
    if (existing && !(await this.confirmAndRemoveDuplicate(existing))) return;

    const record = new DownloadRecordInfo();
    record.task_id = `${DIRECT_TASK_PREFIX}${Date.now()}-${Math.floor(Math.random() * 100000)}`;
    record.illust_id = 0;
    record.page = 0;
    record.work_type = 'fanbox';
    record.title = title.length > 0 ? title : (creatorName.length > 0 ? creatorName
      : toastUtil.getResourceString($r('app.string.fanbox_image')));
    record.artistName = creatorName;
    record.thumbnail = url;
    record.filePath = `${this.downloadDir}/${this.generateFanboxFileName(url, title)}`;
    record.url = url;
    record.fanbox_post_id = postId;
    record.fanbox_creator_id = creatorId;
    record.status = request.agent.State.INITIALIZED;
    record.progress = 0;
    record.create_time = Date.now();

    await getDownloadRecordTable(this.context).insert(record);
    this.tasks.unshift(record);
    toastUtil.showToast({ message: $r('app.string.download_now', record.title) });
    logger.info(`fanbox image download task created: ${record.task_id} -> ${url}`);

    await this.tryRunDirectTask(record);
  }

  /**
   * 添加 FANBOX 附件文件下载任务（投稿正文 file 块触发，进下载管理带进度）：
   * 按 URL 查重；媒体类型（图/视频）完成后弹相册保存，
   * 其余类型（zip/psd 等）留在沙箱由下载列表「保存」按钮走文档选择器
   */
  async addFanboxFileTask(context: common.Context, url: string, fileName: string, title: string,
    creatorName: string, postId: string = '', creatorId: string = '') {
    if (!this.context) this.context = context;
    if (!this.downloadDir) await this.initDownLoad(context);

    // 按 URL 查重（附件无 illust_id，URL 即唯一键）
    const existing = this.tasks.find(t => this.isFanboxRecord(t) && t.url === url);
    if (existing && !(await this.confirmAndRemoveDuplicate(existing))) return;

    const record = new DownloadRecordInfo();
    record.task_id = `${DIRECT_TASK_PREFIX}${Date.now()}-${Math.floor(Math.random() * 100000)}`;
    record.illust_id = 0;
    record.page = 0;
    record.work_type = 'fanbox_file';
    record.title = fileName.length > 0 ? fileName : (title.length > 0 ? title : creatorName);
    record.artistName = creatorName;
    record.thumbnail = '';
    record.filePath = `${this.downloadDir}/${this.generateFanboxAttachmentFileName(fileName, url)}`;
    record.url = url;
    record.fanbox_post_id = postId;
    record.fanbox_creator_id = creatorId;
    record.status = request.agent.State.INITIALIZED;
    record.progress = 0;
    record.create_time = Date.now();

    await getDownloadRecordTable(this.context).insert(record);
    this.tasks.unshift(record);
    toastUtil.showToast({ message: $r('app.string.download_now', record.title) });
    logger.info(`fanbox file download task created: ${record.task_id} -> ${url}`);

    await this.tryRunDirectTask(record);
  }

  /** FANBOX 图片文件名：标题 + 时间戳防撞（URL 尾段多为无意义哈希） */
  private generateFanboxFileName(url: string, title: string): string {
    const rawName = url.substring(url.lastIndexOf('/') + 1).split('?')[0];
    const dot = rawName.lastIndexOf('.');
    let ext = dot > 0 ? rawName.substring(dot + 1).toLowerCase() : 'jpg';
    if (!/^[a-z0-9]{2,5}$/.test(ext)) {
      ext = 'jpg';
    }
    const safeTitle = DownloadsViewModel.sanitizeSegment(title || 'fanbox');
    return `${safeTitle}_${Date.now()}.${ext}`;
  }

  /** FANBOX 附件文件名：优先附件原始文件名（URL 尾段多为无意义哈希），时间戳防撞，后缀非法兜底 bin */
  private generateFanboxAttachmentFileName(fileName: string, url: string): string {
    const rawName = fileName.length > 0 ? fileName : url.substring(url.lastIndexOf('/') + 1).split('?')[0];
    const dot = rawName.lastIndexOf('.');
    const base = DownloadsViewModel.sanitizeSegment(dot > 0 ? rawName.substring(0, dot) : rawName);
    let ext = dot > 0 ? rawName.substring(dot + 1).toLowerCase() : 'bin';
    if (!/^[a-z0-9]{2,5}$/.test(ext)) {
      ext = 'bin';
    }
    return `${base.length > 0 ? base : 'fanbox_file'}_${Date.now()}.${ext}`;
  }

  /**
   * 尝试启动直连任务：并发额度与系统下载任务共享（max_download_count）
   * 有空位时立即启动（不 await 下载完成），否则留在 INITIALIZED 等待补位调度
   */
  private async tryRunDirectTask(record: DownloadRecordInfo): Promise<boolean> {
    if (this.directRunning.has(record.task_id)) return false;
    if (!record.url || !record.filePath) return false;
    if (this.directRunning.size >= Number(appSettings.max_download_count)) {
      return false;
    }
    this.directRunning.add(record.task_id);
    record.status = request.agent.State.RUNNING;
    // 直连恢复/重启即整包重下：进度必须归零，否则残留高进度会挡住 pct > record.progress 守卫，
    // 造成 UI 与通知双双卡死（实测事故：暂停于 99% 后恢复，进度全程不再更新）
    record.progress = 0;
    // 重置通知状态（重启/恢复场景解除收尾守卫）并发布 0% 进度（首次触发通知授权弹窗；被拒后静默降级）
    downloadNotifier.reset(record.task_id);
    this.notifyDirectProgress(record, 0, 0, -1);
    this.runDirectDownload(record); // 后台执行，结束时自行收尾并触发补位
    return true;
  }

  /**
   * 直连下载执行体：
   * 先探测总大小（Range: bytes=0-0），超过分段阈值走 Range 分段并发下载
   * （GFW 对该链路按单连接限速 ~40KB/s，多连接聚合带宽且分块失败可独立重试），
   * 小文件/探测失败则单请求全量拉取。
   */
  private async runDirectDownload(record: DownloadRecordInfo) {
    const taskId = record.task_id;
    // FANBOX 图床必须带 fanbox.cc referer（无 referer 403），pixiv 图床同理
    const downloadReferer = this.isFanboxRecord(record) ? 'https://www.fanbox.cc' : 'https://www.pixiv.net/';
    try {
      // 1. 探测总大小（Content-Range: bytes 0-0/TOTAL）
      let totalSize = -1;
      try {
        const probe = await pixiv.fetchRange(record.url, 0, 0, downloadReferer, undefined,
          (): boolean => this.directCancelled.has(taskId));
        if (this.directCancelled.has(taskId)) {
          logger.info(`direct download cancelled, discard result: ${taskId}`);
          return;
        }
        totalSize = probe.totalSize;
        logger.info(`direct download probe: ${taskId}, total ${totalSize} bytes`);
      } catch (e) {
        logger.warn(`direct download probe failed, fallback to single fetch: ${taskId}`, e);
      }

      // 2. 按大小分流
      if (totalSize > DIRECT_CHUNK_SIZE) {
        await this.runChunkedDirectDownload(record, totalSize, downloadReferer);
      } else {
        // 小文件或探测失败：开放区间一次性拉取（bytes=0-，兼容忽略 Range 的服务器）
        const res = await pixiv.fetchRange(record.url, 0, -1, downloadReferer, (received: number): void => {
          // 字节级进度：单请求路径没有分块完成事件，靠接收回调驱动进度
          if (totalSize > 0) {
            const pct = Math.min(99, Math.floor((received / totalSize) * 100));
            if (pct > record.progress) {
              record.progress = pct;
              this.notifyDirectProgress(record, pct, received, totalSize);
              this.persistProgressThrottled(record);
            }
          }
        }, (): boolean => this.directCancelled.has(taskId));
        if (this.directCancelled.has(taskId)) {
          logger.info(`direct download cancelled, discard result: ${taskId}`);
          return;
        }
        if (res.body.byteLength === 0) {
          throw new Error('empty response body');
        }
        this.writeDirectFile(record.filePath, res.body);
        logger.info(`direct download finished(single): ${taskId}, ${res.body.byteLength} bytes`);
      }

      if (this.directCancelled.has(taskId)) {
        logger.info(`direct download cancelled, discard result: ${taskId}`);
        return;
      }
      // 通知栏先行置为已完成：文件已落盘即算下载完成，
      // onTaskCompleted 内的相册保存弹窗会阻塞等待用户操作，不应拖住通知
      this.notifyDirectFinished(record, true);
      await this.onTaskCompleted(record);
    } catch (e) {
      if (!this.directCancelled.has(taskId)) {
        record.status = request.agent.State.FAILED;
        await this.persistStatus(taskId, request.agent.State.FAILED);
        logger.error(`direct download failed: ${taskId}`, e);
        toastUtil.showToast({ message: `「${record.title || '未命名'}」下载失败` });
        this.notifyDirectFinished(record, false);
      }
    } finally {
      this.directRunning.delete(taskId);
      this.directCancelled.delete(taskId);
      this.TryRunNextTask();
    }
  }

  /**
   * Range 分段并发下载：多个 worker 从共享游标领取分块，按偏移写盘，
   * 单块失败独立重试 3 次，任一块最终失败则整体失败（JS 单线程，游标自增无竞态）。
   * 进度为字节级：已完成分块 + 各 worker 在途已收字节聚合（destination 流式回调驱动），
   * 单调递增防止在途回调乱序导致进度回退。
   */
  private async runChunkedDirectDownload(record: DownloadRecordInfo, totalSize: number, referer: string) {
    const taskId = record.task_id;
    const chunkCount = Math.ceil(totalSize / DIRECT_CHUNK_SIZE);
    let fd: fs.File;
    try {
      fd = fs.openSync(record.filePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    } catch (e) {
      logger.error(`runChunkedDirectDownload: open ${record.filePath} failed: ${JSON.stringify(e)}`);
      throw e as Error;
    }
    let nextChunk = 0;
    let doneBytes = 0;
    let failed = false;
    let firstError: Error | undefined = undefined;
    // 各 worker 当前在途分块的已收字节数（重试时清零重计）
    const inFlight: number[] = new Array<number>(DIRECT_CHUNK_CONCURRENCY).fill(0);
    const refreshProgress = (): void => {
      let inflight = 0;
      for (let i = 0; i < inFlight.length; i++) {
        inflight += inFlight[i];
      }
      const received = doneBytes + inflight;
      const pct = Math.min(99, Math.floor((received / totalSize) * 100));
      if (pct > record.progress) {
        record.progress = pct;
        this.notifyDirectProgress(record, pct, received, totalSize);
        this.persistProgressThrottled(record);
      }
    };

    const worker = async (w: number): Promise<void> => {
      while (!failed) {
        if (this.directCancelled.has(taskId)) {
          return;
        }
        const idx = nextChunk;
        nextChunk += 1;
        if (idx >= chunkCount) {
          return;
        }

        const start = idx * DIRECT_CHUNK_SIZE;
        const end = Math.min(start + DIRECT_CHUNK_SIZE, totalSize) - 1;
        const expect = end - start + 1;
        // 分块级重试（链路 RST 是常态，小块重试代价低）
        for (let attempt = 0; attempt <= 2; attempt++) {
          if (this.directCancelled.has(taskId)) {
            return;
          }
          try {
            inFlight[w] = 0;
            const res = await pixiv.fetchRange(record.url, start, end, referer, (received: number): void => {
              if (received > 0) {
                inFlight[w] = received;
                refreshProgress();
              }
            }, (): boolean => this.directCancelled.has(taskId), w);
            if (this.directCancelled.has(taskId)) {
              return;
            }
            if (res.body.byteLength !== expect) {
              throw new Error(`chunk ${idx} size mismatch: ${res.body.byteLength} != ${expect}`);
            }
            fs.writeSync(fd.fd, res.body, { offset: start, length: expect });
            inFlight[w] = 0;
            doneBytes += expect;
            refreshProgress();
            break;
          } catch (e) {
            if (this.directCancelled.has(taskId)) {
              return;
            }
            inFlight[w] = 0;
            if (attempt === 2) {
              failed = true;
              firstError = e instanceof Error ? e : new Error(JSON.stringify(e));
              logger.error(`direct chunk ${idx} failed after retries: ${taskId}`, e);
              return;
            }
            logger.warn(`direct chunk ${idx} attempt ${attempt} failed, retrying: ${taskId}`);
            await new Promise<void>((resolve) => setTimeout(resolve, 1000 * (attempt + 1)));
          }
        }
      }
    };

    try {
      const workers: Promise<void>[] = [];
      for (let w = 0; w < DIRECT_CHUNK_CONCURRENCY; w++) {
        workers.push(worker(w));
      }
      await Promise.all(workers);
    } finally {
      try {
        fs.closeSync(fd);
      } catch (e) {
        logger.warn(`runChunkedDirectDownload: close fd failed: ${JSON.stringify(e)}`);
      }
    }

    if (failed) {
      throw firstError ?? new Error('chunked download failed');
    }
    record.progress = 100;
    logger.info(`direct download finished(chunked): ${taskId}, ${totalSize} bytes, ${chunkCount} chunks`);
  }

  /** 整包写盘（小文件路径复用） */
  private writeDirectFile(filePath: string, bytes: ArrayBuffer) {
    let fd: fs.File;
    try {
      fd = fs.openSync(filePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    } catch (e) {
      logger.error(`writeDirectFile: open ${filePath} failed: ${JSON.stringify(e)}`);
      throw e as Error;
    }
    try {
      fs.writeSync(fd.fd, bytes);
    } catch (e) {
      logger.error(`writeDirectFile: write ${filePath} failed: ${JSON.stringify(e)}`);
      throw e as Error;
    } finally {
      try {
        fs.closeSync(fd);
      } catch (e) {
        logger.warn(`writeDirectFile: close fd failed: ${JSON.stringify(e)}`);
      }
    }
  }

  /** 确保文件路径的父目录存在（模板含 '/' 时按作者/系列归子目录） */
  private ensureParentDir(filePath: string): void {
    const idx = filePath.lastIndexOf('/');
    if (idx <= 0) return;
    const dir = filePath.substring(0, idx);
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true);
    }
  }

  /** 清洗单段文件名（保留空格，去文件系统非法字符） */
  private static sanitizeSegment(text: string): string {
    return text
      .replace(/[\\/:*?"<>|.]+/g, '_')
      .trim()
      .replace(/\s+/g, ' ')
      .replace(/^_|_$/g, '');
  }

  /** 生成文件名（模板支持 '/' 子目录、{part:N} 页码补零、{tag}/{tags} 标签、{series} 系列） */
  private _generateSafeFileName(illustInfo: PixivIllust, url: string): string {
    // 获取后缀名
    const extension = url.split('.').pop() || 'jpg';
    // 只提取页码数字部分（如 _p0 → "0"，_p12 → "12"）
    const pageMatch = url.match(/_p(\d+)/);

    // 提取并安全化各个字段
    const safeIllustId = `${illustInfo.id}`;
    const safePart = pageMatch ? pageMatch[1] : '0'; // 纯数字，单图默认 "0"
    const safeUid = `${illustInfo.user?.id || '0'}`;

    const sanitize = DownloadsViewModel.sanitizeSegment;
    // 安全过滤：去除非法字符和点号，保留空格
    const safeTitle = sanitize(illustInfo.title || 'Untitled');
    const safeUserName = sanitize(illustInfo.user?.name || 'Pixiv');
    // 标签：{tag} 取第一个；{tags} 取前 5 个用 '-' 连接（防路径超长）
    const tagNames: string[] = (illustInfo.tags || [])
      .map((t: PixivTag) => sanitize(t.name))
      .filter((n: string) => n.length > 0);
    const safeTag = tagNames.length > 0 ? tagNames[0] : 'Pixiv';
    const safeTags = tagNames.length > 0 ? tagNames.slice(0, 5).join('-') : 'Pixiv';
    const safeSeries = sanitize(illustInfo.series?.title || '');

    // 读取模板，为空则使用默认模板
    const template = appSettings.file_name.trim() || '{illust_id}_p{part}_{title}_{user_name}';

    // {part:N} 页码补零（N 位，不足补 0）
    let replaced = template;
    const padMatch = replaced.match(/\{part:(\d+)\}/);
    if (padMatch) {
      const digits = Number(padMatch[1]);
      replaced = replaced.replace(/\{part:(\d+)\}/g, safePart.padStart(digits, '0'));
    }

    // 执行占位符替换
    let fileName = replaced
      .replace(/{illust_id}/g, safeIllustId)
      .replace(/{part}/g, safePart)
      .replace(/{title}/g, safeTitle)
      .replace(/{user_name}/g, safeUserName)
      .replace(/{uid}/g, safeUid)
      .replace(/{tag}/g, safeTag)
      .replace(/{tags}/g, safeTags)
      .replace(/{series}/g, safeSeries);

    // 子目录支持：'/' 分段，丢弃空段与 '.'/'..' 段，逐段清洗防路径穿越
    const segments = fileName.split('/')
      .map((s: string) => DownloadsViewModel.sanitizeSegment(s))
      .filter((s: string) => s.length > 0 && s !== '_');
    fileName = segments.join('/');

    // 兜底防错（防止用户在设置页瞎填一堆非法字符导致替换完为空）
    if (!fileName || fileName.trim() === '') {
      fileName = `pixiv_${safeIllustId}_p${safePart}`;
    }

    return `${fileName}.${extension}`;
  }

}

export const downloaderVM = new DownloadsViewModel();
