import { NaviContainer } from '../../components/NaviContainer';
import { FanboxPostCard } from '../../components/FanboxCards';
import { PixState } from '../../entryability/AppState';
import { ListColumnsTemplate } from '../../common/utils/breakpoint/BreakPoint';
import { createLogger } from '../../common/utils/Logger';
import { fanboxService, FanboxApiError } from '../../services/fanbox/FanboxService';
import { FanboxPostItem } from '../../services/fanbox/FanboxModels';

const logger = createLogger('FanboxTaggedPage');

@Builder
export function FanboxTaggedPage() {
  FanboxTaggedPageComponent()
}

/**
 * FANBOX 标签投稿列表页（路由 fanbox_tagged，param: tag）：
 * post.listTagged 分页（body.nextUrl 绝对 URL 游标），
 * FANBOX 网页端标签页同款，未登录可用
 */
@ComponentV2
struct FanboxTaggedPageComponent {

  @Local posts: FanboxPostItem[] = [];
  @Local state: 'loading' | 'ok' | 'failed' | 'empty' = 'loading';
  @Local isRefreshing: boolean = false;
  @Local isLoadingMore: boolean = false;

  private tag: string = '';
  private nextUrl: string = '';

  private handleReady(ctx: NavDestinationContext): void {
    const p = ctx.pathInfo.param as Object | undefined;
    if (typeof p === 'string') {
      this.tag = p;
    }
    if (this.tag.length === 0) {
      logger.error('missing tag param');
      this.state = 'failed';
      return;
    }
    this.load();
  }

  private async load(): Promise<void> {
    if (this.isRefreshing || this.tag.length === 0) {
      return;
    }
    this.isRefreshing = true;
    try {
      const page = await fanboxService.listTaggedPosts(this.tag);
      this.posts = page.items;
      this.nextUrl = page.nextUrl;
      this.state = page.items.length === 0 ? 'empty' : 'ok';
    } catch (e) {
      const err = e as FanboxApiError;
      logger.error(`load tagged posts failed: ${err.message}`);
      this.state = 'failed';
    } finally {
      this.isRefreshing = false;
    }
  }

  private async loadMore(): Promise<void> {
    if (this.isLoadingMore || this.nextUrl.length === 0 || this.tag.length === 0) {
      return;
    }
    this.isLoadingMore = true;
    try {
      const page = await fanboxService.listTaggedPosts(this.tag, this.nextUrl);
      // 翻页去重
      const seen = new Set<string>();
      this.posts.forEach((p: FanboxPostItem) => {
        seen.add(p.id);
      });
      const merged = this.posts.slice();
      for (const p of page.items) {
        if (!seen.has(p.id)) {
          merged.push(p);
          seen.add(p.id);
        }
      }
      this.posts = merged;
      this.nextUrl = page.nextUrl;
    } catch (e) {
      const err = e as FanboxApiError;
      logger.error(`load more tagged posts failed: ${err.message}`);
    } finally {
      this.isLoadingMore = false;
    }
  }

  build() {
    NaviContainer({
      title: `#${this.tag}`,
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
    if (this.state === 'loading') {
      Column({ space: 12 }) {
        LoadingProgress()
          .width(36)
          .height(36)
          .color($r('sys.color.font_secondary'))
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else if (this.state === 'failed') {
      Column({ space: 16 }) {
        Text($r('app.string.load_failed_check_network'))
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
        Button($r('app.string.retry'))
          .onClick(() => {
            this.load()
          })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else if (this.state === 'empty') {
      Column({ space: 12 }) {
        Text($r('app.string.fanbox_no_tagged_posts'))
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else {
      Refresh({ refreshing: this.isRefreshing }) {
        List({ space: 12 }) {
          Repeat(this.posts)
            .each((repeatItem: RepeatItem<FanboxPostItem>) => {
              ListItem() {
                FanboxPostCard({
                  repeatItem: repeatItem,
                  onCardClick: (p: FanboxPostItem) => {
                    PixState.pushPage('fanbox_post_detail', p, true);
                  }
                })
              }
            })
            .key((p: FanboxPostItem) => p.id)
            // 投稿分页累积场景必须懒加载（缺省全量渲染）；卡片无本地状态，默认节点复用安全
            .virtualScroll()

          if (this.isLoadingMore) {
            // ListItemGroup 在 lanes 多列模式下独占一行，避免加载状态被挤进单列
            ListItemGroup() {
              ListItem() {
                Row() {
                  LoadingProgress()
                    .width(20)
                    .height(20)
                    .color($r('sys.color.font_secondary'))
                }
                .width('100%')
                .justifyContent(FlexAlign.Center)
                .padding({ top: 4, bottom: 4 })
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
        .onReachEnd(() => {
          this.loadMore();
        })
        // 底部悬浮 Tab 栏（barOverlap）遮挡补偿
        .contentEndOffset(PixState.tabBarEndOffset)
        .padding({ left: 16, right: 16, top: 4, bottom: 16 })
      }
      .onRefreshing(() => {
        this.load()
      })
    }
  }
}
