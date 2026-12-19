import ITable from './ITable';
import rdb from '@ohos.data.relationalStore';
import { common } from '@kit.AbilityKit';
import { createLogger } from '../Logger';

export type ValueType = number | string | boolean | Uint8Array;

export type ValuesBucket = {
  [key: string]: ValueType | Uint8Array | null;
};

const logger = createLogger('AbsTable');

/**
 * 数据库表抽象类，实现ITable接口，
 * 封装常用的 增、删、改、查 操作
 * 通过装饰器配置columns、类型和primary key
 */
export default abstract class AbsTable<T> implements ITable {
  protected readonly tableName;
  private readonly dbName;
  protected futureDb: Promise<rdb.RdbStore>

  constructor(dbName: string, tableName: string, context: common.Context) {
    if (!dbName.toLowerCase().endsWith('.db')) {
      dbName = dbName + '.db';
      logger.debug(`Auto append .db suffix: ${dbName}`);
    }
    this.dbName = dbName
    this.tableName = tableName
    this.futureDb = this.initDb(context)
  }

  /**
   * 获取并初始化数据库
   */
  private async initDb(context: common.Context): Promise<rdb.RdbStore> {
    logger.debug('initDb dbName=' + this.dbName + ' tableName=' + this.tableName)
    let db: rdb.RdbStore;
    try {
      db = await rdb.getRdbStore(context, {
        name: this.dbName,
        securityLevel: rdb.SecurityLevel.S1
      })
    } catch (e) {
      logger.error(`getRdbStore failed: ${JSON.stringify(e)}`)
      throw e
    }
    logger.debug('initDb db=' + db)
    await this.init(db)
    logger.debug('initDb executeSql=' + this.getCreateTableSql())
    return db
  }

  /**
   * 初始化数据库
   * @param db
   */
  protected async init(db: rdb.RdbStore): Promise<void> {
    try {
      return await db.executeSql(this.getCreateTableSql())
    } catch (e) {
      logger.error(`init executeSql failed: ${JSON.stringify(e)}`)
      throw e
    }
  }

  /**
   * 获取表名
   */
  getTableName(): string {
    return this.tableName
  }

  getPredicates() {
    return new rdb.RdbPredicates(this.tableName)
  }

  abstract getColumnId(): string

  abstract getTableColumns(): string[]

  abstract getCreateTableSql(): string

  bindToValuesBucket(bucket: ValuesBucket, item: T) {
    this.getTableColumns().forEach((col) => {
      bucket[col] = item[col]
    })
  }

  abstract createItem(cursor: rdb.ResultSet): T;

  abstract getEntityId(item: T): ValueType;

  /**
   * 清空表
   */
  async clearTable(): Promise<void> {
    let db = await this.futureDb
    try {
      db.beginTransaction()
      await db.executeSql("delete from " + this.tableName)
      await db.executeSql("update sqlite_sequence SET seq = 0 where name ='" + this.tableName + "'")
      db.commit()
    } catch (e) {
      logger.error(`clearTable failed: ${JSON.stringify(e)}`)
      try {
        db.rollBack()
      } catch (rollError) {
        logger.error(`rollBack failed: ${JSON.stringify(rollError)}`)
      }
    }
  }

  /**
   * 在本表所属数据库连接上执行事务（work 抛错则回滚并重新抛出）
   */
  async runInTransaction(work: () => Promise<void>): Promise<void> {
    const db = await this.futureDb
    db.beginTransaction()
    try {
      await work()
      db.commit()
    } catch (e) {
      try {
        db.rollBack()
      } catch (rollbackError) {
        logger.error(`runInTransaction rollBack failed: ${JSON.stringify(rollbackError)}`)
      }
      logger.error(`runInTransaction failed, rolled back: ${JSON.stringify(e)}`)
      throw e
    }
  }

  /**
   * 插入数据
   * @param item
   */
  async insert(item: T): Promise<number> {
    let bucket = {}
    this.bindToValuesBucket(bucket, item)

    let db = await this.futureDb
    try {
      return await db.insert(this.tableName, bucket)
    } catch (e) {
      logger.error(`insert failed: ${JSON.stringify(e)}`)
      throw e
    }
  }

  /**
   * 删除数据
   * @param item
   */
  async delete(item: T): Promise<number> {
    let predicates = this.getPredicates()
      .equalTo(this.getColumnId(), this.getEntityId(item))
    return this.deleteItem(predicates)
  }

  async deleteItems(...items: T[]): Promise<number[]> {
    if (!items) {
      return []
    }
    const results: number[] = []
    for (const item of items) {
      let predicates = this.getPredicates()
        .equalTo(this.getColumnId(), this.getEntityId(item))
      results.push(await this.deleteItem(predicates))
    }
    return results
  }

  /**
   * 删除数据
   * @param item
   */
  async deleteItem(predicates: rdb.RdbPredicates): Promise<number> {
    let db = await this.futureDb
    try {
      return await db.delete(predicates)
    } catch (e) {
      logger.error(`delete failed: ${JSON.stringify(e)}`)
      throw e
    }
  }

  /**
   * 更新数据
   * @param item
   */
  async update(item: T, predicates?: rdb.RdbPredicates): Promise<number> {
    let bucket: ValuesBucket = {}
    this.bindToValuesBucket(bucket, item)
    logger.debug('update bucket=' + JSON.stringify(bucket))
    // 显式剔除主键列（主键不可更新，不依赖 SDK 对 undefined 主键字段的忽略行为）
    const idKey = this.getColumnId()
    const updateBucket: ValuesBucket = {}
    Object.keys(bucket).forEach((key: string): void => {
      if (key !== idKey) {
        updateBucket[key] = bucket[key]
      }
    })
    let db = await this.futureDb
    if (!predicates) {
      predicates = this.getPredicates().equalTo(this.getColumnId(), this.getEntityId(item))
    }
    try {
      return await db.update(updateBucket, predicates)
    } catch (e) {
      logger.error(`update failed: ${JSON.stringify(e)}`)
      throw e
    }
  }

  /**
   * 查询所有数据
   */
  async queryAll(predicates?: rdb.RdbPredicates): Promise<T[]> {
    if (!predicates) {
      predicates = this.getPredicates()
    }
    return this.query(predicates, this.getTableColumns())
  }

  /**
   * 根据条件查询数据
   * @param predicates
   * @param columns
   */
  async query(predicates: rdb.RdbPredicates, columns?: Array<string>): Promise<T[]> {
    logger.debug('queryAll')
    let db = await this.futureDb
    let resultSet: rdb.ResultSet;
    try {
      resultSet = await db.query(predicates, columns)
    } catch (e) {
      logger.error(`query failed: ${JSON.stringify(e)}`)
      throw e
    }
    let items = []
    try {
      if (resultSet.goToFirstRow()) {
        do {
          logger.debug('queryAll rowIndex = ' + resultSet.rowIndex)
          items.push(this.createItem(resultSet))
        } while (resultSet.goToNextRow())
      }
    } catch (e) {
      logger.error(`traverse resultSet failed: ${JSON.stringify(e)}`)
      throw e
    }
    logger.debug('queryAll items = ' + JSON.stringify(items))
    return items;
  }

}