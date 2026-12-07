/**
 * 全局全屏模态（根组件 bindContentCover 承载）：
 * 调用方经 globalCover.open() 传入内容组件（wrapBuilder 包装的 @Builder），
 * 根组件（Index）的 bindContentCover 据此弹出覆盖全应用（含底部 Tab 栏）的全屏模态；
 * close() 关闭。系统侧关闭（返回键等）经 onDisappear 同步状态供下次打开。
 */
@ObservedV2
export class GlobalCoverSession {
  /** 模态是否可见（根组件 bindContentCover isShow 绑定源） */
  @Trace visible: boolean = false
  /** 调用方传入的内容组件（@Builder 包装） */
  @Trace content: WrappedBuilder<[]> | null = null

  /** 打开全屏模态（content：wrapBuilder 包装的无参 @Builder） */
  open(content: WrappedBuilder<[]>): void {
    this.content = content
    this.visible = true
  }

  /** 关闭全屏模态 */
  close(): void {
    this.visible = false
  }
}

export const globalCover = new GlobalCoverSession()

/** 模态宿主：渲染调用方 open() 传入的内容组件 */
@ComponentV2
export struct GlobalCoverHost {
  build() {
    if (globalCover.content !== null) {
      globalCover.content.builder()
    }
  }
}
