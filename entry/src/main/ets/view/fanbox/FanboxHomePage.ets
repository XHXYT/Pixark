import { NaviContainer } from '../../components/NaviContainer';
import { PixivImageComponent } from '../../components/PixivImage';
import { createLogger } from '../../common/utils/Logger';
import { toastUtil } from '../../common/utils/ToastUtils';
import { fanboxService, FanboxApiError, FanboxPostPage } from '../../services/fanbox/FanboxService';
import { FanboxPostItem, FanboxCreatorItem } from '../../services/fanbox/FanboxModels';

const logger = createLogger('FanboxHomePage');

@Builder
export function FanboxHomePage() {
  FanboxHomePageComponent()
}

/**
 * FANBOX 首页（Phase 2 浏览流）：
 * - 已登录：关注流（post.listHome，ECH 网关直连）+ 下拉刷新 + 翻页
 * - 未登录 / 无关注投稿：登录引导 + 推荐创作者（未登录也返回通用推荐）
 * - 投稿详情页在下一阶段接入，点卡片暂不跳转
 */
@ComponentV2
struct FanboxHomePageComponent {
  private pageStack: NavPathStack = new NavPathStack();

  @Local sessionReady: boolean = false;
  @Local posts: FanboxPostItem[] = [];
  @Local creators: FanboxCreatorItem[] = [];
  @Local isRefreshing: boolean = false;
  @Local isLoadingMore: boolean = false;
  @Local initialLoaded: boolean = false;
  @Local loadFailed: boolean = false;

  private nextUrl: string = '';

  aboutToAppear(): void {
    this.sessionReady = fanboxService.hasSession();
    this.loadFirstPage();
  }

  private async loadFirstPage(): Promise<void> {
    if (this.isRefreshing) {
      return;
    }
    this.isRefreshing = true;
    this.loadFailed = false;
    this.sessionReady = fanboxService.hasSession();
    try {
      if (this.sessionReady) {
        const page: FanboxPostPage = await fanboxService.listHome(10);
        this.posts = page.items;
        this.nextUrl = page.nextUrl;
        // 关注流为空（未关注任何人/尚无投稿）时展示推荐创作者
        if (page.items.length === 0) {
          this.loadCreators();
        }
      } else {
        this.posts = [];
        this.nextUrl = '';
        this.loadCreators();
      }
      this.initialLoaded = true;
    } catch (e) {
      const err = e as FanboxApiError;
      if (err.statusCode === 401) {
        // 登录态过期：转为未登录态（登录引导 + 推荐创作者），不算加载失败
        logger.warn('session expired (401), switch to guest state');
        this.sessionReady = false;
        this.posts = [];
        this.nextUrl = '';
        this.initialLoaded = true;
        this.loadCreators();
      } else {
        logger.error(`load first page failed: ${err.message}`);
        this.loadFailed = true;
      }
    } finally {
      this.isRefreshing = false;
    }
  }

  /** 推荐创作者（未登录也可用，失败不阻断主流程） */
  private async loadCreators(): Promise<void> {
    try {
      this.creators = await fanboxService.listRecommended(10);
    } catch (e) {
      logger.warn(`listRecommended failed: ${(e as Error).message}`);
    }
  }

  private async loadMore(): Promise<void> {
    if (this.isLoadingMore || this.isRefreshing || this.nextUrl.length === 0) {
      return;
    }
    this.isLoadingMore = true;
    try {
      const page: FanboxPostPage = await fanboxService.listHome(10, this.nextUrl);
      const seen = new Set<string>();
      this.posts.forEach((p: FanboxPostItem) => seen.add(p.id));
      const merged = this.posts.slice();
      for (const post of page.items) {
        if (!seen.has(post.id)) {
          merged.push(post);
          seen.add(post.id);
        }
      }
      this.posts = merged;
      this.nextUrl = page.nextUrl;
    } catch (e) {
      logger.error(`load more failed: ${(e as Error).message}`);
      toastUtil.showToast({ message: $r('app.string.load_more_failed') });
    } finally {
      this.isLoadingMore = false;
    }
  }

  private dateText(post: FanboxPostItem): string {
    const d = post.publishedDatetime;
    return d.length >= 10 ? d.substring(0, 10) : d;
  }

  private feeText(post: FanboxPostItem): string {
    return post.feeRequired > 0 ? `¥${post.feeRequired}` : '免费';
  }

  build() {
    NaviContainer({
      title: 'FANBOX',
      content: () => {
        this.Content()
      },
      onReady: (ctx: NavDestinationContext) => {
        this.pageStack = ctx.pathStack;
      }
    })
  }

  @Builder
  Content() {
    if (!this.initialLoaded && !this.loadFailed) {
      Column({ space: 12 }) {
        LoadingProgress()
          .width(36)
          .height(36)
          .color($r('sys.color.font_secondary'))
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else if (this.loadFailed && this.posts.length === 0) {
      Column({ space: 16 }) {
        Text($r('app.string.load_failed_check_network'))
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
        Button($r('app.string.retry'))
          .onClick(() => {
            this.loadFirstPage()
          })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else {
      Refresh({ refreshing: this.isRefreshing }) {
        List({ space: 12 }) {
          if (!this.sessionReady) {
            ListItem() {
              this.LoginBanner()
            }
          }

          if (this.sessionReady && this.posts.length === 0) {
            ListItem() {
              this.EmptyTip()
            }
          }

          if (!this.sessionReady || this.posts.length === 0) {
            ListItem() {
              this.CreatorSection()
            }
          }

          ForEach(this.posts, (post: FanboxPostItem) => {
            ListItem() {
              this.PostCard(post)
            }
          }, (post: FanboxPostItem) => post.id)

          ListItem() {
            if (this.isLoadingMore) {
              LoadingProgress()
                .width(24)
                .height(24)
                .color($r('sys.color.font_secondary'))
                .margin({ top: 12, bottom: 20 })
            } else if (this.posts.length > 0 && this.nextUrl.length === 0) {
              Text($r('app.string.no_more'))
                .fontSize(12)
                .fontColor($r('sys.color.font_tertiary'))
                .margin({ top: 12, bottom: 20 })
            }
          }
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .onReachEnd(() => {
          this.loadMore()
        })
        .padding({ left: 16, right: 16, top: 4 })
      }
      .onRefreshing(() => {
        this.loadFirstPage()
      })
    }
  }

  /** 未登录引导卡片 */
  @Builder
  LoginBanner() {
    Column({ space: 10 }) {
      Text('尚未登录 FANBOX')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
      Text('登录后可查看关注的创作者投稿')
        .fontSize(12)
        .fontColor($r('sys.color.font_secondary'))
      Button('去登录')
        .fontSize(14)
        .height(36)
        .margin({ top: 4 })
        .onClick(() => {
          this.pageStack.pushPathByName('fanbox_login', null);
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(16)
    .backgroundColor($r('sys.color.background_secondary'))
  }

  /** 已登录但关注流为空（关注的创作者还没有投稿） */
  @Builder
  EmptyTip() {
    Column({ space: 8 }) {
      Text('关注的创作者还没有投稿')
        .fontSize(14)
        .fontColor($r('sys.color.font_secondary'))
      Text('可以在下方发现推荐的创作者')
        .fontSize(12)
        .fontColor($r('sys.color.font_tertiary'))
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(16)
    .backgroundColor($r('sys.color.background_secondary'))
  }

  /** 推荐创作者区块（标题 + 卡片列表） */
  @Builder
  CreatorSection() {
    Column({ space: 10 }) {
      Text('为你推荐')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))

      if (this.creators.length === 0) {
        Text('暂无推荐')
          .fontSize(12)
          .fontColor($r('sys.color.font_tertiary'))
      } else {
        ForEach(this.creators, (creator: FanboxCreatorItem) => {
          this.CreatorCard(creator)
        }, (creator: FanboxCreatorItem) => creator.creatorId)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  CreatorCard(creator: FanboxCreatorItem) {
    Row({ space: 10 }) {
      PixivImageComponent({
        imageUrl: creator.iconUrl,
        imageObjectFit: ImageFit.Cover,
        imageBorder: { radius: 22 }
      })
        .width(44)
        .height(44)

      Column({ space: 2 }) {
        Text(creator.name.length > 0 ? creator.name : creator.creatorId)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`@${creator.creatorId}`)
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (creator.isFollowed) {
        Text('已关注')
          .fontSize(11)
          .fontColor($r('sys.color.font_secondary'))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(10)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
      }
    }
    .width('100%')
    .padding(12)
    .borderRadius(14)
    .backgroundColor($r('sys.color.background_secondary'))
  }

  @Builder
  PostCard(post: FanboxPostItem) {
    Column({ space: 8 }) {
      if (post.coverUrl.length > 0) {
        PixivImageComponent({
          imageUrl: post.coverUrl,
          imageObjectFit: ImageFit.Cover,
          imageBorder: { radius: 12 }
        })
          .width('100%')
          .aspectRatio(1.75)
      }
      Text(post.title.length > 0 ? post.title : '（无标题）')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Row({ space: 8 }) {
        PixivImageComponent({
          imageUrl: post.creatorIconUrl,
          imageObjectFit: ImageFit.Cover,
          imageBorder: { radius: 12 }
        })
          .width(24)
          .height(24)
        Text(post.creatorName)
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        if (post.isRestricted) {
          SymbolGlyph($r('sys.symbol.lock'))
            .fontSize(14)
            .fontColor([$r('sys.color.font_secondary')])
        }
        Text(this.feeText(post))
          .fontSize(11)
          .fontColor($r('sys.color.font_secondary'))
        Text(this.dateText(post))
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(12)
    .borderRadius(16)
    .backgroundColor($r('sys.color.background_secondary'))
    .onClick(() => {
      this.pageStack.pushPathByName('fanbox_post_detail', post);
    })
  }
}
