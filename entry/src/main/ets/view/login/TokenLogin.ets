
import { EventHub, EventKey } from "../../common/utils/EventHub";
import { accountState } from "../../services/AccountState";
import { clipboard } from "../../common/utils/ClipBoardUtil";
import { createLogger } from "../../common/utils/Logger";
import { toastUtil } from "../../common/utils/ToastUtils";
import { NaviContainer } from "../../components/NaviContainer";
import { PixState } from "../../entryability/AppState";
import { pixiv } from "../../services/PixivService";

const logger = createLogger('TokenLogin')

/** 获取 Token 教程中的回调地址（点击"复制"一键拷贝） */
const CALLBACK_URL = 'https://app-api.pixiv.net/web/v1/users/auth/pixiv/callback'

@Builder
export function TokenLoginPage() {
  TokenLoginPageComponent()
}

@ComponentV2
struct TokenLoginPageComponent {

  @Local tokenInput: string = '';
  // 登录请求进行中（按钮转圈、防重复提交）
  @Local isLogging: boolean = false;

  private pageStack: NavPathStack = new NavPathStack()

  build() {
    NaviContainer({
      title: $r('app.string.token_login'),
      content: () => {
        this.Content()
      },
      onReady: (ctx) => {
        this.pageStack = ctx.pathStack
      }
    })
  }

  @Builder
  Content() {
    Scroll() {
      Column() {
        Column({ space: 24 }) {
          // 顶部图标
          Column() {
            SymbolGlyph($r('sys.symbol.lock'))
              .fontSize(46)
              .fontColor([PixState.currentThemeColor])
          }
          .width(88)
          .height(88)
          .justifyContent(FlexAlign.Center)
          .borderRadius(24)
          .backgroundColor($r('sys.color.comp_background_tertiary'))

          // Token 输入框
          TextInput({ placeholder: $r('app.string.token_input_placeholder') })
            .type(InputType.Password)
            .showPasswordIcon(true)
            .height(50)
            .fontSize(16)
            .fontColor($r('sys.color.font_primary'))
            .placeholderColor($r('sys.color.font_tertiary'))
            .backgroundColor($r('sys.color.comp_background_tertiary'))
            .borderRadius(12)
            .padding({ left: 16, right: 16 })
            .onChange(v => {
              this.tokenInput = v;
            })

          // 登录按钮
          Button() {
            if (this.isLogging) {
              LoadingProgress()
                .width(24)
                .height(24)
                .color(Color.White)
            } else {
              Text($r('app.string.token_login_button'))
                .fontSize(17)
                .fontColor(Color.White)
            }
          }
          .width('100%')
          .height(50)
          .borderRadius(12)
          .backgroundColor(PixState.currentThemeColor)
          .enabled(!this.isLogging)
          .onClick(() => {
            this.doLogin()
          })

          // 如何获取 Token 的说明卡片
          Column({ space: 12 }) {
            Row({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.text_badge_questionmark'))
                .fontSize(18)
                .fontColor([$r('sys.color.font_secondary')])
              Text($r('app.string.token_get_guide'))
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('sys.color.font_primary'))
            }

            this.GuideStep('1', $r('app.string.token_guide_step1'))
            this.GuideStep('2', $r('app.string.token_guide_step2'))
            this.GuideStep('3', $r('app.string.token_guide_step3'))
            this.GuideStep('4', $r('app.string.token_guide_step4'))

            // 回调地址 + 一键复制
            Row({ space: 10 }) {
              Text(CALLBACK_URL)
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Text($r('app.string.copy'))
                .fontSize(12)
                .fontColor(Color.White)
                .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                .borderRadius(10)
                .backgroundColor(PixState.currentThemeColor)
                .onClick(() => {
                  clipboard.copyData(CALLBACK_URL);
                  toastUtil.showToast({ message: $r('app.string.copied_to_clipboard') });
                })
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .borderRadius(10)
            .backgroundColor($r('sys.color.comp_background_primary'))
            .alignItems(VerticalAlign.Center)
          }
          .width('100%')
          .padding(16)
          .borderRadius(16)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        // 大屏限制内容最大宽度，避免输入框/卡片被拉得过宽
        .constraintSize({ maxWidth: 480 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
      .padding({ left: 15, right: 15, top: 12, bottom: 30 })
    }
    .scrollBar(BarState.Off)
    .width('100%')
    .layoutWeight(1)
  }

  @Builder
  GuideStep(index: string, text: Resource) {
    Row({ space: 10 }) {
      Text(index)
        .width(18)
        .height(18)
        .fontSize(11)
        .textAlign(TextAlign.Center)
        .fontColor(Color.White)
        .borderRadius(9)
        .backgroundColor(PixState.currentThemeColor)
      Text(text)
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .layoutWeight(1)
        .lineHeight(18)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  private async doLogin(): Promise<void> {
    if (!this.tokenInput) {
      toastUtil.showToast({ message: $r('app.string.token_empty_toast') });
      return;
    }
    this.isLogging = true;
    PixState.isLoading = true;
    try {
      await pixiv.loginWithRefreshToken(this.tokenInput);
      PixState.isLoggedIn = true;
      // 多账号持久化 + 恢复自动登录（本机状态存首选项，注册表 union 落盘）
      await accountState.persistLoginState();
      EventHub.sendEvent(EventKey.FetchData);
      // 根据模式显示不同提示语
      toastUtil.showToast({ message: PixState.isAddingAccount ? $r('app.string.account_added_successfully') : $r('app.string.login_successfully') });
      // 弹出自身；下层若是 login 路由页（添加账号/重登流程）一并弹出，回到账号管理页。
      // 注意：NavPathStack 无 pop(index) 重载，原 pop(2) 实为 pop(result) 只弹 1 层
      this.pageStack.pop();
      if (this.pageStack.size() > 0) {
        this.pageStack.pop();
      }
      // 重置添加模式标记
      PixState.isAddingAccount = false;
    } catch (e) {
      logger.error('Login failed: ' + JSON.stringify(e));
      toastUtil.showToast({ message: $r('app.string.token_invalid_toast') });
    } finally {
      PixState.isLoading = false;
      this.isLogging = false;
    }
  }

}
