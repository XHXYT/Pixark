import { BannerView } from "../components/BannerView";
import { PixivImageComponent } from "../components/PixivImage";
import { PixState } from "../entryability/AppState";
import { PixivIllust, PixivNovel, PixivUser } from "../services/PixivTypes";
import { createLogger } from "../common/utils/Logger";
import { SnapShotUtils } from "../common/utils/SnapShotUtils";
import { homeViewModel } from "../viewmodel/HomeViewModel";
import { image } from "@kit.ImageKit";
import { DetailPageParams } from "../common/entity/DetailEntity";
import { CardUtil } from "../common/utils/CardUtil";
import { WaterFlowView } from "../components/WaterFlowView";
import { UserDetailParams } from "../common/entity/UserDetailEntity";
import { appSettings } from "../common/entity/SettingsModel";
import { NovelListView } from "../components/NovelListView";
import { SkeletonPlaceholder } from "../components/SkeletonPlaceholder";

const logger = createLogger('Home')


@ComponentV2
export struct Home {

  @Local skeletonOpacity: number = 1;
  private intervalId: number = -1;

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
    if (this.intervalId !== -1) clearInterval(this.intervalId);
  }

  @Builder
  HomeContent() {
    // 加载失败且无内容可展示：显示错误态（信息 + 重试），避免整页只有两个空标题
    if (homeViewModel.loadError !== '' &&
      homeViewModel.recommendedIllusts.length === 0 &&
      homeViewModel.recommendedNovels.length === 0) {
      this.HomeError()
    } else {
    Refresh({ refreshing: homeViewModel.isRefreshing }) {      List({ scroller: homeViewModel.listScroller }) {
        // 顶部亮点
        ListItem() {
          BannerView({ bannerList: homeViewModel.spotlightList, swiperMargin: PixState.widthBp < 2 ? PixState.PageMarginValue - 9 : 0 })
        }
        // 推荐作者：标题同样 sticky 吸顶
        ListItemGroup({ header: this.SectionHeader($r('app.string.recommend_author')) }) {
          ListItem() {
            List({ space: 5 }) {
              ForEach(homeViewModel.recommendedUsers, (user: PixivUser) => {
                ListItem() {
                  Column() {
                    PixivImageComponent({ imageUrl: user.profile_image_urls.medium, imageWidth: 50, imageHeight: 50, imageBorder: { radius: 50 } })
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
        // 推荐插画 / 小说：标题 sticky 吸顶，跟随滚动到顶部后停住并盖在内容上层
        ListItemGroup({ header: this.SectionHeader(appSettings.novel_mode ? $r('app.string.recommend_novel') : $r('app.string.recommend_illust')) }) {
          ListItem() {
            // 根据模式切换组件
            if (appSettings.novel_mode) {
              NovelListView({
                contentEndOffset: 52,
                nestedScroll: homeViewModel.nestedScrollOptions,
                novelList: homeViewModel.recommendedNovels,
                onItemClick: (novel: PixivNovel) => {
                },
                onReachEnd: () => {
                  homeViewModel.loadMoreRecommended();
                }
              })
            } else {
              WaterFlowView({
                contentEndOffset: 52,
                illustList: homeViewModel.recommendedIllusts,
                nestedScroll: homeViewModel.nestedScrollOptions,
                clipContent: false, // 嵌套非自滚：关闭裁剪让边缘卡片阴影画进留白
                onCardClick: (illust) => { this.onCardClick(illust) },
                onReachEnd: () => {
                  if (!PixState.isTest) {
                    homeViewModel.loadMoreRecommended();
                  }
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
    }
    .onRefreshing(async () => { await homeViewModel.loadHomeData() })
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

  // 首页骨架屏
  @Builder
  HomeSkeleton() {
    Scroll() {
      Column({ space: 15 }) {
        // 模拟 Banner 区域
        Row()
          .width('100%')
          .height(150)
          .borderRadius(12)
          .backgroundColor($r('sys.color.comp_divider')) // 系统分割线颜色，偏灰
          .margin({ top: 15 })
          .opacity(this.skeletonOpacity) // 绑定透明度
          .animation({ duration: 800, curve: Curve.EaseInOut })
        // 模拟推荐作者区域
        Column({ space: 8 }) {
          Row()
            .borderRadius(6)
            .width(100).height(20)
            .opacity(this.skeletonOpacity) // 绑定透明度
            .backgroundColor($r('sys.color.comp_divider'))
            .animation({ duration: 800, curve: Curve.EaseInOut })
          Row({ space: 15 }) {
            ForEach([1, 2, 3, 4, 5], (item: number) => {
              Column({ space: 4 }) {
                Row()
                  .borderRadius(25)
                  .width(50).height(50)
                  .opacity(this.skeletonOpacity)
                  .backgroundColor($r('sys.color.comp_divider'))
                  .animation({ duration: 800, curve: Curve.EaseInOut })
                Row()
                  .borderRadius(4)
                  .width(40).height(12)
                  .opacity(this.skeletonOpacity)
                  .backgroundColor($r('sys.color.comp_divider'))
                  .animation({ duration: 800, curve: Curve.EaseInOut })
              }
            })
          }
          .width('100%')
        }
        .alignItems(HorizontalAlign.Start)
        // 模拟推荐插画瀑布流区域
        Column({ space: 8 }) {
          Row()
            .borderRadius(6)
            .width(100).height(20)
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
    .transition(TransitionEffect.OPACITY.animation({ duration: 250, curve: Curve.EaseOut }))
  }

  // 分区吸顶标题：盖在滚动内容上层，不再被卡片压在底下
  @Builder SectionHeader(title: ResourceStr) {
    Row() {
      this.Title(title)
    }
    .width('100%')
    .backgroundColor($r('sys.color.background_primary'))
    .zIndex(10)
  }

  @Builder Title(title: ResourceStr) {
    Text(title)
      .fontSize(18)
      .fontWeight(FontWeight.Bold)
      .margin(({ left: PixState.PageMarginValue, right: PixState.PageMarginValue, bottom: 8 }))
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