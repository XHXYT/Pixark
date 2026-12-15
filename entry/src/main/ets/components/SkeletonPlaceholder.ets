import { appSettings, AppMode } from "../common/entity/SettingsModel"
import { PixState } from "../entryability/AppState"
import { ListColumnsTemplate, WaterFlowColumnsTemplate } from "../common/utils/breakpoint/BreakPoint"

/**
 * 通用骨架屏内容占位：FANBOX 模式=关注流投稿卡片占位（多列同 FanboxPostListView），
 * 小说模式=列表占位（多列同 NovelListView），插画模式=瀑布流卡片占位（列数同 WaterFlowView）。
 * 列数随断点变化，与真实列表布局一致，避免宽屏加载完成后布局跳变。
 * 闪烁透明度由父组件驱动传入，保证与页面级骨架元素闪烁同步。
 */
@ComponentV2
export struct SkeletonPlaceholder {
  /** 闪烁透明度（父组件驱动，避免与继承 opacity 属性方法重名） */
  @Param blinkOpacity: number = 1

  build() {
    if (appSettings.app_mode === AppMode.FANBOX) {
      // FANBOX 关注流占位：投稿卡片（封面 + 标题行 + 头像/元信息行），结构同 FanboxPostCard
      List({ space: 12 }) {
        ForEach([1, 2, 3, 4, 5, 6], (index: number) => {
          ListItem() {
            Column({ space: 8 }) {
              Column()
                .width('100%')
                .aspectRatio(1.75)
                .borderRadius(12)
                .opacity(this.blinkOpacity)
                .backgroundColor($r('sys.color.comp_divider'))
                .animation({ duration: 800, curve: Curve.EaseInOut })
              Row()
                .width('70%').height(16)
                .borderRadius(4)
                .opacity(this.blinkOpacity)
                .backgroundColor($r('sys.color.comp_divider'))
                .animation({ duration: 800, curve: Curve.EaseInOut })
              Row({ space: 8 }) {
                Column()
                  .width(24).height(24)
                  .borderRadius(12)
                  .opacity(this.blinkOpacity)
                  .backgroundColor($r('sys.color.comp_divider'))
                  .animation({ duration: 800, curve: Curve.EaseInOut })
                Row()
                  .width(96).height(12)
                  .borderRadius(6)
                  .opacity(this.blinkOpacity)
                  .backgroundColor($r('sys.color.comp_divider'))
                  .animation({ duration: 800, curve: Curve.EaseInOut })
              }
              .alignItems(VerticalAlign.Center)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding(12)
            .borderRadius(16)
            .backgroundColor($r('sys.color.background_secondary'))
          }
        }, (index: number) => `fanbox_${index}`)
      }
      // 多列同 FanboxPostListView（手机 1 列；平板/窗口按断点增至 2-4 列）
      .width('100%')
      .lanes(ListColumnsTemplate(PixState.widthBp), 12)
      .scrollBar(BarState.Off)
    } else if (appSettings.app_mode === AppMode.NOVEL) {
      // 小说列表占位：左侧封面 + 右侧标题/标签/作者行
      List({ space: 12 }) {
        ForEach([1, 2, 3, 4, 5, 6], (index: number) => {
          ListItem() {
            Row({ space: 12 }) {
              Column()
                .width(70).height(90)
                .borderRadius(8)
                .opacity(this.blinkOpacity)
                .backgroundColor($r('sys.color.comp_divider'))
                .animation({ duration: 800, curve: Curve.EaseInOut })
              Column({ space: 10 }) {
                Row()
                  .width('85%').height(16)
                  .borderRadius(4)
                  .opacity(this.blinkOpacity)
                  .backgroundColor($r('sys.color.comp_divider'))
                  .animation({ duration: 800, curve: Curve.EaseInOut })
                Row({ space: 6 }) {
                  Row()
                    .width(64).height(12)
                    .borderRadius(6)
                    .opacity(this.blinkOpacity)
                    .backgroundColor($r('sys.color.comp_divider'))
                    .animation({ duration: 800, curve: Curve.EaseInOut })
                  Row()
                    .width(44).height(12)
                    .borderRadius(6)
                    .opacity(this.blinkOpacity)
                    .backgroundColor($r('sys.color.comp_divider'))
                    .animation({ duration: 800, curve: Curve.EaseInOut })
                }
                Row()
                  .width('55%').height(12)
                  .borderRadius(4)
                  .opacity(this.blinkOpacity)
                  .backgroundColor($r('sys.color.comp_divider'))
                  .animation({ duration: 800, curve: Curve.EaseInOut })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .padding({ top: 12, bottom: 12 })
          }
        }, (index: number) => `novel_${index}`)
      }
      // 多列同 NovelListView（手机 1 列；平板/窗口按断点增至 2-4 列）
      .width('100%')
      .lanes(ListColumnsTemplate(PixState.widthBp), 12)
      .scrollBar(BarState.Off)
    } else {
      // 瀑布流卡片占位：列数同 WaterFlowView（手机 2 列；平板/窗口按断点增至 4-6 列）
      Grid() {
        ForEach([220, 180, 250, 200, 240, 190, 210, 230, 180, 200, 240, 190],
          (height: number, index: number) => {
            GridItem() {
              Column()
                .width('100%')
                .height(height)
                .borderRadius(12)
                .opacity(this.blinkOpacity)
                .backgroundColor($r('sys.color.comp_divider'))
                .animation({ duration: 800, curve: Curve.EaseInOut })
            }
          }, (height: number, index: number) => `illust_${index}_${height}`)
      }
      .columnsTemplate(WaterFlowColumnsTemplate(PixState.widthBp))
      .columnsGap(10)
      .rowsGap(10)
      .width('100%')
    }
  }
}
