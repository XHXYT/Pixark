
import AutoTable from '../AutoTable';
import { ValueType } from '../AbsTable';
import { Table } from '../decorator/Decorators';
import { common } from '@kit.AbilityKit';
import BookTagInfo from '../../../entity/BookTagInfo';

/**
 * 收藏标签表
 */
@Table({ db: 'pixiv_manager', name: 'book_tag' })
export class BookTagTable extends AutoTable<BookTagInfo> {

  constructor(context: common.Context) {
    super(context, 'pixiv_manager', 'book_tag');
  }

  // 返回实体类
  protected getEntityClass(): new (...args: any[]) => BookTagInfo {
    return BookTagInfo;
  }

  /**
   * 获取主键列名
   */
  getColumnId(): string {
    return "id"
  }

  /**
   * 获取实体ID值
   */
  getEntityId(item: BookTagInfo): ValueType {
    return item.id
  }

  /**
   * 按模式查询：使用次数倒序 + 最近使用倒序（常用的排前面）；mode 过滤插画/小说
   */
  async queryByMode(mode?: 'illust' | 'novel'): Promise<BookTagInfo[]> {
    let predicates = this.getPredicates().orderByDesc('use_count').orderByDesc('last_used_at');
    if (mode) {
      predicates = predicates.equalTo('mode', mode);
    }
    return this.query(predicates)
  }

  /**
   * 按标签名查询（可带模式过滤）
   */
  async queryByName(name: string, mode?: 'illust' | 'novel'): Promise<BookTagInfo[]> {
    let predicates = this.getPredicates().equalTo('name', name);
    if (mode) {
      predicates = predicates.and().equalTo('mode', mode);
    }
    return this.query(predicates)
  }

  /**
   * 判断标签是否已收藏（可带模式过滤）
   */
  async existsByName(name: string, mode?: 'illust' | 'novel'): Promise<boolean> {
    const results = await this.queryByName(name, mode)
    return results.length > 0
  }

  /**
   * 按标签名删除（可带模式过滤）
   */
  async deleteByName(name: string, mode?: 'illust' | 'novel'): Promise<number> {
    let predicates = this.getPredicates().equalTo('name', name);
    if (mode) {
      predicates = predicates.and().equalTo('mode', mode);
    }
    return this.deleteItem(predicates)
  }

  /**
   * 临时修复方法：给 mode 为 NULL 或空字符串的存量标签补上默认值（历史标签均来自插画详情）
   */
  async fixNullMode(): Promise<void> {
    const db = await this.futureDb;
    const sql = `UPDATE ${this.tableName} SET mode = 'illust' WHERE mode IS NULL OR mode = ''`;
    try {
      await db.executeSql(sql);
    } catch (e) {
      // 忽略：回填失败不影响功能（查询侧对 NULL 不匹配 novel 即可）
    }
  }
}
