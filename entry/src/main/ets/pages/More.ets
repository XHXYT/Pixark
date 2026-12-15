import { moreVM } from '../viewmodel/MoreViewModel';
import { PixivImageComponent } from '../components/PixivImage';
import { PixState } from '../entryability/AppState';
import { toastUtil } from '../common/utils/ToastUtils';
import { CustomItemInfo, ItemActionType,
  ItemGroupData,
  makeItemGroups } from '../common/entity/CusItemInfo';
import { UserDetailParams } from '../common/entity/UserDetailEntity';
import { maskEmail } from '../common/utils/MaskEmail';
import { CustomListItem } from '../components/CusItemBuilder';
import { appSettings, AppMode, UISettings } from '../common/entity/SettingsModel';
import { CustomContentDialog } from '@kit.ArkUI';
import { ButtonOptions } from '@ohos.arkui.advanced.Dialog';


@ComponentV2
export struct More {

  private pageStack: NavPathStack = new NavPathStack()

  // 退出登录弹窗：是否保留账号记录（默认保留，登录页可快速登录）
  @Local keepAccountRecord: boolean = true
  @Local logoutDialogController: CustomDialogController | undefined

  private get itemList(): CustomItemInfo[] {
    return [
      // 账户
      new CustomItemInfo({ id: 'account', title: $r('app.string.account'), type: ItemActionType.GROUP }),
      // 账户信息
      new CustomItemInfo({
        symbol: $r('sys.symbol.person_crop_circle_fill'),
        title: $r('app.string.account_info'),
        type: ItemActionType.ROUTER_BLANK,
        id: 'account_info',
        onChange: () => {
          this.pushTo('account_info')
        }
      }),
      // 数据
      new CustomItemInfo({ id: 'data', title: $r('app.string.data'), type: ItemActionType.GROUP }),
      // 历史记录
      new CustomItemInfo({
        symbol: $r('sys.symbol.arrow_counterclockwise_clock'),
        title: $r('app.string.history'),
        type: ItemActionType.ROUTER_BLANK,
        id: 'illust_history',
        onChange: () => {
          this.pushTo('illust_history')
        }
      }),
      // 偏好设置
      new CustomItemInfo({
        symbol: $r('sys.symbol.gearshape'),
        title: $r('app.string.preference'),
        type: ItemActionType.ROUTER_BLANK,
        id: 'settings',
        onChange: () => {
          this.pushTo('user_settings')
        }
      }),
      // 屏蔽设定
      new CustomItemInfo({
        symbol: $r('sys.symbol.eye_slash'),
        title: $r('app.string.mute_settings'),
        type: ItemActionType.ROUTER_BLANK,
        id: 'mute_settings',
        onChange: () => {
          this.pushTo('mute_settings')
        }
      }),
      // 收藏标签
      new CustomItemInfo({
        symbol: $r('sys.symbol.bookmark'),
        title: $r('app.string.book_tags'),
        type: ItemActionType.ROUTER_BLANK,
        id: 'book_tags',
        onChange: () => {
          this.pushTo('book_tags')
        }
      }),
      // 小说追更（仅小说模式显示）
      ...(appSettings.app_mode === AppMode.NOVEL ? [new CustomItemInfo({
        symbol: $r('sys.symbol.book'),
        title: $r('app.string.novel_watch'),
        type: ItemActionType.ROUTER_BLANK,
        id: 'novel_watch',
        onChange: () => {
          this.pushTo('novel_watch')
        }
      })] : []),
      // 下载管理
      new CustomItemInfo({
        symbol: $r('sys.symbol.arrow_down_circle'),
        title: $r('app.string.download_manage'),
        type: ItemActionType.ROUTER_BLANK,
        id: 'download_manager',
        onChange: () => {
          this.pushTo('download_manager');
        }
      }),
      // 应用数据
      new CustomItemInfo({
        symbol: $r('sys.symbol.folder_circle'),
        title: $r('app.string.app_data'),
        type: ItemActionType.ROUTER_BLANK,
        id: 'app_data',
        onChange: () => {
          this.pushTo('app_data');
        }
      }),
      // 功能
      new CustomItemInfo({ id: 'function', title: $r('app.string.function'), type: ItemActionType.GROUP }),
      // 模式快速切换：显示当前模式之外的另外两个（插画 / 小说 / FANBOX 三选一互切）
      ...(appSettings.app_mode === AppMode.FANBOX ? [
        // FANBOX 模式下：插画 / 小说
        new CustomItemInfo({
          symbol: $r('sys.symbol.bookmark_picture'),
          title: $r('app.string.illust'),
          type: ItemActionType.ROUTER_BLANK,
          id: 'illust_mode',
          onChange: () => {
            moreVM.switchToAppMode(AppMode.ILLUST)
          }
        }),
        new CustomItemInfo({
          symbol: $r('sys.symbol.list_book'),
          title: $r('app.string.novel'),
          type: ItemActionType.ROUTER_BLANK,
          id: 'novel_mode',
          onChange: () => {
            moreVM.switchToAppMode(AppMode.NOVEL)
          }
        })
      ] : [
        // 插画/小说模式下：另一个内容模式 + FANBOX
        new CustomItemInfo({
          symbol: appSettings.app_mode !== AppMode.NOVEL ? $r('sys.symbol.list_book') : $r('sys.symbol.bookmark_picture'),
          title: appSettings.app_mode === AppMode.NOVEL ? $r('app.string.illust') : $r('app.string.novel'),
          type: ItemActionType.ROUTER_BLANK,
          id: 'novel_mode',
          onChange: () => {
            moreVM.switchToAppMode(appSettings.app_mode === AppMode.NOVEL ? AppMode.ILLUST : AppMode.NOVEL)
          }
        }),
        new CustomItemInfo({
          symbol: $r('sys.symbol.heart'),
          title: $r('app.string.fanbox_mode_name'),
          type: ItemActionType.ROUTER_BLANK,
          id: 'fanbox_mode',
          onChange: () => {
            moreVM.switchToAppMode(AppMode.FANBOX)
          }
        })
      ]),
      // 漫画
      new CustomItemInfo({
        symbol: $r('sys.symbol.bookmark_book_closed'),
        title: $r('app.string.manga'),
        type: ItemActionType.ROUTER_BLANK,
        id: 'manga',
        onChange: () => {
          this.pushTo('manga')
        }
      }),
      // FANBOX 验证（登录 FANBOX，获取 FANBOXSESSID cookie）——暂时用不上
      // new CustomItemInfo({
      //   symbol: $r('sys.symbol.heart'),
      //   title: 'FANBOX 验证',
      //   type: ItemActionType.ROUTER_BLANK,
      //   id: 'fanbox_verify',
      //   onChange: () => {
      //     this.pushTo('fanbox_login')
      //   }
      // }),
      // 关于
      new CustomItemInfo({ id: 'about', title: $r('app.string.about'), type: ItemActionType.GROUP }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.info_circle'),
        title:$r('app.string.about'),
        type: ItemActionType.ROUTER_BLANK,
        id: 'about',
        onChange: () => {
          this.pushTo('about');
        }
      }),
      new CustomItemInfo({
        id: 'other_1',
        title: '',
        type: ItemActionType.GROUP
      }),
      // 退出登录
      new CustomItemInfo({
        symbol: $r('sys.symbol.arrow_left_circle'),
        title:$r('app.string.logout'),
        type: ItemActionType.ROUTER_BLANK,
        id: 'exit_account',
        onChange: () => {
          this.showLogoutDialog()
        },
        isDanger: true
      }),
    ];
  }

  build() {
    if (PixState.widthBp > 1) {
      Navigation(this.pageStack) {
        this.Content()
      }
      .size({ width: '100%', height: '100%' })
      .navBarWidth(300)
      .hideTitleBar(true)
      .hideToolBar(true)
    } else {
      this.Content()
    }
  }
  
  @Builder
  Content() {
    Column({ space: 20 }) {
      // 用户信息卡片
      this.UserProfileHeader()
      // 功能列表
      List({ space: 12 }) {
        ForEach(makeItemGroups(this.itemList), (group: ItemGroupData) => {
          ListItemGroup({
            // 如果分组项有 title 则渲染头部，否则不渲染
            header: group.group?.title ? this.GroupHeader(group.group.title) : undefined
          }) {
            ForEach(group.items, (item: CustomItemInfo) => {
              ListItem() {
                CustomListItem({
                  item: item,
                  itemPadding: { left: 6, bottom: 8, top: 8 }
                })
              }
            })
          }
        })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .backgroundColor(Color.Transparent)
      .contentEndOffset(PixState.tabBarEndOffset)
    }
    .width('100%')
    .backgroundColor($r('sys.color.background_primary'))
    .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue, bottom: 40 })
    .onAppear(() => {
      if (PixState.widthBp >= 2) {
        this.pushTo('user_settings')
      }
    })
  }

  @Builder
  UserProfileHeader() {
    Row({ space: 16 }) {
      // 头像
      Stack() {
        PixivImageComponent({
          imageUrl: moreVM.avatarUrl,
          imageWidth: 64,
          imageHeight: 64,
          imageBorder: { radius: 32 } // 圆形
        })
          .hitTestBehavior(HitTestMode.Block)
          .onClick(() => {
            if (moreVM.currentUser) {
              const params: UserDetailParams = { id: moreVM.currentUser.id };
              this.pushTo('user_detail', params)
            } else {
              toastUtil.showToast({ message: '请先登录' });
            }
          })
        // 如果未登录，画个半透明遮罩提示点击
        if (!moreVM.isLogin) {
          Text($r('app.string.login'))
            .fontColor(Color.White)
            .fontSize(14)
        }
      }
      // 信息
      Column({ space: 4 }) {
        Text(moreVM.displayName)
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
        if (moreVM.isLogin) {
          Row({ space: 5 }) {
            Text(moreVM.emailPrivacy ? maskEmail(moreVM.email) : moreVM.email)
              // 不得不说，自带的隐私属性真用不来
              .fontColor($r('sys.color.font_tertiary'))
              .fontSize(14)
              .opacity(0.8)
            Text(!moreVM.emailPrivacy ? $r('app.string.hide') : $r('app.string.show'))
              .fontSize(14)
              .fontColor(PixState.currentThemeColor)
              .onClick(() => {
                moreVM.emailPrivacy = !moreVM.emailPrivacy
              })
          }
        } else {
          Text('点击登录账号')
            .fontSize(14)
            .fontColor($r('sys.color.font_secondary'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      Blank()
      if (moreVM.isLogin && PixState.widthBp < 2) {
        SymbolGlyph($r('sys.symbol.chevron_forward'))
          .fontSize(18)
          .fontColor([$r('sys.color.font_tertiary')])
      }
    }
    .margin({ top: 10 })
    .borderRadius(16)
    .width('100%')
    .padding(20)
    .shadow({
      radius: 10,
      color: '#1A000000',
      offsetY: 2
    })
    .onClick(() => {
      this.pushTo('user_accounts')
    })
  }

  @Builder
  GroupHeader(title: ResourceStr) {
    Text(title)
      .fontSize(14)
      .width('100%')
      .padding({ left: 2 })
      .fontColor($r('sys.color.font_secondary'))
  }

  // 退出登录确认弹窗（含"保存账号记录"勾选，默认勾选；PC/自由窗口用窗口内 CustomContentDialog）
  showLogoutDialog() {
    const buttons: ButtonOptions[] = [
      {
        value: $r('app.string.cancel'),
        buttonStyle: ButtonStyleMode.TEXTUAL,
        action: () => {
          this.logoutDialogController?.close();
        }
      },
      {
        value: $r('app.string.exit'),
        buttonStyle: ButtonStyleMode.TEXTUAL,
        fontColor: $r('sys.color.ohos_id_color_warning'),
        action: () => {
          this.logoutDialogController?.close();
          moreVM.handleLogout(this.keepAccountRecord);
        }
      }
    ];
    this.logoutDialogController = new CustomDialogController({
      builder: CustomContentDialog({
        primaryTitle: $r('app.string.tips'),
        secondaryTitle: $r('app.string.confirm_logout'),
        contentBuilder: (): void => {
          this.LogoutDialogContent()
        },
        buttons: buttons,
        contentAreaPadding: { top: 15, bottom: 15, left: 24, right: 24 },
        themeColorMode: UISettings.color_mode + 1
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      cornerRadius: 32
    });
    this.logoutDialogController.open();
  }

  // 退出登录弹窗内容：账号记录保留勾选
  @Builder
  LogoutDialogContent() {
    Row({ space: 8 }) {
      Checkbox()
        .select(this.keepAccountRecord)
        .selectedColor(PixState.currentThemeColor)
        .onChange((value: boolean) => {
          this.keepAccountRecord = value;
        })
      Text($r('app.string.keep_account_record'))
        .fontSize(14)
        .fontColor($r('sys.color.font_secondary'))
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
  }

  pushTo(name: string, params?: UserDetailParams) {
    if (PixState.widthBp > 1) {
      this.pageStack.replacePathByName(name, params, true);
    } else {
      // 全屏路由
      PixState.pushPage(name, params, true);
    }
  }

}
