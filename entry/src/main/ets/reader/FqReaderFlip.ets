// Ported from FQHouseOH (https://github.com/crazypig321/FQHouseOH), GPL-3.0.
/**
 * 自定义阅读页翻页容器（ReaderPage 专用）：
 * - 仿真模式（flipMode=0）：移植 PageFlip-master 折角仿真——槽位页截图 + FqSimFlip
 *   自绘折叠层跟手卷曲，松手按位移/速度阈值完成翻页或回弹取消；
 * - 平移模式（flipMode=1）：三层 Stack（prev / cur / next）两页联动横滑；
 * - 覆盖模式（flipMode=2）：邻页单向滑入覆盖当前页（coverDir 锁定方向）。
 * 槽位三区：眉页 / 正文 / 眉脚（headerRenderer / pageRenderer / footerRenderer），
 * 仿真截图随页卷曲。整页点击（根节点）：左/右三分之一翻页 / 中区呼出菜单；
 * 段评气泡点击由正文行内计数 Span 消费（子级手势优先于根节点，翻页容器不再仲裁）。
 * 翻页完成回调 onTurn 由父级同步切换页数据（预载就绪后无缝衔接，无二次加载）。
 */

import { display } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PixState } from '../entryability/AppState';
import { FqFlipTurnController } from './FqFlipTurn';
import { FqFlipDir, FqFlipPhase, FqFlipZone, FqSimFlipController, FqSimFlipRenderNode } from './FqSimFlip';

/** 平移模式：松手完成动画时长（ms）。 */
const FQ_FLIP_SETTLE_DURATION: number = 260;
/** 平移模式：回弹时长（ms）。 */
const FQ_FLIP_BACK_DURATION: number = 220;
/** 松手翻页判定：位移超过页宽比例。 */
const FQ_FLIP_DISTANCE_RATIO: number = 1 / 3;
/** 松手翻页判定：横向速度阈值（vp/s）。 */
const FQ_FLIP_VELOCITY_VPS: number = 600;
/** 仿真自动翻页定时器周期（ms，对齐示例 TIMER_DURATION）。 */
const FQ_SIM_TIMER_MS: number = 8.3;
/** 仿真后退式每 tick 折点横移步长（px，对齐示例 FLIP_X_DIFF）。 */
const FQ_SIM_BACK_STEP_PX: number = 100;
/** 仿真前进式收敛份数（对齐示例 DISTANCE_FRACTION）。 */
const FQ_SIM_SETTLE_DIV: number = 20;
/** 竖直滑动翻页判定：竖向位移超过该值（vp）才翻页（系统隔空手势注入的滑动远超此值）。 */
const FQ_FLIP_VSWIPE_VP: number = 30;

@ComponentV2
export struct FqReaderFlip {
  /** 翻页模式：0 仿真 / 1 平移 / 2 覆盖。 */
  @Param flipMode: number = 0;
  /** 截图 id 前缀（多实例共存时避免 getComponentSnapshot id 冲突）。 */
  @Param snapshotPrefix: string = 'fq_reader2';
  /** 上一页/下一页可用（章内邻页或已预载邻章）。 */
  @Param hasPrev: boolean = false;
  @Param hasNext: boolean = false;
  /** 眉页 / 眉脚区高（vp，槽位三区布局）。 */
  @Param headerZoneVp: number = 20
  @Param footerZoneVp: number = 20;
  /** 页底色（槽位三区背景，与仿真截图底色一致）。 */
  @Param pageBgColor: string = '#F6F4EF';
  /** 页背景图（file:// URI，空 = 纯色）：自定义背景主题时槽位自绘图片垫底
   *  （仿真模式下一页常驻屏内垫底，纯透明背景会透出下页文字，须各槽位自绘遮盖）。 */
  @Param bgImage: string = '';
  /** 正文渲染回调：slot -1 = 上一页 / 0 = 当前页 / 1 = 下一页。 */
  @BuilderParam pageRenderer: (slot: number) => void;
  /** 眉页 / 眉脚渲染回调（随槽位三区渲染，仿真截图含眉页眉脚）。 */
  @BuilderParam headerRenderer: (slot: number) => void;
  @BuilderParam footerRenderer: (slot: number) => void;
  /** 槽位页整页右上角覆盖层渲染回调（书签标识等，随仿真截图翻页/下拉位移）。 */
  @BuilderParam ribbonRenderer: (slot: number) => void;
  /** 翻页完成（isNext=true 向后翻页）。 */
  @Event onTurn: (isNext: boolean) => void = (isNext: boolean): void => {};
  /** 翻页前置校验（false = 目标页未就绪，拒绝本次翻页/提交回弹；父级应触发预载）。 */
  @Event canTurn: (isNext: boolean) => boolean = (_isNext: boolean): boolean => true;
  /** 整页点击阻断（宿主菜单/工具栏可见时置 true：任何区域点击仅回调 onMenuTap，不翻页）。 */
  @Param tapBlocked: boolean = false;
  /** 中区点击呼出菜单。 */
  @Event onMenuTap: () => void = (): void => {};
  /** 下拉书签启用（宿主：正文就绪 + 菜单关闭；启用时竖直下拉为书签交互，未启用保留下滑翻上一页）。 */
  @Param pullEnabled: boolean = false;
  /** 下拉跟手（offsetVp：起点至今竖直位移，正值向下；宿主驱动提示条与内容位移）。 */
  @Event pullDown: (offsetVp: number) => void = (_offsetVp: number): void => {};
  /** 下拉松手（宿主按阈值提交添加/删除书签，或回弹复位）。 */
  @Event pullEnd: () => void = (): void => {};
  /** 下拉取消（系统打断，宿主回弹复位）。 */
  @Event pullCancel: () => void = (): void => {};
  /** 外部动画翻页触发器（音量键翻页等）：宿主持有实例传入，挂载时注册回调、卸载时清空。 */
  @Param turnController: FqFlipTurnController | null = null;

  /** 平移模式：拖拽/动画偏移（vp，+向右；0 = 静止）。 */
  @Local dragVp: number = 0;
  /** 覆盖模式：覆盖方向（-1 = 下一页自右滑入 / 1 = 上一页自左滑入 / 0 = 未定）。 */
  @Local coverDir: number = 0;
  @Local animating: boolean = false;
  /** 槽位↔物理层固定绑定（L0≡当前页 / L1≡下一页 / L2≡上一页）。
   *  不做层轮换：@Builder 参数按值捕获，层轮换无法带动画布换绑（run3 实证：
   *  内容冻结在挂载初值而属性随轮换走，导致 lb→1 显邻页）；
   *  提交翻页时三槽位画布本就全量换页，属性随槽位静止即内容与位置恒一致。 */
  /** 仿真折叠层显隐 / 当前页槽位隐藏（截图顶替）。 */
  @Local simNodeShow: boolean = false;
  @Local simCurHidden: boolean = false;
  /** 实际占用区（vp，onAreaChange 捕获；0 = 未测量回退窗口尺寸）。 */
  @Local areaWidthVp: number = 0;
  @Local areaHeightVp: number = 0;
  /** 提交覆层：换页提交帧以落定页截图顶住画布重建首帧空隙（插图页不闪）。 */
  @Local commitOverlayShow: boolean = false;
  private commitOverlayTimer: number = -1;

  /** 仿真控制器（全 px 状态）。 */
  private sim: FqSimFlipController = new FqSimFlipController();
  /** 仿真自动翻页定时器句柄（-1 = 无）。 */
  private simTimer: number = -1;
  /** 仿真拖拽中 / 起点已记录。 */
  private simDrawing: boolean = false;
  private panStarted: boolean = false;
  private panStartXVp: number = 0;
  /** 仿真松手判定结果：false = 回弹取消。 */
  private simCancelled: boolean = false;

  aboutToAppear(): void {
    this.applySimFoldColors();
    // 预设尺寸：NodeContainer 首次 makeNode 即有正确 frame
    this.sim.setSize(this.pageWidthPx(), this.pageHeightPx());
    if (this.turnController !== null) {
      this.turnController.turn = (isNext: boolean): void => {
        this.pageTurn(isNext);
      };
    }
  }

  /** 页底色（主题）切换 → 同步仿真折叠层配色。 */
  @Monitor('pageBgColor')
  onPageBgColorChange(): void {
    this.applySimFoldColors();
  }

  aboutToDisappear(): void {
    if (this.turnController !== null) {
      this.turnController.turn = null;
    }
    this.hideCommitOverlay();
    this.clearSimTimer();
    this.sim.releasePixelMap();
  }

  /** 密度（px/vp）。 */
  private density(): number {
    const displayData: display.Display = display.getDefaultDisplaySync();
    return displayData.densityPixels > 0 ? displayData.densityPixels : 1;
  }

  private vp2px(v: number): number {
    return v * this.density();
  }

  /** 页宽（vp）。 */
  private pageWidthVp(): number {
    if (this.areaWidthVp > 0) {
      return this.areaWidthVp;
    }
    const displayData: display.Display = display.getDefaultDisplaySync();
    const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
    return PixState.windowWidth > 0 ? PixState.windowWidth : displayData.width / density;
  }

  /** 页高（vp）。 */
  private pageHeightVp(): number {
    if (this.areaHeightVp > 0) {
      return this.areaHeightVp;
    }
    const displayData: display.Display = display.getDefaultDisplaySync();
    const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
    return PixState.windowHeight > 0 ? PixState.windowHeight : displayData.height / density;
  }

  private pageWidthPx(): number {
    return this.pageWidthVp() * this.density();
  }

  private pageHeightPx(): number {
    return this.pageHeightVp() * this.density();
  }

  /** 槽位横移（vp）。 */
  private slotX(slot: number): number {
    const w: number = this.pageWidthVp();
    let result: number = 0;
    if (this.flipMode === 1) {
      // 平移：三页联动
      result = this.dragVp + slot * w;
    } else if (this.flipMode === 2) {
      // 覆盖：当前页恒静止，覆盖页单向滑入，另一邻页常驻屏外
      if (slot === 0) {
        result = 0;
      } else if (slot === 1) {
        result = this.coverDir === -1 ? w + this.dragVp : w;
      } else {
        result = this.coverDir === 1 ? -w + this.dragVp : -w;
      }
    } else {
      // 仿真：prev 常驻屏外左侧（截图源），cur/next 静止
      result = slot === -1 ? -w : 0;
    }
    return result;
  }

  /** 槽位层级。 */
  private slotZ(slot: number): number {
    let result: number = 1;
    if (this.flipMode === 1) {
      result = 1;
    } else if (this.flipMode === 2) {
      // 覆盖层最上，当前页次之，屏外邻页垫底
      if (slot === 0) {
        result = 2;
      } else if (this.coverDir === -1) {
        result = slot === 1 ? 3 : 1;
      } else {
        result = slot === -1 ? 3 : 1;
      }
    } else {
      result = slot === 1 ? 1 : (slot === 0 ? 2 : 3);
    }
    return result;
  }

  /** 逻辑槽位 → 物理层（固定绑定：-1→2 / 0→0 / 1→1）。 */
  private physicalLayerOf(slot: number): number {
    return slot === -1 ? 2 : slot;
  }

  /** 物理层快照 id（固定随层）。 */
  private layerIdOf(layer: number): string {
    return `${this.snapshotPrefix}_l${layer}`;
  }

  /** 整页点击分发：左/右三分之一翻页（按 x 定折点），中区呼出菜单。
   *  段评气泡由正文行内计数 Span 消费（子级点击手势优先，本回调不触发）。 */
  private onPageTap(event: ClickEvent): void {
    // 宿主工具栏可见：整页任意区域点击仅回调菜单（宿主收起工具栏），不翻页
    if (this.tapBlocked) {
      if (!this.animating && !this.simDrawing && this.simTimer === -1) {
        this.onMenuTap();
      }
      return;
    }
    const w: number = this.pageWidthVp();
    if (event.x < w / 3) {
      if (this.flipMode === 0) {
        this.tapFlipSim(event.x, false);
      } else if (this.flipMode === 2) {
        this.tapFlipCover(false);
      } else {
        this.tapFlip(false);
      }
      return;
    }
    if (event.x >= w * 2 / 3) {
      if (this.flipMode === 0) {
        this.tapFlipSim(event.x, true);
      } else if (this.flipMode === 2) {
        this.tapFlipCover(true);
      } else {
        this.tapFlip(true);
      }
      return;
    }
    if (!this.animating && !this.simDrawing && this.simTimer === -1) {
      this.onMenuTap();
    }
  }

  /** 竖直滑动翻页（系统隔空手势注入的定向滑动/真实竖滑）：上滑下一页、下滑上一页，
   *  走与点击翻页相同的路径与守卫（含 hasNext/hasPrev/canTurn）。 */
  private turnByVerticalSwipe(isNext: boolean): void {
    if (this.flipMode === 0) {
      this.tapFlipSim(this.pageWidthVp() / 2, isNext);
    } else if (this.flipMode === 2) {
      this.tapFlipCover(isNext);
    } else {
      this.tapFlip(isNext);
    }
  }

  /** 截图指定槽位页（先释放旧图）。 */
  private snapshotPage(id: string): boolean {
    this.sim.releasePixelMap();
    try {
      this.sim.pixelMap = this.getUIContext().getComponentSnapshot().getSync(id);
      return true;
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(0x0001, 'FqReaderFlip', `snapshot ${id} failed. code=${err.code} message=${err.message}`);
      return false;
    }
  }

  /** 隐藏提交覆层（新手势/新翻页启动时调用，避免旧覆层遮住新动画）。 */
  private hideCommitOverlay(): void {
    if (this.commitOverlayTimer !== -1) {
      clearTimeout(this.commitOverlayTimer);
      this.commitOverlayTimer = -1;
    }
    if (this.commitOverlayShow) {
      this.commitOverlayShow = false;
    }
  }

  /** 提交翻页：先截图落定页覆层，再切页数据，延时揭幕。
   *  提交帧三槽位画布全量换页（ForEach 重键 → 插图组件销毁重建，新建 Image
   *  首帧存在渲染空隙 → 插图页闪一帧）；落定页截图与换页同帧顶住，视觉无闪。 */
  private commitTurnWithOverlay(isNext: boolean): void {
    const incomingLayer: number = isNext ? this.physicalLayerOf(1) : this.physicalLayerOf(-1);
    if (this.snapshotPage(this.layerIdOf(incomingLayer))) {
      this.commitOverlayShow = true;
    }
    this.onTurn(isNext);
    if (this.commitOverlayTimer !== -1) {
      clearTimeout(this.commitOverlayTimer);
    }
    this.commitOverlayTimer = setTimeout((): void => {
      this.commitOverlayTimer = -1;
      this.commitOverlayShow = false;
    }, 150);
  }

  /** 重建仿真渲染节点（每帧新节点驱动重绘）。 */
  private newSimNode(): void {
    const node: FqSimFlipRenderNode = new FqSimFlipRenderNode(this.sim);
    node.frame = {
      x: 0,
      y: 0,
      width: this.pageWidthVp(),
      height: this.pageHeightVp(),
    };
    node.pivot = { x: 1, y: 1 };
    node.scale = { x: 1, y: 1 };
    this.sim.nodeController.clearNodes();
    this.sim.nodeController.addNode(node);
  }

  private clearSimTimer(): void {
    if (this.simTimer !== -1) {
      clearInterval(this.simTimer);
      this.simTimer = -1;
    }
  }

  /** 开始拖拽仿真：定方向、截图、显示仿真层。 */
  private beginSimFlip(forward: boolean): void {
    this.sim.setSize(this.pageWidthPx(), this.pageHeightPx());
    this.sim.isFinished = false;
    if (forward) {
      // 前翻上一页：截图 prev（屏外左侧），对齐示例强制中部折角
      this.sim.dir = FqFlipDir.FORWARD;
      this.sim.zone = FqFlipZone.MIDDLE;
      if (!this.snapshotPage(this.layerIdOf(this.physicalLayerOf(-1)))) {
        return;
      }
    } else {
      // 后翻下一页：截图 cur 并隐藏（截图顶替原页）
      this.sim.dir = FqFlipDir.BACKWARD;
      if (!this.snapshotPage(this.layerIdOf(this.physicalLayerOf(0)))) {
        return;
      }
      this.simCurHidden = true;
    }
    this.simDrawing = true;
    this.simNodeShow = true;
  }

  /** 松手自动翻页（complete=false 回弹取消）。 */
  private startSimAuto(complete: boolean): void {
    this.clearSimTimer();
    this.sim.phase = FqFlipPhase.RELEASE;
    this.sim.positionY = this.sim.flipPositionY;
    this.simCancelled = !complete;
    // 前进式：折点向远角收敛（前翻完成 / 后翻回弹闭合）；
    // 后退式：折叠区逐 tick 左移直至滑出窗口（后翻完成 / 前翻回弹退出）。
    const forwardStyle: boolean = this.sim.dir === FqFlipDir.BACKWARD ? !complete : complete;
    if (forwardStyle) {
      const xDiff: number = (this.sim.widthPx - this.sim.positionX) / FQ_SIM_SETTLE_DIV;
      const yDiff: number = this.sim.zone === FqFlipZone.BOTTOM
        ? (this.sim.heightPx - this.sim.positionY) / FQ_SIM_SETTLE_DIV
        : (0 - this.sim.positionY) / FQ_SIM_SETTLE_DIV;
      this.simTimer = setInterval((): void => {
        this.sim.positionX += xDiff;
        this.sim.positionY += yDiff;
        if (this.sim.positionX >= this.sim.widthPx - 1
          || this.sim.positionY >= this.sim.heightPx || this.sim.positionY <= 0) {
          this.finishSimFlip();
          return;
        }
        this.newSimNode();
      }, FQ_SIM_TIMER_MS);
    } else {
      this.simTimer = setInterval((): void => {
        this.sim.positionX -= FQ_SIM_BACK_STEP_PX;
        if (this.sim.isFinished) {
          this.finishSimFlip();
          return;
        }
        this.newSimNode();
      }, FQ_SIM_TIMER_MS);
    }
  }

  /** 结束仿真翻页：清理状态，按松手判定结果提交翻页。 */
  private finishSimFlip(): void {
    this.clearSimTimer();
    const dir: FqFlipDir = this.sim.dir;
    const cancelled: boolean = this.simCancelled;
    this.sim.reset();
    this.simDrawing = false;
    this.panStarted = false;
    this.simCancelled = false;
    if (cancelled) {
      this.simNodeShow = false;
      this.simCurHidden = false;
      return;
    }
    // 先收折叠层（同帧提交，覆层截图会替换折叠层纹理）
    this.simCurHidden = false;
    this.simNodeShow = false;
    if (dir === FqFlipDir.BACKWARD) {
      this.commitTurnWithOverlay(true);
    } else if (dir === FqFlipDir.FORWARD) {
      this.commitTurnWithOverlay(false);
    }
  }

  /** '#RRGGBB' / '#AARRGGBB' → RGB 数值（解析失败返回 -1）。 */
  private parseHexColor(hex: string): number {
    let raw: string = hex.trim();
    if (raw.startsWith('#')) {
      raw = raw.substring(1);
    }
    if (raw.length === 8) {
      raw = raw.substring(2);
    }
    if (raw.length !== 6) {
      return -1;
    }
    const value: number = parseInt(raw, 16);
    return Number.isNaN(value) ? -1 : value;
  }

  /** 仿真折叠层配色：随页底色明暗适配——深色主题传深色背面/蒙层与柔和投影，
   *  避免翻页过程出现亮色纸面闪屏；亮色纸面沿用示例配色。 */
  private applySimFoldColors(): void {
    const rgb: number = this.parseHexColor(this.pageBgColor);
    if (rgb < 0) {
      return;
    }
    const red: number = (rgb >> 16) & 0xff;
    const green: number = (rgb >> 8) & 0xff;
    const blue: number = rgb & 0xff;
    const lum: number = (0.299 * red + 0.587 * green + 0.114 * blue) / 255;
    if (lum >= 0.5) {
      this.sim.setFoldColors(
        { alpha: 255, red: 255, green: 235, blue: 195 },
        { alpha: 120, red: 186, green: 172, blue: 145 },
        0xff111111);
      return;
    }
    const backR: number = Math.min(255, Math.round(red * 1.3) + 8);
    const backG: number = Math.min(255, Math.round(green * 1.3) + 9);
    const backB: number = Math.min(255, Math.round(blue * 1.3) + 12);
    this.sim.setFoldColors(
      { alpha: 255, red: backR, green: backG, blue: backB },
      { alpha: 70, red: 14, green: 16, blue: 22 },
      0x88111111);
  }

  /** 外部程序化翻页（音量键等）：走屏幕左右触区点击同款动画路径，折点取页宽 1/2。 */
  public pageTurn(isNext: boolean): void {
    if (this.flipMode === 0) {
      this.tapFlipSim(this.pageWidthVp() / 2, isNext);
    } else if (this.flipMode === 2) {
      this.tapFlipCover(isNext);
    } else {
      this.tapFlip(isNext);
    }
  }

  /** 触区点击仿真翻页（模拟底部折角自动翻页）。 */
  private tapFlipSim(xVp: number, isNext: boolean): void {
    if (this.simTimer !== -1 || this.simDrawing) {
      return;
    }
    this.hideCommitOverlay();
    if (isNext && !this.hasNext) {
      return;
    }
    if (!isNext && !this.hasPrev) {
      return;
    }
    if (!this.canTurn(isNext)) {
      return;
    }
    const heightPx: number = this.pageHeightPx();
    this.sim.setSize(this.pageWidthPx(), heightPx);
    this.sim.isFinished = false;
    this.sim.zone = FqFlipZone.MIDDLE;
    this.sim.phase = FqFlipPhase.RELEASE;
    this.sim.dir = isNext ? FqFlipDir.BACKWARD : FqFlipDir.FORWARD;
    this.sim.positionX = this.vp2px(xVp);
    // 折点置于底边：前进式 y 条件立即参与终止判定（对齐示例 MIDDLE 初始化结果）
    this.sim.positionY = heightPx - 1;
    this.sim.flipPositionY = heightPx - 1;
    if (isNext) {
      if (!this.snapshotPage(this.layerIdOf(this.physicalLayerOf(0)))) {
        this.sim.reset();
        return;
      }
      this.simCurHidden = true;
    } else {
      if (!this.snapshotPage(this.layerIdOf(this.physicalLayerOf(-1)))) {
        this.sim.reset();
        return;
      }
    }
    this.simNodeShow = true;
    this.newSimNode();
    this.startSimAuto(true);
  }

  /** 仿真拖拽更新：首次记录起点与触区，其后定方向开折并跟手。 */
  private onSimPanUpdate(event: GestureEvent): void {
    if (this.simTimer !== -1) {
      return;
    }
    const finger: FingerInfo = event.fingerList[0];
    if (!this.panStarted) {
      this.panStarted = true;
      this.panStartXVp = finger.localX;
      const heightPx: number = this.pageHeightPx();
      const yPx: number = this.vp2px(finger.localY);
      this.sim.zone = yPx < heightPx / 3 ? FqFlipZone.TOP
        : (yPx > heightPx * 2 / 3 ? FqFlipZone.BOTTOM : FqFlipZone.MIDDLE);
      return;
    }
    if (!this.simDrawing) {
      const forward: boolean = finger.localX > this.panStartXVp;
      if (forward && !this.hasPrev) {
        return;
      }
      if (!forward && !this.hasNext) {
        return;
      }
      // 开折前校验目标页就绪：未就绪不开折（canTurn 内部触发预载），
      // 就绪后本次拖拽继续开折——避免卷曲下露出未解码黑页闪帧。
      if (!this.canTurn(!forward)) {
        return;
      }
      this.beginSimFlip(forward);
      if (!this.simDrawing) {
        return;
      }
    }
    this.sim.phase = FqFlipPhase.MOVING;
    this.sim.positionX = this.vp2px(finger.localX);
    this.sim.positionY = this.vp2px(finger.localY);
    this.newSimNode();
  }

  /** 仿真松手：按位移/定向速度阈值决定完成或回弹。 */
  private onSimPanEnd(event: GestureEvent): void {
    if (this.simTimer !== -1 || !this.simDrawing) {
      return;
    }
    const dragPx: number = this.sim.positionX - this.vp2px(this.panStartXVp);
    const passDistance: boolean = Math.abs(dragPx) > this.pageWidthPx() * FQ_FLIP_DISTANCE_RATIO;
    const passVelocity: boolean = this.sim.dir === FqFlipDir.FORWARD
      ? event.velocityX > FQ_FLIP_VELOCITY_VPS
      : event.velocityX < -FQ_FLIP_VELOCITY_VPS;
    // 目标页未就绪 → 按回弹取消处理（canTurn 内部触发预载，就绪后重试翻页）
    const commit: boolean = (passDistance || passVelocity)
      && this.canTurn(this.sim.dir === FqFlipDir.BACKWARD);
    this.startSimAuto(commit);
  }

  /** 占用区变化（菜单栏弹出等）：同步仿真页尺寸。 */
  private onAreaChanged(newArea: Area): void {
    // Area.width/height 类型为 Length，运行时为 vp 数值，先归一化
    const widthVp: number = typeof newArea.width === 'number' ? newArea.width : 0;
    const heightVp: number = typeof newArea.height === 'number' ? newArea.height : 0;
    if (widthVp <= 0 || heightVp <= 0) {
      return;
    }
    this.areaWidthVp = widthVp;
    this.areaHeightVp = heightVp;
    if (this.simTimer === -1 && !this.simDrawing) {
      this.sim.setSize(this.pageWidthPx(), this.pageHeightPx());
    }
  }

  /** 平移模式：点击翻页。 */
  private tapFlip(isNext: boolean): void {
    if (this.animating || this.dragVp !== 0) {
      return;
    }
    this.hideCommitOverlay();
    if (isNext && !this.hasNext) {
      return;
    }
    if (!isNext && !this.hasPrev) {
      return;
    }
    this.settle(isNext);
  }

  /** 平移模式：翻页完成动画（两页联动到位）。 */
  private settle(isNext: boolean): void {
    if (this.animating) {
      return;
    }
    if (!this.canTurn(isNext)) {
      this.springBack();
      return;
    }
    this.animating = true;
    const w: number = this.pageWidthVp();
    const target: number = isNext ? -w : w;
    this.getUIContext().animateTo({
      duration: FQ_FLIP_SETTLE_DURATION,
      curve: Curve.Friction,
      onFinish: (): void => {
        this.animating = false;
        // 先切页数据（pageIndex 变 → FqPageCanvas 渲染新页）再偏移归零：
        // 偏移归零帧三槽位画布同步换页，与槽位↔层固定绑定一致，无中间帧；
        // 提交覆层顶住画布重建首帧空隙（插图页不闪）
        this.commitTurnWithOverlay(isNext);
        this.dragVp = 0;
      },
    }, (): void => {
      this.dragVp = target;
    });
  }

  /** 平移模式：未过阈值回弹。 */
  private springBack(): void {
    if (this.animating || this.dragVp === 0) {
      return;
    }
    this.animating = true;
    this.getUIContext().animateTo({
      duration: FQ_FLIP_BACK_DURATION,
      curve: Curve.Friction,
      onFinish: (): void => {
        this.animating = false;
        this.dragVp = 0;
      },
    }, (): void => {
      this.dragVp = 0;
    });
  }

  /** 覆盖模式：点击翻页（锁定覆盖方向后滑入）。 */
  private tapFlipCover(isNext: boolean): void {
    if (this.animating || this.dragVp !== 0) {
      return;
    }
    this.hideCommitOverlay();
    if (isNext && !this.hasNext) {
      return;
    }
    if (!isNext && !this.hasPrev) {
      return;
    }
    this.coverDir = isNext ? -1 : 1;
    this.settleCover(isNext);
  }

  /** 覆盖模式：邻页滑入到位完成翻页。 */
  private settleCover(isNext: boolean): void {
    if (this.animating) {
      return;
    }
    if (!this.canTurn(isNext)) {
      this.springBackCover();
      return;
    }
    this.animating = true;
    const w: number = this.pageWidthVp();
    const target: number = isNext ? -w : w;
    this.getUIContext().animateTo({
      duration: FQ_FLIP_SETTLE_DURATION,
      curve: Curve.Friction,
      onFinish: (): void => {
        this.animating = false;
        this.commitTurnWithOverlay(isNext);
        this.dragVp = 0;
        this.coverDir = 0;
      },
    }, (): void => {
      this.dragVp = target;
    });
  }

  /** 覆盖模式：未过阈值滑出回弹。 */
  private springBackCover(): void {
    if (this.animating) {
      return;
    }
    if (this.dragVp === 0) {
      this.coverDir = 0;
      return;
    }
    this.animating = true;
    this.getUIContext().animateTo({
      duration: FQ_FLIP_BACK_DURATION,
      curve: Curve.Friction,
      onFinish: (): void => {
        this.animating = false;
        this.dragVp = 0;
        this.coverDir = 0;
      },
    }, (): void => {
      this.dragVp = 0;
    });
  }

  /** 槽位三区：背景（图片或纯色）/ 眉页 / 正文 / 眉脚（仿真截图随页卷曲）。
   *  参数为恒定槽位号（@Builder 按值传参，参数捕获后不换绑）；
   *  槽位↔物理层固定绑定，槽位页数据变化时画布经 @Monitor 全量刷新。 */
  @Builder
  private slotContent(slot: number) {
    Stack() {
      if (this.bgImage.length > 0) {
        Image(this.bgImage)
          .objectFit(ImageFit.Cover)
          .width('100%')
          .height('100%')
          .draggable(false)
      }
      Column() {
        Column() {
          this.headerRenderer(slot)
        }
        .width('100%')
        .height(this.headerZoneVp)
        .justifyContent(FlexAlign.End)

        Column() {
          this.pageRenderer(slot)
        }
        .width('100%')
        .layoutWeight(1)

        Column() {
          this.footerRenderer(slot)
        }
        .width('100%')
        .height(this.footerZoneVp)
        .justifyContent(FlexAlign.Start)
      }
      .width('100%')
      .height('100%')

      // 槽位页整页右上角覆盖层（书签标识：含眉页区，随快照翻页/下拉位移）
      this.ribbonRenderer(slot)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.bgImage.length > 0 ? 'transparent' : this.pageBgColor)
  }

  build() {
    Stack() {
      // 三个槽位层固定绑定物理层（L0≡当前页 / L1≡下一页 / L2≡上一页）：
      // @Builder 参数按值捕获，画布不随层轮换换绑——固定绑定使内容与位置恒一致
      Column() {
        this.slotContent(0)
      }
      .width('100%')
      .height('100%')
      .translate({ x: this.slotX(0) })
      .zIndex(this.slotZ(0))
      .visibility(this.flipMode === 0 && this.simCurHidden
        ? Visibility.None : Visibility.Visible)
      .id(this.layerIdOf(0))

      Column() {
        this.slotContent(1)
      }
      .width('100%')
      .height('100%')
      .translate({ x: this.slotX(1) })
      .zIndex(this.slotZ(1))
      .id(this.layerIdOf(1))

      Column() {
        this.slotContent(-1)
      }
      .width('100%')
      .height('100%')
      .translate({ x: this.slotX(-1) })
      .zIndex(this.slotZ(-1))
      .id(this.layerIdOf(2))

      // 提交覆层：落定页截图顶住换页重建首帧空隙（150ms 揭幕；内容与落定页像素一致）
      if (this.commitOverlayShow && this.sim.pixelMap !== null) {
        Image(this.sim.pixelMap)
          .interpolation(ImageInterpolation.High)
          .width(this.pageWidthVp())
          .height(this.pageHeightVp())
          .zIndex(4)
          .hitTestBehavior(HitTestMode.None)
      }

      if (this.flipMode === 0) {
        // 仿真折叠层（常驻挂载，makeNode 仅首帧执行；显隐由 simNodeShow 控制）
        NodeContainer(this.sim.nodeController)
          .width(this.pageWidthVp())
          .height(this.pageHeightVp())
          .visibility(this.simNodeShow ? Visibility.Visible : Visibility.Hidden)
          .zIndex(5)
          .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height('100%')
    .onClick((event: ClickEvent) => {
      this.onPageTap(event);
    })
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      this.onAreaChanged(newArea);
    })
    .gesture(
      GestureGroup(GestureMode.Exclusive,
      PanGesture({ fingers: 1, direction: PanDirection.Horizontal })
        .onActionStart((event: GestureEvent) => {
          this.hideCommitOverlay();
          if (this.flipMode === 1) {
            if (this.animating) {
              return;
            }
            this.dragVp = 0;
          } else if (this.flipMode === 2) {
            if (this.animating) {
              return;
            }
            this.dragVp = 0;
            this.coverDir = 0;
          } else {
            if (this.simTimer !== -1) {
              // 提交在途自动翻页后，新手势基于新页数据
              this.finishSimFlip();
            } else if (this.simNodeShow) {
              // 残留折叠层清理（异常中断兜底）
              this.simNodeShow = false;
              this.simCurHidden = false;
              this.sim.reset();
            }
            this.panStarted = false;
            this.simDrawing = false;
          }
        })
        .onActionUpdate((event: GestureEvent) => {
          if (this.flipMode === 1) {
            if (this.animating) {
              return;
            }
            let offset: number = event.offsetX;
            if (offset > 0 && !this.hasPrev) {
              offset = 0;
            }
            if (offset < 0 && !this.hasNext) {
              offset = 0;
            }
            const w: number = this.pageWidthVp();
            this.dragVp = Math.max(-w, Math.min(w, offset));
          } else if (this.flipMode === 2) {
            if (this.animating) {
              return;
            }
            const w2: number = this.pageWidthVp();
            // 首次位移定覆盖方向（单向锁定），锁定前校验目标页就绪
            // （canTurn 内部触发预载，未就绪不露页，就绪后本次拖拽继续滑入）。
            if (this.coverDir === 0) {
              if (event.offsetX < 0 && this.hasNext) {
                if (this.canTurn(true)) {
                  this.coverDir = -1;
                }
              } else if (event.offsetX > 0 && this.hasPrev) {
                if (this.canTurn(false)) {
                  this.coverDir = 1;
                }
              }
            }
            if (this.coverDir === -1) {
              this.dragVp = Math.max(-w2, Math.min(0, event.offsetX));
            } else if (this.coverDir === 1) {
              this.dragVp = Math.max(0, Math.min(w2, event.offsetX));
            }
          } else {
            this.onSimPanUpdate(event);
          }
        })
        .onActionEnd((event: GestureEvent) => {
          if (this.flipMode === 1) {
            if (this.animating) {
              return;
            }
            const w: number = this.pageWidthVp();
            const drag: number = this.dragVp;
            if (drag === 0) {
              return;
            }
            const velocityVps: number = Math.abs(event.velocityX);
            const passDistance: boolean = Math.abs(drag) > w * FQ_FLIP_DISTANCE_RATIO;
            const passVelocity: boolean = velocityVps > FQ_FLIP_VELOCITY_VPS;
            if (drag < 0 && this.hasNext && (passDistance || passVelocity)) {
              this.settle(true);
            } else if (drag > 0 && this.hasPrev && (passDistance || passVelocity)) {
              this.settle(false);
            } else {
              this.springBack();
            }
          } else if (this.flipMode === 2) {
            if (this.animating) {
              return;
            }
            const w2: number = this.pageWidthVp();
            const drag2: number = this.dragVp;
            if (drag2 === 0) {
              this.coverDir = 0;
              return;
            }
            const passDistance2: boolean = Math.abs(drag2) > w2 * FQ_FLIP_DISTANCE_RATIO;
            // 速度须与覆盖方向一致才算抛动
            const passVelocity2: boolean = this.coverDir === -1
              ? event.velocityX < -FQ_FLIP_VELOCITY_VPS
              : event.velocityX > FQ_FLIP_VELOCITY_VPS;
            if (this.coverDir === -1 && (passDistance2 || passVelocity2)) {
              this.settleCover(true);
            } else if (this.coverDir === 1 && (passDistance2 || passVelocity2)) {
              this.settleCover(false);
            } else {
              this.springBackCover();
            }
          } else {
            this.onSimPanEnd(event);
          }
        })
        .onActionCancel(() => {
          if (this.flipMode === 1) {
            this.springBack();
          } else if (this.flipMode === 2) {
            this.springBackCover();
          } else if (this.simDrawing) {
            this.startSimAuto(false);
          }
        }),
      PanGesture({ fingers: 1, direction: PanDirection.Up })
        .onActionEnd((event: GestureEvent) => {
          const dy: number = event.offsetY;
          if (dy <= -FQ_FLIP_VSWIPE_VP) {
            this.turnByVerticalSwipe(true);
          }
        }),
      PanGesture({ fingers: 1, direction: PanDirection.Down })
        .onActionUpdate((event: GestureEvent) => {
          if (this.pullEnabled) {
            this.pullDown(Math.max(0, event.offsetY));
          }
        })
        .onActionEnd((event: GestureEvent) => {
          if (this.pullEnabled) {
            this.pullEnd();
            return;
          }
          const dy: number = event.offsetY;
          if (dy >= FQ_FLIP_VSWIPE_VP) {
            this.turnByVerticalSwipe(false);
          }
        })
        .onActionCancel(() => {
          if (this.pullEnabled) {
            this.pullCancel();
          }
        })
      )
    )
  }
}
