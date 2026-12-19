import { Column } from "../utils/database/decorator/Decorators";

/**
 * 下载记录实体
 */
@ObservedV2
export default class DownloadRecordInfo {
  /**
   * 记录ID，自增主键
   */
  @Column({ name: 'id', type: 'INTEGER', isPrimaryKey: true, autoIncrement: true })
  id: number | null = null;

  /**
   * 系统下载任务的唯一标识
   */
  @Column({ name: 'task_id', type: 'TEXT', notNull: true, unique: true }) // 唯一索引，防止重复记录
  task_id: string = '';

  /**
   * Pixiv 作品 ID
   */
  @Column({ name: 'illust_id', type: 'INTEGER', notNull: true })
  illust_id: number = 0;

  /**
   * Pixiv 作品分页
   */
  @Column({ name: 'page', type: 'INTEGER' })
  page: number = 0;

  /**
   * 作品标题
   */
  @Column({ name: 'title', type: 'TEXT' })
  title: string = '';

  /**
   * 画师名字
   */
  @Column({ name: 'artist_name', type: 'TEXT' })
  artistName: string = '';

  /**
   * 画师头像 URL
   */
  @Column({ name: 'artist_avatar', type: 'TEXT' })
  artist_avatar: string = '';

  /**
   * 作品缩略图 URL (用于在列表显示)
   */
  @Column({ name: 'thumbnail', type: 'TEXT' })
  thumbnail: string = '';

  /**
   * 本地文件保存路径
   */
  @Column({ name: 'file_path', type: 'TEXT' })
  filePath: string = '';

  /**
   * 下载原图 URL
   */
  @Column({ name: 'url', type: 'TEXT' })
  url: string = '';

  /**
   * 下载状态，取值同 @ohos.request.agent 的 State 枚举（十六进制位段）：
   * INITIALIZED=0x00, WAITING=0x10, RUNNING=0x20, RETRYING=0x21, PAUSED=0x30,
   * STOPPED=0x31, COMPLETED=0x40, FAILED=0x41, REMOVED=0x50
   */
  @Trace
  @Column({ name: 'status', type: 'INTEGER', notNull: true })
  status: number = 0;

  /**
   * 下载进度（落库：节流写入，重启后据此展示上次进度）
   */
  @Trace
  @Column({ name: 'progress', type: 'INTEGER', defaultValue: 0 })
  progress: number = 0;

  /**
   * 是否已保存到系统相册（持久化字段：启动时据此补删残留的沙箱文件，
   * 避免保存中途应用被杀导致"已入相册但沙箱文件一直留存"）
   */
  @Trace
  @Column({ name: 'saved_to_gallery', type: 'BOOLEAN', defaultValue: 0 })
  savedToGallery: boolean = false;

  /**
   * 作品类型：'illust'（默认，插画/漫画/动图下载）或 'novel'（小说正文缓存）
   * 旧数据无该列，读出为 null，调用方按 'illust' 处理
   */
  @Column({ name: 'work_type', type: 'TEXT' })
  work_type: string = 'illust';

  /**
   * 小说系列 ID（小说记录用，0 = 无系列/旧数据未记录；插画恒 0）
   */
  @Column({ name: 'series_id', type: 'INTEGER' })
  series_id: number = 0;

  /**
   * 小说系列标题（小说记录用，series_id > 0 时有效）
   */
  @Column({ name: 'series_title', type: 'TEXT' })
  series_title: string = '';

  /**
   * 下载发起时的应用模式：'novel'（小说模式下下载）或 ''（插画模式/旧数据）
   * 小说模式下下载的插画据此同时显示在小说侧下载列表（带「插画」标记）
   */
  @Column({ name: 'source_mode', type: 'TEXT' })
  source_mode: string = '';

  /**
   * FANBOX 来源投稿 ID（work_type='fanbox' 时有效；空 = 非投稿来源图片/旧数据）
   * 下载管理列表据此提供跳转投稿详情按钮
   */
  @Column({ name: 'fanbox_post_id', type: 'TEXT', defaultValue: '' })
  fanbox_post_id: string = '';

  /**
   * FANBOX 来源创作者 ID（work_type='fanbox' 时有效；空 = 旧数据）
   * 下载管理列表据此提供跳转创作者详情按钮
   */
  @Column({ name: 'fanbox_creator_id', type: 'TEXT', defaultValue: '' })
  fanbox_creator_id: string = '';

  /**
   * 创建时间
   */
  @Column({ name: 'create_time', type: 'INTEGER', notNull: true })
  create_time: number = Date.now();

  constructor() {
  }
}
