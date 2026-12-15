/**
 * 通用加载失败错误态视图
 * 图标 + 主文案 + 可选错误详情 + 可选重试按钮，全屏居中布局
 */

@ComponentV2
export struct ErrorStateView {
  /** 主文案（如"加载失败"） */
  @Param message: ResourceStr = '';
  /** 具体错误信息，空串时不渲染 */
  @Param detail: string = '';
  /** 重试回调，为 null 时不渲染重试按钮 */
  @Param onRetry: (() => void) | null = null;

  build() {
    Column({ space: 14 }) {
      SymbolGlyph($r('sys.symbol.wifi_slash'))
        .fontSize(56)
        .fontColor([$r('sys.color.font_tertiary')])
      Text(this.message)
        .fontSize(16)
        .fontColor($r('sys.color.font_secondary'))
      if (this.detail.length > 0) {
        Text(this.detail)
          .fontSize(12)
          .fontColor($r('sys.color.font_tertiary'))
          .textAlign(TextAlign.Center)
          .padding({ left: 40, right: 40 })
      }
      if (this.onRetry !== null) {
        Button($r('app.string.retry'))
          .controlSize(ControlSize.NORMAL)
          .buttonStyle(ButtonStyleMode.NORMAL)
          .margin({ top: 8 })
          .onClick(() => {
            if (this.onRetry !== null) {
              this.onRetry();
            }
          })
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }
}
