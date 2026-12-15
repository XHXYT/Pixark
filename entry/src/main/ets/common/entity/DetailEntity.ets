import { PixivIllust } from "../../services/PixivTypes";

// 定义滑动列表提供者接口
export interface IIllustSwiperProvider {
  illustIds: number[];    // 当前所有插画 ID 列表
  hasMore: boolean;       // 是否还有更多数据
  isLoading: boolean;     // 是否正在加载
  loadMore(): Promise<void>; // 加载下一页
}

// 插画传参
export interface DetailPageParams {
  id: number;
  fromId?: string;
  illust?: PixivIllust;
  // Swiper 联动所需参数
  swiperProvider?: IIllustSwiperProvider;
  swiperIndex?: number;
}

// 小说传参
export interface NovelDetailParams {
  id: number;
  /** 历史页「继续阅读」快捷入口：详情加载完成后直接进入阅读模式 */
  autoEnterReading?: boolean;
  /** 应用接续：源端阅读进度百分比（0-100，-1/缺省 = 无） */
  contProgress?: number;
  /** 应用接续：源端分页模式精确阅读位置（'p2:段:字'，空串/缺省 = 无） */
  contPos?: string;
}

// 小说系列页传参
export interface SeriesPageParams {
  seriesId: number;
  title?: string;
  /** 当前正在阅读的小说 ID，用于章节列表高亮 */
  currentNovelId?: number;
}