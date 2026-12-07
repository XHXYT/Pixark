import { fanboxViewer } from '../../view/fanbox/FanboxImageViewerPage';
import { PixivImage } from '../../services/PixivTypes';

/** FANBOX 图片为单 URL（无多画质），各画质字段填同值以复用 PixivImageViewer */
export function fanboxImageFromUrl(url: string): PixivImage {
  return { large: url, medium: url, square_medium: url, original: url };
}

export function fanboxImagesFromUrls(urls: string[]): PixivImage[] {
  return urls.map((url: string): PixivImage => fanboxImageFromUrl(url));
}

/**
 * 打开 FANBOX 大图查看器全屏模态（FanboxViewerSession）：
 * 各 FANBOX 页面（投稿详情 / 创作者列表 / 创作者详情 / 下载管理等）统一入口。
 * 空列表直接忽略；startIndex 钳制到合法区间。
 * title/creatorName/postId/creatorId 透传给下载管理记录（可空）。
 */
export function openFanboxImageViewer(urls: string[], startIndex: number,
  title: string = '', creatorName: string = '', postId: string = '', creatorId: string = ''): void {
  if (urls.length === 0) {
    return;
  }
  const index = Math.min(Math.max(startIndex, 0), urls.length - 1);
  fanboxViewer.images = fanboxImagesFromUrls(urls);
  fanboxViewer.startIndex = index;
  fanboxViewer.title = title;
  fanboxViewer.creatorName = creatorName;
  fanboxViewer.postId = postId;
  fanboxViewer.creatorId = creatorId;
  fanboxViewer.open();
}
