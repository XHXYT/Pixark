import { UserDetailParams } from '../common/entity/UserDetailEntity';
import { PixState } from '../entryability/AppState';
import { PixivIllust, PixivNovel, PixivUser, UserDetailResponse } from '../services/PixivTypes';
import { createLogger } from '../common/utils/Logger';
import { toastUtil } from '../common/utils/ToastUtils';
import { pixiv } from '../services/PixivService';
import { DetailPageParams, IIllustSwiperProvider } from '../common/entity/DetailEntity';
import { muteFilter } from '../services/MuteFilter';
import { UserFollowInteraction } from '../common/entity/InteractionState';

const logger = createLogger('UserDetailViewModel')

@ObservedV2
export class UserDetailViewModel implements IIllustSwiperProvider {

  // 预加载的用户数据（用于瞬间显示）
  @Trace preUserData: PixivUser | null = null;
  // 完整的用户详情
  @Trace userData: UserDetailResponse | null = null;
  /** 关注交互状态（本地可观观测层，嵌套模型修改统一经它同步） */
  @Trace followInteraction: UserFollowInteraction = new UserFollowInteraction()
  get isFollow(): boolean {
    return this.followInteraction.isFollow
  }
  @Trace isDetailLoading: boolean = false;
  // 统一的加载更多防抖状态
  @Trace isLoadingMore: boolean = false;

  // 分段控制器索引 (0: 作品, 1: 收藏, 2: 详情)
  @Trace tabIndex: number = 0;

  // --- 作品相关 ---
  @Trace userIllusts: PixivIllust[] = [];
  @Trace isIllustLoading: boolean = false;
  /** 作品类型筛选：插画作 / 漫画作 / 小说（pixiv 接口各自独立查询） */
  @Trace worksType: 'illust' | 'manga' | 'novel' = 'illust';
  private nextIllustUrl: string = '';
  private currentUserId: number = 0;

  // --- 用户小说相关 ---
  @Trace userNovels: PixivNovel[] = [];
  @Trace isNovelLoading: boolean = false;
  private nextNovelUrl: string = '';
  private hasLoadedNovels: boolean = false;

  // --- 收藏相关 ---
  @Trace userBookmarks: PixivIllust[] = [];
  @Trace isBookmarkLoading: boolean = false;
  private nextBookmarkUrl: string = '';

  // 记录是否已经加载过
  private hasLoadedIllusts: boolean = false;
  private hasLoadedBookmarks: boolean = false;

  // 嵌套滚动配置
  get nestedScrollOptions(): NestedScrollOptions {
    return {
      scrollForward: NestedScrollMode.PARENT_FIRST,
      scrollBackward: NestedScrollMode.SELF_FIRST,
    };
  }

  // 动态获取当前展示的插画 ID 列表 (根据当前 Tab 决定)
  get illustIds(): number[] {
    return this.currentIllustList.map(i => i.id);
  }

  // 动态判断当前列表是否还有更多数据
  get hasMore(): boolean {
    if (this.tabIndex === 0) {
      return this.worksType === 'novel' ? !!this.nextNovelUrl : !!this.nextIllustUrl; // 作品
    }
    if (this.tabIndex === 1) return !!this.nextBookmarkUrl;   // 收藏
    return false; // 详情 Tab
  }

  get isLoading(): boolean {
    return this.isLoadingMore;
  }

  async loadMore(): Promise<void> {
    await this.loadMoreCurrentData();
  }

  async onReady(ctx: NavDestinationContext, params: UserDetailParams) {
    const userId = params.id;
    // 初始化状态
    this.userIllusts = [];           // 清空作品列表
    this.userBookmarks = [];         // 清空收藏列表
    this.userData = null;            // 清空详情数据（避免闪现上一个用户的信息）

    this.nextIllustUrl = '';         // 重置作品分页
    this.nextBookmarkUrl = '';       // 重置收藏分页
    this.nextNovelUrl = '';          // 重置小说分页
    this.userNovels = [];            // 清空小说列表

    this.hasLoadedIllusts = false;   // 重置“已加载”标志位
    this.hasLoadedBookmarks = false; // 重置“已加载”标志位
    this.hasLoadedNovels = false;    // 重置“已加载”标志位
    this.tabIndex = 0;               // 默认回到第一个 Tab (作品)
    // 按来源作品类型定位筛选：插画详情进入显示插画，漫画详情进入显示漫画，小说详情进入显示小说
    this.worksType = params.worksType === 'manga' ? 'manga' : (params.worksType === 'novel' ? 'novel' : 'illust');
    this.currentUserId = userId;     // 记录当前用户 ID（详情未加载完成时切换类型用）
    // 页面初始化
    logger.debug(`[onReady] Start. UserId: ${userId}, HasPreUserData:${!!params.user}`);
    // 初始化预加载数据
    if (params.user) {
      this.preUserData = params.user;
      this.followInteraction.syncFrom(params.user);
      logger.debug(`[onReady] PreUserData applied. Name: ${params.user.name}, IsFollow: ${params.user.is_followed}`);
    }
    // 加载用户详细资料
    this.loadUserDetail(userId);
    // 预加载第一个 Tab 的数据（作品，按来源类型分流）
    if (this.tabIndex === 0) {
      if (this.worksType === 'novel') {
        this.loadUserNovels(userId);
      } else {
        this.loadUserIllusts(userId);
      }
    }
  }

  // --- 核心数据加载 ---
  async loadUserDetail(userId: number) {
    this.isDetailLoading = true;
    logger.debug(`[loadUserDetail] Requesting userId=${userId}`);

    try {
      const data = await pixiv.getUserDetail(userId);
      this.userData = data;
      // 更新关注状态
      this.followInteraction.syncFrom(data.user ?? null);
      const userName = data.user?.name || '未知用户';
      const followCount = data.profile?.total_follow_users ?? 0;
      const hasBackground = !!data.profile?.background_image_url;
      const comment = data.user?.comment || '';
      logger.debug(
        `[loadUserDetail] Success. Name: ${userName}, ` +
          `FollowCount: ${followCount}, Background:${hasBackground}, ` +
          `HasComment: ${comment.length > 0}`
      );
      // 清理预加载数据
      this.preUserData = null;
    } catch (e) {
      logger.error(`[loadUserDetail] Failed name: ${e.name}, message: ${e.message}`);
      toastUtil.showToast({ message: `加载用户信息失败, ${e.message}` });
    } finally {
      this.isDetailLoading = false;
    }
  }

  async loadUserIllusts(userId: number, url?: string) {
    const isLoadMore = !!url;
    // 防止重复请求
    if (!isLoadMore && this.hasLoadedIllusts) {
      logger.debug(`[loadUserIllusts] Skipped (already loaded). UserId: ${userId}`);
      return;
    }
    this.isIllustLoading = true;
    logger.debug(`[loadUserIllusts] ${isLoadMore ? 'LoadMore' : 'Init'}. UserId: ${userId}, NextUrl: ${url ? 'Exists' : 'None'}`);

    try {
      // worksType 为小说时插画接口不适用（switchWorksType 已分流，此处仅插画/漫画）
      const type: 'illust' | 'manga' = this.worksType === 'manga' ? 'manga' : 'illust';
      const data = await pixiv.getUserIllusts(userId, type, url);
      const newIllusts = muteFilter.filterIllusts(data.illusts || []);

      if (isLoadMore) {
        this.userIllusts.push(...newIllusts);
      } else {
        this.userIllusts = newIllusts;
      }

      this.nextIllustUrl = data.next_url || '';
      this.hasLoadedIllusts = true;
      // 作品加载成功
      logger.debug(`[loadUserIllusts] Success. NewItems: ${newIllusts.length}, Total: ${this.userIllusts.length}, HasNext: ${!!this.nextIllustUrl}`);
    } catch (e) {
      logger.error(`[loadUserIllusts] Failed: ${JSON.stringify(e)}`);
    } finally {
      this.isIllustLoading = false;
    }
  }

  /** 用户的小说列表（作品页签 - 小说类型） */
  async loadUserNovels(userId: number, url?: string) {
    const isLoadMore = !!url;
    if (!isLoadMore && this.hasLoadedNovels) {
      return;
    }
    this.isNovelLoading = true;
    try {
      const data = await pixiv.getUserNovels(userId, url);
      const newNovels = muteFilter.filterNovels(data.novels || []);
      if (isLoadMore) {
        this.userNovels.push(...newNovels);
      } else {
        this.userNovels = newNovels;
      }
      this.nextNovelUrl = data.next_url || '';
      this.hasLoadedNovels = true;
    } catch (e) {
      logger.error(`[loadUserNovels] Failed: ${JSON.stringify(e)}`);
    } finally {
      this.isNovelLoading = false;
    }
  }

  async loadUserBookmarks(userId: number, url?: string) {
    const isLoadMore = !!url;
    if (!isLoadMore && this.hasLoadedBookmarks) {
      logger.debug(`[loadUserBookmarks] Skipped (already loaded). UserId: ${userId}`);
      return;
    }
    this.isBookmarkLoading = true;
    logger.debug(`[loadUserBookmarks] ${isLoadMore ? 'LoadMore' : 'Init'}. UserId: ${userId}`);

    try {
      // tag 和 maxBookmarkId 这里不需要，传 undefined
      const data = await pixiv.getUserBookmarks(userId, 'public', undefined, undefined, url);
      const newBookmarks = muteFilter.filterIllusts(data.illusts || []);
      if (isLoadMore) {
        this.userBookmarks.push(...newBookmarks);
      } else {
        this.userBookmarks = newBookmarks;
      }
      this.nextBookmarkUrl = data.next_url || '';
      this.hasLoadedBookmarks = true;
      // 收藏加载成功
      logger.debug(`[loadUserBookmarks] Success. NewItems: ${newBookmarks.length}, Total: ${this.userBookmarks.length}, HasNext: ${!!this.nextBookmarkUrl}`);
    } catch (e) {
      logger.error(`[loadUserBookmarks] Failed: ${JSON.stringify(e)}`);
      toastUtil.showToast({ message: "无法加载收藏（可能未公开）" });
    } finally {
      this.isBookmarkLoading = false;
    }
  }

  // --- 交互逻辑 ---
  handleTabChange(index: number) {
    this.tabIndex = index;
    const userId = this.userData?.user.id ?? this.currentUserId;
    logger.debug(`[handleTabChange] Index: ${index}, UserId: ${userId}`);
    if (!userId) {
      logger.warn(`[handleTabChange] No userId found, skipping load.`);
      return;
    }
    if (index === 0) {
      if (this.worksType === 'novel') {
        this.loadUserNovels(userId);
      } else {
        this.loadUserIllusts(userId);
      }
    } else if (index === 1) {
      this.loadUserBookmarks(userId);
    }
  }

  /** 切换作品类型（插画/漫画/小说）：重置对应列表并按新类型重新加载 */
  switchWorksType(type: 'illust' | 'manga' | 'novel') {
    if (this.worksType === type) {
      return;
    }
    this.worksType = type;
    const userId = this.userData?.user.id ?? this.currentUserId;
    if (!userId) {
      logger.warn(`[switchWorksType] No userId found.`);
      return;
    }
    if (type === 'novel') {
      this.userNovels = [];
      this.nextNovelUrl = '';
      this.hasLoadedNovels = false;
      this.loadUserNovels(userId);
      return;
    }
    this.userIllusts = [];
    this.nextIllustUrl = '';
    this.hasLoadedIllusts = false;
    this.loadUserIllusts(userId);
  }

  async followOrCancel() {
    if (!this.userData) return;
    const userId = this.userData.user.id;
    const action = this.isFollow ? 'Unfollow' : 'Follow';

    logger.debug(`[followOrCancel] Start. Action: ${action}, UserId: ${userId}`);

    try {
      if (this.isFollow) {
        await pixiv.unfollowUser(userId);
        this.followInteraction.setFollow(this.userData.user, false);
      } else {
        await pixiv.followUser(userId, 'public');
        this.followInteraction.setFollow(this.userData.user, true);
      }
      logger.debug(`[followOrCancel] Success. Action: ${action}`);
    } catch (e) {
      logger.error(`[followOrCancel] Failed: ${JSON.stringify(e)}`);
      toastUtil.showToast({ message: "操作失败" });
    }
  }

  // --- 辅助获取 ---
  get currentIllustList(): PixivIllust[] {
    if (this.tabIndex === 0) {
      return this.userIllusts;
    } else if (this.tabIndex === 1) {
      return this.userBookmarks;
    }
    return [];
  }

  // 统一的插画点击处理逻辑
  handleIllustClick(illust: PixivIllust) {
    // 自动计算当前插画在当前列表中的索引
    const index = this.currentIllustList.findIndex(i => i.id === illust.id);
    // 构造携带 Swiper 信息的参数
    const params: DetailPageParams = {
      id: illust.id,
      illust: illust,
      swiperProvider: this,       // 传入自身
      swiperIndex: index >= 0 ? index : 0
    };
    // 执行跳转
    PixState.pushPage('illust_detail', params, true);
  }

  async loadMoreCurrentData() {
    if (this.isLoadingMore) return; // 防抖

    const userId = this.userData?.user.id;
    if (!userId) {
      logger.warn(`[loadMoreCurrentData] No userId found.`);
      return;
    }

    this.isLoadingMore = true;
    try {
      if (this.tabIndex === 0 && this.worksType === 'novel' && this.nextNovelUrl) {
        await this.loadUserNovels(userId, this.nextNovelUrl);
      } else if (this.tabIndex === 0 && this.nextIllustUrl) {
        await this.loadUserIllusts(userId, this.nextIllustUrl);
      } else if (this.tabIndex === 1 && this.nextBookmarkUrl) {
        await this.loadUserBookmarks(userId, this.nextBookmarkUrl);
      }
    } finally {
      this.isLoadingMore = false;
    }
  }

}

export const uDV = new UserDetailViewModel();
