import AutoTable from '../AutoTable';
import { ValueType } from '../AbsTable';
import { Table } from '../decorator/Decorators';
import { Context } from '@kit.AbilityKit';
import DownloadRecordInfo from '../../../entity/DownloadRecordInfo';

/**
 * 下载记录表
 */
@Table({ db: 'pixiv_manager', name: 'download_record' })
export class DownloadRecordTable extends AutoTable<DownloadRecordInfo> {

  constructor(context: Context) {
    super(context, 'pixiv_manager', 'download_record');
  }

  protected getEntityClass(): Function {
    return new DownloadRecordInfo().constructor;
  }

  getColumnId(): string {
    return "id";
  }

  getEntityId(item: DownloadRecordInfo): ValueType {
    return item.id as ValueType;
  }

  /** 高频查询字段索引：按作品+分P 查重 */
  protected getIndexColumns(): string[][] {
    return [['illust_id', 'page']]
  }

  /**
   * 根据系统任务ID查询记录
   * (用于系统回调时更新数据库)
   */
  async queryByTaskId(task_id: string): Promise<DownloadRecordInfo | null> {
    const results = await this.query(this.getPredicates().equalTo('task_id', task_id));
    return results.length > 0 ? results[0] : null;
  }

  /**
   * 根据作品ID和分P查询记录
   * 这是核心的查重接口，用于判断是否下载过
   */
  async queryByIllustAndPage(illust_id: number, page: number): Promise<DownloadRecordInfo | null> {
    const predicates = this.getPredicates()
      .equalTo('illust_id', illust_id)
      .equalTo('page', page);

    // 只要查到一条就算存在
    const results = await this.query(predicates);
    return results.length > 0 ? results[0] : null;
  }

  /**
   * 查询某个作品下的所有分P记录
   */
  async queryByIllustId(illust_id: number): Promise<DownloadRecordInfo[]> {
    return this.query(this.getPredicates().equalTo('illust_id', illust_id));
  }

  /**
   * 查询所有记录，按创建时间倒序
   */
  async queryAllDesc(): Promise<DownloadRecordInfo[]> {
    return this.query(this.getPredicates().orderByDesc('create_time'));
  }

  /**
   * 根据状态查询
   */
  async queryByStatus(status: number): Promise<DownloadRecordInfo[]> {
    return this.query(this.getPredicates().equalTo('status', status).orderByDesc('create_time'));
  }

  /**
   * 更新下载状态
   */
  async updateStatus(task_id: string, status: number): Promise<number> {
    const record = await this.queryByTaskId(task_id);
    if (record) {
      record.status = status;
      return this.update(record);
    }
    return -1;
  }

  /**
   * 更新下载进度（节流写入入口）
   */
  async updateProgress(task_id: string, progress: number): Promise<number> {
    const record = await this.queryByTaskId(task_id);
    if (record) {
      record.progress = progress;
      return this.update(record);
    }
    return -1;
  }

  /**
   * 更新相册保存标记（保存成功后立即落库，沙箱文件删除失败时可依此补删）
   */
  async updateSavedToGallery(task_id: string, saved: boolean): Promise<number> {
    const record = await this.queryByTaskId(task_id);
    if (record) {
      record.savedToGallery = saved;
      return this.update(record);
    }
    return -1;
  }

  /**
   * 删除指定关键词的历史记录
   */
  async deleteByID(id: number): Promise<number> {
    return this.deleteItem(this.getPredicates().equalTo('id', id))
  }

}

// 导出单例，方便在 ViewModel 中调用
let downloadRecordTable: DownloadRecordTable | null = null;

export const getDownloadRecordTable = (context: Context): DownloadRecordTable => {
  if (!downloadRecordTable) {
    downloadRecordTable = new DownloadRecordTable(context);
  }
  return downloadRecordTable;
};
