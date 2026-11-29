import { NaviContainer } from "../../components/NaviContainer";
import { PixState } from "../../entryability/AppState";
import { novelWatchVM } from "../../viewmodel/NovelWatchViewModel";
import { PixivImageComponent } from "../../components/PixivImage";
import { WatchListSeriesModel } from "../../services/PixivTypes";
import { NovelDetailParams, SeriesPageParams } from "../../common/entity/DetailEntity";
import { toastUtil } from "../../common/utils/ToastUtils";

/** 小说追更：在追小说系列列表 */
@Builder
export function NovelWatchPageBuilder() {
  NovelWatchPage()
}

@ComponentV2
struct NovelWatchPage {

  aboutToAppear(): void {
    novelWatchVM.initIfNeeded()
  }

  build() {
    NaviContainer({
      title: $r('app.string.novel_watch'),
      content: () => {
        this.Content()
      },
      onReady: (ctx: NavDestinationContext) => {
      },
      onBackPressed: () => {
        return false
      },
      onNaviShown: () => {
        // 返回本页时按需刷新（可能在系列页追更/取消追更了）
        novelWatchVM.initIfNeeded()
        novelWatchVM.refreshIfLoaded()
      }
    })
  }

  @Builder
  Content() {
    if (!novelWatchVM.loaded && (novelWatchVM.isRefreshing || novelWatchVM.isLoading)) {
      this.LoadingView()
    } else {
      this.MainList()
    }
  }

  /** 主体列表：下拉刷新 + 触底加载更多 */
  @Builder
  MainList() {
    Refresh({ refreshing: novelWatchVM.isRefreshing }) {
      List({ space: 0 }) {
        if (novelWatchVM.watchSeries.length === 0) {
          ListItem() {
            this.EmptyHint($r('app.string.novel_watch_empty'))
          }
        } else {
          ForEach(novelWatchVM.watchSeries, (series: WatchListSeriesModel) => {
            ListItem() {
              // 外层 padding 收边（margin + width('100%') 会右溢出）
              Column() {
                this.SeriesCard(series)
              }
              .width('100%')
              .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
            }
          }, (series: WatchListSeriesModel) => `${series.id}`)
          if (novelWatchVM.nextUrl) {
            ListItem() {
              this.FooterHint()
            }
          }
        }
      }
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .width('100%')
      .height('100%')
      .contentEndOffset(PixState.bottomRectHeight)
      .margin({ right: PixState.rightAvoidWidth, left: PixState.leftAvoidWidth })
      .onReachEnd(() => {
        novelWatchVM.loadMoreWatch()
      })
    }
    .onRefreshing(() => {
      novelWatchVM.loadWatchList()
    })
  }

  /** 在追系列卡片：点击打开系列目录，长按取消追更 */
  @Builder
  SeriesCard(series: WatchListSeriesModel) {
    Row({ space: 12 }) {
      // 作者头像
      PixivImageComponent({
        imageUrl: series.user?.profile_image_urls?.medium || '',
        imageWidth: 46,
        imageHeight: 46,
        imageBorder: { radius: 23 }
      })
      Column({ space: 3 }) {
        Text(series.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text($r('app.string.novel_series_info', series.published_content_count, formatUpdateDate(series.last_published_content_datetime)))
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
        if (series.user) {
          Text(series.user.name)
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      // 看最新一章
      Text($r('app.string.manga_open_latest'))
        .fontSize(13)
        .fontColor(Color.White)
        .padding({ left: 14, right: 14, top: 7, bottom: 7 })
        .borderRadius(17)
        .backgroundColor(PixState.currentThemeColor)
        .onClick(() => {
          this.openLatest(series)
        })
    }
    .width('100%')
    .padding({ left: 14, right: 12, top: 12, bottom: 12 })
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .shadow({
      radius: 10,
      color: $r('app.color.card_shadow_color'),
      offsetX: 4,
      offsetY: 4
    })
    .onClick(() => {
      this.openSeries(series)
    })
    .gesture(
      LongPressGesture()
        .onAction(() => {
          this.confirmUnwatch(series)
        })
    )
  }

  /** 加载中 */
  @Builder
  LoadingView() {
    Column({ space: 12 }) {
      LoadingProgress()
        .width(36)
        .height(36)
        .color(PixState.currentThemeColor)
      Text($r('app.string.loading_info'))
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  /** 空态提示 */
  @Builder
  EmptyHint(message: ResourceStr) {
    Column({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.book'))
        .fontSize(48)
        .fontColor([$r('sys.color.font_fourth')])
      Text(message)
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .textAlign(TextAlign.Center)
        .lineHeight(20)
    }
    .width('100%')
    .padding({ top: 64, left: 32, right: 32, bottom: PixState.bottomRectHeight })
    .justifyContent(FlexAlign.Start)
  }

  /** 底部加载更多提示 */
  @Builder
  FooterHint() {
    Row({ space: 8 }) {
      if (novelWatchVM.isLoading) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color($r('sys.color.font_fourth'))
      }
      Text(novelWatchVM.isLoading ? $r('app.string.loading_info') : '')
        .fontSize(12)
        .fontColor($r('sys.color.font_tertiary'))
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ top: 10, bottom: 10 })
  }

  /** 打开系列目录页（高亮最新一章） */
  private openSeries(series: WatchListSeriesModel): void {
    const params: SeriesPageParams = {
      seriesId: series.id,
      title: series.title,
      currentNovelId: series.latest_content_id
    }
    PixState.pushPage('novel_series', params, true)
  }

  /** 打开系列最新一章（直接进入阅读） */
  private openLatest(series: WatchListSeriesModel): void {
    const params: NovelDetailParams = {
      id: series.latest_content_id,
      autoEnterReading: true
    }
    PixState.pushPage('novel_detail', params, true)
  }

  /** 长按卡片：确认取消追更 */
  private confirmUnwatch(series: WatchListSeriesModel): void {
    toastUtil.showAlertDialog({
      title: $r('app.string.novel_unwatch_confirm'),
      message: series.title,
      primaryButton: {
        value: $r('app.string.cancel'),
        action: () => {
        }
      },
      secondaryButton: {
        value: $r('app.string.manga_unwatch_ok'),
        fontColor: $r('sys.color.ohos_id_color_warning'),
        action: () => {
          this.unwatch(series)
        }
      },
      alignment: DialogAlignment.Bottom
    })
  }

  private async unwatch(series: WatchListSeriesModel): Promise<void> {
    const ok = await novelWatchVM.unwatch(series.id)
    if (ok) {
      toastUtil.showToast({ message: $r('app.string.manga_unwatched') })
    } else {
      toastUtil.showToast({ message: $r('app.string.manga_unwatch_failed') })
    }
  }
}

/** ISO 日期 → "MM/dd"（用于在追卡片更新时间展示） */
function formatUpdateDate(iso: string): string {
  if (!iso || iso.length < 10) return ''
  return iso.substring(5, 10).replace('-', '/')
}
