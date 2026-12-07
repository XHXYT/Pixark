import { PixivImageComponent } from "./PixivImage";
import { HomeBannerBannerMargin, HomeBannerDisplayCount } from "../common/utils/breakpoint/BreakPoint";
import { PixState } from "../entryability/AppState";

/**
 * 轮播卡片内容模型：通用 UI 数据（业务对象由调用方自行映射/持有，组件不感知业务类型）
 */
export class BannerCardData {
  imageUrl: string = '';
  title: string = '';
  subtitle: string = '';
}

/**
 * 通用轮播图组件：
 * - 卡片：封面（1.75 比例、圆角 16）+ 内层同尺寸阴影层 + 底部渐变遮罩 + 标题/副标题
 * - 阴影由内层投射、画在外层 Stack 内边距留白区内，不会被 Swiper 视口裁掉底边
 * - 宽屏（md+）自动多卡同屏（prevMargin/nextMargin/displayCount 断点驱动）
 */
@ComponentV2
export struct BannerCarousel {

  /** 卡片内容（调用方把业务数据映射进来） */
  @Param @Require cards: BannerCardData[] = [];
  /** 卡片左右外边距（9 内边距之外追加；封面最终边距 = cardMargin + 9） */
  @Param cardMargin: number = 0;
  /** 自动播放间隔毫秒（<=0 不自动播放） */
  @Param autoPlayInterval: number = 5000;
  /** 卡片点击（回传下标，调用方取自己的业务对象） */
  @Event onCardClick: (index: number) => void = () => {};
  /** 卡片长按（回传下标；默认空实现 = 无长按行为） */
  @Event onCardLongPress: (index: number) => void = () => {};

  build() {
    Swiper() {
      ForEach(this.cards, (card: BannerCardData, index: number) => {
        this.BannerCard(card, index)
      }, (card: BannerCardData) => `${card.imageUrl}_${card.title}`)
    }
    .loop(this.cards.length > 1)
    .autoPlay(this.cards.length > 1 && this.autoPlayInterval > 0)
    .interval(this.autoPlayInterval > 0 ? this.autoPlayInterval : 5000)
    .width('100%')
    .indicator(false)
    .prevMargin(HomeBannerBannerMargin(PixState.widthBp))
    .nextMargin(HomeBannerBannerMargin(PixState.widthBp))
    .displayCount(HomeBannerDisplayCount(PixState.widthBp))
  }

  // 轮播卡片：封面 + 阴影层 + 底部渐变遮罩 + 标题/副标题
  @Builder
  BannerCard(card: BannerCardData, index: number) {
    Stack({ alignContent: Alignment.BottomStart }) {
      // 封面
      PixivImageComponent({
        imageUrl: card.imageUrl,
        imageBorder: { radius: 16 }
      })
        .width('100%')
        .aspectRatio(1.75)
      // 遮罩层：与封面同尺寸同圆角，兼作阴影投射层
      // 阴影投射层必须有背景色才会跟随圆角；阴影画在 Stack 内边距留白区内，不被 Swiper 裁切
      Row()
        .zIndex(10)
        .width('100%')
        .borderRadius(16)
        .aspectRatio(1.75)
        .backgroundColor($r('app.color.image_mask_color'))
        .shadow({ radius: 16, color: $r('app.color.image_shadow_color'), offsetX: 6, offsetY: 6 })
      // 标题 + 可选副标题
      Column({ space: 2 }) {
        Text(card.title)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (card.subtitle.length > 0) {
          Text(card.subtitle)
            .fontSize(11)
            .fontColor('#B3FFFFFF')
            .maxLines(1)
        }
      }
      .zIndex(11)
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 12, bottom: 10 })
    }
    .width('100%')
    .clip(true)
    .padding({ top: 16, bottom: 16, left: 9, right: 9 })
    .margin({ left: this.cardMargin, right: this.cardMargin })
    .onClick(() => {
      this.onCardClick(index)
    })
    .gesture(
      LongPressGesture()
        .onAction(() => {
          this.onCardLongPress(index)
        })
    )
  }
}
