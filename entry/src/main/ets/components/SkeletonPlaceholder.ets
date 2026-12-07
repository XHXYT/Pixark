import { LengthMetrics } from "@kit.ArkUI"
import { appSettings } from "../common/entity/SettingsModel"

/**
 * 通用骨架屏内容占位：FANBOX 模式=关注流投稿卡片占位（封面+标题+头像/元信息行），
 * 小说模式=列表占位（封面+标题/标签/作者行），插画模式=瀑布流卡片占位。
 * 闪烁透明度由父组件驱动传入，保证与页面级骨架元素闪烁同步。
 */
@ComponentV2
export struct SkeletonPlaceholder {
  /** 闪烁透明度（父组件驱动，避免与继承 opacity 属性方法重名） */
  @Param blinkOpacity: number = 1

  build() {
    if (appSettings.fanbox_mode) {
      // FANBOX 关注流占位：投稿卡片（封面 + 标题行 + 头像/元信息行），结构同 FanboxPostCard
      Column({ space: 12 }) {
        ForEach([1, 2], (index: number) => {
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
        })
      }
      .width('100%')
    } else if (appSettings.novel_mode) {
      // 小说列表占位：左侧封面 + 右侧标题/标签/作者行
      Column() {
        ForEach([1, 2, 3, 4, 5, 6], (index: number) => {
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
        })
      }
      .width('100%')
    } else {
      // 简单模拟不同高度的矩形占位
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start, space: { main: LengthMetrics.vp(10), cross: LengthMetrics.vp(10) } }) {
        ForEach([220, 180, 250, 200, 240, 190], (height: number) => {
          Column()
            .width('48%')
            .height(height)
            .borderRadius(12)
            .opacity(this.blinkOpacity)
            .backgroundColor($r('sys.color.comp_divider'))
            .animation({ duration: 800, curve: Curve.EaseInOut })
        })
      }
      .width('100%')
    }
  }
}
