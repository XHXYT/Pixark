import { PixivImageComponent } from './PixivImage';
import { PixState } from '../entryability/AppState';
import { toastUtil } from '../common/utils/ToastUtils';
import { createLogger } from '../common/utils/Logger';
import { fanboxService, FanboxApiError } from '../services/fanbox/FanboxService';
import {
  FanboxPostItem,
  FanboxCreatorItem
} from '../services/fanbox/FanboxModels';

const logger = createLogger('FanboxCards');

/** 分类 slug → 本地化标签（网页端语言包同义；未知 slug 原样返回） */
export function fanboxCategoryLabel(slug: string): ResourceStr {
  switch (slug) {
    case 'illustrations':
      return $r('app.string.fanbox_category_illustrations');
    case 'manga':
      return $r('app.string.fanbox_category_manga');
    case 'novels':
      return $r('app.string.fanbox_category_novels');
    case 'vtuber':
      return $r('app.string.fanbox_category_vtuber');
    case 'youtuber/streamer':
      return $r('app.string.fanbox_category_youtuber');
    case '3d':
      return $r('app.string.fanbox_category_3d');
    case 'games':
      return $r('app.string.fanbox_category_games');
    case 'software/hardware':
      return $r('app.string.fanbox_category_software');
    case 'music':
      return $r('app.string.fanbox_category_music');
    case 'audibles':
      return $r('app.string.fanbox_category_audibles');
    case 'singer/voice_actor':
      return $r('app.string.fanbox_category_singer');
    case 'merch/handmade':
      return $r('app.string.fanbox_category_merch');
    case 'cosplay':
      return $r('app.string.fanbox_category_cosplay');
    case 'movies/anime':
      return $r('app.string.fanbox_category_movies');
    case 'art/painting/photography':
      return $r('app.string.fanbox_category_art');
    case 'other':
      return $r('app.string.fanbox_category_other');
    default:
      return slug;
  }
}

/**
 * FANBOX 投稿卡片（首页关注流 / 创作者主页投稿列表共用）
 * 配合 Repeat 懒加载：自定义组件必须整体接收 RepeatItem 才能监听数据变化（复用/更新场景）
 */
@ComponentV2
export struct FanboxPostCard {
  @Param @Require repeatItem: RepeatItem<FanboxPostItem>;
  @Event onCardClick: (post: FanboxPostItem) => void = () => {
  }
  /** 头像/昵称点击（进创作者页；不传则该行不可点） */
  @Event onCreatorClick: (post: FanboxPostItem) => void = () => {
  }

  private dateText(): string {
    const d = this.repeatItem.item.publishedDatetime;
    return d.length >= 10 ? d.substring(0, 10) : d;
  }

  private feeText(): ResourceStr {
    return this.repeatItem.item.feeRequired > 0 ? `¥${this.repeatItem.item.feeRequired}`
      : $r('app.string.fanbox_free');
  }

  build() {
    Column({ space: 8 }) {
      if (this.repeatItem.item.coverUrl.length > 0) {
        PixivImageComponent({
          imageUrl: this.repeatItem.item.coverUrl,
          imageObjectFit: ImageFit.Cover,
          imageBorder: { radius: 12 }
        })
          .width('100%')
          .aspectRatio(1.75)
      }
      Text(this.repeatItem.item.title.length > 0 ? this.repeatItem.item.title : $r('app.string.fanbox_untitled'))
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Row({ space: 8 }) {
        // 头像 + 昵称：独立点击区（进创作者页），不与整卡点击冲突
        Row({ space: 8 }) {
          PixivImageComponent({
            imageUrl: this.repeatItem.item.creatorIconUrl,
            imageObjectFit: ImageFit.Cover,
            imageBorder: { radius: 12 }
          })
            .width(24)
            .height(24)
          Text(this.repeatItem.item.creatorName)
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .alignItems(VerticalAlign.Center)
        .layoutWeight(1)
        .onClick(() => {
          this.onCreatorClick(this.repeatItem.item)
        })

        if (this.repeatItem.item.isRestricted) {
          SymbolGlyph($r('sys.symbol.lock'))
            .fontSize(14)
            .fontColor([$r('sys.color.font_secondary')])
        }
        Text(this.feeText())
          .fontSize(11)
          .fontColor($r('sys.color.font_secondary'))
        Text(this.dateText())
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(12)
    .borderRadius(16)
    .backgroundColor($r('sys.color.background_secondary'))
    .onClick(() => {
      this.onCardClick(this.repeatItem.item)
    })
  }
}

/**
 * FANBOX 创作者行卡片（头像 + 名称 + @id + 徽标，列表场景）
 */
@ComponentV2
export struct FanboxCreatorRow {
  @Param @Require creator: FanboxCreatorItem;
  /** 右侧徽标文案（未传不显示），如「已关注」 */
  @Param badgeText: ResourceStr | undefined = undefined;
  /** 次要说明行（未传不显示），如赞助方案与金额 */
  @Param subText: ResourceStr | undefined = undefined;
  @Event onRowClick: (creator: FanboxCreatorItem) => void = () => {
  }

  build() {
    Row({ space: 10 }) {
      PixivImageComponent({
        imageUrl: this.creator.iconUrl,
        imageObjectFit: ImageFit.Cover,
        imageWidth: 44,
        imageBorder: { radius: 22 }
      })
        .width(44)
        .height(44)

      Column({ space: 2 }) {
        Text(this.creator.name.length > 0 ? this.creator.name : this.creator.creatorId)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`@${this.creator.creatorId}`)
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.subText !== undefined) {
          Text(this.subText)
            .fontSize(11)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.badgeText !== undefined) {
        Text(this.badgeText)
          .fontSize(11)
          .fontColor($r('sys.color.font_secondary'))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(10)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
      }
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .width('100%')
    .padding(12)
    .borderRadius(14)
    .backgroundColor($r('sys.color.background_secondary'))
    .onClick(() => {
      this.onRowClick(this.creator)
    })
  }
}

/**
 * FANBOX 创作者大卡片（网页端推荐列表同构，单列用）：
 * 第一行展示图横滑（有才显示）→ 第二行头像 + 昵称/分类徽标/@id + 关注按钮 → 简介摘录
 */
@ComponentV2
export struct FanboxCreatorCard {
  @Param @Require creator: FanboxCreatorItem;
  @Event onCardClick: (creator: FanboxCreatorItem) => void = () => {
  }
  /** 点击展示图打开大图查看器（index 为 profileImages 下标） */
  @Event onImageClick: (creator: FanboxCreatorItem, index: number) => void = () => {
  }
  @Local followed: boolean = false;
  @Local followBusy: boolean = false;

  aboutToAppear(): void {
    this.followed = this.creator.isFollowed;
  }

  /**
   * 节点复用（Repeat virtualScroll 默认 reusable）时 @Param 换绑新创作者，
   * 重置本地关注态防串数据——这是打开复用（滚动性能）的前提。
   */
  @Monitor('creator')
  onCreatorChanged(): void {
    this.followed = this.creator.isFollowed;
    this.followBusy = false;
  }

  private async toggleFollow(): Promise<void> {
    if (this.followBusy || this.creator.userId.length === 0) {
      return;
    }
    this.followBusy = true;
    const target = !this.followed;
    // 复用换绑守卫：请求期间节点被复用成别的创作者时，结果不回写新对象/UI
    const startedCreator = this.creator;
    try {
      if (target) {
        await fanboxService.followCreator(startedCreator.userId);
      } else {
        await fanboxService.unfollowCreator(startedCreator.userId);
      }
      startedCreator.isFollowed = target;
      if (this.creator === startedCreator) {
        this.followed = target;
      }
    } catch (e) {
      const err = e as FanboxApiError;
      logger.error(`toggleFollow failed: ${err.message}, status=${err.statusCode}, detail=${err.detail}`);
      toastUtil.showToast({
        message: target ? $r('app.string.follow_fail') : $r('app.string.unfollow_fail')
      });
    } finally {
      if (this.creator === startedCreator) {
        this.followBusy = false;
      }
    }
  }

  build() {
    Column({ space: 12 }) {
      // 第一行：展示图横滑（可能为空）
      if (this.creator.profileImages.length > 0) {
        List({ space: 8 }) {
          ForEach(this.creator.profileImages, (url: string, index: number) => {
            ListItem() {
              PixivImageComponent({
                imageUrl: url,
                imageObjectFit: ImageFit.Cover,
                imageWidth: 148,
                imageBorder: { radius: 10 }
              })
                .width(148)
                .height(100)
                .onClick(() => {
                  this.onImageClick(this.creator, index);
                })
            }
          }, (url: string, index: number) => `${url}_${index}`)
        }
        .listDirection(Axis.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
      }

      // 第二行：头像 + 昵称/分类徽标 + @id + 关注按钮
      Row({ space: 12 }) {
        PixivImageComponent({
          imageUrl: this.creator.iconUrl,
          imageObjectFit: ImageFit.Cover,
          imageWidth: 52,
          imageBorder: { radius: 26 }
        })
          .width(52)
          .height(52)

        Column({ space: 3 }) {
          Row({ space: 6 }) {
            Text(this.creator.name.length > 0 ? this.creator.name : this.creator.creatorId)
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('sys.color.font_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .flexShrink(1)
            if (this.creator.category.length > 0) {
              Text(fanboxCategoryLabel(this.creator.category))
                .fontSize(10)
                .fontColor(PixState.currentThemeColor)
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                .borderRadius(8)
                .backgroundColor($r('sys.color.comp_background_tertiary'))
                .flexShrink(0)
            }
          }
          .alignItems(VerticalAlign.Center)
          .width('100%')

          Text(`@${this.creator.creatorId}`)
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.followBusy) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color($r('sys.color.font_secondary'))
        } else if (this.followed) {
          Text($r('app.string.followed'))
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
            .borderRadius(14)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
            .onClick(() => {
              this.toggleFollow()
            })
        } else {
          Text($r('app.string.follow'))
            .fontSize(12)
            .fontColor(Color.White)
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
            .borderRadius(14)
            .backgroundColor(PixState.currentThemeColor)
            .onClick(() => {
              this.toggleFollow()
            })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 简介：摘录两三行
      if (this.creator.description.length > 0) {
        Text(this.creator.description)
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .lineHeight(18)
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .borderRadius(16)
    .backgroundColor($r('sys.color.background_secondary'))
    .onClick(() => {
      this.onCardClick(this.creator)
    })
  }
}
