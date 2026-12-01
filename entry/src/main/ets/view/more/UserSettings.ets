import { FunctionConstants } from "../../common/constants/FunctionConstants"
import { CustomItemInfo, ItemActionType,
  ItemGroupData,
  makeItemGroups,
  MenuOption, DialogConfig } from "../../common/entity/CusItemInfo"
import { appSettings, UISettings } from "../../common/entity/SettingsModel"
import { SettingsUtils } from "../../common/utils/SettingsUtils"
import { toastUtil } from "../../common/utils/ToastUtils"
import { CustomListItem } from "../../components/CusItemBuilder"
import { NaviContainer } from "../../components/NaviContainer"
import { PixState } from "../../entryability/AppState"
import { HSBColorPicker, HSBColorPickerLayout } from '@keke/color-picker'


@Builder
export function UserSettingsBuilder() {
  UserSettings()
}

@ComponentV2
struct UserSettings {
  private pageStack: NavPathStack = new NavPathStack()
  /** 取色器初始色（弹窗打开时回填，避免拖动过程中回写引发抖动） */
  @Local themePickerInitial: string = '#007DFF'
  /** 取色器当前选中的颜色（确认时写入设置） */
  private pickedThemeColor: string = '#007DFF'

  private get itemList(): CustomItemInfo[] {
    return [
      // 通用设置
      new CustomItemInfo({ id: 'general', title: $r('app.string.general_settings'), type: ItemActionType.GROUP }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.paintpalette_fill'),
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
        type: ItemActionType.DIALOG,
        id: 'theme_color',
        value: UISettings.theme_color,
        iconColor: UISettings.theme_color.length > 0 ? UISettings.theme_color : $r('sys.color.icon_emphasize'),
        dialogConfig: new DialogConfig({
          width: '92%',
          buttons: [$r('app.string.theme_color_reset'), $r('app.string.cancel'), $r('app.string.confirm')],
          onWillAppear: () => {
            const current = UISettings.theme_color.length > 0 ? UISettings.theme_color : '#007DFF'
            this.themePickerInitial = current
            this.pickedThemeColor = current
          },
          onClick: (btn, index, dialog) => {
            if (index === 0) {
              UISettings.theme_color = ''
              SettingsUtils.setThemeColor()
            } else if (index === 2) {
              UISettings.theme_color = this.pickedThemeColor
              SettingsUtils.setThemeColor()
            }
            dialog?.close()
          }
        })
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
          new MenuOption('epub', $r('app.string.novel_export_epub'))
        ],
        onChange: (value) => {
          appSettings.novel_export_format = value as string
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.share'),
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
    ]
  }

  build() {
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
                CustomListItem({ item: item, itemPadding: { left: 16, right: 16, top: 12, bottom: 12 },
                  dialogContent: (data: CustomItemInfo): void => { this.ItemDialogContent(data) } })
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
  }

  /**
   * 主题色取色弹窗内容（仅 theme_color 项使用）
   */
  @Builder
  ItemDialogContent(data: CustomItemInfo) {
    if (data.id === 'theme_color') {
      HSBColorPicker({
        color: this.themePickerInitial,
        layout: HSBColorPickerLayout.COLUMN,
        radius: 8,
        showAlpha: false,
        onChange: (value: string): void => {
          this.pickedThemeColor = value
        }
      })
      .width('100%')
      .height(300)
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
    if (PixState.widthBp > 1) {
      this.pageStack.pushPathByName(name, params, true);
    } else {
      PixState.pushPage(name, params, true);
    }
  }

}
