import { PixivNovel } from '../services/PixivTypes'
import { NovelDetailViewModel } from './NovelDetailViewModel'
import { downloaderVM } from './DownloadsViewModel'
import { _PixState } from '../entryability/AppState'
import { createLogger } from '../common/utils/Logger'
import { BusinessError } from '@kit.BasicServicesKit'

const logger = createLogger('NovelBatchDownload')

export type NovelBatchResult = 'added' | 'skipped' | 'failed'

/**
 * 单章小说批量下载（系列全量 / 列表多选共用）：
 * 临时 VM 拉详情+正文 → 写 novel_cache 正文/详情缓存 → 静默查重登记下载记录 → 资产后台预取（完成后注销临时 VM）
 */
export async function batchDownloadNovel(novel: PixivNovel): Promise<NovelBatchResult> {
  const chapterVm = new NovelDetailViewModel(novel.id)
  try {
    await chapterVm.fetchDetail()
    await chapterVm.fetchNovelContent()
  } catch (e) {
    logger.warn(`batch novel fetch error: novel=${novel.id}, ${JSON.stringify(e)}`)
    chapterVm.dispose()
    return 'failed'
  }
  if (!chapterVm.novelText) {
    logger.warn(`batch novel empty text: novel=${novel.id}`)
    chapterVm.dispose()
    return 'failed'
  }
  chapterVm.saveNovelCache()
  chapterVm.saveDetailCache()
  const ok: boolean = await downloaderVM.addNovelBatchTask(_PixState.Context, chapterVm.novelInfo ?? novel)
  if (!ok) {
    chapterVm.dispose()
    return 'skipped'
  }
  // 资产（插图/表情/封面）后台预取，完成后注销临时 VM 的资产目录注册
  chapterVm.prefetchNovelAssets()
    .catch((e: BusinessError) => {
      logger.warn(`batch novel prefetch failed: novel=${novel.id}, ${e.message}`)
    })
    .finally(() => {
      chapterVm.dispose()
    })
  return 'added'
}
