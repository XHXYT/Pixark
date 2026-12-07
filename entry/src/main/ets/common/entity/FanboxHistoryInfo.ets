import { Column } from "../utils/database/decorator/Decorators"


/**
 * FANBOX 浏览历史记录实体类（投稿 / 创作者混合存储）
 * 独立表：FANBOX ID 与 pixiv ID 命名空间不同（复用插画历史表会撞 pid 判重），
 * 且一条历史可能是投稿也可能是创作者，用 targetType 区分
 */
@ObservedV2
export default class FanboxHistoryInfo {

  /**
   * 记录ID，数据库自增主键
   * 新增记录时设置为null，数据库会自动分配ID
   */
  @Column({
    name: 'id',
    type: 'INTEGER',
    isPrimaryKey: true,
    autoIncrement: true
  })
  id: number | null = null

  /**
   * 记录类型：post 投稿 / creator 创作者
   */
  @Column({ name: 'target_type', type: 'TEXT', notNull: true })
  targetType: string = 'post'

  /**
   * 目标 ID：投稿 postId / 创作者 creatorId
   */
  @Column({ name: 'target_id', type: 'TEXT', notNull: true })
  targetId: string = ''

  /**
   * 标题：投稿标题 / 创作者昵称
   */
  @Column({ name: 'title', type: 'TEXT' })
  title: string = ''

  /**
   * 封面图 URL：投稿封面 / 创作者头像
   */
  @Column({ name: 'cover_url', type: 'TEXT' })
  coverUrl: string = ''

  /**
   * 作者名（投稿历史显示创作者昵称用）
   */
  @Column({ name: 'user_name', type: 'TEXT' })
  userName: string = ''

  /**
   * 最后浏览时间戳
   */
  @Column({ name: 'access_time', type: 'INTEGER', notNull: true })
  accessTime: number = 0

  /**
   * 构造函数
   * @param targetType 记录类型（post / creator，必填）
   * @param targetId 目标 ID（必填）
   * @param title 标题（可选，默认空字符串）
   * @param accessTime 访问时间（可选，默认当前时间）
   */
  constructor(targetType: string, targetId: string, title: string = '', accessTime: number = Date.now()) {
    this.targetType = targetType
    this.targetId = targetId
    this.title = title
    this.accessTime = accessTime
  }

}
