/// 按源分键的 SharedPreferences 存储（审计 X29）。
///
/// 旧实现把「所有源」的状态塞进**一个** JSON 字符串（`{sourceId: value}`）：
/// 任何一条写坏、被截断或格式漂移，都会让整块解析失败，所有源的状态一起丢；
/// 每次写入还要重写全表，源多时是 O(N) 的编码 + 落盘。
///
/// 这里改成 `<namespace>:<sourceKey>` 一源一键：
/// - 坏一条只影响那一条，其余源照常读；
/// - 读写只碰需要的键，不再全表重编码；
/// - 旧单 JSON 通过 [migrateLegacy] 一次性拆开并删除，迁移失败也只丢旧数据，
///   不会把分键之后的新数据一起拖下水。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SourcePrefsShard {
  const SourcePrefsShard(this.namespace);

  /// 键前缀（不含分隔冒号）。
  final String namespace;

  String keyFor(String sourceKey) => '$namespace:$sourceKey';

  /// 该 namespace 下已存在的源键。
  Future<List<String>> keys() async {
    final prefs = await SharedPreferences.getInstance();
    final prefix = '$namespace:';
    return <String>[
      for (final k in prefs.getKeys())
        if (k.startsWith(prefix)) k.substring(prefix.length),
    ];
  }

  Future<String?> readRaw(String sourceKey) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(keyFor(sourceKey));
  }

  /// 写入（[raw] 为 null/空串时删除该源的键）。
  Future<void> writeRaw(String sourceKey, String? raw) async {
    final prefs = await SharedPreferences.getInstance();
    if (raw == null || raw.isEmpty) {
      await prefs.remove(keyFor(sourceKey));
      return;
    }
    await prefs.setString(keyFor(sourceKey), raw);
  }

  Future<void> remove(String sourceKey) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(keyFor(sourceKey));
  }

  /// 一次性迁移：把旧单 JSON（`{sourceKey: value}`）拆到分键后删除旧键。
  ///
  /// 返回迁移条数；没有旧键返回 0（迁移过的库再调用是空操作）。
  /// 旧数据解析失败时只清掉旧键并留日志——坏数据本来就用不了，留着还会
  /// 让每次启动都失败一次。
  Future<int> migrateLegacy(String legacyKey) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(legacyKey);
    if (raw == null || raw.isEmpty) return 0;
    var moved = 0;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        for (final entry in decoded.entries) {
          final key = entry.key.toString();
          if (key.isEmpty) continue;
          final target = keyFor(key);
          // 迁移只补缺：分键里已有新值（上次迁移中断后已写入、或清除后
          // 重新保存过）时不得被旧单 JSON 的旧值覆盖。
          if (prefs.containsKey(target)) continue;
          await prefs.setString(target, jsonEncode(entry.value));
          moved++;
        }
      }
    } catch (e) {
      debugPrint('[源存储] $legacyKey 迁移失败，旧数据已丢弃: $e');
    }
    await prefs.remove(legacyKey);
    return moved;
  }
}
