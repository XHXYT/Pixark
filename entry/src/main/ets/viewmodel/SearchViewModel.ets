import { DetailPageParams, IIllustSwiperProvider, NovelDetailParams } from '../common/entity/DetailEntity';
import SearchHistoryInfo from '../common/entity/SearchHistoryInfo';
import { generateSuggestions, SuggestionItem } from '../common/entity/SearchSuggestion';
import { PixState, _PixState } from '../entryability/AppState';
import { PixivIllust, PixivListResult, PixivNovel, PixivTrendingTag, SearchFilterOptions, UserPreview } from '../services/PixivTypes';
import { SearchHistoryTable } from '../common/utils/database/impl/SearchHistoryDao';
import { createLogger } from '../common/utils/Logger';
import { toastUtil } from '../common/utils/ToastUtils';
import { pixiv } from '../services/PixivService';
import { appSettings, AppMode } from '../common/entity/SettingsModel';
import { muteFilter } from '../services/MuteFilter';
import { fanboxService } from '../services/fanbox/FanboxService';
import { FanboxCreatorItem, FanboxFeaturedTag } from '../services/fanbox/FanboxModels';

const logger = createLogger('SearchViewModel')

/** FANBOX 推荐标签兜底热词（精选标签数据不足时补位，纯文字格子） */
const FANBOX_FALLBACK_TAGS: string[] = [
  'VTuber', 'イラスト', '漫画', '音楽', 'ASMR', '写真',
  'ゲーム', 'コスプレ', '小説', 'ボイス', '3Dモデル', 'アニメ'
];

/** 搜索排序方式 */
export type SearchSortOption = 'date_desc' | 'date_asc' | 'popular';
/** 搜索匹配目标 */
export type SearchTargetOption = 'partial_match_for_tags' | 'exact_match_for_tags' | 'title_and_caption' | 'text';

/** 高级过滤条件（R-18/AI 为本地过滤，其余走服务端参数）；@Trace 字段支持面板双向编辑 */
@ObservedV2
export class SearchAdvancedFilter {
  @Trace sort: SearchSortOption = 'date_desc';
  @Trace target: SearchTargetOption = 'partial_match_for_tags';
  @Trace startDate: string = '';
  @Trace endDate: string = '';
  @Trace minBookmark: number = 0;
  @Trace r18: 'all' | 'safe' | 'r18' = 'all';
  @Trace ai: 'all' | 'exclude' | 'only' = 'all';
}


@ObservedV2
class SearchViewModel implements IIllustSwiperProvider {

  // 搜索历史
  @Trace searchHistory: SearchHistoryInfo[] = []
  // 推荐标签
  @Trace trendingTags: PixivTrendingTag[] = [];
  // FANBOX 推荐标签（fanbox_mode：tag.getFeatured 多创作者合并）
  @Trace fanboxTrendingTags: FanboxFeaturedTag[] = [];
  // 搜索建议
  @Trace suggestions: SuggestionItem[] = [];
  // 搜索结果(插画)
  @Trace resultIllusts: PixivIllust[] = []
  // 小说搜索结果
  @Trace resultNovels: PixivNovel[] = []
  @Trace resultUsers: UserPreview[] = []

  @Trace showSuggestions: boolean = false
  @Trace searchHistoryEdit: boolean = false
  @Trace isLoadingMore: boolean = false;

  /** 推荐标签加载失败标记（供落地页标签区错误态展示；成功清零） */
  @Trace trendingLoadFailed: boolean = false;
  /** 推荐标签加载中标记（供落地页标签区加载指示） */
  @Trace trendingLoading: boolean = false;
  /** 搜索结果加载失败标记（供结果区错误态展示；成功清零） */
  @Trace resultLoadFailed: boolean = false;
  /** 搜索结果加载失败的错误详情 */
  @Trace resultLoadError: string = '';
  /** 搜索请求进行中标记（供结果区加载指示；重试时恢复首载加载样式） */
  @Trace isSearching: boolean = false;

  private IllustNextUrl: string = '';
  private novelNextUrl: string = '';
  private userNextUrl: string = '';

  @Trace keyword: string = '';
  @Trace searchType: 'illust' | 'novel' | 'user' = 'illust';

  // 高级过滤条件（面板编辑，应用时触发重搜）
  @Trace advFilter: SearchAdvancedFilter = new SearchAdvancedFilter();

  private lastSearchedIllustKeyword: string = '';
  private lastSearchedNovelKeyword: string = '';
  private lastSearchedUserKeyword: string = '';
  private lastSearchedFanboxKeyword: string = '';

  // FANBOX 创作者搜索结果（fanbox_mode：搜索语义为创作者，不走插画/小说/画师分支）
  @Trace fanboxCreators: FanboxCreatorItem[] = [];
  /** FANBOX 创作者搜索下一页页码（-1 表示没有更多） */
  private fanboxNextPage: number = -1;

  private debounceTimerId: number = -1;
  private searchHistoryDB: SearchHistoryTable | null = null;

  // 嵌套滚动配置
  get nestedScrollOptions(): NestedScrollOptions {
    return {
      scrollForward: NestedScrollMode.PARENT_FIRST,
      scrollBackward: NestedScrollMode.SELF_FIRST,
    };
  }
  get illustIds(): number[] { return this.searchType === 'illust' ? this.resultIllusts.map(i => i.id) : []; }
  get hasMore(): boolean {
    if (this.searchType === 'illust') return !!this.IllustNextUrl;
    if (this.searchType === 'novel') return !!this.novelNextUrl;
    return false;  // 画师模式不支持插画 Swiper 联动
  }
  get isLoading(): boolean { return this.isLoadingMore; }
  async loadMore(): Promise<void> { await this.loadMoreSearchResult(); }

  /**
   * 重置搜索状态
   * 通常在全局模式切换后，或重新进入搜索主页时调用
   */
  private resetSearchState() {
    // 强制将 searchType 对齐到当前全局模式
    this.searchType = appSettings.app_mode === AppMode.NOVEL ? 'novel' : 'illust';
    // 清空所有搜索结果和翻页 URL
    this.resultIllusts = [];
    this.resultNovels = [];
    this.resultUsers = [];
    this.IllustNextUrl = '';
    this.novelNextUrl = '';
    this.userNextUrl = '';
    // 清空缓存的关键词，确保下次搜索会真去请求
    this.lastSearchedIllustKeyword = '';
    this.lastSearchedNovelKeyword = '';
    this.lastSearchedUserKeyword = '';
    // 清空 FANBOX 创作者搜索状态
    this.fanboxCreators = [];
    this.fanboxNextPage = -1;
    this.lastSearchedFanboxKeyword = '';
    // 清空 FANBOX 推荐标签
    this.fanboxTrendingTags = [];
    // 清空当前关键词
    this.keyword = '';
  }

  /** 搜索历史归属模式：FANBOX 搜索语义独立，历史单独记录 */
  private historyMode(): 'illust' | 'novel' | 'fanbox' {
    if (appSettings.app_mode === AppMode.FANBOX) {
      return 'fanbox';
    }
    return appSettings.app_mode === AppMode.NOVEL ? 'novel' : 'illust';
  }

  // 获取数据库实例，实现懒加载
  private getDB(): SearchHistoryTable {
    if (!this.searchHistoryDB) {
      // 确保 Context 存在
      if (!_PixState.Context) {
        logger.error('Context 未初始化！');
        // 抛出错误或返回一个空壳对象防止崩溃，这里建议抛错以便发现
        throw new Error("Database Context is not ready!");
      }
      this.searchHistoryDB = new SearchHistoryTable(_PixState.Context);
    }
    return this.searchHistoryDB;
  }

  // 加载 搜索历史 & 推荐标签
  async loadData() {
    // 每次加载搜索主页数据时，先重置一下状态，避免模式切换后的残留
    this.resetSearchState();
    try {
      // await this.getDB().fixNullSearchType();
      const mode = this.historyMode();
      const values = await this.getDB().queryByMode(mode)
      this.searchHistory = values
    } catch (e) {
      logger.error('[DB_INIT] 加载搜索历史失败: ', e);
    }
    if (appSettings.app_mode === AppMode.FANBOX) {
      // FANBOX 模式：推荐标签走 tag.getFeatured（创作者精选标签合并），不请求 pixiv 热门标签
      this.trendingTags = [];
      await this.loadFanboxTrendingTags();
      return;
    }
    // 立即拉热门标签（Token 过期由 401 自愈等待静默刷新后重试），失败自动重试一次
    await this.loadTrendingTags(true);
  }

  /**
   * FANBOX 推荐标签：推荐创作者（listRecommended）前 8 个的精选标签
   * （tag.getFeatured，带封面+投稿数）并行合并去重，按投稿数降序截 24 个；
   * 结果不足时用内置热词补位（纯文字格子）
   */
  private async loadFanboxTrendingTags(): Promise<void> {
    this.trendingLoading = true;
    this.trendingLoadFailed = false;
    try {
      const creators = await fanboxService.listRecommended(12);
      const seen = new Set<string>();
      const tags: FanboxFeaturedTag[] = [];
      const targets = creators.slice(0, 8);
      const results: FanboxFeaturedTag[][] = await Promise.all(targets.map((c: FanboxCreatorItem) =>
        fanboxService.getFeaturedTags(c.creatorId).catch((): FanboxFeaturedTag[] => [])));
      for (const list of results) {
        for (const t of list) {
          if (seen.has(t.tag)) {
            continue;
          }
          seen.add(t.tag);
          tags.push(t);
        }
      }
      tags.sort((a: FanboxFeaturedTag, b: FanboxFeaturedTag) => b.count - a.count);
      const merged = tags.slice(0, 24);
      // 不足 8 个时补内置热词
      for (const word of FANBOX_FALLBACK_TAGS) {
        if (merged.length >= 12) {
          break;
        }
        if (!seen.has(word)) {
          const t = new FanboxFeaturedTag();
          t.tag = word;
          merged.push(t);
          seen.add(word);
        }
      }
      this.fanboxTrendingTags = merged;
      logger.info(`loadFanboxTrendingTags: ${merged.length} tags`);
    } catch (e) {
      logger.error(`加载 FANBOX 推荐标签失败: ${JSON.stringify(e)}`);
      this.trendingLoadFailed = true;
    } finally {
      this.trendingLoading = false;
    }
  }

  /** 拉取推荐标签；retry 为 true 时失败 2.5s 后自动重试一次（兜底冷启动网络抖动） */
  async loadTrendingTags(retry: boolean = false): Promise<void> {
    this.trendingLoading = true;
    this.trendingLoadFailed = false;
    try {
      // 按发起时的模式请求；请求期间模式被再次切换（快速双切）时丢弃过期标签
      // （新模式的 loadTrendingTags 已在路上的场景由 loadData 重入覆盖）
      const modeAtStart = appSettings.app_mode === AppMode.NOVEL;
      const tags = modeAtStart ? await pixiv.getNovelTrendTags() : await pixiv.getTrendingTags();
      if (appSettings.app_mode === AppMode.NOVEL === modeAtStart) {
        this.trendingTags = tags;
      } else {
        logger.info('丢弃过期热门标签响应：请求期间模式已切换');
      }
    } catch (e) {
      logger.error('加载热门标签失败:', e);
      if (retry) {
        await new Promise<void>((resolve: (value: void) => void) => {
          setTimeout(() => resolve(), 2500);
        });
        await this.loadTrendingTags(false);
      } else {
        this.trendingLoadFailed = true;
      }
    } finally {
      this.trendingLoading = false;
    }
  }

  /** 落地页推荐标签重试入口（按当前模式分发；供标签区错误态重试按钮） */
  async retryTrendingLoad(): Promise<void> {
    if (appSettings.app_mode === AppMode.FANBOX) {
      await this.loadFanboxTrendingTags();
      return;
    }
    await this.loadTrendingTags();
  }

  /** 组装服务端过滤参数（热门排序交给调用方做回退处理） */
  private buildSearchOptions(): SearchFilterOptions {
    const f = this.advFilter;
    return {
      sort: f.sort === 'popular' ? 'popular_desc' : f.sort,
      searchTarget: f.target,
      startDate: f.startDate || undefined,
      endDate: f.endDate || undefined,
      minBookmark: f.minBookmark > 0 ? f.minBookmark : undefined,
    };
  }

  /** R-18/AI 本地过滤：插画 */
  private localFilterIllusts(list: PixivIllust[]): PixivIllust[] {
    const f = this.advFilter;
    let r = list;
    if (f.r18 === 'safe') {
      r = r.filter(i => (i.x_restrict ?? 0) === 0);
    } else if (f.r18 === 'r18') {
      r = r.filter(i => (i.x_restrict ?? 0) > 0);
    }
    if (f.ai === 'exclude') {
      r = r.filter(i => i.illust_ai_type !== 2);
    } else if (f.ai === 'only') {
      r = r.filter(i => i.illust_ai_type === 2);
    }
    return r;
  }

  /** R-18/AI 本地过滤：小说 */
  private localFilterNovels(list: PixivNovel[]): PixivNovel[] {
    const f = this.advFilter;
    let r = list;
    if (f.r18 === 'safe') {
      r = r.filter(n => !n.is_x_restricted && (n.x_restrict ?? 0) === 0);
    } else if (f.r18 === 'r18') {
      r = r.filter(n => n.is_x_restricted || (n.x_restrict ?? 0) > 0);
    }
    if (f.ai === 'exclude') {
      r = r.filter(n => n.novel_ai_type !== 2);
    } else if (f.ai === 'only') {
      r = r.filter(n => n.novel_ai_type === 2);
    }
    return r;
  }

  /** 热门排序回退：免费账号 popular_desc 报错时改用 收藏数过滤 + 新旧排序（Parfait 方案） */
  private fallbackPopularOptions(options: SearchFilterOptions): SearchFilterOptions {
    const fb: SearchFilterOptions = {
      sort: 'date_desc',
      searchTarget: options.searchTarget,
      startDate: options.startDate,
      endDate: options.endDate,
      minBookmark: options.minBookmark && options.minBookmark > 500 ? options.minBookmark : 500,
    };
    return fb;
  }

  /** 插画搜索（含热门排序回退） */
  private async searchIllustWithFallback(word: string): Promise<PixivListResult> {
    const options = this.buildSearchOptions();
    try {
      const result = await pixiv.searchIllust(word, undefined, options);
      this.resultLoadFailed = false;
      this.resultLoadError = '';
      return result;
    } catch (e) {
      if (this.advFilter.sort !== 'popular') {
        logger.error(`搜索插画失败: ${JSON.stringify(e)}`);
        this.resultLoadFailed = true;
        this.resultLoadError = e instanceof Error ? e.message : JSON.stringify(e);
        return { illusts: [], next_url: null };
      }
      logger.info('popular_desc 请求失败，回退收藏数过滤');
      toastUtil.showToast({ message: $r('app.string.popular_fallback') });
      return await pixiv.searchIllust(word, undefined, this.fallbackPopularOptions(options));
    }
  }

  /** 小说搜索（含热门排序回退） */
  private async searchNovelWithFallback(word: string): Promise<PixivListResult> {
    const options = this.buildSearchOptions();
    try {
      const result = await pixiv.searchNovel(word, undefined, options);
      this.resultLoadFailed = false;
      this.resultLoadError = '';
      return result;
    } catch (e) {
      if (this.advFilter.sort !== 'popular') {
        logger.error(`搜索小说失败: ${JSON.stringify(e)}`);
        this.resultLoadFailed = true;
        this.resultLoadError = e instanceof Error ? e.message : JSON.stringify(e);
        return { novels: [], next_url: null };
      }
      logger.info('novel popular_desc 请求失败，回退收藏数过滤');
      toastUtil.showToast({ message: $r('app.string.popular_fallback') });
      return await pixiv.searchNovel(word, undefined, this.fallbackPopularOptions(options));
    }
  }

  async doSearch(force: boolean = false) {
    if (!this.keyword) return;
    this.showSuggestions = false

    // FANBOX 模式：搜索 FANBOX 创作者
    if (appSettings.app_mode === AppMode.FANBOX) {
      if (!force && this.keyword === this.lastSearchedFanboxKeyword) return;
      this.resultLoadFailed = false;
      this.resultLoadError = '';
      this.isSearching = true;
      try {
        const page = await fanboxService.searchCreators(this.keyword, 0);
        this.fanboxCreators = page.items;
        this.fanboxNextPage = page.nextPage;
        this.lastSearchedFanboxKeyword = this.keyword;
      } catch (e) {
        logger.error(`[FANBOX 创作者搜索失败] ${JSON.stringify(e)}`);
        this.resultLoadFailed = true;
        this.resultLoadError = e instanceof Error ? e.message : JSON.stringify(e);
      } finally {
        this.isSearching = false;
      }
      return;
    }

    let shouldRequest = true;
    if (!force) {
      if (this.searchType === 'illust' && this.keyword === this.lastSearchedIllustKeyword) shouldRequest = false;
      else if (this.searchType === 'novel' && this.keyword === this.lastSearchedNovelKeyword) shouldRequest = false;
      else if (this.searchType === 'user' && this.keyword === this.lastSearchedUserKeyword) shouldRequest = false;
    }
    if (!shouldRequest) return;

    this.resultLoadFailed = false;
    this.resultLoadError = '';
    this.isSearching = true;
    try {
      if (this.searchType === 'illust') {
        const data = await this.searchIllustWithFallback(this.keyword);
        this.resultIllusts = this.localFilterIllusts(muteFilter.filterIllusts(data.illusts as PixivIllust[]));
        this.IllustNextUrl = data.next_url || '';
        this.lastSearchedIllustKeyword = this.keyword;
      }
      // 小说搜索逻辑
      else if (this.searchType === 'novel') {
        const data = await this.searchNovelWithFallback(this.keyword);
        this.resultNovels = this.localFilterNovels(muteFilter.filterNovels(data.novels || []));
        this.novelNextUrl = data.next_url || '';
        this.lastSearchedNovelKeyword = this.keyword;
      }
      else {
        const data = await pixiv.searchUser(this.keyword);
        this.resultUsers = data.user_previews;
        this.userNextUrl = data.next_url || '';
        this.lastSearchedUserKeyword = this.keyword;
      }
    } catch (e) {
      logger.error(`[搜索异常] ${JSON.stringify(e)}`);
      this.resultLoadFailed = true;
      this.resultLoadError = e instanceof Error ? e.message : JSON.stringify(e);
    } finally {
      this.isSearching = false;
    }
  }

  /** 搜索结果重试入口（供结果区错误态重试按钮；失败时 lastSearchedXxx 未更新，重发当前关键词） */
  retryLastSearch(): void {
    this.doSearch(true);
  }

  // 加载更多
  async loadMoreSearchResult() {
    if (this.isLoadingMore) return; // 防抖

    // FANBOX 模式：加载更多创作者
    if (appSettings.app_mode === AppMode.FANBOX) {
      if (this.fanboxNextPage < 0 || this.lastSearchedFanboxKeyword.length === 0) {
        if (this.fanboxCreators.length > 0) {
          toastUtil.showToast({ message: $r('app.string.search_not_tips') });
        }
        return;
      }
      this.isLoadingMore = true;
      try {
        const page = await fanboxService.searchCreators(this.lastSearchedFanboxKeyword, this.fanboxNextPage);
        // 翻页去重
        const seen = new Set<string>();
        this.fanboxCreators.forEach((c: FanboxCreatorItem) => seen.add(c.creatorId));
        const merged = this.fanboxCreators.slice();
        for (const c of page.items) {
          if (!seen.has(c.creatorId)) {
            merged.push(c);
            seen.add(c.creatorId);
          }
        }
        this.fanboxCreators = merged;
        this.fanboxNextPage = page.nextPage;
      } catch (e) {
        logger.error(`[FANBOX 搜索加载更多失败] ${JSON.stringify(e)}`);
      } finally {
        this.isLoadingMore = false;
      }
      return;
    }

    const nextUrl = this.searchType === 'illust' ? this.IllustNextUrl :
      this.searchType === 'novel' ? this.novelNextUrl : this.userNextUrl;

    if (!nextUrl) {
      if ((this.searchType === 'illust' && this.resultIllusts.length > 0) ||
        (this.searchType === 'novel' && this.resultNovels.length > 0) ||
        (this.searchType === 'user' && this.resultUsers.length > 0)) {
        toastUtil.showToast({ message: $r('app.string.search_not_tips') });
      }
      return;
    }

    this.isLoadingMore = true;
    try {
      if (this.searchType === 'illust') {
        const data = await pixiv.searchIllust('', nextUrl);
        if (data.illusts)
        this.resultIllusts.push(...this.localFilterIllusts(muteFilter.filterIllusts(data.illusts)));
        this.IllustNextUrl = data.next_url || '';
      } else if (this.searchType === 'novel') {
        const data = await pixiv.searchNovel('', nextUrl);
        if (data.novels) this.resultNovels.push(...this.localFilterNovels(muteFilter.filterNovels(data.novels)));
        this.novelNextUrl = data.next_url || '';
      }  else {
        const data = await pixiv.searchUser('', nextUrl);
        this.resultUsers.push(...data.user_previews);
        this.userNextUrl = data.next_url || '';
      }
    } catch (e) {
      logger.error(`[加载更多失败] 错误详情: ${JSON.stringify(e)}`);
    } finally {
      this.isLoadingMore = false;
    }
  }

  /**
   * 记录外部入口（搜索历史 / 推荐标签 / 详情页标签）发起的搜索关键词到历史库，
   * 不触发数字 ID 跳转语义（与 handleSearchInput 区分，标签名哪怕是纯数字也按搜索处理）
   */
  recordSearchKeyword(keyword: string): void {
    const text = keyword.trim();
    if (!text) return;
    try {
      const mode = this.historyMode();
      this.getDB().saveOrUpdate(text, mode).then(async () => {
        const values = await this.getDB().queryByMode(mode);
        this.searchHistory = values;
      });
    } catch (e) {
      logger.error('[记录搜索历史失败] ', e);
    }
  }

  /**
   * 从搜索建议点击或搜索框提交时调用
   * 先判断是否为纯数字 ID，若是则跳转详情；否则执行关键词搜索
   */
  async handleSearchInput(input: string, type: 'illust' | 'user' | 'novel' = 'illust', force = false) {
    const text = input.trim();
    // 存数据库
    const currentMode = this.historyMode();
    this.getDB().saveOrUpdate(text, currentMode).then(async () => {
      const values = await this.getDB().queryByMode(currentMode)
      this.searchHistory = values
    })
    if (!text) return;
    // FANBOX 模式：creatorId 为字符串，无纯数字 ID 跳转语义，直接关键词搜索创作者
    if (appSettings.app_mode === AppMode.FANBOX) {
      this.doSearch(force);
      return;
    }
    // 判断是否为纯数字（作品 ID 或用户 ID）
    const isNumber = /^\d+$/.test(text);
    if (isNumber) {
      const id = Number(text);
      if (type == 'illust') {
        // 跳转至插画详情页
        const params: DetailPageParams = { id: id };
        PixState.pushPage('illust_detail', params, true);
      } else if (type == 'novel') {
        // 跳转至小说详情页
        const params: NovelDetailParams = { id: id };
        PixState.pushPage('novel_detail', params, true);
      } else {
        // 跳转至画师详情页
        const params: DetailPageParams = { id: id };
        PixState.pushPage('user_detail', params, true);
      }
      return;
    }
    // 非数字，当成关键词搜索
    this.doSearch(force);
  }

  handleIllustClick(illust: PixivIllust) {
    // 判断是否处于真正的插画列表上下文中
    const isIllustContext = this.searchType === 'illust';
    // 计算索引
    const index = isIllustContext ? this.resultIllusts.findIndex(i => i.id === illust.id) : 0;

    const params: DetailPageParams = {
      id: illust.id,
      // 只有在插画上下文才传 Provider，关注页传 undefined！
      swiperProvider: isIllustContext ? this : undefined,
      swiperIndex: index >= 0 ? index : 0,
      // 数据兜底, 如果 illust 对象没有 user 信息，说明是残缺数据，强制置空，让详情页自己拉
      illust: illust.user ? illust : undefined
    };
    // 跳转详情页
    PixState.pushPage('illust_detail', params, true);
  }

  handleNovelClick(novel: PixivNovel) {
    // TODO: 跳转小说详情
    logger.info(`[handleNovelClick] Clicked novel: ${novel.id}`);
  }

  handleLongPressGesture(item: PixivTrendingTag) {
    // 长按进入详情页：热门标签内嵌对象（illust 字段）始终是插画
    // （小说模式 /v1/trending-tags/novel 内嵌的也是插画 id，传给小说详情必 404），
    // 无论哪种模式都跳插画详情，顺带传入完整对象免二次请求
    const params: DetailPageParams = { id: item.illust.id, illust: item.illust };
    PixState.pushPage('illust_detail', params, true);
  }

  updateSuggestions(input: string) {
    // FANBOX 模式：无标签联想数据源，不展示搜索建议
    if (appSettings.app_mode === AppMode.FANBOX) {
      this.showSuggestions = false;
      this.suggestions = [];
      return;
    }
    this.showSuggestions = true
    if (this.debounceTimerId !== -1) {
      clearTimeout(this.debounceTimerId);
    }
    if (!input || input.trim().length === 0) {
      this.suggestions = [];
      return;
    }
    this.debounceTimerId = setTimeout(() => {
      const tags = this.trendingTags || [];
      const resultList = generateSuggestions(input.trim(), tags, [
        toastUtil.getResourceString(appSettings.app_mode === AppMode.NOVEL
          ? $r('app.string.jump_novel') : $r('app.string.jump_illusst')),
        toastUtil.getResourceString($r('app.string.jump_user')),
        toastUtil.getResourceString($r('app.string.search'))], appSettings.app_mode === AppMode.NOVEL);
      this.suggestions = resultList;
    }, 300);
  }

  clearSearchHistory() {
    toastUtil.showDialog({
      title: $r('app.string.tips'),
      message: $r('app.string.confirm_clear_search_history'),
      buttons: [
        { text: $r('app.string.cancel'), color: '#999999' },
        { text: $r('app.string.clear'), color: '#FF0000' }
      ]
    }, async (err, data) => {
      if (data?.index === 1) {
        // 只清空当前模式的历史
        const currentMode = this.historyMode();
        await this.getDB().clearAll(currentMode)
        this.searchHistory = []
        this.searchHistoryEdit = false
      }
    });
  }

  async deleteSearch(id: number) {
    await this.getDB().deleteByID(id)
    this.searchHistory = this.searchHistory.filter((item) => item.id != id)
    if (this.searchHistory.length == 0) {
      this.searchHistoryEdit = false
    }
  }

}

export const searchVM = new SearchViewModel();
