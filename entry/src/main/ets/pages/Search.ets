import { PixivImageComponent } from "../components/PixivImage";
import { PixState } from "../entryability/AppState";
import { PixivTrendingTag } from "../services/PixivTypes";
import { GridColumnsTemplate, TagGridColumnsGap, TagGridRowsGap } from "../common/utils/breakpoint/BreakPoint";
import { toastUtil } from "../common/utils/ToastUtils";
import { searchVM } from "../viewmodel/SearchViewModel";
import { curves } from "@kit.ArkUI";
import { DetailPageParams } from "../common/entity/DetailEntity";
import SearchHistoryInfo from "../common/entity/SearchHistoryInfo";
import { appSettings, AppMode } from "../common/entity/SettingsModel";
import { FanboxFeaturedTag } from "../services/fanbox/FanboxModels";


@ComponentV2
export struct SearchPage {

  private pageInfos: NavPathStack = new NavPathStack();
  aboutToAppear(): void {
    setTimeout(() => {
      this.pageInfos.pushPath({ name: 'search_page' }, false)
    }, 300)
  }

  build() {
    Navigation(this.pageInfos) {
    }
    .hideToolBar(true)
    .hideTitleBar(true)
    .mode(NavigationMode.Stack)
  }

}

@Builder
export function SearchContentBuilder() {
  SearchContent()
}

@ComponentV2
export struct SearchContent {

  private pageInfos: NavPathStack = new NavPathStack();

  build() {
    NavDestination() {
      Column({space: 10}) {
        Text($r('app.string.search'))
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
        Stack({ alignContent: Alignment.End }) {
          Search({ value: searchVM.keyword!!, placeholder: appSettings.app_mode === AppMode.FANBOX ? $r('app.string.fanbox_search_placeholder') : (appSettings.app_mode === AppMode.NOVEL ? $r('app.string.search_placeholder_novel') : $r('app.string.search_placeholder_1')) })
            .defaultFocus(false)
            .focusOnTouch(false)
            .width('100%')
            .geometryTransition('SEARCH_ID', { follow: true })
            .transition(TransitionEffect.OPACITY.animation({ duration: 350, curve: Curve.Friction }))
            .onTouch((event: TouchEvent) => {
              if (event.type === TouchType.Up) {
                this.getUIContext().animateTo({
                  curve: curves.interpolatingSpring(0, 1, 342, 38)
                }, () => {
                  this.pageInfos.pushPath({ name: 'searching_page' }, false);
                })
              }
            })

          // 以图搜图入口
          SymbolGlyph($r('sys.symbol.picture_star_fill'))
            .fontSize(20)
            .fontColor([$r('sys.color.font_secondary')])
            .margin({ right: 12 })
            .padding({ top: 8, bottom: 8, left: 6, right: 2 })
            .onClick(() => {
              PixState.pushPage(appSettings.use_saucenao_webview ? 'image_search_web' : 'image_search', null, true)
            })
        }
        .width('100%')
        .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })

        List({ space: 10 }) {
          // 搜索历史
          if (searchVM.searchHistory.length > 0) {
            ListItem() {
              Column({ space: 5 }) {
                this.historyTitle()
                Scroll() {
                  Flex({ alignItems: ItemAlign.Start, justifyContent: FlexAlign.Start, wrap: FlexWrap.Wrap }) {
                    ForEach(searchVM.searchHistory, (item: SearchHistoryInfo) => {
                      Stack() {
                        Text(item.keyword)
                          .backgroundColor($r('sys.color.button_background_color_transparent'))
                          .padding({ top: 4, bottom: 4, left: 8, right: 8 })
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .textAlign(TextAlign.Center)
                          .borderRadius(6)
                          .borderRadius(4)
                          .fontWeight(300)
                          .fontSize(14)
                          .maxLines(1)
                          .margin(3)
                          .constraintSize({
                            minWidth: '15%',
                            maxWidth: '50%'
                          })
                        if (searchVM.searchHistoryEdit) {
                          SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
                            .fontSize(12)
                            .fontColor([$r('sys.color.font_tertiary')])
                        }
                      }.align(Alignment.TopEnd)
                      .gesture(
                        LongPressGesture()
                          .onAction((event: GestureEvent) => {
                            if (event) {
                              if (!searchVM.searchHistoryEdit) {
                                // 长按进入编辑模式
                                searchVM.searchHistoryEdit = true
                              }
                            }
                          }))
                      .gesture(
                        TapGesture({ count: 1 })
                          .onAction(async (event: GestureEvent) => {
                            if (event) {
                              if (searchVM.searchHistoryEdit) {
                                // 删除
                                if (item.id) {
                                  await searchVM.deleteSearch(item.id)
                                  toastUtil.showToast({ message: $r('app.string.deleted', item.keyword)})
                                }
                              } else {
                                // 设置搜索关键词
                                searchVM.keyword = item.keyword;
                                // 根据当前模式决定搜索类型
                                searchVM.searchType = appSettings.app_mode === AppMode.NOVEL ? 'novel' : 'illust';
                                // 记录搜索历史并执行搜索
                                searchVM.recordSearchKeyword(item.keyword);
                                searchVM.doSearch(true);
                                // 使用动画跳转到搜索结果页面
                                toastUtil.animateTo({
                                  curve: curves.interpolatingSpring(0, 1, 342, 38)
                                }, () => {
                                  this.pageInfos.pushPath({ name: 'searching_page' }, false);
                                })
                              }
                            }
                          }))
                    }, (item: SearchHistoryInfo) => `${item.id}_${item.keyword}`)
                  }
                }
                .constraintSize({ maxHeight: 99 })
                .nestedScroll({
                  scrollForward: NestedScrollMode.SELF_FIRST,
                  scrollBackward: NestedScrollMode.SELF_FIRST,
                })
              }
              .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
            }
          }
          ListItem() {
            Column({ space: 10 }) {
              // 推荐标签
              Text($r('app.string.recommend_tag'))
                .fontSize(18)
                .fontWeight(FontWeight.Bold)
              if ((appSettings.app_mode === AppMode.FANBOX ? searchVM.fanboxTrendingTags.length === 0 : searchVM.trendingTags.length === 0) && searchVM.trendingLoading) {
                // 推荐标签加载中：加载指示（重试/首载同款）
                Column() {
                  LoadingProgress()
                    .width(28)
                    .height(28)
                    .color($r('sys.color.font_secondary'))
                }
                .width('100%')
                .padding({ top: 40, bottom: 40 })
                .justifyContent(FlexAlign.Center)
                .alignItems(HorizontalAlign.Center)
              } else if ((appSettings.app_mode === AppMode.FANBOX ? searchVM.fanboxTrendingTags.length === 0 : searchVM.trendingTags.length === 0) && searchVM.trendingLoadFailed) {
                // 推荐标签加载失败：紧凑错误块 + 重试（搜索框与历史保留）
                Column({ space: 10 }) {
                  SymbolGlyph($r('sys.symbol.wifi_slash'))
                    .fontSize(40)
                    .fontColor([$r('sys.color.font_tertiary')])
                  Text($r('app.string.loading_failed'))
                    .fontSize(14)
                    .fontColor($r('sys.color.font_secondary'))
                  Button($r('app.string.retry'))
                    .controlSize(ControlSize.SMALL)
                    .buttonStyle(ButtonStyleMode.NORMAL)
                    .onClick(() => {
                      searchVM.retryTrendingLoad()
                    })
                }
                .width('100%')
                .padding({ top: 40, bottom: 40 })
                .justifyContent(FlexAlign.Center)
                .alignItems(HorizontalAlign.Center)
              } else if (appSettings.app_mode === AppMode.FANBOX) {
                // FANBOX 模式：tag.getFeatured 合并的精选标签（封面格子，兜底词纯文字）
                Grid() {
                  ForEach(searchVM.fanboxTrendingTags, (item: FanboxFeaturedTag) => {
                    GridItem() {
                      Stack() {
                        if (item.coverUrl.length > 0) {
                          PixivImageComponent({
                            imageUrl: item.coverUrl,
                            imageAspectRatio: 1,
                            imageBorder: { radius: 12 },
                            needMask: true
                          })
                          // 标签名（封面底部）
                          Text() {
                            Span('#')
                            Span(item.tag)
                          }
                          .fontSize(14)
                          .maxLines(1)
                          .fontColor($r('sys.color.font_on_primary'))
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .padding({ left: 8, right: 8, bottom: 8 })
                        } else {
                          // 无封面兜底：与封面瓦片同尺寸的正方形空白格子
                          Column({ space: 4 }) {
                            Text() {
                              Span('#')
                              Span(item.tag)
                            }
                              .fontSize(15)
                              .maxLines(1)
                              .fontColor($r('sys.color.font_primary'))
                              .textOverflow({ overflow: TextOverflow.Ellipsis })
                            if (item.count > 0) {
                              Text(`${item.count}`)
                                .fontSize(11)
                                .fontColor($r('sys.color.font_tertiary'))
                            }
                          }
                          .width('100%')
                          .aspectRatio(1)
                          .alignItems(HorizontalAlign.Center)
                          .justifyContent(FlexAlign.Center)
                          .borderRadius(12)
                          .backgroundColor($r('sys.color.comp_background_tertiary'))
                          // 与封面瓦片同款立体阴影（needMask 遮罩层带出的 offset 6 + radius 12）
                          .shadow({ radius: 12, color: $r('app.color.image_shadow_color'), offsetX: 6, offsetY: 6 })
                          .padding({ left: 8, right: 8 })
                        }
                      }
                      .alignContent(Alignment.Bottom)
                    }
                    .gesture(
                      TapGesture({ count: 1 })
                        .onAction((event: GestureEvent) => {
                          if (event) {
                            // 跳转标签投稿列表页（post.listTagged）
                            PixState.pushPage('fanbox_tagged', item.tag, true);
                          }
                        }))
                  }, (item: FanboxFeaturedTag) => `${item.tag}_${item.count}_${item.coverUrl.length > 0}`)
                }
                .scrollBar(BarState.Off)
                .edgeEffect(EdgeEffect.Spring)
                .nestedScroll(searchVM.nestedScrollOptions)
                .contentEndOffset((PixState.TabBarVertical ? 125 : 160) + PixState.bottomRectHeight)
                .columnsTemplate(GridColumnsTemplate(PixState.widthBp))
                .columnsGap(TagGridColumnsGap(PixState.widthBp))
                .rowsGap(TagGridRowsGap(PixState.widthBp))
                // 瓦片阴影（offset 6 + 模糊 12）需画过瓦片右缘：页边距转为 Grid 内部右 padding，
                // 让 Grid viewport 延伸到屏幕右缘，阴影画进留白、由屏幕边缘兜底裁剪（同 WaterFlowView 方案）
                .padding({ right: PixState.PageMarginValue })
              } else {
                Grid() {
                  ForEach(searchVM.trendingTags, (item: PixivTrendingTag) => {
                    GridItem() {
                      Stack() {
                        // 封面图
                        PixivImageComponent({
                          imageUrl: item.illust.image_urls.square_medium,
                          imageAspectRatio: 1,
                          imageBorder: { radius: 12 },
                          needMask: true
                        })
                        // 标签名（按开关决定显示译文或原文）
                        Text() {
                          Span('#')
                          Span(appSettings.show_tag_translation ? (item.translated_name || item.tag) : item.tag)
                        }
                        .fontSize(14)
                        .maxLines(1)
                        .fontColor($r('sys.color.font_on_primary'))
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      }
                      .alignContent(Alignment.Bottom)
                    }
                    .gesture(
                      LongPressGesture()
                        .onAction((event: GestureEvent) => {
                          if (event) {
                            // 长按进入详情页
                            searchVM.handleLongPressGesture(item)
                          }
                        }))
                    .gesture(
                      TapGesture({ count: 1 })
                        .onAction((event: GestureEvent) => {
                          if (event) {
                            // 设置搜索关键词为标签名（优先使用翻译名）
                            searchVM.keyword = item.translated_name || item.tag;
                            // 点击标签时，切到当前模式对应的搜索类型
                            searchVM.searchType = appSettings.app_mode === AppMode.NOVEL ? 'novel' : 'illust';
                            // 记录搜索历史并执行搜索
                            searchVM.recordSearchKeyword(searchVM.keyword);
                            searchVM.doSearch(true);
                            // 使用动画跳转到搜索结果页面
                            toastUtil.animateTo({
                              curve: curves.interpolatingSpring(0, 1, 342, 38)
                            }, () => {
                              this.pageInfos.pushPath({ name: 'searching_page' }, false);
                            })
                          }
                        }))
                  })
                }
                .scrollBar(BarState.Off)
                .edgeEffect(EdgeEffect.Spring)
                .nestedScroll(searchVM.nestedScrollOptions)
                .contentEndOffset((PixState.TabBarVertical ? 125 : 160) + PixState.bottomRectHeight)
                .columnsTemplate(GridColumnsTemplate(PixState.widthBp))
                .columnsGap(TagGridColumnsGap(PixState.widthBp))
                .rowsGap(TagGridRowsGap(PixState.widthBp))
                // 瓦片阴影（offset 6 + 模糊 12）需画过瓦片右缘：页边距转为 Grid 内部右 padding，
                // 让 Grid viewport 延伸到屏幕右缘，阴影画进留白、由屏幕边缘兜底裁剪（同 WaterFlowView 方案）
                .padding({ right: PixState.PageMarginValue })
              }
            }
            .justifyContent(FlexAlign.Start)
            .alignItems(HorizontalAlign.Start)
            // 只加左 padding：Grid 需延伸到屏幕右缘，瓦片右缘与页边距对齐由 Grid 内部右 padding 保证
            .padding({ left: PixState.PageMarginValue })
          }
        }
        .scrollBar(BarState.Off)
        // .onReachStart(() => {
        //   if (PixState.currentTab == 3 && PixState.TabBarVertical) {
        //     PixState.tabsController.changeIndex(2)
        //   }
        // })
        // .onReachEnd(() => {
        //   if (PixState.currentTab == 3 && PixState.TabBarVertical) {
        //     PixState.tabsController.changeIndex(4)
        //   }
        // })
      }
      .alignItems(HorizontalAlign.Start)
      // 不设水平 padding：外层 List 需铺满屏宽，页边距由各子项自带，
      // 网格瓦片阴影才能画进右侧留白、在屏幕边缘兜底裁剪（同 WaterFlowView 方案）
    }
    .hideToolBar(true)
    .hideTitleBar(true)
    .transition(TransitionEffect.OPACITY)
    .onReady((context: NavDestinationContext) => {
      this.pageInfos = context.pathStack;
    })
    .onBackPressed(() => {
      return true
    })
  }

  aboutToAppear(): void {
    searchVM.loadData()
  }

  @Builder
  historyTitle() {
    Row({ space: 10 }) {
      Text($r('app.string.search_history'))
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
      Blank()
      if (searchVM.searchHistoryEdit) {
        Text($r('app.string.cancel'))
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_secondary'))
          .onClick(() => {
            searchVM.searchHistoryEdit = false
          })
        SymbolGlyph($r('sys.symbol.ohos_trash_circle'))
          .fontSize(22)
          .fontColor([$r('sys.color.font_tertiary')])
          .onClick(() => {
            searchVM.clearSearchHistory()
          })
      }
    }.width('100%')
    .justifyContent(FlexAlign.Start)
  }

}