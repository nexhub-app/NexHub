/// 通用应用设置（项 2/3：启动界面 + 自定义日期格式）。
///
/// 持久化到 SharedPreferences（key: `general_settings_v1`），
/// 复用 [PrefsBackend] 抽象以便测试注入。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../comic/models/reader_preferences.dart';

/// 启动界面（与首页底部导航顺序一致：浏览→小说→媒体→漫画→设置）。
enum LaunchTab { browse, novel, media, comic, settings }

/// 自定义日期格式（项 3）。
enum AppDateFormat {
  /// 默认：yyyy/mm/dd
  defaultFormat,

  /// mm/dd/yy
  mmddyy,

  /// dd/mm/yy
  ddmmyy,

  /// yyyy-mm-dd
  yyyymmdd,

  /// dd mmm yyyy
  ddmmmyyyy,

  /// mmm dd
  mmmdd,

  /// yyyy
  yyyyOnly;

  /// 仅日期部分的格式串。
  String get datePattern {
    switch (this) {
      case AppDateFormat.defaultFormat:
        return 'yyyy/MM/dd';
      case AppDateFormat.mmddyy:
        return 'MM/dd/yy';
      case AppDateFormat.ddmmyy:
        return 'dd/MM/yy';
      case AppDateFormat.yyyymmdd:
        return 'yyyy-MM-dd';
      case AppDateFormat.ddmmmyyyy:
        return 'dd MMM yyyy';
      case AppDateFormat.mmmdd:
        return 'MMM dd';
      case AppDateFormat.yyyyOnly:
        return 'yyyy';
    }
  }

  /// 按本格式格式化时间。
  ///
  /// [withTime] 为 true 时追加 ` HH:mm`（用于「上次同步」等含时刻的场景）。
  String format(DateTime dt, {bool withTime = false}) {
    final pattern = withTime ? '${datePattern} HH:mm' : datePattern;
    return DateFormat(pattern).format(dt);
  }
}

/// 界面外壳档位（P1）。
///
/// 默认 [surface]：实色表面、无模糊。旧字段 [GeneralSettings.glassEffectEnabled]
/// 仅作为兼容镜像保留（保存时双写），新代码请读 [GeneralSettings.chromeStyle]。
enum NexChromeStyle {
  /// 默认：实色表面，无模糊。
  surface,

  /// 用户显式开启：BackdropFilter 高斯模糊。
  glass,

  /// 可选：液态玻璃，仅能力支持的平台可用（D6 定案前仅 iOS/macOS 候选启用）。
  liquidGlass,
}

/// 主界面背景模式（P1）。
enum NexBackgroundMode {
  /// 默认：纯色底，颜色随当前主题（莫奈动态取色 / 自定义主色）派生，无光晕。
  solid,

  /// 流动：主题色光晕缓慢游走的氛围底（原默认观感）。
  flow,

  /// 使用本地图片作为主界面背景（仅非 Focus 页面渲染，见 P4）。
  image,
}

/// 搜索页条件栏（源选择 + 字段分类）的显示方式。
enum SearchConditionDisplayMode {
  /// 默认：条件栏嵌在结果列表顶部，随列表一起滚走（无高度动画，不卡顿）。
  followScroll,

  /// 条件栏固定在结果区上方，向下滚动收起、向上滚动显现（带高度动画，可能卡顿）。
  autoHide,
}

/// 背景图压暗强度合法范围与默认值。
const double kBackgroundDimMin = 0.0;
const double kBackgroundDimMax = 0.8;
const double kBackgroundDimDefault = 0.35;

/// 背景图模糊强度合法范围与默认值。
const double kBackgroundBlurMin = 0.0;
const double kBackgroundBlurMax = 24.0;
const double kBackgroundBlurDefault = 0.0;

/// 玻璃栏位模糊强度合法范围与默认值。
const double kGlassBlurSigmaMin = 0.0;
const double kGlassBlurSigmaMax = 40.0;
const double kGlassBlurSigmaDefault = 18.0;

/// 玻璃栏位不透明度合法范围与默认值。
const double kGlassBarOpacityMin = 0.40;
const double kGlassBarOpacityMax = 0.95;
const double kGlassBarOpacityDefault = 0.78;

/// 顶栏玻璃不透明度合法范围与默认值（低于其他栏位，保证透过效果明显）。
const double kTopBarGlassOpacityMin = 0.20;
const double kTopBarGlassOpacityMax = 0.90;
const double kTopBarGlassOpacityDefault = 0.55;

/// 顶栏玻璃模糊强度合法范围与默认值（sigma，0–40，0 表示仅半透明）。
const double kTopBarGlassBlurSigmaMin = 0.0;
const double kTopBarGlassBlurSigmaMax = 40.0;
const double kTopBarGlassBlurSigmaDefault = 18.0;

/// 液态玻璃默认平台范围（D6 定案前）：仅 iOS / macOS 候选启用；
/// 其余平台（Android / Windows / Linux / 鸿蒙）一律回退，不弹阻塞对话框。
bool get defaultLiquidGlassSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS);

/// 判断背景图路径是否可读：文件存在且可打开。任何失败返回 false，不抛出。
bool defaultBackgroundImageReadable(String? path) {
  if (path == null || path.isEmpty) return false;
  try {
    final File file = File(path);
    if (!file.existsSync()) return false;
    final RandomAccessFile raf = file.openSync(mode: FileMode.read);
    raf.closeSync();
    return true;
  } on Object {
    return false;
  }
}

/// 数值解析：非 num / 非有限值回落 [fallback]，否则裁剪到 [min, max]。
double _clampedDoubleOr(
  Object? value,
  double fallback,
  double min,
  double max,
) {
  if (value is num) {
    final double d = value.toDouble();
    if (d.isFinite) return d.clamp(min, max).toDouble();
  }
  return fallback;
}

/// 默认 Hero 轮播图（用户首次启动时填充，可在 Hero 设置页替换为任意 URL/本地图）。
const List<String> kDefaultHeroImageUrls = <String>[
  'https://picsum.photos/seed/nexhub-hero-1/800/400',
  'https://picsum.photos/seed/nexhub-hero-2/800/400',
  'https://picsum.photos/seed/nexhub-hero-3/800/400',
];

/// 通用应用设置。
class GeneralSettings {
  final LaunchTab launchTab;
  final AppDateFormat dateFormat;

  /// 「已看」阈值百分比（50–100）。播放/阅读进度达到该比例视为已看。
  final int watchedThresholdPercent;

  /// 相关书籍模块为空时，是否按作者名再搜一次兜底（默认开启）。
  ///
  /// 基准 BookInfoViewModel：`relatedBooks` 没配或没命中时按作者搜索，
  /// 让详情页「猜你喜欢」不至于整块消失。
  final bool relatedBooksAuthorFallback;

  /// 是否记住播放/阅读位置（默认开启）。
  ///
  /// 关闭后，重新打开动漫/漫画/小说不再恢复上次进度，统一从开头开始。
  /// 仅门控「恢复」行为；明确点选某章节进入时本就从头开始，不受此影响。
  final bool rememberPosition;

  /// 是否开启年龄限制（默认开启）。
  ///
  /// 开启时，声明为成人分级（`ageRating: "mature"`）的源不会出现在浏览 /
  /// 搜索 / 首页等任何内容入口。关闭需要用户强制阅读并确认免责声明。
  final bool ageRestrictionEnabled;

  /// 是否隐藏通知内容（默认关闭）。
  ///
  /// 开启后，应用内通知（如 RSS 更新通知的未读数）不再显示具体数字，
  /// 只显示中性的「新内容」提示，避免旁人窥屏时泄露订阅内容多少。
  final bool hideNotificationContent;

  /// 界面外壳档位（P1，默认 [NexChromeStyle.surface]）。
  ///
  /// 新代码统一读该字段；旧字段 [glassEffectEnabled] 仅作为兼容镜像保留。
  final NexChromeStyle chromeStyle;

  /// 旧版毛玻璃开关（兼容字段，默认关闭）。
  ///
  /// 仅作为 [chromeStyle] 的镜像：保存时双写（`glass` / `liquidGlass` → true，
  /// `surface` → false），保证回滚到旧版本仍可读；新装与缺字段默认 false。
  final bool glassEffectEnabled;

  /// 玻璃栏位模糊强度（sigma，0–40，默认 18）。0 表示仅半透明、无模糊。
  final double glassBlurSigma;

  /// 玻璃栏位不透明度（0.40–0.95，默认 0.78，越低越通透）。
  /// 深色主题在应用时自动减去一档偏移（见 [AppTokens.glassTintDark]）。
  final double glassBarOpacity;

  /// 顶栏是否在毛玻璃 / 液态玻璃档位下常显半透明模糊（默认 true）。
  ///
  /// false 时退回「仅内容滚过顶栏下方才模糊」的保守行为。
  final bool topBarGlassAlways;

  /// 顶栏玻璃不透明度（0.20–0.90，默认 0.55，越低越通透）。
  /// 比底栏 / 侧栏更通透，让背景图与氛围底色能明显透过顶栏。
  final double topBarGlassOpacity;

  /// 顶栏玻璃模糊强度（sigma，0–40，默认 18，0 表示仅半透明不模糊）。
  /// 独立于底栏 / 侧栏的 [glassBlurSigma]，只作用于顶栏。
  final double topBarGlassBlurSigma;

  /// 主界面背景模式（P1，默认 [NexBackgroundMode.solid] 纯色底）。
  final NexBackgroundMode backgroundMode;

  /// 背景图路径（默认 null；`backgroundMode == image` 时要求存在且可读）。
  final String? backgroundImagePath;

  /// 背景图压暗强度（0.0–0.8，默认 0.35）。
  final double backgroundDim;

  /// 背景图模糊强度（0–24，默认 0.0 表示不模糊）。
  final double backgroundBlur;

  /// 是否用背景图生成主题 seed（默认关闭）。
  final bool backgroundSeedEnabled;

  /// 源管理拖拽排序的「断卡」动效（默认关闭，低配为默认）。
  ///
  /// 关闭（默认/低配）：整表一张静态强调色卡（首次对话版式），拖动中
  /// 卡片完全不动，仅浮起强调色浮卡；
  /// 开启（完整）：拖动时连体卡在被拖行处断开、断口两侧圆角实时跟手。
  final bool sourceDragSplitEffect;

  /// 窄屏底栏是否悬浮（默认关闭，贴底通栏）。
  ///
  /// 开启后底栏脱离屏幕左右与底边，以圆角胶囊浮在内容之上（毛玻璃档位下
  /// 仍透出并模糊下方内容）；宽屏左侧栏不受影响。
  final bool floatingBottomNav;

  /// Hero 轮播背景图 URL 列表（默认二次元图，可自定本地/网络）。
  final List<String> heroImageUrls;

  /// 鸿蒙：轻点系统状态栏回到当前页面顶部（默认开启）。
  final bool statusBarTapToTop;

  /// 首次启动引导是否已完成（项 9）。全新安装为 false，走完引导页后置 true。
  final bool onboardingCompleted;

  /// 搜索页条件栏（源选择 + 字段分类）的显示方式（默认跟随滑动）。
  final SearchConditionDisplayMode searchConditionDisplay;

  const GeneralSettings({
    this.launchTab = LaunchTab.browse,
    this.dateFormat = AppDateFormat.defaultFormat,
    this.watchedThresholdPercent = 90,
    this.relatedBooksAuthorFallback = true,
    this.rememberPosition = true,
    this.ageRestrictionEnabled = true,
    this.hideNotificationContent = false,
    NexChromeStyle? chromeStyle,
    bool? glassEffectEnabled,
    this.glassBlurSigma = 18.0,
    this.glassBarOpacity = 0.78,
    this.topBarGlassAlways = true,
    this.topBarGlassOpacity = 0.55,
    this.topBarGlassBlurSigma = 18.0,
    this.backgroundMode = NexBackgroundMode.solid,
    this.backgroundImagePath,
    this.backgroundDim = 0.35,
    this.backgroundBlur = 0.0,
    this.backgroundSeedEnabled = false,
    this.sourceDragSplitEffect = false,
    this.floatingBottomNav = false,
    this.heroImageUrls = kDefaultHeroImageUrls,
    this.statusBarTapToTop = true,
    this.onboardingCompleted = false,
    this.searchConditionDisplay = SearchConditionDisplayMode.followScroll,
  })  : chromeStyle = chromeStyle ??
            (glassEffectEnabled == true
                ? NexChromeStyle.glass
                : NexChromeStyle.surface),
        // 旧开关镜像：未显式传旧开关时由 chromeStyle 推导。
        glassEffectEnabled = glassEffectEnabled ??
            (chromeStyle != null && chromeStyle != NexChromeStyle.surface);

  GeneralSettings copyWith({
    LaunchTab? launchTab,
    AppDateFormat? dateFormat,
    int? watchedThresholdPercent,
    bool? relatedBooksAuthorFallback,
    bool? rememberPosition,
    bool? ageRestrictionEnabled,
    bool? hideNotificationContent,
    NexChromeStyle? chromeStyle,
    bool? glassEffectEnabled,
    double? glassBlurSigma,
    double? glassBarOpacity,
    bool? topBarGlassAlways,
    double? topBarGlassOpacity,
    double? topBarGlassBlurSigma,
    NexBackgroundMode? backgroundMode,
    String? backgroundImagePath,
    bool clearBackgroundImagePath = false,
    double? backgroundDim,
    double? backgroundBlur,
    bool? backgroundSeedEnabled,
    bool? sourceDragSplitEffect,
    bool? floatingBottomNav,
    List<String>? heroImageUrls,
    bool? statusBarTapToTop,
    bool? onboardingCompleted,
    SearchConditionDisplayMode? searchConditionDisplay,
  }) {
    // 档位与旧开关保持一致：显式传 chromeStyle 时旧开关跟随；仅传旧开关时
    // 档位跟随（true → glass，保留已有 liquidGlass；false → surface）。
    final NexChromeStyle nextChrome;
    if (chromeStyle != null) {
      nextChrome = chromeStyle;
    } else if (glassEffectEnabled != null) {
      nextChrome = glassEffectEnabled
          ? (this.chromeStyle == NexChromeStyle.liquidGlass
              ? NexChromeStyle.liquidGlass
              : NexChromeStyle.glass)
          : NexChromeStyle.surface;
    } else {
      nextChrome = this.chromeStyle;
    }
    return GeneralSettings(
      launchTab: launchTab ?? this.launchTab,
      dateFormat: dateFormat ?? this.dateFormat,
      watchedThresholdPercent:
          watchedThresholdPercent ?? this.watchedThresholdPercent,
      relatedBooksAuthorFallback:
          relatedBooksAuthorFallback ?? this.relatedBooksAuthorFallback,
      rememberPosition: rememberPosition ?? this.rememberPosition,
      ageRestrictionEnabled:
          ageRestrictionEnabled ?? this.ageRestrictionEnabled,
      hideNotificationContent:
          hideNotificationContent ?? this.hideNotificationContent,
      chromeStyle: nextChrome,
      glassBlurSigma: glassBlurSigma ?? this.glassBlurSigma,
      glassBarOpacity: glassBarOpacity ?? this.glassBarOpacity,
      topBarGlassAlways: topBarGlassAlways ?? this.topBarGlassAlways,
      topBarGlassOpacity: topBarGlassOpacity ?? this.topBarGlassOpacity,
      topBarGlassBlurSigma: topBarGlassBlurSigma ?? this.topBarGlassBlurSigma,
      backgroundMode: backgroundMode ?? this.backgroundMode,
      // 传 null 默认表示「保持不变」；显式清除走 clearBackgroundImagePath。
      backgroundImagePath: clearBackgroundImagePath
          ? null
          : (backgroundImagePath ?? this.backgroundImagePath),
      backgroundDim: backgroundDim ?? this.backgroundDim,
      backgroundBlur: backgroundBlur ?? this.backgroundBlur,
      backgroundSeedEnabled:
          backgroundSeedEnabled ?? this.backgroundSeedEnabled,
      sourceDragSplitEffect:
          sourceDragSplitEffect ?? this.sourceDragSplitEffect,
      floatingBottomNav: floatingBottomNav ?? this.floatingBottomNav,
      heroImageUrls: heroImageUrls ?? this.heroImageUrls,
      statusBarTapToTop: statusBarTapToTop ?? this.statusBarTapToTop,
      onboardingCompleted: onboardingCompleted ?? this.onboardingCompleted,
      searchConditionDisplay:
          searchConditionDisplay ?? this.searchConditionDisplay,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'launchTab': launchTab.name,
        'dateFormat': dateFormat.name,
        'watchedThresholdPercent': watchedThresholdPercent,
        'relatedBooksAuthorFallback': relatedBooksAuthorFallback,
        'rememberPosition': rememberPosition,
        'ageRestrictionEnabled': ageRestrictionEnabled,
        'hideNotificationContent': hideNotificationContent,
        // 双写：新字段 chromeStyle + 旧开关镜像，保证回滚旧版本可读。
        'chromeStyle': chromeStyle.name,
        'glassEffectEnabled': chromeStyle != NexChromeStyle.surface,
        'glassBlurSigma': glassBlurSigma,
        'glassBarOpacity': glassBarOpacity,
        'topBarGlassAlways': topBarGlassAlways,
        'topBarGlassOpacity': topBarGlassOpacity,
        'topBarGlassBlurSigma': topBarGlassBlurSigma,
        'backgroundMode': backgroundMode.name,
        'backgroundImagePath': backgroundImagePath,
        'backgroundDim': backgroundDim,
        'backgroundBlur': backgroundBlur,
        'backgroundSeedEnabled': backgroundSeedEnabled,
        'sourceDragSplitEffect': sourceDragSplitEffect,
        'floatingBottomNav': floatingBottomNav,
        'heroImageUrls': heroImageUrls,
        'statusBarTapToTop': statusBarTapToTop,
        'onboardingCompleted': onboardingCompleted,
        'searchConditionDisplay': searchConditionDisplay.name,
      };

  /// 从 JSON 解析并迁移。
  ///
  /// [backgroundImageReadable] 用于校验 `backgroundMode == image` 时的背景图
  /// 路径是否可读；缺省走真实文件系统检查（[defaultBackgroundImageReadable]），
  /// 不可读/缺失时回退默认 [NexBackgroundMode.solid]。
  factory GeneralSettings.fromJson(
    Map<String, dynamic> json, {
    bool Function(String? path)? backgroundImageReadable,
  }) {
    LaunchTab tab = LaunchTab.browse;
    if (json['launchTab'] is String) {
      tab = LaunchTab.values.firstWhere(
        (e) => e.name == json['launchTab'],
        orElse: () => LaunchTab.browse,
      );
    }
    AppDateFormat fmt = AppDateFormat.defaultFormat;
    if (json['dateFormat'] is String) {
      fmt = AppDateFormat.values.firstWhere(
        (e) => e.name == json['dateFormat'],
        orElse: () => AppDateFormat.defaultFormat,
      );
    }
    // 外壳档位：新字段优先；缺失时按旧 glassEffectEnabled 迁移
    // （true → glass，false / 缺失 → surface）；非法字符串回落 surface。
    NexChromeStyle chrome = NexChromeStyle.surface;
    final Object? rawChrome = json['chromeStyle'];
    if (rawChrome is String) {
      chrome = NexChromeStyle.values.firstWhere(
        (NexChromeStyle e) => e.name == rawChrome,
        orElse: () => NexChromeStyle.surface,
      );
    } else if (rawChrome == null && json['glassEffectEnabled'] == true) {
      chrome = NexChromeStyle.glass;
    }
    // 背景模式与新版本默认值（纯色）；兼容旧版：
    // - 'none' 是旧版「未开启背景图」，迁移到新版默认 solid；
    // - 缺失 / 非法字符串回落 solid；
    // - image 但路径缺失或不可读回退 solid。
    NexBackgroundMode bgMode = NexBackgroundMode.solid;
    final Object? rawBgMode = json['backgroundMode'];
    if (rawBgMode is String && rawBgMode != 'none') {
      bgMode = NexBackgroundMode.values.firstWhere(
        (NexBackgroundMode e) => e.name == rawBgMode,
        orElse: () => NexBackgroundMode.solid,
      );
    }
    final Object? rawBgPath = json['backgroundImagePath'];
    String? bgPath;
    if (rawBgPath is String && rawBgPath.trim().isNotEmpty) {
      bgPath = rawBgPath.trim();
    }
    if (bgMode == NexBackgroundMode.image) {
      final bool Function(String? path) readable =
          backgroundImageReadable ?? defaultBackgroundImageReadable;
      if (bgPath == null || !readable(bgPath)) {
        bgMode = NexBackgroundMode.solid;
      }
    }
    return GeneralSettings(
      launchTab: tab,
      dateFormat: fmt,
      watchedThresholdPercent: _clampThreshold(
        (json['watchedThresholdPercent'] as num?)?.toInt() ?? 90,
      ),
      relatedBooksAuthorFallback:
          (json['relatedBooksAuthorFallback'] as bool?) ?? true,
      rememberPosition: (json['rememberPosition'] as bool?) ?? true,
      // 缺省 / 脏数据一律回落到「开启年龄限制」这一安全侧。
      ageRestrictionEnabled: (json['ageRestrictionEnabled'] as bool?) ?? true,
      hideNotificationContent:
          (json['hideNotificationContent'] as bool?) ?? false,
      // 新装/缺字段默认实色表面；旧用户已保存的 glassEffectEnabled=true
      // 在上方迁移为 chromeStyle=glass，旧开关镜像保持 true。
      chromeStyle: chrome,
      glassEffectEnabled: chrome != NexChromeStyle.surface,
      glassBlurSigma: _clampedDoubleOr(
        json['glassBlurSigma'],
        kGlassBlurSigmaDefault,
        kGlassBlurSigmaMin,
        kGlassBlurSigmaMax,
      ),
      glassBarOpacity: _clampedDoubleOr(
        json['glassBarOpacity'],
        kGlassBarOpacityDefault,
        kGlassBarOpacityMin,
        kGlassBarOpacityMax,
      ),
      // 顶栏玻璃默认常显（新装与老用户升级都让透过效果直接可见）；缺省/脏值回落 true。
      topBarGlassAlways: (json['topBarGlassAlways'] as bool?) ?? true,
      topBarGlassOpacity: _clampedDoubleOr(
        json['topBarGlassOpacity'],
        kTopBarGlassOpacityDefault,
        kTopBarGlassOpacityMin,
        kTopBarGlassOpacityMax,
      ),
      topBarGlassBlurSigma: _clampedDoubleOr(
        json['topBarGlassBlurSigma'],
        kTopBarGlassBlurSigmaDefault,
        kTopBarGlassBlurSigmaMin,
        kTopBarGlassBlurSigmaMax,
      ),
      backgroundMode: bgMode,
      backgroundImagePath: bgPath,
      backgroundDim: _clampedDoubleOr(
        json['backgroundDim'],
        kBackgroundDimDefault,
        kBackgroundDimMin,
        kBackgroundDimMax,
      ),
      backgroundBlur: _clampedDoubleOr(
        json['backgroundBlur'],
        kBackgroundBlurDefault,
        kBackgroundBlurMin,
        kBackgroundBlurMax,
      ),
      backgroundSeedEnabled: json['backgroundSeedEnabled'] == true,
      // 缺省（老用户升级）回落 false：低配版为默认。
      sourceDragSplitEffect: (json['sourceDragSplitEffect'] as bool?) ?? false,
      // 缺省（老用户升级）回落 false：保持原有贴底通栏底栏。
      floatingBottomNav: (json['floatingBottomNav'] as bool?) ?? false,
      heroImageUrls: (json['heroImageUrls'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const <String>[],
      // 缺省（老用户升级）回落 true：鸿蒙端轻点状态栏回顶为系统级惯例。
      statusBarTapToTop: (json['statusBarTapToTop'] as bool?) ?? true,
      // 缺省（老用户升级/脏数据）回落 false：首次启动仍走引导，走完即置 true。
      onboardingCompleted: (json['onboardingCompleted'] as bool?) ?? false,
      // 缺省（老用户升级/脏数据）回落跟随滑动（默认，无高度动画不卡顿）。
      searchConditionDisplay: SearchConditionDisplayMode.values.firstWhere(
        (e) => e.name == json['searchConditionDisplay'],
        orElse: () => SearchConditionDisplayMode.followScroll,
      ),
    );
  }
}

/// 「已看」阈值百分比合法范围。
const int kWatchedThresholdMin = 50;
const int kWatchedThresholdMax = 100;

/// 将阈值百分比裁剪到合法范围 [kWatchedThresholdMin, kWatchedThresholdMax]。
int _clampThreshold(int value) =>
    value.clamp(kWatchedThresholdMin, kWatchedThresholdMax);

/// 判断进度比例是否达到「已看」阈值。
///
/// [progressRatio] 为 0.0–1.0 的进度比例（如 positionMs/durationMs 或
/// (currentPage+1)/totalPages）；[thresholdPercent] 为 50–100 的百分比阈值。
/// 达到或超过阈值返回 true，用于触发 `MediaWatchedManager.markWatched`。
bool progressReachesWatchedThreshold(
    double progressRatio, int thresholdPercent) {
  if (thresholdPercent <= 0) return progressRatio >= 0;
  final clamped =
      thresholdPercent.clamp(kWatchedThresholdMin, kWatchedThresholdMax);
  return progressRatio >= clamped / 100;
}

/// 通用设置持久化存储 + 变更广播（key: `general_settings_v1`）。
class GeneralSettingsStore extends ChangeNotifier {
  static const String _key = 'general_settings_v1';

  final PrefsBackend _backend;
  final bool Function(String? path) _backgroundImageReadable;
  final bool? _liquidGlassSupported;
  GeneralSettings _settings = const GeneralSettings();
  bool _loaded = false;

  GeneralSettingsStore({
    PrefsBackend? backend,
    bool Function(String? path)? backgroundImageReadable,
    bool? liquidGlassSupported,
  })  : _backend = backend ?? const SharedPrefsBackend(),
        _backgroundImageReadable =
            backgroundImageReadable ?? defaultBackgroundImageReadable,
        _liquidGlassSupported = liquidGlassSupported;

  /// 全局共享单例。
  static GeneralSettingsStore? _instance;
  static GeneralSettingsStore get instance {
    _instance ??= GeneralSettingsStore();
    if (!_instance!._loaded) {
      _instance!.load();
    }
    return _instance!;
  }

  GeneralSettings get settings => _settings;
  bool get loaded => _loaded;

  /// 「已看」阈值百分比（已裁剪到 50–100）。
  int get watchedThresholdPercent => _settings.watchedThresholdPercent;

  /// 当前外壳档位。
  NexChromeStyle get chromeStyle => _settings.chromeStyle;

  /// 当前平台是否启用液态玻璃（D6 定案前仅 iOS / macOS）。
  bool get liquidGlassSupported =>
      _liquidGlassSupported ?? defaultLiquidGlassSupported;

  /// 是否开启界面毛玻璃效果（旧兼容读取：等价于 chromeStyle != surface）。
  bool get glassEffectEnabled => _settings.glassEffectEnabled;

  /// 玻璃栏位模糊强度（sigma，0–40）。
  double get glassBlurSigma => _settings.glassBlurSigma;

  /// 玻璃栏位不透明度（0.40–0.95）。
  double get glassBarOpacity => _settings.glassBarOpacity;

  /// 顶栏玻璃是否常显（false 仅滚动穿透时启用）。
  bool get topBarGlassAlways => _settings.topBarGlassAlways;

  /// 顶栏玻璃不透明度（0.20–0.90）。
  double get topBarGlassOpacity => _settings.topBarGlassOpacity;

  /// 顶栏玻璃模糊强度（sigma，0–40）。
  double get topBarGlassBlurSigma => _settings.topBarGlassBlurSigma;

  /// 设置外壳档位（持久化、广播）。
  ///
  /// 平台不支持液态玻璃时静默回退到 [NexChromeStyle.surface]，不弹阻塞对话框。
  Future<void> setChromeStyle(NexChromeStyle value) async {
    NexChromeStyle next = value;
    if (next == NexChromeStyle.liquidGlass && !liquidGlassSupported) {
      next = NexChromeStyle.surface;
    }
    if (next == _settings.chromeStyle) return;
    await save(_settings.copyWith(chromeStyle: next));
  }

  /// 旧兼容入口：开关毛玻璃效果（持久化、广播）。
  ///
  /// 开启 → [NexChromeStyle.glass]（保留已有 liquidGlass）；关闭 → surface。
  Future<void> setGlassEffectEnabled(bool value) async {
    if (!value) {
      await setChromeStyle(NexChromeStyle.surface);
      return;
    }
    await setChromeStyle(
      _settings.chromeStyle == NexChromeStyle.liquidGlass
          ? NexChromeStyle.liquidGlass
          : NexChromeStyle.glass,
    );
  }

  /// 设置玻璃栏位模糊强度（0–40，持久化、广播）。
  Future<void> setGlassBlurSigma(double value) async {
    final double clamped = value.clamp(0.0, 40.0);
    if (clamped == _settings.glassBlurSigma) return;
    await save(_settings.copyWith(glassBlurSigma: clamped));
  }

  /// 设置玻璃栏位不透明度（0.40–0.95，持久化、广播）。
  Future<void> setGlassBarOpacity(double value) async {
    final double clamped = value.clamp(0.40, 0.95);
    if (clamped == _settings.glassBarOpacity) return;
    await save(_settings.copyWith(glassBarOpacity: clamped));
  }

  /// 设置顶栏玻璃是否常显（持久化、广播）。
  Future<void> setTopBarGlassAlways(bool value) async {
    if (value == _settings.topBarGlassAlways) return;
    await save(_settings.copyWith(topBarGlassAlways: value));
  }

  /// 设置顶栏玻璃不透明度（0.20–0.90，持久化、广播）。
  Future<void> setTopBarGlassOpacity(double value) async {
    final double clamped =
        value.clamp(kTopBarGlassOpacityMin, kTopBarGlassOpacityMax);
    if (clamped == _settings.topBarGlassOpacity) return;
    await save(_settings.copyWith(topBarGlassOpacity: clamped));
  }

  /// 设置顶栏玻璃模糊强度（sigma，0–40，持久化、广播）。
  Future<void> setTopBarGlassBlurSigma(double value) async {
    final double clamped =
        value.clamp(kTopBarGlassBlurSigmaMin, kTopBarGlassBlurSigmaMax);
    if (clamped == _settings.topBarGlassBlurSigma) return;
    await save(_settings.copyWith(topBarGlassBlurSigma: clamped));
  }

  /// 主界面背景模式。
  NexBackgroundMode get backgroundMode => _settings.backgroundMode;

  /// 背景图路径。
  String? get backgroundImagePath => _settings.backgroundImagePath;

  /// 背景图压暗强度（0.0–0.8）。
  double get backgroundDim => _settings.backgroundDim;

  /// 背景图模糊强度（0–24）。
  double get backgroundBlur => _settings.backgroundBlur;

  /// 是否用背景图生成主题 seed。
  bool get backgroundSeedEnabled => _settings.backgroundSeedEnabled;

  /// 当前是否已有可读的背景图文件（可直接切到 [NexBackgroundMode.image]）。
  bool get hasReadableBackgroundImage {
    final String? path = _settings.backgroundImagePath;
    return path != null && path.isNotEmpty && _backgroundImageReadable(path);
  }

  /// 设置主界面背景模式（持久化、广播）。
  ///
  /// 选择 [NexBackgroundMode.image] 但当前路径缺失 / 不可读时忽略本次切换
  /// （保持原样式；原样式本身是 image 时回落默认 [NexBackgroundMode.solid]）。
  Future<void> setBackgroundMode(NexBackgroundMode value) async {
    NexBackgroundMode next = value;
    if (next == NexBackgroundMode.image && !hasReadableBackgroundImage) {
      final NexBackgroundMode current = _settings.backgroundMode;
      next = current == NexBackgroundMode.image
          ? NexBackgroundMode.solid
          : current;
    }
    if (next == _settings.backgroundMode) return;
    await save(_settings.copyWith(backgroundMode: next));
  }

  /// 设置背景图路径（持久化、广播）。
  ///
  /// 传 null / 空串表示清除并回到默认 [NexBackgroundMode.solid]；路径可读时
  /// 自动启用 image 模式，不可读时回退 solid（路径仍保留，便于界面提示）。
  Future<void> setBackgroundImagePath(String? path) async {
    final String? normalized =
        (path == null || path.trim().isEmpty) ? null : path.trim();
    final NexBackgroundMode nextMode = normalized != null &&
            _backgroundImageReadable(normalized)
        ? NexBackgroundMode.image
        : NexBackgroundMode.solid;
    if (normalized == _settings.backgroundImagePath &&
        nextMode == _settings.backgroundMode) {
      return;
    }
    await save(_settings.copyWith(
      backgroundImagePath: normalized,
      clearBackgroundImagePath: normalized == null,
      backgroundMode: nextMode,
    ));
  }

  /// 设置背景图压暗强度（0.0–0.8，持久化、广播）。
  Future<void> setBackgroundDim(double value) async {
    final double clamped = value.clamp(kBackgroundDimMin, kBackgroundDimMax);
    if (clamped == _settings.backgroundDim) return;
    await save(_settings.copyWith(backgroundDim: clamped));
  }

  /// 设置背景图模糊强度（0–24，持久化、广播）。
  Future<void> setBackgroundBlur(double value) async {
    final double clamped = value.clamp(kBackgroundBlurMin, kBackgroundBlurMax);
    if (clamped == _settings.backgroundBlur) return;
    await save(_settings.copyWith(backgroundBlur: clamped));
  }

  /// 设置是否用背景图生成主题 seed（持久化、广播）。
  Future<void> setBackgroundSeedEnabled(bool value) async {
    if (value == _settings.backgroundSeedEnabled) return;
    await save(_settings.copyWith(backgroundSeedEnabled: value));
  }

  /// 是否启用源管理拖拽排序的「断卡」动效。
  bool get sourceDragSplitEffect => _settings.sourceDragSplitEffect;

  /// 设置源管理拖拽排序的「断卡」动效（持久化、广播）。
  Future<void> setSourceDragSplitEffect(bool value) async {
    if (value == _settings.sourceDragSplitEffect) return;
    await save(_settings.copyWith(sourceDragSplitEffect: value));
  }

  /// 窄屏底栏是否悬浮（默认贴底通栏）。
  bool get floatingBottomNav => _settings.floatingBottomNav;

  /// 设置窄屏底栏悬浮（持久化、广播）。
  Future<void> setFloatingBottomNav(bool value) async {
    if (value == _settings.floatingBottomNav) return;
    await save(_settings.copyWith(floatingBottomNav: value));
  }

  /// 搜索页条件栏（源选择 + 字段分类）显示方式（默认跟随滑动）。
  SearchConditionDisplayMode get searchConditionDisplay =>
      _settings.searchConditionDisplay;

  /// 设置搜索页条件栏显示方式（持久化、广播）。
  Future<void> setSearchConditionDisplay(SearchConditionDisplayMode value) async {
    if (value == _settings.searchConditionDisplay) return;
    await save(_settings.copyWith(searchConditionDisplay: value));
  }

  /// 鸿蒙：是否轻点状态栏回到页面顶部。
  bool get statusBarTapToTop => _settings.statusBarTapToTop;

  /// 设置鸿蒙状态栏点按回顶（持久化、广播）。
  Future<void> setStatusBarTapToTop(bool value) async {
    if (value == _settings.statusBarTapToTop) return;
    await save(_settings.copyWith(statusBarTapToTop: value));
  }

  /// 设置「已看」阈值百分比（自动裁剪到 50–100 并持久化、广播）。
  Future<void> setWatchedThresholdPercent(int value) async {
    final clamped = _clampThreshold(value);
    if (clamped == _settings.watchedThresholdPercent) return;
    await save(_settings.copyWith(watchedThresholdPercent: clamped));
  }

  Future<GeneralSettings> load() async {
    // 幂等：已加载（或被 save 抢先标记为已加载）时直接返回当前值，
    // 避免首次异步 load 完成过晚、用旧值覆盖用户刚保存的设置（导致
    // “改了日期格式却没生效”的竞态）。
    if (_loaded) return _settings;
    final String? raw = await _backend.get(_key);
    // 二次校验：若在 await 期间发生了 save（save 会置 _loaded=true），
    // 说明最新值已被 save 写入，此处不再用旧 raw 覆盖。
    if (!_loaded) {
      if (raw == null || raw.isEmpty) {
        _settings = const GeneralSettings();
      } else {
        try {
          _settings = GeneralSettings.fromJson(
            jsonDecode(raw) as Map<String, dynamic>,
            backgroundImageReadable: _backgroundImageReadable,
          );
        } on Object {
          _settings = const GeneralSettings();
        }
      }
      _loaded = true;
    }
    notifyListeners();
    return _settings;
  }

  Future<void> save(GeneralSettings settings) async {
    _settings = settings;
    _loaded = true;
    await _backend.set(_key, jsonEncode(settings.toJson()));
    notifyListeners();
  }
}
