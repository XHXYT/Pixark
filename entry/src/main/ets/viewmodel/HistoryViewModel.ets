import { IIllustSwiperProvider } from '../common/entity/DetailEntity';
import IllustHistoryInfo from '../common/entity/IllustHistoryInfo';
import NovelHistoryInfo from '../common/entity/NovelHistoryInfo';
import FanboxHistoryInfo from '../common/entity/FanboxHistoryInfo';
import { appSettings, AppMode } from '../common/entity/SettingsModel';
import { IllustHistoryTable } from '../common/utils/database/impl/IllustHistoryDao';
import { NovelHistoryTable } from '../common/utils/database/impl/NovelHistoryDao';
import { FanboxHistoryTable } from '../common/utils/database/impl/FanboxHistoryDao';
import { createLogger } from '../common/utils/Logger';
import { toastUtil } from '../common/utils/ToastUtils';
import { _PixState } from '../entryability/AppState';
import { PixivNovel } from '../services/PixivTypes';
import { FanboxPostItem, FanboxCreatorDetail } from '../services/fanbox/FanboxModels';


const logger = createLogger('HistoryVM');

@ObservedV2
export class HistoryViewModel implements IIllustSwiperProvider {
  @Trace isEditMode: boolean = false;
  @Trace selectedIds: Set<number> = new Set();
  // 使用联合类型支持多种数据
  @Trace displayList: Array<IllustHistoryInfo | NovelHistoryInfo | FanboxHistoryInfo> = [];
  private allList: Array<IllustHistoryInfo | NovelHistoryInfo | FanboxHistoryInfo> = [];

  // 数据库懒加载，防止 Context 未初始化
  private illustDb: IllustHistoryTable | null = null;
  private novelDb: NovelHistoryTable | null = null;
  private fanboxDb: FanboxHistoryTable | null = null;
  private keyword: string = '';

  private getIllustDB(): IllustHistoryTable {
    if (!this.illustDb) this.illustDb = new IllustHistoryTable(_PixState.Context);
    return this.illustDb;
  }

  private getNovelDB(): NovelHistoryTable {
    if (!this.novelDb) this.novelDb = new NovelHistoryTable(_PixState.Context);
    return this.novelDb;
  }

  private getFanboxDB(): FanboxHistoryTable {
    if (!this.fanboxDb) this.fanboxDb = new FanboxHistoryTable(_PixState.Context);
    return this.fanboxDb;
  }

  private isFanboxMode(): boolean {
    return appSettings.app_mode === AppMode.FANBOX;
  }

  private isNovelMode(): boolean {
    return appSettings.app_mode === AppMode.NOVEL;
  }

  // SwiperProvider 接口实现
  get illustIds(): number[] {
    if (this.isFanboxMode() || this.isNovelMode()) return [];
    return this.displayList.map(i => Number((i as IllustHistoryInfo).pid));
  }
  get hasMore(): boolean { return false; }
  get isLoading(): boolean { return false; }
  async loadMore(): Promise<void> {}

  /** 拉取历史记录 */
  async fetchData() {
    try {
      if (this.isFanboxMode()) {
        // FANBOX：投稿 + 创作者混合，按最后浏览时间倒序
        this.allList = await this.getFanboxDB().queryAll();
      } else if (this.isNovelMode()) {
        this.allList = await this.getNovelDB().queryAll();
      } else {
        // 主历史页只显示插画记录，漫画历史在漫画页查看
        this.allList = await this.getIllustDB().queryByWorkType('illust');
      }
      this.filter();
    } catch (e) {
      logger.error('fetchData Error', e);
    }
  }

  /**
   * 添加插画/漫画浏览记录
   * @param workType 'illust' 插画 / 'manga' 漫画（pixiv 作品 type 字段）
   */
  async addIllustHistory(pid: string, title: string, coverUrl: string, workType: string = 'illust') {
    try {
      const item = new IllustHistoryInfo(pid, title);
      item.coverUrl = coverUrl;
      item.workType = workType === 'manga' ? 'manga' : 'illust';
      item.accessTime = Date.now(); // 更新为当前访问时间
      await this.getIllustDB().addHistory(item);
    } catch (e) {
      logger.error('addIllustHistory Error', e);
    }
  }

  /**
   * 添加小说浏览记录
   * 直接传入 API 返回的 PixivNovel 对象即可，去重和转换逻辑在 DAO 层处理
   */
  async addNovelHistory(novel: PixivNovel) {
    try {
      await this.getNovelDB().saveOrUpdate(novel);
    } catch (e) {
      logger.error('addNovelHistory Error', e);
    }
  }

  /** 添加 FANBOX 投稿浏览记录（详情页元数据就绪后调用） */
  async addFanboxPostHistory(post: FanboxPostItem) {
    try {
      const item = new FanboxHistoryInfo('post', post.id, post.title);
      item.coverUrl = post.coverUrl;
      item.userName = post.creatorName;
      item.accessTime = Date.now();
      await this.getFanboxDB().save(item);
    } catch (e) {
      logger.error('addFanboxPostHistory Error', e);
    }
  }

  /** 添加 FANBOX 创作者浏览记录（创作者页详情就绪后调用） */
  async addFanboxCreatorHistory(detail: FanboxCreatorDetail) {
    try {
      const c = detail.creator;
      if (c.creatorId.length === 0) return;
      const item = new FanboxHistoryInfo('creator', c.creatorId, c.name);
      item.coverUrl = c.iconUrl;
      item.userName = c.name;
      item.accessTime = Date.now();
      await this.getFanboxDB().save(item);
    } catch (e) {
      logger.error('addFanboxCreatorHistory Error', e);
    }
  }

  /** 查询小说阅读进度（0-100，无记录返回 0） */
  async getNovelProgress(novelId: number): Promise<number> {
    try {
      return await this.getNovelDB().queryProgress(novelId);
    } catch (e) {
      logger.error('getNovelProgress Error', e);
      return 0;
    }
  }

  /** 保存小说阅读进度（0-100） */
  async saveNovelProgress(novelId: number, progress: number) {
    try {
      await this.getNovelDB().updateProgress(novelId, progress);
    } catch (e) {
      logger.error('saveNovelProgress Error', e);
    }
  }

  /** 查询小说分页精确阅读位置（无记录返回空串，调用方回退百分比） */
  async getNovelReadingPosition(novelId: number): Promise<string> {
    try {
      return await this.getNovelDB().queryReadingPosition(novelId);
    } catch (e) {
      logger.error('getNovelReadingPosition Error', e);
      return '';
    }
  }

  /** 保存小说分页精确阅读位置（'p2:段下标:段内字符'） */
  async saveNovelReadingPosition(novelId: number, position: string) {
    try {
      await this.getNovelDB().updateReadingPosition(novelId, position);
    } catch (e) {
      logger.error('saveNovelReadingPosition Error', e);
    }
  }

  /** 查询所有已浏览过的小说 ID 集合（用于系列目录标记已读章节） */
  async getReadNovelIds(): Promise<Set<number>> {
    const ids: Set<number> = new Set();
    try {
      const list = await this.getNovelDB().queryAll();
      list.forEach((info: NovelHistoryInfo) => {
        ids.add(info.novelId);
      });
    } catch (e) {
      logger.error('getReadNovelIds Error', e);
    }
    return ids;
  }


  /** 搜索历史记录 */
  setKeyword(kw: string) {
    this.keyword = kw;
    this.filter();
  }

  private filter() {
    if (!this.keyword) {
      this.displayList = [...this.allList];
      return;
    }

    if (this.isFanboxMode()) {
      // FANBOX：搜索标题、目标 ID、作者名
      this.displayList = this.allList.filter(i => {
        const f = i as FanboxHistoryInfo;
        return f.title.includes(this.keyword) ||
          f.targetId.includes(this.keyword) ||
          f.userName.includes(this.keyword);
      });
    } else if (this.isNovelMode()) {
      // 小说：搜索标题、ID、作者、标签
      this.displayList = this.allList.filter(i => {
        const n = i as NovelHistoryInfo;
        return n.title.includes(this.keyword) ||
          String(n.novelId).includes(this.keyword) ||
          n.userName.includes(this.keyword) ||
          n.tagsStr.includes(this.keyword);
      });
    } else {
      // 插画：搜索标题、PID
      this.displayList = this.allList.filter(i => {
        const il = i as IllustHistoryInfo;
        return il.title.includes(this.keyword) || il.pid.includes(this.keyword);
      });
    }
  }

  /** 切换编辑模式 */
  toggleEditMode() {
    this.isEditMode = !this.isEditMode;
    this.selectedIds.clear();
  }

  toggleSelect(id: number) {
    if (this.selectedIds.has(id)) this.selectedIds.delete(id);
    else this.selectedIds.add(id);
  }

  isSelected(id: number): boolean {
    return this.selectedIds.has(id);
  }

  selectAllVisible() {
    this.selectedIds.clear();
    this.displayList.forEach(item => {
      if (item.id !== null) this.selectedIds.add(item.id!);
    });
  }

  deselectAll() { this.selectedIds.clear(); }
  getSelectedCount(): number { return this.selectedIds.size; }

  /** 编辑模式点击删除 */
  editDelete() {
    const count = this.selectedIds.size;
    if (count === 0) return;

    let message = count === 1
      ? `确定要删除该条历史记录吗？`
      : `确定要删除选中的 ${count} 条历史记录吗？`;

    toastUtil.showAlertDialog({
      title: '确认删除', message: message, alignment: DialogAlignment.Center,
      primaryButton: { value: $r('app.string.delete'), fontColor: Color.Red, action: async () => { await this.deleteSelected(); } },
      secondaryButton: { value: $r('app.string.cancel'), action: () => {} }
    });
  }

  /** 批量删除选中 */
  private async deleteSelected() {
    if (this.selectedIds.size === 0) return;
    const idsToDelete = Array.from(this.selectedIds);

    if (this.isFanboxMode()) {
      await this.getFanboxDB().deleteByIds(idsToDelete);
    } else if (this.isNovelMode()) {
      await this.getNovelDB().deleteByIds(idsToDelete);
    } else {
      await this.getIllustDB().deleteByIds(idsToDelete);
    }

    this.toggleEditMode();
    await this.fetchData();
  }

  /** 清空所有历史 */
  clearAllHistory() {
    if (this.allList.length === 0) return;
    const typeStr = this.isFanboxMode() ? 'FANBOX' : this.isNovelMode() ? $r('app.string.novel') : $r('app.string.illust');
    toastUtil.showAlertDialog({
      title: $r('app.string.clear_browse_history'),
      message: `确定要清空所有${typeStr}浏览历史吗？此操作不可恢复。`,
      alignment: DialogAlignment.Center,
      primaryButton: { value: $r('app.string.clear'), fontColor: Color.Red, action: async () => {
        if (this.isFanboxMode()) await this.getFanboxDB().clearTable();
        else if (this.isNovelMode()) await this.getNovelDB().clearAll();
        else await this.getIllustDB().clearByWorkType('illust'); // 只清插画，漫画历史在漫画页管理
        toastUtil.showToast({ message: `已清空${typeStr}浏览历史` });
        await this.fetchData();
      }},
      secondaryButton: { value: $r('app.string.cancel'), action: () => {} }
    });
  }

}

export const historyVM = new HistoryViewModel();
