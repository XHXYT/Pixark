import { distributedDeviceManager } from '@kit.DistributedServiceKit';
import { distributedKVStore } from '@kit.ArkData';
import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { kvDbUtil } from '../common/utils/KVdbUtil';
import { pixiv } from './PixivService';
import { AccountContext } from './PixivTypes';
import { accountState } from './AccountState';
import { appSettings } from '../common/entity/SettingsModel';
import { EventHub, EventKey } from '../common/utils/EventHub';
import { createLogger } from '../common/utils/Logger';
import { toastUtil } from '../common/utils/ToastUtils';

const logger = createLogger('AccountSync');

/** 跨设备同步的账号注册表键（注册表只增不删；本机状态存首选项不同步） */
const REGISTRY_KEY: string = 'pixiv_accounts';
/** 遗留的同步键：本机状态迁到首选项后清理，防止旧数据继续跨设备传播 */
const LEGACY_SYNC_KEYS: string[] = ['removed_user_ids', 'active_user_id', 'auto_login'];
/** 本地写入后推送防抖毫秒数 */
const PUSH_DEBOUNCE_MS: number = 800;

/**
 * Pixiv 账号档案跨设备同步（同账号组网设备间）：
 * - 同步库只保存账号档案注册表 pixiv_accounts，按 union 只增不删
 * - 移除账号仅本机生效（本机隐藏列表存首选项），不影响其它设备
 * - 本端未登录时不自动登录（避免干扰用户体验）：注册表变更后通知登录页刷新历史账号，由用户一键登录
 */
class AccountSync {
  private context: common.UIAbilityContext | null = null;
  private deviceManager: distributedDeviceManager.DeviceManager | null = null;
  private pushTimer: number = -1;
  private merging: boolean = false;

  /** 初始化（需在本端账号 initAccounts 完成后调用） */
  async init(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    try {
      this.deviceManager = distributedDeviceManager.createDeviceManager(context.applicationInfo.name);
    } catch (e) {
      const error = e as BusinessError;
      logger.error(`createDeviceManager failed. Code:${error.code}, message:${error.message}`);
      this.deviceManager = null;
      return;
    }
    await accountState.loadRemovedIds();
    // 本地注册表写入 → 防抖推送对端
    kvDbUtil.subscribeDataChange(
      distributedKVStore.SubscribeType.SUBSCRIBE_TYPE_LOCAL,
      (data: distributedKVStore.ChangeNotification): void => {
        this.onLocalChange(data);
      });
    // 对端注册表到达 → 合并到内存并通知登录页
    kvDbUtil.subscribeDataChange(
      distributedKVStore.SubscribeType.SUBSCRIBE_TYPE_REMOTE,
      (data: distributedKVStore.ChangeNotification): void => {
        this.onRemoteChange(data);
      });
    // 端端同步完成回调（诊断同步链路：结果码非 0 表示对端同步失败）
    kvDbUtil.onSyncComplete((results: Array<[string, number]>): void => {
      results.forEach((r: [string, number]): void => {
        logger.info(`Sync completed. Device: ${r[0].substring(0, 8)}, result code: ${r[1]}.`);
      });
    });
    // 清理遗留同步键（本机状态已迁首选项，删除会经同步传播清理对端）
    this.cleanupLegacyKeys();
    // 启动时全量推送+拉取（autoSync 仅跨设备 Call 场景生效，普通同步需手动触发）
    this.syncNow();
    logger.info('AccountSync initialized.');
  }

  /** 清理旧版本遗留在同步库中的本机状态键，防止一台设备的退出/移除继续影响其它设备 */
  private cleanupLegacyKeys(): void {
    LEGACY_SYNC_KEYS.forEach((key: string): void => {
      kvDbUtil.hasKey(key)
        .then((exists: boolean): Promise<void> => {
          if (!exists) {
            return Promise.resolve();
          }
          return kvDbUtil.deleteData(key)
            .then((): void => {
              logger.info(`Legacy synced key cleaned: ${key}`);
            });
        })
        .catch((e: BusinessError): void => {
          logger.warn(`Clean legacy key '${key}' failed. Code:${e.code}, message:${e.message}`);
        });
    });
  }

  /**
   * 开关打开时调用：申请分布式同步权限（首次弹窗，已授权静默返回），
   * 授权后立即拉取对端账号；仅此开关变化场景 toast 反馈结果，其余时机静默
   */
  onEnabled(): void {
    if (!this.context) {
      return;
    }
    const atManager = abilityAccessCtrl.createAtManager();
    atManager.requestPermissionsFromUser(this.context, ['ohos.permission.DISTRIBUTED_DATASYNC'])
      .then((result): void => {
        const granted = result.authResults.length > 0 && result.authResults[0] === 0;
        if (granted) {
          this.syncNow(true);
        } else {
          toastUtil.showToast({ message: $r('app.string.account_sync_no_permission') });
        }
      })
      .catch((e: BusinessError): void => {
        logger.error(`request permission failed. Code:${e.code}, message:${e.message}`);
        this.syncNow();
      });
  }

  /** 手动端端同步：推送本端 + 拉取对端；feedback 为 true（开关变化）时 toast 结果 */
  syncNow(feedback: boolean = false): void {
    if (!appSettings.account_sync) {
      return;
    }
    if (!this.deviceManager) {
      if (feedback) {
        toastUtil.showToast({ message: $r('app.string.account_sync_no_device') });
      }
      return;
    }
    try {
      const devices: distributedDeviceManager.DeviceBasicInfo[] =
        this.deviceManager.getAvailableDeviceListSync();
      const deviceIds: string[] = [];
      devices.forEach((d: distributedDeviceManager.DeviceBasicInfo): void => {
        if (d.networkId) {
          deviceIds.push(d.networkId);
        }
      });
      if (deviceIds.length === 0) {
        if (feedback) {
          toastUtil.showToast({ message: $r('app.string.account_sync_no_device') });
        }
        return;
      }
      kvDbUtil.sync(deviceIds, distributedKVStore.SyncMode.PUSH_PULL);
      if (feedback) {
        toastUtil.showToast({ message: $r('app.string.account_sync_started', deviceIds.length) });
      }
      logger.info(`Sync triggered to ${deviceIds.length} device(s).`);
    } catch (e) {
      const error = e as BusinessError;
      logger.error(`syncNow failed. Code:${error.code}, message:${error.message}`);
    }
  }

  private containsKey(data: distributedKVStore.ChangeNotification, keys: string[]): boolean {
    const changed: string[] = [];
    data.insertEntries.forEach((e: distributedKVStore.Entry): void => {
      changed.push(e.key);
    });
    data.updateEntries.forEach((e: distributedKVStore.Entry): void => {
      changed.push(e.key);
    });
    data.deleteEntries.forEach((e: distributedKVStore.Entry): void => {
      changed.push(e.key);
    });
    return changed.some((k: string): boolean => keys.includes(k));
  }

  private onLocalChange(data: distributedKVStore.ChangeNotification): void {
    if (!appSettings.account_sync) {
      return;
    }
    if (!this.containsKey(data, [REGISTRY_KEY])) {
      return;
    }
    // 登录流写注册表后激活账号即重新登录：解除本机隐藏，让该账号在本机恢复可见
    const active = pixiv.getActiveAccount();
    if (active && accountState.isRemoved(active.userId)) {
      accountState.removeRemovedId(active.userId);
    }
    if (this.pushTimer !== -1) {
      clearTimeout(this.pushTimer);
    }
    this.pushTimer = setTimeout((): void => {
      this.pushTimer = -1;
      this.syncNow();
    }, PUSH_DEBOUNCE_MS);
  }

  private onRemoteChange(data: distributedKVStore.ChangeNotification): void {
    if (!appSettings.account_sync) {
      return;
    }
    if (!this.containsKey(data, [REGISTRY_KEY])) {
      return;
    }
    if (this.merging) {
      return;
    }
    this.merging = true;
    this.mergeRemoteAccounts()
      .then((): void => {
        this.merging = false;
      })
      .catch((e: BusinessError): void => {
        this.merging = false;
        logger.error(`mergeRemoteAccounts failed. Code:${e.code}, message:${e.message}`);
      });
  }

  /**
   * 对端注册表到达：已登录时把本机未隐藏的新账号登记进内存（不切换激活账号，不写回注册表），
   *  通知登录页刷新历史账号列表；未登录时不自动登录，由用户点击一键登录
   */
  private async mergeRemoteAccounts(): Promise<void> {
    const registry = await accountState.loadRegistry();
    if (!Array.isArray(registry) || registry.length === 0) {
      return;
    }
    if (pixiv.isLogin()) {
      const localList = pixiv.getAllAccounts();
      const localIds = new Set<string>();
      localList.forEach((a: AccountContext): void => {
        localIds.add(a.userId);
      });
      const merged = localList.slice();
      let addedCount = 0;
      registry.forEach((a: AccountContext): void => {
        if (a && a.userId && a.refreshToken && !localIds.has(a.userId) && !accountState.isRemoved(a.userId)) {
          merged.push(a);
          addedCount++;
        }
      });
      if (addedCount > 0) {
        pixiv.initAccounts(merged, pixiv.getActiveAccount()?.userId);
        logger.info(`Registered ${addedCount} remote account(s).`);
      }
    }
    EventHub.sendEvent(EventKey.SavedAccountsChanged);
  }
}

export const accountSync = new AccountSync();
