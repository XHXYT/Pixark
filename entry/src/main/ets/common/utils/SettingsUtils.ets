import { _PixState, PixState } from "../../entryability/AppState";
import { appSettings, UISettings } from "../entity/SettingsModel";
import { createLogger } from "./Logger";
import { i18n } from "@kit.LocalizationKit";
import { CustomColors, CustomTheme, ThemeControl } from '@kit.ArkUI';

const logger = createLogger('SettingsUtils')

/** 自定义主题令牌：brand/fontEmphasize 跟随全局主题色（弹窗按钮、选择器、输入框光标等默认强调色） */
class ThemeTokenColors implements CustomColors {
  brand: ResourceColor;
  fontEmphasize: ResourceColor;

  constructor(color: ResourceColor) {
    this.brand = color;
    this.fontEmphasize = color;
  }
}

/** 空令牌集：所有令牌继承系统默认值，用于恢复系统默认强调色 */
class SystemTokenColors implements CustomColors {
}

/** 应用级自定义主题（仅覆盖强调类令牌，其余继承系统默认） */
class PixarkTheme implements CustomTheme {
  colors?: CustomColors;

  constructor(colors: CustomColors) {
    this.colors = colors;
  }
}


export class SettingsUtils {

  /**
   * 设置颜色模式
   */
  static setColorMode() {
    try {
      logger.info('ColorMode', `保存的颜色模式：${UISettings.color_mode}`);
      _PixState.Context.getApplicationContext().setColorMode(UISettings.color_mode);
    } catch (err) {
      logger.error(`ColorMode`, `Failed to set colorMode, ${err}`)
    }
  }

  /**
   * 设置语言
   */
  static setLanguage() {
    try {
      i18n.System.setAppPreferredLanguage(UISettings.language)
    } catch (error) {
      // TODO: Implement error handling.
    }
  }

  /**
   * 应用自定义主题色（空串恢复系统默认强调色）
   */
  static setThemeColor() {
    const color = UISettings.theme_color.trim();
    PixState.currentThemeColor = color.length > 0 ? color : $r('sys.color.icon_emphasize');
    // 同步应用内系统组件主题令牌，使默认样式的强调色（弹窗按钮/选择器/输入框光标等）跟随全局主题色
    const custom = color.length > 0;
    if (custom || SettingsUtils.hasThemeTokens) {
      try {
        ThemeControl.setDefaultTheme(
          new PixarkTheme(custom ? new ThemeTokenColors(color) : new SystemTokenColors()));
        SettingsUtils.hasThemeTokens = custom;
      } catch (err) {
        logger.error('ThemeTokens', `Failed to set default theme, ${err}`);
      }
    }
  }

  /** 是否已向 ThemeControl 应用过自定义主题令牌（恢复默认时据此判断是否需要重置） */
  private static hasThemeTokens: boolean = false;

}