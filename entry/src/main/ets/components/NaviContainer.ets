import UIConstants from "../common/constants/UIConstants"
import { PixState } from "../entryability/AppState"
import { KeyCode } from "@kit.InputKit"
import { batchSelect } from './BatchSelect'
import { globalCover } from './GlobalCover'


@ComponentV2
export struct NaviContainer {

  @Param title: ResourceStr | undefined = undefined
  @Param subTitle: ResourceStr = ''

  @Param showMenu: boolean = false
  @Param hideTitleBar: boolean = false

  @Param transitionEffect?: TransitionEffect = undefined

  @BuilderParam menusBuilder?: () => void
  @BuilderParam content: () => void;

  @Param buttons: NavigationMenuItem[] = []

  private pageStack: NavPathStack = new NavPathStack()
    
  @Event onReady: (ctx: NavDestinationContext) => void
  @Event onBackPressed: () => boolean
  @Event onNaviDisAppear: () => void
  /** 页面每次重新显示时触发（如从下一页返回），默认空实现，可选传入 */
  @Event onNaviShown: () => void = () => {
  }

  build() {
    NavDestination() {
      if (this.menusBuilder) {
        Row().height(1).width('100%')
          .bindContextMenu(this.showMenu!!, this.menusBuilder,
            {
              placement: PixState.widthBp < 2 ? Placement.LeftBottom : Placement.BottomRight,
            })
      }
      Column() {
        this.content()
      }
      .layoutWeight(1)
      .justifyContent(FlexAlign.Start)
      .alignItems(HorizontalAlign.Center)
    }
    .height('100%')
    .hideToolBar(true)
    .menus(this.buttons)
    .hideTitleBar(this.hideTitleBar || !this.title)
    .transition(this.transitionEffect)
    .padding((this.hideTitleBar || !this.title) ? undefined : { top: PixState.topRectHeight || 12 })
    .title({ main: this.title, sub: this.subTitle }, { backgroundColor: Color.Transparent })
    .onBackPressed(() => {
      // 批量选择模式：返回先退出选择，不退出页面
      if (batchSelect.active) {
        batchSelect.cancel()
        return true
      }
      // 全局全屏模态打开中：返回先关闭模态，不退出页面
      if (globalCover.visible) {
        globalCover.close()
        return true
      }
      return this.onBackPressed()
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down) {
        if (event.keyCode === KeyCode.KEYCODE_ESCAPE) {
          // 批量选择模式：ESC 先退出选择，不弹栈
          if (batchSelect.active) {
            batchSelect.cancel()
            return
          }
          // 全局全屏模态打开中：ESC 先关闭模态，不弹栈
          if (globalCover.visible) {
            globalCover.close()
            return
          }
          if (!this.onBackPressed()) {
            this.pageStack.pop()
          }
        }
      }
    })
    .onReady((ctx: NavDestinationContext) => {
      this.pageStack = ctx.pathStack
      this.onReady(ctx)
    })
    .onShown(() => {
      this.onNaviShown()
    })
    .animation({ duration: UIConstants.AnimationSpeed_300, curve: Curve.Ease })
  }

}