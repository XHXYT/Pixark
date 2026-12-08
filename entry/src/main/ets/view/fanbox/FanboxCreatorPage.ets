import { NaviContainer } from '../../components/NaviContainer';
import { FrostedTopBar, frostedBarHeight } from '../../components/FrostedTopBar';
import { SymbolGlyphModifier } from '@kit.ArkUI';
import { PixivImageComponent } from '../../components/PixivImage';
import { FanboxPostCard, fanboxCategoryLabel } from '../../components/FanboxCards';
import { PixState } from '../../entryability/AppState';
import { ListColumnsTemplate } from '../../common/utils/breakpoint/BreakPoint';
import { createLogger } from '../../common/utils/Logger';
import { toastUtil } from '../../common/utils/ToastUtils';
import { JumpUtil } from '../../common/utils/JumpUtils';
import { openFanboxImageViewer } from '../../common/utils/FanboxImageUtils';
import { historyVM } from '../../viewmodel/HistoryViewModel';
import { fanboxService, FanboxApiError } from '../../services/fanbox/FanboxService';
import {
  FanboxPostItem,
  FanboxPlanItem,
  FanboxCreatorDetail,
  FanboxBoothShop,
  FanboxBoothItem,
  FanboxCreatorRouteParams,
  FanboxPlanDetailParams,
  FanboxWebPageParams,
  fanboxPlanWebUrl
} from '../../services/fanbox/FanboxModels';

const logger = createLogger('FanboxCreatorPage');

/** 页签下标（个人资料 / 投稿 / 方案 / 商店） */
const TAB_PROFILE = 0;
const TAB_POSTS = 1;
const TAB_PLANS = 2;
const TAB_SHOP = 3;

/** 吸顶页签行高度（固定值，磨砂顶栏 + 本值 = 吸顶固定区总高） */
const TABS_ROW_HEIGHT = 44;

@Builder
export function FanboxCreatorPage() {
  FanboxCreatorPageComponent()
}

/**
 * FANBOX 创作者主页（路由 fanbox_creator，param: creatorId）：
 * - 顶部紧凑头部：creator.get（头像/名称/关注赞助徽标）
 * - 四页签（FANBOX 网页端同构，懒加载）：
 *   个人资料：展示图/简介/外部链接；投稿：post.paginateCreator 逐页（游标被
 *   服务端忽略，pageUrls 是唯一可靠分页）；方案：plan.listCreator；
 *   商店：hasBoothShop → Booth（api.booth.pm，pixiv 旗下电商）商品列表
 */
@ComponentV2
struct FanboxCreatorPageComponent {

  @Local detail: FanboxCreatorDetail | null = null;
  @Local headerState: 'loading' | 'ok' | 'failed' = 'loading';
  /** 初始页签按入口动态：投稿流入口（postsFirst）直达投稿，其余默认个人资料 */
  @Local activeIndex: number = TAB_PROFILE;
  /** hero 背景图：coverImageUrl 优先，无则从展示图随机一张 */
  @Local heroUrl: string = '';
  /** 关注状态（detail 非 ObservedV2，属性变更不触发 UI，独立状态管理） */
  @Local isFollowing: boolean = false;
  @Local followPending: boolean = false;

  // 投稿页签
  @Local posts: FanboxPostItem[] = [];
  @Local postsState: 'loading' | 'ok' | 'failed' | 'empty' = 'loading';
  @Local isRefreshing: boolean = false;
  @Local isLoadingMore: boolean = false;

  // 方案页签
  @Local plans: FanboxPlanItem[] = [];
  @Local plansState: 'idle' | 'loading' | 'ok' | 'failed' = 'idle';

  // 商店页签
  @Local shop: FanboxBoothShop | null = null;
  @Local shopState: 'idle' | 'loading' | 'ok' | 'empty' | 'failed' = 'idle';

  private creatorId: string = '';
  private pageStack: NavPathStack = new NavPathStack();
  /** 外层 List 视口高（windowHeight 起估，onAreaChange 校准；Tabs 需精确让位吸顶固定区） */
  @Local listHeight: number = PixState.windowHeight;
  /** paginateCreator 返回的每页 URL（索引即页序） */
  private pageUrls: string[] = [];
  /** 下一个待加载页下标（pageUrls[0] 在首载时消耗） */
  private nextPageIndex: number = 0;

  private handleReady(ctx: NavDestinationContext): void {
    this.pageStack = ctx.pathStack;
    const p = ctx.pathInfo.param as Object | undefined;
    if (p instanceof FanboxCreatorRouteParams) {
      this.creatorId = p.creatorId;
      this.activeIndex = p.postsFirst ? TAB_POSTS : TAB_PROFILE;
    } else if (typeof p === 'string') {
      this.creatorId = p;
    }
    if (this.creatorId.length === 0) {
      logger.error('missing creatorId param');
      this.headerState = 'failed';
      this.postsState = 'failed';
      return;
    }
    this.loadDetail();
    this.loadFirstPosts();
  }

  private async loadDetail(): Promise<void> {
    if (this.detail !== null) {
      this.headerState = 'ok';
      return;
    }
    this.headerState = 'loading';
    try {
      const detail = await fanboxService.getCreator(this.creatorId);
      if (detail !== null) {
        this.detail = detail;
        this.isFollowing = detail.isFollowing;
        this.resolveHeroUrl(detail);
        this.headerState = 'ok';
        // 浏览历史：详情就绪即记录（DAO 按 creatorId 判重，重复浏览只刷新时间）
        historyVM.addFanboxCreatorHistory(detail);
        // 商店页签已在前台时补拉（懒加载先于详情就绪的场景）
        if (this.activeIndex === TAB_SHOP) {
          this.loadShop();
        }
      } else {
        this.headerState = 'failed';
      }
    } catch (e) {
      const err = e as FanboxApiError;
      logger.error(`getCreator failed: ${err.message}`);
      this.headerState = 'failed';
    }
  }

  private async loadFirstPosts(): Promise<void> {
    this.pageUrls = [];
    this.nextPageIndex = 0;
    try {
      this.pageUrls = await fanboxService.listCreatorPageUrls(this.creatorId, 10);
      if (this.pageUrls.length === 0) {
        this.posts = [];
        this.postsState = 'empty';
        return;
      }
      const items = await fanboxService.listCreatorPosts(this.pageUrls[0]);
      this.nextPageIndex = 1;
      this.posts = items;
      this.postsState = items.length === 0 ? 'empty' : 'ok';
    } catch (e) {
      const err = e as FanboxApiError;
      logger.error(`listCreatorPosts failed: ${err.message}`);
      this.postsState = 'failed';
    }
  }

  private async loadMorePosts(): Promise<void> {
    if (this.isLoadingMore || this.isRefreshing || this.nextPageIndex >= this.pageUrls.length) {
      return;
    }
    this.isLoadingMore = true;
    try {
      const pageUrl = this.pageUrls[this.nextPageIndex];
      this.nextPageIndex++;
      const items = await fanboxService.listCreatorPosts(pageUrl);
      const seen = new Set<string>();
      this.posts.forEach((p: FanboxPostItem) => seen.add(p.id));
      const merged = this.posts.slice();
      for (const post of items) {
        if (!seen.has(post.id)) {
          merged.push(post);
          seen.add(post.id);
        }
      }
      this.posts = merged;
    } catch (e) {
      logger.error(`load more posts failed: ${(e as Error).message}`);
      toastUtil.showToast({ message: $r('app.string.load_more_failed') });
    } finally {
      this.isLoadingMore = false;
    }
  }

  private async loadPlans(): Promise<void> {
    if (this.plansState === 'loading' || this.plansState === 'ok') {
      return;
    }
    this.plansState = 'loading';
    try {
      this.plans = await fanboxService.listCreatorPlans(this.creatorId);
      this.plansState = 'ok';
    } catch (e) {
      logger.error(`listCreatorPlans failed: ${(e as Error).message}`);
      this.plansState = 'failed';
    }
  }

  private async loadShop(): Promise<void> {
    if (this.shopState === 'loading' || this.shopState === 'ok') {
      return;
    }
    // 详情未就绪：等 loadDetail 成功后补拉（activeIndex 已在商店页签）
    if (this.detail === null) {
      return;
    }
    if (!this.detail.hasBoothShop) {
      this.shopState = 'empty';
      return;
    }
    this.shopState = 'loading';
    try {
      const shop = await fanboxService.getBoothShop(this.detail.userId,
        this.detail.creator.hasAdultContent);
      this.shop = shop;
      this.shopState = shop !== null ? 'ok' : 'empty';
    } catch (e) {
      logger.error(`getBoothShop failed: ${(e as Error).message}`);
      this.shopState = 'failed';
    }
  }

  /** 页签切换（点击页签行与左右滑动共用入口）；方案/商店懒加载 */
  private switchTab(index: number): void {
    this.activeIndex = index;
    if (index === TAB_PLANS) {
      this.loadPlans();
    } else if (index === TAB_SHOP) {
      this.loadShop();
    }
  }

  /** 页签内滚动组件与外层 List 的联动配置：下滑先塌头，上滑先回自身 */
  private get nestedScrollOptions(): NestedScrollOptions {
    return { scrollForward: NestedScrollMode.PARENT_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST };
  }

  /** hero 背景图：创作者封面优先，无封面从展示图随机一张，都没有留空（主题色打底） */
  private resolveHeroUrl(detail: FanboxCreatorDetail): void {
    let url = detail.creator.coverImageUrl;
    if (url.length === 0 && detail.profileImages.length > 0) {
      const idx = Math.floor(Math.random() * detail.profileImages.length);
      url = detail.profileImages[idx];
    }
    this.heroUrl = url;
  }

  /** 个人资料页展示图点击看大图（点击哪张从哪张起） */
  private openProfileViewer(index: number): void {
    const detail = this.detail;
    if (detail !== null && index >= 0 && index < detail.profileImages.length) {
      openFanboxImageViewer(detail.profileImages, index, detail.creator.name, detail.creator.name,
        '', detail.creator.creatorId);
    }
  }

  private headerTitle(): string {
    const detail = this.detail;
    if (detail !== null) {
      return detail.creator.name.length > 0 ? detail.creator.name : detail.creator.creatorId;
    }
    return this.creatorId;
  }

  /** 吸顶固定区总高：磨砂顶栏 + 页签行（Tabs 与内层滚动据此精确让位） */
  private get pinnedHeight(): number {
    return frostedBarHeight() + TABS_ROW_HEIGHT;
  }

  private planFeeText(plan: FanboxPlanItem): ResourceStr {
    return plan.fee > 0 ? $r('app.string.fanbox_fee_per_month', plan.fee) : $r('app.string.fanbox_free');
  }

  /** 关注/取关创作者（follow.create/delete 传 pixiv userId，非 creatorId） */
  private async toggleFollow(): Promise<void> {
    const detail = this.detail;
    if (detail === null || this.followPending) {
      return;
    }
    const userId = detail.userId.length > 0 ? detail.userId : detail.creator.userId;
    if (userId.length === 0) {
      toastUtil.showToast({ message: $r('app.string.fanbox_get_user_id_failed') });
      return;
    }
    this.followPending = true;
    try {
      if (this.isFollowing) {
        await fanboxService.unfollowCreator(userId);
        this.isFollowing = false;
        toastUtil.showToast({ message: $r('app.string.fanbox_unfollowed_toast') });
      } else {
        await fanboxService.followCreator(userId);
        this.isFollowing = true;
        toastUtil.showToast({ message: $r('app.string.followed') });
      }
    } catch (e) {
      const err = e as FanboxApiError;
      logger.error(`toggle follow failed: ${err.message}`);
      toastUtil.showToast({
        message: err.statusCode === 401 ? $r('app.string.fanbox_need_login_toast')
          : $r('app.string.fanbox_operation_failed')
      });
    } finally {
      this.followPending = false;
    }
  }

  build() {
    NaviContainer({
      hideTitleBar: true,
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
    Stack() {
      // 联动滚动：外层 List 收纳头部（hero + 头像行随滚动划出），页签行作为
      // ListItemGroup 的 sticky header 吸顶；各页签内滚动组件经 nestedScroll
      // 与外层链接——下滑先塌头再滚内容，上滑先回内容再还原头部
      List() {
        ListItem() {
          this.HeaderArea()
        }
        ListItemGroup({ header: this.TabsRow() }) {
          ListItem() {
            Tabs({ index: this.activeIndex }) {
              TabContent() {
                this.ProfileTab()
              }

              TabContent() {
                this.PostsTab()
              }

              TabContent() {
                this.PlansTab()
              }

              TabContent() {
                this.ShopTab()
              }
            }
            // 自带页签栏隐藏（barHeight 0），吸顶页签行由 TabsRow 自绘；
            // 高度 = 视口 − 吸顶固定区：塌头完成后内层列表底边恰贴屏幕底
            .barHeight(0)
            .scrollable(true)
            .onChange((index: number) => {
              this.switchTab(index)
            })
            .width('100%')
            .height(this.listHeight - this.pinnedHeight)
          }
        }
      }
      .sticky(StickyStyle.Header)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      // 内容起始让位磨砂顶栏（对齐 IllustDetailPage）：初始背景图完整显示在顶栏下方，
      // 上滑时内容从栏下穿过被模糊；sticky header 吸顶位置即 contentStartOffset
      .contentStartOffset(frostedBarHeight())
      .width('100%')
      .height('100%')
      .onAreaChange((_oldArea: Area, newArea: Area) => {
        if (typeof newArea.height === 'number') {
          this.listHeight = newArea.height;
        }
      })

      // 磨砂顶栏：绝对定位悬浮，滚动内容从栏下穿过被模糊（对齐插画/小说/画师详情页）
      FrostedTopBar({
        title: this.headerTitle(),
        onBack: () => {
          this.pageStack.pop()
        }
      })
        .width('100%')
        .position({ x: 0, y: 0 })
    }
    .width('100%')
    .height('100%')
  }

  /**
   * 吸顶页签行（外层 List 的 sticky header）：吸顶时钉在 contentStartOffset 处
   * （即磨砂顶栏下缘），页签行本体不透明背景，防止内容透出
   */
  @Builder
  TabsRow() {
    Column() {
      Row() {
        this.TabItem($r('app.string.fanbox_tab_profile'), TAB_PROFILE)
        this.TabItem($r('app.string.fanbox_tab_posts'), TAB_POSTS)
        this.TabItem($r('app.string.fanbox_tab_plans'), TAB_PLANS)
        this.TabItem($r('app.string.fanbox_tab_shop'), TAB_SHOP)
      }
      .height(TABS_ROW_HEIGHT)
      .width('100%')
      .backgroundColor($r('sys.color.background_primary'))
    }
    .width('100%')
    .hitTestBehavior(HitTestMode.None)
    .zIndex(10)
  }

  @Builder
  TabItem(title: ResourceStr, index: number) {
    Column({ space: 3 }) {
      Text(title)
        .fontSize(15)
        .fontWeight(this.activeIndex === index ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.activeIndex === index ? PixState.currentThemeColor : $r('sys.color.font_secondary'))
      Divider()
        .width(24)
        .strokeWidth(2)
        .color(this.activeIndex === index ? PixState.currentThemeColor : Color.Transparent)
    }
    .padding({ top: 6, bottom: 2 })
    .height('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      this.switchTab(index)
    })
  }

  /** 顶部 hero 区域：背景图（封面/随机展示图）+ 半叠头像 + 名称 + 关注/赞助徽标 */
  @Builder
  HeaderArea() {
    if (this.headerState === 'loading') {
      Row({ space: 10 }) {
        LoadingProgress()
          .width(24)
          .height(24)
          .color($r('sys.color.font_secondary'))
        Text($r('app.string.loading_info'))
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%')
      .padding({ top: 14, bottom: 10 })
      .justifyContent(FlexAlign.Center)
    } else if (this.headerState === 'failed') {
      Row({ space: 12 }) {
        Text(`@${this.creatorId}`)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Button($r('app.string.retry'))
          .fontSize(13)
          .height(30)
          .onClick(() => {
            this.loadDetail()
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 10 })
      .alignItems(VerticalAlign.Center)
    } else if (this.detail !== null) {
      Column() {
        // 背景层：创作者封面（网页端同款），无封面用主题色打底
        Stack() {
          if (this.heroUrl.length > 0) {
            PixivImageComponent({
              imageUrl: this.heroUrl,
              imageObjectFit: ImageFit.Cover,
              imageBorder: { radius: 0 }
            })
              .width('100%')
              .height('100%')
          } else {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor(PixState.currentThemeColor)
          }
          // 底部渐隐：衔接头像信息区，避免生硬断层（上半透明，下半渐入页面底色）
          Column()
            .width('100%')
            .height('100%')
            .linearGradient({
              angle: 180,
              colors: [['#00000000', 0.5], [$r('sys.color.background_primary'), 1]]
            })
        }
        .width('100%')
        .height(150)
        .onClick(() => {
          if (this.heroUrl.length > 0) {
            const detail = this.detail;
            const name = detail?.creator.name ?? '';
            openFanboxImageViewer([this.heroUrl], 0, name, name, '', detail?.creator.creatorId ?? '');
          }
        })

        // 信息行：头像半叠在背景图下缘上
        Row({ space: 12 }) {
          PixivImageComponent({
            imageUrl: this.detail.creator.iconUrl,
            imageObjectFit: ImageFit.Cover,
            imageBorder: { radius: 32 }
          })
            .width(64)
            .height(64)
            .margin({ top: -32 })
            .border({ width: 2, color: $r('sys.color.background_primary') })
            .shadow({ radius: 8, color: '#33000000', offsetX: 0, offsetY: 2 })

          Column({ space: 3 }) {
            Row({ space: 6 }) {
              Text(this.detail.creator.name.length > 0 ? this.detail.creator.name : this.detail.creator.creatorId)
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('sys.color.font_primary'))
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(1)
              if (this.detail.isSupported) {
                Text($r('app.string.fanbox_sponsoring'))
                  .fontSize(10)
                  .fontColor(PixState.currentThemeColor)
                  .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                  .borderRadius(8)
                  .backgroundColor($r('sys.color.comp_background_tertiary'))
              }
            }
            .width('100%')
            Text(`@${this.detail.creator.creatorId}`)
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          // 关注/已关注按钮（右对齐；点击切换关注状态）
          Button({ type: ButtonType.Normal }) {
            if (this.followPending) {
              LoadingProgress()
                .width(16)
                .height(16)
                .color(this.isFollowing ? $r('sys.color.font_secondary') : Color.White)
            } else if (this.isFollowing) {
              Text($r('app.string.followed'))
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_secondary'))
            } else {
              Text($r('app.string.fanbox_follow_button'))
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
            }
          }
          .height(32)
          .padding({ left: 16, right: 16 })
          .borderRadius(16)
          .backgroundColor(this.isFollowing
            ? $r('sys.color.comp_background_tertiary') : PixState.currentThemeColor)
          .enabled(!this.followPending)
          .margin({ top: 16 })
          .onClick(() => {
            this.toggleFollow();
          })
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 6 })
        .alignItems(VerticalAlign.Top)
      }
      .width('100%')
    }
  }

  /** 个人资料页签：展示图 / 状态徽标 / 简介 / 外部链接 */
  @Builder
  ProfileTab() {
    if (this.headerState === 'loading') {
      Column({ space: 12 }) {
        LoadingProgress()
          .width(32)
          .height(32)
          .color($r('sys.color.font_secondary'))
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else if (this.headerState === 'failed' || this.detail === null) {
      Column({ space: 16 }) {
        Text($r('app.string.load_failed_check_network'))
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
        Button($r('app.string.retry'))
          .onClick(() => {
            this.loadDetail()
          })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else {
      Scroll() {
        Column({ space: 14 }) {
          if (this.detail.profileImages.length > 0) {
            List({ space: 8 }) {
              ForEach(this.detail.profileImages, (url: string, index: number) => {
                ListItem() {
                  PixivImageComponent({
                    imageUrl: url,
                    imageObjectFit: ImageFit.Cover,
                    imageBorder: { radius: 10 }
                  })
                    .width(120)
                    .height(80)
                    .onClick(() => {
                      this.openProfileViewer(index);
                    })
                }
              }, (url: string, index: number) => `${url}_${index}`)
            }
            .listDirection(Axis.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
          }

          Row({ space: 6 }) {
            if (this.detail.category.length > 0) {
              Text(fanboxCategoryLabel(this.detail.category))
                .fontSize(10)
                .fontColor($r('sys.color.font_secondary'))
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                .borderRadius(8)
                .backgroundColor($r('sys.color.comp_background_tertiary'))
            }
            if (this.detail.isAcceptingRequest) {
              Text($r('app.string.fanbox_accept_commissions'))
                .fontSize(10)
                .fontColor($r('sys.color.font_secondary'))
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                .borderRadius(8)
                .backgroundColor($r('sys.color.comp_background_tertiary'))
            }
            if (this.detail.isStopped) {
              Text($r('app.string.fanbox_stopped_updating'))
                .fontSize(10)
                .fontColor($r('sys.color.font_secondary'))
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                .borderRadius(8)
                .backgroundColor($r('sys.color.comp_background_tertiary'))
            }
          }
          .width('100%')

          if (this.detail.creator.description.length > 0) {
            Text(this.detail.creator.description)
              .fontSize(13)
              .fontColor($r('sys.color.font_secondary'))
              .lineHeight(20)
              .width('100%')
          }

          if (this.detail.profileLinks.length > 0) {
            Column({ space: 8 }) {
              ForEach(this.detail.profileLinks, (url: string) => {
                this.LinkRow(url)
              }, (url: string) => url)
            }
            .width('100%')
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding(16)
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .nestedScroll(this.nestedScrollOptions)
      .align(Alignment.TopStart)
    }
  }

  @Builder
  LinkRow(url: string) {
    Row({ space: 8 }) {
      Text(url)
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .width('100%')
    .padding({ top: 10, bottom: 10, left: 12, right: 12 })
    .borderRadius(10)
    .backgroundColor($r('sys.color.comp_background_tertiary'))
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      JumpUtil.goToWeb(url);
    })
  }

  /** 投稿页签：pageUrls 逐页加载 */
  @Builder
  PostsTab() {
    Refresh({ refreshing: this.isRefreshing }) {
      List({ space: 12 }) {
        if (this.postsState === 'loading') {
          // ListItemGroup 在 lanes 多列模式下独占一行，状态视图不被挤进单列
          ListItemGroup() {
            ListItem() {
              Column({ space: 12 }) {
                LoadingProgress()
                  .width(28)
                  .height(28)
                  .color($r('sys.color.font_secondary'))
              }
              .width('100%')
              .padding({ top: 32, bottom: 32 })
              .justifyContent(FlexAlign.Center)
            }
          }
        } else if (this.postsState === 'failed') {
          ListItemGroup() {
            ListItem() {
              Column({ space: 10 }) {
                Text($r('app.string.load_failed_check_network'))
                  .fontSize(12)
                  .fontColor($r('sys.color.font_tertiary'))
                Button($r('app.string.retry'))
                  .fontSize(14)
                  .height(34)
                  .onClick(() => {
                    this.loadFirstPosts()
                  })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding(16)
              .borderRadius(16)
              .backgroundColor($r('sys.color.background_secondary'))
            }
          }
        } else if (this.postsState === 'empty') {
          ListItemGroup() {
            ListItem() {
              Text($r('app.string.fanbox_no_public_posts'))
                .fontSize(13)
                .fontColor($r('sys.color.font_tertiary'))
                .width('100%')
                .textAlign(TextAlign.Center)
                .margin({ top: 32, bottom: 32 })
            }
          }
        }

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
          .key((post: FanboxPostItem) => post.id)
          // 投稿分页累积场景必须懒加载（缺省全量渲染）；卡片无本地状态，默认节点复用安全
          .virtualScroll()

        ListItemGroup() {
          ListItem() {
            if (this.isLoadingMore) {
              LoadingProgress()
                .width(24)
                .height(24)
                .color($r('sys.color.font_secondary'))
                .margin({ top: 12, bottom: 20 })
            } else if (this.posts.length > 0 && this.nextPageIndex >= this.pageUrls.length) {
              Text($r('app.string.no_more'))
                .fontSize(12)
                .fontColor($r('sys.color.font_tertiary'))
                .margin({ top: 12, bottom: 20 })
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
      .nestedScroll(this.nestedScrollOptions)
      .onReachEnd(() => {
        this.loadMorePosts()
      })
      .padding({ left: 16, right: 16, top: 4, bottom: 24 })
    }
    .onRefreshing(() => {
      this.isRefreshing = false;
      this.loadFirstPosts();
    })
  }

  /** 方案页签：plan.listCreator */
  @Builder
  PlansTab() {
    if (this.plansState === 'loading' || this.plansState === 'idle') {
      Column({ space: 12 }) {
        LoadingProgress()
          .width(32)
          .height(32)
          .color($r('sys.color.font_secondary'))
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else if (this.plansState === 'failed') {
      Column({ space: 16 }) {
        Text($r('app.string.load_failed_check_network'))
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
        Button($r('app.string.retry'))
          .onClick(() => {
            this.loadPlans()
          })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else if (this.plans.length === 0) {
      Column() {
        Text($r('app.string.fanbox_no_public_plans'))
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else {
      List({ space: 10 }) {
        ForEach(this.plans, (plan: FanboxPlanItem) => {
          ListItem() {
            this.PlanCard(plan)
          }
        }, (plan: FanboxPlanItem) => plan.planId)
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      // 宽屏多列（手机 1 列；平板/窗口按断点增至 2-4 列），行优先排列
      .lanes(ListColumnsTemplate(PixState.widthBp), 10)
      .nestedScroll(this.nestedScrollOptions)
      .padding({ left: 16, right: 16, top: 8, bottom: 24 })
    }
  }

  @Builder
  PlanCard(plan: FanboxPlanItem) {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        if (plan.coverImageUrl.length > 0) {
          PixivImageComponent({
            imageUrl: plan.coverImageUrl,
            imageObjectFit: ImageFit.Cover,
            imageBorder: { radius: 10 }
          })
            .width(52)
            .height(52)
        }
        Column({ space: 2 }) {
          Text(plan.title.length > 0 ? plan.title : $r('app.string.fanbox_plan'))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.planFeeText(plan))
            .fontSize(12)
            .fontColor(PixState.currentThemeColor)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (plan.description.length > 0) {
        Text(plan.description)
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .lineHeight(18)
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }

      // 赞助按钮：跳 App 内 WebView 支付页（共享登录态）
      Row() {
        Button(plan.fee > 0 ? $r('app.string.fanbox_sponsor_fee', plan.fee) : $r('app.string.fanbox_join_plan'))
          .fontSize(13)
          .height(34)
          .backgroundColor(PixState.currentThemeColor)
          .onClick(() => {
            this.openPlanSponsor(plan);
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(12)
    .borderRadius(14)
    .backgroundColor($r('sys.color.background_secondary'))
    // 整卡点击进方案详情页（按钮区域点击不冒泡到卡片）
    .onClick(() => {
      PixState.pushPage('fanbox_plan_detail', new FanboxPlanDetailParams(plan), true);
    })
  }

  /** 赞助方案：App 内 WebView 打开 FANBOX 方案支付页 */
  private openPlanSponsor(plan: FanboxPlanItem): void {
    PixState.pushPage('fanbox_web',
      new FanboxWebPageParams(plan.title.length > 0 ? plan.title
        : toastUtil.getResourceString($r('app.string.fanbox_sponsor_web_title')),
        fanboxPlanWebUrl(plan.creator.creatorId, plan.planId)), true);
  }

  /** 商店页签：Booth（pixiv 旗下电商）；条目与店铺跳外部浏览器 */
  @Builder
  ShopTab() {
    if (this.shopState === 'failed') {
      Column({ space: 16 }) {
        Text($r('app.string.load_failed_check_network'))
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
        Button($r('app.string.retry'))
          .onClick(() => {
            this.loadShop()
          })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else if (this.shopState === 'empty') {
      Column() {
        Text($r('app.string.fanbox_no_shop'))
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else if (this.shop === null) {
      if (this.headerState === 'failed') {
        Column({ space: 16 }) {
          Text($r('app.string.load_failed_check_network'))
            .fontSize(14)
            .fontColor($r('sys.color.font_secondary'))
          Button($r('app.string.retry'))
            .onClick(() => {
              this.loadDetail()
            })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      } else {
        Column({ space: 12 }) {
          LoadingProgress()
            .width(32)
            .height(32)
            .color($r('sys.color.font_secondary'))
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      }
    } else {
      List({ space: 10 }) {
        // ListItemGroup 在 lanes 多列模式下独占一行：店铺信息行与底部按钮横跨整行
        ListItemGroup() {
          ListItem() {
            Row({ space: 8 }) {
              Text(this.shop.accountName.length > 0 ? this.shop.accountName : $r('app.string.fanbox_booth_shop'))
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Text($r('app.string.fanbox_shop_total', this.shop.totalCount))
                .fontSize(12)
                .fontColor($r('sys.color.font_tertiary'))
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
          }
        }

        ForEach(this.shop.items, (item: FanboxBoothItem) => {
          ListItem() {
            this.BoothItemRow(item)
          }
        }, (item: FanboxBoothItem) => item.id)

        ListItemGroup() {
          ListItem() {
            Button($r('app.string.fanbox_view_on_booth'))
              .fontSize(14)
              .height(38)
              .width('100%')
              .margin({ top: 4 })
              .onClick(() => {
                if (this.shop !== null && this.shop.shopUrl.length > 0) {
                  JumpUtil.goToWeb(this.shop.shopUrl);
                }
              })
          }
        }
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      // 宽屏多列（手机 1 列；平板/窗口按断点增至 2-4 列），行优先排列
      .lanes(ListColumnsTemplate(PixState.widthBp), 10)
      .nestedScroll(this.nestedScrollOptions)
      .padding({ left: 16, right: 16, top: 8, bottom: 24 })
    }
  }

  @Builder
  BoothItemRow(item: FanboxBoothItem) {
    Row({ space: 12 }) {
      if (item.imageUrl.length > 0) {
        PixivImageComponent({
          imageUrl: item.imageUrl,
          imageObjectFit: ImageFit.Cover,
          imageBorder: { radius: 10 }
        })
          .width(64)
          .height(64)
      }
      Column({ space: 4 }) {
        Text(item.name)
          .fontSize(14)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Row({ space: 6 }) {
          if (item.isAdult) {
            Text('R-18')
              .fontSize(10)
              .fontColor($r('sys.color.font_secondary'))
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
              .borderRadius(6)
              .backgroundColor($r('sys.color.comp_background_tertiary'))
          }
          if (item.priceText.length > 0) {
            Text(item.priceText)
              .fontSize(13)
              .fontColor(PixState.currentThemeColor)
          }
        }
        .alignItems(VerticalAlign.Center)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(14)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .width('100%')
    .padding(12)
    .borderRadius(14)
    .backgroundColor($r('sys.color.background_secondary'))
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      JumpUtil.goToWeb(item.url);
    })
  }
}
