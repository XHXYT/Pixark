import { favVM } from "../viewmodel/FavoriteViewModel";
import { PixState } from "../entryability/AppState";
import { LengthMetrics, SegmentButtonV2Items, TabSegmentButtonV2 } from '@kit.ArkUI';
import { WaterFlowView } from "../components/WaterFlowView";
import { UserListView } from "../components/UsersListView";
import { TabBuild } from "../common/entity/IndexEntity";
import { PixivIllust, PixivNovel } from "../services/PixivTypes";
import { NovelListView } from "../components/NovelListView";
import { appSettings, AppMode } from "../common/entity/SettingsModel";
import { SkeletonPlaceholder } from "../components/SkeletonPlaceholder";
import { ErrorStateView } from "../components/ErrorStateView";


@ComponentV2
export struct Favorite {

  @Local skeletonOpacity: number = 1;
  @Local scroller: Scroller = new Scroller();

  private intervalId: number = -1;
  private tabsController: TabsController = new TabsController();

  private filterTabItems: SegmentButtonV2Items = new SegmentButtonV2Items([
    { text: $r('app.string.all') },
    { text: $r('app.string.public') },
    { text: $r('app.string.private') },
  ]);

  // 瀑布流嵌套滚动选项（同主页：外层 List 优先）
  private nestedScrollOptions: NestedScrollOptions = {
    scrollForward: NestedScrollMode.PARENT_FIRST,
    scrollBackward: NestedScrollMode.SELF_FIRST
  };

  build() {
    Column() {
      if (favVM.isInitialLoading) {
        this.FavoriteSkeleton()
      } else {
        this.FavoriteContent()
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  FavoriteContent() {
    Tabs({ index: favVM.mainTabIndex, controller: this.tabsController, }) {
      ForEach(this.getTabList(), (item: TabBuild, index: number) => {
        TabContent() {
          this.tabContentBuilder(item.name)
        }.tabBar(this.MainTabBar(item.title, index))
      })
    }
    .width('100%')
    .layoutWeight(1)
    .barBackgroundColor($r('sys.color.background_primary'))
    .onChange((index: number) => {
      favVM.handleMainTabChange(index);
    })
  }

  // 顶部主 Tab：选中态跟随全局主题色
  @Builder
  MainTabBar(title: ResourceStr, index: number) {
    Column() {
      Text(title)
        .fontSize(16)
        .fontColor(favVM.mainTabIndex === index ? PixState.currentThemeColor : $r('sys.color.font_secondary'))
        .fontWeight(favVM.mainTabIndex === index ? FontWeight.Bold : FontWeight.Normal)
    }
    .justifyContent(FlexAlign.Center)
    .height('100%')
  }

  // 骨架屏
  @Builder
  FavoriteSkeleton() {
    Scroll() {
      Column({ space: 10 }) {
        // 模拟顶部的 Tab 栏
        Row({ space: 20 }) {
          Row()
            .borderRadius(4)
            .width(60).height(20)
            .opacity(this.skeletonOpacity) // 绑定透明度
            .backgroundColor($r('sys.color.comp_divider'))
            .animation({ duration: 800, curve: Curve.EaseInOut })
          Row()
            .borderRadius(4)
            .width(60).height(20)
            .opacity(this.skeletonOpacity) // 绑定透明度
            .backgroundColor($r('sys.color.comp_divider'))
            .animation({ duration: 800, curve: Curve.EaseInOut })
          Row()
            .borderRadius(4)
            .width(60).height(20)
            .opacity(this.skeletonOpacity) // 绑定透明度
            .backgroundColor($r('sys.color.comp_divider'))
            .animation({ duration: 800, curve: Curve.EaseInOut })
        }
        .width('100%')
        .justifyContent(FlexAlign.SpaceAround)
        .padding({ top: 15, bottom: 10 })
        // 模拟筛选器
        Row()
          .height(32)
          .width('100%')
          .borderRadius(16)
          .margin({ bottom: 10 })
          .opacity(this.skeletonOpacity)
          .backgroundColor($r('sys.color.comp_divider'))
          .animation({ duration: 800, curve: Curve.EaseInOut })
        // 模拟内容区：小说模式为列表占位，插画模式为瀑布流占位
        SkeletonPlaceholder({ blinkOpacity: this.skeletonOpacity })
      }
      .width('100%')
      .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
    }
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }

  aboutToAppear(): void {
    favVM.onReady();
    // 骨架屏闪烁动画
    this.intervalId = setInterval(() => {
      this.skeletonOpacity = this.skeletonOpacity === 1 ? 0.4 : 1;
    }, 800);
  }

  aboutToDisappear(): void {
    if (this.intervalId !== -1) clearInterval(this.intervalId);
  }

  getTabList(): TabBuild[] {
    const tabList: TabBuild[] = [
      { name: 'trend', title: $r('app.string.trend') },
      { name: 'collection', title: $r('app.string.collection') },
      { name: 'follow', title: $r('app.string.follow') },
    ]
    return tabList
  }

  /** 当前 Tab 数据列表是否为空（供错误态判定） */
  tabDataEmpty(name: string): boolean {
    if (name === 'follow') {
      return favVM.followList.length === 0;
    }
    if (appSettings.app_mode === AppMode.NOVEL) {
      return favVM.currentNovels.length === 0;
    }
    return favVM.currentIllustList.length === 0;
  }

  @Builder tabContentBuilder(name: string) {
    Column({ space: 10 }) {
      // 筛选器区域（PC 窗口模式收窄至 50% 并居中）
      Row() {
        TabSegmentButtonV2({
          items: this.filterTabItems,
          selectedIndex: favVM.filterIndex,
          onItemClicked: (tab) => { favVM.handleFilterChange(tab); }
        })
      }
      .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
      .width(PixState.windowMode ? '50%' : '100%')

      if (favVM.loadFailed && !favVM.isRefreshing && this.tabDataEmpty(name)) {
        // 加载失败且无内容：错误态 + 重试
        Column() {
          ErrorStateView({
            message: $r('app.string.loading_failed'),
            detail: favVM.loadError,
            onRetry: () => {
              favVM.loadCurrentTabData()
            }
          })
        }
        .width('100%')
        .layoutWeight(1)
      } else if (favVM.isRefreshing && this.tabDataEmpty(name)) {
        // 重试/首载当前 Tab 且无内容：骨架屏（与首载一致，而非下拉刷新指示器）
        Column() {
          SkeletonPlaceholder({ blinkOpacity: this.skeletonOpacity })
        }
        .width('100%')
        .layoutWeight(1)
      } else if ((name == 'trend' || name == 'collection') && appSettings.app_mode !== AppMode.NOVEL) {
        // 瀑布流：外层 List 负责滚动，瀑布流以内容高度嵌入并关闭自身裁剪，
        // 边缘卡片阴影画进留白不被截断
        Refresh({ refreshing: favVM.isRefreshing }) {
          List() {
            ListItem() {
              Column() {
                WaterFlowView({
                  illustList: favVM.currentIllustList,
                  nestedScroll: this.nestedScrollOptions,
                  clipContent: false,
                  withUnfavorite: name === 'collection',
                  onCardClick: (illust) => { favVM.handleIllustClick(illust); },
                  onUnfavorited: () => { favVM.reloadAfterUnfavorite(); },
                  onReachEnd: () => { favVM.loadMore(); }
                })
              }
            }
          }
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .contentEndOffset((PixState.bottomRectHeight === 0 ? PixState.PageMarginValue : PixState.bottomRectHeight) + this.parseBarHeightValue(PixState.TabBarHeight))
        }
        .layoutWeight(1)
        .onRefreshing(async () => { await favVM.loadCurrentTabData() })
      } else {
        Refresh({ refreshing: favVM.isRefreshing }) {
          if (name == 'follow') {
            // 关注用户列表
            UserListView({
              contentEndOffset: this.parseBarHeightValue(PixState.TabBarHeight),
              userPres: favVM.followList,
              isFollow: true,
              onButtonClick: (result: boolean, err?: string) => { },
              onImageClick: (illust: PixivIllust) => { favVM.handleIllustClick(illust) },
              onReachEnd: () => { favVM.loadMore(); }
            })
          } else {
            // 小说列表（动态/收藏）
            NovelListView({
              contentEndOffset: this.parseBarHeightValue(PixState.TabBarHeight),
              novelList: favVM.currentNovels,
              withUnfavorite: name === 'collection',
              onItemClick: (novel: PixivNovel) => {
              },
              onUnfavorited: () => { favVM.reloadAfterUnfavorite(); },
              onReachEnd: () => { favVM.loadMore(); }
            })
          }
        }
        .layoutWeight(1)
        .onRefreshing(async () => { await favVM.loadCurrentTabData() })
      }
    }
    .width('100%').height('100%')
    .justifyContent(FlexAlign.Start)
  }

  parseBarHeightValue(value: string | number): number {
    if (typeof value == 'number') return value
    if (!value) return 0;
    const trimmed = value.trim();
    // 百分比直接返回 0
    if (trimmed.includes('%')) {
      return 0;
    }
    // 用正则提取数字（支持小数）
    const match = trimmed.match(/(\d+(\.\d+)?)/);
    return match ? parseFloat(match[1]) : 0;
  }

}
