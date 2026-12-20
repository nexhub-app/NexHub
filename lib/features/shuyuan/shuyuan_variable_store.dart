/// 书源变量存储（legado「源变量」等效物）。
///
/// legado 把源级变量存 CacheManager（`sourceVariable_<key>`），供源脚本经
/// `source.getVariable/putVariable` 读写、书源编辑 UI 维护。此处按源
/// PluginConfig.id 分键存 SharedPreferences（`<ns>:<sourceId>`，审计 X29），
/// 一个源一条记录，坏一条不影响其它源。
///
/// 注意与脚本运行期变量（AnalyzeRule._variables，`java.put/get`）不同：
/// 那是单次解析的临时变量；本存储是持久化的源配置变量。
library;

import 'dart:convert';

import 'analyze/source_variable_map.dart';
import 'source_prefs_shard.dart';

class ShuyuanVariableStore {
  ShuyuanVariableStore._();

  /// 分键命名空间。
  static const String _ns = 'shuyuan_source_vars_v2';

  /// 旧版单 JSON 键（迁移后删除）。
  static const String _legacyKey = 'shuyuan_source_vars_v1';

  static const SourcePrefsShard _shard = SourcePrefsShard(_ns);

  /// 每源内存缓存：`sourceId → 变量表`。
  static Map<String, Map<String, String>> _cache = <String, Map<String, String>>{};

  static Future<void> _ensureMigrated() async {
    if (_migrated) return;
    _migrated = true;
    await _shard.migrateLegacy(_legacyKey);
  }

  static bool _migrated = false;

  static Future<Map<String, String>> _readOne(String sourceId) async {
    final cached = _cache[sourceId];
    if (cached != null) return cached;
    await _ensureMigrated();
    final raw = await _shard.readRaw(sourceId);
    if (raw == null || raw.isEmpty) {
      return _cache[sourceId] = <String, String>{};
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
      // 单源数据坏掉只丢这一源，不影响其它源（旧实现会让全表一起失败）。
    }
    return _cache[sourceId] = out;
  }

  /// 同步读取已缓存的源变量（取图/封面解码这类同步入口不能 await 存储）。
  ///
  /// 未加载过或为空返回空表；返回归一后的快照副本，避免调用方改动缓存。
  static Map<String, String> peek(String sourceId) {
    final mine = _cache[sourceId];
    if (mine == null || mine.isEmpty) return const <String, String>{};
    return normalizeSourceVariables(Map<String, String>.from(mine));
  }

  /// 读取某源的变量表（快照副本）。
  ///
  /// 按权威口径归一：`__variable` 是 JSON 对象时，键值镜像由它重建（审计
  /// PE201）。归一放在读写边界，运行期 JS 侧同口径处理。
  static Future<Map<String, String>> load(String sourceId) async {
    final mine = await _readOne(sourceId);
    return normalizeSourceVariables(Map<String, String>.from(mine));
  }

  /// 整表保存某源变量（空表时清除该源条目）。
  static Future<void> save(String sourceId, Map<String, String> vars) async {
    final normalized = normalizeSourceVariables(vars);
    if (normalized.isEmpty) {
      _cache.remove(sourceId);
      await _shard.remove(sourceId);
      return;
    }
    _cache[sourceId] = Map<String, String>.from(normalized);
    await _shard.writeRaw(sourceId, jsonEncode(normalized));
  }

  /// 单键写入（P1 引擎 source.putVariable 通道）。
  static Future<void> put(String sourceId, String key, String value) async {
    final mine = Map<String, String>.from(await _readOne(sourceId));
    mine[key] = value;
    _cache[sourceId] = mine;
    await _shard.writeRaw(sourceId, jsonEncode(mine));
  }

  /// 单键读取（P1 引擎 source.getVariable 通道）。
  static Future<String> get(String sourceId, String key) async {
    final mine = await _readOne(sourceId);
    return mine[key] ?? '';
  }

  /// 删除某源的全部变量（删除源时调用）。
  static Future<void> forget(String sourceId) async {
    _cache.remove(sourceId);
    await _shard.remove(sourceId);
  }

  /// 测试隔离用：清空内存缓存。
  static void resetCacheForTest() {
    _cache = <String, Map<String, String>>{};
    _migrated = false;
  }
}
