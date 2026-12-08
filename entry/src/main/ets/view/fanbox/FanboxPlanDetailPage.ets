import { createLogger } from '../../common/utils/Logger';
import { NaviContainer } from '../../components/NaviContainer';
import { PixState } from '../../entryability/AppState';
import { ListColumnsTemplate } from '../../common/utils/breakpoint/BreakPoint';
import { FanboxPostCard } from '../../components/FanboxCards';
import { PixivImageComponent } from '../../components/PixivImage';
import { fanboxService } from '../../services/fanbox/FanboxService';
import {
  FanboxPlanItem,
  FanboxPostItem,
  FanboxPlanDetailParams,
  FanboxWebPageParams,
  fanboxPlanWebUrl
} from '../../services/fanbox/FanboxModels';
import { toastUtil } from '../../common/utils/ToastUtils';
import { openFanboxImageViewer } from '../../common/utils/FanboxImageUtils';

const logger = createLogger('FanboxPlanDetail');

/** 单次触底最多追加的命中投稿数（一次 onReachEnd 内可拉多页凑满） */
const BATCH_APPEND_LIMIT = 10;
/** 投稿分页安全上限（防超多页创作者失控） */
const MAX_PAGE_INDEX = 50;

@Builder
export function FanboxPlanDetailPage() {
  FanboxPlanDetailPageComponent()
}

/**
 * FANBOX 方案详情页（fanbox_plan_detail，param: FanboxPlanDetailParams）：
 * 封面 + 标题/价格 + 完整描述 + 赞助按钮（App 内 WebView 完成支付，共享登录态）
 * + 该方案的投稿列表（post.paginateCreator/post.listCreator 逐页拉取，
 * 按 feeRequired === plan.fee 过滤；付费方案投稿需赞助后 API 才返回）。
 */
@ComponentV2
struct FanboxPlanDetailPageComponent {
  @Local plan: FanboxPlanItem = new FanboxPlanItem();
  @Local planPosts: FanboxPostItem[] = [];
  @Local isLoadingMore: boolean = false;
  @Local hasMore: boolean = true;
  @Local loadFailed: boolean = false;
  @Local isRefreshing: boolean = false;

  private pageUrls: string[] = [];
  private nextUrlIndex: number = 0;
  private loadingPosts: boolean = false;

  private handleReady(ctx: NavDestinationContext): void {
    const p = ctx.pathInfo.param as FanboxPlanDetailParams | undefined;
    if (p instanceof FanboxPlanDetailParams) {
      this.plan = p.plan;
      this.loadFirstPosts();
    }
  }

  /** 重置分页状态并加载第一批 */
  private loadFirstPosts(): void {
    this.pageUrls = [];
    this.nextUrlIndex = 0;
    this.planPosts = [];
    this.hasMore = true;
    this.loadFailed = false;
    this.loadNextBatch();
  }

  /** 触底分页：循环拉页直到追加 BATCH_APPEND_LIMIT 条命中或翻完 */
  private async loadNextBatch(): Promise<void> {
    if (this.loadingPosts || !this.hasMore) {
      return;
    }
    this.loadingPosts = true;
    this.isLoadingMore = true;
    this.loadFailed = false;
    try {
      if (this.pageUrls.length === 0) {
        this.pageUrls = await fanboxService.listCreatorPageUrls(this.plan.creator.creatorId, 10);
      }
      let added = 0;
      while (this.nextUrlIndex < this.pageUrls.length && this.nextUrlIndex < MAX_PAGE_INDEX
        && added < BATCH_APPEND_LIMIT) {
        const page = await fanboxService.listCreatorPosts(this.pageUrls[this.nextUrlIndex]);
        this.nextUrlIndex++;
        for (const post of page) {
          if (post.feeRequired === this.plan.fee) {
            this.planPosts.push(post);
            added++;
          }
        }
      }
      if (this.nextUrlIndex >= this.pageUrls.length || this.nextUrlIndex >= MAX_PAGE_INDEX) {
        this.hasMore = false;
      }
    } catch (e) {
      this.loadFailed = true;
      logger.error(`load plan posts failed: ${(e as Error).message}`);
    } finally {
      this.loadingPosts = false;
      this.isLoadingMore = false;
      this.isRefreshing = false;
    }
  }

  /** 方案价格文案 */
  private feeText(): ResourceStr {
    return this.plan.fee > 0 ? $r('app.string.fanbox_fee_per_month', this.plan.fee)
      : $r('app.string.fanbox_free');
  }

  build() {
    NaviContainer({
      title: this.plan.title.length > 0 ? this.plan.title : $r('app.string.fanbox_plan_detail_title'),
      subTitle: this.plan.creator.name,
      content: () => {
        this.Content()
      },
      onReady: (ctx: NavDestinationContext) => {
        this.handleReady(ctx)
      }
    })
  }

  @Builder
  Content() {
    Refresh({ refreshing: this.isRefreshing }) {
      List({ space: 12 }) {
        // ListItemGroup 在 lanes 多列模式下独占一行，头部/计数/底部状态不被挤进单列
        ListItemGroup() {
          ListItem() {
            this.PlanHeader()
          }
        }
        if (this.planPosts.length > 0) {
          ListItemGroup() {
            ListItem() {
              Text($r('app.string.fanbox_plan_posts_count', this.planPosts.length))
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
            }
          }
        }
        Repeat(this.planPosts)
          .each((repeatItem: RepeatItem<FanboxPostItem>) => {
            ListItem() {
              FanboxPostCard({
                repeatItem: repeatItem,
                onCardClick: (post: FanboxPostItem) => {
                  PixState.pushPage('fanbox_post_detail', post.id, true);
                },
                onCreatorClick: (post: FanboxPostItem) => {
                  if (this.plan.creator.creatorId.length > 0) {
                    PixState.pushPage('fanbox_creator', this.plan.creator.creatorId, true);
                  }
                }
              })
            }
          })
          .key((post: FanboxPostItem) => post.id)
          .virtualScroll()
        if (this.isLoadingMore || !this.hasMore || this.loadFailed || this.planPosts.length === 0) {
          ListItemGroup() {
            ListItem() {
              this.FooterState()
            }
          }
        }
      }
      .width('100%')
      .height('100%')
      .cachedCount(2)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      // 宽屏多列（手机 1 列；平板/窗口按断点增至 2-4 列），行优先排列
      .lanes(ListColumnsTemplate(PixState.widthBp), 12)
      .contentEndOffset(PixState.bottomRectHeight)
      .onReachEnd(() => {
        this.loadNextBatch();
      })
      .padding({ left: 16, right: 16, top: 4, bottom: 16 })
    }
    .width('100%')
    .height('100%')
    .onRefreshing(() => {
      this.loadFirstPosts();
    })
  }

  /** 头部：封面 + 标题/价格 + 描述 + 赞助按钮 */
  @Builder
  PlanHeader() {
    Column({ space: 12 }) {
      if (this.plan.coverImageUrl.length > 0) {
        PixivImageComponent({
          imageUrl: this.plan.coverImageUrl,
          imageObjectFit: ImageFit.Cover,
          needClick: false,
          imageBorder: { radius: 14 }
        })
          .width('100%')
          .height(180)
          .onClick(() => {
            // 点击封面查看大图（下载记录归到创作者，无投稿 ID）
            openFanboxImageViewer([this.plan.coverImageUrl], 0,
              this.plan.title.length > 0 ? this.plan.title
                : toastUtil.getResourceString($r('app.string.fanbox_plan')),
              this.plan.creator.name, '', this.plan.creator.creatorId);
          })
      }
      Row({ space: 8 }) {
        Text(this.plan.title.length > 0 ? this.plan.title : $r('app.string.fanbox_plan'))
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.feeText())
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(10)
          .backgroundColor(PixState.currentThemeColor)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.plan.description.length > 0) {
        Text(this.plan.description)
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
          .lineHeight(22)
          .width('100%')
      }

      Button(this.plan.fee > 0 ? $r('app.string.fanbox_sponsor_this_plan_fee', this.plan.fee)
        : $r('app.string.fanbox_sponsor_this_plan'))
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .width('100%')
        .height(44)
        .backgroundColor(PixState.currentThemeColor)
        .onClick(() => {
          const plan = this.plan;
          PixState.pushPage('fanbox_web',
            new FanboxWebPageParams(plan.title.length > 0 ? plan.title
              : toastUtil.getResourceString($r('app.string.fanbox_sponsor_web_title')),
              fanboxPlanWebUrl(plan.creator.creatorId, plan.planId)), true);
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: 8, bottom: 4 })
  }

  /** 底部状态：加载中 / 失败重试 / 空态 / 没有更多 */
  @Builder
  FooterState() {
    Column({ space: 8 }) {
      if (this.loadFailed) {
        Text($r('app.string.load_failed_check_network'))
          .fontSize(13)
          .fontColor($r('sys.color.font_secondary'))
        Button($r('app.string.retry'))
          .fontSize(13)
          .height(32)
          .onClick(() => {
            this.loadNextBatch();
          })
      } else if (this.isLoadingMore) {
        LoadingProgress()
          .width(24)
          .height(24)
          .color($r('sys.color.font_secondary'))
          .margin({ top: 4, bottom: 12 })
      } else if (this.planPosts.length === 0) {
        Text(this.hasMore ? $r('app.string.fanbox_loading_plan_posts') : $r('app.string.fanbox_no_plan_posts'))
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
          .margin({ top: 4, bottom: 12 })
      } else {
        Text($r('app.string.no_more'))
          .fontSize(12)
          .fontColor($r('sys.color.font_tertiary'))
          .margin({ top: 4, bottom: 12 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
  }
}
