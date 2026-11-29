import { Column } from "../utils/database/decorator/Decorators";

/**
 * 小说书签/书摘（分页阅读模式）：
 * 记录段落级精确位置（domPos 'p2:段下标:段内字符'）+ 摘录文本，供书签列表跳转回读。
 */
export default class NovelBookmarkInfo {
  @Column({ name: 'id', type: 'INTEGER', isPrimaryKey: true, autoIncrement: true })
  id: number | null = null;

  // 所属小说 ID
  @Column({ name: 'novel_id', type: 'INTEGER', notNull: true })
  novelId: number = 0;

  // 段落下标
  @Column({ name: 'para_index', type: 'INTEGER' })
  paraIndex: number = 0;

  // 段内字符偏移
  @Column({ name: 'char_offset', type: 'INTEGER' })
  charOffset: number = 0;

  // 精确位置串（'p2:段下标:段内字符'，与 novel_history.reading_position 同格式）
  @Column({ name: 'dom_pos', type: 'TEXT' })
  domPos: string = '';

  // 书摘内容（添加时当前页可见文本，截断至 80 字）
  @Column({ name: 'excerpt', type: 'TEXT' })
  excerpt: string = '';

  // 小说标题（书签列表显示用）
  @Column({ name: 'novel_title', type: 'TEXT' })
  novelTitle: string = '';

  // 创建时间戳
  @Column({ name: 'created_at', type: 'INTEGER', notNull: true })
  createdAt: number = 0;
}
