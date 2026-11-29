import { PixState } from "../entryability/AppState"

/** 磨砂顶栏总高度（含状态栏避让），滚动内容需按此让位，滚动时内容从栏下穿过 */
export function frostedBarHeight(): number {
  return PixState.topRectHeight + 46
}

/**
 * 磨砂顶栏：返回 + 标题 + 可选菜单按钮，背景材质模糊。
 * 用法：在页面 Stack 内绝对定位 `.position({ x: 0, y: 0 })`，
 * 并给滚动内容加 `padding({ top: frostedBarHeight() })` 让位。
 */
@ComponentV2
export struct FrostedTopBar {

  @Param title: string = ''
  @Param showMenuButton: boolean = false
  /** 可选尾部按钮图标（提供即显示，如详情页下载） */
  @Param trailingIcon: Resource | undefined = undefined

  @Event onBack: () => void
  @Event onMenu: () => void = () => {
  }
  @Event onTrailingClick: () => void = () => {
  }

  build() {
    Row({ space: 4 }) {
      Button({ type: ButtonType.Circle, stateEffect: true }) {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(26)
          .fontColor([$r('sys.color.font_primary')])
      }
      .width(40).height(40)
      .backgroundColor($r('sys.color.button_background_color_transparent'))
      .onClick(() => {
        this.onBack()
      })
      Text(this.title)
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      if (this.trailingIcon !== undefined) {
        Button({ type: ButtonType.Circle, stateEffect: true }) {
          SymbolGlyph(this.trailingIcon)
            .fontSize(22)
            .fontColor([$r('sys.color.font_primary')])
        }
        .width(40).height(40)
        .backgroundColor($r('sys.color.button_background_color_transparent'))
        .onClick(() => {
          this.onTrailingClick()
        })
      }
      if (this.showMenuButton) {
        Button({ type: ButtonType.Circle, stateEffect: true }) {
          SymbolGlyph($r('sys.symbol.dot_grid_2x2'))
            .fontSize(22)
            .fontColor([$r('sys.color.font_primary')])
        }
        .width(40).height(40)
        .backgroundColor($r('sys.color.button_background_color_transparent'))
        .onClick(() => {
          this.onMenu()
        })
      }
    }
    .width('100%')
    .height(frostedBarHeight())
    .padding({ left: 8, right: (this.showMenuButton || this.trailingIcon !== undefined) ? 8 : 16, top: PixState.topRectHeight, bottom: 6 })
    .backgroundBlurStyle(BlurStyle.COMPONENT_THIN,
      { colorMode: ThemeColorMode.SYSTEM, adaptiveColor: AdaptiveColor.DEFAULT })
  }
}
