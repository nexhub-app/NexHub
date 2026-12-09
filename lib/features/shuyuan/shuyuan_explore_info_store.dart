/// 发现页选项栏的持久化状态（legado `infoMap_<bookSourceUrl>` 等效物）。
///
/// toggle/select 的选中项、text 输入内容存在这里；exploreUrl / viewName /
/// action 脚本求值时都以 `infoMap` 绑定注入。legado 以书源 URL 为键，本实现
/// 同样如此（不用内部 PluginConfig.id，保证书源迁移后状态仍可用）。
///
/// 存储按源分键（`<ns>:<sourceKey>`，审计 X29）：一个源的状态写坏不会让
/// 其它源的发现选项一起丢。
library;

import 'dart:convert';

import 'source_prefs_shard.dart';

class ShuyuanExploreInfoStore {
  ShuyuanExploreInfoStore._();

  static const String _ns = 'shuyuan_explore_info_v2';

  /// 旧版单 JSON 键（迁移后删除）。
  static const String _legacyKey = 'shuyuan_explore_info_v1';

  static const SourcePrefsShard _shard = SourcePrefsShard(_ns);

  static final Map<String, Map<String, String>> _cache =
      <String, Map<String, String>>{};

  static bool _migrated = false;

  static Future<void> _ensureMigrated() async {
    if (_migrated) return;
    _migrated = true;
    await _shard.migrateLegacy(_legacyKey);
  }

  /// 丢弃某个键（书源地址）的发现选项状态：源被编辑/换地址后旧分类勾选不再适用。
  static Future<void> forget(String key) async {
    if (key.isEmpty) return;
    _cache.remove(key);
    await _shard.remove(key);
  }

  static Future<Map<String, String>> load(String sourceKey) async {
    final cached = _cache[sourceKey];
    if (cached != null) return Map<String, String>.from(cached);
    await _ensureMigrated();
    final raw = await _shard.readRaw(sourceKey);
    if (raw == null || raw.isEmpty) {
      return _cache[sourceKey] = <String, String>{};
    }
    final out = <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        decoded.forEach((k, v) {
          out[k.toString()] = v?.toString() ?? '';
        });
      }
    } catch (_) {
      // 单源数据坏掉只丢这一源。
    }
    _cache[sourceKey] = out;
    return Map<String, String>.from(out);
  }

  static Future<void> save(String sourceKey, Map<String, String> infoMap) async {
    if (infoMap.isEmpty) {
      _cache.remove(sourceKey);
      await _shard.remove(sourceKey);
      return;
    }
    final copy = Map<String, String>.from(infoMap);
    _cache[sourceKey] = copy;
    await _shard.writeRaw(sourceKey, jsonEncode(copy));
  }

  /// 测试隔离用：清空内存缓存。
  static void resetCacheForTest() {
    _cache.clear();
    _migrated = false;
  }
}
