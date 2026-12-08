import { FanboxCreatorCard, FanboxCreatorRow } from '../../components/FanboxCards';
import { PixState } from '../../entryability/AppState';
import { ListColumnsTemplate } from '../../common/utils/breakpoint/BreakPoint';
import { createLogger } from '../../common/utils/Logger';
import { fanboxService, FanboxApiError } from '../../services/fanbox/FanboxService';
import { FanboxCreatorItem, FanboxPlanItem } from '../../services/fanbox/FanboxModels';

const logger = createLogger('FanboxFollowingPage');

/**
 * FANBOX 关注页（FANBOX 模式 Tab2）：关注 / Pixiv 关注 / 赞助 三个页签
 * - 关注：creator.listFollowing（未登录 401 → 登录引导）
 * - Pixiv 关注：creator.listPixiv（已开通 FANBOX 的 Pixiv 关注，卡片带关注按钮）
 * - 赞助：plan.listSupporting（赞助中的方案，内嵌创作者）
 */
@ComponentV2
export struct FanboxFollowingTab {

  @Local activeIndex: number = 0;

  build() {
    Column() {
      Tabs({ index: this.activeIndex }) {
        TabContent() {
          FanboxFollowingList()
        }
        .tabBar(this.SubTabBar($r('app.string.fanbox_tab_following'), 0))

        TabContent() {
          FanboxPixivList()
        }
        .tabBar(this.SubTabBar($r('app.string.fanbox_pixiv_following_tab'), 1))

        TabContent() {
          FanboxSupportingList()
        }
        .tabBar(this.SubTabBar($r('app.string.fanbox_sponsoring_tab'), 2))
      }
      .barMode(BarMode.Fixed)
      .scrollable(true)
      .onChange((index: number) => {
        this.activeIndex = index
      })
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  SubTabBar(title: ResourceStr, index: number) {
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
    .width('100%')
    .justifyContent(FlexAlign.Center)
  }
}

/** 未登录引导（两个页签共用） */
@ComponentV2
struct FanboxLoginGuide {
  build() {
    Column({ space: 12 }) {
      Text($r('app.string.fanbox_not_logged_in'))
        .fontSize(14)
        .fontColor($r('sys.color.font_secondary'))
      Button($r('app.string.fanbox_go_login'))
        .fontSize(14)
        .height(36)
        .onClick(() => {
          PixState.pushPage('fanbox_login', null, true);
        })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }
}

/** 关注的创作者列表 */
@ComponentV2
struct FanboxFollowingList {

  @Local creators: FanboxCreatorItem[] = [];
  @Local isRefreshing: boolean = false;
  @Local initialLoaded: boolean = false;
  @Local loadFailed: boolean = false;
  @Local needLogin: boolean = false;

  /** 关注/取关成功后自动刷新（fanboxService 广播） */
  private onFollowChanged = (): void => {
    this.load();
  };

  aboutToAppear(): void {
    fanboxService.addFollowListener(this.onFollowChanged);
    this.load();
  }

  aboutToDisappear(): void {
    fanboxService.removeFollowListener(this.onFollowChanged);
  }

  private async load(): Promise<void> {
    if (this.isRefreshing) {
      return;
    }
    this.isRefreshing = true;
    this.loadFailed = false;
    // 无 FANBOX 会话时 creator.listFollowing 返回 400（而非 401），先本地判定登录态
    if (!fanboxService.hasSession()) {
      this.needLogin = true;
      this.creators = [];
      this.initialLoaded = true;
      this.isRefreshing = false;
      return;
    }
    try {
      this.creators = await fanboxService.listFollowing(50);
      this.needLogin = false;
      this.initialLoaded = true;
    } catch (e) {
      const err = e as FanboxApiError;
      if (err.statusCode === 401 || err.statusCode === 400) {
        logger.warn('listFollowing auth failed, need login');
        this.needLogin = true;
        this.initialLoaded = true;
      } else {
        logger.error(`listFollowing failed: ${err.message}`);
        this.loadFailed = true;
      }
    } finally {
      this.isRefreshing = false;
    }
  }

  build() {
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
    } else if (this.needLogin) {
      FanboxLoginGuide()
    } else if (this.loadFailed && this.creators.length === 0) {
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
    } else {
      Refresh({ refreshing: this.isRefreshing }) {
        List({ space: 10 }) {
          if (this.creators.length === 0) {
            // ListItemGroup 在 lanes 多列模式下独占一行，空态文案不被挤进单列
            ListItemGroup() {
              ListItem() {
                Text($r('app.string.fanbox_no_following'))
                  .fontSize(13)
                  .fontColor($r('sys.color.font_tertiary'))
                  .width('100%')
                  .textAlign(TextAlign.Center)
                  .margin({ top: 32 })
              }
            }
          }
          Repeat(this.creators)
            .each((repeatItem: RepeatItem<FanboxCreatorItem>) => {
              ListItem() {
                FanboxCreatorRow({
                  creator: repeatItem.item,
                  badgeText: repeatItem.item.isSupported ? $r('app.string.fanbox_sponsoring')
                    : (repeatItem.item.isFollowed ? $r('app.string.followed') : undefined),
                  onRowClick: (c: FanboxCreatorItem) => {
                    if (c.creatorId.length > 0) {
                      PixState.pushPage('fanbox_creator', c.creatorId, true);
                    }
                  }
                })
              }
            })
            .key((creator: FanboxCreatorItem) => creator.creatorId)
            // ForEach 为全量渲染；行卡片无本地状态，懒加载 + 节点复用均安全
            .virtualScroll()
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        // 宽屏多列（手机 1 列；平板/窗口按断点增至 2-4 列），行优先排列
        .lanes(ListColumnsTemplate(PixState.widthBp), 10)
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

/**
 * Pixiv 关注的创作者（已开通 FANBOX）：creator.listPixiv
 * 创作者页同款大卡片列表，卡片自带关注按钮，用于把 Pixiv 关注转化为 FANBOX 关注
 */
@ComponentV2
struct FanboxPixivList {

  @Local creators: FanboxCreatorItem[] = [];
  @Local isRefreshing: boolean = false;
  @Local initialLoaded: boolean = false;
  @Local loadFailed: boolean = false;
  @Local needLogin: boolean = false;

  /** 关注/取关成功后自动刷新（fanboxService 广播），保持卡片关注态同步 */
  private onFollowChanged = (): void => {
    this.load();
  };

  aboutToAppear(): void {
    fanboxService.addFollowListener(this.onFollowChanged);
    this.load();
  }

  aboutToDisappear(): void {
    fanboxService.removeFollowListener(this.onFollowChanged);
  }

  private async load(): Promise<void> {
    if (this.isRefreshing) {
      return;
    }
    this.isRefreshing = true;
    this.loadFailed = false;
    // 无 FANBOX 会话时接口只会返回空列表，先本地判定登录态
    if (!fanboxService.hasSession()) {
      this.needLogin = true;
      this.creators = [];
      this.initialLoaded = true;
      this.isRefreshing = false;
      return;
    }
    try {
      this.creators = await fanboxService.listPixivFollowing();
      this.needLogin = false;
      this.initialLoaded = true;
    } catch (e) {
      const err = e as FanboxApiError;
      if (err.statusCode === 401) {
        logger.warn('listPixivFollowing 401, need login');
        this.needLogin = true;
        this.initialLoaded = true;
      } else {
        logger.error(`listPixivFollowing failed: ${err.message}`);
        this.loadFailed = true;
      }
    } finally {
      this.isRefreshing = false;
    }
  }

  build() {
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
    } else if (this.needLogin) {
      FanboxLoginGuide()
    } else if (this.loadFailed && this.creators.length === 0) {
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
    } else {
      Refresh({ refreshing: this.isRefreshing }) {
        List({ space: 12 }) {
          if (this.creators.length === 0) {
            // ListItemGroup 在 lanes 多列模式下独占一行，空态文案不被挤进单列
            ListItemGroup() {
              ListItem() {
                Text($r('app.string.fanbox_pixiv_following_empty'))
                  .fontSize(13)
                  .fontColor($r('sys.color.font_tertiary'))
                  .width('100%')
                  .textAlign(TextAlign.Center)
                  .margin({ top: 32 })
              }
            }
          }
          Repeat(this.creators)
            .each((repeatItem: RepeatItem<FanboxCreatorItem>) => {
              ListItem() {
                FanboxCreatorCard({
                  creator: repeatItem.item,
                  onCardClick: (c: FanboxCreatorItem) => {
                    if (c.creatorId.length > 0) {
                      PixState.pushPage('fanbox_creator', c.creatorId, true);
                    }
                  }
                })
              }
            })
            .key((creator: FanboxCreatorItem) => creator.creatorId)
            // 懒加载必须显式开启（缺省为全量渲染）；
            // 卡片 @Local 关注态已由 FanboxCreatorCard 的 @Monitor('creator') 在复用换绑时重置，节点复用安全
            .virtualScroll()
        }
        .width('100%')
        .height('100%')
        .cachedCount(2)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        // 宽屏多列（手机 1 列；平板/窗口按断点增至 2-4 列），行优先排列
        .lanes(ListColumnsTemplate(PixState.widthBp), 12)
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

/** 赞助中的方案列表（内嵌创作者） */
@ComponentV2
struct FanboxSupportingList {

  @Local plans: FanboxPlanItem[] = [];
  @Local isRefreshing: boolean = false;
  @Local initialLoaded: boolean = false;
  @Local loadFailed: boolean = false;
  @Local needLogin: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    if (this.isRefreshing) {
      return;
    }
    this.isRefreshing = true;
    this.loadFailed = false;
    // 无 FANBOX 会话时 listSupporting 返回非 401 错误，先本地判定登录态
    if (!fanboxService.hasSession()) {
      this.needLogin = true;
      this.plans = [];
      this.initialLoaded = true;
      this.isRefreshing = false;
      return;
    }
    try {
      this.plans = await fanboxService.listSupporting();
      this.needLogin = false;
      this.initialLoaded = true;
    } catch (e) {
      const err = e as FanboxApiError;
      if (err.statusCode === 401 || err.statusCode === 400) {
        logger.warn('listSupporting auth failed, need login');
        this.needLogin = true;
        this.initialLoaded = true;
      } else {
        logger.error(`listSupporting failed: ${err.message}`);
        this.loadFailed = true;
      }
    } finally {
      this.isRefreshing = false;
    }
  }

  private planSubText(plan: FanboxPlanItem): ResourceStr | undefined {
    if (plan.title.length > 0) {
      return plan.fee > 0 ? $r('app.string.fanbox_plan_title_fee', plan.title, plan.fee) : plan.title;
    }
    return plan.fee > 0 ? $r('app.string.fanbox_fee_per_month', plan.fee) : undefined;
  }

  build() {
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
    } else if (this.needLogin) {
      FanboxLoginGuide()
    } else if (this.loadFailed && this.plans.length === 0) {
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
    } else {
      Refresh({ refreshing: this.isRefreshing }) {
        List({ space: 10 }) {
          if (this.plans.length === 0) {
            // ListItemGroup 在 lanes 多列模式下独占一行，空态文案不被挤进单列
            ListItemGroup() {
              ListItem() {
                Text($r('app.string.fanbox_no_sponsoring'))
                  .fontSize(13)
                  .fontColor($r('sys.color.font_tertiary'))
                  .width('100%')
                  .textAlign(TextAlign.Center)
                  .margin({ top: 32 })
              }
            }
          }
          Repeat(this.plans)
            .each((repeatItem: RepeatItem<FanboxPlanItem>) => {
              ListItem() {
                FanboxCreatorRow({
                  creator: repeatItem.item.creator,
                  badgeText: $r('app.string.fanbox_sponsoring'),
                  subText: this.planSubText(repeatItem.item),
                  onRowClick: (c: FanboxCreatorItem) => {
                    if (c.creatorId.length > 0) {
                      PixState.pushPage('fanbox_creator', c.creatorId, true);
                    }
                  }
                })
              }
            })
            .key((plan: FanboxPlanItem) => plan.planId)
            // ForEach 为全量渲染；行卡片无本地状态，懒加载 + 节点复用均安全
            .virtualScroll()
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        // 宽屏多列（手机 1 列；平板/窗口按断点增至 2-4 列），行优先排列
        .lanes(ListColumnsTemplate(PixState.widthBp), 10)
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
