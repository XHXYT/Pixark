import { LengthMetrics, display, window, CustomContentDialog } from '@kit.ArkUI';
import { ButtonOptions } from '@ohos.arkui.advanced.Dialog';
import { NovelDetailViewModel } from '../viewmodel/NovelDetailViewModel';
import { PixivImageComponent } from '../components/PixivImage';
import { PixivImageViewer } from '../components/ImageViewer';
import { PixState, _PixState } from '../entryability/AppState';
import { ContinuationPayload, ContinuationUtil } from '../common/utils/ContinuationUtil';
import { PixivIllust, PixivImage, PixivTag } from '../services/PixivTypes';
import { NaviContainer } from '../components/NaviContainer';
import { FrostedTopBar, frostedBarHeight } from '../components/FrostedTopBar';
import { CommentPanel } from './CommentPanel';
import { ColorUtils } from '../common/utils/ColorUtils';
import { createLogger } from '../common/utils/Logger';
import { NovelEmojiSpan, NovelParagraph, ReadingFlipMode, ReadingTheme, decodeDomPos, encodeDomPos, getThemeConfig } from '../common/entity/NovelModel';
import { NovelDetailParams, SeriesPageParams } from '../common/entity/DetailEntity';
import { UserDetailParams } from '../common/entity/UserDetailEntity';
import { toastUtil } from '../common/utils/ToastUtils';
import { BusinessError } from '@kit.BasicServicesKit';
import { UISettings, appSettings } from '../common/entity/SettingsModel';
import { BookmarkSheet, BookmarkResult } from '../components/BookmarkSheet';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import NovelBookmarkInfo from '../common/entity/NovelBookmarkInfo';
import { FqChapterLayout, FqReaderLayoutMetrics, FqReaderPageData } from '../reader/ReaderTypes';
import { FqMeasureFn, FqPaginationEngine, fqPageIndexForPosition } from '../reader/FqPagination';
import { FqPageCanvas } from '../reader/FqPageCanvas';
import { NovelEmojiText } from '../reader/NovelEmojiText';
import { searchVM } from '../viewmodel/SearchViewModel';
import { SearchingPageParams } from './SearchingPage';
import { FqReaderFlip } from '../reader/FqReaderFlip';
import { FqFlipTurnController } from '../reader/FqFlipTurn';
import { ReadingFooter } from '../reader/ReadingFooter';
import { FqVolumeKeyPaging } from '../reader/utils/FqVolumeKeyPaging';
import { imageCache } from '../services/direct/ImageCache';
import { downloaderVM } from '../viewmodel/DownloadsViewModel';
import { buildNovelPdfBytes } from '../services/PdfWriter';

const logger = createLogger('NovelDetailPage');

/** 插图预取任务（url + 解码宽度 px，与组件 decodeTargetPx 一致保证缓存键命中） */
class ImagePrefetchTask {
  url: string = '';
  px: number = 0;
}

@Builder
export function NovelDetailBuilder(name: string, param: Object) {
  NovelDetail()
}


@ComponentV2
struct NovelDetail {

  @Local vm: NovelDetailViewModel | null = null;
  @Local isReadingMode: boolean = false;
  @Local showReadingSheet: boolean = false;
  @Local readingSheetKind: 'settings' | 'bookmarks' = 'settings';
  @Local showCommentPanel: boolean = false;
  @Local showReadingBars: boolean = true;
  @Local showBookmarkSheet: boolean = false;
  @Local showCoverViewer: boolean = false;
  @Local captionExpanded: boolean = false;
  @Local captionTruncated: boolean = false;
  /** 点击标签搜索：待确认的标签 + 确认弹窗控制器 */
  @Local pendingSearchTag: PixivTag | null = null
  @Local tagSearchDialogController: CustomDialogController | undefined

  private pageStack: NavPathStack = new NavPathStack();
  private novelId: number = 0;

  // 原生阅读器滚动进度追踪
  private scroller: Scroller = new Scroller();
  // 懒加载列表首个可见段落下标（进度百分比/页眉章题/恢复定位都基于它，替代全量像素测量）；
  // @Local：页脚百分比绑定 computeReadPercent() 读它，非响应式字段滚动时不会触发刷新
  @Local firstVisibleParaIdx: number = 0;
  private lastSavedPercent: number = -1;
  // 应用接续：源端带来的阅读进度（进入阅读恢复时优先于本机已存进度；-1/空 = 无）
  private contInitialPercent: number = -1;
  private contInitialPos: string = '';
  // 滚动模式页眉标题（视口顶端所在章题，无章题回退小说标题）
  @Local scrollHeaderTitle: string = '';
  private lastHeaderRefreshMs: number = 0;
  // 眉区高快照（进阅读时捕获）：隐藏系统状态栏后 topRectHeight 会变小，
  // 分页 headerZoneVp 是捕获值，滚动留白若响应式跟随会偏矮，故同款捕获
  private scrollHeaderZoneVp: number = 0;

  // 分页阅读状态（翻页模式 ≠ scroll 时启用）
  @Local pagedLayout: FqChapterLayout | null = null;
  @Local pagedMetrics: FqReaderLayoutMetrics | null = null;
  @Local pageIndex: number = 0;
  private paginationEngine: FqPaginationEngine | null = null;
  private turnController: FqFlipTurnController = new FqFlipTurnController();
  private lastPagedKey: string = '';
  /** 插图预取队列（邻近页优先，翻页时重排） */
  private imagePrefetchQueue: ImagePrefetchTask[] = [];
  private imagePrefetchInflight: number = 0;
  private imagePrefetchDone: Set<string> = new Set<string>();

  build() {
    NaviContainer({
      title: this.isReadingMode ? undefined : $r('app.string.novel_detail'),
      hideTitleBar: true,
      onReady: (ctx: NavDestinationContext) => {
        this.pageStack = ctx.pathStack;
        let params: NovelDetailParams | null = null;
        if (ctx?.pathInfo?.param) {
          params = ctx.pathInfo.param as NovelDetailParams;
        }
        if (params && params.id) {
          this.novelId = params.id;
          // 应用接续：暂存源端带来的阅读进度（恢复阅读位置时优先使用）
          if (typeof params.contProgress === 'number' && params.contProgress >= 0) {
            this.contInitialPercent = params.contProgress;
          }
          if (typeof params.contPos === 'string' && params.contPos !== '') {
            this.contInitialPos = params.contPos;
          }
          // 应用接续：登记当前小说详情为可接续页面
          ContinuationUtil.updateCurrent(ContinuationUtil.buildNovelPayload(this.novelId, params.autoEnterReading === true));
          try {
            this.vm = new NovelDetailViewModel(this.novelId);
            if (params.autoEnterReading === true) {
              this.vm.fetchDetail().then(() => {
                this.enterReadingMode();
              });
            } else {
              this.vm.fetchDetail();
              this.vm.fetchNovelContent();
            }
          } catch (e) {
            logger.error('[onReady] Init Error:', e);
          }
        }
      },
      onNaviShown: () => {
        // 应用接续：页面（重新）显示时刷新登记并声明可接续（如从下一篇返回）
        ContinuationUtil.enterContinuable(ContinuationUtil.buildNovelPayload(this.novelId, this.isReadingMode));
      },
      onNaviHidden: () => {
        // 应用接续：页面隐藏（被覆盖/返回）撤销可接续声明
        ContinuationUtil.leaveContinuable();
      },
      onBackPressed: () => {
        // 封面大图查看器打开时，返回先关闭查看器而不是退出详情页
        if (this.showCoverViewer) {
          this.showCoverViewer = false;
          return true;
        }
        if (this.isReadingMode) {
          this.saveCurrentProgress();
          this.isReadingMode = false;
          FqVolumeKeyPaging.disable();
          return true;
        }
        return false;
      },
      content: () => {
        this.Content()
      }
    })
  }

  // 收藏弹层
  @Builder
  BookmarkSheetBuilder() {
    BookmarkSheet({
      workTitle: this.vm?.novelInfo?.title ?? '',
      tagCandidates: this.vm?.tagCandidates ?? [],
      defaultPrivate: appSettings.private_collecting,
      mode: 'novel',
      onConfirm: (result: BookmarkResult) => {
        this.showBookmarkSheet = false;
        this.vm?.bookmark(result.restrict, result.tags);
      },
      onCancel: () => {
        this.showBookmarkSheet = false;
      }
    })
  }

  @Builder
  Content() {
    Stack() {
      if (!this.vm || this.vm!.isLoading) {
        this.LoadingView()
      } else if (this.isReadingMode) {
        this.ReadingMode()
      } else {
        this.DetailMode()
      }
    }
    .width('100%').height('100%')
    .bindSheet(this.showCommentPanel!!, this.CommentPanelBuilder(), {
      height: '70%',
      dragBar: true
    })
  }

  @Builder
  LoadingView(tips?: ResourceStr) {
    Column() {
      LoadingProgress()
        .width(48).height(48)
        .color($r('sys.color.ohos_id_color_primary'))
      if (tips) {
        Text(tips)
          .fontSize(14)
          .margin({ top: 12 })
          .fontColor($r('sys.color.font_tertiary'))
      }
    }.width('100%').height('100%')
    .justifyContent(FlexAlign.Center)
  }

  // 详情界面
  @Builder
  DetailMode() {
    Stack({ alignContent: 8 - PixState.buttonPosition }) {
      List({ space: 0 }) {
        ListItem() {
          this.HeroCoverSection()
        }
        ListItem() {
          Column({ space: 20 }) {
            this.StatsRow()
            this.TagsSection()
            this.CaptionSection()
            if (this.vm?.novelInfo?.series?.id) {
              this.SeriesSection()
            }
            this.CommentEntry()
            Divider()
              .color($r('sys.color.ohos_id_color_list_separator'))
              .margin({ left: 16, right: 16, top: 4, bottom: 4 })
            this.TextPreviewSection()
          }
          .padding({ left: 16, right: 16, top: 20, bottom: 120 })
        }
      }
      .width('100%').height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      // 磨砂顶栏：绝对定位在顶部，封面模糊背景蔓延到栏后，内容从栏下滚过
      FrostedTopBar({
        title: this.vm?.novelInfo?.title || '',
        trailingIcon: $r('sys.symbol.circle_and_arrow_down'),
        onTrailingClick: () => {
          this.downloadNovel();
        },
        onBack: () => {
          this.pageStack.pop()
        }
      })
        .width('100%')
        .position({ x: 0, y: 0 })
      // 底部收藏
      this.BottomActionBar()

      // 封面全屏大图查看器（复用插画查看器：单击关闭、可下载封面）
      if (this.showCoverViewer) {
        PixivImageViewer({
          imageUrls: this.coverViewerImages(),
          startIndex: 0,
          onClose: () => {
            this.showCoverViewer = false;
          },
          onDownload: (_index: number) => {
            this.downloadCover();
          },
          onShare: (_url: string, _index: number) => {
          }
        })
          .width('100%')
          .height('100%')
          .backgroundColor('#000000')
          .transition(TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseOut }))
      }
    }
    .width('100%').height('100%')
    .bindSheet(this.showBookmarkSheet!!, this.BookmarkSheetBuilder(), {
      height: '60%',
      dragBar: true,
      onDisappear: () => {
        this.showBookmarkSheet = false;
      }
    })
  }

  /** 封面区高度：随窗口高度自适应（约 48% 窗口高，限制在 300~560），不再写死 */
  private heroHeight(): number {
    const wh = PixState.windowHeight;
    if (wh <= 0) {
      return 360;
    }
    return Math.min(Math.max(wh * 0.48, 300), 560);
  }

  /** 前景封面原始宽高比，图片加载完成后回填；0 表示未知（按竖版封面 0.7 估计） */
  @Local coverAspect: number = 0

  /** hero 大标题展开状态：默认 2 行截断，点击显示全部，再点收起 */
  @Local titleExpanded: boolean = false

  /** 大标题展开后比收起态多出的实际渲染高度（最终值，立即生效，驱动渐变标题层先行撑开） */
  @Local titleExtra: number = 0

  /** 大标题展开增量的动画值：hero 高度用它平滑过渡，与 titleExtra 的差值被 hero clip 裁掉 */
  @Local titleAnimExtra: number = 0

  /** 收起态（≤2 行）标题实际渲染高度，由 onAreaChange 回填 */
  @Local titleCollapsedHeight: number = 0

  /** 标题展开/收起动画进行中：此期间不更新收起态基准高度，避免中间值污染 */
  @Local titleAnimating: boolean = false

  /** 前景封面卡片宽度：按图片实际比例适配可用区域（上方留 16、下方避让标题 116、左右各 16） */
  private coverCardWidth(): number {
    const aspect = this.coverAspect > 0 ? this.coverAspect : 0.7
    const regionH = this.heroHeight() - 132
    const regionW = PixState.windowWidth - 32
    return Math.min(regionW, regionH * aspect)
  }

  /** 前景封面卡片高度（与宽度同比例，保证不裁切） */
  private coverCardHeight(): number {
    const aspect = this.coverAspect > 0 ? this.coverAspect : 0.7
    return this.coverCardWidth() / aspect
  }

  @Builder
  HeroCoverSection() {
    Stack() {
      // 背景层：封面同图模糊铺满，营造沉浸氛围
      // 高度跟随 hero（含标题展开撑开的高度），Cover 自动重新裁切填满，不留空白
      PixivImageComponent({
        imageUrl: this.vm?.novelInfo?.image_urls?.medium || '',
        imageObjectFit: ImageFit.Cover,
        imageBorder: { radius: 0 }
      })
        .width('100%').height('100%')
        .blur(40)
      // 压暗层：让前景封面与文字更突出
      Column()
        .width('100%').height('100%')
        .backgroundColor('#59000000')
      // 前景：封面卡片，按实际比例适配不裁切、不贴顶，圆角 + 阴影增加立体感
      Column() {
        PixivImageComponent({
          imageUrl: this.vm?.novelInfo?.image_urls?.medium || '',
          imageObjectFit: ImageFit.Cover,
          imageBorder: { radius: 12 },
          // 组件默认 HitTestMode.None（不响应触摸），必须开启 needClick 才能收到点击
          needClick: true,
          onImageClick: (_url: string) => {
            // 点击封面打开全屏大图查看器（可缩放、可下载封面）
            if (this.vm?.novelInfo?.image_urls) {
              this.showCoverViewer = true;
            }
          },
          onLoadListener: (w?: number, h?: number) => {
            if (w !== undefined && h !== undefined && w > 0 && h > 0) {
              this.coverAspect = w / h
            }
          }
        })
          .width(this.coverCardWidth())
          .height(this.coverCardHeight())
          .borderRadius(12)
          .shadow({ radius: 24, color: '#66000000', offsetX: 0, offsetY: 8 })
      }
      .width('100%')
      // 封面卡片所在层高度固定为收起态 hero 高度：标题展开撑高 hero 时卡片位置不动
      .height(this.heroHeight() + frostedBarHeight())
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      // 封面卡片保持原有位置：顶部内边距补偿顶栏高度（模糊背景蔓延到栏后，卡片不跟上去）
      .padding({ top: frostedBarHeight() + 16, bottom: 116 })
      // 标题/作者 + 底部渐变保证可读性
      Column() {
        Blank()
        Column({ space: 8 }) {
          Text(this.vm?.novelInfo?.title || '')
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
            .textShadow({ radius: 4, color: '#99000000' })
            .maxLines(this.titleExpanded ? 1000000 : 2)
            .width('100%')
            .onClick(() => {
              this.titleExpanded = !this.titleExpanded
              if (!this.titleExpanded) {
                // 收起：文字瞬间排好（不参与动画），渐变层直接回到收起高度，
                // hero 高度带 250ms 过渡平滑缩短
                this.titleExtra = 0
                this.getUIContext().animateTo({
                  duration: 250,
                  curve: Curve.EaseOut,
                  onFinish: () => {
                    this.titleAnimating = false
                  }
                }, () => {
                  this.titleAnimating = true
                  this.titleAnimExtra = 0
                })
              }
              // 展开：只切换 maxLines，文字瞬间排版完成；动画由 onAreaChange 拿到实际高度后启动
            })
            // 按标题实际渲染高度计算展开增量，保证 hero 撑开的高度与文字多出的高度一致
            .onAreaChange((oldArea: Area, newArea: Area) => {
              const h = Number(newArea.height ?? 0)
              if (!this.titleExpanded) {
                // 收起态：动画结束后才记录基准高度，收起过渡中的中间高度不作为基准
                if (!this.titleAnimating) {
                  this.titleCollapsedHeight = h
                  this.titleExtra = 0
                }
              } else {
                // 展开态：渐变标题层立即撑到最终高度（titleExtra），
                // hero 高度动画过渡过去（titleAnimExtra），差值被 hero 的 clip 裁掉，
                // 呈现"向下揭示"效果——文字不重排、只是逐步露出来
                const extra = h > this.titleCollapsedHeight ? h - this.titleCollapsedHeight : 0
                this.titleExtra = extra
                this.getUIContext().animateTo({
                  duration: 250,
                  curve: Curve.EaseOut,
                  onFinish: () => {
                    this.titleAnimating = false
                  }
                }, () => {
                  this.titleAnimating = true
                  this.titleAnimExtra = extra
                })
              }
            })
          Row({ space: 8 }) {
            Row({ space: 8 }) {
              PixivImageComponent({
                imageUrl: this.vm?.novelInfo?.user?.profile_image_urls?.medium || '',
                imageObjectFit: ImageFit.Cover,
                imageBorder: { radius: 14 }
              }).width(28).height(28)
              Text(this.vm?.novelInfo?.user?.name || '')
                .fontSize(14)
                .fontColor('#CCFFFFFF')
                .textShadow({ radius: 2, color: '#99000000' })
            }
            .onClick(() => {
              const userId = this.vm?.novelInfo?.user?.id;
              if (userId) {
                const params: UserDetailParams = { id: userId, worksType: 'novel' };
                PixState.pushPage('user_detail', params, true);
              }
            })
            Blank()
            Text(this.vm!.estimatedReadTime)
              .fontSize(12)
              .fontColor('#99FFFFFF')
              .textShadow({ radius: 2, color: '#99000000' })
          }.width('100%')
        }.width('100%').padding({ left: 16, right: 16, bottom: 16 })
      }
      .width('100%')
      // 渐变标题层用最终值撑开（不参与动画）：展开瞬间文字已排好在最终位置，
      // 超出 hero 动画高度的部分被 hero 的 clip 裁掉
      .height(this.heroHeight() + frostedBarHeight() + this.titleExtra)
      .linearGradient({ direction: GradientDirection.Bottom, colors: [['#00000000', 0.4], ['#CC000000', 1.0]] })
      // 关键：渐变层盖满 hero 且 z 序在封面卡片之上，默认拦截触摸导致封面点击无效；
      // Transparent 让空白区域穿透到下层封面卡片，标题/作者的点击不受影响
      .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    // hero 顶到屏幕顶端（模糊背景蔓延到磨砂顶栏后）；高度用动画值 titleAnimExtra 平滑过渡，
    // 渐变标题层先行撑开的差值被 clip 裁掉，实现"向下揭示"展开效果
    .height(this.heroHeight() + frostedBarHeight() + this.titleAnimExtra)
    .clip(true)
    // 关键：子元素顶部对齐（Stack 默认居中会把固定高度的封面卡片层往下顶）
    .alignContent(Alignment.Top)
  }
  // 书籍状态
  @Builder
  StatsRow() {
    Column({ space: 8 }) {
      // 数据统计行：字数 / 收藏 / 浏览 / 评论
      Row({ space: 16 }) {
        // 字数
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.doc_text'))
            .fontSize(16)
            .fontColor([$r('sys.color.font_tertiary')]);
          Text(this.vm!.formatWordCount(this.vm?.novelInfo?.text_length || 0))
            .fontSize(13)
            .fontColor($r('sys.color.font_tertiary'))
        }
        // 收藏数
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.heart'))
            .fontSize(16)
            .fontColor([$r('sys.color.font_tertiary')]);
          Text(`${this.vm?.novelInfo?.total_bookmarks || 0}`)
            .fontSize(13)
            .fontColor($r('sys.color.font_tertiary'))
        }
        // 浏览量
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.eye'))
            .fontSize(16)
            .fontColor([$r('sys.color.font_tertiary')]);
          Text(`${this.vm?.novelInfo?.total_view || 0}`)
            .fontSize(13)
            .fontColor($r('sys.color.font_tertiary'))
        }
        // 评论区
        if ((this.vm?.novelInfo?.total_comments ?? 0) > 0) {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.ellipsis_message_1'))
              .fontSize(16)
              .fontColor([$r('sys.color.font_tertiary')]);
            Text(`${this.vm?.novelInfo?.total_comments}`)
              .fontSize(13)
              .fontColor($r('sys.color.font_tertiary'))
          }
        }
      }
      .width('100%')
      // 元信息行：发布时间居左，AI / R-18 标识居右
      Row({ space: 8 }) {
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.calendar'))
            .fontSize(16)
            .fontColor([$r('sys.color.font_tertiary')]);
          Text(this.vm!.formatDate(this.vm?.novelInfo?.create_date))
            .fontSize(13)
            .fontColor($r('sys.color.font_tertiary'))
        }
        Blank()
        // AI标识
        if (this.vm?.novelInfo?.novel_ai_type === 2) {
          Text($r('app.string.ai_assisted'))
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
            .padding({
              left: 6,
              right: 6,
              top: 2,
              bottom: 2
            })
            .borderRadius(4)
            .backgroundColor('#18007DFF')
        } else if (this.vm?.novelInfo?.novel_ai_type === 3) {
          Text($r('app.string.ai_generated'))
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
            .padding({
              left: 6,
              right: 6,
              top: 2,
              bottom: 2
            })
            .borderRadius(4)
            .backgroundColor('#18007DFF')
        }
        if (this.vm?.novelInfo?.x_restrict !== 0) {
          Text('R-18')
            .fontSize(12)
            .fontColor(Color.Red)
            .fontWeight(FontWeight.Bold)
            .padding({
              left: 6,
              right: 6,
              top: 2,
              bottom: 2
            })
            .borderRadius(4)
            .backgroundColor('#33FF0000')
        }
      }
      .width('100%')
    }
    .width('100%')
  }
  // 标签
  @Builder
  TagsSection() {
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
      ForEach(this.vm?.novelInfo?.tags || [], (tag: PixivTag) => {
        Row({ space: 4 }) {
          Text(`#${tag.name}`)
            .fontSize(13)
            .fontColor(PixState.currentThemeColor)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (appSettings.show_tag_translation && tag.translated_name && tag.translated_name !== tag.name) {
            Text(tag.translated_name)
              .fontSize(11)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .fontColor($r('sys.color.font_secondary'))
          }
        }
        .padding({
          left: 8,
          right: 8,
          top: 4,
          bottom: 4
        })
        .borderRadius(4)
        .backgroundColor(ColorUtils.getColorWithAlphaString(PixState.currentThemeColor, 15))
        .constraintSize({ maxWidth: '100%' })
        // 点击标签：确认后跳转搜索页搜索该标签
        .onClick(() => {
          this.confirmSearchTag(tag)
        })
      }, (tag: PixivTag) => `${tag.name}_${tag.translated_name ?? ''}`)
    }.width('100%')
  }

  /** 点击标签：先弹窗确认是否前往搜索页搜索该标签 */
  private confirmSearchTag(tag: PixivTag): void {
    this.pendingSearchTag = tag
    const buttons: ButtonOptions[] = [
      {
        value: $r('app.string.cancel'),
        buttonStyle: ButtonStyleMode.TEXTUAL,
        action: () => {
          this.tagSearchDialogController?.close()
        }
      },
      {
        value: $r('app.string.search'),
        buttonStyle: ButtonStyleMode.EMPHASIZED,
        action: () => {
          this.tagSearchDialogController?.close()
          this.searchTag(tag)
        }
      }
    ]
    this.tagSearchDialogController = new CustomDialogController({
      builder: CustomContentDialog({
        primaryTitle: $r('app.string.tips'),
        secondaryTitle: $r('app.string.confirm_search_tag'),
        contentBuilder: (): void => {
          this.TagSearchDialogContent()
        },
        buttons: buttons,
        contentAreaPadding: { top: 15, bottom: 15, left: 24, right: 24 },
        themeColorMode: UISettings.color_mode + 1
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      cornerRadius: 32
    })
    this.tagSearchDialogController.open()
  }

  /** 标签搜索确认弹窗内容 */
  @Builder
  TagSearchDialogContent() {
    Text(`#${this.pendingSearchTag?.name ?? ''}`)
      .fontSize(16)
      .fontColor($r('sys.color.font_primary'))
      .maxLines(2)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .width('100%')
      .textAlign(TextAlign.Center)
  }

  /** 前往搜索页搜索该标签（小说搜索 + 记录搜索历史） */
  private searchTag(tag: PixivTag): void {
    searchVM.keyword = tag.name
    searchVM.searchType = 'novel'
    searchVM.recordSearchKeyword(tag.name)
    searchVM.doSearch(true)
    const params: SearchingPageParams = { mainStack: true }
    PixState.pushPage('searching_page', params, true)
  }
  // 简介
  @Builder
  CaptionSection() {
    Column() {
      Text(this.stripHtml(this.vm?.novelInfo?.caption ?? '') || $r('app.string.no_caption'))
        .fontSize(14)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(this.captionExpanded ? 100000 : 5)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .onAreaChange((_oldArea: Area, newArea: Area) => {
          this.checkCaptionTruncate(Number(newArea.width));
        })
      if (this.captionTruncated) {
        Text(this.captionExpanded ? $r('app.string.caption_collapse') : $r('app.string.caption_expand'))
          .fontSize(13)
          .fontColor(PixState.currentThemeColor)
          .margin({ top: 6 })
          .onClick(() => {
            this.captionExpanded = !this.captionExpanded;
          })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** 清洗简介 HTML：br 转换行、去标签、还原实体 */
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

  /** 对比 5 行截断高度与完整高度，判断简介是否被截断（官方 FAQ 方案） */
  private checkCaptionTruncate(width: number): void {
    const caption = this.stripHtml(this.vm?.novelInfo?.caption ?? '');
    if (!caption || width <= 0) {
      this.captionTruncated = false;
      return;
    }
    const measure = this.getUIContext().getMeasureUtils();
    const clamped = measure.measureTextSize({
      textContent: caption,
      constraintWidth: width,
      fontSize: 14,
      overflow: TextOverflow.Ellipsis,
      maxLines: 5
    });
    const full = measure.measureTextSize({
      textContent: caption + ' ',
      constraintWidth: width,
      fontSize: 14,
      overflow: TextOverflow.Ellipsis,
      maxLines: 1000000
    });
    this.captionTruncated = Number(full.height ?? 0) > Number(clamped.height ?? 0);
  }
  // 作品系列
  @Builder
  SeriesSection() {
    Row() {
      Column({ space: 4 }) {
        Text($r('app.string.series_works')).fontSize(12)
          .fontColor($r('sys.color.font_tertiary'));
        Text(this.vm?.novelInfo?.series?.title || '')
          .fontSize(15)
          .fontColor($r('sys.color.font_primary'))
          .fontWeight(FontWeight.Medium)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)

      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(18)
        .fontColor([$r('sys.color.font_tertiary')])
    }.padding(14)
    .width('100%')
    .borderRadius(12)
    .backgroundColor($r('sys.color.ohos_id_color_hover'))
    .onClick(() => {
      const series = this.vm?.novelInfo?.series;
      if (series && series.id) {
        const params: SeriesPageParams = {
          seriesId: series.id,
          title: series.title,
          currentNovelId: this.novelId
        };
        PixState.pushPage('novel_series', params, true);
      }
    })
  }
  // 评论入口
  @Builder
  CommentEntry() {
    Row() {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.ellipsis_message_1'))
          .fontColor([$r('sys.color.font_primary')])
          .fontSize(19);
        Text($r('app.string.check_out_comments')).fontSize(16)
      }
      Blank()
      if ((this.vm?.novelInfo?.total_comments ?? 0) > 0) {
        Text(`${this.vm?.novelInfo?.total_comments}`)
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
          .margin({ right: 4 })
      }
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontColor([$r('sys.color.font_tertiary')])
        .fontSize(19)
    }
    .width('100%')
    .padding(14)
    .borderRadius(12)
    .backgroundColor($r('sys.color.ohos_id_color_hover'))
    .onClick(() => {
      this.showCommentPanel = true
    })
  }
  // 正文预览
  @Builder
  TextPreviewSection() {
    Column({ space: 12 }) {
      Text() {
        if (this.vm?.novelPreviewText) {
          Span(this.vm!.novelPreviewText + '...')
        } else {
          Span($r('app.string.content_loading'))
          Span('...')
        }
      }
        .fontSize(15)
        .lineHeight(26)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(6)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      Button($r('app.string.start_reading'))
        .width('100%')
        .height(48)
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .backgroundColor(PixState.currentThemeColor)
        .borderRadius(24)
        .onClick(() => {
          this.enterReadingMode()
        })
    }.width('100%').padding({ top: 8 })
  }
  // 收藏
  @Builder
  BottomActionBar() {
    Column() {
      SymbolGlyph(this.vm!.isBookmarked ? $r('sys.symbol.heart_fill') : $r('sys.symbol.heart'))
        .fontSize(24)
        .fontColor([this.vm!.isBookmarked ? PixState.currentThemeColor : $r('sys.color.font_tertiary')])
    }
    .width(48)
    .height(48)
    .justifyContent(FlexAlign.Center)
    .borderRadius(24)
    .offset({ x: PixState.buttonPosition === 0 ? -PixState.PageMarginValue : PixState.PageMarginValue, y: -20 })
    .backgroundColor($r('sys.color.ohos_id_color_hover'))
    .onClick(() => {
      if (!this.vm) return;
      // 已收藏：直接取消；未收藏：弹层选择公/私与收藏标签
      if (this.vm.isBookmarked) {
        this.vm.unbookmark();
      } else {
        this.showBookmarkSheet = true;
      }
    })
  }

  /** 封面大图查看器数据：单元素图片列表（小说封面无 original，最高large） */
  private coverViewerImages(): PixivImage[] {
    const urls = this.vm?.novelInfo?.image_urls;
    if (!urls) {
      return [];
    }
    const cover: PixivImage = {
      large: urls.large || urls.medium,
      medium: urls.medium || urls.large,
      square_medium: urls.square_medium || urls.medium,
      original: urls.large
    };
    return [cover];
  }

  /** 下载小说封面图（复用插画下载链路：以小说信息构造精简作品对象） */
  private downloadCover(): void {
    const novel = this.vm?.novelInfo;
    if (!novel || !novel.image_urls) {
      return;
    }
    const coverInfo: PixivIllust = {
      id: novel.id,
      title: novel.title,
      type: 'illust',
      caption: novel.caption ?? '',
      user: novel.user,
      image_urls: novel.image_urls,
      tags: novel.tags,
      tools: [],
      create_date: novel.create_date,
      width: 0,
      height: 0,
      total_view: novel.total_view,
      total_bookmarks: novel.total_bookmarks,
      is_bookmarked: novel.is_bookmarked,
      page_count: 1
    };
    // work_type='novel_cover'：记录里 illust_id 存 novel_id，下载管理点击时跳小说详情而非插画详情
    downloaderVM.addTask(_PixState.Context, coverInfo, novel.image_urls.large || novel.image_urls.medium, 'novel_cover');
  }

  // 阅读界面
  @Builder
  ReadingMode() {
    Stack() {
      if (this.vm!.isTextLoading) {
        this.LoadingView($r('app.string.content_loading'))
      } else if (this.vm!.flipMode !== 'scroll') {
        this.PagedReader()
      } else if (this.vm!.novelText) {
        this.NativeReader()
      } else {
        Column() {
          SymbolGlyph($r('sys.symbol.exclamationmark_triangle'))
            .fontSize(48)
            .fontColor([$r('sys.color.font_tertiary')]);
          Text($r('app.string.content_loading_failed'))
            .fontSize(16)
            .margin({ top: 12 })
            .fontColor($r('sys.color.font_secondary'));
          Button($r('app.string.retry'))
            .margin({ top: 16 })
            .onClick(() => {
              if (this.vm) {
                this.vm.hasTextLoaded = false;
                this.vm.isTextLoading = true;
                this.vm.fetchNovelContent();
              }
            })
        }.width('100%').height('100%')
        .justifyContent(FlexAlign.Center)
      }

      // 滚动模式页眉（工具栏隐藏时悬浮展示：视口顶端所在章题/小说标题）
      if (this.vm!.readingMode === 'native' && this.vm!.flipMode === 'scroll'
        && !this.showReadingBars && this.vm!.hasTextLoaded && !this.vm!.isTextLoading) {
        // 容器几何与分页眉页槽位完全一致（headerZoneVp = max(topRectHeight, 32) + 20），
        // Row 底对齐 + 底边距 4，两种模式视觉统一
        Column() {
          Row() {
            Text(this.scrollHeaderTitle)
              .fontSize(12)
              .fontColor(getThemeConfig(UISettings.reading_color_mode).subtext)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
          .height('100%')
          .padding({ left: 16, right: 16, bottom: 4 })
          .alignItems(VerticalAlign.Bottom)
        }
        .width('100%')
        .height(this.scrollHeaderZoneVp)
        .position({ x: 0, y: 0 })
      }

      // 滚动模式底部信息栏（工具栏隐藏时悬浮展示：时钟 + 百分比 + 电量）
      if (this.vm!.readingMode === 'native' && this.vm!.flipMode === 'scroll'
        && !this.showReadingBars && this.vm!.hasTextLoaded && !this.vm!.isTextLoading) {
        // 容器几何与分页眉脚槽位完全一致（footerZoneVp = bottomRectHeight + 32），
        // ReadingFooter 填满容器垂直居中，两种模式视觉统一
        Column() {
          ReadingFooter({
            centerText: `${this.computeReadPercent()}%`,
            fontColor: getThemeConfig(UISettings.reading_color_mode).subtext,
          })
        }
        .width('100%')
        .height(PixState.bottomRectHeight + 32)
        .position({ x: 0, y: '100%' })
        .translate({ y: '-100%' })
      }

      if (this.showReadingBars) {
        this.ReadingTopBar()
        // 只要属于系列就显示翻页底栏，prev 不可读时按钮置灰
        if (this.vm?.isInSeries) {
          this.ReadingBottomBar()
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(getThemeConfig(UISettings.reading_color_mode).bg)
    .onClick(() => {
      if (!this.vm!.isTextLoading && this.vm!.novelText) {
        toastUtil.animateTo({ duration: 200 }, () => {
          this.showReadingBars = !this.showReadingBars;
          this.syncVolumeKeyPaging();
        });
        // 顶部留白随工具栏显隐变化，动画结束后重算滚动页眉章题
        setTimeout(() => {
          this.updateScrollHeaderTitle(true);
        }, 250);
      }
    })
    .bindSheet(this.showReadingSheet!!, this.ReadingSheetBuilder(), {
      height: this.readingSheetKind === 'settings' ? '62%' : '55%',
      dragBar: true,
      onDisappear: () => {
        this.showReadingSheet = false;
        this.syncVolumeKeyPaging();
      }
    })
  }
  // 阅读半模态内容（同一 Sheet 挂载点，按类型切换设置面板/书签列表）
  @Builder
  ReadingSheetBuilder() {
    if (this.readingSheetKind === 'settings') {
      this.ReadingSettingsPanel()
    } else {
      this.BookmarkListSheetBuilder()
    }
  }
  // 分页阅读器（横滑/覆盖/仿真翻页，FQHouse 引擎）
  @Builder
  PagedReader() {
    if (this.pagedLayout !== null && this.pagedLayout.pages.length > 0 && this.pagedMetrics !== null) {
      FqReaderFlip({
        flipMode: this.flipModeNumber(),
        snapshotPrefix: `pix_novel_${this.novelId}`,
        hasPrev: this.pageIndex > 0,
        hasNext: this.pageIndex < this.pagedLayout.pages.length - 1,
        headerZoneVp: this.pagedMetrics.headerZoneVp,
        footerZoneVp: this.pagedMetrics.footerZoneVp,
        pageBgColor: getThemeConfig(UISettings.reading_color_mode).bg,
        tapBlocked: this.showReadingBars,
        pageRenderer: (slot: number): void => {
          this.renderPageSlot(slot)
        },
        headerRenderer: (slot: number): void => {
          this.renderHeaderSlot(slot)
        },
        footerRenderer: (slot: number): void => {
          this.renderFooterSlot(slot)
        },
        ribbonRenderer: (_slot: number): void => {
        },
        onTurn: (isNext: boolean): void => {
          this.onPageTurned(isNext)
        },
        canTurn: (isNext: boolean): boolean => this.canPageTurn(isNext),
        onMenuTap: (): void => {
          if (!this.vm!.isTextLoading && this.vm!.novelText) {
            toastUtil.animateTo({ duration: 200 }, () => {
              this.showReadingBars = !this.showReadingBars;
              this.syncVolumeKeyPaging();
            });
          }
        },
        turnController: this.turnController,
      })
    } else {
      this.LoadingView($r('app.string.content_loading'))
    }
  }
  /** 阅读器强调色：设置了自定义主题色时优先，否则用阅读主题自带 accent */
  private readerAccent(): string {
    return UISettings.theme_color.length > 0 ? UISettings.theme_color
      : getThemeConfig(UISettings.reading_color_mode).accent;
  }

  // 分页槽位：正文画布
  @Builder
  renderPageSlot(slot: number) {
    FqPageCanvas({
      page: this.pageForSlot(slot),
      metrics: this.pagedMetrics!,
      fontColor: getThemeConfig(UISettings.reading_color_mode).text,
      pageBgColor: getThemeConfig(UISettings.reading_color_mode).bg,
      fontFamily: '',
      highlightParaIndex: -1,
      highlightColor: Color.Transparent,
      imageResolver: (paraIndex: number): string => this.imageOfPara(paraIndex),
      emojiStore: this.vm !== null ? this.vm.emojiBitmaps : null,
      emojiNamesResolver: (paraIndex: number): string[] => this.emojiNamesOfPara(paraIndex),
      jumpResolver: (paraIndex: number): number => this.jumpTargetOfPara(paraIndex),
      linkColor: this.readerAccent(),
      onJumpTap: (targetPara: number): void => {
        this.jumpPagedToPara(targetPara);
      },
    })
  }
  // 分页槽位：眉页（当前章题/小说标题）
  @Builder
  renderHeaderSlot(slot: number) {
    Row() {
      Text(this.pageHeaderTitle(slot))
        .fontSize(12)
        .fontColor(getThemeConfig(UISettings.reading_color_mode).subtext)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, bottom: 4 })
    .alignItems(VerticalAlign.Bottom)
  }
  // 分页槽位：眉脚（时钟 + 页码 · 百分比 + 电量）
  @Builder
  renderFooterSlot(slot: number) {
    ReadingFooter({
      centerText: this.pageFooterText(slot),
      fontColor: getThemeConfig(UISettings.reading_color_mode).subtext,
    })
  }
  // 原生阅读器
  @Builder
  NativeReader() {
    // 懒加载列表：此前 Scroll+Column+ForEach 全量挂载全部段落，长篇几千 Text 节点导致滚动卡顿；
    // 列表结构 = 头部留白 + 段落（下标 = 列表下标 - 1）+ 底部留白
    List({ space: 0, scroller: this.scroller }) {
      // 顶部留白：工具栏隐藏时预留眉区 + 正文顶边距（捕获快照 + contentTopVp，与分页一致），文字不钻页眉
      ListItem() {
        Column()
          .width('100%')
          .height(this.showReadingBars
            ? (PixState.topRectHeight + 52)
            : (this.scrollHeaderZoneVp + 8))
      }
      Repeat(this.vm!.paragraphs)
        .each((repeatItem: RepeatItem<NovelParagraph>) => {
          ListItem() {
            if (repeatItem.item.kind === 'image') {
              // 插图段：[pixivimage:]/[uploadedimage:]（加载后按真实宽高比修正）
              NovelImageView({ url: repeatItem.item.imageUrl })
                .width('100%')
                .margin({ top: this.vm!.fontSize * 0.5, bottom: this.vm!.fontSize * 0.5 })
                .id(`np_${repeatItem.index}`)
            } else if (repeatItem.item.kind === 'jump') {
              // 页内跳转段：[jump:N]（主题色整行可点，点击滚动到目标段）
              Text(repeatItem.item.text)
                .fontSize(this.vm!.fontSize)
                .lineHeight(this.vm!.fontSize * this.vm!.lineHeight)
                .fontColor(this.readerAccent())
                .width('100%')
                .textIndent(this.vm!.fontSize * 2)
                .margin({ bottom: this.vm!.fontSize * 0.3 })
                .id(`np_${repeatItem.index}`)
                .onClick(() => {
                  this.jumpScrollTo(repeatItem.item.jumpTargetPara);
                })
            } else if (repeatItem.item.isTitle) {
              Text(repeatItem.item.text)
                .fontSize(this.vm!.fontSize + 4)
                .fontWeight(FontWeight.Bold)
                .fontColor(getThemeConfig(UISettings.reading_color_mode).text)
                .width('100%')
                .margin({ top: this.vm!.fontSize * 0.9, bottom: this.vm!.fontSize * 0.5 })
                .id(`np_${repeatItem.index}`)
            } else if (repeatItem.item.emojiSpans.length > 0) {
              // 行内表情段：[pixivemoji] PUA 占位符切分 Span/ImageSpan 混排
              NovelEmojiText({
                text: repeatItem.item.text,
                fontSizeFp: this.vm!.fontSize,
                lineHeightFp: this.vm!.fontSize * this.vm!.lineHeight,
                fontColor: getThemeConfig(UISettings.reading_color_mode).text,
                textIndentFp: this.vm!.fontSize * 2,
                emojiNames: repeatItem.item.emojiSpans.map((span: NovelEmojiSpan): string => span.name),
                emojiStore: this.vm!.emojiBitmaps,
              })
                .width('100%')
                .margin({ bottom: this.vm!.fontSize * 0.3 })
                .id(`np_${repeatItem.index}`)
            } else {
              Text(repeatItem.item.text)
                .fontSize(this.vm!.fontSize)
                .lineHeight(this.vm!.fontSize * this.vm!.lineHeight)
                .fontColor(getThemeConfig(UISettings.reading_color_mode).text)
                .width('100%')
                .textIndent(this.vm!.fontSize * 2)
                .margin({ bottom: this.vm!.fontSize * 0.3 })
                .id(`np_${repeatItem.index}`)
            }
          }
        })
        // 段落数组仅在正文加载后赋值一次（不可变），下标即稳定键；不用全文 key 省去几千次长串拼接
        .key((_paragraph: NovelParagraph, idx: number) => `p_${idx}`)
        .virtualScroll()
      // 底部留白：动态计算，防止文字被底栏/手势条遮挡
      ListItem() {
        Column()
          .width('100%')
          .height(this.calculateBottomPadding())
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 20, right: 20 })
    // 预渲染前后若干段，快滑时文字/插图提前建好
    .cachedCount(4)
    .id('novel_scroll_root')
    .onScrollIndex((start: number, _end: number, _center: number) => {
      // 减去头部留白项；首段未进视口时按 0 处理
      this.firstVisibleParaIdx = Math.max(0, start - 1);
      this.trackProgress();
      this.updateScrollHeaderTitle();
    })
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .backgroundColor(Color.Transparent)
  }
  // 阅读顶栏
  @Builder
  ReadingTopBar() {
    Row() {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(24)
          .fontColor([$r('sys.color.font_primary')])
      }.width(40).height(40)
      .backgroundColor($r('sys.color.button_background_color_transparent'))
      .onClick(() => {
        this.saveCurrentProgress();
        this.isReadingMode = false;
        FqVolumeKeyPaging.disable();
      })

      Blank()
      Text(this.vm?.novelInfo?.title || '')
        .fontSize(15)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .padding({ left: 8, right: 8 })
      Blank()
      // 导出菜单（TXT / EPUB / PDF / Markdown）
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.circle_and_arrow_down'))
          .fontSize(22)
          .fontColor([$r('sys.color.font_primary')])
      }
      .width(40)
      .height(40)
      .backgroundColor($r('sys.color.button_background_color_transparent'))
      .bindMenu([
        {
          value: $r('app.string.export_txt'),
          action: () => {
            this.saveNovelTxt();
          }
        },
        {
          value: $r('app.string.export_epub'),
          action: () => {
            this.saveNovelEpub();
          }
        },
        {
          value: $r('app.string.export_pdf'),
          action: () => {
            this.saveNovelPdf();
          }
        },
        {
          value: $r('app.string.export_markdown'),
          action: () => {
            this.saveNovelMarkdown();
          }
        }
      ])

      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.ellipsis_message_1'))
          .fontSize(24)
          .fontColor([$r('sys.color.font_primary')])
      }.width(40).height(40)
      .backgroundColor($r('sys.color.button_background_color_transparent'))
      .margin({ left: 8 })
      .onClick(() => {
        this.showCommentPanel = true
        this.syncVolumeKeyPaging()
      })

      // 书签（仅分页模式提供）
      if (this.vm && this.vm.flipMode !== 'scroll' && this.vm.readingMode === 'native') {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.bookmark'))
            .fontSize(22)
            .fontColor([$r('sys.color.font_primary')])
        }
        .width(40)
        .height(40)
        .backgroundColor($r('sys.color.button_background_color_transparent'))
        .margin({ left: 8 })
        .onClick(() => {
          this.openBookmarkSheet()
        })
      }

      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.text_badge_questionmark'))
          .fontSize(24)
          .fontColor([$r('sys.color.font_primary')])
      }
      .width(40)
      .height(40)
      .backgroundColor($r('sys.color.button_background_color_transparent'))
      .margin({ left: 8 })
      .onClick(() => {
        this.readingSheetKind = 'settings'
        this.showReadingSheet = true
      })
    }
    .width('100%')
    .padding({
      left: 16,
      right: 16,
      top: PixState.topRectHeight,
      bottom: 8
    })
    .position({ x: 0, y: 0 })
    .zIndex(10)
    .linearGradient({ direction: GradientDirection.Bottom, colors: [['#88000000', 0.0], ['#00000000', 1.0]] })
    .transition(TransitionEffect.OPACITY)
  }
  // 阅读底栏
  @Builder
  ReadingBottomBar() {
    Row({ space: 12 }) {
      Button(this.vm!.prevTitle)
        .layoutWeight(1)
        .height(40)
        .fontSize(14)
        .enabled(this.vm!.hasPrev)
        .backgroundColor($r('sys.color.ohos_id_color_button_normal'))
        .fontColor(this.vm!.hasPrev ? $r('sys.color.font_primary') : $r('sys.color.font_fourth'))
        .borderRadius(20)
        .onClick(() => {
          this.navigateToNovel('prev')
        })
      Button(this.vm!.nextTitle)
        .layoutWeight(1)
        .height(40)
        .fontSize(14)
        .enabled(this.vm!.hasNext)
        .backgroundColor(this.vm!.hasNext ? PixState.currentThemeColor : $r('sys.color.ohos_id_color_button_normal'))
        .fontColor(this.vm!.hasNext ? Color.White : $r('sys.color.font_fourth'))
        .borderRadius(20)
        .onClick(() => {
          this.navigateToNovel('next')
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: PixState.bottomRectHeight + 8 })
    .backgroundColor(getThemeConfig(UISettings.reading_color_mode).bg)
    .shadow({ radius: 12, color: '#0D000000', offsetY: -2 })
    .transition(TransitionEffect.OPACITY)
    .position({ x: 0, y: '100%' })
    .translate({ y: '-100%' })
  }

  // 设置面板
  @Builder
  ReadingSettingsPanel() {
    Column({ space: 24 }) {
      Row() {
        Text($r('app.string.reading_srttings'))
          .fontSize(18)
          .layoutWeight(1)
          .fontWeight(FontWeight.Bold)
      }.width('100%')

      // 翻页模式：滚动 / 横滑 / 覆盖 / 仿真
      Column({ space: 12 }) {
        Text($r('app.string.reading_flip_mode_label')).fontSize(15).fontColor($r('sys.color.font_secondary')).width('100%')
        Row({ space: 8 }) {
          this.FlipModeButton('scroll', $r('app.string.reading_flip_scroll'))
          this.FlipModeButton('slide', $r('app.string.reading_flip_slide'))
          this.FlipModeButton('cover', $r('app.string.reading_flip_cover'))
          this.FlipModeButton('simulation', $r('app.string.reading_flip_simulation'))
        }
      }

      // 音量键翻页开关（分页模式，默认关）
      Row() {
        Text($r('app.string.reading_volume_paging'))
          .fontSize(15)
          .fontColor($r('sys.color.font_secondary'))
          .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: UISettings.reading_volume_paging })
          .selectedColor(PixState.currentThemeColor)
          .onChange((isOn: boolean) => {
            UISettings.reading_volume_paging = isOn;
            this.syncVolumeKeyPaging();
          })
      }.width('100%')

      Column({ space: 12 }) {
        Text($r('app.string.reading_font_size')).fontSize(15).fontColor($r('sys.color.font_secondary')).width('100%')
        Row({ space: 16 }) {
          Text('A').fontSize(14).fontColor($r('sys.color.font_secondary'))
          Slider({
            value: this.vm!.fontSize,
            min: 14,
            max: 28,
            step: 1,
            style: SliderStyle.InSet
          })
            .layoutWeight(1)
            .trackColor($r('sys.color.ohos_id_color_hover'))
            .selectedColor(PixState.currentThemeColor)
            .onChange((value: number) => {
              if (this.vm) {
                this.vm.setFontSize(Math.round(value));
                this.repaginate();
              }
            })
          Text('A').fontSize(22).fontWeight(FontWeight.Bold).fontColor($r('sys.color.font_secondary'))
        }

        Text(`${this.vm!.fontSize}px`)
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
      }

      Column({ space: 12 }) {
        Text($r('app.string.reading_line_spacing')).fontSize(15).fontColor($r('sys.color.font_secondary')).width('100%')
        Row({ space: 8 }) {
          ForEach([1.5, 1.8, 2.0, 2.5, 3.0], (lh: number) => {
            Column() {
              Text(`${lh}`)
                .fontSize(14)
                .fontColor(this.vm!.lineHeight === lh ? Color.White : $r('sys.color.font_primary'))
            }
            .width(52)
            .height(40)
            .justifyContent(FlexAlign.Center)
            .borderRadius(18)
            .backgroundColor(
              this.vm!.lineHeight === lh ? PixState.currentThemeColor : $r('sys.color.ohos_id_color_hover'))
            .onClick(() => {
              if (this.vm) {
                this.vm.setLineHeight(lh);
                this.repaginate();
              }
            })
          })
        }
      }

      Column({ space: 12 }) {
        Text($r('app.string.reading_theme_label')).fontSize(15).fontColor($r('sys.color.font_secondary')).width('100%')
        Row({ space: 12 }) {
          this.ThemeButton('light', $r('app.string.theme_light'), '#FFFFFF', '#333333')
          this.ThemeButton('sepia', $r('app.string.theme_sepia'), '#FBF5E5', '#5B4640')
          this.ThemeButton('dark', $r('app.string.theme_dark'), '#1A1A2E', '#E0E0E0')
        }
      }
    }.padding(24).width('100%')
  }

  // 翻页模式按钮
  @Builder
  FlipModeButton(mode: ReadingFlipMode, label: ResourceStr) {
    Column() {
      Text(label)
        .fontSize(13)
        .fontColor(this.vm!.flipMode === mode ? Color.White : $r('sys.color.font_primary'))
    }
    .height(40)
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .borderRadius(14)
    .backgroundColor(this.vm!.flipMode === mode ? PixState.currentThemeColor : $r('sys.color.ohos_id_color_hover'))
    .onClick(() => {
      if (this.vm && this.vm.flipMode !== mode) {
        this.vm.setFlipMode(mode);
        if (mode !== 'scroll' && this.vm.readingMode === 'native') {
          // 切入分页模式：重排并按已存位置恢复页码
          this.repaginate();
          this.tryRestorePagedProgress();
        }
        this.syncVolumeKeyPaging();
      }
    })
  }
  // 主题按钮
  @Builder
  ThemeButton(theme: string, label: ResourceStr, bgColor: ResourceColor, textColor: ResourceColor) {
    Column() {
      Text(label)
        .fontSize(14)
        .fontColor(UISettings.reading_color_mode === theme ? Color.White : textColor)
    }
    .height(44)
    .layoutWeight(1)
    .borderRadius(12)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(UISettings.reading_color_mode === theme ? PixState.currentThemeColor : bgColor)
    .border({ width: UISettings.reading_color_mode === theme ? 0 : 1, color: $r('sys.color.ohos_id_color_list_separator') })
    .onClick(() => {
      if (this.vm) {
        UISettings.reading_color_mode = theme as ReadingTheme;
      }
    })
  }

  // 评论区面板
  @Builder
  CommentPanelBuilder() {
    CommentPanel({ type: 'novel', targetId: this.novelId })
  }

  // 进入阅读正文界面
  async enterReadingMode() {
    if (!this.vm) {
      return;
    }
    // 状态栏可见时捕获眉区高（与分页 buildMetrics 同源同时机）
    this.scrollHeaderZoneVp = Math.max(PixState.topRectHeight, 32) + 20;
    // 进阅读重置可见段追踪（上次会话/上次小说的残留值会污染进度计算）
    this.firstVisibleParaIdx = 0;
    if (!this.vm.hasTextLoaded) {
      this.vm.isTextLoading = true;
    }
    this.showReadingBars = true;
    toastUtil.animateTo({ duration: 250, curve: Curve.EaseInOut }, () => {
      this.isReadingMode = true;
    });
    if (!this.vm.hasTextLoaded) {
      await this.vm.fetchNovelContent();
    }
    this.tryRestoreProgress();
    this.syncVolumeKeyPaging();
    // 应用接续：进阅读即上报恢复到的进度（未滚动/未翻页就发起接续也能携带进度）；
    // 有效进度 = 接续带来的进度优先，否则本机已存进度；同时消费接续进度，避免二次进阅读跳回接续点
    if (this.novelId > 0 && this.vm !== null) {
      const vm = this.vm;
      const effectivePercent: number = this.contInitialPercent >= 0 ? this.contInitialPercent : vm.savedProgress;
      const contPos: string = this.contInitialPos;
      const novelId = this.novelId;
      vm.loadReadingPosition().then((posStr: string) => {
        ContinuationUtil.updateNovelProgress(novelId, effectivePercent, contPos !== '' ? contPos : posStr);
      }).catch(() => {
        ContinuationUtil.updateNovelProgress(novelId, effectivePercent, contPos);
      });
      this.contInitialPercent = -1;
      this.contInitialPos = '';
    }
    // 布局稳定后计算滚动模式页眉章题（恢复进度 scrollTo 400ms 之后）
    setTimeout(() => {
      this.updateScrollHeaderTitle(true);
    }, 450);
  }

  /** 滚动中节流保存阅读进度（每变化 3% 保存一次） */
  private trackProgress(): void {
    if (!this.isReadingMode || !this.vm || this.vm.readingMode !== 'native' || this.vm.isTextLoading) return;
    const percent = this.computeReadPercent();
    if (percent < 0) return;
    if (Math.abs(percent - this.lastSavedPercent) < 3) return;
    this.lastSavedPercent = percent;
    this.vm.saveProgress(percent);
    // 应用接续：滚动进度实时上报（未及时保存也随拖拽接续带出）
    ContinuationUtil.updateNovelProgress(this.novelId, percent, '');
  }

  /** 立即保存当前阅读进度（退出阅读/离开页面时调用） */
  private saveCurrentProgress(): void {
    if (!this.isReadingMode || !this.vm || this.vm.readingMode !== 'native' || !this.vm.hasTextLoaded) return;
    // 分页模式：保存精确位置 + 百分比
    if (this.vm.flipMode !== 'scroll') {
      if (this.pagedLayout !== null && this.pagedLayout.pages.length > 0) {
        this.persistPagedProgress();
      }
      return;
    }
    const percent = this.computeReadPercent();
    if (percent >= 0) {
      this.vm.saveProgress(percent);
      this.lastSavedPercent = percent;
      ContinuationUtil.updateNovelProgress(this.novelId, percent, '');
    }
  }

  /** 计算当前阅读百分比（0-100，按首可见段落下标估算），无法计算时返回 -1 */
  private computeReadPercent(): number {
    const vm = this.vm;
    if (vm === null || vm.paragraphs.length <= 1) {
      return -1;
    }
    const last: number = vm.paragraphs.length - 1;
    const idx: number = Math.min(Math.max(this.firstVisibleParaIdx, 0), last);
    return Math.min(100, Math.max(0, Math.round((idx / last) * 100)));
  }

  /** 滚动模式页眉标题：视口顶端所在章题（最近一个 [chapter:]），否则小说标题（与分页眉页同源） */
  private updateScrollHeaderTitle(force: boolean = false): void {
    const vm = this.vm;
    if (vm === null || vm.readingMode !== 'native' || vm.flipMode !== 'scroll'
      || !vm.hasTextLoaded || vm.isTextLoading) {
      return;
    }
    const now: number = Date.now();
    if (!force && now - this.lastHeaderRefreshMs < 200) {
      return;
    }
    this.lastHeaderRefreshMs = now;
    // 懒加载列表章题段未必挂载，不能查组件坐标；
    // 按首可见段落下标取最近一个已越过视口顶端的章题（章题在首可见段之前即视为已滚过）
    const currentIdx: number = this.firstVisibleParaIdx;
    let result: string = vm.novelInfo?.title ?? '';
    const scanEnd: number = Math.min(currentIdx, vm.paragraphs.length - 1);
    for (let i: number = 0; i <= scanEnd; i++) {
      if (vm.paragraphs[i].isTitle) {
        result = vm.paragraphs[i].text;
      }
    }
    this.scrollHeaderTitle = result;
  }

  /** 恢复上次阅读位置（原生模式：分页模式恢复精确位置/页码，滚动模式恢复百分比） */
  private tryRestoreProgress(): void {
    if (!this.vm || this.vm.readingMode !== 'native') return;
    if (this.vm.flipMode !== 'scroll') {
      this.tryRestorePagedProgress();
      return;
    }
    const saved = this.contInitialPercent >= 0 ? this.contInitialPercent : this.vm.savedProgress;
    if (saved < 5 || saved >= 100) return;
    // 等待列表布局完成后按段落下标恢复
    setTimeout(() => {
      if (!this.isReadingMode || !this.vm || this.vm.readingMode !== 'native'
        || this.vm.flipMode !== 'scroll' || this.vm.paragraphs.length <= 1) return;
      const last: number = this.vm.paragraphs.length - 1;
      const idx: number = Math.min(Math.max(Math.round(saved / 100 * last), 0), last);
      try {
        // +1 跳过头部留白项
        this.scroller.scrollToIndex(idx + 1, false, ScrollAlign.START);
      } catch (e) {
        logger.warn(`restore progress scrollToIndex failed: ${e}`);
        return;
      }
      this.firstVisibleParaIdx = idx;
      this.lastSavedPercent = saved;
      toastUtil.showToast({ message: $r('app.string.resume_reading_toast') });
    }, 400);
  }

  // ==================== 分页阅读（FQHouse 引擎） ====================

  /** 翻页模式 → FqReaderFlip flipMode 编号（0 仿真 / 1 横滑 / 2 覆盖） */
  private flipModeNumber(): number {
    const mode: ReadingFlipMode = this.vm?.flipMode ?? 'scroll';
    if (mode === 'simulation') {
      return 0;
    }
    if (mode === 'slide') {
      return 1;
    }
    return 2;
  }

  /** 系统字体缩放 = scaledDensity / densityPixels（取不到回退 1） */
  private fontScale(): number {
    try {
      const displayData: display.Display = display.getDefaultDisplaySync();
      const density: number = displayData.densityPixels;
      if (density > 0 && displayData.scaledDensity > 0) {
        return displayData.scaledDensity / density;
      }
    } catch (e) {
      logger.warn(`get fontScale failed: ${e}`);
    }
    return 1;
  }

  /** 分页参数指纹（字号/行高/窗口/段落任一变化触发重排） */
  private pagedKey(): string {
    const vm = this.vm;
    if (!vm) {
      return '';
    }
    return `${this.novelId}_${vm.fontSize}_${vm.lineHeight}_${vm.paragraphs.length}_` +
      `${PixState.windowWidth}x${PixState.windowHeight}_${this.fontScale()}`;
  }

  /** 构建分页几何（px 供引擎装页，vp/fp 供渲染；契约同 FQHouse：
   *  vp 元素 × density，fp 文本 × scaledDensity（含系统字体缩放），fp 字段不预乘缩放） */
  private buildMetrics(): FqReaderLayoutMetrics {
    const vm = this.vm!;
    const displayData: display.Display = display.getDefaultDisplaySync();
    const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
    const textDensity: number = displayData.scaledDensity > 0 ? displayData.scaledDensity : density;
    const windowW: number = PixState.windowWidth > 0 ? PixState.windowWidth : displayData.width / density;
    const windowH: number = PixState.windowHeight > 0 ? PixState.windowHeight : displayData.height / density;
    const m: FqReaderLayoutMetrics = new FqReaderLayoutMetrics();
    m.density = density;
    m.textDensity = textDensity;
    // fp 字段：渲染与 measureText 同源（fp 自动含系统字体缩放，勿预乘）
    m.fontSizeFp = vm.fontSize;
    m.lineHeightFp = Math.round(vm.fontSize * vm.lineHeight * 10) / 10;
    m.fontSizePx = m.fontSizeFp * textDensity;
    // 渲染 .lineHeight(lineHeightFp)：px 必须由取整后的 fp 值换算，装页与渲染逐行严格一致
    m.lineHeightPx = m.lineHeightFp * textDensity;
    // 章题：字号 +4、行高 1.3 倍
    m.titleFontFp = vm.fontSize + 4;
    m.titleLineFp = Math.round((vm.fontSize + 4) * 1.3 * 10) / 10;
    m.titleLinePx = m.titleLineFp * textDensity;
    // 眉页/眉脚区高（vp）：避让系统状态栏/手势条安全区（同 FQHouse 契约）
    m.headerZoneVp = Math.max(PixState.topRectHeight, 32) + 20;
    m.footerZoneVp = PixState.bottomRectHeight + 32;
    m.sidePaddingVp = 20;
    m.contentTopVp = 8;
    m.contentBottomVp = 10;
    // 页几何（px）
    m.pageWidthPx = windowW * density;
    m.pageHeightPx = windowH * density;
    m.contentWidthPx = (windowW - m.sidePaddingVp * 2) * density;
    m.columnWidthPx = m.contentWidthPx;
    const contentHeightVp: number = windowH - m.headerZoneVp - m.footerZoneVp - m.contentTopVp - m.contentBottomVp;
    m.contentHeightPx = contentHeightVp * density;
    // 段前距/章题边距（与滚动模式视觉一致；vp 边距不含字体缩放）
    m.paraGapVp = Math.max(4, Math.round(vm.fontSize * 0.3));
    m.paraGapPx = m.paraGapVp * density;
    m.titleTopVp = 12;
    m.titleTopPx = m.titleTopVp * density;
    m.titleBottomVp = 10;
    m.titleBottomPx = m.titleBottomVp * density;
    m.columns = 1;
    return m;
  }

  /** 文本测量回调（getMeasureUtils().measureText 直接返回 px 且含字体缩放，勿再乘密度） */
  private makeMeasureFn(): FqMeasureFn {
    return (text: string, fontSizeFp: number, weight: string): number => {
      try {
        return this.getUIContext().getMeasureUtils().measureText({
          textContent: text,
          fontSize: fontSizeFp,
          fontWeight: weight
        });
      } catch (e) {
        // 回退：按全角字宽估算（px）
        return text.length * fontSizeFp * this.fontScale();
      }
    };
  }

  /** 确保分页结果就绪（参数指纹变化时重排；段评计数恒 0） */
  private ensurePaginated(): void {
    const vm = this.vm;
    if (!vm || !vm.hasTextLoaded || vm.paragraphs.length === 0) {
      return;
    }
    const key: string = this.pagedKey();
    if (this.pagedLayout !== null && key === this.lastPagedKey) {
      return;
    }
    const metrics: FqReaderLayoutMetrics = this.buildMetrics();
    const paragraphs: string[] = [];
    const pageBreaks: boolean[] = [];
    const titleFlags: boolean[] = [];
    const commentCounts: number[] = [];
    const imageRatios: number[] = [];
    vm.paragraphs.forEach((p: NovelParagraph) => {
      // 引擎约定：非标题段带全角空格首行缩进前缀
      paragraphs.push(p.isTitle ? p.text : `\u3000\u3000${p.text}`);
      titleFlags.push(p.isTitle);
      pageBreaks.push(p.pageBreakBefore);
      commentCounts.push(0);
      // 插图段默认 3:4 占位比（渲染 Contain 兜底真实比例差）
      imageRatios.push(p.kind === 'image' ? 0.75 : 0);
    });
    if (this.paginationEngine === null) {
      this.paginationEngine = new FqPaginationEngine(this.makeMeasureFn());
    }
    const layout: FqChapterLayout = this.paginationEngine.layout(0, paragraphs, metrics, commentCounts,
      pageBreaks, titleFlags, imageRatios);
    this.pagedMetrics = metrics;
    this.pagedLayout = layout;
    this.lastPagedKey = key;
    // 重排后页码钳制
    if (this.pageIndex >= layout.pages.length) {
      this.pageIndex = Math.max(0, layout.pages.length - 1);
    }
    this.prefetchPagedImages();
  }

  /** 预取插图：邻近页优先的小并发队列（并发 3），翻页时重排队列提升前后页优先级。
   *  全书并发拉图会均摊带宽导致每张都慢；按窗口优先 + 页序补齐保证翻到哪张哪张先就绪。
   *  解码宽度与 FqPageCanvas 内 PixivImageComponent 的 decodeTargetPx 完全一致，缓存键命中。 */
  private prefetchPagedImages(): void {
    const layout = this.pagedLayout;
    const metrics = this.pagedMetrics;
    if (layout === null || metrics === null) {
      return;
    }
    const density: number = PixState.windowWidth > 0
      ? _PixState.windowWidth_px / PixState.windowWidth : 2;
    // 优先级序：当前页 → 后 3 页 → 前 2 页 → 其余按页序（去重靠 done 集合）
    const order: number[] = [this.pageIndex];
    for (let ahead: number = 1; ahead <= 3; ahead++) {
      order.push(this.pageIndex + ahead);
    }
    for (let behind: number = 1; behind <= 2; behind++) {
      order.push(this.pageIndex - behind);
    }
    for (let i: number = 0; i < layout.pages.length; i++) {
      order.push(i);
    }
    this.imagePrefetchQueue = [];
    const enqueued: Set<string> = new Set<string>();
    for (const pageIdx of order) {
      if (pageIdx < 0 || pageIdx >= layout.pages.length) {
        continue;
      }
      const page: FqReaderPageData = layout.pages[pageIdx];
      for (const frag of page.fragments) {
        if (frag.imageHeightPx <= 0) {
          continue;
        }
        const url: string = this.imageOfPara(frag.paraIndex);
        if (url.length === 0) {
          continue;
        }
        const targetVp: number = frag.imageWidthPx / metrics.density;
        const px: number = Math.min(Math.max(Math.ceil(targetVp * density), 120), 2160);
        const key: string = `${url}@${px}`;
        if (this.imagePrefetchDone.has(key) || enqueued.has(key)) {
          continue;
        }
        enqueued.add(key);
        const task: ImagePrefetchTask = new ImagePrefetchTask();
        task.url = url;
        task.px = px;
        this.imagePrefetchQueue.push(task);
      }
    }
    this.pumpImagePrefetch();
  }

  /** 预取泵：并发 ≤3 逐个启动（imageCache in-flight/内存缓存天然去重） */
  private pumpImagePrefetch(): void {
    while (this.imagePrefetchInflight < 3 && this.imagePrefetchQueue.length > 0) {
      const task: ImagePrefetchTask = this.imagePrefetchQueue.shift()!;
      const key: string = `${task.url}@${task.px}`;
      if (this.imagePrefetchDone.has(key)) {
        continue;
      }
      this.imagePrefetchDone.add(key);
      if (imageCache.peek(task.url, task.px) !== null) {
        continue;
      }
      this.imagePrefetchInflight++;
      imageCache.load(task.url, task.px)
        .then((): void => {
          this.imagePrefetchInflight--;
          this.pumpImagePrefetch();
        })
        .catch((): void => {
          this.imagePrefetchInflight--;
          this.pumpImagePrefetch();
        });
    }
  }

  /** 强制重排（字号/行高/翻页模式变化后调用） */
  private repaginate(): void {
    const vm = this.vm;
    if (!vm || vm.flipMode === 'scroll' || vm.readingMode !== 'native' || !vm.hasTextLoaded) {
      return;
    }
    this.lastPagedKey = '';
    this.ensurePaginated();
  }

  /** 槽位（-1 上一页 / 0 当前页 / 1 下一页）→ 页数据 */
  private pageForSlot(slot: number): FqReaderPageData | null {
    const layout = this.pagedLayout;
    if (!layout || layout.pages.length === 0) {
      return null;
    }
    const idx: number = slot < 0 ? this.pageIndex - 1 : (slot === 0 ? this.pageIndex : this.pageIndex + 1);
    if (idx < 0 || idx >= layout.pages.length) {
      return null;
    }
    return layout.pages[idx];
  }

  /** 槽位对应页下标（-1 表示越界） */
  private pageIndexForSlot(slot: number): number {
    const layout = this.pagedLayout;
    if (!layout || layout.pages.length === 0) {
      return -1;
    }
    const idx: number = slot < 0 ? this.pageIndex - 1 : (slot === 0 ? this.pageIndex : this.pageIndex + 1);
    if (idx < 0 || idx >= layout.pages.length) {
      return -1;
    }
    return idx;
  }

  /** 眉页标题：页首所在章题（最近一个 [chapter:]），否则小说标题 */
  private pageHeaderTitle(slot: number): string {
    const vm = this.vm;
    const page = this.pageForSlot(slot);
    if (vm !== null && page !== null && page.startPara >= 0 && page.startPara < vm.paragraphs.length) {
      for (let i: number = page.startPara; i >= 0; i--) {
        if (vm.paragraphs[i].isTitle) {
          return vm.paragraphs[i].text;
        }
      }
    }
    return vm?.novelInfo?.title ?? '';
  }

  /** 眉脚中部信息：页 x/y · 百分比 */
  private pageFooterText(slot: number): string {
    const layout = this.pagedLayout;
    if (!layout || layout.pages.length === 0) {
      return '';
    }
    const idx: number = this.pageIndexForSlot(slot);
    if (idx < 0) {
      return '';
    }
    const percent: number = Math.round((idx + 1) / layout.pages.length * 100);
    return `${idx + 1}/${layout.pages.length} · ${percent}%`;
  }

  /** 翻页完成：切页码并持久化进度；重排插图预取队列（新前后窗口优先） */
  private onPageTurned(isNext: boolean): void {
    const layout = this.pagedLayout;
    if (!layout || layout.pages.length === 0) {
      return;
    }
    const delta: number = isNext ? 1 : -1;
    const target: number = Math.min(Math.max(this.pageIndex + delta, 0), Math.max(layout.pages.length - 1, 0));
    this.pageIndex = target;
    this.persistPagedProgress();
    this.prefetchPagedImages();
  }

  /** 翻页前置校验：目标页就绪且工具栏不可见 */
  private canPageTurn(isNext: boolean): boolean {
    const layout = this.pagedLayout;
    if (!layout || layout.pages.length === 0 || this.showReadingBars) {
      return false;
    }
    const target: number = this.pageIndex + (isNext ? 1 : -1);
    return target >= 0 && target < layout.pages.length;
  }

  /** 持久化分页进度（精确位置 + 百分比） */
  private persistPagedProgress(): void {
    const vm = this.vm;
    const layout = this.pagedLayout;
    if (!vm || !layout || layout.pages.length === 0) {
      return;
    }
    const idx: number = Math.min(this.pageIndex, layout.pages.length - 1);
    const page: FqReaderPageData = layout.pages[idx];
    if (page.startPara >= 0) {
      vm.saveReadingPosition(page.startPara, page.startChar);
      const percent: number = Math.round((idx + 1) / layout.pages.length * 100);
      this.lastSavedPercent = percent;
      vm.saveProgress(percent);
      // 应用接续：翻页进度（精确位置 + 百分比）实时上报
      ContinuationUtil.updateNovelProgress(this.novelId, percent, encodeDomPos(page.startPara, page.startChar));
    }
  }

  /** 段落 → 插图直链 URL（越界/非插图段返回空串） */
  private imageOfPara(paraIndex: number): string {
    const vm = this.vm;
    if (vm === null || paraIndex < 0 || paraIndex >= vm.paragraphs.length) {
      return '';
    }
    return vm.paragraphs[paraIndex].imageUrl;
  }

  /** 段落 → 表情名表（下标 = PUA 占位符 - 0xE000） */
  private emojiNamesOfPara(paraIndex: number): string[] {
    const vm = this.vm;
    if (vm === null || paraIndex < 0 || paraIndex >= vm.paragraphs.length) {
      return [];
    }
    return vm.paragraphs[paraIndex].emojiSpans.map((span: NovelEmojiSpan): string => span.name);
  }

  /** 段落 → [jump] 目标段落下标（-1 = 非跳转段） */
  private jumpTargetOfPara(paraIndex: number): number {
    const vm = this.vm;
    if (vm === null || paraIndex < 0 || paraIndex >= vm.paragraphs.length) {
      return -1;
    }
    const para: NovelParagraph = vm.paragraphs[paraIndex];
    return para.kind === 'jump' ? para.jumpTargetPara : -1;
  }

  /** 滚动模式 [jump:N]：滚动到目标段落（懒加载列表按下标定位，目标段未挂载也可直达） */
  private jumpScrollTo(targetPara: number): void {
    const vm = this.vm;
    if (vm === null || targetPara < 0 || targetPara >= vm.paragraphs.length) {
      return;
    }
    try {
      // +1 跳过头部留白项；smooth 动画滚动，目标段顶边对齐列表顶边
      this.scroller.scrollToIndex(targetPara + 1, true, ScrollAlign.START);
    } catch (e) {
      logger.warn(`jump scrollToIndex failed: ${e}`);
    }
  }

  /** 分页模式 [jump:N]：翻到目标段落所在页（原地换页 + 进度持久化） */
  private jumpPagedToPara(targetPara: number): void {
    const layout = this.pagedLayout;
    if (layout === null || layout.pages.length === 0 || targetPara < 0) {
      return;
    }
    const target: number = Math.min(
      Math.max(fqPageIndexForPosition(layout.pages, targetPara, 0), 0),
      layout.pages.length - 1);
    this.pageIndex = target;
    this.persistPagedProgress();
  }

  /** 恢复分页阅读位置：精确位置优先，回退百分比（5~99 有效） */
  private async tryRestorePagedProgress(): Promise<void> {
    const vm = this.vm;
    if (!vm || vm.flipMode === 'scroll' || vm.readingMode !== 'native' || !vm.hasTextLoaded) {
      return;
    }
    this.ensurePaginated();
    const layout = this.pagedLayout;
    if (!layout || layout.pages.length === 0) {
      return;
    }
    let target: number = 0;
    // 应用接续：源端精确位置优先，其次本机精确位置，最后百分比回退
    let posStr: string = this.contInitialPos;
    if (posStr === '') {
      posStr = await vm.loadReadingPosition();
    }
    const domPos = decodeDomPos(posStr);
    if (domPos !== null && domPos.para < vm.paragraphs.length) {
      target = fqPageIndexForPosition(layout.pages, domPos.para, domPos.char);
    } else {
      const saved: number = this.contInitialPercent >= 0 ? this.contInitialPercent : vm.savedProgress;
      if (saved >= 5 && saved < 100) {
        target = Math.min(Math.floor(saved / 100 * layout.pages.length), layout.pages.length - 1);
      }
    }
    if (target > 0) {
      this.pageIndex = target;
      toastUtil.showToast({ message: $r('app.string.resume_reading_toast') });
    }
  }

  // ==================== 系统状态栏（阅读沉浸） ====================

  @Monitor('isReadingMode', 'showReadingBars')
  onReadingBarsVisibilityChange(): void {
    this.applyStatusBarVisibility();
    // 应用接续：进入/退出阅读模式时同步登记状态
    if (this.novelId > 0) {
      ContinuationUtil.updateNovelReading(this.novelId, this.isReadingMode);
    }
  }

  /** 控制栏隐藏时隐藏系统状态栏（沉浸阅读），离开阅读/控制栏可见时恢复 */
  private applyStatusBarVisibility(): void {
    const win: window.Window | undefined = _PixState.window;
    if (!win) {
      return;
    }
    const show: boolean = !this.isReadingMode || this.showReadingBars;
    win.setSpecificSystemBarEnabled('status', show, true).catch((e: BusinessError) => {
      logger.warn(`set status bar ${show ? 'visible' : 'hidden'} failed: ${e.message}`);
    });
  }

  // ==================== 音量键翻页 ====================

  /** 音量键拦截同步：分页模式原生阅读、无菜单/半模态遮挡时注册 */
  private syncVolumeKeyPaging(): void {
    const vm = this.vm;
    const want: boolean = this.isReadingMode && vm !== null
      && UISettings.reading_volume_paging
      && vm.flipMode !== 'scroll' && vm.readingMode === 'native' && vm.hasTextLoaded
      && !this.showReadingSheet && !this.showCommentPanel;
    FqVolumeKeyPaging.sync(want, (): void => {
      this.onVolumeTurn(false);
    }, (): void => {
      this.onVolumeTurn(true);
    });
  }

  /** 音量键翻页（音量上=上一页 / 音量下=下一页；容器未挂载时无操作） */
  private onVolumeTurn(isNext: boolean): void {
    const turn = this.turnController.turn;
    if (turn !== null) {
      turn(isNext);
    }
  }

  // ==================== 书签（分页模式） ====================

  /** 打开书签 Sheet（预加载列表） */
  private openBookmarkSheet(): void {
    const vm = this.vm;
    if (!vm || this.pagedLayout === null || this.pagedLayout.pages.length === 0) {
      return;
    }
    vm.loadBookmarks();
    this.readingSheetKind = 'bookmarks';
    this.showReadingSheet = true;
    this.syncVolumeKeyPaging();
  }

  /** 当前页书摘文本 */
  private currentExcerpt(): string {
    const vm = this.vm;
    const layout = this.pagedLayout;
    if (!vm || !layout || layout.pages.length === 0) {
      return '';
    }
    const page: FqReaderPageData = layout.pages[Math.min(this.pageIndex, layout.pages.length - 1)];
    if (page.startPara < 0 || page.startPara >= vm.paragraphs.length) {
      return '';
    }
    return vm.paragraphs[page.startPara].text;
  }

  /** 添加当前页书签 */
  private addBookmarkAtCurrentPage(): void {
    const vm = this.vm;
    const layout = this.pagedLayout;
    if (!vm || !layout || layout.pages.length === 0) {
      return;
    }
    const page: FqReaderPageData = layout.pages[Math.min(this.pageIndex, layout.pages.length - 1)];
    if (page.startPara < 0) {
      return;
    }
    vm.addBookmark(page.startPara, page.startChar, this.currentExcerpt());
    toastUtil.showToast({ message: $r('app.string.bookmark_added') });
  }

  /** 跳转到书签位置 */
  private jumpToBookmark(info: NovelBookmarkInfo): void {
    const layout = this.pagedLayout;
    if (!layout || layout.pages.length === 0) {
      return;
    }
    const idx: number = fqPageIndexForPosition(layout.pages, info.paraIndex, info.charOffset);
    this.pageIndex = idx;
    this.showReadingSheet = false;
    this.persistPagedProgress();
    this.syncVolumeKeyPaging();
  }

  /** 删除书签 */
  private deleteBookmarkById(info: NovelBookmarkInfo): void {
    const id: number = info.id ?? -1;
    if (id >= 0) {
      this.vm?.deleteBookmark(id);
    }
  }

  /** 书签创建时间格式化（yyyy-MM-dd HH:mm） */
  private formatBookmarkTime(ts: number): string {
    const d: Date = new Date(ts);
    const mm: string = String(d.getMonth() + 1).padStart(2, '0');
    const dd: string = String(d.getDate()).padStart(2, '0');
    const hh: string = String(d.getHours()).padStart(2, '0');
    const mi: string = String(d.getMinutes()).padStart(2, '0');
    return `${d.getFullYear()}-${mm}-${dd} ${hh}:${mi}`;
  }

  // 书签列表 Sheet
  @Builder
  BookmarkListSheetBuilder() {
    Column() {
      Text($r('app.string.bookmark_list_title'))
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
        .margin({ bottom: 16 })

      Button($r('app.string.bookmark_add_current'))
        .width('100%')
        .height(44)
        .fontSize(15)
        .fontColor(Color.White)
        .backgroundColor(PixState.currentThemeColor)
        .borderRadius(22)
        .margin({ bottom: 12 })
        .onClick(() => {
          this.addBookmarkAtCurrentPage();
        })

      if (this.vm && this.vm.bookmarks.length > 0) {
        List({ space: 8 }) {
          ForEach(this.vm.bookmarks, (info: NovelBookmarkInfo) => {
            ListItem() {
              Row({ space: 12 }) {
                Column({ space: 4 }) {
                  Text(info.excerpt.length > 0 ? info.excerpt : $r('app.string.bookmark_empty_excerpt'))
                    .fontSize(14)
                    .fontColor($r('sys.color.font_primary'))
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                  Text(this.formatBookmarkTime(info.createdAt))
                    .fontSize(11)
                    .fontColor($r('sys.color.font_tertiary'))
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                .onClick(() => {
                  this.jumpToBookmark(info);
                })

                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph($r('sys.symbol.trash'))
                    .fontSize(18)
                    .fontColor([$r('sys.color.font_tertiary')])
                }
                .width(36)
                .height(36)
                .backgroundColor($r('sys.color.button_background_color_transparent'))
                .onClick(() => {
                  this.deleteBookmarkById(info);
                })
              }
              .width('100%')
              .padding(12)
              .borderRadius(12)
              .backgroundColor($r('sys.color.ohos_id_color_hover'))
            }
          }, (info: NovelBookmarkInfo): string => `${info.id ?? -1}_${info.excerpt}`)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      } else {
        Column() {
          Text($r('app.string.bookmark_empty'))
            .fontSize(14)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      }
    }
    .padding(20)
    .width('100%')
    .height('100%')
  }

  // 智能计算底部留白高度
  private calculateBottomPadding(): number {
    // 如果控制栏隐藏，只需避开系统手势条高度 + 少量呼吸空间
    if (!this.showReadingBars) {
      return PixState.bottomRectHeight + 20;
    }
    // 如果有翻页底栏，需要留出底栏高度 + 手势条高度
    if (this.vm?.isInSeries) {
      return PixState.bottomRectHeight + 76;
    }
    // 如果没有翻页底栏，同样只需留出手势条高度 + 呼吸空间
    return PixState.bottomRectHeight + 20;
  }

  // 翻页控制
  private navigateToNovel(direction: 'prev' | 'next') {
    const novel = direction === 'prev' ? this.vm?.prevNovel : this.vm?.nextNovel;
    if (!novel) return;
    if (!novel.viewable) {
      // 不可阅读（如免费试读已到头）时给出提示
      toastUtil.showToast({ message: $r('app.string.content_loading_failed') });
      return;
    }

    this.saveCurrentProgress();
    this.lastSavedPercent = -1;
    // 重置可见段追踪（新小说从 0 开始）
    this.firstVisibleParaIdx = 0;
    // 重置分页状态（新书重建排版）
    this.pagedLayout = null;
    this.pagedMetrics = null;
    this.lastPagedKey = '';
    this.pageIndex = 0;
    try {
      this.scroller.scrollTo({ xOffset: 0, yOffset: 0, animation: false });
    } catch (e) {
      // webview 模式下 scroller 未挂载，忽略
    }
    this.vm = new NovelDetailViewModel(novel.id);
    this.vm.fetchDetail();
    this.vm.fetchNovelContent();
  }

  /** 过滤 pixiv 标签后的纯文本（保存 TXT 用），段落间空行分隔 */
  private getNovelPlainText(): string {
    const text = this.vm?.novelText || '';
    if (!text) return '';
    const paragraphs = text.split('\n').map((line: string): string => line.trim()).filter((line: string): boolean =>
      line.length > 0 && !line.startsWith('[chapter:') && !line.startsWith('[newpage]') &&
      !line.startsWith('[pixivimage:') && !line.startsWith('[jump:'));
    return paragraphs.join('\n\n');
  }

  /** 下载小说：写正文/详情缓存 → 登记下载管理记录 → 按导出选项决定是否导出 TXT */
  private async downloadNovel(): Promise<void> {
    const vm = this.vm;
    if (!vm || !vm.novelInfo) {
      return;
    }
    if (!vm.novelText) {
      toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
      return;
    }
    // 确保正文与详情缓存落盘（离线阅读/离线详情依赖 novel_cache）
    vm.saveNovelCache();
    vm.saveDetailCache();
    const added = await downloaderVM.addNovelTask(_PixState.Context, vm.novelInfo);
    if (added) {
      // 后台预取全书资源字节（插图/表情/封面 → imgcache 磁盘缓存），离线图文阅读与离线 EPUB 导出依赖；不阻塞按钮
      vm.prefetchNovelAssets().catch((e: BusinessError) => {
        logger.warn(`prefetch novel assets failed: ${e.message}`);
      });
      if (appSettings.novel_auto_export) {
        const fmt: string = appSettings.novel_export_format;
        if (fmt === 'epub') {
          await this.saveNovelEpub();
        } else if (fmt === 'pdf') {
          await this.saveNovelPdf();
        } else if (fmt === 'md') {
          await this.saveNovelMarkdown();
        } else {
          await this.saveNovelTxt();
        }
      }
    }
  }

  /** 保存 TXT：文档选择器选位置，写入过滤后的正文 */
  private async saveNovelTxt(): Promise<void> {
    const text = this.getNovelPlainText();
    if (!text) {
      toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
      return;
    }
    const rawName = this.vm?.novelInfo?.title || 'novel';
    const fileName = `${rawName.replace(/[\\/:*?"<>|]/g, '_').trim() || 'novel'}.txt`;
    let file: fs.File | null = null;
    try {
      const documentSaveOptions = new picker.DocumentSaveOptions();
      documentSaveOptions.newFileNames = [fileName];
      const documentViewPicker = new picker.DocumentViewPicker();
      const uris: Array<string> = await documentViewPicker.save(documentSaveOptions);
      if (!uris || uris.length === 0) {
        return;
      }
      // TRUNC 覆盖写入，防止旧内容尾巴
      file = fs.openSync(uris[0], fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, text);
      fs.fsyncSync(file.fd);
      toastUtil.showToast({ message: $r('app.string.save_txt_success') });
    } catch (e) {
      logger.error(`save novel txt failed: ${e}`);
      toastUtil.showToast({ message: $r('app.string.save_txt_failed') });
    } finally {
      if (file) {
        try {
          fs.closeSync(file);
        } catch (e) {
          logger.warn(`close txt failed: ${e}`);
        }
      }
    }
  }

  /** 保存 EPUB：组装 EPUB 3.0 字节流（章节/插图/表情/封面嵌入），文档选择器选位置写入 */
  private async saveNovelEpub(): Promise<void> {
    const vm = this.vm;
    if (!vm || !vm.novelInfo || vm.paragraphs.length === 0) {
      toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
      return;
    }
    toastUtil.showToast({ message: $r('app.string.save_epub_building') });
    const bytes: Uint8Array | null = await vm.buildEpubBytes();
    if (bytes === null) {
      toastUtil.showToast({ message: $r('app.string.save_epub_failed') });
      return;
    }
    const rawName = vm.novelInfo.title || 'novel';
    const fileName = `${rawName.replace(/[\\/:*?"<>|]/g, '_').trim() || 'novel'}.epub`;
    let file: fs.File | null = null;
    try {
      const documentSaveOptions = new picker.DocumentSaveOptions();
      documentSaveOptions.newFileNames = [fileName];
      const documentViewPicker = new picker.DocumentViewPicker();
      const uris: Array<string> = await documentViewPicker.save(documentSaveOptions);
      if (!uris || uris.length === 0) {
        return;
      }
      // TRUNC 覆盖写入，防止旧内容尾巴
      file = fs.openSync(uris[0], fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, bytes.buffer);
      fs.fsyncSync(file.fd);
      toastUtil.showToast({ message: $r('app.string.save_epub_success') });
    } catch (e) {
      logger.error(`save novel epub failed: ${e}`);
      toastUtil.showToast({ message: $r('app.string.save_epub_failed') });
    } finally {
      if (file) {
        try {
          fs.closeSync(file);
        } catch (e) {
          logger.warn(`close epub failed: ${e}`);
        }
      }
    }
  }

  /** 保存 PDF：PDF Kit A4 排版（封面/标题/插图/分页），文档选择器选位置写入 */
  private async saveNovelPdf(): Promise<void> {
    const vm = this.vm;
    if (!vm || !vm.novelInfo || vm.paragraphs.length === 0) {
      toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
      return;
    }
    toastUtil.showToast({ message: $r('app.string.save_pdf_building') });
    try {
      const book = await vm.buildPdfBookData();
      if (book === null) {
        toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
        return;
      }
      const bytes: Uint8Array | null = await buildNovelPdfBytes(book);
      if (bytes === null) {
        toastUtil.showToast({ message: $r('app.string.save_pdf_failed') });
        return;
      }
      const rawName = vm.novelInfo.title || 'novel';
      const fileName = `${rawName.replace(/[\\/:*?"<>|]/g, '_').trim() || 'novel'}.pdf`;
      let file: fs.File | null = null;
      try {
        const documentSaveOptions = new picker.DocumentSaveOptions();
        documentSaveOptions.newFileNames = [fileName];
        const documentViewPicker = new picker.DocumentViewPicker();
        const uris: Array<string> = await documentViewPicker.save(documentSaveOptions);
        if (!uris || uris.length === 0) {
          return;
        }
        // TRUNC 覆盖写入，防止旧内容尾巴
        file = fs.openSync(uris[0], fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        fs.writeSync(file.fd, bytes.buffer);
        fs.fsyncSync(file.fd);
        toastUtil.showToast({ message: $r('app.string.save_pdf_success') });
      } catch (e) {
        logger.error(`save novel pdf failed: ${e}`);
        toastUtil.showToast({ message: $r('app.string.save_pdf_failed') });
      } finally {
        if (file) {
          try {
            fs.closeSync(file);
          } catch (e) {
            logger.warn(`close pdf failed: ${e}`);
          }
        }
      }
    } catch (e) {
      logger.error(`build novel pdf failed: ${e}`);
      toastUtil.showToast({ message: $r('app.string.save_pdf_failed') });
    }
  }

  /** 保存 Markdown：组装 Markdown 文本（插图 base64 data URI 自包含），文档选择器选位置写入 */
  private async saveNovelMarkdown(): Promise<void> {
    const vm = this.vm;
    if (!vm || !vm.novelInfo || vm.paragraphs.length === 0) {
      toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
      return;
    }
    toastUtil.showToast({ message: $r('app.string.save_md_building') });
    const md: string | null = await vm.buildNovelMarkdown();
    if (md === null) {
      toastUtil.showToast({ message: $r('app.string.novel_text_load_failed') });
      return;
    }
    const rawName = vm.novelInfo.title || 'novel';
    const fileName = `${rawName.replace(/[\\/:*?"<>|]/g, '_').trim() || 'novel'}.md`;
    let file: fs.File | null = null;
    try {
      const documentSaveOptions = new picker.DocumentSaveOptions();
      documentSaveOptions.newFileNames = [fileName];
      const documentViewPicker = new picker.DocumentViewPicker();
      const uris: Array<string> = await documentViewPicker.save(documentSaveOptions);
      if (!uris || uris.length === 0) {
        return;
      }
      // TRUNC 覆盖写入，防止旧内容尾巴
      file = fs.openSync(uris[0], fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, md);
      fs.fsyncSync(file.fd);
      toastUtil.showToast({ message: $r('app.string.save_md_success') });
    } catch (e) {
      logger.error(`save novel markdown failed: ${e}`);
      toastUtil.showToast({ message: $r('app.string.save_md_failed') });
    } finally {
      if (file) {
        try {
          fs.closeSync(file);
        } catch (e) {
          logger.warn(`close markdown failed: ${e}`);
        }
      }
    }
  }

  aboutToDisappear(): void {
    this.saveCurrentProgress();
    FqVolumeKeyPaging.disable();
    // 注销本书资产目录注册（ImageCache 回退查找）
    this.vm?.dispose();
    // 离开页面强制恢复系统状态栏
    const win: window.Window | undefined = _PixState.window;
    if (win) {
      win.setSpecificSystemBarEnabled('status', true, true).catch((e: BusinessError) => {
        logger.warn(`restore status bar failed: ${e.message}`);
      });
    }
  }

}

/** 滚动模式插图（[pixivimage:]/[uploadedimage:]）：默认 3:4 占位，加载后按真实宽高比修正 */
@ComponentV2
struct NovelImageView {
  @Param url: string = '';
  @Local ratio: number = 0.75;

  build() {
    PixivImageComponent({
      imageUrl: this.url,
      imageWidth: '100%',
      imageAspectRatio: this.ratio,
      imageObjectFit: ImageFit.Contain,
      imageBorder: { radius: 8 },
      onLoadListener: (width?: number, height?: number): void => {
        if (width !== undefined && height !== undefined && width > 0 && height > 0
          && Math.abs(width / height - this.ratio) > 0.01) {
          this.ratio = width / height;
        }
      },
    })
  }
}
