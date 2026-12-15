import { PixState, _PixState } from '../entryability/AppState';
import { TabBarAlignItems, TabBarJustifyContent, TabIconFontSize, TabBarPosition,
  TabTitleFontSize,
  TabBarWidth,
  WindowTabBarWidth,
  TabBarHeight,
  TabBarAvoidHeight,
  Window_BAR_HEIGHT} from '../common/utils/breakpoint/BreakPoint';
import { curves, LengthMetrics } from '@kit.ArkUI';
import { animation } from '../common/utils/AnimationUtil';
import { TabBuild } from '../common/entity/IndexEntity';
import { Home } from './Home';
import { SearchPage } from './Search';
import { Favorite } from './Favorite';
import { Rank } from './Rank';
import { homeViewModel } from '../viewmodel/HomeViewModel';
import { Login } from './Login';
import UIConstants from '../common/constants/UIConstants';
import { More } from './More';
import { FanboxCreatorsTab } from '../view/fanbox/FanboxCreatorsPage';
import { FanboxFollowingTab } from '../view/fanbox/FanboxFollowingPage';
import { createLogger } from '../common/utils/Logger';
import { appSettings, AppMode, UISettings } from '../common/entity/SettingsModel';
import { motion } from '@kit.MultimodalAwarenessKit';
import { HoldingHandleUtil } from '../common/utils/HoldingHandleUtil';
import { KeyCode } from '@kit.InputKit';
import { batchSelect } from '../components/BatchSelect';
import { globalCover, GlobalCoverHost } from '../components/GlobalCover';
import { ContinuationUtil } from '../common/utils/ContinuationUtil';


const logger = createLogger('Index')


@Entry
@ComponentV2
struct Index {

  @Local isEnabled: boolean = true

  // 允许自定义转换的页面的名称 自
  private allowedCustomTransitionFromPageNames: string[] =
    ['illust_detail',
    ];
  // 允许自定义转换的页面的名称 至
  private allowedCustomTransitionToPageNames: string[] =
    ['illust_detail',
    ];

  aboutToAppear() {
    logger.debug('Page aboutToAppear');
    // 启动适人握持
    HoldingHandleUtil.start((status: motion.HoldingHandStatus) => {
      this.handleHoldingStatusChange(status);
    })
  }

  aboutToDisappear(): void {
    // 停止适人握持
    HoldingHandleUtil.stop()
  }

  onBackPress(): boolean {
    // 全局全屏模态打开中：返回先关闭模态，不退出应用
    if (globalCover.visible) {
      globalCover.close()
      return true
    }
    // 批量选择模式：返回先退出选择，不退出应用
    if (batchSelect.active) {
      batchSelect.cancel()
      return true
    }
    return false
  }

  build() {
    // 存在账号信息显示内容
    if (PixState.isLoggedIn) {
      // PC 窗口模式：左侧固定侧边 Tab 栏 + 右侧内容区
      if (PixState.windowMode) {
        this.PcMainContent()
      } else {
        Navigation(PixState.pageStack) {
          this.MainContent()
        }
        .height('100%')
        .width('100%')
        .hideToolBar(true)
        .hideTitleBar(true)
        .mode(NavigationMode.Stack)
        .transition(TransitionEffect.OPACITY)
        // 应用接续：导航挂载后消费待恢复页面（冷启动/登录后到达）
        .onAppear(() => {
          ContinuationUtil.takePendingAndRestore();
        })
        // TODO 实现图片流一镜到底转场
        /*      .customNavContentTransition((from: NavContentInfo, to: NavContentInfo, operation: NavigationOperation) => {
                if ((!from || !to) || (!from.name || !to.name) || (!from.navDestinationId || !to.navDestinationId)) {
                  return undefined;
                }
                let fromParam: AnimateCallback = CustomTransition.getInstance().getAnimateParam(from.navDestinationId);
                let toParam: AnimateCallback = CustomTransition.getInstance().getAnimateParam(to.navDestinationId);
                CustomTransition.getInstance().operation = operation;
                // Follow the hand interaction transition.
                if (CustomTransition.getInstance().isInteractive) {
                  let customAnimation: NavigationAnimatedTransition = {
                    onTransitionEnd: () => {
                      this.isEnabled = true;
                      CustomTransition.getInstance().recoverState();
                      CustomTransition.getInstance().proxy = undefined;
                    },
                    transition: (transitionProxy: NavigationTransitionProxy) => {
                      CustomTransition.getInstance().proxy = transitionProxy;
                      this.isEnabled = false;
                      if (fromParam.onInteractive) {
                        fromParam.onInteractive();
                      }
                      if (toParam.onInteractive) {
                        toParam.onInteractive();
                      }
                    },
                    isInteractive: true
                  };
                  return customAnimation;
                }

                // User-defined transition routes are controlled by the from and to names.
                if (!this.isCustomTransitionEnabled(from.name, to.name)) {
                  return undefined;
                }

                // For the scene where button A is clicked to go to the custom transition and button B is clicked to go to the default transition,
                // it is necessary to judge whether the animation is registered to decide whether to go to the custom transition.
                // fromPage and toPage registerNavParam do not pass animation parameters, go to the default transition.
                if (!fromParam.animation && !toParam.animation) {
                  return undefined;
                }

                // After all judgments are completed, construct customAnimation to the system side call, execute the custom transition animation.
                let customAnimation: NavigationAnimatedTransition = {
                  onTransitionEnd: (isSuccess: boolean) => {
                    logger.debug(`current transition result is ${isSuccess}`);
                    this.isEnabled = true;
                  },
                  timeout: 1000,
                  transition: (transitionProxy: NavigationTransitionProxy) => {
                    this.isEnabled = false;
                    if (fromParam.animation) {
                      fromParam.animation(transitionProxy);
                    }
                    if (toParam.animation) {
                      toParam.animation(transitionProxy);
                    }
                  }
                };
                return customAnimation;
              })*/
      }
    }
    // 未登录显示登录页
    else {
      Login({ mode: 'main' })
    }
  }

  /** 全局全屏模态宿主（bindContentCover 内容） */
  @Builder
  CoverHost() {
    GlobalCoverHost()
  }

  @Builder
  MainContent() {
    Stack() {
      if (PixState.isLoading) {
        LoadingProgress()
          .width(40)
          .height(40)
          .margin({ bottom: 12 });
      }
      this.CustomTab()
    }
    .height('100%')
    .width('100%')
    .bindContentCover(globalCover.visible, this.CoverHost(), {
      modalTransition: ModalTransition.DEFAULT,
      onDisappear: () => {
        // 系统侧关闭（返回键等）后同步状态，供下次打开
        globalCover.close()
      }
    })
  }

  // PC 窗口模式布局
  @Builder
  PcMainContent() {
    // 最外层全屏路由：详情页等全屏页面覆盖整个窗口（含侧边栏）
    Navigation(PixState.fullScreenStack) {
      Row() {
      // 左侧边栏
      Column() {
        this.PcSidebarHeader()
        ForEach(this.getTabList(), (item: TabBuild, index: number) => {
          this.PcTabItem(item.title, index, item.icon, item.icon_fill)
        }, (item: TabBuild) => item.name)
      }
      .padding({ left: 16, right: 16 })
      .width(220)
      .height('100%')
      .backgroundColor($r('app.color.pc_sidebar_bg'))

      // 右侧内容区（栈空时显示当前 Tab 主页，栈非空时显示 NavDestination 子页）
      // 各主页同时存在避免切 Tab 重建（Visibility 切换而非 if 销毁/创建）
      Navigation(PixState.pageStack) {
        Stack() {
          if (PixState.isLoading) {
            LoadingProgress()
              .width(40)
              .height(40);
          }
          Stack() {
            if (appSettings.app_mode === AppMode.FANBOX) {
              Home()
                .visibility(PixState.currentTab === 0 ? Visibility.Visible : Visibility.Hidden)
              FanboxCreatorsTab()
                .visibility(PixState.currentTab === 1 ? Visibility.Visible : Visibility.Hidden)
              FanboxFollowingTab()
                .visibility(PixState.currentTab === 2 ? Visibility.Visible : Visibility.Hidden)
              SearchPage()
                .visibility(PixState.currentTab === 3 ? Visibility.Visible : Visibility.Hidden)
              More()
                .visibility(PixState.currentTab === 4 ? Visibility.Visible : Visibility.Hidden)
            } else {
              Home()
                .visibility(PixState.currentTab === 0 ? Visibility.Visible : Visibility.Hidden)
              Rank()
                .visibility(PixState.currentTab === 1 ? Visibility.Visible : Visibility.Hidden)
              Favorite()
                .visibility(PixState.currentTab === 2 ? Visibility.Visible : Visibility.Hidden)
              SearchPage()
                .visibility(PixState.currentTab === 3 ? Visibility.Visible : Visibility.Hidden)
              More()
                .visibility(PixState.currentTab === 4 ? Visibility.Visible : Visibility.Hidden)
            }
          }
          .width('100%')
          .height('100%')
          .margin({ top: 42 }) // 避让窗口右上角最小化/最大化/关闭三键
        }
        .width('100%')
        .height('100%')
      }
      .hideToolBar(true)
      .hideTitleBar(true)
      .mode(NavigationMode.Stack)
      .backgroundColor($r('sys.color.background_primary'))
      .layoutWeight(1)
      .height('100%')
    }
      .width('100%')
      .height('100%')
      .onAppear(() => {
        PixState.currentTab = Number(UISettings.main_show)
        // 应用接续：PC 窗口模式导航挂载后消费待恢复页面
        ContinuationUtil.takePendingAndRestore();
      })
    }
    .hideToolBar(true)
    .hideTitleBar(true)
    .mode(NavigationMode.Stack)
    .width('100%')
    .height('100%')
    .focusable(true)
    .onKeyEvent((event: KeyEvent) => {
      // ESC 键返回上一页（优先弹全屏栈）
      if (event.type === KeyType.Down && event.keyCode === KeyCode.KEYCODE_ESCAPE) {
        // 全局全屏模态打开中：ESC 先关闭模态
        if (globalCover.visible) {
          globalCover.close()
          return
        }
        PixState.popPage(true)
      }
    })
    .bindContentCover(globalCover.visible, this.CoverHost(), {
      modalTransition: ModalTransition.DEFAULT,
      onDisappear: () => {
        // 系统侧关闭（返回键等）后同步状态，供下次打开
        globalCover.close()
      }
    })
  }

  @Builder
  PcSidebarHeader() {
    Text('Pixark')
      .fontSize(22)
      .fontWeight(700)
      .fontColor($r('sys.color.font_primary'))
      .width('100%')
      .textAlign(TextAlign.Start)
      .padding({ left: 4, top: PixState.topRectHeight + 24, bottom: 16 })
  }

  @Builder
  PcTabItem(title: ResourceStr, index: number, tabIcon?: Resource, currentTabIcon?: Resource) {
    Row({ space: 12 }) {
      SymbolGlyph(PixState.currentTab === index ? currentTabIcon : tabIcon)
        .fontColor([PixState.currentTab === index ? PixState.currentThemeColor : $r('sys.color.font_primary')])
        .renderingStrategy(SymbolRenderingStrategy.MULTIPLE_OPACITY)
        .fontSize(22)
      Text(title)
        .fontColor(PixState.currentTab === index ? PixState.currentThemeColor : $r('sys.color.font_primary'))
        .fontSize(15)
        .fontWeight(PixState.currentTab === index ? 600 : 400)
    }
    .padding({ left: 20, top: 16, bottom: 16, right: 20 })
    .margin({ bottom: 4 })
    .width('100%')
    .borderRadius(10)
    .backgroundColor(PixState.currentTab === index ? $r('app.color.pc_tab_selected_bg') : Color.Transparent)
    .onClick(() => {
      // 切 Tab 清空路由栈，回到该 Tab 主页（参照 AnimeZ clearAllStacks）
      PixState.fullScreenStack.clear()
      PixState.pageStack.clear()
      animation.animTo(() => {
        PixState.currentTab = index
      }, UIConstants.AnimationSpeed_300, 'app', 0)
    })
    .gesture(
      // 双击"主页"Tab 刷新推荐图片数据
      TapGesture({ count: 2 })
        .onAction(() => {
          if (PixState.currentTab == 0) {
            homeViewModel.refreshRecommended()
          }
        })
    )
  }

  @Builder
  LogoStartLoading() {
    Column() {
      Image($r('app.media.app_icon_round'))
        .height(106)
        .margin({ bottom: 20 })

      LoadingProgress()
        .width(40)
        .height(40)
        .color($r('sys.color.brand'))

      Text('正在初始化...')
        .fontSize(14)
        .fontColor('#999')
        .margin({ top: 10 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.start_window_background'))
  }

  @Builder
  TabBarButton(title: ResourceStr, index: number, tabIcon?: Resource, currentTabIcon?: Resource) {
    Flex({
      direction: FlexDirection.Column,
      justifyContent: TabBarJustifyContent(PixState.widthBp, PixState.heightBp),
      alignItems: PixState.windowMode ? ItemAlign.Center : TabBarAlignItems(PixState.widthBp, PixState.heightBp),
      space: { main: LengthMetrics.vp(3) }
    })
    {
      SymbolGlyph(PixState.currentTab === index ? currentTabIcon : tabIcon)
        .fontColor([PixState.currentTab === index ? PixState.currentThemeColor : $r('sys.color.font_primary')])
        .renderingStrategy(SymbolRenderingStrategy.MULTIPLE_OPACITY) // 分层颜色
        .fontSize(TabIconFontSize(PixState.widthBp, PixState.heightBp))
        .transition(animation.isTranslate())
        .translate({ y: PixState.currentTab == index ? -3 : 0 })
      Text(title)
        .fontColor(PixState.currentTab === index ? PixState.currentThemeColor : $r('sys.color.font_primary'))
        .fontWeight(FontWeight.Medium)
        .fontSize(TabTitleFontSize(PixState.widthBp, PixState.heightBp))
        .transition(animation.isTranslate())
    }
    .width('100%')
    .height('100%')
    .padding({ top: 8 })
  }
  @Builder
  CustomTabBarBuilder(title: ResourceStr, index: number, tabIcon?: Resource, currentTabIcon?: Resource) {
    // 绑定双击事件
    Column() {
      this.TabBarButton(title, index, tabIcon, currentTabIcon)
    }
    .gesture(
      TapGesture({ count: 2 })
        .onAction(() => {
          if (PixState.currentTab == 0) {
            // 双击刷新主页推荐图片数据
            homeViewModel.refreshRecommended()
          }
        })
    );
  }
  @Builder
  CustomTab() {
    Tabs({
      barPosition: TabBarPosition(PixState.widthBp, PixState.heightBp),
      controller: PixState.tabsController
    }) {
      ForEach(this.getTabList(), (item: TabBuild, index: number) => {
        TabContent() {
          this.TabContentBuilder(index)
        }
        .tabBar(this.CustomTabBarBuilder(item.title, index, item.icon, item.icon_fill))
        .gesture(
          // 二级Tabs第一个页签向左拖动时，触发手势事件，当Tab栏竖排时不触发
          PanGesture({
            direction: !PixState.TabBarVertical ? PanDirection.Down : PanDirection.None
          })
            .onActionStart((event?: GestureEvent) => {
              console.info('Pan start')
            })
            // 通过Tab组件的TabsController的实例，改变其index，达到跳转一级Tabs的效果
            .onActionEnd(() => {
              if (PixState.windowHeight > PixState.windowWidth) {
                if (PixState.currentTab == 0) {
                  PixState.tabsController.changeIndex(1)
                  console.debug('Pan end')
                }
              }
            }))
      })
    }
    .zIndex(1)
    .barWidth(PixState.windowMode ? WindowTabBarWidth(PixState.widthBp, PixState.heightBp) : TabBarWidth(PixState.widthBp, PixState.heightBp))
    .barBackgroundBlurStyle(!PixState.TabBarVertical ? BlurStyle.Thin : undefined)
    .backgroundColor($r('sys.color.background_primary'))
    .barOverlap(!PixState.TabBarVertical)
    .vertical(PixState.TabBarVertical)
    .barHeight(PixState.TabBarHeight)
    .onTabBarClick((index: number) => {
      animation.animTo(() => {
        PixState.currentTab = index
      }, UIConstants.AnimationSpeed_300, 'app', 0)
    })
    .onAnimationStart((index: number, targetIndex: number) => {
      animation.animTo(() => {
        PixState.currentTab = targetIndex;
      }, UIConstants.AnimationSpeed_300, 'app', 0)
    })
    .onAppear(() => {
      PixState.tabsController.changeIndex(Number(UISettings.main_show))
    })
    .width('100%').height('100%').fadingEdge(true)
    .margin({ top: PixState.windowMode ? 42 : 0 })
    .padding({
      top: PixState.topRectHeight,
      bottom: PixState.bottomRectHeight == 0 ? PixState.bottomRectHeight / 2 : 0
    })
  }
  @Builder
  TabContentBuilder(index: number) {
    if (appSettings.app_mode === AppMode.FANBOX) {
      if (index == 0) {
        Home()
      } else if (index == 1) {
        FanboxCreatorsTab()
      } else if (index == 2) {
        FanboxFollowingTab()
      } else if (index == 3) {
        SearchPage()
      } else {
        More()
      }
    } else if (index == 0) {
      Home()
    } else if (index == 1) {
      Rank()
    } else if (index == 2) {
      Favorite()
    } else if (index == 3) {
      SearchPage()
    } else {
      More()
    }
  }

  getTabList(): TabBuild[] {
    // FANBOX 模式：Tab1/Tab2 换为创作者/关注（FANBOX 无排行榜与收藏）
    if (appSettings.app_mode === AppMode.FANBOX) {
      const fanboxTabs: TabBuild[] = [
        { name: 'home', title: $r('app.string.home'), icon: $r('sys.symbol.house'), icon_fill: $r('sys.symbol.house_fill') },
        { name: 'creators', title: $r('app.string.fanbox_tab_creators'), icon: $r('sys.symbol.person_2'), icon_fill: $r('sys.symbol.person_2') },
        { name: 'following', title: $r('app.string.fanbox_tab_following'), icon: $r('sys.symbol.heart'), icon_fill: $r('sys.symbol.heart_fill') },
        { name: 'search', title: $r('app.string.search'), icon: $r('sys.symbol.curve_magnifyingglass'), icon_fill: $r('sys.symbol.AI_search') },
        { name: 'more', title: $r('app.string.more'), icon: $r('sys.symbol.square_grid_2x2'), icon_fill: $r('sys.symbol.square_fill_grid_2x2') }
      ]
      return fanboxTabs
    }
    const tabList: TabBuild[] = [
      { name: 'home', title: $r('app.string.home'), icon: $r('sys.symbol.house'), icon_fill: $r('sys.symbol.house_fill') },
      { name: 'rank', title: $r('app.string.rank'), icon: $r('sys.symbol.ranking_badge_bolt'), icon_fill: $r('sys.symbol.ranking_badge_bolt') },
      { name: 'favorite', title: $r('app.string.favorite'), icon: $r('sys.symbol.heart'), icon_fill: $r('sys.symbol.heart_fill') },
      { name: 'search', title: $r('app.string.search'), icon: $r('sys.symbol.curve_magnifyingglass'), icon_fill: $r('sys.symbol.AI_search') },
      { name: 'more', title: $r('app.string.more'), icon: $r('sys.symbol.square_grid_2x2'), icon_fill: $r('sys.symbol.square_fill_grid_2x2') }
    ]
    return tabList
  }

  getBarHeight(): number | string {
    const isVerticalTab = PixState.TabBarVertical;
    // 窗口模式 + 横向 TabBar (TabBar在底部)
    if (PixState.windowMode && !isVerticalTab) {
      return Window_BAR_HEIGHT;
    }
    // 普通窗口，不避让安全区
    if (PixState.bottomRectHeight === 0) {
      return TabBarHeight(PixState.widthBp, PixState.heightBp);
    }
    // 普通窗口，避让安全区域高度 (沉浸式 + 安全区)
    return TabBarAvoidHeight(PixState.widthBp, PixState.heightBp);
  }

  // 处理握持状态变化的业务逻辑
  private handleHoldingStatusChange(status: motion.HoldingHandStatus) {
    let targetIndex = 0; // 默认右手/未握持
    switch (status) {
      case motion.HoldingHandStatus.LEFT_HAND_HELD:
        targetIndex = 2; // 左手 -> 左侧
        break;
      case motion.HoldingHandStatus.BOTH_HANDS_HELD:

        break;
      case motion.HoldingHandStatus.RIGHT_HAND_HELD:
      case motion.HoldingHandStatus.NOT_HELD:
      default:
        targetIndex = 0; // 右手/未握持 -> 右侧
        break;
    }
    // 执行动画和状态更新
    _PixState.UIContext.animateTo({ duration: 350, curve: curves.springMotion() }, () => {
      // 更新持久化配置
      PixState.buttonPosition = targetIndex;
    }
    );
    logger.debug(`握持逻辑触发: ${status}, 按钮位置:${targetIndex}`);
  }

  private isCustomTransitionEnabled(fromName: string, toName: string): boolean {
    // 点击和返回都需要自定义过渡，因此分别判断
    if ((this.allowedCustomTransitionFromPageNames.includes(fromName)
      && this.allowedCustomTransitionToPageNames.includes(toName))
      || (this.allowedCustomTransitionFromPageNames.includes(toName)
        && this.allowedCustomTransitionToPageNames.includes(fromName))) {
      return true;
    }
    return false;
  }

}


