import { PixState } from '../entryability/AppState'
import { ListColumnsTemplate } from '../common/utils/breakpoint/BreakPoint'
import { FanboxPostCard } from './FanboxCards'
import { FanboxPostItem } from '../services/fanbox/FanboxModels'


/**
 * FANBOX 投稿列表视图（主页关注投稿流 / 标签投稿流复用）
 *
 * List 必须作为本组件根节点并由外层以 layoutWeight(1) 撑满视口：内联 @Builder 里
 * 裸挂在 ListItem 下的 List 拿不到权重约束，会按内容自适应高度，导致视口 == 内容、
 * onReachEnd 在初始布局即满足且每次追加数据后再次触发，形成无触摸参与的无限翻页。
 */
@ComponentV2
export struct FanboxPostListView {

  @Param postList: FanboxPostItem[] = []
  @Param isLoadingMore: boolean = false
  @Param hasMore: boolean = true
  @Param contentEndOffset: number = 0
  @Param nestedScroll: NestedScrollOptions | undefined = undefined

  // 默认空实现：主页场景不接触底（外层 List 统一分页），自滚页面自行传入
  @Event onReachEnd: () => void = () => {
  }
  @Event onCardClick: (post: FanboxPostItem) => void
  @Event onCreatorClick: (post: FanboxPostItem) => void

  build() {
    List({ space: 12 }) {
      Repeat(this.postList)
        .each((repeatItem: RepeatItem<FanboxPostItem>) => {
          ListItem() {
            FanboxPostCard({
              repeatItem: repeatItem,
              onCardClick: (p: FanboxPostItem) => {
                this.onCardClick(p)
              },
              onCreatorClick: (p: FanboxPostItem) => {
                this.onCreatorClick(p)
              }
            })
          }
        })
        .key((post: FanboxPostItem) => post.id)
        // 无限翻页累积场景必须懒加载（缺省全量渲染）；卡片无本地状态，默认节点复用安全
        .virtualScroll()
      // 宽屏多列（手机 1 列；平板/窗口按断点增至 2-4 列），行优先排列
      if (this.isLoadingMore || !this.hasMore) {
        // ListItemGroup 在 lanes 多列模式下独占一行，避免底部状态被挤进单列
        ListItemGroup() {
          ListItem() {
            if (this.isLoadingMore) {
              LoadingProgress()
                .width(24)
                .height(24)
                .color($r('sys.color.font_secondary'))
                .margin({ top: 4, bottom: 12 })
            } else {
              Text($r('app.string.no_more'))
                .fontSize(12)
                .fontColor($r('sys.color.font_tertiary'))
                .margin({ top: 4, bottom: 12 })
            }
          }
        }
      }
    }
    .width('100%')
    .layoutWeight(1)
    .cachedCount(2)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .lanes(ListColumnsTemplate(PixState.widthBp), 12)
    .contentEndOffset(PixState.bottomRectHeight + this.contentEndOffset)
    .nestedScroll(this.nestedScroll)
    .onReachEnd(() => {
      this.onReachEnd()
    })
    .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
  }
}
