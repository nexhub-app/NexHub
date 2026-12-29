/// 底部弹出面板的高度偏好（占屏幕高度比例）。
///
/// 三个界面各自记忆自己的高度：小说阅读器设置面板、漫画阅读器设置面板、
/// 视频播放器竖屏底部弹窗。统一走 [SharedPrefsBackend]（shared_preferences），
/// 不新增 Hive box。
library;

import '../comic/models/reader_preferences.dart';

/// 面板高度比例常量与持久化键。
class PanelSizeSettings {
  PanelSizeSettings._();

  /// 高度可调范围（占屏幕高度比例）。
  static const double minFraction = 0.30;
  static const double maxFraction = 0.95;

  /// 小说 / 漫画阅读器设置面板默认高度（沿用原 55%）。
  static const double defaultReaderFraction = 0.55;

  static const String novelPanelKey = 'panel_height_novel_v1';
  static const String mangaPanelKey = 'panel_height_manga_v1';
  static const String playerPanelKey = 'panel_height_player_v1';
}

/// 面板高度偏好的读写（带范围夹取与容错）。
class PanelSizeSettingsStore {
  PanelSizeSettingsStore({PrefsBackend? backend})
      : _backend = backend ?? const SharedPrefsBackend();

  static final PanelSizeSettingsStore instance = PanelSizeSettingsStore();

  final PrefsBackend _backend;

  /// 读取已保存的比例；没有保存过或解析失败返回 null。
  Future<double?> getFraction(String key) async {
    try {
      final String? raw = await _backend.get(key);
      if (raw == null || raw.isEmpty) return null;
      final double? value = double.tryParse(raw);
      if (value == null || !value.isFinite) return null;
      return value.clamp(
        PanelSizeSettings.minFraction,
        PanelSizeSettings.maxFraction,
      );
    } on Object {
      return null;
    }
  }

  /// 读取阅读器面板比例；没有保存过时回落到默认 55%。
  Future<double> getReaderFraction(String key) async =>
      (await getFraction(key)) ?? PanelSizeSettings.defaultReaderFraction;

  /// 保存比例（自动夹取到允许范围，写入失败静默忽略）。
  Future<void> setFraction(String key, double value) async {
    final double clamped = value.clamp(
      PanelSizeSettings.minFraction,
      PanelSizeSettings.maxFraction,
    );
    try {
      await _backend.set(key, clamped.toStringAsFixed(4));
    } on Object {
      // best-effort：持久化失败不影响当前会话内的调节。
    }
  }
}
