import { common } from '@kit.AbilityKit';
import NovelBookmarkInfo from '../../../entity/NovelBookmarkInfo';
import AutoTable from '../AutoTable';
import { Table } from '../decorator/Decorators';

@Table({ db: 'pixiv_manager', name: 'novel_bookmark' })
export class NovelBookmarkTable extends AutoTable<NovelBookmarkInfo> {
  constructor(context: common.Context) {
    super(context, 'pixiv_manager', 'novel_bookmark');
  }

  protected getEntityClass(): Function {
    return NovelBookmarkInfo;
  }

  getColumnId(): string {
    return 'id';
  }

  getEntityId(item: NovelBookmarkInfo): number | string {
    return item.id;
  }

  /** 添加书签 */
  async addBookmark(info: NovelBookmarkInfo): Promise<void> {
    await this.insert(info);
  }

  /** 查询指定小说的书签列表，按创建时间倒序 */
  async queryByNovel(novelId: number): Promise<NovelBookmarkInfo[]> {
    const predicates = this.getPredicates().equalTo('novel_id', novelId).orderByDesc('created_at');
    return this.query(predicates);
  }

  /** 查询全部书签，按创建时间倒序（应用数据导出用） */
  async queryAll(): Promise<NovelBookmarkInfo[]> {
    const predicates = this.getPredicates().orderByDesc('created_at');
    return this.query(predicates);
  }

  /** 删除指定书签 */
  async deleteById(id: number): Promise<number> {
    const predicates = this.getPredicates().equalTo('id', id);
    return this.deleteItem(predicates);
  }

  /** 删除指定小说全部书签 */
  async deleteByNovelId(novelId: number): Promise<number> {
    const predicates = this.getPredicates().equalTo('novel_id', novelId);
    return this.deleteItem(predicates);
  }
}
