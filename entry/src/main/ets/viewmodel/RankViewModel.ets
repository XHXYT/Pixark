import { pixiv } from '../services/PixivService';
import { PixivIllust, PixivNovel } from '../services/PixivTypes';
import { createLogger } from '../common/utils/Logger';
import { appSettings, AppMode } from '../common/entity/SettingsModel';
import { toastUtil } from '../common/utils/ToastUtils';
import { FunctionConstants } from '../common/constants/FunctionConstants';
import { RankTab } from '../common/entity/RankModel';
import { DetailPageParams, IIllustSwiperProvider } from '../common/entity/DetailEntity';
import { PixState } from '../entryability/AppState';
import { muteFilter } from '../services/MuteFilter';

const logger = createLogger('RankVM');

@ObservedV2
export class RankViewModel implements IIllustSwiperProvider {
  // 插画数据
  @Trace rankList: PixivIllust[] = [];
  private nextUrl: string = '';

  // 小说数据
  @Trace rankNovels: PixivNovel[] = [];
  private nextNovelUrl: string = '';

  @Trace currentMode: string = 'day';
  @Trace currentDate: string = '';
  @Trace isLoading: boolean = false;
  /** 首载失败标记（供页面错误态展示；成功清零） */
  @Trace loadFailed: boolean = false;
  /** 首载失败的错误详情（供页面错误态展示） */
  @Trace loadError: string = '';

  @Trace editingModes: string[] = [];
  @Trace editingSelected: Set<string> = new Set();

  get illustIds(): number[] {
    return appSettings.app_mode === AppMode.NOVEL ? this.rankNovels.map(n => n.id) : this.rankList.map(i => i.id);
  }

  get hasMore(): boolean {
    return appSettings.app_mode === AppMode.NOVEL ? !!this.nextNovelUrl : !!this.nextUrl;
  }

  // 获取当前激活的 Tab 列表
  get activeTabs(): RankTab[] {
    // 根据模式选择对应的配置数组
    const modes = appSettings.app_mode === AppMode.NOVEL
      ? (appSettings.novel_rank_modes || Object.keys(FunctionConstants.NOVEL_RANK_MODES))
      : appSettings.rank_modes;
    return modes.map(key => {
      const tab = new RankTab();
      tab.key = key;
      // 根据模式取对应的 label
      tab.label = appSettings.app_mode === AppMode.NOVEL
        ? (FunctionConstants.NOVEL_RANK_MODES[key] || key)
        : (FunctionConstants.ILLUST_RANK_MODES[key] || key);
      return tab;
    });
  }

  get isEmptyConfig(): boolean {
    return appSettings.app_mode === AppMode.NOVEL ? appSettings.novel_rank_modes.length === 0 : appSettings.rank_modes.length === 0;
  }

  /** 当前模式榜单是否为空（页面骨架/错误组合条件共用） */
  get currentListEmpty(): boolean {
    return appSettings.app_mode === AppMode.NOVEL ? this.rankNovels.length === 0 : this.rankList.length === 0;
  }

  /** 骨架屏条件：加载中且无内容（翻页加载不打断列表） */
  get canShowSkeleton(): boolean {
    return this.isLoading && this.currentListEmpty;
  }

  /** 错误态条件：非加载中、失败且无内容 */
  get canShowError(): boolean {
    return !this.isLoading && this.loadFailed && this.currentListEmpty;
  }

  /** 按当前模式取榜单项显示名 */
  rankLabel(key: string): string {
    return appSettings.app_mode === AppMode.NOVEL
      ? (FunctionConstants.NOVEL_RANK_MODES[key] || key)
      : (FunctionConstants.ILLUST_RANK_MODES[key] || key);
  }

  changeMode(mode: string) {
    if (this.currentMode === mode) return;
    this.currentMode = mode;
    this.fetchRanking();
  }

  changeDate(date: Date) {
    this.currentDate = this.getFormattedDate(date);
    this.fetchRanking();
  }

  /** 加载排行榜数据，返回是否成功（失败供冷启动自动重试判断）；showError 控制失败是否弹 toast */
  async fetchRanking(showError: boolean = true): Promise<boolean> {
    // 切换模式时，如果当前 mode 不再支持，自动回退
    // 获取当前模式下的可用 modes (优先用用户自定义的，没有则用全量默认)
    const supportedModes = appSettings.app_mode === AppMode.NOVEL
      ? (appSettings.novel_rank_modes || Object.keys(FunctionConstants.NOVEL_RANK_MODES))
      : (appSettings.rank_modes || Object.keys(FunctionConstants.ILLUST_RANK_MODES));

    if (supportedModes.length > 0 && !supportedModes.includes(this.currentMode)) {
      this.currentMode = supportedModes[0];
      logger.debug(`[fetchRanking] 当前mode不支持，自动回退至: ${this.currentMode}`);
    }

    if (this.isLoading) return false;
    this.isLoading = true;
    this.loadFailed = false;
    this.loadError = '';
    this.rankList = [];
    this.rankNovels = [];
    this.nextUrl = '';
    this.nextNovelUrl = '';

    // date 参数，空字符串时不传
    const dateParam = this.currentDate || undefined;
    try {
      // 快速双切模式时，在途响应对应的是旧模式：丢弃并按新模式重载，防止串台/空列表
      for (let attempt = 0; attempt < 3; attempt++) {
        const modeAtStart = appSettings.app_mode === AppMode.NOVEL;
        logger.debug(`[fetchRanking] 开始请求: mode=${this.currentMode}, date=${dateParam || '无'}, novelMode=${modeAtStart}`);
        if (modeAtStart) {
          const res = await pixiv.getNovelRanking(this.currentMode, dateParam);
          // 请求期间模式被再次切换：丢弃过期响应，按新模式重试
          if (appSettings.app_mode === AppMode.NOVEL !== modeAtStart && attempt < 2) {
            continue;
          }
          this.rankNovels = muteFilter.filterNovels(res.novels || []);
          this.nextNovelUrl = res.next_url || '';
        } else {
          const res = await pixiv.getRanking(this.currentMode, dateParam);
          if (appSettings.app_mode === AppMode.NOVEL !== modeAtStart && attempt < 2) {
            continue;
          }
          this.rankList = muteFilter.filterIllusts(res.illusts || []);
          this.nextUrl = res.next_url || '';
        }
        return true;
      }
      return true;
    } catch (e) {
      logger.error(`[fetchRanking] 请求失败: ${JSON.stringify(e)}`);
      this.loadFailed = true;
      this.loadError = e instanceof Error ? e.message : JSON.stringify(e);
      if (showError) {
        toastUtil.showToast({ message: '加载排行榜失败' });
      }
      return false;
    } finally {
      this.isLoading = false;
    }
  }

  /** 冷启动首载：立即加载（Token 过期由 401 自愈等待静默刷新后重试），失败 2.5s 后自动重试一次；
   *  首载失败不弹 toast（自动重试大概率恢复），重试仍失败才提示用户 */
  async initialLoad(): Promise<void> {
    const ok = await this.fetchRanking(false);
    if (!ok) {
      await new Promise<void>((resolve: (value: void) => void) => {
        setTimeout(() => resolve(), 2500);
      });
      await this.fetchRanking();
    }
  }

  async loadMore() {
    if (this.isLoading || !this.hasMore) return;
    this.isLoading = true;
    try {
      if (appSettings.app_mode === AppMode.NOVEL) {
        const res = await pixiv.getNovelRanking(this.currentMode, this.currentDate, this.nextNovelUrl);
        const newNovels = muteFilter.filterNovels(res.novels || []);
        this.rankNovels = [...this.rankNovels, ...newNovels];
        this.nextNovelUrl = res.next_url || '';
      } else {
        const res = await pixiv.getRanking(this.currentMode, this.currentDate, this.nextUrl);
        const newIllusts = muteFilter.filterIllusts(res.illusts || []);
        this.rankList = [...this.rankList, ...newIllusts];
        this.nextUrl = res.next_url || '';
      }
    } catch (e) {
      logger.error(`[loadMore] 请求失败: ${JSON.stringify(e)}`);
    } finally {
      this.isLoading = false;
    }
  }

  // 编辑面板逻辑（按当前模式编辑对应的榜单配置）
  openEditMode() {
    const allAvailableKeys = Object.keys(appSettings.app_mode === AppMode.NOVEL
      ? FunctionConstants.NOVEL_RANK_MODES
      : FunctionConstants.ILLUST_RANK_MODES)
      .filter(key => appSettings.show_H || !key.includes('r18'));
    const currentSelectedKeys = (appSettings.app_mode === AppMode.NOVEL ? appSettings.novel_rank_modes : appSettings.rank_modes)
      .filter(key => allAvailableKeys.includes(key));
    this.editingSelected = new Set(currentSelectedKeys);
    const unselectedKeys = allAvailableKeys.filter(key => !this.editingSelected.has(key));
    this.editingModes = [...currentSelectedKeys, ...unselectedKeys];
  }

  toggleModeInEdit(key: string) {
    const newSet = new Set(this.editingSelected);
    if (newSet.has(key)) { newSet.delete(key); } else { newSet.add(key); }
    this.editingSelected = newSet;
  }

  onDropTo(fromIndex: number, toIndex: number) {
    if (fromIndex < 0 || toIndex < 0 || fromIndex === toIndex) return;
    const arr = [...this.editingModes];
    const item = arr.splice(fromIndex, 1)[0];
    arr.splice(toIndex, 0, item);
    this.editingModes = arr;
  }

  saveModes() {
    const finalModes = this.editingModes.filter(key => this.editingSelected.has(key));
    if (finalModes.length === 0) { toastUtil.showToast({ message: '至少选择一个项目' }); return; }
    if (appSettings.app_mode === AppMode.NOVEL) {
      const isSame = finalModes.length === appSettings.novel_rank_modes.length
        && finalModes.every((value, index) => value === appSettings.novel_rank_modes[index]);
      if (isSame) return;
      appSettings.novel_rank_modes = [...finalModes];
      if (!appSettings.novel_rank_modes.includes(this.currentMode)) {
        this.currentMode = appSettings.novel_rank_modes[0];
        this.fetchRanking();
      }
      toastUtil.showToast({ message: '配置已保存' });
      return;
    }
    const isSame = finalModes.length === appSettings.rank_modes.length && finalModes.every((value, index) => value === appSettings.rank_modes[index]);
    if (isSame) return;
    appSettings.rank_modes = [...finalModes];
    if (!appSettings.rank_modes.includes(this.currentMode)) {
      this.currentMode = appSettings.rank_modes[0];
      this.fetchRanking();
    }
    toastUtil.showToast({ message: '配置已保存' });
  }

  // 插画点击逻辑
  handleIllustClick(illust: PixivIllust) {
    const index = this.rankList.findIndex(i => i.id === illust.id);
    const params: DetailPageParams = {
      id: illust.id, swiperProvider: this, swiperIndex: index >= 0 ? index : 0,
      illust: illust.user ? illust : undefined
    };
    PixState.pushPage('illust_detail', params, true);
  }

  // 小说点击逻辑
  handleNovelClick(novel: PixivNovel) {
    // TODO: 跳转小说详情
    logger.info(`[handleNovelClick] Clicked novel: ${novel.id}`);
  }

  private getFormattedDate(date: Date): string {
    const y = date.getFullYear();
    const m = (date.getMonth() + 1).toString().padStart(2, '0');
    const d = date.getDate().toString().padStart(2, '0');
    return `${y}-${m}-${d}`;
  }

}

export const rankVM = new RankViewModel();
