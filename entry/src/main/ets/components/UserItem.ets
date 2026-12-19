import { UserDetailParams } from "../common/entity/UserDetailEntity"
import { PixState } from "../entryability/AppState"
import { PixivUser } from "../services/PixivTypes"
import { createLogger } from "../common/utils/Logger"
import { toastUtil } from "../common/utils/ToastUtils"
import { PixivImageComponent } from "./PixivImage"
import { pixiv } from "../services/PixivService"

const logger = createLogger('UserItem')

@ComponentV2
export struct UserItem {

  @Param @Require user: PixivUser
  @Param isFollow: boolean = false
  /** 跳转作者页时默认展示的作品类型（插画/漫画详情页传入） */
  @Param worksType: 'illust' | 'manga' = 'illust'
  @Local followState: boolean = false
  @Event onButtonClick: (result: boolean, err?: string) => void

  aboutToAppear(): void {
    this.followState = this.isFollow
  }

  // 同时监听 user：节点复用（Repeat）换绑时 user 引用必变，而 isFollow 值可能相同不触发，
  // 仅监听 isFollow 会把上一用户的关注态串到新用户。不能改用 @Once：复用换绑需重新同步。
  @Monitor('user', 'isFollow')
  onFollowParamChange(): void {
    this.followState = this.isFollow
  }

  build() {
    // 头像 名称 关注
    Flex({ direction: FlexDirection.Row, alignItems: ItemAlign.Center }) {
      Row({ space: 5 }) {
        PixivImageComponent({
          imageUrl: this.user.profile_image_urls.medium,
          imageWidth: 50, imageHeight: 50,
          imageBorder: { radius: 50 }
        })
        Text(this.user.name)
          .fontSize(12)
          .maxLines(1)
      }
      .onClick(() => {
        this.push()
      })
      Blank().onClick(() => {
        this.push()
      })
      Button(this.followState ? $r('app.string.followed') : $r('app.string.follow'))
        .type(ButtonType.Normal)
        .fontSize(12)
        .height(28)
        .padding({ left: 12, right: 12 })
        .borderRadius(14)
        .backgroundColor(PixState.currentThemeColor)
        .fontColor(Color.White)
        .onClick(async () => {
          // 复用换绑守卫：请求期间节点被复用成别的用户时，结果只写请求发起时的对象，不回写新对象/UI
          const startedUser = this.user
          if (this.followState) {
            // 取消关注
            if (!startedUser.id) {
              toastUtil.showToast({ message: "用户ID不存在" })
              return
            }
            try {
              await pixiv.unfollowUser(startedUser.id)
              // 嵌套字段（列表缓存一致性）与本地镜像成对更新；换绑后不回写 UI
              startedUser.is_followed = false
              if (this.user === startedUser) {
                this.followState = false
              }
              toastUtil.showToast({ message: $r('app.string.unfollow_success', startedUser.name) })
              this.onButtonClick(false)
            } catch (err) {
              toastUtil.showToast({ message: $r('app.string.unfollow_fail') })
              logger.error(`!!! 取关操作失败: ${JSON.stringify(err)}`);
              this.onButtonClick(true, err.message)
            }
          } else {
            // 关注
            if (!startedUser.id) {
              toastUtil.showToast({ message: "用户ID不存在" })
              return
            }
            try {
              await pixiv.followUser(startedUser.id, 'public')
              startedUser.is_followed = true
              if (this.user === startedUser) {
                this.followState = true
              }
              toastUtil.showToast({ message: $r('app.string.follow_success', startedUser.name) })
              this.onButtonClick(true)
            } catch (err) {
              toastUtil.showToast({ message: $r('app.string.follow_fail') })
              logger.error(`!!! 关注操作失败: ${JSON.stringify(err)}`);
              this.onButtonClick(false, err.message)
            }
          }
        })
    }
  }

  push() {
    const params: UserDetailParams = {
      id: this.user.id,
      user: this.user,
      worksType: this.worksType
    }
    // 跳转详情页
    PixState.pushPage('user_detail', params, true);
  }

}