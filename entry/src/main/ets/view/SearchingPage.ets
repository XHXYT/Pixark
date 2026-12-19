import { curves, LengthMetrics, SegmentButtonV2Items, TabSegmentButtonV2 } from '@kit.ArkUI';
import { UserListView } from '../components/UsersListView';
import { WaterFlowView } from '../components/WaterFlowView';
import { SuggestionItem } from '../common/entity/SearchSuggestion';
import { PixState, _PixState } from '../entryability/AppState';
import { toastUtil } from '../common/utils/ToastUtils';
import { searchVM, SearchAdvancedFilter } from '../viewmodel/SearchViewModel';
import { NaviContainer } from '../components/NaviContainer';
import { PixivIllust, PixivNovel } from '../services/PixivTypes';
import { appSettings, AppMode } from '../common/entity/SettingsModel';
import { NovelListView } from '../components/NovelListView';
import { FanboxCreatorCard } from '../components/FanboxCards';
import { FanboxCreatorItem } from '../services/fanbox/FanboxModels';
import { ErrorStateView } from '../components/ErrorStateView';

/** 过滤胶囊（高级搜索面板用） */
@ComponentV2
struct FilterPill {
  @Param text: ResourceStr = ''
  @Param selected: boolean = false
  @Event onPillClick: () => void = () => {
  }

  build() {
    Text(this.text)
      .fontSize(13)
      .fontColor(this.selected ? Color.White : $r('sys.color.font_secondary'))
      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
      .backgroundColor(this.selected ? PixState.currentThemeColor : $r('sys.color.comp_background_tertiary'))
      .borderRadius(16)
      .onClick(() => this.onPillClick())
  }
}


/** 主栈跳转参数：从搜索 Tab 之外（主 pageStack）进入时传 mainStack=true，页面自行避让状态栏 */
export interface SearchingPageParams {
  mainStack?: boolean;
}


@Builder
export function SearchingPageBuilder() {
  SearchingPage()
}


@ComponentV2
export default struct SearchingPage {


  @Local searchTypeSelectedIndex: number = 0;
  /** 主栈进入时的顶部避让高度（搜索 Tab 内由 Tabs padding 避让，无需重复） */
  @Local padTop: number = 0
  /** 高级过滤面板开关 */
  @Local showFilterPanel: boolean = false
  /** 最低收藏数输入缓冲（避免 TextInput 直接绑定数值导致回写跳动） */
  @Local minBookmarkInput: string = ''

  private pageInfos: NavPathStack = new NavPathStack();
  private panOptionL: PanGestureOptions = new PanGestureOptions({ direction: PanDirection.Left })
  private panOptionR: PanGestureOptions = new PanGestureOptions({ direction: PanDirection.Right })
  private nestedScrollOptions: NestedScrollOptions = {
    scrollForward: NestedScrollMode.PARENT_FIRST,
    scrollBackward: NestedScrollMode.SELF_FIRST
  }
  /** 进入页面时的关键词快照：Search 回填该词触发的 onChange 不算用户输入，不弹建议层 */
  private mountKeyword: string = ''

  aboutToAppear(): void {
    // 与 VM 搜索类型同步（从搜索首页点历史/标签进入时 searchType 已就位）
    this.searchTypeSelectedIndex = searchVM.searchType === 'user' ? 1 : 0;
    // 清除残留建议浮层，避免盖住已触发的结果区
    this.mountKeyword = searchVM.keyword
    searchVM.showSuggestions = false
  }

  /** Date -> YYYY-MM-DD */
  private formatDate(d: Date): string {
    const m = d.getMonth() + 1;
    const day = d.getDate();
    const pad = (n: number): string => n < 10 ? `0${n}` : `${n}`;
    return `${d.getFullYear()}-${pad(m)}-${pad(day)}`;
  }

  /** 是否有非默认的过滤条件（漏斗红点提示） */
  private hasActiveFilter(): boolean {
    const f = searchVM.advFilter;
    return f.sort !== 'date_desc' || f.target !== 'partial_match_for_tags' ||
      f.startDate !== '' || f.endDate !== '' || f.minBookmark > 0 ||
      f.r18 !== 'all' || f.ai !== 'all';
  }

  /** 打开过滤面板（同步收藏数输入缓冲） */
  private openFilterPanel(): void {
    this.minBookmarkInput = searchVM.advFilter.minBookmark > 0 ? String(searchVM.advFilter.minBookmark) : '';
    this.showFilterPanel = true;
  }

  /** 弹出日期选择器（isStart 为 true 选开始日期，否则选结束日期） */
  private showDatePicker(isStart: boolean): void {
    _PixState.UIContext.showDatePickerDialog({
      start: new Date(2000, 0, 1),
      end: new Date(2100, 11, 31),
      showTime: false,
      onDateAccept: (value: Date) => {
        const text = this.formatDate(value);
        if (isStart) {
          searchVM.advFilter.startDate = text;
          // 起始晚于结束时自动对齐
          if (searchVM.advFilter.endDate && searchVM.advFilter.endDate < text) {
            searchVM.advFilter.endDate = text;
          }
        } else {
          searchVM.advFilter.endDate = text;
          if (searchVM.advFilter.startDate && searchVM.advFilter.startDate > text) {
            searchVM.advFilter.startDate = text;
          }
        }
      }
    });
  }

  private get searchTypeItems(): SegmentButtonV2Items {
    return appSettings.app_mode === AppMode.NOVEL
      ? new SegmentButtonV2Items([{ text: $r('app.string.novel') }, { text: $r('app.string.user_author') }])
      : new SegmentButtonV2Items([{ text: $r('app.string.illust') }, { text:$r('app.string.user_author') }]);
  }

  build() {
    NaviContainer({
      content: () => {
        this.Content()
      },
      transitionEffect: TransitionEffect.OPACITY,
      onBackPressed: () => {
        toastUtil.animateTo({
          curve: curves.interpolatingSpring(0, 1, 342, 38),
        }, () => {
          this.pageInfos.pop(false)
        })
        searchVM.keyword = ''
        return true;
      },
      onReady: (ctx) => {
        this.pageInfos = ctx.pathStack;
        const p = ctx?.pathInfo?.param as SearchingPageParams | undefined;
        if (p && p.mainStack) {
          this.padTop = PixState.topRectHeight;
        }
      }
    })
  }

  @Builder
  Content() {
    Column() {
      // 搜索栏
      Row({space: 5}) {
        // 返回图标
        Button({ type: ButtonType.Circle, stateEffect: false }) {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontColor([$r('sys.color.font_primary')])
            .fontSize(29)
        }
        .transition(TransitionEffect.asymmetric(
          TransitionEffect.OPACITY
            .animation({ duration: 200, delay: 150, curve: curves.cubicBezierCurve(0.33, 0, 0.67, 1) }),
          TransitionEffect.OPACITY
            .animation({ duration: 200, curve: curves.cubicBezierCurve(0.33, 0, 0.67, 1) })
        ))
        .backgroundColor($r('sys.color.button_background_color_transparent'))
        .width(40).height(40)
        .onTouch((event: TouchEvent) => {
          if (event.type === TouchType.Up) {
            this.getUIContext().animateTo({
              curve: curves.interpolatingSpring(0, 1, 342, 38)
            }, () => {
              this.pageInfos.pop(false)
              searchVM.keyword = ''
            })
          }
        })
        Search({ value: searchVM.keyword!!, placeholder: $r('app.string.search_placeholder_2') })
          .transition(TransitionEffect.opacity(0.99))
          .geometryTransition('SEARCH_ID')
          // 带关键词进入（历史/标签入口）不抢焦点直接展示结果；空词进入才弹键盘
          .defaultFocus(searchVM.keyword.length === 0)
          .height(40)
          .focusOnTouch(true)
          .onSubmit(() => {
            searchVM.handleSearchInput(searchVM.keyword, searchVM.searchType, true)
          })
          .layoutWeight(1)
          .id('SEARCH_ID')
          .onChange((value) => {
            // 回填关键词触发的 onChange（非用户输入）不更新建议，避免浮层盖住结果
            if (value === this.mountKeyword) {
              return
            }
            searchVM.updateSuggestions(value)
          })
        // 高级过滤入口（仅作品搜索显示；FANBOX 创作者搜索无过滤）
        if (appSettings.app_mode !== AppMode.FANBOX && searchVM.searchType !== 'user') {
          Stack({ alignContent: Alignment.TopEnd }) {
            Button({ type: ButtonType.Circle, stateEffect: false }) {
              SymbolGlyph($r('sys.symbol.funnel'))
                .fontColor([$r('sys.color.font_primary')])
                .fontSize(22)
            }
            .backgroundColor($r('sys.color.button_background_color_transparent'))
            .width(40).height(40)
            .onClick(() => {
              this.openFilterPanel()
            })
            if (this.hasActiveFilter()) {
              Circle({ width: 8, height: 8 })
                .fill('#FF3B30')
                .margin({ top: 6, right: 6 })
            }
          }
          .width(40).height(40)
          .bindSheet(this.showFilterPanel, this.FilterPanelBuilder(), {
            height: SheetSize.FIT_CONTENT,
            dragBar: true,
            showClose: true,
            onDisappear: () => {
              this.showFilterPanel = false
            }
          })
        }
      }
      .width('100%').height(56)
      .padding(({
        left: PixState.PageMarginValue,
        right: PixState.PageMarginValue
      }))
      // 建议列表
      if (searchVM.showSuggestions && searchVM.suggestions.length > 0) {
        Column() {
          List({ space: 1 }) {
            ForEach(searchVM.suggestions, (item: SuggestionItem) => {
              ListItem() {
                Row() {
                  Text(item.text)
                    .fontSize(14)
                    .margin({ left: 8 })
                }
                .width('100%')
                .padding({
                  left: PixState.PageMarginValue,
                  right: PixState.PageMarginValue,
                  top: 10, bottom: 10
                })
              }
              .onClick(() => {
                let type: 'illust' | 'novel' | 'user' = 'illust'; // 默认插画
                if (item.type === 'novel_jump') {
                  type = 'novel';
                } else if (item.type === 'user_jump') {
                  type = 'user';
                } else if (item.type === 'keyword_search') {
                  // 如果是普通关键词搜索，根据当前全局模式决定搜什么
                  type = appSettings.app_mode === AppMode.NOVEL ? 'novel' : 'illust';
                }
                searchVM.handleSearchInput(item.value, type, true);
              })
            }, (item: SuggestionItem) => `${item.type}_${item.value}`)
          }
          .borderRadius({ bottomLeft: 12, bottomRight: 12 })
          .backgroundColor($r('sys.color.button_background_color_transparent'))
          .shadow({ radius: 12, color: $r('sys.color.button_background_color_transparent'), offsetX: 6, offsetY: 6 })
        }
        .width('100%')
        .padding(({
          left: PixState.PageMarginValue,
          right: PixState.PageMarginValue
        }))
      } else if (appSettings.app_mode === AppMode.FANBOX) {
        // FANBOX 模式：创作者搜索结果
        this.FanboxCreatorResults()
      } else {
        // 结果类型栏
        Row() {
          TabSegmentButtonV2({
            items: this.searchTypeItems,
            selectedIndex: this.searchTypeSelectedIndex!!,
            onItemClicked: (tab) => {
              this.searchTypeSelectedIndex = tab
              if (tab == 0) {
                searchVM.searchType = appSettings.app_mode === AppMode.NOVEL ? 'novel' : 'illust'
              } else {
                searchVM.searchType = 'user'
              }
              searchVM.doSearch(false)
            }
          })
        }
        .transition(TransitionEffect.asymmetric(
          TransitionEffect.OPACITY
            .combine(TransitionEffect.translate({ y: 100 })),
          TransitionEffect.OPACITY.animation({ duration: 0 })
        ))
        .margin(({
          bottom: 10,
          left: PixState.PageMarginValue,
          right: PixState.PageMarginValue
        }))

        // 搜索进行中且无结果：加载指示（重试/首载同款）
        if (searchVM.isSearching && this.currentResultListEmpty()) {
          Column({ space: 12 }) {
            LoadingProgress()
              .width(36)
              .height(36)
              .color($r('sys.color.font_secondary'))
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        }
        // 搜索失败且无结果：错误态 + 重试（重发当前关键词）
        else if (searchVM.resultLoadFailed && this.currentResultListEmpty()) {
          Column() {
            ErrorStateView({
              message: $r('app.string.loading_failed'),
              detail: searchVM.resultLoadError,
              onRetry: () => {
                searchVM.retryLastSearch()
              }
            })
          }
          .width('100%')
          .layoutWeight(1)
        } else if (this.searchTypeSelectedIndex == 0) {
          if (searchVM.searchType === 'novel') {
            // 小说
            NovelListView({
              contentEndOffset: (PixState.TabBarVertical ? 125 : 160) + PixState.bottomRectHeight,
              novelList: searchVM.resultNovels,
              onItemClick: (novel: PixivNovel) => {
                searchVM.handleNovelClick(novel)
              },
              onReachEnd: () => {
                searchVM.loadMoreSearchResult()
              }
            })
              .transition(TransitionEffect.asymmetric(
                TransitionEffect.OPACITY
                  .combine(TransitionEffect.translate({ y: 100 })),
                TransitionEffect.OPACITY.animation({ duration: 0 })
              ))
          } else {
            // 插画：外层 List 负责滚动，瀑布流以内容高度嵌入并关闭自身裁剪，
            // 边缘卡片阴影画进留白不被截断
            List() {
              ListItem() {
                Column() {
                  WaterFlowView({
                    illustList: searchVM.resultIllusts,
                    nestedScroll: this.nestedScrollOptions,
                    clipContent: false,
                    onCardClick: (illust) => {
                      searchVM.handleIllustClick(illust)
                    },
                    onReachEnd: () => {
                      // 只有非测试环境且当前不处于加载中时、存在下一页数据会触发数据更新
                      if (!PixState.isTest) {
                        searchVM.loadMoreSearchResult()
                      }
                    }
                  })
                    .transition(TransitionEffect.asymmetric(
                      TransitionEffect.OPACITY
                        .combine(TransitionEffect.translate({ y: 100 })),
                      TransitionEffect.OPACITY.animation({ duration: 0 })
                    ))
                }
              }
            }
            .scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.Spring)
            .contentEndOffset((PixState.TabBarVertical ? 125 : 160) + PixState.bottomRectHeight)
            .layoutWeight(1)
          }
        } else {
          // 画师
          UserListView({
            userPres: searchVM.resultUsers,
            contentEndOffset: (PixState.TabBarVertical ? 125 : 160) + PixState.bottomRectHeight,
            onButtonClick: (result: boolean, err?: string) => {
            },
            onImageClick: (illust: PixivIllust) => {
              searchVM.handleIllustClick(illust)
            },
            onReachEnd: () => {
              searchVM.loadMoreSearchResult()
            }
          })
            .transition(TransitionEffect.asymmetric(
              TransitionEffect.OPACITY
                .combine(TransitionEffect.translate({ y: 100 })),
              TransitionEffect.OPACITY.animation({ duration: 0 })
            ))
        }
      }
    }
    .backgroundColor($r('sys.color.background_primary'))
    .size({ width: '100%', height: '100%' })
    .padding({ top: this.padTop })
    // 左滑手势
    .gesture(
      PanGesture(this.panOptionL)
        .onActionStart((event: GestureEvent) => {
          if (event && appSettings.app_mode !== AppMode.FANBOX) {
            toastUtil.animateTo({
              duration: 300,
              curve: Curve.EaseOut,
              playMode: PlayMode.Normal,
            }, () => {
              this.searchTypeSelectedIndex = 1
              searchVM.searchType = 'user'
              searchVM.doSearch(false)
            })
          }
        }),
    )
    // 右滑滑手势
    .gesture(
      PanGesture(this.panOptionR)
        .onActionStart((event: GestureEvent) => {
          if (event && appSettings.app_mode !== AppMode.FANBOX) {
            toastUtil.animateTo({
              duration: 300,
              curve: Curve.EaseOut,
              playMode: PlayMode.Normal,
            }, () => {
              this.searchTypeSelectedIndex = 0
              searchVM.searchType = appSettings.app_mode === AppMode.NOVEL ? 'novel' : 'illust'
              searchVM.doSearch(false)
            })
          }
        }),
    )
  }

  /** 当前搜索类型的结果列表是否为空（供结果区错误态判定） */
  private currentResultListEmpty(): boolean {
    if (searchVM.searchType === 'novel') {
      return searchVM.resultNovels.length === 0;
    }
    if (searchVM.searchType === 'user') {
      return searchVM.resultUsers.length === 0;
    }
    return searchVM.resultIllusts.length === 0;
  }

  /** FANBOX 创作者搜索结果列表（无结果显示输入提示） */
  @Builder
  FanboxCreatorResults() {
    if (searchVM.fanboxCreators.length === 0 && searchVM.isSearching) {
      // 搜索进行中：加载指示（重试/首载同款）
      Column({ space: 12 }) {
        LoadingProgress()
          .width(36)
          .height(36)
          .color($r('sys.color.font_secondary'))
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    } else if (searchVM.fanboxCreators.length === 0 && searchVM.resultLoadFailed) {
      // 搜索失败：错误态 + 重试
      Column() {
        ErrorStateView({
          message: $r('app.string.loading_failed'),
          detail: searchVM.resultLoadError,
          onRetry: () => {
            searchVM.retryLastSearch()
          }
        })
      }
      .width('100%')
      .layoutWeight(1)
    } else if (searchVM.fanboxCreators.length === 0) {
      Column({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.curve_magnifyingglass'))
          .fontSize(36)
          .fontColor([$r('sys.color.font_tertiary')])
        Text($r('app.string.fanbox_search_hint'))
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    } else {
      List({ space: 12 }) {
        Repeat(searchVM.fanboxCreators)
          .each((repeatItem: RepeatItem<FanboxCreatorItem>) => {
            ListItem() {
              FanboxCreatorCard({
                creator: repeatItem.item,
                onCardClick: (c: FanboxCreatorItem) => {
                  if (c.creatorId.length > 0) {
                    PixState.pushPage('fanbox_creator', c.creatorId, true);
                  }
                }
              })
            }
          })
          .key((creator: FanboxCreatorItem) => creator.creatorId)
          // 懒加载必须显式开启；reusable:false——卡片 @Local 关注态防串数据（同 FanboxCreatorsPage）
          .virtualScroll({ reusable: false })

        if (searchVM.isLoadingMore) {
          ListItem() {
            Row() {
              LoadingProgress()
                .width(20)
                .height(20)
                .color($r('sys.color.font_secondary'))
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            .padding({ top: 4, bottom: 4 })
          }
        }
      }
      .width('100%')
      .layoutWeight(1)
      .cachedCount(2)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .onReachEnd(() => {
        searchVM.loadMoreSearchResult()
      })
      // 底部悬浮 Tab 栏（barOverlap）遮挡补偿
      .contentEndOffset((PixState.TabBarVertical ? 125 : 160) + PixState.bottomRectHeight)
      .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue, top: 4, bottom: 16 })
    }
  }

  /** 面板小节标题 */
  @Builder
  FilterSectionLabel(title: ResourceStr) {
    Text(title)
      .fontSize(14)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('sys.color.font_primary'))
  }

  /** 高级过滤面板内容 */
  @Builder
  FilterPanelBuilder() {
    Column({ space: 16 }) {
      Text($r('app.string.search_filter'))
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')

      Scroll() {
        Column({ space: 16 }) {
          // 排序
          Column({ space: 8 }) {
            this.FilterSectionLabel($r('app.string.sort_order'))
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
              FilterPill({
                text: $r('app.string.sort_date_desc'),
                selected: searchVM.advFilter.sort === 'date_desc',
                onPillClick: () => {
                  searchVM.advFilter.sort = 'date_desc'
                }
              })
              FilterPill({
                text: $r('app.string.sort_date_asc'),
                selected: searchVM.advFilter.sort === 'date_asc',
                onPillClick: () => {
                  searchVM.advFilter.sort = 'date_asc'
                }
              })
              FilterPill({
                text: $r('app.string.sort_popular'),
                selected: searchVM.advFilter.sort === 'popular',
                onPillClick: () => {
                  searchVM.advFilter.sort = 'popular'
                }
              })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')

          // 匹配目标
          Column({ space: 8 }) {
            this.FilterSectionLabel($r('app.string.match_target'))
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
              FilterPill({
                text: $r('app.string.target_partial_tags'),
                selected: searchVM.advFilter.target === 'partial_match_for_tags',
                onPillClick: () => {
                  searchVM.advFilter.target = 'partial_match_for_tags'
                }
              })
              FilterPill({
                text: $r('app.string.target_exact_tags'),
                selected: searchVM.advFilter.target === 'exact_match_for_tags',
                onPillClick: () => {
                  searchVM.advFilter.target = 'exact_match_for_tags'
                }
              })
              FilterPill({
                text: $r('app.string.target_title_caption'),
                selected: searchVM.advFilter.target === 'title_and_caption',
                onPillClick: () => {
                  searchVM.advFilter.target = 'title_and_caption'
                }
              })
              // 正文匹配仅小说搜索支持
              if (searchVM.searchType === 'novel') {
                FilterPill({
                  text: $r('app.string.target_text'),
                  selected: searchVM.advFilter.target === 'text',
                  onPillClick: () => {
                    searchVM.advFilter.target = 'text'
                  }
                })
              }
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')

          // 日期范围
          Column({ space: 8 }) {
            this.FilterSectionLabel($r('app.string.date_range'))
            Row({ space: 8 }) {
              Button(searchVM.advFilter.startDate || $r('app.string.start_date'))
                .fontSize(13)
                .fontColor(searchVM.advFilter.startDate ? $r('sys.color.font_primary') : $r('sys.color.font_secondary'))
                .backgroundColor($r('sys.color.comp_background_tertiary'))
                .padding({ left: 12, right: 12, top: 7, bottom: 7 })
                .height(34)
                .onClick(() => {
                  this.showDatePicker(true)
                })
              Button(searchVM.advFilter.endDate || $r('app.string.end_date'))
                .fontSize(13)
                .fontColor(searchVM.advFilter.endDate ? $r('sys.color.font_primary') : $r('sys.color.font_secondary'))
                .backgroundColor($r('sys.color.comp_background_tertiary'))
                .padding({ left: 12, right: 12, top: 7, bottom: 7 })
                .height(34)
                .onClick(() => {
                  this.showDatePicker(false)
                })
              if (searchVM.advFilter.startDate || searchVM.advFilter.endDate) {
                Button($r('app.string.clear_date'))
                  .fontSize(13)
                  .fontColor($r('sys.color.font_secondary'))
                  .backgroundColor($r('sys.color.button_background_color_transparent'))
                  .padding({ left: 8, right: 8, top: 7, bottom: 7 })
                  .height(34)
                  .onClick(() => {
                    searchVM.advFilter.startDate = ''
                    searchVM.advFilter.endDate = ''
                  })
              }
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')

          // 最低收藏数
          Column({ space: 8 }) {
            this.FilterSectionLabel($r('app.string.min_bookmark'))
            TextInput({ text: this.minBookmarkInput, placeholder: '0' })
              .type(InputType.Number)
              .fontSize(14)
              .height(40)
              .backgroundColor($r('sys.color.comp_background_tertiary'))
              .onChange((value: string) => {
                this.minBookmarkInput = value
                const n = Number.parseInt(value)
                searchVM.advFilter.minBookmark = Number.isNaN(n) || n <= 0 ? 0 : n
              })
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')

          // R-18 内容
          Column({ space: 8 }) {
            this.FilterSectionLabel($r('app.string.r18_content'))
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
              FilterPill({
                text: $r('app.string.all'),
                selected: searchVM.advFilter.r18 === 'all',
                onPillClick: () => {
                  searchVM.advFilter.r18 = 'all'
                }
              })
              FilterPill({
                text: $r('app.string.safe_only'),
                selected: searchVM.advFilter.r18 === 'safe',
                onPillClick: () => {
                  searchVM.advFilter.r18 = 'safe'
                }
              })
              FilterPill({
                text: $r('app.string.r18_only'),
                selected: searchVM.advFilter.r18 === 'r18',
                onPillClick: () => {
                  searchVM.advFilter.r18 = 'r18'
                }
              })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')

          // AI 作品
          Column({ space: 8 }) {
            this.FilterSectionLabel($r('app.string.ai_content'))
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
              FilterPill({
                text: $r('app.string.all'),
                selected: searchVM.advFilter.ai === 'all',
                onPillClick: () => {
                  searchVM.advFilter.ai = 'all'
                }
              })
              FilterPill({
                text: $r('app.string.exclude_ai'),
                selected: searchVM.advFilter.ai === 'exclude',
                onPillClick: () => {
                  searchVM.advFilter.ai = 'exclude'
                }
              })
              FilterPill({
                text: $r('app.string.ai_only'),
                selected: searchVM.advFilter.ai === 'only',
                onPillClick: () => {
                  searchVM.advFilter.ai = 'only'
                }
              })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
        }
        .width('100%')
      }
      .constraintSize({ maxHeight: 460 })
      .scrollBar(BarState.Off)
      .width('100%')

      // 底部操作按钮
      Row({ space: 12 }) {
        Button($r('app.string.reset_filter'))
          .fontSize(15)
          .layoutWeight(1)
          .height(40)
          .backgroundColor($r('sys.color.comp_background_list_card'))
          .fontColor($r('sys.color.font_primary'))
          .onClick(() => {
            searchVM.advFilter = new SearchAdvancedFilter()
            this.minBookmarkInput = ''
            searchVM.doSearch(true)
            this.showFilterPanel = false
          })
        Button($r('app.string.apply_filter'))
          .fontSize(15)
          .layoutWeight(1)
          .height(40)
          .backgroundColor(PixState.currentThemeColor)
          .fontColor(Color.White)
          .onClick(() => {
            searchVM.doSearch(true)
            this.showFilterPanel = false
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 16, bottom: PixState.bottomRectHeight + 12 })
    .alignItems(HorizontalAlign.Start)
  }

}
