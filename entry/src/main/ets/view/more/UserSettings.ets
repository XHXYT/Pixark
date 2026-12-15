import { FunctionConstants } from "../../common/constants/FunctionConstants"
import { CustomItemInfo, ItemActionType,
  ItemGroupData,
  makeItemGroups,
  MenuOption } from "../../common/entity/CusItemInfo"
import { appSettings, UISettings } from "../../common/entity/SettingsModel"
import { ColorUtils } from "../../common/utils/ColorUtils"
import { SettingsUtils } from "../../common/utils/SettingsUtils"
import { toastUtil } from "../../common/utils/ToastUtils"
import { CustomListItem } from "../../components/CusItemBuilder"
import { ContinuationUtil } from "../../common/utils/ContinuationUtil"
import { accountSync } from "../../services/AccountSync"
import { NaviContainer, SheetRouteParam } from "../../components/NaviContainer"
import { PixState } from "../../entryability/AppState"
import { HSBColorPicker, HSBColorPickerLayout, formatHex } from '@keke/color-picker'
import { ConfigurationConstant } from '@kit.AbilityKit'

/** 主题色预设色板（半模态页展示，点按即选并实时应用，#AARRGGBB 大写格式；首位为系统默认强调色） */
const PRESET_THEME_COLORS: string[] = [
  '#FF3E68F4', '#FF0096FA', '#FF007DFF', '#FF7C4DFF', '#FFE93BF4',
  '#FFFF4D8F', '#FFEB4827', '#FFFA7105', '#FF34C759', '#FF00B8D9'
]

/**
 * 归一化颜色值为取色器原生的大写 #AARRGGBB（兼容 3/6/8 位与旧存量格式）
 */
function toPickerHex(value: string): string {
  try {
    const formatted = formatHex(value)
    const alphaHex = Math.round(formatted[1] * 255).toString(16).padStart(2, '0')
    return `#${alphaHex}${formatted[0].substring(1)}`.toUpperCase()
  } catch {
    return ''
  }
}


@Builder
export function UserSettingsBuilder() {
  UserSettings()
}

@ComponentV2
export struct UserSettings {
  /** 嵌入半模态（登录页设置）时隐藏内部标题栏，由外层 sheet 标题承担 */
  @Param hideTitleBar: boolean = false
  private pageStack: NavPathStack = new NavPathStack()
  /** 主题色半模态页开关 */
  @Local showThemeSheet: boolean = false
  /** 取色器初始色（半模态打开时回填，避免拖动过程中回写引发抖动） */
  @Local themePickerInitial: string = '#FF3E68F4'
  /** 当前选中的主题色（空串表示跟随系统默认，展示用 #AARRGGBB 大写） */
  @Local pickedThemeColor: string = '#FF3E68F4'
  /** 拖动取色时待持久化的颜色 */
  private pendingThemeColor: string = ''
  /** 拖动取色的防抖持久化定时器 id（-1 表示无待落盘变更） */
  private persistTimer: number = -1

  private get itemList(): CustomItemInfo[] {
    return [
      // 通用设置
      new CustomItemInfo({ id: 'general', title: $r('app.string.general_settings'), type: ItemActionType.GROUP }),
      new CustomItemInfo({
        symbol: UISettings.color_mode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT ? $r('sys.symbol.sun_circle')
          : UISettings.color_mode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK ? $r('sys.symbol.sleep')
          : $r('sys.symbol.character_arrow_clockwise'),
        title: $r('app.string.color_mode'),
        type: ItemActionType.MENU,
        id: 'color_mode',
        value: UISettings.color_mode.toString(), // 默认跟随系统
        menuOptions: [
          new MenuOption('1', $r('app.string.light_mode')),
          new MenuOption('0', $r('app.string.dark_mode')),
          new MenuOption('-1', $r('app.string.follow_system'))
        ],
        onChange: (value) => {
          UISettings.color_mode = Number(value)
          SettingsUtils.setColorMode()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.Language_arrow_2_circlepath'),
        title: $r('app.string.language'),
        type: ItemActionType.MENU,
        id: 'language',
        value: UISettings.language,
        menuOptions: [
          new MenuOption('zh-CN', $r('app.string.zh_cn')),
          new MenuOption('en', 'English'),
          new MenuOption('ja', '日本語')
        ],
        onChange: (value) => {
          UISettings.language = value as string
          SettingsUtils.setLanguage()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.paintpalette_fill'),
        title: $r('app.string.theme_color'),
        subtitle: $r('app.string.theme_color_sub'),
        type: ItemActionType.ROUTER,
        id: 'theme_color',
        value: UISettings.theme_color,
        iconColor: UISettings.theme_color.length > 0 ? UISettings.theme_color : $r('sys.color.icon_emphasize'),
        onChange: () => {
          this.openThemeSheet()
        }
      }),
      // 网络
      new CustomItemInfo({
        symbol: $r('sys.symbol.link'),
        title: '网络',
        subtitle: '连接模式 / 图床源 / hosts',
        type: ItemActionType.ROUTER,
        id: 'network_settings',
        onChange: () => {
          this.pushTo('network_settings')
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.arrow_2_circlepath'),
        title: $r('app.string.app_continuation'),
        subtitle: $r('app.string.app_continuation_sub'),
        type: ItemActionType.TOGGLE,
        id: 'app_continuation',
        value: appSettings.app_continuation,
        onChange: (value) => {
          appSettings.app_continuation = value as boolean
          appSettings.save()
          ContinuationUtil.refreshContinueState()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.dot_radiowaves_left_and_right'),
        title: $r('app.string.account_sync'),
        subtitle: $r('app.string.account_sync_sub'),
        type: ItemActionType.TOGGLE,
        id: 'account_sync',
        value: appSettings.account_sync,
        onChange: (value) => {
          appSettings.account_sync = value as boolean
          appSettings.save()
          if (appSettings.account_sync) {
            accountSync.onEnabled()
          }
        }
      }),
      // 浏览与展示
      new CustomItemInfo({ id: 'display', title: $r('app.string.browse_and_show'), type: ItemActionType.GROUP }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.doc_plaintext_fill'),
        title: $r('app.string.image_preview_quality'),
        type: ItemActionType.MENU,
        id: 'image_preview_quality',
        value:  appSettings.image_preview_quality,
        menuOptions: FunctionConstants.IMAGE_QUALITY_MENU,
        onChange: (value) => {
          appSettings.image_preview_quality = value as string
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.picture_fill'),
        title: $r('app.string.image_detail_quality'),
        type: ItemActionType.MENU,
        id: 'image_detail_quality',
        value: appSettings.image_detail_quality,
        menuOptions: FunctionConstants.IMAGE_QUALITY_MENU,
        onChange: (value) => {
          appSettings.image_detail_quality = value as string
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.fullscreen'),
        title: $r('app.string.image_view_quality'),
        type: ItemActionType.MENU,
        id: 'image_view_quality',
        value: appSettings.image_view_quality,
        menuOptions: FunctionConstants.IMAGE_QUALITY_MENU,
        onChange: (value) => {
          appSettings.image_view_quality = value as string
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.heart_house_fill'),
        title: $r('app.string.main_show'),
        type: ItemActionType.MENU,
        id: 'main_show',
        value: UISettings.main_show,
        menuOptions: [
          new MenuOption('0', $r('app.string.home'), $r('sys.symbol.house')),
          new MenuOption('1', $r('app.string.rank'), $r('sys.symbol.ranking_badge_bolt')),
          new MenuOption('2', $r('app.string.favorite'), $r('sys.symbol.heart')),
          new MenuOption('3', $r('app.string.search'), $r('sys.symbol.curve_magnifyingglass')),
          new MenuOption('4', $r('app.string.more'), $r('sys.symbol.square_grid_2x2'))
        ],
        onChange: (value) => {
          UISettings.main_show = value as string
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.camera_macro_slash_circle'),
        title: '不可以瑟瑟',
        type: ItemActionType.TOGGLE,
        id: 'no_H',
        value: !appSettings.show_H,
        onChange: (value) => {
          if (value) {
            toastUtil.showToast({ message: '不可以瑟瑟哦' })
          } else {
            toastUtil.showToast({ message: '可以瑟瑟' })
          };
          appSettings.show_H = !value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.square_and_square'),
        title: $r('app.string.swiper_browsing'),
        type: ItemActionType.TOGGLE,
        id: 'swiper_browsing',
        value: appSettings.swiper_browsing,
        onChange: (value) => {
          appSettings.swiper_browsing = value as boolean
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.shuffle'),
        title: $r('app.string.fanbox_home_shuffle'),
        subtitle: $r('app.string.fanbox_home_shuffle_sub'),
        type: ItemActionType.TOGGLE,
        id: 'fanbox_home_shuffle',
        value: appSettings.fanbox_home_shuffle,
        onChange: (value) => {
          appSettings.fanbox_home_shuffle = value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.ai_edit'),
        title: $r('app.string.display_ai_tag'),
        type: ItemActionType.TOGGLE,
        id: 'sign_ai',
        value: appSettings.show_ai_sign,
        onChange: (value) => {
          appSettings.show_ai_sign = value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.text_below_photo_rectangle_portrait'),
        title: $r('app.string.show_illust_title'),
        type: ItemActionType.TOGGLE,
        id: 'show_illust_title',
        value: appSettings.show_illust_title,
        onChange: (value) => {
          appSettings.show_illust_title = value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.translate'),
        title: $r('app.string.show_tag_translation'),
        type: ItemActionType.TOGGLE,
        id: 'show_tag_translation',
        value: appSettings.show_tag_translation,
        onChange: (value) => {
          appSettings.show_tag_translation = value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.globe_badge_heart'),
        title: $r('app.string.image_search_webview_mode'),
        subtitle: $r('app.string.image_search_webview_mode_sub'),
        type: ItemActionType.TOGGLE,
        id: 'use_saucenao_webview',
        value: appSettings.use_saucenao_webview,
        onChange: (value) => {
          appSettings.use_saucenao_webview = value as boolean
          appSettings.save()
        }
      }),
      // 个人偏好
      new CustomItemInfo({ id: 'download', title: $r('app.string.personal_preference'), type: ItemActionType.GROUP }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.arrow_down_layer'),
        title: $r('app.string.the_number_of_downloads'),
        type: ItemActionType.MENU,
        id: 'max_download_count',
        value: appSettings.max_download_count,
        menuOptions: [
          new MenuOption('3', '3'),
          new MenuOption('5', '5'),
          new MenuOption('10', '10')
        ],
        onChange: (value) => {
          appSettings.max_download_count = value.toString()
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.AI_typeset'),
        title: $r('app.string.share_format'),
        type: ItemActionType.ROUTER,
        id: 'share_format',
        onChange: () => {
          this.pushTo('share_format')
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.doc_text'),
        title: $r('app.string.file_save_format'),
        subtitle: appSettings.file_name,
        type: ItemActionType.ROUTER,
        id: 'file_save_format',
        onChange: () => {
          this.pushTo('file_save_format')
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.person_badge_heart_fill'),
        title: $r('app.string.follow_after_collecting'),
        type: ItemActionType.TOGGLE,
        id: 'follow_after_collecting',
        value: appSettings.follow_after_collecting,
        onChange: (value) => {
          appSettings.follow_after_collecting = value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.heart_square_stack_fill'),
        title: $r('app.string.private_collecting'),
        type: ItemActionType.TOGGLE,
        id: 'private_collecting',
        value: appSettings.private_collecting,
        onChange: (value) => {
          appSettings.private_collecting = value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.download_fill'),
        title: $r('app.string.download_after_collecting'),
        type: ItemActionType.TOGGLE,
        id: '',
        value: appSettings.download_after_collecting,
        onChange: (value) => {
          appSettings.download_after_collecting = value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.globe_badge_heart'),
        title: $r('app.string.collecting_when_download'),
        type: ItemActionType.TOGGLE,
        id: 'collecting_when_download',
        value: appSettings.collecting_when_download,
        onChange: (value) => {
          appSettings.collecting_when_download = value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.doc_plaintext'),
        title: $r('app.string.novel_export_format'),
        type: ItemActionType.MENU,
        id: 'novel_export_format',
        value: appSettings.novel_export_format,
        menuOptions: [
          new MenuOption('txt', $r('app.string.novel_export_txt')),
          new MenuOption('epub', $r('app.string.novel_export_epub')),
          new MenuOption('pdf', $r('app.string.novel_export_pdf')),
          new MenuOption('md', $r('app.string.novel_export_md'))
        ],
        onChange: (value) => {
          appSettings.novel_export_format = value as string
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.doc_text_badge_arrow_right'),
        title: $r('app.string.novel_auto_export'),
        subtitle: $r('app.string.novel_auto_export_sub'),
        type: ItemActionType.TOGGLE,
        id: 'novel_auto_export',
        value: appSettings.novel_auto_export,
        onChange: (value) => {
          appSettings.novel_auto_export = value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.share'),
        title: $r('app.string.fanbox_auto_export'),
        subtitle: $r('app.string.fanbox_auto_export_sub'),
        type: ItemActionType.TOGGLE,
        id: 'fanbox_auto_export',
        value: appSettings.fanbox_auto_export,
        onChange: (value) => {
          appSettings.fanbox_auto_export = value as boolean
          appSettings.save()
        }
      }),
    ]
  }

  build() {
    if (this.hideTitleBar) {
      // 嵌入半模态：不包 NaviContainer，内容背景透明透出半模态默认背板（随深浅色自适应）；
      // 自带 Navigation 路由栈，二级页（网络/保存格式等）在 sheet 内部打开
      Navigation(this.pageStack) {
        this.Content()
      }
      .mode(NavigationMode.Stack)
      .hideTitleBar(true)
      .width('100%')
      .height('100%')
    } else {
      NaviContainer({
        title: $r('app.string.preference'),
        content: () => {
          this.Content()
        },
        onReady: (ctx) => {
          this.pageStack = ctx.pathStack
        },
        onBackPressed: () => {
          return false
        },
        onNaviDisAppear: () => {}
      })
    }
  }

  @Builder
  Content() {
    Column() {
      List({ space: 16 }) {
        ForEach(makeItemGroups(this.itemList), (group: ItemGroupData) => {
          ListItemGroup({
            header: group.group?.title ? this.GroupHeader(group.group.title) : undefined
          }) {
            ForEach(group.items, (item: CustomItemInfo) => {
              ListItem() {
                CustomListItem({ item: item, itemPadding: { left: 16, right: 16, top: 12, bottom: 12 } })
              }
            })
          }
        })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .contentEndOffset(PixState.bottomRectHeight + (PixState.widthBp == 2 ? 56 : 0) || 28)
    }
    .width('100%')
    .height('100%')
    .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue})
    .bindSheet(this.showThemeSheet!!, this.ThemeSheetBuilder(), {
      height: 610,
      dragBar: true,
      showClose: true,
      preferType: SheetType.CENTER,
      title: { title: $r('app.string.theme_color') },
      onDisappear: () => {
        this.showThemeSheet = false
        this.flushPendingThemeColor()
      }
    })
  }

  /**
   * 主题色半模态页内容：取色器 + 预设色板 + 十六进制输入 + 恢复默认
   */
  @Builder
  ThemeSheetBuilder() {
    Column({ space: 12 }) {
      HSBColorPicker({
        color: this.themePickerInitial,
        layout: HSBColorPickerLayout.COLUMN,
        radius: 8,
        showAlpha: true,
        onChange: (value: string): void => {
          const normalized = toPickerHex(value)
          if (normalized.length > 0) {
            this.previewThemeColor(normalized)
          }
        }
      })
      .width('100%')
      .height(290)

      // 预设色板（选中项带光晕，样式对齐取色器内置预设）
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(PRESET_THEME_COLORS, (color: string) => {
          Stack() {
            Row()
              .width('100%')
              .height('100%')
              .backgroundColor(color)
          }
          .width(30)
          .height(30)
          .clip(true)
          .borderRadius(4)
          .margin({ top: 10, right: 10 })
          .shadow({ radius: this.pickedThemeColor === color ? 25 : 0, color: '#900f' })
          .onClick(() => {
            this.themePickerInitial = color
            this.applyThemeColorNow(color)
          })
        }, (color: string) => color)
      }
      .width('100%')

      TextInput({ text: this.pickedThemeColor, placeholder: '#AARRGGBB' })
        .width('100%')
        .height(40)
        .maxLength(9)
        .fontColor($r('sys.color.font_primary'))
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .borderRadius(8)
        .padding({ left: 12, right: 12 })
        .onChange((value: string) => {
          if (/^#[0-9a-fA-F]{8}$/.test(value)) {
            const normalized = value.toUpperCase()
            this.themePickerInitial = normalized
            this.applyThemeColorNow(normalized)
          }
        })

      Button($r('app.string.theme_color_reset'))
        .width('100%')
        .buttonStyle(ButtonStyleMode.NORMAL)
        .onClick(() => {
          this.resetThemeColor()
        })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 24 })
  }

  aboutToDisappear(): void {
    this.flushPendingThemeColor()
  }

  /**
   * 打开主题色半模态页，回填当前颜色（默认色时高亮默认蓝色预设）
   */
  private openThemeSheet(): void {
    let current = ''
    if (UISettings.theme_color.length > 0) {
      current = toPickerHex(UISettings.theme_color)
      // 存量格式迁移：旧值可能是 #RRGGBB / 小写等，统一为大写 #AARRGGBB 持久化
      if (current.length > 0 && current !== UISettings.theme_color) {
        UISettings.theme_color = current
        SettingsUtils.setThemeColor()
      }
    }
    const display = current.length > 0 ? current : this.getSystemEmphasizeHex()
    this.pickedThemeColor = display
    this.themePickerInitial = display
    this.showThemeSheet = true
  }

  /**
   * 读取系统当前强调色 sys.color.icon_emphasize（跟随深浅色模式），转大写 #AARRGGBB
   */
  private getSystemEmphasizeHex(): string {
    try {
      return toPickerHex(ColorUtils.getColorWithAlphaString($r('sys.color.icon_emphasize'), 100))
    } catch {
      return '#FF3E68F4'
    }
  }

  /**
   * 拖动取色实时预览（主题色立即生效，持久化防抖 400ms，避免拖动中频繁写偏好）
   */
  private previewThemeColor(color: string): void {
    this.pickedThemeColor = color
    PixState.currentThemeColor = color
    this.pendingThemeColor = color
    if (this.persistTimer >= 0) {
      clearTimeout(this.persistTimer)
    }
    this.persistTimer = setTimeout((): void => {
      this.persistTimer = -1
      UISettings.theme_color = this.pendingThemeColor
      SettingsUtils.setThemeColor()
    }, 400)
  }

  /**
   * 立即应用主题色（预设点按 / 十六进制输入）
   */
  private applyThemeColorNow(color: string): void {
    this.cancelPendingPersist()
    this.pickedThemeColor = color
    UISettings.theme_color = color
    SettingsUtils.setThemeColor()
  }

  /**
   * 恢复系统默认主题色（色板与取色器回填默认蓝）
   */
  private resetThemeColor(): void {
    this.cancelPendingPersist()
    const defaultColor = this.getSystemEmphasizeHex()
    this.pickedThemeColor = defaultColor
    this.themePickerInitial = defaultColor
    UISettings.theme_color = ''
    SettingsUtils.setThemeColor()
  }

  /**
   * 取消未落盘的防抖持久化
   */
  private cancelPendingPersist(): void {
    if (this.persistTimer >= 0) {
      clearTimeout(this.persistTimer)
      this.persistTimer = -1
    }
  }

  /**
   * 把防抖中的颜色立即写入设置持久化（半模态关闭 / 页面销毁时兜底）
   */
  private flushPendingThemeColor(): void {
    if (this.persistTimer >= 0) {
      this.cancelPendingPersist()
      UISettings.theme_color = this.pendingThemeColor
      SettingsUtils.setThemeColor()
    }
  }

  /**
   * 分组标题
   */
  @Builder
  GroupHeader(title: ResourceStr) {
    Text(title)
      .fontSize(14)
      .width('100%')
      .padding({ left: 4, top: 8, bottom: 4 })
      .fontColor($r('sys.color.font_secondary'))
  }

  /**
   * 路由跳转辅助函数
   */
  pushTo(name: string, params?: Object) {
    // 嵌入半模态时不分断点，统一走 sheet 内部路由栈；携带参数让目标页根背景与主界面同款并取消顶部避让
    if (this.hideTitleBar || PixState.widthBp > 1) {
      this.pageStack.pushPathByName(name, this.hideTitleBar ? new SheetRouteParam() : params, true);
    } else {
      PixState.pushPage(name, params, true);
    }
  }

}
