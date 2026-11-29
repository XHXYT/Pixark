import { WatchListSeriesModel } from '../services/PixivTypes';
import { createLogger } from '../common/utils/Logger';
import { toastUtil } from '../common/utils/ToastUtils';
import { pixiv } from '../services/PixivService';

const logger = createLogger('NovelWatchViewModel')

/**
 * 小说追更页 ViewModel：在追小说系列列表（watchListNovel）
 */
@ObservedV2
class NovelWatchViewModel {

  @Trace watchSeries: WatchListSeriesModel[] = []
  @Trace nextUrl: string = ''
  @Trace isLoading: boolean = false
  @Trace isRefreshing: boolean = false
  @Trace loaded: boolean = false

  /** 进入页面时按需加载 */
  initIfNeeded(): void {
    if (!this.loaded && !this.isLoading && !this.isRefreshing) {
      this.loadWatchList()
    }
  }

  /** 加载在追小说系列（第一页，下拉刷新复用） */
  async loadWatchList(): Promise<void> {
    if (this.isLoading || this.isRefreshing) return
    this.isRefreshing = true
    try {
      const data = await pixiv.watchListNovel()
      this.watchSeries = data.series || []
      this.nextUrl = data.next_url || ''
      this.loaded = true
    } catch (e) {
      logger.error(`加载在追小说失败: ${JSON.stringify(e)}`)
      toastUtil.showToast({ message: $r('app.string.loading_failed') })
    } finally {
      this.isRefreshing = false
    }
  }

  /** 页面重新显示时刷新（可能从系列页追更/取消追更了） */
  refreshIfLoaded(): void {
    if (this.loaded && !this.isLoading && !this.isRefreshing) {
      this.loadWatchList()
    }
  }

  /** 加载更多在追系列 */
  async loadMoreWatch(): Promise<void> {
    if (this.isLoading || this.isRefreshing || !this.nextUrl) return
    this.isLoading = true
    try {
      const data = await pixiv.watchListNovel(this.nextUrl)
      this.nextUrl = data.next_url || ''
      const list = data.series || []
      const uniqueMap = new Map<number, WatchListSeriesModel>()
      this.watchSeries.forEach(s => uniqueMap.set(s.id, s))
      list.forEach(s => {
        if (!uniqueMap.has(s.id)) uniqueMap.set(s.id, s)
      })
      this.watchSeries = Array.from(uniqueMap.values())
    } catch (e) {
      logger.error(`加载更多在追小说失败: ${JSON.stringify(e)}`)
      toastUtil.showToast({ message: $r('app.string.loading_failed') })
    } finally {
      this.isLoading = false
    }
  }

  /** 取消追更，返回是否成功（本地列表同步移除） */
  async unwatch(seriesId: number): Promise<boolean> {
    try {
      await pixiv.watchListNovelDelete(String(seriesId))
      this.watchSeries = this.watchSeries.filter(s => s.id !== seriesId)
      return true
    } catch (e) {
      logger.error(`取消追更失败: ${JSON.stringify(e)}`)
      return false
    }
  }
}

export const novelWatchVM = new NovelWatchViewModel()
