import { AbilityConstant, Want } from '@kit.AbilityKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { createLogger } from './Logger'
import { PixState, _PixState } from '../../entryability/AppState'
import { DetailPageParams, NovelDetailParams } from '../entity/DetailEntity'
import { AppMode, appSettings } from '../entity/SettingsModel'
import { moreVM } from '../../viewmodel/MoreViewModel'

const logger = createLogger('Continuation')

/** 可接续（跨端迁移）的目标路由 */
const CONTINUABLE_ROUTES: string[] = ['illust_detail', 'novel_detail', 'fanbox_post_detail']

/** 应用接续传输的页面上下文：仅基本类型字段，可整体放入 wantParam */
export class ContinuationPayload {
  /** 目标路由名（CONTINUABLE_ROUTES 之一） */
  route: string = ''
  /** 插画/小说 ID（illust_detail / novel_detail） */
  contentId: number = 0
  /** 小说详情页是否处于阅读模式（接续后直接进入阅读） */
  autoEnterReading: boolean = false
  /** FANBOX 投稿 ID（fanbox_post_detail） */
  fanboxPostId: string = ''
  /** 小说阅读进度百分比（0-100，-1 = 未上报；本机进度不入接续则对端从头开始） */
  novelProgress: number = -1
  /** 小说分页模式精确阅读位置（'p2:段:字'，空串 = 无） */
  novelPos: string = ''
}

/**
 * 应用接续（跨端迁移）工具：
 * 源端：详情页登记当前可接续页面，onContinue 时序列化进 wantParam
 * 目标端：onCreate/onNewWant 解析 want 暂存，导航就绪后消费推入对应页面
 * 语义：记录「最近浏览的可接续页面」，随浏览实时更新，不随页面销毁清除
 */
export class ContinuationUtil {

  /** 源端：最近一次浏览的可接续页面（各详情页 onReady/onShown 时登记） */
  private static current: ContinuationPayload | null = null

  /** 目标端：待恢复页面（冷启动/未登录暂存，导航就绪后消费） */
  private static pending: ContinuationPayload | null = null

  /** 登记当前可接续页面（详情页 onReady / onShown / 阅读模式切换时调用） */
  static updateCurrent(payload: ContinuationPayload): void {
    ContinuationUtil.current = payload
  }

  /** 构造小说详情接续数据 */
  static buildNovelPayload(novelId: number, autoEnterReading: boolean): ContinuationPayload {
    const p = new ContinuationPayload()
    p.route = 'novel_detail'
    p.contentId = novelId
    p.autoEnterReading = autoEnterReading
    // 同本书重建登记时保留已上报的阅读进度（onNaviShown 重进不丢进度）
    const c = ContinuationUtil.current
    if (c !== null && c.route === 'novel_detail' && c.contentId === novelId) {
      p.novelProgress = c.novelProgress
      p.novelPos = c.novelPos
    }
    return p
  }

  /** 构造插画详情接续数据 */
  static buildIllustPayload(illustId: number): ContinuationPayload {
    const p = new ContinuationPayload()
    p.route = 'illust_detail'
    p.contentId = illustId
    return p
  }

  /** 构造 FANBOX 投稿详情接续数据 */
  static buildFanboxPostPayload(postId: string): ContinuationPayload {
    const p = new ContinuationPayload()
    p.route = 'fanbox_post_detail'
    p.fanboxPostId = postId
    return p
  }

  /** 更新当前登记小说的阅读状态（进入/退出阅读模式时调用，非小说登记时忽略） */
  static updateNovelReading(novelId: number, reading: boolean): void {
    const c = ContinuationUtil.current
    if (c !== null && c.route === 'novel_detail' && c.contentId === novelId) {
      c.autoEnterReading = reading
    }
  }

  /** 更新当前登记小说的阅读进度（滚动/翻页保存进度时调用，非本书登记时忽略） */
  static updateNovelProgress(novelId: number, progress: number, pos: string): void {
    const c = ContinuationUtil.current
    if (c !== null && c.route === 'novel_detail' && c.contentId === novelId) {
      c.novelProgress = progress
      c.novelPos = pos
    }
  }

  /** 源端 onContinue：把当前页面上下文序列化进 wantParam */
  static serializeToWantParam(wantParam: Record<string, Object>): void {
    wantParam['version'] = 1
    // 接续总开关关闭：不携带页面数据（对端按普通启动处理）
    if (!appSettings.app_continuation) {
      return
    }
    const c = ContinuationUtil.current
    if (c === null) {
      return
    }
    wantParam['cont_route'] = c.route
    wantParam['cont_content_id'] = c.contentId
    wantParam['cont_auto_reading'] = c.autoEnterReading
    wantParam['cont_fanbox_post_id'] = c.fanboxPostId
    wantParam['cont_novel_progress'] = c.novelProgress
    wantParam['cont_novel_pos'] = c.novelPos
  }

  /** 目标端：从 want.parameters 解析接续数据（无接续数据返回 null） */
  static parseFromWant(want: Want): ContinuationPayload | null {
    try {
      const raw = want.parameters
      if (raw === undefined || raw === null) {
        return null
      }
      const routeObj = raw['cont_route']
      if (typeof routeObj !== 'string' || CONTINUABLE_ROUTES.indexOf(routeObj) < 0) {
        return null
      }
      const payload = new ContinuationPayload()
      payload.route = routeObj
      const idObj = raw['cont_content_id']
      if (typeof idObj === 'number' && idObj > 0) {
        payload.contentId = idObj
      }
      const readingObj = raw['cont_auto_reading']
      if (typeof readingObj === 'boolean') {
        payload.autoEnterReading = readingObj
      }
      const postObj = raw['cont_fanbox_post_id']
      if (typeof postObj === 'string') {
        payload.fanboxPostId = postObj
      }
      const progressObj = raw['cont_novel_progress']
      if (typeof progressObj === 'number') {
        payload.novelProgress = progressObj
      }
      const novelPosObj = raw['cont_novel_pos']
      if (typeof novelPosObj === 'string') {
        payload.novelPos = novelPosObj
      }
      if (!ContinuationUtil.isValid(payload)) {
        return null
      }
      return payload
    } catch (e) {
      logger.error(`parseFromWant failed: ${(e as Error).message}`)
      return null
    }
  }

  /** 暂存待恢复页面（目标端导航未就绪/未登录时） */
  static setPending(payload: ContinuationPayload): void {
    ContinuationUtil.pending = payload
  }

  /** 当前可见的可接续详情页数量（>0 时任务声明为可接续，对端接续图标按此显隐） */
  private static visibleContinuableCount: number = 0

  /** 详情页显示时调用：登记可接续页面并声明任务可接续（对端出现接续图标） */
  static enterContinuable(payload: ContinuationPayload): void {
    ContinuationUtil.visibleContinuableCount++
    ContinuationUtil.updateCurrent(payload)
    ContinuationUtil.applyContinueState()
  }

  /** 详情页隐藏时调用：撤销可接续声明（被覆盖/返回时对端接续图标消失） */
  static leaveContinuable(): void {
    if (ContinuationUtil.visibleContinuableCount > 0) {
      ContinuationUtil.visibleContinuableCount--
    }
    ContinuationUtil.applyContinueState()
  }

  /** 按是否有可见可接续页面声明任务接续状态（控制对端接续图标显隐） */
  private static applyContinueState(): void {
    const ctx = _PixState.Context
    if (!ctx) {
      return
    }
    const active = appSettings.app_continuation && ContinuationUtil.visibleContinuableCount > 0
    const target = active ? AbilityConstant.ContinueState.ACTIVE : AbilityConstant.ContinueState.INACTIVE
    ctx.setMissionContinueState(target)
      .then(() => {
        logger.info(`Mission continue state -> ${active ? 'ACTIVE' : 'INACTIVE'}`)
      })
      .catch((e: BusinessError) => {
        logger.error(`setMissionContinueState failed: ${JSON.stringify(e)}`)
      })
  }

  /** 设置页接续开关变化后调用：立即按新开关刷新任务可接续声明 */
  static refreshContinueState(): void {
    ContinuationUtil.applyContinueState()
  }

  /** 目标端导航就绪后调用：消费暂存的接续页面并推入导航（无待恢复项返回 false） */
  static takePendingAndRestore(): boolean {
    const p = ContinuationUtil.pending
    if (p === null) {
      return false
    }
    ContinuationUtil.pending = null
    return ContinuationUtil.restore(p)
  }

  /** 推入接续页面（目标端已就绪时直接调用；参数无效返回 false） */
  static restore(payload: ContinuationPayload): boolean {
    // 接续总开关关闭：目标端忽略接续数据
    if (!appSettings.app_continuation) {
      return false
    }
    if (!ContinuationUtil.isValid(payload)) {
      return false
    }
    // 模式对齐：接续内容与目标端当前模式不符时先切换到对应模式
    // （复用手动切换链路 switchToAppMode：清栈回主页 + 广播重载；模式相同则内部静默跳过）
    const targetMode: AppMode = payload.route === 'novel_detail' ? AppMode.NOVEL
      : payload.route === 'fanbox_post_detail' ? AppMode.FANBOX
      : AppMode.ILLUST;
    moreVM.switchToAppMode(targetMode);
    if (payload.route === 'illust_detail') {
      const params: DetailPageParams = { id: payload.contentId }
      PixState.pushPage('illust_detail', params, true)
      return true
    }
    if (payload.route === 'novel_detail') {
      const params: NovelDetailParams = { id: payload.contentId, autoEnterReading: payload.autoEnterReading }
      // 携带源端阅读进度：对端恢复阅读位置时优先于其本机进度
      if (payload.novelProgress >= 0) {
        params.contProgress = payload.novelProgress
      }
      if (payload.novelPos !== '') {
        params.contPos = payload.novelPos
      }
      PixState.pushPage('novel_detail', params, true)
      return true
    }
    // fanbox_post_detail：路由参数兼容裸 postId 字符串
    PixState.pushPage('fanbox_post_detail', payload.fanboxPostId, true)
    return true
  }

  /** 校验 payload 携带的关键参数是否完整 */
  private static isValid(payload: ContinuationPayload): boolean {
    if (payload.route === 'fanbox_post_detail') {
      return payload.fanboxPostId.length > 0
    }
    return payload.contentId > 0
  }
}
