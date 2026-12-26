/// 背景图取色联动（P4-3）。
///
/// 监听通用设置：用户开启「背景图取色」且背景图有效时，按图片指纹
/// （路径 + 修改时间 + 大小）提取一次主色注入 [ThemeController]；
/// 切换图片才重算，关闭开关立即清除（回到系统莫奈 / 用户自定义 seed）。
/// 该 seed 的优先级高于系统莫奈（见 [ThemeController] 类注释）。
///
/// 提取复用既有降采样统计 [extractAccentColor]（`material_ui` 当前版本
/// 未提供 `ColorScheme.fromImageProvider`，故沿用本地实现，鸿蒙同样可用）。
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../settings/general_settings.dart';
import 'image_accent_extractor.dart';
import 'theme_controller.dart';

/// 背景图 seed 提取器签名（测试可注入）。
typedef BackgroundSeedExtractor = Future<Color?> Function(String path);

/// 图片指纹生成器（默认读真实文件的修改时间与大小；测试可注入）。
typedef BackgroundSeedFingerprint = String? Function(String path);

/// 背景图取色控制器：设置 / 主题之间的单向同步。
class BackgroundSeedController {
  BackgroundSeedController({
    required ThemeController theme,
    GeneralSettingsStore? store,
    BackgroundSeedExtractor? extractor,
    BackgroundSeedFingerprint? fingerprint,
  })  : _theme = theme,
        _storeOverride = store,
        _extractor = extractor ?? _defaultExtractor,
        _fingerprint = fingerprint ?? _defaultFingerprint;

  final ThemeController _theme;
  final GeneralSettingsStore? _storeOverride;
  final BackgroundSeedExtractor _extractor;
  final BackgroundSeedFingerprint _fingerprint;

  GeneralSettingsStore get _store =>
      _storeOverride ?? GeneralSettingsStore.instance;

  /// 指纹 → seed 缓存（同一图片不重复解码；null 也缓存，避免无效图反复重试）。
  final Map<String, Color?> _memo = <String, Color?>{};

  String? _currentKey;
  int _token = 0;
  bool _disposed = false;

  static Future<Color?> _defaultExtractor(String path) =>
      extractAccentColor(url: path);

  static String? _defaultFingerprint(String path) {
    try {
      final File file = File(path);
      if (!file.existsSync()) return null;
      final FileStat stat = file.statSync();
      return '$path|${stat.modified.millisecondsSinceEpoch}|${stat.size}';
    } on Object {
      return null;
    }
  }

  /// 开始监听设置并立即同步一次当前状态。
  void attach() {
    _store.addListener(_onChanged);
    unawaited(refresh());
  }

  void _onChanged() => unawaited(refresh());

  /// 按当前设置重新计算背景图 seed。
  Future<void> refresh() async {
    if (_disposed) return;
    final GeneralSettings settings = _store.settings;
    final String? path = settings.backgroundImagePath;
    final bool enabled = settings.backgroundSeedEnabled &&
        settings.backgroundMode == NexBackgroundMode.image &&
        path != null &&
        path.isNotEmpty;
    if (!enabled) {
      _currentKey = null;
      _token++;
      _theme.setBackgroundSeed(null);
      return;
    }
    final String? key = _fingerprint(path);
    if (key == null) {
      // 文件缺失 / 不可读：清除背景 seed，回退用户自定义 seed 或系统莫奈。
      _currentKey = null;
      _token++;
      _theme.setBackgroundSeed(null);
      return;
    }
    if (key == _currentKey) return;
    _currentKey = key;
    final int token = ++_token;
    Color? color;
    if (_memo.containsKey(key)) {
      color = _memo[key];
    } else {
      try {
        color = await _extractor(path);
      } on Object {
        color = null;
      }
      if (_memo.length > 8) _memo.clear();
      _memo[key] = color;
    }
    // 提取期间设置可能又变了（换图 / 关开关）：丢弃过期结果。
    if (_disposed || token != _token) return;
    _theme.setBackgroundSeed(color);
  }

  void dispose() {
    _disposed = true;
    _store.removeListener(_onChanged);
  }
}
