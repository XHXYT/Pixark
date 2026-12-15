import { PixState } from '../entryability/AppState';
import { PixivUser } from '../services/PixivTypes';
import { createLogger } from '../common/utils/Logger';
import { pixiv } from '../services/PixivService';
import { appSettings, AppMode } from '../common/entity/SettingsModel';
import { EventHub, EventKey } from '../common/utils/EventHub';
import { toastUtil } from '../common/utils/ToastUtils';
import { ResourceUtils } from '../common/utils/ResourceUtil';
import { accountState } from '../services/AccountState';


const logger = createLogger('MoreViewModel');

@ObservedV2
export class MoreViewModel {

  @Trace emailPrivacy: boolean = true

  // 获取当前登录用户信息
  get currentUser(): PixivUser | null {
    return PixState.currentUser
  }

  get isLogin(): boolean {
    return pixiv.isLogin();
  }

  // 获取显示名称：优先 nickname，其次 name
  get displayName(): ResourceStr {
    if (this.currentUser) {
      return this.currentUser.name || this.currentUser.account || '未知用户';
    }
    return $r('app.string.not_logged_in');
  }

  // 获取邮箱显示
  get email(): string {
    return this.currentUser?.mail_address || '';
  }

  get avatarUrl(): string {
    // OAuth（auth/token）响应的 user 没有 medium 键（只有 px_170x170 等），
    // 刷新 Token / 快速登录后 currentUser 可能是 OAuth user，此处兜底
    const urls = this.currentUser?.profile_image_urls;
    return urls?.medium || urls?.px_170x170 || '';
  }

  get userID(): string {
    return (this.currentUser?.id || 0).toString();
  }

  /** 清路由栈回首页 Tab（模式切换后统一跳主页，避免残留上一模式的页面） */
  private backToHomeTab() {
    PixState.pageStack.clear()
    PixState.fullScreenStack.clear()
    PixState.currentTab = 0
    try {
      PixState.tabsController.changeIndex(0)
    } catch (e) {
      logger.warn(`changeIndex failed: ${JSON.stringify(e)}`)
    }
  }

  /**
   * 切换应用模式（三模式统一入口）：更新模式 → 清路由栈回首页 Tab → 广播数据重载。
   * 重复切换静默忽略。
   */
  switchToAppMode(mode: AppMode) {
    if (appSettings.app_mode === mode) {
      return;
    }
    appSettings.app_mode = mode;
    this.backToHomeTab();
    EventHub.sendEvent(EventKey.FetchData);
    if (mode === AppMode.FANBOX) {
      toastUtil.showToast({ message: $r('app.string.fanbox_mode_entered') });
    } else {
      toastUtil.showToast({
        message: ResourceUtils.getString($r('app.string.enter')) +
          ResourceUtils.getString(mode === AppMode.NOVEL ? $r('app.string.novel_mode') : $r('app.string.illust_mode'))
      });
    }
  }

  // 处理登出逻辑（saveAccount：是否保留账号记录，供登录页快速登录）
  async handleLogout(saveAccount: boolean) {
    try {
      logger.info(`User requested logout. keepAccountRecord=${saveAccount}`);
      if (!saveAccount) {
        // 不保留记录：从内存移除当前账号，并在本机隐藏（移除仅本机生效，不影响其它设备）
        const account = pixiv.getActiveAccount();
        if (account) {
          pixiv.removeAccount(account.userId);
          await accountState.addRemovedId(account.userId);
        }
        await accountState.persistAccounts();
        const active = pixiv.getActiveAccount();
        await accountState.setActiveUserId(active ? active.userId : '');
      }
      // 保留记录时：注册表 / 激活账号 原样留存
      // 清空内存登录态，关闭自动登录（重启后停在登录页）
      pixiv.clearAccounts();
      await accountState.setAutoLogin(false);
      PixState.isLoggedIn = false;
      EventHub.sendEvent(EventKey.FetchData);
      // 不再 pushPage('login')：isLoggedIn=false 时 Index 已切换到 Login(main)，
      // 此时主 Navigation 已卸载，悬空的 login 条目会在下次登录成功、
      // Navigation 重新挂载时盖在主页上（登录后停留在登录页的根因）
    } catch (e) {
      logger.error('Logout failed: ' + e.message);
    }
  }

}

export const moreVM = new MoreViewModel();
