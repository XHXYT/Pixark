import { PixivImageComponent } from "../../components/PixivImage";
import { PixState } from "../../entryability/AppState";
import { SegmentButtonV2Items, TabSegmentButtonV2 } from '@kit.ArkUI';
import { UserDetailViewModel } from "../../viewmodel/UserDetailViewModel";
import { UserDetailParams } from "../../common/entity/UserDetailEntity";
import { DetailPageParams } from "../../common/entity/DetailEntity"; // 用于跳转插画
import { WaterFlowView } from "../../components/WaterFlowView";
import { NovelListView } from "../../components/NovelListView";
import { NaviContainer } from "../../components/NaviContainer";
import { FrostedTopBar, frostedBarHeight } from "../../components/FrostedTopBar";
import { muteFilter } from "../../services/MuteFilter";
import { toastUtil } from "../../common/utils/ToastUtils";


@Builder
export function UserDetailBuilder(name: string, param: Object) {
  UserDetail()
}


@ComponentV2
struct UserDetail {

  @Local scroller: Scroller = new Scroller();
  @Local uDV: UserDetailViewModel =  new UserDetailViewModel()
  @Local showMenu: boolean = false
  @Local userId: number = 0
  /** 该画师已被屏蔽（进入页面时检查） */
  @Local userMuted: boolean = false
  /** 本次浏览中暂时查看被屏蔽画师 */
  @Local tempViewMuted: boolean = false

  private pageStack: NavPathStack = new NavPathStack()

  private tabItems: SegmentButtonV2Items = new SegmentButtonV2Items([
    { text: $r('app.string.works') },
    { text: $r('app.string.collection') },
    { text: $r('app.string.details') },
  ]);

  build() {
    NaviContainer({
      hideTitleBar: true,
      onReady: (ctx: NavDestinationContext) => {
        this.pageStack = ctx.pathStack
        const params: UserDetailParams = ctx?.pathInfo?.param as UserDetailParams
        this.userId = params.id
        // 进入画师主页前检查屏蔽状态
        this.userMuted = !!muteFilter.checkUser(params.id)
        this.tempViewMuted = false
        this.uDV.onReady(ctx, params)
      },
      onBackPressed: () => {
        return false
      },
      showMenu: this.showMenu,
      menusBuilder: () => { this.UserMenu() },
      content: () => { this.PageContent() }
    })
  }

  /** 页面主体 + 磨砂顶栏：背景/头部内容从栏下穿过，滚动时沉浸 */
  @Builder
  PageContent() {
    Stack() {
      if (this.userMuted && !this.tempViewMuted) {
        this.MuteOverlay()
      } else {
        this.Content()
      }
      FrostedTopBar({
        title: this.uDV.userData?.user.name || this.uDV.preUserData?.name || String(this.userId),
        showMenuButton: true,
        onMenu: () => {
          this.showMenu = !this.showMenu
        },
        onBack: () => {
          this.pageStack.pop()
        }
      })
        .width('100%')
        .position({ x: 0, y: 0 })
    }
    .width('100%').height('100%')
  }

  // 屏蔽菜单
  @Builder
  UserMenu() {
    Menu() {
      MenuItem({ content: $r('app.string.mute_this_artist') })
        .onClick(() => {
          this.showMenu = false
          this.muteThisArtist()
        })
      MenuItem({ content: $r('app.string.mute_settings') })
        .onClick(() => {
          this.showMenu = false
          PixState.pushPage('mute_settings', null, true)
        })
    }
  }

  /** 屏蔽当前画师（当前页保持可见） */
  private muteThisArtist(): void {
    if (!this.userId) {
      return
    }
    const name = this.uDV.userData?.user.name || this.uDV.preUserData?.name || ''
    muteFilter.addRule('user', String(this.userId), name).then((ok: boolean) => {
      toastUtil.showToast({ message: ok ? $r('app.string.mute_added') : $r('app.string.mute_add_failed') })
    })
  }

  /** 被屏蔽画师的拦截页 */
  @Builder
  MuteOverlay() {
    Column({ space: 16 }) {
      SymbolGlyph($r('sys.symbol.eye_slash'))
        .fontSize(64)
        .fontColor([$r('sys.color.font_tertiary')])
      Text($r('app.string.mute_blocked_user'))
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
      Text(this.uDV.userData?.user.name || this.uDV.preUserData?.name || String(this.userId))
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
      Row({ space: 12 }) {
        Button($r('app.string.mute_temp_view'))
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .fontColor($r('sys.color.font_primary'))
          .onClick(() => {
            this.tempViewMuted = true
          })
        Button($r('app.string.mute_unblock'))
          .backgroundColor(PixState.currentThemeColor)
          .onClick(() => {
            muteFilter.removeRule('user', String(this.userId)).then(() => {
              this.userMuted = false
              toastUtil.showToast({ message: $r('app.string.mute_removed') })
            })
          })
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('sys.color.background_primary'))
  }

  @Builder
  Content() {
    // 主内容滚动区域：hero 从屏幕顶端开始，背景蔓延到磨砂顶栏后
    List() {
      // 沉浸式头部 & 用户信息
      ListItem() {
        this.UserHeader()
      }
      // 作品 收藏 详情分段按钮：独立成 ListItem，随头部一起滚走
      ListItem() {
        Column() {
          Row() {
            TabSegmentButtonV2({
              items: this.tabItems,
              selectedIndex: this.uDV.tabIndex,
              onItemClicked: (tab) => {
                this.uDV.handleTabChange(tab)
              }
            })
          }
          .width('100%')
          .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })

          // 作品页签下的类型筛选：插画 / 漫画 / 小说（pixiv 接口各自独立查询）
          if (this.uDV.tabIndex === 0) {
            Row({ space: 8 }) {
              this.WorksTypePill($r('app.string.illust'), 'illust')
              this.WorksTypePill($r('app.string.manga'), 'manga')
              this.WorksTypePill($r('app.string.novel'), 'novel')
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
            .margin({ top: 10 })
          }
        }
        .width('100%')
        .margin({ top: 20, bottom: 10 })
      }
      // 内容区域
      ListItem() {
        if (this.uDV.tabIndex === 0 && this.uDV.worksType === 'novel') {
          // 作品 - 小说：封面行列表
          NovelListView({
            novelList: this.uDV.userNovels,
            nestedScroll: this.uDV.nestedScrollOptions,
            onReachEnd: () => {
              this.uDV.loadMoreCurrentData()
            }
          })
        } else if (this.uDV.tabIndex === 0 || this.uDV.tabIndex === 1) {
          // 作品 / 收藏：PARENT_FIRST 下外层先滚走头部和按钮，瀑布流才内部滚动，
          // 底部避让由 WaterFlowView 内部的 contentEndOffset 负责
          WaterFlowView({
            nestedScroll: this.uDV.nestedScrollOptions,
            clipContent: false,
            illustList: this.uDV.currentIllustList,
            onCardClick: (illust) => {
              this.uDV.handleIllustClick(illust)
            },
            onReachEnd: () => {
              this.uDV.loadMoreCurrentData()
            }
          })
        } else {
          // 详细信息：底部避让由外层 List 的 contentEndOffset 负责
          this.UserDetailList()
        }
      }
    }
    .backgroundColor($r('sys.color.background_primary'))
    .edgeEffect(EdgeEffect.Spring)
    // 底部避让：外层统一负责（同 Rank 页）；内层瀑布流自带的 bottomRectOffset 只在内容真正见底时叠加
    .contentEndOffset(PixState.bottomRectHeight)
    .width('100%').height('100%')
    .align(Alignment.TopStart)
    .scrollBar(BarState.Off)
  }

  /** 作品类型筛选胶囊（插画/漫画/小说） */
  @Builder
  WorksTypePill(label: ResourceStr, type: 'illust' | 'manga' | 'novel') {
    Text(label)
      .fontSize(13)
      .fontWeight(this.uDV.worksType === type ? FontWeight.Bold : FontWeight.Normal)
      .fontColor(this.uDV.worksType === type ? Color.White : $r('sys.color.font_secondary'))
      .padding({ left: 14, right: 14, top: 6, bottom: 6 })
      .borderRadius(16)
      .backgroundColor(this.uDV.worksType === type ? PixState.currentThemeColor : $r('sys.color.comp_background_tertiary'))
      .onClick(() => {
        this.uDV.switchWorksType(type)
      })
  }

  @Builder
  UserHeader() {
    Column() {
      // 沉浸式头部：横幅模糊铺满 + 压暗，从头像到 ID 叠加其上，背景蔓延到磨砂顶栏后
      Stack() {
        if (this.uDV.userData?.profile?.background_image_url) {
          // 背景层：横幅图同图弱模糊铺满，保留横幅内容可辨识
          PixivImageComponent({
            imageUrl: this.uDV.userData.profile.background_image_url,
            imageObjectFit: ImageFit.Cover,
            imageBorder: { radius: 0 }
          })
            .width('100%').height('100%')
            .blur(12)
        } else if (this.uDV.userData?.user.profile_image_urls.medium || this.uDV.preUserData?.profile_image_urls.medium) {
          // 无背景图：头像放大铺满做氛围底色（小图放大有伪影，强模糊抹平）
          PixivImageComponent({
            imageUrl: this.uDV.userData?.user.profile_image_urls.medium || this.uDV.preUserData?.profile_image_urls.medium || '',
            imageObjectFit: ImageFit.Cover,
            imageBorder: { radius: 0 }
          })
            .width('100%').height('100%')
            .blur(40)
        } else {
          // 无背景图也无头像（加载中）：主题色打底
          Column()
            .width('100%').height('100%')
            .backgroundColor(PixState.currentThemeColor)
        }
        // 轻压暗层：保证前景头像与白字可读，又不掩盖用户横幅
        Column()
          .width('100%').height('100%')
          .backgroundColor('#33000000')
        // 前景：头像 + 名字 + ID（白字，避开磨砂顶栏）
        Column({ space: 8 }) {
          PixivImageComponent({
            imageUrl: this.uDV.userData?.user.profile_image_urls.medium || this.uDV.preUserData?.profile_image_urls.medium || '',
            imageObjectFit: ImageFit.Cover,
            imageWidth: 96, imageHeight: 96,
            imageBorder: { radius: 48 }
          })
            .width(96).height(96)
            .border({ width: 2, color: '#80FFFFFF' })
            .shadow({ radius: 16, color: '#66000000', offsetX: 0, offsetY: 4 })
          Text(this.uDV.userData?.user.name || this.uDV.preUserData?.name || '')
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .textShadow({ radius: 4, color: '#99000000' })
          Text(`ID: ${this.uDV.userData?.user.id || this.uDV.preUserData?.id || ''}`)
            .fontSize(12)
            .fontColor('#B3FFFFFF')
            .textShadow({ radius: 2, color: '#99000000' })
        }
        .width('100%').height('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: frostedBarHeight(), bottom: 24 })
      }
      .width('100%')
      .height(320)

      // hero 下方信息区
      Column({ space: 12 }) {
        // 关注按钮
        Button(this.uDV.isFollow ? $r('app.string.unfollow') : $r('app.string.follow'))
          .backgroundColor(this.uDV.isFollow ? $r('sys.color.comp_background_list_card') : PixState.currentThemeColor)
          .fontColor(this.uDV.isFollow ? $r('sys.color.font_primary') : Color.White)
          .padding({ left: 20, right: 20 })
          .type(ButtonType.Normal)
          .fontSize(14)
          .height(36)
          .borderRadius(18)
          .onClick(() => {
            this.uDV.followOrCancel()
          })
        // 简介
        Text(this.uDV.userData?.user.comment || (this.uDV.isDetailLoading ? $r('app.string.loading_info') : $r('app.string.no_comment')))
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 4 })
        // 统计数据
        Row() {
          Column({ space: 4 }) {
            Text($r('app.string.follow'))
              .fontSize(12)
              .fontColor($r('sys.color.font_tertiary'))
            Text(`${this.uDV.userData?.profile?.total_follow_users ?? '--'}`)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
          }
          .layoutWeight(1)
          Column({ space: 4 }) {
            Text($r('app.string.works'))
              .fontSize(12)
              .fontColor($r('sys.color.font_tertiary'))
            Text(`${this.uDV.userData?.profile?.total_illusts ?? '--'}`)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
          }
          .layoutWeight(1)
          Column({ space: 4 }) {
            Text($r('app.string.collection'))
              .fontSize(12)
              .fontColor($r('sys.color.font_tertiary'))
            Text(`${this.uDV.userData?.profile?.total_illust_bookmarks_public ?? '--'}`)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
          }
          .layoutWeight(1)
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue, top: 16, bottom: 4 })
    }
    .width('100%')
  }

  @Builder
  UserDetailList() {
    List({ space: 1 }) {
      // 简介
      ListItem() {
        this.InfoRow($r('app.string.comment'), this.uDV.userData?.user.comment || '~')
      }
      ListItem() {
        this.InfoRow('ID', `${this.uDV.userData?.user?.id}` || $r('app.string.unknown'))
      }
      ListItem() {
        this.InfoRow($r('app.string.created_date'), this.uDV.userData?.user?.created_date || $r('app.string.unknown'))
      }
      ListItem() {
        this.InfoRow($r('app.string.gender'), this.uDV.userData?.profile?.gender || $r('app.string.unknown'))
      }
      ListItem() {
        this.InfoRow($r('app.string.region'), this.uDV.userData?.profile?.region || $r('app.string.unknown'))
      }
      // 生日
      if (this.uDV.userData?.profile?.birth) {
        ListItem() {
          this.InfoRow($r('app.string.birthday'), this.uDV.userData.profile.birth)
        }
      }
      // 个人网站
      if (this.uDV.userData?.profile?.webpage) {
        ListItem() {
          this.InfoRow($r('app.string.website'), this.uDV.userData.profile.webpage)
        }
      }
      // Twitter (品牌名通常不翻译，或者你可以加个 "Twitter" 的 key)
      if (this.uDV.userData?.profile?.twitter_account) {
        ListItem() {
          this.InfoRow('Twitter', this.uDV.userData.profile.twitter_account)
        }
      }
      // 工作区 PC
      if (this.uDV.userData?.workspace?.pc) {
        ListItem() {
          this.InfoRow($r('app.string.pc_model'), this.uDV.userData.workspace.pc)
        }
      }
      // 显示器
      if (this.uDV.userData?.workspace?.monitor) {
        ListItem() {
          this.InfoRow($r('app.string.monitor'), this.uDV.userData.workspace.monitor)
        }
      }
      // 绘图软件
      if (this.uDV.userData?.workspace?.tool) {
        ListItem() {
          this.InfoRow($r('app.string.tool'), this.uDV.userData.workspace.tool)
        }
      }
      // 数位板
      if (this.uDV.userData?.workspace?.tablet) {
        ListItem() {
          this.InfoRow($r('app.string.tablet'), this.uDV.userData.workspace.tablet)
        }
      }

    }
    .width('100%')
    .borderRadius(12)
    .margin({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
  }

  @Builder
  InfoRow(title: ResourceStr, value: ResourceStr) {
    Row() {
      Text(title)
        .fontColor($r('sys.color.font_tertiary'))
        .fontSize(14)
        .width(100)
      Text(value)
        .fontColor($r('sys.color.font_primary'))
        .fontSize(14)
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
  }

}
