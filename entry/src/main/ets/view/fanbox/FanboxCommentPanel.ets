import { PixState } from '../../entryability/AppState';
import { PixivImageComponent } from '../../components/PixivImage';
import { fanboxService, FanboxApiError } from '../../services/fanbox/FanboxService';
import { FanboxCommentItem } from '../../services/fanbox/FanboxModels';
import { toastUtil } from '../../common/utils/ToastUtils';
import { createLogger } from '../../common/utils/Logger';

const logger = createLogger('FanboxCommentPanel');

/**
 * FANBOX 投稿评论面板（半屏 Sheet，交互对齐 pixiv CommentPanel）：
 * - post.getComments 顶层评论 + 嵌套楼中楼（replies）
 * - post.addComment 发表评论/回复（CSRF；parent/root 顶层为 "0"；未登录隐藏输入区）
 */
@ComponentV2
export struct FanboxCommentPanel {
  @Param postId: string = '';

  @Local comments: FanboxCommentItem[] = [];
  @Local isLoading: boolean = false;
  @Local isFetchingMore: boolean = false;
  @Local loadFailed: boolean = false;
  @Local loginRequired: boolean = false;
  /** 受限投稿（未赞助）：评论不可见 */
  @Local commentsInaccessible: boolean = false;
  @Local nextUrl: string = '';
  @Local inputText: string = '';
  @Local replyTarget: FanboxCommentItem | null = null;
  @Local sending: boolean = false;

  private loggedIn: boolean = false;

  aboutToAppear(): void {
    this.loggedIn = fanboxService.hasSession();
    this.loadComments(true);
  }

  /** 加载评论：first=true 重载第一页，否则按 nextUrl 翻页 */
  private async loadComments(first: boolean): Promise<void> {
    if (first) {
      if (this.isLoading) {
        return;
      }
      this.isLoading = true;
      this.loginRequired = false;
      this.loadFailed = false;
    } else {
      if (this.isFetchingMore || this.nextUrl.length === 0) {
        return;
      }
      this.isFetchingMore = true;
    }
    try {
      const page = await fanboxService.listPostComments(this.postId,
        first ? undefined : this.nextUrl);
      this.comments = first ? page.items : this.comments.concat(page.items);
      this.nextUrl = page.nextUrl;
      if (first) {
        this.commentsInaccessible = page.viewMode === 'PLEDGE_INSUFFICIENT';
      }
    } catch (e) {
      const err = e as FanboxApiError;
      if (err.statusCode === 401) {
        this.loginRequired = true;
      } else {
        logger.warn(`load comments failed: ${err.message}`);
        if (first) {
          this.loadFailed = this.comments.length === 0;
        } else {
          toastUtil.showToast({ message: '评论加载失败' });
        }
      }
    } finally {
      this.isLoading = false;
      this.isFetchingMore = false;
    }
  }

  /**
   * 发表评论/回复：成功后重载第一页。
   * 回复目标为顶层评论时 parent=root=目标 id；为楼中楼回复时
   * parent=目标 id、root=其根评论 id。
   */
  private async sendComment(): Promise<void> {
    const text = this.inputText.trim();
    if (text.length === 0 || this.sending) {
      return;
    }
    this.sending = true;
    const target = this.replyTarget;
    const parent = target !== null ? target.id : '0';
    const root = target !== null
      ? (target.rootCommentId !== '0' ? target.rootCommentId : target.id)
      : '0';
    try {
      await fanboxService.createPostComment(this.postId, text, parent, root);
      this.inputText = '';
      this.replyTarget = null;
      toastUtil.showToast({ message: '评论成功' });
      await this.loadComments(true);
    } catch (e) {
      const err = e as FanboxApiError;
      toastUtil.showToast({ message: err.statusCode === 401 ? '请先登录 FANBOX' : '评论发送失败' });
    } finally {
      this.sending = false;
    }
  }

  private dateText(comment: FanboxCommentItem): string {
    const d = comment.createdDatetime;
    return d.length >= 10 ? d.substring(0, 10) : d;
  }

  build() {
    Column() {
      this.TitleBar()
      this.CommentList()
      if (this.loggedIn) {
        this.InputArea()
      } else {
        this.GuestHint()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('sys.color.background_primary'))
  }

  @Builder
  TitleBar() {
    Row() {
      Text($r('app.string.comment_area'))
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
    }
    .height(52)
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
  }

  @Builder
  CommentList() {
    List({ space: 0 }) {
      // 首次加载中
      if (this.isLoading && this.comments.length === 0 && !this.loginRequired) {
        ListItem() {
          Column() {
            LoadingProgress().width(24).height(24).color($r('sys.color.font_secondary'))
            Text($r('app.string.loading_more'))
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
              .margin({ top: 8 })
          }
          .width('100%')
          .height(200)
          .justifyContent(FlexAlign.Center)
        }
      }
      // 未登录（接口 401）
      if (this.loginRequired && this.comments.length === 0) {
        ListItem() {
          Column({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.lock'))
              .fontSize(36)
              .fontColor([$r('sys.color.font_fourth')])
            Text('登录 FANBOX 后可查看评论')
              .fontSize(13)
              .fontColor($r('sys.color.font_tertiary'))
          }
          .width('100%')
          .height(220)
          .justifyContent(FlexAlign.Center)
        }
      }
      // 加载失败（可重试）
      if (this.loadFailed && this.comments.length === 0) {
        ListItem() {
          Column({ space: 10 }) {
            Text($r('app.string.load_failed_check_network'))
              .fontSize(13)
              .fontColor($r('sys.color.font_secondary'))
            Text('点击重试')
              .fontSize(13)
              .fontColor(PixState.currentThemeColor)
              .onClick(() => {
                this.loadComments(true);
              })
          }
          .width('100%')
          .height(220)
          .justifyContent(FlexAlign.Center)
        }
      }
      // 受限投稿（未赞助）：评论不可见
      if (this.commentsInaccessible && this.comments.length === 0) {
        ListItem() {
          Column({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.lock'))
              .fontSize(36)
              .fontColor([$r('sys.color.font_fourth')])
            Text('赞助该创作者后可查看评论')
              .fontSize(13)
              .fontColor($r('sys.color.font_tertiary'))
          }
          .width('100%')
          .height(220)
          .justifyContent(FlexAlign.Center)
        }
      }
      // 空状态
      if (this.comments.length === 0 && !this.isLoading && !this.loadFailed && !this.loginRequired
        && !this.commentsInaccessible) {
        ListItem() {
          Column() {
            SymbolGlyph($r('sys.symbol.message_on_message'))
              .fontSize(40)
              .fontColor([$r('sys.color.font_fourth')])
              .margin({ bottom: 8 })
            Text() {
              Span($r('app.string.no_comments'))
              Span('~')
            }
            .fontColor($r('sys.color.font_tertiary'))
            .fontSize(14)
          }
          .width('100%')
          .height(260)
          .justifyContent(FlexAlign.Center)
        }
      }
      // 评论列表（顶层评论 + 楼中楼）
      // ForEach 为全量渲染；懒加载 + 复用安全（Builder 无每项本地态）
      Repeat(this.comments)
        .each((repeatItem: RepeatItem<FanboxCommentItem>) => {
          ListItem() {
            this.CommentItemBuilder(repeatItem.item)
          }
        })
        .key((comment: FanboxCommentItem) => comment.id)
        .virtualScroll()
      // 底部：加载更多 / 到底了
      if (this.comments.length > 0) {
        ListItem() {
          Row() {
            if (this.isFetchingMore) {
              LoadingProgress().width(24).height(24).color($r('sys.color.font_secondary'))
              Text($r('app.string.loading_more'))
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .margin({ left: 8 })
            } else if (this.nextUrl.length > 0) {
              Text($r('app.string.click_load_more'))
                .fontSize(14)
                .fontColor(PixState.currentThemeColor)
                .padding({ top: 12, bottom: 12 })
                .onClick(() => {
                  this.loadComments(false);
                })
            } else {
              Text() {
                Span('—— ')
                Span($r('app.string.already_over'))
                Span(' ——')
              }
              .fontSize(12)
              .fontColor($r('sys.color.font_fourth'))
            }
          }
          .width('100%')
          .height(50)
          .justifyContent(FlexAlign.Center)
        }
      }
    }
    .width('100%')
    .height('100%')
    .layoutWeight(1)
    .cachedCount(5)
    .scrollBar(BarState.Off)
    .divider(this.comments.length !== 0
      ? { strokeWidth: 0.5, color: $r('sys.color.comp_divider'), startMargin: 60, endMargin: 16 }
      : undefined)
  }

  @Builder
  CommentItemBuilder(comment: FanboxCommentItem) {
    Row() {
      // 头像
      PixivImageComponent({
        imageUrl: comment.authorIconUrl,
        imageWidth: 36,
        imageHeight: 36,
        imageBorder: { radius: 18 },
        placeholderSrc: $r('sys.media.ohos_user_auth_icon_face')
      })
      // 内容区
      Column({ space: 4 }) {
        // 用户名 + 时间
        Row() {
          Text(comment.authorName.length > 0 ? comment.authorName : '匿名用户')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(this.dateText(comment))
            .fontSize(11)
            .fontColor($r('sys.color.font_fourth'))
        }
        .width('100%')

        // 正文
        if (comment.body.length > 0) {
          Text(comment.body)
            .fontSize(14)
            .fontColor($r('sys.color.font_primary'))
            .width('100%')
            .lineHeight(22)
        }

        // 楼中楼回复
        if (comment.replies.length > 0) {
          Column({ space: 6 }) {
            ForEach(comment.replies, (reply: FanboxCommentItem) => {
              Column({ space: 2 }) {
                Row() {
                  Text(reply.authorName.length > 0 ? reply.authorName : '匿名用户')
                    .fontSize(12)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(PixState.currentThemeColor)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                  Text(this.dateText(reply))
                    .fontSize(10)
                    .fontColor($r('sys.color.font_fourth'))
                }
                .width('100%')
                if (reply.body.length > 0) {
                  Text(reply.body)
                    .fontSize(12)
                    .fontColor($r('sys.color.font_primary'))
                    .width('100%')
                }
                Text($r('app.string.reply'))
                  .fontSize(11)
                  .fontColor($r('sys.color.font_tertiary'))
                  .onClick(() => {
                    this.replyTarget = reply;
                  })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding(8)
              .borderRadius(8)
              .backgroundColor($r('sys.color.background_secondary'))
            }, (reply: FanboxCommentItem) => reply.id)
          }
          .width('100%')
          .margin({ top: 2 })
        }

        // 点赞数 + 回复按钮
        Row({ space: 16 }) {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.heart'))
              .fontSize(13)
              .fontColor([$r('sys.color.font_fourth')])
            Text(`${comment.likeCount}`)
              .fontSize(11)
              .fontColor($r('sys.color.font_fourth'))
          }
          Text($r('app.string.reply'))
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
            .onClick(() => {
              this.replyTarget = comment;
            })
        }
        .width('100%')
      }
      .layoutWeight(1)
      .margin({ left: 10 })
      .alignItems(HorizontalAlign.Start)
    }
    .alignItems(VerticalAlign.Top)
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
  }

  @Builder
  InputArea() {
    Column() {
      // 回复目标条
      if (this.replyTarget !== null) {
        Row() {
          Text() {
            Span($r('app.string.reply'))
            Span(` @${this.replyTarget.authorName}`)
          }
          .fontSize(12)
          .fontColor(PixState.currentThemeColor)
          .layoutWeight(1)
          SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
            .fontSize(16)
            .fontColor([$r('sys.color.font_tertiary')])
            .onClick(() => {
              this.replyTarget = null;
            })
        }
        .width('100%')
        .height(28)
        .padding({ left: 12, right: 8 })
        .backgroundColor($r('sys.color.background_secondary'))
        .borderRadius({ topLeft: 8, topRight: 8 })
      }
      // 输入框 + 发送
      Row({ space: 8 }) {
        TextInput({
          text: this.inputText,
          placeholder: this.replyTarget !== null
            ? $r('app.string.replying', this.replyTarget.authorName)
            : $r('app.string.say_something')
        })
          .type(InputType.Normal)
          .layoutWeight(1)
          .height(40)
          .borderRadius(20)
          .backgroundColor($r('sys.color.background_secondary'))
          .onChange((v: string) => {
            this.inputText = v;
          })
        Button(this.sending ? '发送中' : '发送')
          .height(40)
          .borderRadius(20)
          .fontSize(14)
          .type(ButtonType.Normal)
          .backgroundColor(PixState.currentThemeColor)
          .fontColor(Color.White)
          .enabled(this.inputText.trim().length > 0 && !this.sending)
          .onClick(() => {
            this.sendComment();
          })
      }
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .backgroundColor($r('sys.color.background_primary'))
    }
    .expandSafeArea([SafeAreaType.KEYBOARD], [SafeAreaEdge.BOTTOM])
    .padding({
      left: PixState.PageMarginValue,
      right: PixState.PageMarginValue,
      bottom: PixState.bottomRectHeight - 10 || 8
    })
  }

  @Builder
  GuestHint() {
    Row() {
      Text('登录 FANBOX 后可评论')
        .fontSize(12)
        .fontColor($r('sys.color.font_tertiary'))
    }
    .width('100%')
    .height(44)
    .justifyContent(FlexAlign.Center)
    .padding({ bottom: PixState.bottomRectHeight - 10 || 8 })
  }
}
