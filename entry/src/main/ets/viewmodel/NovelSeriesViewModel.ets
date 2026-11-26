import { createLogger } from '../common/utils/Logger';
import { pixiv } from '../services/PixivService';
import { NovelSeriesDetail, PixivNovel } from '../services/PixivTypes';
import { muteFilter } from '../services/MuteFilter';

const logger = createLogger('NovelSeriesVM');

/**
 * 小说系列目录 ViewModel
 * 数据来源 /v2/novel/series，支持分页加载与系列追更
 */
@ObservedV2
export class NovelSeriesViewModel {
  @Trace isLoading: boolean = true;
  @Trace isLoadMore: boolean = false;
  @Trace seriesDetail: NovelSeriesDetail | null = null;
  @Trace novels: PixivNovel[] = [];
  @Trace isWatched: boolean = false;
  @Trace isWatchLoading: boolean = false;

  private seriesId: number = 0;
  private nextUrl: string | null = null;

  constructor(seriesId: number) {
    this.seriesId = seriesId;
  }

  get hasMore(): boolean {
    return this.nextUrl !== null && this.nextUrl.length > 0;
  }

  async fetchSeries(): Promise<void> {
    this.isLoading = true;
    try {
      const res = await pixiv.novelSeries(this.seriesId);
      this.seriesDetail = res.novel_series_detail;
      this.novels = muteFilter.filterNovels(res.novels || []);
      this.nextUrl = res.next_url || null;
      this.isWatched = res.novel_series_detail.watchlist_added ?? false;
    } catch (e) {
      logger.error('fetchSeries error:', e);
    } finally {
      this.isLoading = false;
    }
  }

  async loadMore(): Promise<void> {
    if (!this.hasMore || this.isLoadMore) return;
    this.isLoadMore = true;
    try {
      const res = await pixiv.novelSeries(this.seriesId, this.nextUrl);
      const more = muteFilter.filterNovels(res.novels || []);
      this.novels = [...this.novels, ...more];
      this.nextUrl = res.next_url || null;
    } catch (e) {
      logger.error('loadMore error:', e);
    } finally {
      this.isLoadMore = false;
    }
  }

  /** 追更/取消追更该系列 */
  async toggleWatch(): Promise<void> {
    if (this.isWatchLoading) return;
    this.isWatchLoading = true;
    try {
      const sid = String(this.seriesId);
      if (this.isWatched) {
        await pixiv.watchListNovelDelete(sid);
        this.isWatched = false;
      } else {
        await pixiv.watchListNovelAdd(sid);
        this.isWatched = true;
      }
    } catch (e) {
      logger.error('toggleWatch error:', e);
    } finally {
      this.isWatchLoading = false;
    }
  }
}
