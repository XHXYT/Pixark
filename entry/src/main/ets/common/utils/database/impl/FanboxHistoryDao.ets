import { Context } from '@kit.AbilityKit';
import { Table } from '../decorator/Decorators';
import AutoTable from '../AutoTable';
import { createLogger } from '../../Logger';
import FanboxHistoryInfo from '../../../entity/FanboxHistoryInfo';

const logger = createLogger('FanboxHistoryDao');

/**
 * FANBOX 浏览历史数据访问对象（投稿 / 创作者混合表）
 * 建表由 AutoTable 构造时自动完成（CREATE TABLE IF NOT EXISTS + 缺列自动迁移）
 */
@Table({ db: 'pixiv_manager', name: 'fanbox_history' })
export class FanboxHistoryTable extends AutoTable<FanboxHistoryInfo> {
  /**
   * 构造函数
   * @param context 应用上下文，用于数据库操作
   */
  constructor(context: Context) {
    super(context, 'pixiv_manager', 'fanbox_history');
  }

  /**
   * 获取实体类类型，用于AutoTable实例化
   */
  protected getEntityClass(): Function {
    return new FanboxHistoryInfo('post', '').constructor;
  }

  /**
   * 获取主键列名
   * @returns 主键列名 'id'
   */
  getColumnId(): string {
    return 'id'
  }

  /**
   * 获取实体的主键值
   * @param item 历史记录实体对象
   * @returns 实体的主键值
   */
  getEntityId(item: FanboxHistoryInfo): number | string {
    return item.id ?? -1
  }

  /**
   * 保存或更新历史记录（按 targetType + targetId 判重）
   * 已存在则保留原 ID 并刷新浏览时间，不存在则新增
   * @param item 要保存的历史记录对象
   * @returns 操作影响的行数
   */
  async save(item: FanboxHistoryInfo): Promise<number> {
    logger.debug(`save targetType=${item.targetType} targetId=${item.targetId}`)
    const existing = await this.query(
      this.getPredicates().equalTo('target_type', item.targetType).equalTo('target_id', item.targetId)
    );
    if (existing.length > 0) {
      item.id = existing[0].id;
      return await this.update(item);
    }
    item.id = null;
    return await this.insert(item);
  }

  /**
   * 查询所有浏览记录（最后浏览时间倒序，投稿与创作者混合排列）
   */
  async queryAll(): Promise<FanboxHistoryInfo[]> {
    logger.debug('queryAll')
    return this.query(this.getPredicates().orderByDesc('access_time'));
  }

  /**
   * 根据多个ID批量删除记录（编辑模式批量删除）
   * @param ids 记录ID数组
   * @returns 删除的记录数量
   */
  async deleteByIds(ids: (number | null)[]): Promise<number> {
    logger.debug(`deleteByIds ids=${JSON.stringify(ids)}`)
    const validIds = ids.filter(id => id !== null).map(String);
    if (validIds.length === 0) return 0;
    return this.deleteItem(this.getPredicates().in('id', validIds));
  }

}
