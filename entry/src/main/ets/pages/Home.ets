import { BannerCarousel, BannerCardData } from "../components/BannerCarousel";
import { PixivImageComponent } from "../components/PixivImage";
import { PixState } from "../entryability/AppState";
import { PixivIllust, PixivNovel, PixivUser } from "../services/PixivTypes";
import { createLogger } from "../common/utils/Logger";
import { SnapShotUtils } from "../common/utils/SnapShotUtils";
import { homeViewModel } from "../viewmodel/HomeViewModel";
import { image } from "@kit.ImageKit";
import { DetailPageParams, NovelDetailParams } from "../common/entity/DetailEntity";
import { CardUtil } from "../common/utils/CardUtil";
import { WaterFlowView } from "../components/WaterFlowView";
import { UserDetailParams } from "../common/entity/UserDetailEntity";
import { appSettings } from "../common/entity/SettingsModel";
import { NovelListView } from "../components/NovelListView";
import { SkeletonPlaceholder } from "../components/SkeletonPlaceholder";
import { HomeBannerDisplayCount } from "../common/utils/breakpoint/BreakPoint";
import { FanboxPostItem, FanboxCreatorItem, FanboxCreatorRouteParams } from "../services/fanbox/FanboxModels";
import { FanboxPostListView } from "../components/FanboxPostListView";

const logger = createLogger('Home')


@ComponentV2
export struct Home {
  @Local skeletonOpacity: number = 1;
  private intervalId: number = -1;

  /** spotlight / FANBOX 推荐创作者业务数据 → 通用轮播卡片（业务映射收在调用处，组件不感知业务类型） */
  @Computed
  get bannerCards(): BannerCardData[] {
    const cards: BannerCardData[] = [];
    if (appSettings.fanbox_mode) {
      for (const item of homeViewModel.fanboxBannerItems) {
        const card = new BannerCardData();
        card.imageUrl = item.coverUrl;
        card.title = item.creator.name.length > 0 ? item.creator.name : item.creator.creatorId;
        card.subtitle = `@${item.creator.creatorId}`;
        cards.push(card);
      }
      return cards;
    }
    // 小说模式：推荐小说第 2 页（与主列表/搜索热门标签均不重复）
    if (appSettings.novel_mode) {
      for (const item of homeViewModel.novelBannerItems) {
        const card = new BannerCardData();
        card.imageUrl = item.coverUrl;
        card.title = item.title;
        card.subtitle = item.subtitle;
        cards.push(card);
      }
      return cards;
    }
    for (const article of homeViewModel.spotlightList) {
      const card = new BannerCardData();
      card.imageUrl = article.thumbnail;
      card.title = article.title;
      cards.push(card);
    }
    return cards;
  }

  build() {
    if (homeViewModel.isInitialLoading) {
      this.HomeSkeleton()
    } else {
      this.HomeContent()
    }
  }

  aboutToAppear(): void {
    // 骨架屏闪烁动画
    this.intervalId = setInterval(() => {
      this.skeletonOpacity = this.skeletonOpacity === 1 ? 0.4 : 1;
    }, 800);
  }

  aboutToDisappear(): void {
    if (this.intervalId !== -1) {
      clearInterval(this.intervalId);
    }
  }

  @Builder
  HomeContent() {
    // 加载失败且无内容可展示：显示错误态（信息 + 重试），避免整页只有两个空标题
    if (homeViewModel.loadError !== '' && this.isMainContentEmpty()) {
      this.HomeError()
    } else {
      Refresh({ refreshing: homeViewModel.isRefreshing }) {
        List({ scroller: homeViewModel.listScroller }) {
          // 顶部亮点 / FANBOX 推荐创作者轮播
          ListItem() {
            BannerCarousel({
              cards: this.bannerCards,
              autoPlayInterval: 6000,
              cardMargin: PixState.widthBp < 2 ? PixState.PageMarginValue - 9 : 0,
              onCardClick: (index: number) => {
                if (appSettings.fanbox_mode) {
                  const item = homeViewModel.fanboxBannerItems[index];
                  if (item) {
                    PixState.pushPage('fanbox_creator',
                      new FanboxCreatorRouteParams(item.creator.creatorId, false), true);
                  }
                } else if (appSettings.novel_mode) {
                  // 小说模式轮播：进小说详情
                  const item = homeViewModel.novelBannerItems[index];
                  if (item) {
                    const params: NovelDetailParams = { id: item.novelId };
                    PixState.pushPage('novel_detail', params, true);
                  }
                } else {
                  const article = homeViewModel.spotlightList[index];
                  if (article) {
                    PixState.pushPage('spotlight', article, true);
                  }
                }
              },
              onCardLongPress: (index: number) => {
                if (!appSettings.fanbox_mode && !appSettings.novel_mode) {
                  // 长按轮播图进入 Pixivision 专题列表（更多数据页）
                  PixState.pushPage('spotlight_list', null, true);
                }
              }
            })
          }

          // 推荐作者 / FANBOX 精选创作者：标题同样 sticky 吸顶（FANBOX 模式无推荐创作者时整区隐藏）
          if (!appSettings.fanbox_mode || homeViewModel.fanboxCreators.length > 0) {
            ListItemGroup({ header: this.SectionHeader(this.authorSectionTitle()) }) {
              ListItem() {
                if (appSettings.fanbox_mode) {
                  this.FanboxFeaturedCreators()
                } else {
                  List({ space: 5 }) {
                    ForEach(homeViewModel.recommendedUsers, (user: PixivUser) => {
                      ListItem() {
                        Column() {
                          PixivImageComponent({
                            imageUrl: user.profile_image_urls.medium,
                            imageWidth: 50,
                            imageHeight: 50,
                            imageBorder: { radius: 50 }
                          })
                          Text(user.name)
                            .constraintSize({ maxWidth: 65 })
                            .margin({ top: 3 })
                            .fontSize(12)
                            .maxLines(1)
                        }
                      }
                      .onClick(() => {
                        // 按当前模式定位默认作品类型：小说模式进画师页直接看小说，插画模式看插画
                        const params: UserDetailParams = {
                          id: user.id,
                          user: user,
                          worksType: appSettings.novel_mode ? 'novel' : 'illust'
                        };
                        PixState.pushPage('user_detail', params, true);
                      })
                    })
                  }
                  .padding(({ left: PixState.PageMarginValue, right: PixState.PageMarginValue }))
                  .listDirection(Axis.Horizontal)
                  .scrollBar(BarState.Off)
                  .margin({ bottom: 5 })
                  .width('100%')
                }
              }
            }
          }

          // 推荐插画 / 小说 / FANBOX 关注投稿：标题 sticky 吸顶，跟随滚动到顶部后停住并盖在内容上层
          ListItemGroup({ header: this.SectionHeader(this.contentSectionTitle()) }) {
            ListItem() {
              // 根据模式切换组件
              if (appSettings.fanbox_mode) {
                this.FanboxHomeContent()
              } else if (appSettings.novel_mode) {
                NovelListView({
                  contentEndOffset: 52,
                  nestedScroll: homeViewModel.nestedScrollOptions,
                  novelList: homeViewModel.recommendedNovels,
                  onItemClick: (novel: PixivNovel) => {
                  }
                })
              } else {
                WaterFlowView({
                  contentEndOffset: 52,
                  illustList: homeViewModel.recommendedIllusts,
                  nestedScroll: homeViewModel.nestedScrollOptions,
                  clipContent: false, // 嵌套非自滚：关闭裁剪让边缘卡片阴影画进留白
                  onCardClick: (illust) => {
                    this.onCardClick(illust)
                  }
                })
              }
            }
          }
        }
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .sticky(StickyStyle.Header)
        .margin({ right: PixState.rightAvoidWidth, left: PixState.leftAvoidWidth })
        .onReachEnd(() => {
          this.onOuterListReachEnd();
        })
      }
      .onRefreshing(async () => {
        await homeViewModel.loadHomeData(true)
      })
      .width('100%')
      .height('100%')
      .transition(TransitionEffect.OPACITY.animation({ duration: 250, curve: Curve.EaseOut }))
    }
  }

  // 首页加载失败错误态
  @Builder
  HomeError() {
    Column({ space: 14 }) {
      SymbolGlyph($r('sys.symbol.wifi_slash'))
        .fontSize(56)
        .fontColor([$r('sys.color.font_tertiary')])
      Text($r('app.string.loading_failed'))
        .fontSize(16)
        .fontColor($r('sys.color.font_secondary'))
      // 具体错误信息，便于排查网络问题
      Text(homeViewModel.loadError)
        .fontSize(12)
        .fontColor($r('sys.color.font_tertiary'))
        .textAlign(TextAlign.Center)
        .padding({ left: 40, right: 40 })
      Button($r('app.string.retry'))
        .controlSize(ControlSize.NORMAL)
        .buttonStyle(ButtonStyleMode.NORMAL)
        .margin({ top: 8 })
        .onClick(() => {
          homeViewModel.resetAndLoad()
        })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  /** FANBOX 精选创作者头像横滑区 */
  @Builder
  FanboxFeaturedCreators() {
    List({ space: 14 }) {
      ForEach(homeViewModel.fanboxCreators, (creator: FanboxCreatorItem) => {
        ListItem() {
          Column({ space: 5 }) {
            PixivImageComponent({
              imageUrl: creator.iconUrl,
              imageWidth: 56,
              imageHeight: 56,
              imageBorder: { radius: 28 }
            })
            Text(creator.name.length > 0 ? creator.name : creator.creatorId)
              .constraintSize({ maxWidth: 64 })
              .fontSize(11)
              .maxLines(1)
              .fontColor($r('sys.color.font_secondary'))
          }
          .alignItems(HorizontalAlign.Center)
        }
        .onClick(() => {
          PixState.pushPage('fanbox_creator',
            new FanboxCreatorRouteParams(creator.creatorId, false), true);
        })
      }, (creator: FanboxCreatorItem) => creator.creatorId)
    }
    .listDirection(Axis.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
    .margin({ bottom: 5 })
  }

  /** FANBOX 关注投稿流（未登录引导 / 空态 / 帖子列表 + 翻页） */
  @Builder
  FanboxHomeContent() {
    if (!homeViewModel.fanboxSessionReady) {
      this.FanboxLoginBanner()
    } else if (homeViewModel.fanboxPosts.length === 0) {
      this.FanboxEmptyTip()
    } else {
      FanboxPostListView({
        postList: homeViewModel.fanboxPosts,
        isLoadingMore: homeViewModel.fanboxIsLoadingMore,
        hasMore: homeViewModel.fanboxNextUrl.length > 0,
        contentEndOffset: 52,
        nestedScroll: homeViewModel.nestedScrollOptions,
        onCardClick: (p: FanboxPostItem) => {
          PixState.pushPage('fanbox_post_detail', p, true);
        },
        onCreatorClick: (p: FanboxPostItem) => {
          if (p.creatorId.length > 0) {
            PixState.pushPage('fanbox_creator',
              new FanboxCreatorRouteParams(p.creatorId, true), true);
          }
        }
      })
    }
  }

  /** FANBOX 未登录引导卡片 */
  @Builder
  FanboxLoginBanner() {
    Column({ space: 10 }) {
      Text($r('app.string.fanbox_not_logged_in'))
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
      Text($r('app.string.fanbox_login_hint'))
        .fontSize(12)
        .fontColor($r('sys.color.font_secondary'))
      Button($r('app.string.fanbox_go_login'))
        .fontSize(14)
        .height(36)
        .margin({ top: 4 })
        .onClick(() => {
          PixState.pushPage('fanbox_login', null, true);
        })
    }
    .padding(16)
    .borderRadius(16)
    .alignItems(HorizontalAlign.Start)
    .backgroundColor($r('sys.color.background_secondary'))
    .margin({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
  }

  /** FANBOX 已登录但关注流为空（关注的创作者还没有投稿） */
  @Builder
  FanboxEmptyTip() {
    Column({ space: 8 }) {
      Text($r('app.string.fanbox_followed_empty'))
        .fontSize(14)
        .fontColor($r('sys.color.font_secondary'))
      Text($r('app.string.fanbox_followed_empty_hint'))
        .fontSize(12)
        .fontColor($r('sys.color.font_tertiary'))
    }
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(16)
    .backgroundColor($r('sys.color.background_secondary'))
    .margin({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
  }

  // 首页骨架屏
  @Builder
  HomeSkeleton() {
    Scroll() {
      Column({ space: 15 }) {
        // 模拟 Banner 区域：宽屏与轮播同款并排张数（手机 1 张，md 2 张，lg/xl 3 张）
        Row({ space: 10 }) {
          ForEach(this.bannerSkeletonIds(), (id: number) => {
            Row()
              .layoutWeight(1)
              .height(150)
              .borderRadius(12)
              .backgroundColor($r('sys.color.comp_divider')) // 系统分割线颜色，偏灰
              .opacity(this.skeletonOpacity) // 绑定透明度
              .animation({ duration: 800, curve: Curve.EaseInOut })
          }, (id: number) => `banner_${id}`)
        }
        .width('100%')
        .margin({ top: 15 })
        // 模拟推荐作者区域
        Column({ space: 8 }) {
          Row()
            .borderRadius(6)
            .width(100)
            .height(20)
            .opacity(this.skeletonOpacity) // 绑定透明度
            .backgroundColor($r('sys.color.comp_divider'))
            .animation({ duration: 800, curve: Curve.EaseInOut })
          Row({ space: 15 }) {
            ForEach([1, 2, 3, 4, 5], (item: number) => {
              Column({ space: 4 }) {
                Row()
                // FANBOX 精选创作者头像 56 圆形，插画推荐作者 50
                  .borderRadius(appSettings.fanbox_mode ? 28 : 25)
                  .width(appSettings.fanbox_mode ? 56 : 50)
                  .height(appSettings.fanbox_mode ? 56 : 50)
                  .opacity(this.skeletonOpacity)
                  .backgroundColor($r('sys.color.comp_divider'))
                  .animation({ duration: 800, curve: Curve.EaseInOut })
                Row()
                  .borderRadius(4)
                  .width(appSettings.fanbox_mode ? 48 : 40)
                  .height(appSettings.fanbox_mode ? 10 : 12)
                  .opacity(this.skeletonOpacity)
                  .backgroundColor($r('sys.color.comp_divider'))
                  .animation({ duration: 800, curve: Curve.EaseInOut })
              }
            })
          }
          .width('100%')
        }
        .alignItems(HorizontalAlign.Start)

        // 模拟内容区（FANBOX 关注流 / 推荐插画瀑布流 / 小说列表）
        Column({ space: 8 }) {
          Row()
            .borderRadius(6)
            .width(100)
            .height(20)
            .opacity(this.skeletonOpacity) // 绑定透明度
            .backgroundColor($r('sys.color.comp_divider'))
            .animation({ duration: 800, curve: Curve.EaseInOut })
          SkeletonPlaceholder({ blinkOpacity: this.skeletonOpacity })
        }
        .alignItems(HorizontalAlign.Start)

      }
      .width('100%')
      .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
    }
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .height('100%')
    .align(Alignment.Top)
    .transition(TransitionEffect.OPACITY.animation({ duration: 250, curve: Curve.EaseOut }))
  }

  // 分区吸顶标题：盖在滚动内容上层，不再被卡片压在底下
  @Builder
  SectionHeader(title: ResourceStr) {
    Row() {
      this.Title(title)
    }
    .width('100%')
    .backgroundColor($r('sys.color.background_primary'))
    .zIndex(10)
  }

  @Builder
  Title(title: ResourceStr) {
    Text(title)
      .fontSize(18)
      .fontWeight(FontWeight.Bold)
      .margin(({ left: PixState.PageMarginValue, right: PixState.PageMarginValue, bottom: 8 }))
  }

  /** 骨架屏 Banner 占位张数：与 BannerCarousel 展示张数同断点配置 */
  private bannerSkeletonIds(): number[] {
    const ids: number[] = [];
    const count = HomeBannerDisplayCount(PixState.widthBp);
    for (let i = 0; i < count; i++) {
      ids.push(i);
    }
    return ids;
  }

  /** 加载失败判断：主内容区是否为空（决定是否显示错误态） */
  private isMainContentEmpty(): boolean {
    if (appSettings.fanbox_mode) {
      return homeViewModel.fanboxPosts.length === 0;
    }
    return homeViewModel.recommendedIllusts.length === 0 && homeViewModel.recommendedNovels.length === 0;
  }

  /**
   * 外层 List 触底分发的统一入口。
   * 外层 List 是本页唯一真实滚动者：内层列表（关注投稿流/推荐瀑布流/小说列表）挂在
   * ListItem 下，layoutWeight 不生效，按内容自适应高度，自身永不滚动（nestedScroll 形同虚设）；
   * 内层的 onReachEnd 在内容自适应形态下"末项永远在自身视口内"，任何布局/追加都会误触发，
   * 形成无触摸参与的自维持翻页链。分页必须由外层触底驱动：用户视觉到达已加载内容底部才翻页。
   */
  private onOuterListReachEnd(): void {
    if (appSettings.fanbox_mode) {
      homeViewModel.loadMoreFanboxPosts();
      return;
    }
    if (!PixState.isTest) {
      homeViewModel.loadMoreRecommended();
    }
  }

  /** 作者区标题 */
  private authorSectionTitle(): ResourceStr {
    if (appSettings.fanbox_mode) {
      return $r('app.string.fanbox_featured_creators');
    }
    return $r('app.string.recommend_author');
  }

  /** 内容区标题 */
  private contentSectionTitle(): ResourceStr {
    if (appSettings.fanbox_mode) {
      return $r('app.string.fanbox_following_posts');
    }
    return appSettings.novel_mode ? $r('app.string.recommend_novel') : $r('app.string.recommend_illust');
  }

  // 点击处理逻辑
  private async onCardClick(illust: PixivIllust) {
    const sourceCardId = CardUtil.getFlowItemIdByIndex(illust.id)
    try {
      this.getUIContext().getComponentSnapshot().get(sourceCardId, (err: BusinessError, pixelMap: image.PixelMap) => {
        if (err) {
          logger.error('截图失败，使用普通跳转', JSON.stringify(err));
          return;
        }
        SnapShotUtils.pixelMap = pixelMap;
        homeViewModel.hideCard(illust.id);
        // 查找当前插画在列表中的索引
        const index = homeViewModel.recommendedIllusts.findIndex(i => i.id === illust.id);
        const params: DetailPageParams = {
          id: illust.id,
          fromId: sourceCardId,
          illust: illust,
          swiperProvider: homeViewModel, // 传入共享的 ViewModel
          swiperIndex: index >= 0 ? index : 0 // 传入起始索引
        }
        PixState.pushPage('illust_detail', params, true);
      });
    } catch (e) {
      logger.error('点击处理异常', JSON.stringify(e));
    }
  }
}