import { PixState, _PixState } from "../../entryability/AppState";
import { createLogger } from "../../common/utils/Logger";
import { DownloadsViewModel, downloaderVM } from "../../viewmodel/DownloadsViewModel";
import { SegmentButtonV2Items, SymbolGlyphModifier, TabSegmentButtonV2 } from "@kit.ArkUI";
import { request } from "@kit.BasicServicesKit";
import DownloadRecordInfo from "../../common/entity/DownloadRecordInfo";
import { DetailPageParams, NovelDetailParams } from "../../common/entity/DetailEntity";
import { toastUtil } from "../../common/utils/ToastUtils";
import { NaviContainer } from "../../components/NaviContainer";
import { PixivImageComponent } from "../../components/PixivImage";
import { appSettings, AppMode } from "../../common/entity/SettingsModel";
import { openFanboxImageViewer } from "../../common/utils/FanboxImageUtils";

const logger = createLogger('DownloadManager');

/** 下载列表分区：单条记录或同系列小说折叠组 */
class NovelSection {
  key: string = '';
  isSeries: boolean = false;
  seriesId: number = 0;
  seriesTitle: string = '';
  records: DownloadRecordInfo[] = [];
}


@Builder
export function DownloadManagerBuilder() {
  DownloadManager()
}


@ComponentV2
struct DownloadManager {

  @Local showMenu: boolean = false
  @Local dVM: DownloadsViewModel = downloaderVM
  /** 已展开的系列 ID 集合（默认全部折叠） */
  @Local expandedSeries: Set<number> = new Set()
  private pageStack: NavPathStack = new NavPathStack()
  private panOptionL: PanGestureOptions = new PanGestureOptions({ direction: PanDirection.Left })
  private panOptionR: PanGestureOptions = new PanGestureOptions({ direction: PanDirection.Right })

  private downloadTabItems: SegmentButtonV2Items = new SegmentButtonV2Items([
    { text: $r('app.string.tasks') },
    { text: $r('app.string.downloading') },
    { text: $r('app.string.completed') },
    { text: $r('app.string.fail') }
  ]);

  aboutToAppear(): void {
    const context = _PixState.Context;
    // 初始化下载目录
    this.dVM.initDownLoad(context);
    // 刷新列表数据
    this.dVM.fetchSysTask();
  }

  build() {
    NaviContainer({
      title: $r('app.string.download_manage'),
      showMenu: this.showMenu,
      buttons: this.buttons(),
      content: () => {
        this.Content()
      },
      menusBuilder: () => {
        this.menusBuilder()
      },
      onReady: (ctx) => {
        this.pageStack = ctx.pathStack
      },
      onBackPressed: () => {
        if (this.dVM.isEditMode) {
          toastUtil.animateTo({ duration: 350 }, () => {
            this.dVM.toggleEditMode()
          })
          return true
        } else {
          return false
        }
      }
    })
  }

  @Builder
  Content() {
    // 筛选栏
    Row() {
      TabSegmentButtonV2({
        items: this.downloadTabItems,
        selectedIndex: this.dVM.currentPage!!,
        onItemClicked: (tab) => {
          toastUtil.animateTo({ duration: 300, curve: Curve.EaseInOut }, () => {
            this.dVM.currentPage = tab;
          })
        }
      })
    }
    .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
    .width('100%')
    // 列表区域
    List({ space: 8 }) {
      ForEach(this.buildSections(), (section: NovelSection) => {
        if (section.isSeries) {
          // 同系列小说折叠组
          ListItem() {
            this.SeriesCardBuilder(section)
          }
          .transition({
            type: TransitionType.Insert,
            opacity: 0,
          })
          .transition({
            type: TransitionType.Delete,
            opacity: 0,
            scale: { x: 0.95, y: 0.95 }
          })
        } else {
          ListItem() {
            this.SingleCardBuilder(section.records[0])
          }
          .onClick(() => {
            const item = section.records[0];
            if (!this.dVM.isEditMode) {
              if (this.dVM.isNovelRecord(item)) {
                // 打开小说详情（可离线阅读）
                this.openNovel(item.illust_id);
              } else if (this.dVM.isNovelCoverRecord(item)) {
                // 小说封面记录：illust_id 存的是 novel_id，跳小说详情而非插画详情
                this.openNovel(item.illust_id);
              } else if (this.dVM.isFanboxFileRecord(item)) {
                // FANBOX 附件记录：跳转来源投稿详情（无来源 ID 不动作）
                this.openFanboxPost(item);
              } else if (this.dVM.isFanboxRecord(item)) {
                // FANBOX 图片记录：重新打开大图查看器
                openFanboxImageViewer([item.url], 0, item.title, item.artistName);
              } else {
                // 打开插画详情
                this.openIllust(item.illust_id);
              }
            } else {
              this.dVM.toggleSelect(item.task_id);
            }
          })
          .swipeAction(this.dVM.isEditMode ? undefined : {
            end: { builder: () => { this.DeleteSwipeButton(section.records[0]) } }
          })
          // 组件出现时的动画 (透明度从 0 到 1)
          .transition({
            type: TransitionType.Insert,
            opacity: 0,
          })
          // 组件消失时的动画 (透明度从 1 到 0，同时轻微缩小)
          .transition({
            type: TransitionType.Delete,
            opacity: 0,
            scale: { x: 0.95, y: 0.95 }
          })
        }
      }, (section: NovelSection) => section.key)
    }
    .width('100%')
    .layoutWeight(1)
    .padding({ top: 8 })
    // 列表比顶部筛选栏向内多收一点（与历史记录页观感一致）
    .margin({ left: PixState.PageMarginValue + 4, right: PixState.PageMarginValue + 4 })
    .contentEndOffset(PixState.bottomRectHeight + (PixState.widthBp == 2 ? 56 : 0) || 16)
    // 左滑手势
    .gesture(
      PanGesture(this.panOptionL)
        .onActionStart((event: GestureEvent) => {
          if (event) {
            const targetPage = this.dVM.currentPage == 3 ? 0 : this.dVM.currentPage + 1;
            toastUtil.animateTo({ duration: 300, curve: Curve.EaseInOut }, () => {
              this.dVM.currentPage = targetPage;
            })
          }
        }),
    )
    // 右滑滑手势
    .gesture(
      PanGesture(this.panOptionR)
        .onActionStart((event: GestureEvent) => {
          if (event) {
            const targetPage = this.dVM.currentPage == 0 ? 3 : this.dVM.currentPage - 1;
            toastUtil.animateTo({ duration: 300, curve: Curve.EaseInOut }, () => {
              this.dVM.currentPage = targetPage;
            })
          }
        }),
    )
    if (this.dVM.isEditMode) {
      Row() {
        Button("全选")
          .fontSize(16)
          .backgroundColor(Color.Transparent)
          .fontColor($r('sys.color.ohos_id_color_primary'))
          .onClick(() => {
            // 如果当前已全选，则取消全选；否则全选
            if (this.dVM.getSelectedCount() === this.dVM.displayList.length) {
              this.dVM.deselectAll();
            } else {
              this.dVM.selectAllVisible();
            }
          })

        Text(`已选择 ${this.dVM.getSelectedCount()} 项`)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)

        Button("删除")
          .fontSize(16)
          .backgroundColor(Color.Transparent)
          .fontColor(Color.Red)
          .onClick(() => {
            this.dVM.editDelete()
          })
      }
      .width('100%')
      .height(56)
      .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
      .backgroundColor($r('sys.color.background_primary'))
      .shadow({ radius: 10, color: '#00000010', offsetY: -2 })
    }
  }

  /** 列表分区：同系列小说折叠成组，其余按单条展示（顺序保持原列表顺序） */
  private buildSections(): NovelSection[] {
    const sections: NovelSection[] = [];
    const seriesMap: Map<number, NovelSection> = new Map();
    const list = this.dVM.displayList;
    for (let i = 0; i < list.length; i++) {
      const record = list[i];
      if (this.dVM.isNovelRecord(record) && record.series_id > 0) {
        let section = seriesMap.get(record.series_id);
        if (!section) {
          section = new NovelSection();
          section.isSeries = true;
          section.seriesId = record.series_id;
          section.seriesTitle = record.series_title;
          section.key = `g${record.series_id}`;
          sections.push(section);
          seriesMap.set(record.series_id, section);
        }
        section.records.push(record);
      } else {
        const single = new NovelSection();
        single.key = `n${record.task_id}`;
        single.records = [record];
        sections.push(single);
      }
    }
    return sections;
  }

  private isSeriesExpanded(section: NovelSection): boolean {
    return this.expandedSeries.has(section.seriesId);
  }

  private toggleSeriesExpanded(section: NovelSection): void {
    toastUtil.animateTo({ duration: 250, curve: Curve.EaseInOut }, () => {
      if (this.expandedSeries.has(section.seriesId)) {
        this.expandedSeries.delete(section.seriesId);
      } else {
        this.expandedSeries.add(section.seriesId);
      }
    });
  }

  private isSeriesAllSelected(section: NovelSection): boolean {
    return section.records.every((r: DownloadRecordInfo): boolean => this.dVM.isSelected(r.task_id));
  }

  /** 编辑模式点头像区复选框：整组全选/取消 */
  private toggleSeriesSelect(section: NovelSection): void {
    const selectAll = !this.isSeriesAllSelected(section);
    section.records.forEach((r: DownloadRecordInfo) => {
      if (this.dVM.isSelected(r.task_id) !== selectAll) {
        this.dVM.toggleSelect(r.task_id);
      }
    });
  }

  // 单条记录卡片（小说/插画原样式）
  @Builder
  SingleCardBuilder(item: DownloadRecordInfo) {
    Row() {
      if (this.dVM.isEditMode) {
        Checkbox()
          .select(this.dVM.isSelected(item.task_id))
          .shape(CheckBoxShape.CIRCLE)
          .margin({ right: 12 })
      }
      if (this.dVM.isNovelRecord(item)) {
        // 小说记录：仿历史记录小说列表的卡片风格
        this.NovelCardBuilder(item)
      } else {
        Column({ space: 5 }) {
          Row() {
            // 左侧：作品信息
            this.TitleBuilder(item)
            // 右侧：状态与操作
            if (!this.dVM.isEditMode) {
              this.StatusActions(item)
            }
          }
          .width('100%')
          if (item.status == request.agent.State.RUNNING) {
            Progress({ value: item.progress, type: ProgressType.Linear })
          }
        }
      }
    }
    // 横向 16 与图片行/系列行对齐（右侧图标同一边距线）
    .padding(this.dVM.isNovelRecord(item)
      ? { left: 16, right: 16, top: 12, bottom: 12 }
      : { left: 16, right: 16, top: appSettings.show_thumbnail ? 4 : 16, bottom: appSettings.show_thumbnail ? 4 : 16 })
    // 编辑模式下小说卡片整卡片着色反馈（与历史记录列表一致）
    .foregroundColor(this.dVM.isNovelRecord(item) && this.dVM.isEditMode
      ? this.dVM.isSelected(item.task_id) ? '#33007DFF' : '#22000000'
      : undefined)
  }

  // 同系列小说折叠卡片：头部（封面+系列名+话数+箭头）+ 展开的章节列表
  @Builder
  SeriesCardBuilder(section: NovelSection) {
    Column() {
      // 折叠头
      Row({ space: 12 }) {
        // 编辑模式整组复选框（与单条卡片一致放左侧）
        if (this.dVM.isEditMode) {
          Checkbox()
            .select(this.isSeriesAllSelected(section))
            .shape(CheckBoxShape.CIRCLE)
        }
        // 缩略图受「显示图片」开关控制
        if (appSettings.show_thumbnail && section.records[0].thumbnail) {
          PixivImageComponent({
            imageUrl: section.records[0].thumbnail,
            imageObjectFit: ImageFit.Cover,
            needClick: false,
            imageBorder: { radius: 8 }
          }).width(56).height(76)
        }
        Column({ space: 2 }) {
          this.TypeBadge('系列', '#7B61FF', 2)
          Text(section.seriesTitle || $r('app.string.unknown_works'))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.ohos_id_color_text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(`共 ${section.records.length} 话`)
            .fontSize(12)
            .fontColor($r('sys.color.ohos_id_color_text_secondary'))
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        if (!this.dVM.isEditMode) {
          // 整系列合并导出（具体逻辑在 VM 的 exportNovelSeries 中实现）
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.share'))
              .fontSize(18)
              .fontColor([$r('sys.color.ohos_id_color_primary')])
          }
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            this.dVM.exportNovelSeries(section.seriesTitle, section.records)
          })
        }
        SymbolGlyph($r('sys.symbol.chevron_down'))
          .fontSize(18)
          .fontColor([$r('sys.color.ohos_id_color_text_tertiary')])
          .rotate({ angle: this.isSeriesExpanded(section) ? 180 : 0 })
          .animation({ duration: 250, curve: Curve.EaseInOut })
      }
      .width('100%')
      .onClick(() => {
        if (this.dVM.isEditMode) {
          this.toggleSeriesSelect(section)
        } else {
          this.toggleSeriesExpanded(section)
        }
      })

      // 展开的章节列表
      if (this.isSeriesExpanded(section)) {
        Column() {
          ForEach(section.records, (record: DownloadRecordInfo, idx: number) => {
            Column() {
              Row({ space: 10 }) {
                if (this.dVM.isEditMode) {
                  Checkbox()
                    .select(this.dVM.isSelected(record.task_id))
                    .shape(CheckBoxShape.CIRCLE)
                }
                Text(record.title || $r('app.string.unknown_works'))
                  .fontSize(14)
                  .fontColor($r('sys.color.ohos_id_color_text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                if (!this.dVM.isEditMode) {
                  this.StatusActions(record)
                }
              }
              .width('100%')
              .padding({ top: 10, bottom: 10 })
              // 编辑模式行级着色反馈（与单条卡片/历史记录一致）
              .foregroundColor(this.dVM.isEditMode
                ? this.dVM.isSelected(record.task_id) ? '#33007DFF' : '#22000000'
                : undefined)
              .onClick(() => {
                if (this.dVM.isEditMode) {
                  this.dVM.toggleSelect(record.task_id);
                } else {
                  this.openNovel(record.illust_id);
                }
              })
              if (idx < section.records.length - 1) {
                Divider().color($r('sys.color.comp_divider'))
              }
            }
          }, (record: DownloadRecordInfo) => record.task_id)
        }
        .width('100%')
        .margin({ top: 4 })
        .transition({
          type: TransitionType.Insert,
          opacity: 0,
          translate: { y: -12 }
        })
        .transition({
          type: TransitionType.Delete,
          opacity: 0,
          translate: { y: -12 }
        })
      }
    }
    .width('100%')
    // 横向 16 与单条卡片对齐（右侧图标同一边距线）
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    // 编辑模式整卡着色反馈（与单条卡片/历史记录一致：整组全选高亮、未选整体压暗）
    .foregroundColor(this.dVM.isEditMode
      ? this.isSeriesAllSelected(section) ? '#33007DFF' : '#22000000'
      : undefined)
    .clip(true)
  }

  // 类型徽记：小胶囊标签（封面 / 单篇小说 / 系列小说）
  @Builder TypeBadge(label: ResourceStr, bgColor: ResourceColor, marginBottom: number = 0) {
    Text(label)
      .fontSize(10)
      .fontColor(Color.White)
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
      .borderRadius(6)
      .backgroundColor(bgColor)
      .margin({ bottom: marginBottom })
  }

  // 标题
  @Builder TitleBuilder(item: DownloadRecordInfo) {
    Row({ space: 12 }) {
      // 条件显示缩略图（尺寸对齐小说行封面；小说封面记录 Cover 填满，普通插画 Auto 防裁切）
      if (appSettings.show_thumbnail && item.thumbnail) {
        PixivImageComponent({
          imageUrl: item.thumbnail,
          imageObjectFit: this.dVM.isNovelCoverRecord(item) ? ImageFit.Cover : ImageFit.Auto,
          needClick: false,
          imageBorder: { radius: 8 },
          imageWidth: 56,
          imageHeight: 76
        })
      }
      // 原有标题信息
      Column() {
        // 小说封面记录：显示「封面」徽记（区别于普通插画下载）
        if (this.dVM.isNovelCoverRecord(item)) {
          this.TypeBadge($r('app.string.fanbox_badge_cover'), '#E8710A', 4)
        } else if (this.dVM.isFanboxFileRecord(item)) {
          // FANBOX 附件记录：显示「附件」徽记（区别于 FANBOX 图片下载）
          this.TypeBadge($r('app.string.fanbox_badge_attachment'), '#0A59F7', 4)
        } else if (this.dVM.isFanboxCoverRecord(item)) {
          // FANBOX 封面图记录：显示「封面」徽记（区别于 FANBOX 正文图下载）
          this.TypeBadge($r('app.string.fanbox_badge_cover'), '#EB2F96', 4)
        } else if (this.dVM.isFanboxProfileImageRecord(item)) {
          // FANBOX 创作者资料图记录：显示「资料」徽记（个人资料页展示图）
          this.TypeBadge($r('app.string.fanbox_badge_profile'), '#14C9C9', 4)
        } else if (appSettings.app_mode === AppMode.NOVEL && item.source_mode === 'novel') {
          // 小说模式下下载的插画：显示「插画」徽记（与小说记录区分）
          this.TypeBadge('插画', '#00A870', 4)
        }
        Text(item.title || $r('app.string.unknown_works'))
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text() {
          Span(item.artistName || $r('app.string.unknown_artist'))
          Span(' · ')
          Span(this.formatTime(item.create_time))
        }
        .fontSize(13)
        .fontColor($r('sys.color.ohos_id_color_text_secondary'))
        .margin({ top: 4 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .layoutWeight(1)
  }

  /** FANBOX 下载记录跳转来源投稿详情（fanbox_post_id 为空不动作） */
  private openFanboxPost(item: DownloadRecordInfo): void {
    const postId = item.fanbox_post_id ?? '';
    if (postId.length > 0) {
      PixState.pushPage('fanbox_post_detail', postId, true);
    }
  }

  /** FANBOX 下载记录跳转来源创作者详情（fanbox_creator_id 为空不动作） */
  private openFanboxCreator(item: DownloadRecordInfo): void {
    const creatorId = item.fanbox_creator_id ?? '';
    if (creatorId.length > 0) {
      PixState.pushPage('fanbox_creator', creatorId, true);
    }
  }

  // 下载状态与操作（列表项右侧）
  @Builder StatusActions(item: DownloadRecordInfo) {
    Row({ space: 8 }) {
      // FANBOX 记录：跳转来源投稿详情（无来源 ID 的旧数据不显示）
      if (this.dVM.isFanboxRecord(item) && item.fanbox_post_id) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.doc_text'))
            .fontSize(18)
            .fontColor([$r('sys.color.ohos_id_color_primary')])
        }
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          this.openFanboxPost(item);
        })
      }
      // FANBOX 记录：跳转来源创作者详情
      if (this.dVM.isFanboxRecord(item) && item.fanbox_creator_id) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.person_crop_circle_fill'))
            .fontSize(18)
            .fontColor([$r('sys.color.ohos_id_color_primary')])
        }
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          this.openFanboxCreator(item);
        })
      }
      if (item.status === request.agent.State.COMPLETED) {
        // 保存标志（仅当沙箱有文件且尚未保存过时显示；小说为导出 TXT）
        if (!item.savedToGallery && this.dVM.isFileInSandbox(item.filePath)) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(this.dVM.isNovelRecord(item)
              ? $r('sys.symbol.share') : $r('sys.symbol.save'))
              .fontSize(18)
              .fontColor([$r('sys.color.ohos_id_color_primary')])
          }
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            // 点击触发手动保存（小说记录在 VM 内转导出 TXT）
            this.dVM.manualSaveToGallery(item);
          })
        }
        // 完成标志
        SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
          .fontSize(20)
          .fontColor([$r('sys.color.ohos_id_color_palette4')])
      } else if (item.status === request.agent.State.RUNNING || item.status === request.agent.State.RETRYING) {
        // 下载中：显示进度和暂停
        Text(item.progress.toString() || '0%')
          .fontSize(14)
          .fontColor($r('sys.color.ohos_id_color_emphasize'))

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.pause_fill'))
            .fontSize(18)
            .fontColor([$r('sys.color.ohos_id_color_primary')])
        }
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          this.dVM.pauseTask(item.task_id);
        })
      } else if (item.status === request.agent.State.PAUSED) {
        // 暂停：继续
        Button($r('app.string.continue'))
          .fontSize(14)
          .height(32)
          .onClick(() => {
            this.dVM.resumeTask(item.task_id);
          })
      } else if (item.status === request.agent.State.FAILED || item.status === request.agent.State.STOPPED) {
        // 失败/停止：重试
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise'))
            .fontSize(18)
            .fontColor([$r('sys.color.ohos_id_color_primary')])
        }
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          this.dVM.restartTask(item.task_id);
        })
        // 删除
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.trash_fill'))
            .fontSize(18)
            .fontColor([Color.Red])
        }
        .backgroundColor(Color.Transparent)
        .onClick(() => this.dVM.deleteOneTask(item))
      } else {
        // 等待中
        Text($r('app.string.in_line'))
          .fontSize(14)
          .fontColor($r('sys.color.ohos_id_color_text_secondary'))
      }
    }
  }

  // 小说记录卡片：仿历史记录小说列表风格（封面 + 标题 + 作者·时间 + 下载状态）
  @Builder NovelCardBuilder(item: DownloadRecordInfo) {
    Column() {
      Row({ space: 12 }) {
        // 左侧封面（小说封面一般竖版 2:3 比例），受「显示图片」开关控制
        if (appSettings.show_thumbnail && item.thumbnail) {
          PixivImageComponent({
            imageUrl: item.thumbnail,
            imageObjectFit: ImageFit.Cover,
            needClick: false,
            imageBorder: { radius: 8 }
          }).width(56).height(76)
        }
        // 右侧信息
        Column({ space: 4 }) {
          this.TypeBadge('单篇', '#0A59F7', 2)
          Text(item.title || $r('app.string.unknown_works'))
            .fontSize(15)
            .fontColor($r('sys.color.ohos_id_color_text_primary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text() {
            Span(item.artistName || $r('app.string.unknown_artist'))
            Span(' · ')
            Span(this.formatTime(item.create_time))
          }
          .fontSize(12)
          .fontColor($r('sys.color.ohos_id_color_text_secondary'))
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        // 右侧：状态与操作
        if (!this.dVM.isEditMode) {
          this.StatusActions(item)
        }
      }.width('100%')
      if (item.status == request.agent.State.RUNNING) {
        Progress({ value: item.progress, type: ProgressType.Linear })
      }
    }
    .width('100%')
  }

  // 侧滑删除按钮
  @Builder
  DeleteSwipeButton(item: DownloadRecordInfo) {
    SymbolGlyph($r('sys.symbol.trash_fill'))
      .fontSize(20)
      .fontColor([Color.Red])
      .margin({ right: 12, left: 10 })
      .onClick(() => this.dVM.deleteOneTask(item))
  }

  @Builder
  menusBuilder() {
    Menu() {
      MenuItem({ content: $r('app.string.pause_all_tasks')})
        .onClick(() => {
          // 暂停所有下载任务
          this.dVM.pauseAllTask()
        })
      MenuItem({ content: $r('app.string.resume_all_tasks')})
        .onClick(() => {
          // 恢复所有下载任务
          this.dVM.resumeAllTask()
        })
      MenuItem({ content: $r('app.string.restart_all_failed_tasks')})
        .onClick(() => {
          // 重试所有失败任务
          this.dVM.restartAllTask()
        })
      MenuItem({ content: $r('app.string.clear_all_completed_tasks')})
        .onClick(() => {
          // 清空所有已完成任务
          this.dVM.clearAllCompletedTasks()
        })
    }
  }

  private buttons(): NavigationMenuItem[] {
    const btns: NavigationMenuItem[] = [
      {
        value: '',
        symbolIcon: new SymbolGlyphModifier(
          appSettings.show_thumbnail ? $r('sys.symbol.ohos_photo') : $r('sys.symbol.picture_slash')
        ),
        action: () => {
          this.dVM.toggleThumbnail();
        }
      },
      {
        value: '',
        symbolIcon: new SymbolGlyphModifier($r('sys.symbol.square_and_pencil')),
        action: () => {
          toastUtil.animateTo({ duration: 350 }, () => {
            this.dVM.toggleEditMode()
          })
        }
      }
    ];
    btns.push({
      value: '',
      symbolIcon: new SymbolGlyphModifier($r('sys.symbol.dot_grid_2x2')),
      action: () => {
        // 编辑模式下禁用右上角“更多”菜单，防止逻辑交叉
        if (!this.dVM.isEditMode) {
          this.showMenu = !this.showMenu
        } else {
          return
        }
      }
    });

    return btns;
  }

  // 打开插画详情
  private async openIllust(illustID: number | undefined) {
    if (!illustID) return;
    const params: DetailPageParams = {
      id: illustID,
      fromId: illustID.toString()
    }
    // 跳转详情页
    PixState.pushPage('illust_detail', params, true);
  }

  // 打开小说详情
  private openNovel(novelId: number | undefined) {
    if (!novelId) return;
    const params: NovelDetailParams = {
      id: novelId
    };
    PixState.pushPage('novel_detail', params, true);
  }

  // 格式化时间
  private formatTime(timestamp: number): string {
    if (!timestamp) return '';
    const date = new Date(timestamp);
    return `${date.getMonth() + 1}/${date.getDate()} ${date.getHours()}:${String(date.getMinutes()).padStart(2, '0')}:${String(date.getSeconds()).padStart(2, '0')}`;
  }

}
