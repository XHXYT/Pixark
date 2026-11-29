import { common } from '@kit.AbilityKit';
import NovelHistoryInfo from '../../../entity/NovelHistoryInfo';
import AutoTable from '../AutoTable';
import { Table } from '../decorator/Decorators';


@Table({ db: 'pixiv_manager', name: 'novel_history' })
export class NovelHistoryTable extends AutoTable<NovelHistoryInfo> {
  constructor(context: common.Context) {
    super(context, 'pixiv_manager', 'novel_history');
  }

  protected getEntityClass(): Function {
    return NovelHistoryInfo;
  }

  getColumnId(): string {
    return 'id';
  }

  getEntityId(item: NovelHistoryInfo): number | string {
    return item.id;
  }

  /**
   * 保存或更新浏览记录
   * 直接传入 API 返回的 novel 对象即可
   */
  async saveOrUpdate(novel: any): Promise<void> {
    const novelId = novel.id;
    // 根据 novel_id 查询是否已存在记录
    const predicates = this.getPredicates().equalTo('novel_id', novelId);
    const existingList = await this.query(predicates);
    // 构建实体数据
    const info = new NovelHistoryInfo(novel);
    if (existingList.length > 0) {
      // 已存在：更新主键和访问时间，然后执行 update
      info.id = existingList[0].id;
      info.accessTime = new Date().getTime(); // 刷新浏览时间
      // 保留已保存的阅读进度（构造函数不携带进度，防止被重置为 0）
      info.readProgress = existingList[0].readProgress;
      // 保留分页模式精确阅读位置（同上，防止被重置）
      info.readingPosition = existingList[0].readingPosition ?? '';
      await this.update(info);
    } else {
      // 不存在：直接插入
      await this.insert(info);
    }
  }

  /**
   * 仅更新阅读进度（0-100），不刷新 access_time
   */
  async updateProgress(novelId: number, progress: number): Promise<void> {
    const predicates = this.getPredicates().equalTo('novel_id', novelId);
    const existingList = await this.query(predicates);
    if (existingList.length === 0) return;
    const info = existingList[0];
    info.readProgress = progress;
    await this.update(info);
  }

  /**
   * 查询指定小说的阅读进度（无记录时返回 0）
   */
  async queryProgress(novelId: number): Promise<number> {
    const predicates = this.getPredicates().equalTo('novel_id', novelId);
    const list = await this.query(predicates);
    return list.length > 0 ? (list[0].readProgress ?? 0) : 0;
  }

  /**
   * 仅更新分页模式精确阅读位置（domPos 格式 'p2:段下标:段内字符'），不刷新 access_time
   */
  async updateReadingPosition(novelId: number, position: string): Promise<void> {
    const predicates = this.getPredicates().equalTo('novel_id', novelId);
    const existingList = await this.query(predicates);
    if (existingList.length === 0) return;
    const info = existingList[0];
    info.readingPosition = position;
    await this.update(info);
  }

  /**
   * 查询指定小说的精确阅读位置（无记录时返回空串）
   */
  async queryReadingPosition(novelId: number): Promise<string> {
    const predicates = this.getPredicates().equalTo('novel_id', novelId);
    const list = await this.query(predicates);
    return list.length > 0 ? (list[0].readingPosition ?? '') : '';
  }

  /**
   * 查询所有浏览记录，按最后浏览时间倒序
   */
  async queryAll(): Promise<NovelHistoryInfo[]> {
    let predicates = this.getPredicates().orderByDesc('access_time');
    return this.query(predicates);
  }

  /**
   * 根据标签模糊搜索历史记录
   * 利用我们存的 tagsStr 字段
   */
  async searchByTag(keyword: string, limit: number = 20): Promise<NovelHistoryInfo[]> {
    const predicates = this.getPredicates()
      .like('tags_str', `%${keyword}%`)
      .orderByDesc('access_time')
      .limitAs(limit);
    return this.query(predicates);
  }

  /**
   * 删除指定小说的浏览记录
   */
  async deleteByNovelId(novelId: number): Promise<number> {
    const predicates = this.getPredicates().equalTo('novel_id', novelId);
    return this.deleteItem(predicates);
  }

  async deleteByIds(ids: number[]): Promise<void> {
    const predicates = this.getPredicates().in('id', ids);
    await this.deleteItem(predicates);
  }

  /**
   * 清空所有浏览记录
   */
  async clearAll(): Promise<void> {
    await this.clearTable();
  }

}
