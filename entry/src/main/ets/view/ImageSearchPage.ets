import { NaviContainer } from "../components/NaviContainer";
import { PixState } from "../entryability/AppState";
import { createLogger } from "../common/utils/Logger";
import { appSettings } from "../common/entity/SettingsModel";
import { pickImageUri, ImageSearchSource, parseImageSearchSource } from "../services/SauceNaoService";
import { ImageSearchResultParams } from "./ImageSearchResultPage";

const logger = createLogger('ImageSearchPage')

/** 源选择胶囊（以图搜图多源，入口/WebView 两页共用） */
@ComponentV2
export struct SourcePill {
  @Param text: string = ''
  @Param selected: boolean = false
  @Event onPillClick: () => void = () => {
  }

  build() {
    Text(this.text)
      .fontSize(13)
      .fontColor(this.selected ? Color.White : $r('sys.color.font_secondary'))
      .padding({ left: 16, right: 16, top: 8, bottom: 8 })
      .backgroundColor(this.selected ? PixState.currentThemeColor : $r('sys.color.comp_background_tertiary'))
      .borderRadius(16)
      .onClick(() => this.onPillClick())
  }
}

/** 源说明文案（入口/WebView 两页共用） */
export function sourceDesc(source: ImageSearchSource): ResourceStr {
  if (source === 'iqdb') {
    return $r('app.string.image_search_desc_iqdb');
  }
  if (source === 'ascii2d') {
    return $r('app.string.image_search_desc_ascii2d');
  }
  return $r('app.string.image_search_desc_saucenao');
}

/** 以图搜图入口（SauceNAO / IQDB / ascii2d 多源）：只负责选源与选图，选图后全流程在 ImageSearchResultPage */
@Builder
export function ImageSearchPageBuilder(name: string, param: Object) {
  ImageSearchPage()
}

@ComponentV2
struct ImageSearchPage {

  /** 搜索源（SauceNAO / IQDB / ascii2d），与 appSettings.image_search_source 双向同步（持久化） */
  @Local source: ImageSearchSource = 'saucenao';

  aboutToAppear(): void {
    this.source = parseImageSearchSource(appSettings.image_search_source);
  }

  /** 切换搜索源并持久化 */
  private setSource(source: ImageSearchSource): void {
    this.source = source;
    appSettings.image_search_source = source;
  }

  /** 选图后推送搜索流程页（压缩/上传/结果/CF 手动兜底全部在二级页） */
  private async pickAndSearch(): Promise<void> {
    const uri = await pickImageUri();
    if (!uri) {
      return;
    }
    const params = new ImageSearchResultParams();
    params.source = this.source;
    params.pickedUri = uri;
    logger.warn(`image search entry: source=${this.source}`);
    PixState.pushPage('image_search_result', params, true);
  }

  build() {
    NaviContainer({
      title: $r('app.string.image_search'),
      content: () => {
        this.Content()
      },
      onReady: (ctx: NavDestinationContext) => {
      },
      onBackPressed: () => false
    })
  }

  @Builder
  Content() {
    Column({ space: 20 }) {
      SymbolGlyph($r('sys.symbol.picture_star_fill'))
        .fontSize(64)
        .fontColor([$r('sys.color.font_tertiary')])
      Text($r('app.string.image_search'))
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
      Text(sourceDesc(this.source))
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .textAlign(TextAlign.Center)
        .constraintSize({ maxWidth: '80%' })
      // 搜索源选择
      Row({ space: 10 }) {
        SourcePill({
          text: 'SauceNAO',
          selected: this.source === 'saucenao',
          onPillClick: () => {
            this.setSource('saucenao')
          }
        })
        SourcePill({
          text: 'IQDB',
          selected: this.source === 'iqdb',
          onPillClick: () => {
            this.setSource('iqdb')
          }
        })
        SourcePill({
          text: 'ascii2d',
          selected: this.source === 'ascii2d',
          onPillClick: () => {
            this.setSource('ascii2d')
          }
        })
      }
      Button($r('app.string.pick_image'))
        .backgroundColor(PixState.currentThemeColor)
        .onClick(() => {
          this.pickAndSearch()
        })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }
}
