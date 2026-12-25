/// 源可用性检测结果存储。
///
/// 结果只在源管理页展示（行徽章 / 汇总），不做查询与统计，因此走单键
/// SharedPreferences 而不是新开 Hive box：量级与「源状态覆盖」同级
/// （每源一条记录），键值紧凑编码即可。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'source_probe_service.dart';

class SourceProbeStore extends ChangeNotifier {
  static const String _prefsKey = 'source_probe_v1';

  final Map<String, SourceProbeResult> _results = <String, SourceProbeResult>{};
  bool _loaded = false;
  bool _persistScheduled = false;

  bool get loaded => _loaded;

  /// 只读快照（id → 结果）。
  Map<String, SourceProbeResult> get results =>
      Map<String, SourceProbeResult>.unmodifiable(_results);

  SourceProbeResult? resultFor(String id) => _results[id];

  /// 启动时载入历史结果（失败静默：检测数据丢了大不了重测）。
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String? raw = prefs.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return;
      final dynamic decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      decoded.forEach((dynamic key, dynamic value) {
        if (key is! String || value is! Map) return;
        final SourceProbeResult? result =
            SourceProbeResult.fromJson(Map<String, dynamic>.from(value));
        if (result != null) _results[key] = result;
      });
      notifyListeners();
    } catch (e) {
      debugPrint('[SourceProbeStore] load failed: $e');
    }
  }

  /// 写入一条结果。[silent] 为 true 时只落内存不通知（批量检测期间用，
  /// 由调用方按批调用 [notifyChanged] 刷新，避免每源一次全列表重建）。
  void record(String id, SourceProbeResult result, {bool silent = false}) {
    if (id.isEmpty) return;
    _results[id] = result;
    if (!silent) notifyListeners();
    _schedulePersist();
  }

  /// 手动触发刷新（批量检测按批回调）。
  void notifyChanged() => notifyListeners();

  /// 丢弃单个源的结果（源被删除后调用：同 id 重新导入时不该继承旧结论）。
  void forget(String id) {
    if (_results.remove(id) != null) {
      notifyListeners();
      _schedulePersist();
    }
  }

  /// 清空全部检测结果（换库或用户主动重置时用）。
  Future<void> clear() async {
    if (_results.isEmpty) return;
    _results.clear();
    notifyListeners();
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefsKey);
    } catch (_) {}
  }

  /// 删除已不存在的源的历史记录（源被删除后顺手清理，避免键无限增长）。
  void retainOnly(Iterable<String> ids) {
    final Set<String> keep = ids.toSet();
    final int before = _results.length;
    _results.removeWhere((String id, _) => !keep.contains(id));
    if (_results.length != before) _schedulePersist();
  }

  void _schedulePersist() {
    if (_persistScheduled) return;
    _persistScheduled = true;
    // 微延迟合并：批量检测每源都会写一次，合并成一次全量编码落盘。
    scheduleMicrotask(() async {
      _persistScheduled = false;
      try {
        final SharedPreferences prefs = await SharedPreferences.getInstance();
        final Map<String, dynamic> payload = <String, dynamic>{
          for (final MapEntry<String, SourceProbeResult> e in _results.entries)
            e.key: e.value.toJson(),
        };
        await prefs.setString(_prefsKey, jsonEncode(payload));
      } catch (e) {
        debugPrint('[SourceProbeStore] persist failed: $e');
      }
    });
  }
}
