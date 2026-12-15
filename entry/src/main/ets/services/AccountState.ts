import { kvDbUtil } from '../common/utils/KVdbUtil';
import { preferenceUtil } from '../common/utils/persistence/PreferenceUtil';
import { pixiv } from './PixivService';
import { AccountContext } from './PixivTypes';
import { createLogger } from '../common/utils/Logger';

const logger = createLogger('AccountState');

const PREF_ACTIVE_USER_ID = 'account_active_user_id';
const PREF_AUTO_LOGIN = 'account_auto_login';
const PREF_REMOVED_IDS = 'account_removed_user_ids';

/**
 * 账号状态持久化（本机视角）：
 * - 跨设备同步的 KV 库只保存账号档案注册表 pixiv_accounts（union 合并、只增不删）
 * - 本机状态（激活账号 / 自动登录 / 本机已隐藏账号）存本地首选项，不参与同步，
 *   保证一台设备的退出/移除不影响其它设备
 */
class AccountState {
  private removedIds: Set<string> = new Set<string>();

  // ---- 本机状态（首选项，不同步） ----

  async getActiveUserId(): Promise<string> {
    return preferenceUtil.get<string>(PREF_ACTIVE_USER_ID, '');
  }

  async setActiveUserId(userId: string): Promise<void> {
    await preferenceUtil.put(PREF_ACTIVE_USER_ID, userId);
  }

  async getAutoLogin(): Promise<boolean> {
    const flag = await preferenceUtil.get<string>(PREF_AUTO_LOGIN, '0');
    return flag === '1';
  }

  async setAutoLogin(enabled: boolean): Promise<void> {
    await preferenceUtil.put(PREF_AUTO_LOGIN, enabled ? '1' : '0');
  }

  // ---- 本机已隐藏账号（仅本设备生效，不影响其它设备） ----

  async loadRemovedIds(): Promise<void> {
    try {
      const json = await preferenceUtil.get<string>(PREF_REMOVED_IDS, '[]');
      const parsed = JSON.parse(json) as string[];
      this.removedIds = new Set<string>();
      if (Array.isArray(parsed)) {
        parsed.forEach((id: string): void => {
          if (id) {
            this.removedIds.add(id);
          }
        });
      }
    } catch (e) {
      this.removedIds = new Set<string>();
    }
  }

  isRemoved(userId: string): boolean {
    return this.removedIds.has(userId);
  }

  async addRemovedId(userId: string): Promise<void> {
    if (!userId || this.removedIds.has(userId)) {
      return;
    }
    this.removedIds.add(userId);
    await preferenceUtil.put(PREF_REMOVED_IDS, JSON.stringify(Array.from(this.removedIds)));
    logger.info(`Account ${userId} hidden on this device.`);
  }

  async removeRemovedId(userId: string): Promise<void> {
    if (!userId || !this.removedIds.has(userId)) {
      return;
    }
    this.removedIds.delete(userId);
    await preferenceUtil.put(PREF_REMOVED_IDS, JSON.stringify(Array.from(this.removedIds)));
    logger.info(`Account ${userId} un-hidden (re-login).`);
  }

  // ---- 账号档案注册表（KV，跨设备同步） ----

  async loadRegistry(): Promise<AccountContext[]> {
    const json = await kvDbUtil.getData<string>('pixiv_accounts', '[]');
    const list = JSON.parse(json) as AccountContext[];
    if (!Array.isArray(list)) {
      return [];
    }
    return list;
  }

  /**
   * 注册表与内存账号 union 合并落盘（内存 token 优先，注册表只增不删），
   * 按 userId 排序后无变化则跳过写盘，防止同步回环
   */
  async persistAccounts(): Promise<void> {
    const registry = await this.loadRegistry();
    const mergedMap = new Map<string, AccountContext>();
    registry.forEach((a: AccountContext): void => {
      if (a && a.userId) {
        mergedMap.set(a.userId, a);
      }
    });
    pixiv.getAllAccounts().forEach((a: AccountContext): void => {
      if (a && a.userId) {
        mergedMap.set(a.userId, a);
      }
    });
    const sortByUserId = (x: AccountContext, y: AccountContext): number => x.userId.localeCompare(y.userId);
    const merged = Array.from(mergedMap.values()).sort(sortByUserId);
    const oldSorted = registry.slice().sort(sortByUserId);
    if (JSON.stringify(merged) === JSON.stringify(oldSorted)) {
      return;
    }
    await kvDbUtil.putData('pixiv_accounts', JSON.stringify(merged));
    logger.info(`Account registry persisted. Count: ${merged.length}.`);
  }

  /** 登录成功后统一持久化：合并注册表 + 记录激活账号 + 恢复自动登录 */
  async persistLoginState(): Promise<void> {
    await this.persistAccounts();
    const active = pixiv.getActiveAccount();
    if (active) {
      await this.setActiveUserId(active.userId);
    }
    await this.setAutoLogin(true);
  }
}

export const accountState = new AccountState();
