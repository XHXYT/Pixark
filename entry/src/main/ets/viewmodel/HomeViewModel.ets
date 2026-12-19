import { PixState } from '../entryability/AppState';
import { PixivIllust, PixivUser, SpotlightArticle, SpotlightResponse, PixivListResult, PixivNovel, SearchUserResult } from '../services/PixivTypes';
import { createLogger } from '../common/utils/Logger';
import { BusinessError } from '@kit.BasicServicesKit';
import { toastUtil } from '../common/utils/ToastUtils';
import { MockData } from '../services/MockData';
import { pixiv } from '../services/PixivService';
import { IIllustSwiperProvider, NovelDetailParams } from '../common/entity/DetailEntity';
import { appSettings, AppMode } from '../common/entity/SettingsModel';
import { muteFilter } from '../services/MuteFilter';
import { fanboxService, FanboxApiError, FanboxPostPage } from '../services/fanbox/FanboxService';
import { FanboxPostItem, FanboxCreatorItem } from '../services/fanbox/FanboxModels';

const logger = createLogger('HomeViewModel')

/** 小说模式推荐作者展示上限（从推荐小说作者中抽样，向插画模式 user/recommended 一页量级看齐） */
const RECOMMENDED_AUTHOR_LIMIT = 30;

/** FANBOX 首页轮播项：创作者 + 从其作品展示图中随机挑选的一张封面 */
interface FanboxBannerItem {
  creator: FanboxCreatorItem;
  coverUrl: string;
}

/** 小说模式首页轮播项：小说封面 + 标题/副标 + 跳转小说 id */
interface NovelBannerItem {
  novelId: number;
  coverUrl: string;
  title: string;
  subtitle: string;
}

@ObservedV2
class HomeViewModel implements IIllustSwiperProvider {
  @Trace spotlightList: SpotlightArticle[] = [];
  @Trace recommendedUsers: PixivUser[] = [];

  // 插画数据
  @Trace recommendedIllusts: PixivIllust[] = [];
  @Trace nextRecommendedUrl: string = '';

  // 小说数据
  @Trace recommendedNovels: PixivNovel[] = [];
  @Trace nextRecommendedNovelUrl: string = '';

  // 小说模式轮播项（推荐小说第 2 页，主列表跳过该页避免重复；异常回退首页推荐头部）
  @Trace novelBannerItems: NovelBannerItem[] = [];

  @Trace hiddenIllustId: number = -1
  @Trace isRefreshRecommend: boolean = false
  @Trace isLoadingMore: boolean = false;
  @Trace isRefreshing: boolean = false
  @Trace isInitialLoading: boolean = true;
  /** 首页加载失败的错误信息（成功后清空；为空表示无错误或已恢复） */
  @Trace loadError: string = '';

  // FANBOX 模式数据（fanbox_mode 首页，FANBOX 登录态独立于 pixiv 登录态）
  @Trace fanboxBannerItems: FanboxBannerItem[] = [];
  @Trace fanboxCreators: FanboxCreatorItem[] = [];
  @Trace fanboxPosts: FanboxPostItem[] = [];
  @Trace fanboxSessionReady: boolean = false;
  @Trace fanboxNextUrl: string = '';
  @Trace fanboxIsLoadingMore: boolean = false;
  // FANBOX 乱序起点：cursor 为起点页游标（空=第一页），fixed 标记本次会话是否已固定起点
  private fanboxStartCursor: string = '';
  private fanboxStartFixed: boolean = false;

  // 已落地数据归属的应用模式。模式切换事件经 emitter 异步投递，从 appSettings 翻转到 resetAndLoad
  // 之间存在渲染窗口（新模式 + 旧数据/旧游标），期间外层 List 布局重建会误触 onReachEnd，
  // 误报"没有更多推荐"。归属模式与当前设置不一致时一律静默拒绝翻页。
  private loadedAppMode: AppMode = AppMode.ILLUST;

  listScroller: Scroller = new Scroller();

  get nestedScrollOptions(): NestedScrollOptions {
    return { scrollForward: NestedScrollMode.PARENT_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST };
  }

  get illustIds(): number[] {
    if (appSettings.app_mode === AppMode.NOVEL) return this.recommendedNovels.map(i => i.id);
    return this.recommendedIllusts.map(i => i.id);
  }

  get hasMore(): boolean {
    if (appSettings.app_mode === AppMode.NOVEL) return !!this.nextRecommendedNovelUrl;
    return !!this.nextRecommendedUrl;
  }

  get isLoading(): boolean { return this.isLoadingMore; }

  /** 主内容是否为空（按当前模式判定；页面错误/骨架组合条件共用） */
  get isMainContentEmpty(): boolean {
    if (appSettings.app_mode === AppMode.FANBOX) {
      return this.fanboxPosts.length === 0;
    }
    return this.recommendedIllusts.length === 0 && this.recommendedNovels.length === 0;
  }

  /** 首屏骨架屏条件（集中判定，避免多布尔组合散落在页面） */
  get canShowSkeleton(): boolean {
    return this.isInitialLoading;
  }

  /** 错误态条件：加载失败且主内容为空 */
  get canShowError(): boolean {
    return this.loadError !== '' && this.isMainContentEmpty;
  }

  async loadMore(): Promise<void> { await this.loadMoreRecommended(); }

  hideCard(id: number) { this.hiddenIllustId = id; }

  restoreIllustVisibility() { this.hiddenIllustId = -1; }

  /** 加载首页数据，返回是否成功（失败供冷启动自动重试判断）；fromRefresh=下拉/双击刷新，FANBOX 乱序模式下刷新保持既有起点不重随 */
  async loadHomeData(fromRefresh: boolean = false): Promise<boolean> {
    if (this.isRefreshing) return true;
    this.isRefreshing = true
    try {
      // FANBOX 模式：首页走 FANBOX 通道（推荐创作者 + 关注流），不依赖 pixiv 登录态
      if (appSettings.app_mode === AppMode.FANBOX) {
        return await this.loadFanboxHomeData(fromRefresh);
      }
      if (!pixiv.isLogin() && !PixState.isTest) return true;

        // 快速双切模式时，在途响应对应的是旧模式：丢弃并按新模式重载，防止数据串台/空列表
        for (let attempt = 0; attempt < 3; attempt++) {
          const modeAtStart: AppMode = appSettings.app_mode;
          // 构建并发任务：亮点 + 推荐作者 + (插画推荐 或者 小说推荐)
          // 小说模式无独立作者推荐接口（/v1/user/recommended 为插画向），
          // 跳过该请求，推荐作者改为从推荐小说作者中随机抽样
          const userTask: Promise<SearchUserResult | null> = modeAtStart === AppMode.NOVEL ? Promise.resolve(null) : pixiv.getUserRecommended();
          const tasks: [Promise<SpotlightResponse>, Promise<SearchUserResult | null>, Promise<PixivListResult>] = [
            pixiv.getSpotlight(),
            userTask,
            modeAtStart === AppMode.NOVEL ? pixiv.getNovelRecommended() : pixiv.getRecommended(true)
          ];

          const results = await Promise.all(tasks);
          // 请求期间模式被再次切换：丢弃过期响应，按新模式重试
          if (appSettings.app_mode !== modeAtStart && attempt < 2) {
            continue;
          }

          // 处理亮点
          this.spotlightList = results[0].spotlight_articles || [];

          // 处理推荐插画 / 小说（按发起请求时的模式归位，避免跨桶错位）
          const recData = results[2];
          if (modeAtStart === AppMode.NOVEL) {
            this.recommendedNovels = muteFilter.filterNovels(recData.novels || []);
            this.nextRecommendedNovelUrl = recData.next_url || '';
            this.recommendedUsers = this.deriveNovelAuthors(this.recommendedNovels);
            // 小说模式轮播：取推荐小说第 2 页（不阻塞首页渲染，主列表跳过该页防重复）
            this.rebuildNovelBanner();
          } else {
            const userData = results[1];
            this.recommendedUsers = userData?.user_previews?.map(up => up.user).filter(Boolean) || [];
            this.recommendedIllusts = muteFilter.filterIllusts(recData.illusts || []);
            this.nextRecommendedUrl = recData.next_url || '';
          }
          this.loadError = '';
          this.loadedAppMode = modeAtStart;
          return true;
        }
        return true;
    } catch (e) {
      const err = e as BusinessError;
      logger.error(`!!! 加载首页数据失败: code[${err.code}], msg[${err.message}]`);
      this.loadError = `[${err.code}] ${err.message || '网络错误'}`;
      return false;
    } finally {
      this.isRefreshing = false
      // 注意：不在这里结束骨架屏。首次加载失败时（冷启动 token/链路未就绪）
      // 由外层重试链（EntryAbility.loadHomeWithRetry / resetAndLoad）在最终结果出来后
      // 调用 endInitialLoading()，避免"骨架屏→空列表→数据迟到再刷一下"的跳变
    }
  }

  /** 结束首页骨架屏（加载 settles 或重试耗尽后调用） */
  endInitialLoading(): void {
    this.isInitialLoading = false;
  }

  /** FANBOX 模式首页数据：推荐创作者（轮播 + 精选）与关注流并行加载；401 转未登录态不算失败 */
  private async loadFanboxHomeData(fromRefresh: boolean): Promise<boolean> {
    this.fanboxSessionReady = fanboxService.hasSession();
    if (!this.fanboxSessionReady) {
      this.fanboxPosts = [];
      this.fanboxNextUrl = '';
    }
    // 推荐创作者与关注流并行加载；推荐失败不阻断主流程
    const tasks: Promise<void>[] = [this.loadFanboxCreators()];
    if (this.fanboxSessionReady) {
      tasks.push(this.loadFanboxHomePosts(fromRefresh));
    }
    try {
      await Promise.all(tasks);
      // 请求期间退出 FANBOX 模式：丢弃过期响应（外层重试链会按新模式重载）
      if (appSettings.app_mode !== AppMode.FANBOX) {
        return false;
      }
      this.loadError = '';
      this.loadedAppMode = AppMode.FANBOX;
      return true;
    } catch (e) {
      const err = e as FanboxApiError;
      if (err.statusCode === 401) {
        // 登录态过期：转为未登录态（登录引导 + 推荐内容照常展示），不算加载失败
        logger.warn(`fanbox session expired (401), switch to guest state`);
        this.fanboxSessionReady = false;
        this.fanboxPosts = [];
        this.fanboxNextUrl = '';
        this.loadError = '';
        return true;
      }
      logger.error(`load fanbox home failed: ${err.message}`);
      this.loadError = err.message || '网络错误';
      return false;
    }
  }

  /**
   * 关注流首页（已登录）。乱序开关开启时：首次进入随机跳过前 0~3 页作为起点（前头每次不同），
   * 刷新（下拉/双击）从既有起点游标原位重拉——列表区域稳定，上滑到顶误触刷新不再跳变内容。
   * 顺序始终为时间序，不做洗牌（洗牌会让 Repeat 全量重挂 + 内容反复重排）。
   */
  private async loadFanboxHomePosts(fromRefresh: boolean): Promise<void> {
    if (fromRefresh && this.fanboxStartFixed) {
      const page: FanboxPostPage = this.fanboxStartCursor.length > 0
        ? await fanboxService.listHome(10, this.fanboxStartCursor)
        : await fanboxService.listHome(10);
      this.fanboxPosts = page.items;
      this.fanboxNextUrl = page.nextUrl;
      return;
    }
    let cursor = '';
    let page: FanboxPostPage = await fanboxService.listHome(10);
    if (appSettings.fanbox_home_shuffle) {
      const skipPages = Math.floor(Math.random() * 4);
      for (let i = 0; i < skipPages && page.nextUrl.length > 0; i++) {
        cursor = page.nextUrl;
        page = await fanboxService.listHome(10, cursor);
      }
    }
    this.fanboxStartCursor = cursor;
    this.fanboxStartFixed = true;
    this.fanboxPosts = page.items;
    this.fanboxNextUrl = page.nextUrl;
  }

  /** 推荐创作者（未登录也可用，失败不阻断主流程），打乱后构建轮播与精选两个不相交子集 */
  private async loadFanboxCreators(): Promise<void> {
    try {
      const list = await fanboxService.listRecommended(40);
      // 打乱顺序：轮播与精选每次刷新组合不同，避免两区顺序雷同的重复感
      for (let i = list.length - 1; i > 0; i--) {
        const j = Math.floor(Math.random() * (i + 1));
        const tmp = list[i];
        list[i] = list[j];
        list[j] = tmp;
      }
      this.buildFanboxBannerItems(list);
      // 精选区排除已进轮播的创作者，取前 15 个
      const bannerIds = new Set<string>();
      this.fanboxBannerItems.forEach((b: FanboxBannerItem) => bannerIds.add(b.creator.creatorId));
      const featured: FanboxCreatorItem[] = [];
      for (const creator of list) {
        if (bannerIds.has(creator.creatorId)) {
          continue;
        }
        featured.push(creator);
        if (featured.length >= 15) {
          break;
        }
      }
      this.fanboxCreators = featured;
    } catch (e) {
      logger.warn(`fanbox listRecommended failed: ${(e as Error).message}`);
    }
  }

  /** 轮播项：取前若干个有作品展示图的创作者，封面从其多张展示图中随机挑一张 */
  private buildFanboxBannerItems(list: FanboxCreatorItem[]): void {
    const items: FanboxBannerItem[] = [];
    for (const creator of list) {
      if (creator.profileImages.length === 0) {
        continue;
      }
      const index = Math.floor(Math.random() * creator.profileImages.length);
      items.push({ creator: creator, coverUrl: creator.profileImages[index] });
      if (items.length >= 5) {
        break;
      }
    }
    this.fanboxBannerItems = items;
  }

  /**
   * 小说模式轮播：取推荐小说第 2 页（主列表翻页时跳过该页，轮播与列表互不重复；
   * 也与搜索页热门标签数据源不同）。无下一页/请求失败时回退首页推荐头部。
   */
  private async rebuildNovelBanner(): Promise<void> {
    if (this.nextRecommendedNovelUrl.length === 0) {
      this.buildNovelBannerItems(this.recommendedNovels);
      return;
    }
    try {
      const data = await pixiv.getNovelRecommended(this.nextRecommendedNovelUrl);
      // 请求期间切走小说模式：丢弃过期响应
      if (appSettings.app_mode !== AppMode.NOVEL) {
        return;
      }
      const novels = data.novels || [];
      if (novels.length === 0) {
        this.buildNovelBannerItems(this.recommendedNovels);
        return;
      }
      // 主列表从第 3 页继续（跳过轮播已用的第 2 页）
      this.nextRecommendedNovelUrl = data.next_url || '';
      this.buildNovelBannerItems(novels);
    } catch (e) {
      logger.warn(`load novel banner page failed: ${(e as BusinessError).message}`);
      this.buildNovelBannerItems(this.recommendedNovels);
    }
  }

  /** 轮播项：小说封面 + 标题 + 作者名，点击进小说详情 */
  private buildNovelBannerItems(novels: PixivNovel[]): void {
    const items: NovelBannerItem[] = [];
    for (const n of novels) {
      if (items.length >= 5) {
        break;
      }
      if (!n.image_urls) {
        continue;
      }
      items.push({
        novelId: n.id,
        coverUrl: n.image_urls.large,
        title: n.title,
        subtitle: n.user ? n.user.name : ''
      });
    }
    this.novelBannerItems = items;
  }

  /** FANBOX 关注流翻页（去重合并） */
  async loadMoreFanboxPosts(): Promise<void> {
    if (this.fanboxIsLoadingMore || this.isRefreshing || this.fanboxNextUrl.length === 0) {
      return;
    }
    // 模式切换窗口期：FANBOX 数据未按新模式落地，静默跳过
    if (appSettings.app_mode !== this.loadedAppMode) {
      return;
    }
    this.fanboxIsLoadingMore = true;
    try {
      const page: FanboxPostPage = await fanboxService.listHome(10, this.fanboxNextUrl);
      const seen = new Set<string>();
      this.fanboxPosts.forEach((p: FanboxPostItem) => seen.add(p.id));
      const merged = this.fanboxPosts.slice();
      for (const post of page.items) {
        if (!seen.has(post.id)) {
          merged.push(post);
          seen.add(post.id);
        }
      }
      this.fanboxPosts = merged;
      this.fanboxNextUrl = page.nextUrl;
    } catch (e) {
      logger.error(`fanbox load more failed: ${(e as Error).message}`);
    } finally {
      this.fanboxIsLoadingMore = false;
    }
  }

  public resetAndLoad() {
    this.recommendedIllusts = [];
    this.recommendedNovels = []; //
    this.recommendedUsers = [];
    this.spotlightList = [];
    this.nextRecommendedUrl = '';
    this.nextRecommendedNovelUrl = ''; //
    this.fanboxBannerItems = [];
    this.fanboxCreators = [];
    this.fanboxPosts = [];
    this.fanboxNextUrl = '';
    this.fanboxStartCursor = '';
    this.fanboxStartFixed = false;
    this.novelBannerItems = [];
    this.fanboxSessionReady = fanboxService.hasSession();
    this.loadError = '';
    this.isInitialLoading = true;
    this.loadHomeData().then(() => {
      this.endInitialLoading();
    });
  }

  async refreshRecommended() {
    if (this.isRefreshRecommend) return;
    // FANBOX 模式：双击刷新走整页重载（保持既有乱序起点）
    if (appSettings.app_mode === AppMode.FANBOX) {
      await this.loadHomeData(true);
      return;
    }
    try {
      this.isRefreshRecommend = true
      let data: PixivListResult;
      if (appSettings.app_mode === AppMode.NOVEL) {
        data = await pixiv.getNovelRecommended();
        this.recommendedNovels = muteFilter.filterNovels(data.novels || []);
        this.nextRecommendedNovelUrl = data.next_url || '';
        this.recommendedUsers = this.deriveNovelAuthors(this.recommendedNovels);
        this.rebuildNovelBanner();
      } else {
        data = await pixiv.getRecommended(true);
        this.recommendedIllusts = muteFilter.filterIllusts(data.illusts || []);
        this.nextRecommendedUrl = data.next_url || '';
      }
      toastUtil.showToast({ message: '刷新成功' });
    } catch (e) {
      toastUtil.showToast({ message: $r('app.string.loading_failed') });
    } finally {
      this.isRefreshRecommend = false
    }
  }

  async loadMoreRecommended() {
    // 加载中/骨架屏期间外层 List 布局重建会误触 onReachEnd，静默跳过
    if (this.isLoadingMore || this.isRefreshing || this.isInitialLoading) return;
    // 模式切换窗口期（emitter 异步投递、resetAndLoad 未执行）：当前数据仍是旧模式的，静默跳过
    if (appSettings.app_mode !== this.loadedAppMode) {
      return;
    }
    if (!this.hasMore) {
      // 模式切换清空列表/数据未就绪时的触底不是真正的"没有更多"，仅在已有内容时提示
      if (this.recommendedIllusts.length > 0 || this.recommendedNovels.length > 0) {
        toastUtil.showToast({ message: $r('app.string.recommend_not_tips') });
      }
      return;
    }
    try {
      this.isLoadingMore = true;

      if (appSettings.app_mode === AppMode.NOVEL) {
        const data = await pixiv.getNovelRecommended(this.nextRecommendedNovelUrl);
        const newNovels = data.novels || [];
        this.nextRecommendedNovelUrl = data.next_url || '';
        this.mergeAndLimitRecommendedNovels(newNovels);
        // 翻页后从新到货小说的作者中补充推荐作者（增量，已展示的保持不动）
        this.appendNovelAuthors(newNovels);
      } else {
        const data = await pixiv.getRecommended(undefined, this.nextRecommendedUrl);
        const newIllusts = data.illusts || [];
        this.nextRecommendedUrl = data.next_url || '';
        this.mergeAndLimitRecommended(newIllusts);
      }
    } catch (e) {
      toastUtil.showToast({ message: $r('app.string.loading_failed') });
    } finally {
      this.isLoadingMore = false;
    }
  }

  /** 小说模式：从推荐小说的作者中随机抽取推荐作者（无独立小说作者推荐接口） */
  private deriveNovelAuthors(novels: PixivNovel[], count: number = RECOMMENDED_AUTHOR_LIMIT): PixivUser[] {
    // 按作者 ID 去重
    const uniqueMap = new Map<number, PixivUser>();
    novels.forEach(n => { if (n.user) uniqueMap.set(n.user.id, n.user); });
    const users = Array.from(uniqueMap.values());
    // Fisher-Yates 洗牌后取前 count 个
    for (let i = users.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1));
      const temp = users[i];
      users[i] = users[j];
      users[j] = temp;
    }
    return users.slice(0, count);
  }

  /** 小说模式翻页：从新到货小说的作者中增量补充推荐作者（已展示的保持不动，补满上限为止） */
  private appendNovelAuthors(newNovels: PixivNovel[]): void {
    const room: number = RECOMMENDED_AUTHOR_LIMIT - this.recommendedUsers.length;
    if (room <= 0) {
      return;
    }
    const shownIds = new Set<number>(this.recommendedUsers.map(u => u.id));
    const uniqueMap = new Map<number, PixivUser>();
    newNovels.forEach(n => {
      if (n.user && !shownIds.has(n.user.id) && !uniqueMap.has(n.user.id)) {
        uniqueMap.set(n.user.id, n.user);
      }
    });
    const candidates: PixivUser[] = Array.from(uniqueMap.values());
    // Fisher-Yates 洗牌后按剩余名额补充
    for (let i = candidates.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1));
      const temp = candidates[i];
      candidates[i] = candidates[j];
      candidates[j] = temp;
    }
    if (candidates.length > 0) {
      this.recommendedUsers = this.recommendedUsers.concat(candidates.slice(0, room));
    }
  }

  // 小说合并去重（过滤屏蔽项）
  private mergeAndLimitRecommendedNovels(newNovels: PixivNovel[]) {
    const filtered = muteFilter.filterNovels(newNovels);
    if (filtered.length === 0) return;
    const uniqueMap = new Map<number, PixivNovel>();
    this.recommendedNovels.forEach(n => uniqueMap.set(n.id, n));
    filtered.forEach(n => { if (!uniqueMap.has(n.id)) uniqueMap.set(n.id, n); });
    this.recommendedNovels = Array.from(uniqueMap.values());
  }

  // 插画合并去重（过滤屏蔽项）
  private mergeAndLimitRecommended(newIllusts: PixivIllust[]) {
    const filtered = muteFilter.filterIllusts(newIllusts);
    if (filtered.length === 0) return;
    const uniqueMap = new Map<number, PixivIllust>();
    this.recommendedIllusts.forEach(i => uniqueMap.set(i.id, i));
    filtered.forEach(i => { if (!uniqueMap.has(i.id)) uniqueMap.set(i.id, i); });
    this.recommendedIllusts = Array.from(uniqueMap.values());
  }

}

export const homeViewModel = new HomeViewModel();
