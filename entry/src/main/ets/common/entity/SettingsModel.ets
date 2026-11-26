import { AppConstants } from "../constants/AppConstants";
import { preferenceUtil } from "../utils/persistence/PreferenceUtil";
import { ConfigurationConstant } from "@kit.AbilityKit";
import { FunctionConstants } from "../constants/FunctionConstants";
import { ReadingTheme } from "./NovelModel";
import { networkModeState, parseNetworkMode, DEFAULT_IMAGE_HOST } from "../../services/direct/NetworkModeState";
import { pixivHosts } from "../../services/direct/PixivHosts";

/**
 * UI 设定类
 */
@ObservedV2
export class _UISettings {
  @Trace language: string = 'zh-CN'
  @Trace main_show: string = '0'
  @Trace reading_color_mode: ReadingTheme = 'sepia'
  @Trace color_mode: ConfigurationConstant.ColorMode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET
  /** 阅读器字号（px） */
  @Trace reading_font_size: number = 18
  /** 阅读器行高倍数 */
  @Trace reading_line_height: number = 1.8
  /** 阅读模式：native 原生渲染 / webview 网页渲染 */
  @Trace reading_mode: string = 'native'

  constructor() {}

  public async load(): Promise<void> {
    try {
      const jsonStr: string = await preferenceUtil.get<string>(AppConstants.KEY_UI_SETTINGS, "");
      if (!jsonStr) return;
      const json: Record<string, Object> = JSON.parse(jsonStr);

      this.language = (json["language"] as string) ?? this.language;
      this.main_show = (json["main_show"] as string) ?? this.main_show;
      this.color_mode = (json["color_mode"] as number) ?? this.color_mode;
      this.reading_color_mode = (json["reading_color_mode"] as ReadingTheme) ?? this.reading_color_mode;
      this.reading_font_size = (json["reading_font_size"] as number) ?? this.reading_font_size;
      this.reading_line_height = (json["reading_line_height"] as number) ?? this.reading_line_height;
      this.reading_mode = (json["reading_mode"] as string) ?? this.reading_mode;

      console.info("[UISettings] UI配置加载成功");
    } catch (e) {
      console.error("[UISettings] JSON 解析失败，使用默认配置", e);
    }
  }

  @Monitor('language', 'main_show', 'color_mode', 'reading_color_mode', 'reading_font_size', 'reading_line_height', 'reading_mode')
  public async save(): Promise<void> {
    try {
      const data: Record<string, Object> = {
        "language": this.language,
        "main_show": this.main_show,
        "color_mode": this.color_mode,
        "reading_color_mode": this.reading_color_mode,
        "reading_font_size": this.reading_font_size,
        "reading_line_height": this.reading_line_height,
        "reading_mode": this.reading_mode
      };
      const jsonStr: string = JSON.stringify(data);
      await preferenceUtil.put(AppConstants.KEY_UI_SETTINGS, jsonStr);
    } catch (error) {
      console.error("[UISettings] 保存失败:", error);
    }
  }

  public async reset(): Promise<void> {
    try {
      this.language = 'zh-CN';
      this.main_show = '0';
      this.color_mode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
      this.reading_color_mode = 'light'
      this.reading_font_size = 18;
      this.reading_line_height = 1.8;
      this.reading_mode = 'native';
      this.save();
      console.info("[UISettings] UI配置已恢复默认");
    } catch (error) {
      console.error("[UISettings] 重置失败:", error);
    }
  }

}

export const  UISettings: _UISettings = new _UISettings()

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
  @Trace show_H: boolean = false
  @Trace private_collecting: boolean = false
  @Trace follow_after_collecting: boolean = false
  @Trace download_after_collecting: boolean = false
  @Trace collecting_when_download: boolean = false
  @Trace swiper_browsing: boolean = true
  @Trace show_thumbnail: boolean = false
  @Trace novel_mode: boolean = false
  /** 以图搜图用 WebView 打开 SauceNAO（关闭则用原生结果页） */
  @Trace use_saucenao_webview: boolean = false
  /** 屏蔽功能总开关（关闭后所有屏蔽规则暂停生效） */
  @Trace mute_enabled: boolean = true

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

  public async load(): Promise<void> {
    try {
      const jsonStr: string = await preferenceUtil.get<string>(AppConstants.KEY_APP_SETTINGS, "");
      if (!jsonStr) return;
      const json: Record<string, Object> = JSON.parse(jsonStr);

      this.max_download_count = (json["max_download_count"] as string) ?? this.max_download_count;
      this.image_preview_quality = (json["image_preview_quality"] as string) ?? this.image_preview_quality;
      this.image_detail_quality = (json["image_detail_quality"] as string) ?? this.image_detail_quality;
      this.image_view_quality = (json["image_view_quality"] as string) ?? this.image_view_quality;
      this.rank_modes = (json["rank_modes"] as string[]) ?? this.rank_modes;
      this.file_name = (json["file_name"] as string) ?? this.file_name;
      this.share_text = (json["share_text"] as string) ?? this.share_text;
      this.show_ai_sign = (json["show_ai_sign"] as boolean) ?? this.show_ai_sign;
      this.show_illust_title = (json["show_illust_title"] as boolean) ?? this.show_illust_title;
      this.show_H = (json["show_H"] as boolean) ?? this.show_H;
      this.private_collecting = (json["private_collecting"] as boolean) ?? this.private_collecting;
      this.follow_after_collecting = (json["follow_after_collecting"] as boolean) ?? this.follow_after_collecting;
      this.download_after_collecting = (json["download_after_collecting"] as boolean) ?? this.download_after_collecting;
      this.collecting_when_download = (json["collecting_when_download"] as boolean) ?? this.collecting_when_download;
      this.swiper_browsing = (json["swiper_browsing"] as boolean) ?? this.swiper_browsing;
      this.show_thumbnail = (json["show_thumbnail"] as boolean) ?? this.show_thumbnail;
      this.novel_mode = (json["novel_mode"] as boolean) ?? this.novel_mode;
      this.use_saucenao_webview = (json["use_saucenao_webview"] as boolean) ?? this.use_saucenao_webview;
      this.mute_enabled = (json["mute_enabled"] as boolean) ?? this.mute_enabled;
      this.network_mode_auth = (json["network_mode_auth"] as string) ?? this.network_mode_auth;
      this.network_mode_api = (json["network_mode_api"] as string) ?? this.network_mode_api;
      this.picture_source = (json["picture_source"] as string) ?? this.picture_source;
      this.custom_hosts = (json["custom_hosts"] as string) ?? this.custom_hosts;
      this.speed_test_pool = (json["speed_test_pool"] as string) ?? this.speed_test_pool;
      this.proxy_type = (json["proxy_type"] as string) ?? this.proxy_type;
      this.proxy_host = (json["proxy_host"] as string) ?? this.proxy_host;
      this.proxy_port = (json["proxy_port"] as string) ?? this.proxy_port;
      this.image_cache_limit_mb = (json["image_cache_limit_mb"] as string) ?? this.image_cache_limit_mb;

      console.info("[AppSettings] App配置加载成功");
    } catch (e) {
      console.error("[AppSettings] JSON 解析失败，使用默认配置", e);
    }
    // 无论是否有持久化数据，都把当前值同步给直连层
    this.syncNetworkState();
  }

  @Monitor('swiper_browsing', 'show_thumbnail', 'rank_modes', 'novel_mode', 'show_illust_title', 'image_cache_limit_mb', 'use_saucenao_webview', 'mute_enabled')
  public async save(): Promise<void> {
    try {
      const data: Record<string, Object> = {
        "max_download_count": this.max_download_count,
        "image_preview_quality": this.image_preview_quality,
        "image_detail_quality": this.image_detail_quality,
        "image_view_quality": this.image_view_quality,
        "rank_modes": this.rank_modes,
        "file_name": this.file_name,
        "share_text": this.share_text,
        "show_ai_sign": this.show_ai_sign,
        "show_illust_title": this.show_illust_title,
        "show_H": this.show_H,
        "private_collecting": this.private_collecting,
        "follow_after_collecting": this.follow_after_collecting,
        "download_after_collecting": this.download_after_collecting,
        "collecting_when_download": this.collecting_when_download,
        "swiper_browsing": this.swiper_browsing,
        "show_thumbnail": this.show_thumbnail,
        "novel_mode": this.novel_mode,
        "use_saucenao_webview": this.use_saucenao_webview,
        "mute_enabled": this.mute_enabled,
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
      console.error("[AppSettings] 保存失败:", error);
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
    this.applyCustomHosts();
    this.applySpeedPool();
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
      this.file_name = FunctionConstants.DEFAULT_SAVE_FORMAT;
      this.share_text = FunctionConstants.DEFAULT_SHARE_FORMAT;
      this.show_ai_sign = true;
      this.show_illust_title = true;
      this.show_H = false;
      this.private_collecting = false
      this.follow_after_collecting = false;
      this.download_after_collecting = false;
      this.collecting_when_download = false;
      this.swiper_browsing = true;
      this.show_thumbnail = false;
      this.novel_mode = false
      this.use_saucenao_webview = false
      this.mute_enabled = true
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
      console.info("[AppSettings] App配置已恢复默认");
    } catch (error) {
      console.error("[AppSettings] 重置失败:", error);
    }
  }

}

export const appSettings: AppSettings = new AppSettings()
