import { createLogger } from '../common/utils/Logger';
import { pixiv } from '../services/PixivService';
import { PixivComment } from '../services/PixivTypes';
import { EmojiBitmapStore } from '../reader/NovelEmojiText';
import { imageCache, CachedImage } from '../services/direct/ImageCache';
import { pixivEmojiUrl, splitCommentStampRuns, StampRun } from '../common/utils/PixivEmoji';

const logger = createLogger('CommentViewModel');

/**
 * 评论 UI 模型：包装 API 原始评论对象。
 * PixivComment 是普通 interface（JSON 解析产物），对其属性的变更无法被 V2 观察体系感知，
 * 楼中楼加载状态（replies/loading/nextUrl）提取为 @Trace 字段才能驱动 UI 刷新。
 */
@ObservedV2
export class CommentItem {
  /** API 原始评论（不可变展示字段：user/comment/date/stamp/parent_comment 等） */
  raw: PixivComment;

  /** 楼中楼子评论 */
  @Trace replies: PixivComment[] = [];

  /** 子评论下一页 URL */
  @Trace repliesNextUrl: string | null = null;

  /** 子评论加载中 */
  @Trace isLoadingReplies: boolean = false;

  constructor(raw: PixivComment) {
    this.raw = raw;
  }

  /** 是否有楼中楼（API 标记或已拉取到子评论） */
  get hasReplies(): boolean {
    return this.raw.has_replies === true || this.replies.length > 0;
  }
}

@ObservedV2
export class CommentViewModel {
  // 需要评论的作品 ID
  private targetId: number = -1;
  private type: 'illust' | 'novel' = 'illust';

  // 评论列表数据
  @Trace comments: CommentItem[] = [];

  // 分页 URL
  @Trace nextUrl: string | null = null;

  // 加载状态
  @Trace isLoading: boolean = false;
  @Trace isFetchingMore: boolean = false;

  // 回复目标（为 null 表示直接评论作品）
  @Trace replyTarget: CommentItem | null = null;

  // 输入框内容
  @Trace inputText: string = '';

  /** 评论行内表情/贴图位图（key = 表情名或 stamp_url；s.pximg.net 被 SNI 阻断，统一走 imageCache 直连） */
  readonly emojiBitmaps: EmojiBitmapStore = new EmojiBitmapStore();
  /** 位图在途请求去重 */
  private readonly emojiInflight: Set<string> = new Set<string>();

  /**
   * 初始化，加载第一页评论
   */
  async init(type: 'illust' | 'novel', targetId: number) {
    this.comments = [];
    this.nextUrl = null;
    this.type = type;
    this.targetId = targetId;
    this.fetchComments(true);
  }

  /**
   * 获取评论
   * @param isRefresh 是否是下拉刷新
   */
  async fetchComments(isRefresh: boolean) {
    if (this.isLoading || this.isFetchingMore) return;

    if (isRefresh) {
      this.isLoading = true;
      this.nextUrl = null;
    } else {
      this.isFetchingMore = true;
    }

    try {
      const res = await pixiv.getComments(
        this.type,
        this.targetId,
        isRefresh ? undefined : this.nextUrl ?? undefined
      );

      if (isRefresh) {
        this.comments = res.comments.map((c: PixivComment): CommentItem => new CommentItem(c));
      } else {
        this.comments.push(...res.comments.map((c: PixivComment): CommentItem => new CommentItem(c)));
      }
      this.nextUrl = res.next_url;
      this.collectCommentStamps();
    } catch (e) {
      logger.error('fetchComments error:', e);
    } finally {
      this.isLoading = false;
      this.isFetchingMore = false;
    }
  }

  /**
   * 获取子评论 (楼中楼)
   * @param commentId 父评论 ID
   */
  async fetchCommentReplies(commentId: number) {
    const comment = this.comments.find(c => c.raw.id === commentId);
    if (!comment) return;

    // 防止重复点击重复拉取
    if (comment.isLoadingReplies) return;

    comment.isLoadingReplies = true;

    try {
      const res = await pixiv.getCommentReplies(this.type, commentId);
      comment.replies.push(...res.comments);
      comment.repliesNextUrl = res.next_url;
      this.collectCommentStamps();
    } catch (e) {
      logger.error('fetchCommentReplies error:', e);
    } finally {
      comment.isLoadingReplies = false;
    }
  }

  /**
   * 发送评论/回复
   */
  async sendComment() {
    if (this.inputText.trim().length === 0) return;

    try {
      const parentId = this.replyTarget?.raw.id;
      await pixiv.addComment(this.type, this.targetId, this.inputText, parentId);

      this.inputText = '';
      this.replyTarget = null;
      // 发送成功后刷新列表
      this.fetchComments(true);
    } catch (e) {
      logger.error('sendComment error:', e);
    }
  }

  /**
   * 设置回复目标
   */
  setReplyTarget(comment: CommentItem) {
    this.replyTarget = comment;
  }

  /**
   * 取消回复
   */
  cancelReply() {
    this.replyTarget = null;
  }

  /** 扫描全部已加载评论，预取行内表情与贴图位图 */
  private collectCommentStamps(): void {
    this.comments.forEach((item: CommentItem): void => {
      this.collectFromComment(item.raw);
      item.replies.forEach((reply: PixivComment): void => {
        this.collectFromComment(reply);
      });
    });
  }

  /** 收集单条评论涉及的位图（行内 `(name)` 表情 + stamp 贴图） */
  private collectFromComment(comment: PixivComment): void {
    splitCommentStampRuns(comment.comment).forEach((run: StampRun): void => {
      if (run.stampName !== '') {
        this.ensureEmojiBitmap(run.stampName, pixivEmojiUrl(run.stampName));
      }
    });
    if (comment.stamp !== null) {
      this.ensureEmojiBitmap(comment.stamp.stamp_url, comment.stamp.stamp_url);
    }
  }

  /** 位图入仓（去重 + 失败静默） */
  private ensureEmojiBitmap(key: string, url: string): void {
    if (url === '' || this.emojiBitmaps.has(key) || this.emojiInflight.has(key)) {
      return;
    }
    this.emojiInflight.add(key);
    imageCache.load(url, 120)
      .then((cached: CachedImage): void => {
        this.emojiBitmaps.put(key, cached.pixelMap);
        this.emojiInflight.delete(key);
      })
      .catch((e: Error): void => {
        logger.warn(`load comment stamp ${key} failed: ${e}`);
        this.emojiInflight.delete(key);
      });
  }

}
