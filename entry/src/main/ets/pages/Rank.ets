import { PixState, _PixState } from "../entryability/AppState"
import { rankVM } from "../viewmodel/RankViewModel"
import { appSettings, AppMode } from "../common/entity/SettingsModel"
import { WaterFlowView } from "../components/WaterFlowView"
import { RankTab } from "../common/entity/RankModel"
import { NovelListView } from "../components/NovelListView"
import { PixivNovel } from "../services/PixivTypes"
import { SkeletonPlaceholder } from "../components/SkeletonPlaceholder"
import { ErrorStateView } from "../components/ErrorStateView"
import { createLogger } from '../common/utils/Logger';

const logger = createLogger('Rank');


@ComponentV2
export struct Rank {
  @Local showEditPanel: boolean = false
  @Local showDatePicker: boolean = false
  @Local skeletonOpacity: number = 1
  private intervalId: number = -1
  private selectedDate: Date = new Date()

  // 瀑布流嵌套滚动选项（同主页：外层 List 优先）
  private nestedScrollOptions: NestedScrollOptions = {
    scrollForward: NestedScrollMode.PARENT_FIRST,
    scrollBackward: NestedScrollMode.SELF_FIRST
  }

  aboutToAppear(): void {
    // 如果已经有配置，自动加载第一项（等 Token 就绪门闩，失败自动重试一次）
    if (!rankVM.isEmptyConfig) {
      const firstTab = rankVM.activeTabs[0];
      if (firstTab) {
        rankVM.currentMode = firstTab.key;
        rankVM.initialLoad();
      }
    }
    // 骨架屏闪烁动画
    this.intervalId = setInterval(() => {
      this.skeletonOpacity = this.skeletonOpacity === 1 ? 0.4 : 1;
    }, 800);
  }

  aboutToDisappear(): void {
    if (this.intervalId !== -1) clearInterval(this.intervalId);
  }

  build() {
    Column() {
      // 顶部：Tab 栏 + 操作按钮
      this.Header()
      // 内容区域
      if (rankVM.isEmptyConfig) {
        this.EmptyState()
      } else if (rankVM.isLoading
        && (appSettings.app_mode === AppMode.NOVEL ? rankVM.rankNovels.length === 0 : rankVM.rankList.length === 0)) {
        // 首载/切 Tab/切日期时的骨架屏（加载更多不打断列表，不显示）
        this.RankSkeleton()
      } else if (!rankVM.isLoading && rankVM.loadFailed
        && (appSettings.app_mode === AppMode.NOVEL ? rankVM.rankNovels.length === 0 : rankVM.rankList.length === 0)) {
        // 加载失败且无内容：错误态 + 重试
        ErrorStateView({
          message: $r('app.string.loading_failed'),
          detail: rankVM.loadError,
          onRetry: () => {
            rankVM.fetchRanking()
          }
        })
      } else {
        this.RankList()
      }
    }
    .size({ width: '100%', height: '100%' })
    .bindSheet($$this.showEditPanel, this.EditPanelBuilder(), {
      height: '70%',
      dragBar: true,
      onWillAppear: () => rankVM.openEditMode(),
      onWillDisappear: () => {
        // 关闭时自动保存
        rankVM.saveModes()
      }
    })
  }

  // 头部区域
  @Builder Header() {
    Row({ space: 8 }) {
      // Tab 滚动区域
      Scroll() {
        Row({ space: 12 }) {
          ForEach(rankVM.activeTabs, (tab: RankTab) => {
            Text(tab.label)
              .fontSize(16)
              .fontColor(rankVM.currentMode === tab.key ? PixState.currentThemeColor : $r('sys.color.font_primary'))
              .fontWeight(rankVM.currentMode === tab.key ? FontWeight.Bold : FontWeight.Normal)
              .onClick(() => {
                rankVM.changeMode(tab.key)
              })
          })
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .layoutWeight(1)

      // 日期按钮
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.calendar'))
          .fontColor([$r('sys.color.font_primary')])
          .fontSize(24)
      }
      .width(40).height(40)
      .backgroundColor($r('sys.color.button_background_color_transparent'))
      .onClick(() => {
        _PixState.UIContext.showDatePickerDialog({
          start: new Date(2000, 0, 1),
          end: new Date(2100, 11, 31),
          selected: this.selectedDate,
          showTime: false,
          selectedTextStyle: { color: PixState.currentThemeColor, font: { size: '20fp', weight: FontWeight.Medium } },
          acceptButtonStyle: { fontColor: PixState.currentThemeColor },
          cancelButtonStyle: { fontColor: PixState.currentThemeColor },
          onDateAccept: (value: Date) => {
            this.selectedDate = new Date(value);
            rankVM.changeDate(this.selectedDate)
          },
          onCancel: () => {
            // 重置时间数据为默认
            if (rankVM.currentDate) {
              rankVM.currentDate = ''
              rankVM.fetchRanking()
            }
          },
          onWillAppear: () => {
            logger.info("DatePickerDialog:onWillAppear()");
          },
          onWillDisappear: () => {
            logger.info("DatePickerDialog:onWillDisappear()");
          }
        })
      })

      // 编辑/配置 Tab 按钮
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.square_and_pencil'))
          .fontColor([$r('sys.color.font_primary')])
          .fontSize(24)
      }
      .width(40).height(40)
      .backgroundColor($r('sys.color.button_background_color_transparent'))
      .onClick(() => this.showEditPanel = true)
    }
    .width('100%')
    .height(56)
    .padding({ left: 16, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  // 空状态引导
  @Builder EmptyState() {
    Column() {
      SymbolGlyph($r('sys.symbol.square_and_pencil'))
        .fontSize(60)
        .fontColor([$r('sys.color.ohos_id_color_fourth')])
      Text($r('app.string.no_custom_rank'))
        .fontSize(16)
        .fontColor($r('sys.color.ohos_id_color_text_secondary'))
        .margin({ top: 16 })
      Button($r('app.string.click_config'))
        .margin({ top: 24 })
        .onClick(() => this.showEditPanel = true)
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  // 排行榜列表
  @Builder RankList() {
    if (appSettings.app_mode === AppMode.NOVEL) {
      NovelListView({
        contentEndOffset: 52,
        novelList: rankVM.rankNovels,
        onItemClick: (novel: PixivNovel) => { rankVM.handleNovelClick(novel); },
        onReachEnd: () => { rankVM.loadMore(); }
      })
    } else {
      // 外层 List 负责滚动，瀑布流以内容高度嵌入并关闭自身裁剪，
      // 边缘卡片阴影画进留白不被截断（同主页结构）
      List() {
        ListItem() {
          Column() {
            WaterFlowView({
              illustList: rankVM.rankList,
              nestedScroll: this.nestedScrollOptions,
              clipContent: false,
              onCardClick: (illust) => { rankVM.handleIllustClick(illust); },
              onReachEnd: () => { rankVM.loadMore(); }
            })
          }
        }
      }
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .contentEndOffset(PixState.bottomRectHeight)
      .width('100%')
      .layoutWeight(1)
    }
  }

  // 骨架屏：小说模式为列表占位，插画模式为瀑布流占位
  @Builder RankSkeleton() {
    Scroll() {
      Column() {
        SkeletonPlaceholder({ blinkOpacity: this.skeletonOpacity })
      }
      .width('100%')
      .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
    }
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .layoutWeight(1)
    .width('100%')
  }

  // 编辑面板：勾选 + 拖拽排序
  @Builder EditPanelBuilder() {
    Column() {
      Text($r('app.string.custom_rank_items'))
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .margin({ bottom: 8 })
      Text($r('app.string.custom_rank_items_tips'))
        .fontSize(13)
        .fontColor($r('sys.color.ohos_id_color_text_secondary'))
        .margin({ bottom: 16 })

      Grid() {
        ForEach(rankVM.editingModes, (key: string, index?: number) => {
          GridItem() {
            Text(rankVM.rankLabel(key))
              .fontSize(14)
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .borderRadius(20)
              .backgroundColor(rankVM.editingSelected.has(key) ? PixState.currentThemeColor : $r('sys.color.button_background_color_transparent'))
              .fontColor(rankVM.editingSelected.has(key) ? Color.White : $r('sys.color.font_primary'))
              .border({ width: 1, color: rankVM.editingSelected.has(key) ? PixState.currentThemeColor : $r('sys.color.ohos_id_color_fourth') })
              .onClick(() => rankVM.toggleModeInEdit(key))
          }
        }, (key: string) => key)
      }
      .columnsTemplate('1fr 1fr 1fr')
      .rowsGap(10)
      .columnsGap(10)
      .width('100%')
      .editMode(true) // 开启编辑模式
      .supportAnimation(true) // 支持拖拽动画
      .onItemDragStart((event: ItemDragInfo, itemIndex: number) => { // 拖拽开始
        logger.debug(`[RankUI] onItemDragStart: index=${itemIndex}`);
        return this.DragItemBuilder(rankVM.editingModes[itemIndex]); // 返回拖拽跟手样式
      })
      .onItemDrop((event: ItemDragInfo, itemIndex: number, insertIndex: number, isSuccess: boolean) => { // 拖拽释放
        logger.debug(`[RankUI] onItemDrop: itemIndex=${itemIndex}, insertIndex=${insertIndex}, isSuccess=${isSuccess}`);
        if (!isSuccess || insertIndex < 0 || insertIndex >= rankVM.editingModes.length) {
          return;
        }
        rankVM.onDropTo(itemIndex, insertIndex);
      })
    }
    .padding(24)
    .width('100%')
    .height('100%')
  }

  // 拖拽时跟随手指的半透明幽灵组件
  @Builder DragItemBuilder(key: string) {
    Text(rankVM.rankLabel(key))
      .fontSize(14)
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .borderRadius(20)
      .backgroundColor(PixState.currentThemeColor)
      .fontColor(Color.White)
      .opacity(0.7)
      .border({ width: 1, color: PixState.currentThemeColor })
  }

}
