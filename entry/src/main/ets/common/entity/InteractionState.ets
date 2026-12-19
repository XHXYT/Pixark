import { PixivIllust, PixivNovel, PixivUser } from '../../services/PixivTypes';
import { createLogger } from '../utils/Logger';

const logger = createLogger('InteractionState');

/**
 * 服务端可变交互字段的本地可观观测层。
 *
 * 背景：PixivIllust / PixivNovel / PixivUser 是普通 interface（JSON 反序列化产物），
 * 就地修改嵌套字段不会驱动 UI（@Trace 只观测第一层），沿用旧写法需要在每个调用点
 * 手写「改嵌套字段 + 更新 @Trace 镜像」，漏一处就出现"收藏成功但图标不刷新"。
 *
 * 约定：收藏 / 关注等可变状态一律经本类的 setXxx 方法更新——
 * 镜像（@Trace，驱动 UI）与嵌套模型（接口判断/回传一致性）在同一处原子同步，
 * UI 只读镜像，禁止直接改嵌套模型。
 */
@ObservedV2
export class IllustInteraction {
  @Trace isBookmarked: boolean = false;
  @Trace isFollow: boolean = false;

  /** 从服务端模型同步（详情加载 / 页面进入 / 切换作品时调用） */
  syncFrom(illust: PixivIllust | null): void {
    this.isBookmarked = illust?.is_bookmarked ?? false;
    this.isFollow = illust?.user?.is_followed ?? false;
  }

  /** 设置收藏态：镜像与嵌套模型原子同步 */
  setBookmarked(illust: PixivIllust | null, value: boolean): void {
    this.isBookmarked = value;
    if (illust) {
      illust.is_bookmarked = value;
    }
    logger.debug(`bookmark -> ${value}`);
  }

  /** 设置关注态：镜像与嵌套模型原子同步 */
  setFollow(illust: PixivIllust | null, value: boolean): void {
    this.isFollow = value;
    if (illust) {
      illust.user.is_followed = value;
    }
    logger.debug(`follow -> ${value}`);
  }
}

@ObservedV2
export class NovelInteraction {
  @Trace isBookmarked: boolean = false;

  syncFrom(novel: PixivNovel | null): void {
    this.isBookmarked = novel?.is_bookmarked ?? false;
  }

  setBookmarked(novel: PixivNovel | null, value: boolean): void {
    this.isBookmarked = value;
    if (novel) {
      novel.is_bookmarked = value;
    }
    logger.debug(`novel bookmark -> ${value}`);
  }
}

@ObservedV2
export class UserFollowInteraction {
  @Trace isFollow: boolean = false;

  syncFrom(user: PixivUser | null): void {
    this.isFollow = user?.is_followed ?? false;
  }

  setFollow(user: PixivUser | null, value: boolean): void {
    this.isFollow = value;
    if (user) {
      user.is_followed = value;
    }
    logger.debug(`user follow -> ${value}`);
  }
}
