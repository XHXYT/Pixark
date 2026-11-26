import { NaviContainer } from '../components/NaviContainer';
import { PixState } from '../entryability/AppState';
import { PixivImageComponent } from '../components/PixivImage';
import { NovelSeriesViewModel } from '../viewmodel/NovelSeriesViewModel';
import { NovelDetailParams, SeriesPageParams } from '../common/entity/DetailEntity';
import { UserDetailParams } from '../common/entity/UserDetailEntity';
import { historyVM } from '../viewmodel/HistoryViewModel';
import { PixivNovel } from '../services/PixivTypes';
import { ColorUtils } from '../common/utils/ColorUtils';
import { createLogger } from '../common/utils/Logger';

const logger = createLogger('SeriesPage');

@Builder
export function SeriesPageBuilder(name: string, param: Object) {
  SeriesPage()
}


@ComponentV2
struct SeriesPage {
  @Local vm: NovelSeriesViewModel | null = null;
  @Local seriesTitle: string = '';
  @Local currentNovelId: number = 0;
  @Local readNovelIds: Set<number> = new Set();
  private pageStack: NavPathStack = new NavPathStack();

  build() {
    NaviContainer({
      title: this.seriesTitle || $r('app.string.novel_series'),
      content: () => {
        this.Content()
      },
      onReady: (ctx: NavDestinationContext) => {
        this.pageStack = ctx.pathStack;
        const params = ctx.pathInfo.param as SeriesPageParams | null;
        if (params && params.seriesId) {
          this.currentNovelId = params.currentNovelId ?? 0;
          this.seriesTitle = params.title ?? '';
          this.vm = new NovelSeriesViewModel(params.seriesId);
          this.vm.fetchSeries();
          // 拉取已读章节 ID 集合，用于章节列表标记
          historyVM.getReadNovelIds().then((ids: Set<number>) => {
            this.readNovelIds = ids;
          });
        } else {
          logger.error('SeriesPage: missing seriesId param');
        }
      },
      onBackPressed: () => {
        return false;
      }
    })
  }

  @Builder
  Content() {
    Column() {
      if (!this.vm) {
        // 参数缺失（无 seriesId）：直接显示失败态，避免无限转圈
        Column() {
          Text($r('app.string.content_loading_failed'))
            .fontSize(15)
            .fontColor($r('sys.color.font_secondary'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.vm.isLoading) {
        Column() {
          LoadingProgress()
            .width(48)
            .height(48)
            .color($r('sys.color.ohos_id_color_primary'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.vm.seriesDetail) {
        List({ space: 8 }) {
          ListItem() {
            this.HeaderCard()
          }
          ForEach(this.vm.novels, (novel: PixivNovel) => {
            ListItem() {
              this.ChapterItem(novel)
            }
          }, (novel: PixivNovel) => `chapter_${novel.id}`)
          if (this.vm.hasMore) {
            ListItem() {
              this.LoadMoreFooter()
            }
          }
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        .onReachEnd(() => {
          this.vm?.loadMore();
        })
        .contentEndOffset(PixState.bottomRectHeight + 16)
        .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
      } else {
        Column() {
          Text($r('app.string.content_loading_failed'))
            .fontSize(15)
            .fontColor($r('sys.color.font_secondary'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 系列信息头卡 */
  @Builder
  HeaderCard() {
    Column({ space: 12 }) {
      // 系列标题
      Text(this.vm?.seriesDetail?.title ?? '')
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')

      // 作者
      Row({ space: 8 }) {
        PixivImageComponent({
          imageUrl: this.vm?.seriesDetail?.user?.profile_image_urls?.medium || '',
          imageObjectFit: ImageFit.Cover,
          imageBorder: { radius: 12 }
        })
          .width(24)
          .height(24)
        Text(this.vm?.seriesDetail?.user?.name ?? '')
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
      }
      .onClick(() => {
        const userId = this.vm?.seriesDetail?.user?.id;
        if (userId) {
          const params: UserDetailParams = { id: userId };
          PixState.pushPage('user_detail', params, true);
        }
      })

      // 统计 + 完结状态
      Row({ space: 12 }) {
        Text($r('app.string.chapter_count', this.vm?.seriesDetail?.content_count ?? 0))
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
        Text($r('app.string.total_char_count', this.vm?.seriesDetail?.total_character_count ?? 0))
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
        Text(this.vm?.seriesDetail?.is_concluded ? $r('app.string.series_completed') : $r('app.string.series_ongoing'))
          .fontSize(12)
          .fontColor(this.vm?.seriesDetail?.is_concluded ? PixState.currentThemeColor : $r('sys.color.font_tertiary'))
          .padding({ left: 8, right: 8, top: 2, bottom: 2 })
          .borderRadius(8)
          .backgroundColor(ColorUtils.getColorWithAlphaString(PixState.currentThemeColor, 15))
      }
      .width('100%')

      // 简介
      if (this.stripHtml(this.vm?.seriesDetail?.caption ?? '')) {
        Text(this.stripHtml(this.vm?.seriesDetail?.caption ?? ''))
          .fontSize(13)
          .fontColor($r('sys.color.font_secondary'))
          .width('100%')
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }

      // 追更按钮
      Button(this.vm?.isWatched ? $r('app.string.unwatch_series') : $r('app.string.watch_series'))
        .width('100%')
        .height(42)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .backgroundColor(this.vm?.isWatched ? $r('sys.color.ohos_id_color_button_normal') : PixState.currentThemeColor)
        .fontColor(this.vm?.isWatched ? $r('sys.color.font_primary') : Color.White)
        .borderRadius(21)
        .onClick(() => {
          this.vm?.toggleWatch();
        })
    }
    .padding(16)
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .width('100%')
    .margin({ top: 8 })
  }

  /** 章节条目 */
  @Builder
  ChapterItem(novel: PixivNovel) {
    Row({ space: 12 }) {
      // 左侧封面
      PixivImageComponent({
        imageUrl: novel.image_urls?.medium || '',
        imageObjectFit: ImageFit.Cover,
        imageBorder: { radius: 8 }
      })
        .width(48)
        .height(64)
      // 右侧信息
      Column({ space: 4 }) {
        Text(novel.title)
          .fontSize(15)
          .fontWeight(novel.id === this.currentNovelId ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(novel.id === this.currentNovelId ? PixState.currentThemeColor : $r('sys.color.font_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Row({ space: 8 }) {
          Text($r('app.string.num_words', novel.text_length))
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
          Text(this.formatDate(novel.create_date))
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
          if (novel.id === this.currentNovelId) {
            Text($r('app.string.current_chapter'))
              .fontSize(11)
              .fontColor(Color.White)
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
              .borderRadius(6)
              .backgroundColor(PixState.currentThemeColor)
          } else if (this.readNovelIds.has(novel.id)) {
            Text($r('app.string.read_progress_done'))
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
          }
        }
        .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .width('100%')
    .onClick(() => {
      const detailParams: NovelDetailParams = { id: novel.id };
      PixState.pushPage('novel_detail', detailParams, true);
    })
  }

  /** 加载更多 */
  @Builder
  LoadMoreFooter() {
    Row() {
      if (this.vm?.isLoadMore) {
        LoadingProgress()
          .width(24)
          .height(24)
          .color($r('sys.color.ohos_id_color_primary'))
      } else {
        Text($r('app.string.content_loading'))
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
      }
    }
    .width('100%')
    .height(48)
    .justifyContent(FlexAlign.Center)
  }

  /** 去除 HTML 标签，用于系列简介展示 */
  private stripHtml(html: string): string {
    return html
      .replace(/<br\s*\/?>/gi, '\n')
      .replace(/<[^>]+>/g, '')
      .replace(/&nbsp;/g, ' ')
      .replace(/&lt;/g, '<')
      .replace(/&gt;/g, '>')
      .replace(/&amp;/g, '&')
      .trim();
  }

  private formatDate(dateStr: string): string {
    if (!dateStr) return '';
    const date = new Date(dateStr);
    return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`;
  }
}
