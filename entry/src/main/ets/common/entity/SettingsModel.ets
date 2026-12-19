import { AppConstants } from "../constants/AppConstants";
import { preferenceUtil } from "../utils/persistence/PreferenceUtil";
import { ConfigurationConstant } from "@kit.AbilityKit";
import { FunctionConstants } from "../constants/FunctionConstants";
import { ReadingTheme } from "./NovelModel";
import { networkModeState, parseNetworkMode, DEFAULT_IMAGE_HOST } from "../../services/direct/NetworkModeState";
import { pixivHosts } from "../../services/direct/PixivHosts";
import { webview } from "@kit.ArkWeb";
import { createLogger } from '../utils/Logger';

const logger = createLogger('SettingsModel');

/**
 * UI 设定类
 */
@ObservedV2
export class _UISettings {
  @Trace language: string = 'zh-CN'
  @Trace main_show: string = '0'
  @Trace reading_color_mode: ReadingTheme = 'sepia'
  @Trace color_mode: ConfigurationConstant.ColorMode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET
  /** 自定义主题色（'#RRGGBB'，空串表示跟随系统默认强调色） */
  @Trace theme_color: string = ''
  /** 阅读器字号（px） */
  @Trace reading_font_size: number = 18
  /** 阅读器行高倍数 */
  @Trace reading_line_height: number = 1.8
  /** 阅读模式：native 原生渲染 / webview 网页渲染 */
  @Trace reading_mode: string = 'native'
  /** 翻页模式：scroll 上下滚动 / slide 横向平移 / cover 覆盖 / simulation 仿真 */
  @Trace reading_flip_mode: string = 'scroll'
  /** 音量键翻页（分页模式，默认关） */
  @Trace reading_volume_paging: boolean = false

  constructor() {}

  public async load(): Promise<void> {
    try {
      const jsonStr: string = await preferenceUtil.get<string>(AppConstants.KEY_UI_SETTINGS, "");
      if (!jsonStr) return;
      const json: Record<string, Object> = JSON.parse(jsonStr);

      this.language = (json["language"] as string) ?? this.language;
      this.main_show = (json["main_show"] as string) ?? this.main_show;
      this.color_mode = (json["color_mode"] as number) ?? this.color_mode;
      this.theme_color = (json["theme_color"] as string) ?? this.theme_color;
      this.reading_color_mode = (json["reading_color_mode"] as ReadingTheme) ?? this.reading_color_mode;
      this.reading_font_size = (json["reading_font_size"] as number) ?? this.reading_font_size;
      this.reading_line_height = (json["reading_line_height"] as number) ?? this.reading_line_height;
      this.reading_mode = (json["reading_mode"] as string) ?? this.reading_mode;
      this.reading_flip_mode = (json["reading_flip_mode"] as string) ?? this.reading_flip_mode;
      this.reading_volume_paging = (json["reading_volume_paging"] as boolean) ?? this.reading_volume_paging;

      logger.info("[UISettings] UI配置加载成功");
    } catch (e) {
      logger.error("[UISettings] JSON 解析失败，使用默认配置", e);
    }
  }

  @Monitor('language', 'main_show', 'color_mode', 'reading_color_mode', 'reading_font_size', 'reading_line_height', 'reading_mode', 'reading_flip_mode', 'reading_volume_paging', 'theme_color')
  public async save(): Promise<void> {
    try {
      const data: Record<string, Object> = {
        "language": this.language,
        "main_show": this.main_show,
        "color_mode": this.color_mode,
        "theme_color": this.theme_color,
        "reading_color_mode": this.reading_color_mode,
        "reading_font_size": this.reading_font_size,
        "reading_line_height": this.reading_line_height,
        "reading_mode": this.reading_mode,
        "reading_flip_mode": this.reading_flip_mode,
        "reading_volume_paging": this.reading_volume_paging
      };
      const jsonStr: string = JSON.stringify(data);
      await preferenceUtil.put(AppConstants.KEY_UI_SETTINGS, jsonStr);
    } catch (error) {
      logger.error("[UISettings] 保存失败:", error);
    }
  }

  public async reset(): Promise<void> {
    try {
      this.language = 'zh-CN';
      this.main_show = '0';
      this.color_mode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
      this.theme_color = '';
      this.reading_color_mode = 'light'
      this.reading_font_size = 18;
      this.reading_line_height = 1.8;
      this.reading_mode = 'native';
      this.reading_flip_mode = 'scroll';
      this.reading_volume_paging = false;
      this.save();
      logger.info("[UISettings] UI配置已恢复默认");
    } catch (error) {
      logger.error("[UISettings] 重置失败:", error);
    }
  }

}

export const  UISettings: _UISettings = new _UISettings()

/**
 * 应用模式（单枚举统一管理，新增模式只需加枚举值 + 渲染/数据分支）
 */
export enum AppMode {
  /** 插画模式 */
  ILLUST = 'illust',
  /** 小说模式 */
  NOVEL = 'novel',
  /** FANBOX 模式（独立会话，主界面五 Tab 换为 FANBOX 内容） */
  FANBOX = 'fanbox'
}

@ObservedV2
export class AppSettings {

  // number类型
  @Trace max_download_count: string = '5'
  @Trace image_preview_quality: string = 'medium'
  @Trace image_detail_quality: string = 'large'
  @Trace image_view_quality: string = 'original'
  @Trace rank_modes: string[] = [] // 排行榜已选项目 (存储 mode 的 key 数组，如 ['day', 'week', 'day_male'])
  @Trace novel_rank_modes: string[] = []
  @Trace file_name: string = FunctionConstants.DEFAULT_SAVE_FORMAT
  @Trace share_text: string = FunctionConstants.DEFAULT_SHARE_FORMAT
  @Trace show_ai_sign: boolean = true
  @Trace show_illust_title: boolean = true
  @Trace show_tag_translation: boolean = true
  @Trace show_H: boolean = false
  @Trace private_collecting: boolean = false
  @Trace follow_after_collecting: boolean = false
  @Trace download_after_collecting: boolean = false
  @Trace collecting_when_download: boolean = false
  /** 小说导出格式：'txt' 纯文本 / 'epub' 含插图封面 */
  @Trace novel_export_format: string = 'txt'
  /** 小说下载完成后自动导出（格式跟随 novel_export_format） */
  @Trace novel_auto_export: boolean = false
  @Trace swiper_browsing: boolean = true
  /** FANBOX 主页关注投稿乱序展示（首屏拉两页合并洗牌，每次刷新前屏不同） */
  @Trace fanbox_home_shuffle: boolean = false
  /** FANBOX 下载自动导出（下载完成后按类型弹导出：图片/视频入相册，其余走文档选择器） */
  @Trace fanbox_auto_export: boolean = true
  @Trace show_thumbnail: boolean = false
  /** 当前应用模式（唯一主状态：插画 / 小说 / FANBOX，切换模式只改这一个变量） */
  @Trace app_mode: AppMode = AppMode.ILLUST
  /** 以图搜图用 WebView 打开 SauceNAO（关闭则用原生结果页） */
  @Trace use_saucenao_webview: boolean = false
  /** 以图搜图默认源（saucenao / iqdb / ascii2d，进入搜图页时恢复） */
  @Trace image_search_source: string = 'saucenao'
  /** 屏蔽功能总开关（关闭后所有屏蔽规则暂停生效） */
  @Trace mute_enabled: boolean = true
  /** 应用接续总开关（关闭后本机不作为接续源/目标，对端接续图标隐藏） */
  @Trace app_continuation: boolean = true
  /** 账号数据跨设备同步开关（同账号组网设备间同步 Pixiv 登录状态，默认开启） */
  @Trace account_sync: boolean = true

  // 网络连接（对齐上游 PixEz：ech / compat / standard，默认标准模式）
  @Trace network_mode_auth: string = 'standard'
  @Trace network_mode_api: string = 'standard'
  /** 图床源（默认 i.pximg.net，可配置镜像或自定义 host） */
  @Trace picture_source: string = DEFAULT_IMAGE_HOST
  /** 自定义 hosts，格式 "host=ip" 分号分隔，如 "app-api.pixiv.net=1.2.3.4;i.pximg.net=5.6.7.8" */
  @Trace custom_hosts: string = ''
  /** 图片 CDN 测速排序池（逗号分隔 IP，按实测吞吐降序，「CDN IP 测速」完成后写入） */
  @Trace speed_test_pool: string = ''
  /** 代理类型（http / socks5，代理模式用） */
  @Trace proxy_type: string = 'http'
  /** 代理服务器地址（域名或 IP，代理模式用；未填时代理模式回退系统网络） */
  @Trace proxy_host: string = ''
  /** 代理端口（1-65535） */
  @Trace proxy_port: string = ''
  /** 图片缓存总大小上限（MB，imgcache + ImageKnife 合计），'0' 表示不限制 */
  @Trace image_cache_limit_mb: string = '512'

  constructor() {}

  /** 从 JSON 对象逐字段应用配置（load / applyImported 共用），未知字段忽略，缺失字段保持现值 */
  private applyFields(json: Record<string, Object>): void {
    this.max_download_count = (json["max_download_count"] as string) ?? this.max_download_count;
    this.image_preview_quality = (json["image_preview_quality"] as string) ?? this.image_preview_quality;
    this.image_detail_quality = (json["image_detail_quality"] as string) ?? this.image_detail_quality;
    this.image_view_quality = (json["image_view_quality"] as string) ?? this.image_view_quality;
    this.rank_modes = (json["rank_modes"] as string[]) ?? this.rank_modes;
    this.novel_rank_modes = (json["novel_rank_modes"] as string[]) ?? this.novel_rank_modes;
    this.file_name = (json["file_name"] as string) ?? this.file_name;
    this.share_text = (json["share_text"] as string) ?? this.share_text;
    this.show_ai_sign = (json["show_ai_sign"] as boolean) ?? this.show_ai_sign;
    this.show_illust_title = (json["show_illust_title"] as boolean) ?? this.show_illust_title;
    this.show_H = (json["show_H"] as boolean) ?? this.show_H;
    this.private_collecting = (json["private_collecting"] as boolean) ?? this.private_collecting;
    this.follow_after_collecting = (json["follow_after_collecting"] as boolean) ?? this.follow_after_collecting;
    this.download_after_collecting = (json["download_after_collecting"] as boolean) ?? this.download_after_collecting;
    this.collecting_when_download = (json["collecting_when_download"] as boolean) ?? this.collecting_when_download;
    this.novel_export_format = (json["novel_export_format"] as string) ?? this.novel_export_format;
    // 旧版 'none'（不导出）已下线：格式回退 TXT，是否自动导出由独立开关承担
    if (this.novel_export_format === 'none') {
      this.novel_export_format = 'txt';
    }
    if (json["novel_auto_export"] !== undefined) {
      this.novel_auto_export = (json["novel_auto_export"] as boolean) ?? this.novel_auto_export;
    } else if (json["novel_export_format"] === 'txt' || json["novel_export_format"] === 'epub'
      || json["novel_export_on_download"] === true) {
      // 旧版语义迁移：曾配置下载导出格式（非"不导出"）或开启"下载后导出" → 自动导出保持开启
      this.novel_auto_export = true;
    }
    this.swiper_browsing = (json["swiper_browsing"] as boolean) ?? this.swiper_browsing;
    this.fanbox_home_shuffle = (json["fanbox_home_shuffle"] as boolean) ?? this.fanbox_home_shuffle;
    this.fanbox_auto_export = (json["fanbox_auto_export"] as boolean) ?? this.fanbox_auto_export;
    this.show_thumbnail = (json["show_thumbnail"] as boolean) ?? this.show_thumbnail;
    // 应用模式：新版 app_mode 枚举优先；旧版 novel_mode/fanbox_mode 双布尔自动迁移
    const savedAppMode = json["app_mode"] as AppMode;
    if (savedAppMode === AppMode.ILLUST || savedAppMode === AppMode.NOVEL || savedAppMode === AppMode.FANBOX) {
      this.app_mode = savedAppMode;
    } else if (json["fanbox_mode"] === true) {
      this.app_mode = AppMode.FANBOX;
    } else if (json["novel_mode"] !== undefined) {
      this.app_mode = (json["novel_mode"] === true) ? AppMode.NOVEL : AppMode.ILLUST;
    }
    this.use_saucenao_webview = (json["use_saucenao_webview"] as boolean) ?? this.use_saucenao_webview;
    this.image_search_source = (json["image_search_source"] as string) ?? this.image_search_source;
    this.mute_enabled = (json["mute_enabled"] as boolean) ?? this.mute_enabled;
    this.app_continuation = (json["app_continuation"] as boolean) ?? this.app_continuation;
    this.account_sync = (json["account_sync"] as boolean) ?? this.account_sync;
    this.network_mode_auth = (json["network_mode_auth"] as string) ?? this.network_mode_auth;
    this.network_mode_api = (json["network_mode_api"] as string) ?? this.network_mode_api;
    this.picture_source = (json["picture_source"] as string) ?? this.picture_source;
    this.custom_hosts = (json["custom_hosts"] as string) ?? this.custom_hosts;
    this.speed_test_pool = (json["speed_test_pool"] as string) ?? this.speed_test_pool;
    this.proxy_type = (json["proxy_type"] as string) ?? this.proxy_type;
    this.proxy_host = (json["proxy_host"] as string) ?? this.proxy_host;
    this.proxy_port = (json["proxy_port"] as string) ?? this.proxy_port;
    this.image_cache_limit_mb = (json["image_cache_limit_mb"] as string) ?? this.image_cache_limit_mb;
  }

  public async load(): Promise<void> {
    try {
      const jsonStr: string = await preferenceUtil.get<string>(AppConstants.KEY_APP_SETTINGS, "");
      if (!jsonStr) {
        this.syncNetworkState();
        return;
      }
      const json: Record<string, Object> = JSON.parse(jsonStr);
      this.applyFields(json);
      logger.info("[AppSettings] App配置加载成功");
    } catch (e) {
      logger.error("[AppSettings] JSON 解析失败，使用默认配置", e);
    }
    // 无论是否有持久化数据，都把当前值同步给直连层
    this.syncNetworkState();
  }

  /**
   * 从导入的 JSON 应用配置（应用数据页导入用）并持久化。
   * 只覆盖 JSON 中存在的字段，缺失字段保持现值。
   */
  public applyImported(json: Record<string, Object>): void {
    this.applyFields(json);
    this.syncNetworkState();
    this.save();
  }

  /** 保存防抖定时器（文本框逐字符输入时合并写盘） */
  private saveTimer: number = -1

  /**
   * 全字段变更自动保存（新增字段必须同步加入本列表，测试会校验覆盖完整性）。
   * 视图禁止"改字段后再手动 save()"；由本监控统一触发，save() 内部防抖 300ms。
   */
  @Monitor('max_download_count', 'image_preview_quality', 'image_detail_quality', 'image_view_quality',
    'rank_modes', 'novel_rank_modes', 'file_name', 'share_text', 'show_ai_sign', 'show_illust_title',
    'show_tag_translation', 'show_H', 'private_collecting', 'follow_after_collecting',
    'download_after_collecting', 'collecting_when_download', 'novel_export_format', 'novel_auto_export',
    'swiper_browsing', 'fanbox_home_shuffle', 'fanbox_auto_export', 'show_thumbnail', 'app_mode',
    'use_saucenao_webview', 'image_search_source', 'mute_enabled', 'app_continuation', 'account_sync',
    'network_mode_auth', 'network_mode_api', 'picture_source', 'custom_hosts', 'speed_test_pool',
    'proxy_type', 'proxy_host', 'proxy_port', 'image_cache_limit_mb')
  public save(): void {
    // 防抖合并高频变更（文本框逐字符输入），避免每次 flush 写放大与并发覆盖
    if (this.saveTimer !== -1) {
      clearTimeout(this.saveTimer)
    }
    this.saveTimer = setTimeout((): void => {
      this.saveTimer = -1
      this.persist()
    }, 300)
  }

  /** 立即落盘（仅 save 防抖到期后调用） */
  private async persist(): Promise<void> {
    try {
      const data: Record<string, Object> = {
        "max_download_count": this.max_download_count,
        "image_preview_quality": this.image_preview_quality,
        "image_detail_quality": this.image_detail_quality,
        "image_view_quality": this.image_view_quality,
        "rank_modes": this.rank_modes,
        "novel_rank_modes": this.novel_rank_modes,
        "file_name": this.file_name,
        "share_text": this.share_text,
        "show_ai_sign": this.show_ai_sign,
        "show_illust_title": this.show_illust_title,
        "show_H": this.show_H,
        "private_collecting": this.private_collecting,
        "follow_after_collecting": this.follow_after_collecting,
        "download_after_collecting": this.download_after_collecting,
        "collecting_when_download": this.collecting_when_download,
        "novel_export_format": this.novel_export_format,
        "novel_auto_export": this.novel_auto_export,
        "swiper_browsing": this.swiper_browsing,
        "fanbox_home_shuffle": this.fanbox_home_shuffle,
        "fanbox_auto_export": this.fanbox_auto_export,
        "show_thumbnail": this.show_thumbnail,
        "app_mode": this.app_mode,
        "use_saucenao_webview": this.use_saucenao_webview,
        "image_search_source": this.image_search_source,
        "mute_enabled": this.mute_enabled,
        "app_continuation": this.app_continuation,
        "account_sync": this.account_sync,
        "network_mode_auth": this.network_mode_auth,
        "network_mode_api": this.network_mode_api,
        "picture_source": this.picture_source,
        "custom_hosts": this.custom_hosts,
        "speed_test_pool": this.speed_test_pool,
        "proxy_type": this.proxy_type,
        "proxy_host": this.proxy_host,
        "proxy_port": this.proxy_port,
        "image_cache_limit_mb": this.image_cache_limit_mb
      };
      const jsonStr: string = JSON.stringify(data);
      await preferenceUtil.put(AppConstants.KEY_APP_SETTINGS, jsonStr);
    } catch (error) {
      logger.error("[AppSettings] 保存失败:", error);
    }
  }

  /**
   * 把网络相关设置同步给直连层（NetworkModeState + PixivHosts 用户 hosts）
   * 在 load / reset / 设置页变更后调用
   */
  public syncNetworkState(): void {
    networkModeState.setAuthMode(parseNetworkMode(this.network_mode_auth));
    networkModeState.setApiMode(parseNetworkMode(this.network_mode_api));
    networkModeState.setPictureSource(this.picture_source);
    networkModeState.setProxyServer(this.buildProxyUrl());
    this.syncArkWebProxy();
    this.applyCustomHosts();
    this.applySpeedPool();
  }

  /**
   * 把代理设置同步给 ArkWeb：WebView 网络栈不读应用层代理配置，
   * 被墙站点（danbooru/twitter 等）直连必然失败，需通过 ProxyController 显式下发；
   * 以图搜图站点保持直连以维持 CF 盾与直连上传行为
   */
  private syncArkWebProxy(): void {
    const proxyUrl = this.buildProxyUrl();
    try {
      if (proxyUrl.length === 0) {
        webview.ProxyController.removeProxyOverride(() => {
          logger.info("[AppSettings] arkweb proxy override removed");
        });
        return;
      }
      const config = new webview.ProxyConfig();
      config.insertProxyRule(this.toArkWebProxyRule(proxyUrl));
      config.insertBypassRule("*.saucenao.com");
      config.insertBypassRule("*.iqdb.org");
      config.insertBypassRule("*.ascii2d.net");
      webview.ProxyController.applyProxyOverride(config, () => {
        logger.info("[AppSettings] arkweb proxy override applied");
      });
    } catch (e) {
      logger.error("[AppSettings] arkweb proxy sync failed", e);
    }
  }

  /**
   * ArkWeb 代理规则 scheme 仅支持 http/https/socks，socks5/socks4 需归一为 socks
   */
  private toArkWebProxyRule(proxyUrl: string): string {
    if (proxyUrl.startsWith("socks5://")) {
      return `socks://${proxyUrl.substring("socks5://".length)}`;
    }
    if (proxyUrl.startsWith("socks4://")) {
      return `socks://${proxyUrl.substring("socks4://".length)}`;
    }
    return proxyUrl;
  }

  /**
   * 组装代理完整 URL（类型://地址:端口）
   * 地址为空或端口非法（非 1-65535）时返回空串，代理模式回退系统网络
   */
  private buildProxyUrl(): string {
    const host = this.proxy_host.trim();
    const port = this.proxy_port.trim();
    if (host.length === 0 || !/^\d+$/.test(port)) {
      return '';
    }
    const portNum = parseInt(port);
    if (portNum <= 0 || portNum > 65535) {
      return '';
    }
    return `${this.proxy_type}://${host}:${port}`;
  }

  /**
   * 解析 custom_hosts（"host=ip" 分号分隔）并应用到 PixivHosts
   * 先清空再重建，保证删除条目后立即生效
   */
  private applyCustomHosts(): void {
    pixivHosts.clearUserHosts();
    const raw = this.custom_hosts.trim();
    if (!raw) {
      return;
    }
    const entries = raw.split(/[;\n，,]/);
    for (const entry of entries) {
      const trimmed = entry.trim();
      if (!trimmed) {
        continue;
      }
      const match = trimmed.match(new RegExp('^([A-Za-z0-9.\\-]+)[=\\s]+([0-9a-fA-F.:]+)$'));
      if (match) {
        pixivHosts.setUserHost(match[1], match[2]);
      }
    }
  }

  /**
   * 解析 speed_test_pool（逗号分隔 IP，按实测吞吐降序）并应用到 PixivHosts 图片 CDN 池
   * 在 load / reset / 测速完成后调用
   */
  private applySpeedPool(): void {
    const raw = this.speed_test_pool.trim();
    if (!raw) {
      return;
    }
    const ips: string[] = [];
    const parts = raw.split(',');
    for (const part of parts) {
      const ip = part.trim();
      if (ip && !ips.includes(ip)) {
        ips.push(ip);
      }
    }
    pixivHosts.setSpeedPool(ips);
  }

  public async reset(): Promise<void> {
    try {
      // 重置 App 配置
      this.max_download_count = '5';
      this.image_preview_quality = 'medium';
      this.image_detail_quality = 'large';
      this.image_view_quality = 'original';
      this.rank_modes = []
      this.novel_rank_modes = []
      this.file_name = FunctionConstants.DEFAULT_SAVE_FORMAT;
      this.share_text = FunctionConstants.DEFAULT_SHARE_FORMAT;
      this.show_ai_sign = true;
      this.show_illust_title = true;
      this.show_H = false;
      this.private_collecting = false
      this.follow_after_collecting = false;
      this.download_after_collecting = false;
      this.collecting_when_download = false;
      this.novel_export_format = 'txt';
      this.novel_auto_export = false;
      this.fanbox_auto_export = true;
      this.swiper_browsing = true;
      this.show_thumbnail = false;
      this.app_mode = AppMode.ILLUST
      this.use_saucenao_webview = false
      this.image_search_source = 'saucenao'
      this.mute_enabled = true
      this.app_continuation = true
      this.account_sync = true
      this.network_mode_auth = 'standard';
      this.network_mode_api = 'standard';
      this.picture_source = DEFAULT_IMAGE_HOST;
      this.custom_hosts = '';
      this.speed_test_pool = '';
      this.proxy_type = 'http';
      this.proxy_host = '';
      this.proxy_port = '';
      this.image_cache_limit_mb = '512';

      this.syncNetworkState();
      this.save()
      logger.info("[AppSettings] App配置已恢复默认");
    } catch (error) {
      logger.error("[AppSettings] 重置失败:", error);
    }
  }

}

export const appSettings: AppSettings = new AppSettings()
