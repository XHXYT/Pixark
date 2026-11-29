import { batteryInfo } from '@kit.BasicServicesKit';

/**
 * 阅读页眉脚信息栏（分页模式眉脚槽位 / 滚动模式底部悬浮共用）：
 * 左侧时钟 HH:mm（30 秒刷新）+ 中部进度文本（宿主传入）+ 右侧电量（batteryInfo.batterySOC）。
 */
@ComponentV2
export struct ReadingFooter {
  /** 中部信息文本（页 x/y · % 或百分比，空串不渲染）。 */
  @Param centerText: string = '';
  /** 文字颜色（阅读主题 subtext）。 */
  @Param fontColor: string = '#666666';

  @Local timeText: string = '';
  @Local batteryText: string = '';
  private clockTimer: number = -1;

  aboutToAppear(): void {
    this.refreshTime();
    this.refreshBattery();
    this.clockTimer = setInterval((): void => {
      this.refreshTime();
      this.refreshBattery();
    }, 30000);
  }

  aboutToDisappear(): void {
    if (this.clockTimer !== -1) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
  }

  private refreshTime(): void {
    const now: Date = new Date();
    const hours: number = now.getHours();
    const minutes: number = now.getMinutes();
    const h: string = hours < 10 ? `0${hours}` : `${hours}`;
    const m: string = minutes < 10 ? `0${minutes}` : `${minutes}`;
    this.timeText = `${h}:${m}`;
  }

  private refreshBattery(): void {
    try {
      const soc: number = batteryInfo.batterySOC;
      this.batteryText = `${Math.round(soc)}%`;
    } catch (e) {
      this.batteryText = '';
    }
  }

  build() {
    Row() {
      if (this.timeText.length > 0) {
        Text(this.timeText)
          .fontSize(11)
          .fontColor(this.fontColor)
      }
      Blank()
      if (this.centerText.length > 0) {
        Text(this.centerText)
          .fontSize(11)
          .fontColor(this.fontColor)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      Blank()
      if (this.batteryText.length > 0) {
        Text(this.batteryText)
          .fontSize(11)
          .fontColor(this.fontColor)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16 })
  }
}
