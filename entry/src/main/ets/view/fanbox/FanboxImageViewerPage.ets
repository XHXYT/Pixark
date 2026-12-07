import { PixivImageViewer } from '../../components/ImageViewer';
import { globalCover } from '../../components/GlobalCover';
import { _PixState } from '../../entryability/AppState';
import { PixivImage } from '../../services/PixivTypes';
import { downloaderVM } from '../../viewmodel/DownloadsViewModel';

/**
 * FANBOX 大图查看器全屏模态会话（全局单例）：
 * 内容组件经 globalCover（根组件 Index 的 bindContentCover 全屏模态）承载，
 * 复用 PixivImageViewer（单击关闭、双击缩放、双指捏合/旋转、翻页、下载）。
 */
@ObservedV2
export class FanboxViewerSession {
  @Trace images: PixivImage[] = [];
  @Trace startIndex: number = 0;
  /** 下载管理记录用（可空） */
  title: string = '';
  creatorName: string = '';
  postId: string = '';
  creatorId: string = '';
  private cover: WrappedBuilder<[]> | null = null;

  /** 弹出全屏模态（字段须先就绪；空列表忽略重复调用） */
  open(): void {
    if (this.images.length === 0) {
      return;
    }
    if (this.cover === null) {
      this.cover = wrapBuilder<[]>(FanboxViewerCoverBuilder);
    }
    globalCover.open(this.cover);
  }

  /** 关闭模态（查看器关闭按钮调用） */
  close(): void {
    globalCover.close();
  }
}

export const fanboxViewer = new FanboxViewerSession();

/** 模态内容：黑底全屏复用 PixivImageViewer（单击关闭、双击缩放、双指捏合/旋转、翻页、下载） */
@Builder
function FanboxViewerCoverBuilder() {
  PixivImageViewer({
    imageUrls: fanboxViewer.images,
    startIndex: fanboxViewer.startIndex,
    onClose: () => {
      fanboxViewer.close();
    },
    onDownload: (index: number) => {
      const image = fanboxViewer.images[index];
      if (image !== undefined) {
        downloaderVM.addFanboxImageTask(_PixState.Context, image.medium,
          fanboxViewer.title, fanboxViewer.creatorName, fanboxViewer.postId, fanboxViewer.creatorId);
      }
    },
    onShare: (url: string, index: number) => {
    }
  })
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
}
