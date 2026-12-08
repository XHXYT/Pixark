import { FanboxCreatorCard } from '../../components/FanboxCards';
import { PixState } from '../../entryability/AppState';
import { ListColumnsTemplate } from '../../common/utils/breakpoint/BreakPoint';
import { createLogger } from '../../common/utils/Logger';
import { fanboxService, FanboxApiError } from '../../services/fanbox/FanboxService';
import { FanboxCreatorItem } from '../../services/fanbox/FanboxModels';
import { openFanboxImageViewer } from '../../common/utils/FanboxImageUtils';

const logger = createLogger('FanboxCreatorsPage');

/**
 * FANBOX 推荐创作者页（FANBOX 模式 Tab1）：
 * creator.listRecommended 列表（未登录也返回通用推荐，单页无翻页）
 */
@ComponentV2
export struct FanboxCreatorsTab {

  @Local creators: FanboxCreatorItem[] = [];
  @Local isRefreshing: boolean = false;
  @Local initialLoaded: boolean = false;
  @Local loadFailed: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    if (this.isRefreshing) {
      return;
    }
    this.isRefreshing = true;
    this.loadFailed = false;
    try {
      this.creators = await fanboxService.listRecommended(60);
      this.initialLoaded = true;
    } catch (e) {
      const err = e as FanboxApiError;
      logger.error(`load recommended creators failed: ${err.message}`);
      this.loadFailed = true;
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
          Repeat(this.creators)
            .each((repeatItem: RepeatItem<FanboxCreatorItem>) => {
              ListItem() {
                FanboxCreatorCard({
                  creator: repeatItem.item,
                  onCardClick: (c: FanboxCreatorItem) => {
                    if (c.creatorId.length > 0) {
                      PixState.pushPage('fanbox_creator', c.creatorId, true);
                    }
                  },
                  onImageClick: (c: FanboxCreatorItem, index: number) => {
                    openFanboxImageViewer(c.profileImages, index, c.name, c.name, '', c.creatorId);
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
