import { PixivNovel, PixivTag } from '../services/PixivTypes'
import { PixivImageComponent } from './PixivImage'
import { PixState } from '../entryability/AppState'
import { ListColumnsTemplate } from '../common/utils/breakpoint/BreakPoint'
import { LengthMetrics } from '@kit.ArkUI'
import { NovelDetailParams } from '../common/entity/DetailEntity'
import { batchSelect } from './BatchSelect'


/**
 * 小说列表视图
 */
@ComponentV2
export struct NovelListView {

  @Param novelList: PixivNovel[] = []
  @Param contentEndOffset: number = 0
  @Param nestedScroll: NestedScrollOptions | undefined = undefined
  // 收藏管理场景：批量选择操作条附加「取消收藏」按钮
  @Param withUnfavorite: boolean = false

  @Event onItemClick: (novel: PixivNovel) => void
  // 默认空实现：主页场景不接触底（外层 List 统一分页），自滚页面自行传入
  @Event onReachEnd: () => void = () => {
  }
  @Event onUnfavorited: () => void = () => {
  }

  aboutToDisappear(): void {
    // 页面退出时同步收起批量选择悬浮条
    batchSelect.cancel()
  }

  build() {
    List({ space: 0 }) {
      // ForEach 为全量渲染；NovelItem 为共享 Builder 无每项本地态，懒加载 + 复用安全
      Repeat(this.novelList)
        .each((repeatItem: RepeatItem<PixivNovel>) => {
          ListItem() {
            this.NovelItem(repeatItem.item)
          }
        })
        .key((novel: PixivNovel) => novel.id.toString())
        .virtualScroll()
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    // 宽屏多列（手机 1 列；平板/窗口按断点增至 2-4 列），行优先排列
    .lanes(ListColumnsTemplate(PixState.widthBp), 12)
    .nestedScroll(this.nestedScroll)
    .contentEndOffset(PixState.bottomRectHeight + this.contentEndOffset)
    .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
    // 分割线留出左侧封面的位置：左边距 = 图片宽70 + 左右间距12 + 列表左margin
    .divider({ strokeWidth: 0.5, color: $r('sys.color.comp_divider'), startMargin: 100, endMargin: 16 })
    .onReachEnd(() => {
      this.onReachEnd()
    })
  }

  @Builder NovelItem(novel: PixivNovel) {
    Row({ space: 12 }) {
      // 左侧封面
      PixivImageComponent({
        imageUrl: novel.image_urls?.medium || '',
        imageWidth: 70,
        imageHeight: 90,
        imageBorder: { radius: 8 }
      })

      // 右侧信息
      Column({ space: 4 }) {
        // 标题
        Text(novel.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%') // 强制占满父容器宽度，防止长标题撑开列

        // 标签 (取前几个展示)；Flex 换行：多列窄卡下放不下时折行而非溢出
        if (novel.tags && novel.tags.length > 0) {
          Flex({
            wrap: FlexWrap.Wrap,
            space: { main: LengthMetrics.vp(4), cross: LengthMetrics.vp(4) }
          }) {
            ForEach(novel.tags.slice(0, 4), (tag: PixivTag) => {
              Text(`#${tag.name}`)
                .fontSize(11)
                .fontColor(PixState.currentThemeColor)
                .maxLines(1) // 防止标签名字过长换行
                .constraintSize({ maxWidth: '40%' }) // 限制单个标签最大宽度
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }, (tag: PixivTag, index: number) => `${tag.name}_${index}`)
          }
          .width('100%')
        }

        // 作者与字数
        Row({ space: 8 }) {
          Text(novel.user?.name || '')
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1) // 占据剩余空间，超长时省略号截断

          if (novel.text_length) {
            Text($r('app.string.num_words', novel.text_length))
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .flexShrink(0)
          }
        }
        .width('100%')
        .margin({ top: 2 })

        // 系列信息
        if (novel.series && novel.series.title) {
          Text() {
            Span($r('app.string.series'))
            Span('：')
            Span(novel.series.title)
          }
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
          .width('100%')
        }
      }
      .layoutWeight(1) // 占据剩余空间
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ top: 12, bottom: 12 })
    // 多选模式：右上角选择圈（overlay 不参与布局测量）
    .overlay(this.SelectBadge(novel), { align: Alignment.TopEnd })
    .onClick(() => {
      // 多选模式：点条目切换勾选；正常模式：进详情
      if (batchSelect.active) {
        batchSelect.toggle(novel.id)
        return
      }
      const params: NovelDetailParams = {
        id: novel.id,
      };
      // 执行跳转
      PixState.pushPage('novel_detail', params, true);
      this.onItemClick(novel)
    })
    .gesture(LongPressGesture()
      .onAction(() => {
        // 长按进入多选并勾选当前条目（传列表提供者：加载更多换数组后仍取最新）
        batchSelect.activateNovel(this.getUIContext(), (): PixivNovel[] => this.novelList, novel.id,
          this.withUnfavorite ? {
            withUnfavorite: true,
            onUnfavorited: (): void => this.onUnfavorited()
          } : undefined)
      }))
  }

  /** 多选模式右上角选择圈（overlay 渲染，不占布局空间） */
  @Builder
  SelectBadge(novel: PixivNovel) {
    if (batchSelect.active) {
      Stack() {
        if (batchSelect.selectedIds.has(novel.id)) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(14)
            .fontColor([Color.White])
        }
      }
      .width(24)
      .height(24)
      .borderRadius(12)
      .backgroundColor(batchSelect.selectedIds.has(novel.id)
        ? PixState.currentThemeColor : $r('sys.color.comp_background_primary'))
      .border({
        width: 1.5,
        color: batchSelect.selectedIds.has(novel.id)
          ? PixState.currentThemeColor : $r('sys.color.font_secondary')
      })
      .margin(8)
    }
  }

}
