import UIConstants from "../common/constants/UIConstants"
import { PixState } from "../entryability/AppState"
import { KeyCode } from "@kit.InputKit"
import { batchSelect } from './BatchSelect'
import { globalCover } from './GlobalCover'


/**
 * 路由参数：登录页设置半模态内路由时携带，根组件用与主界面同款的页面底色，并取消顶部避让
 */
export class SheetRouteParam {
  background: ResourceColor = $r('sys.color.background_primary')
}

/**
 * 页面路由壳。
 *
 * 【单一参数通道约定】route_map.json 的 buildFunction 只做壳（零参数），页面参数
 * 一律在 onReady(ctx) 中从 ctx.pathInfo.param 读取后交给 @Param / ViewModel；
 * 不要在 builder 上再开第二套参数通道（两套并存时极易出现"传了但页面没读对"）。
 */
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

  /** 页面根背景：sheet 内路由时透出 sheet 背板；undefined 时走框架默认 */
  @Local rootBackground: ResourceColor | undefined = undefined

  private pageStack: NavPathStack = new NavPathStack()
    
  @Event onReady: (ctx: NavDestinationContext) => void
  @Event onBackPressed: () => boolean
  @Event onNaviDisAppear: () => void
  /** 页面每次重新显示时触发（如从下一页返回），默认空实现，可选传入 */
  @Event onNaviShown: () => void = () => {
  }
  /** 页面隐藏时触发（被下一页覆盖或返回离开），默认空实现，可选传入 */
  @Event onNaviHidden: () => void = () => {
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
    .backgroundColor(this.rootBackground)
    .menus(this.buttons)
    .hideTitleBar(this.hideTitleBar || !this.title)
    .transition(this.transitionEffect)
    .padding((this.rootBackground !== undefined || this.hideTitleBar || !this.title) ? undefined : { top: PixState.topRectHeight || 12 })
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
      const p = ctx.pathInfo.param as Object | null | undefined
      this.rootBackground = p instanceof SheetRouteParam ? p.background : undefined
      this.onReady(ctx)
    })
    .onShown(() => {
      this.onNaviShown()
    })
    .onHidden(() => {
      this.onNaviHidden()
    })
    .animation({ duration: UIConstants.AnimationSpeed_300, curve: Curve.Ease })
  }

}