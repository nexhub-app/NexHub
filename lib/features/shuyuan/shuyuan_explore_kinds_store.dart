/// 发现页选项栏持久缓存（legado `BookSourceExtensions.exploreKinds` 的
/// ACache 持久化等效）。
///
/// 动态 exploreUrl（`@js:` 里发 `java.ajax`）每次展开源都要跑脚本 + 抓取，
/// 网络抖动会让本可正常的源变成「无发现页」。legado 把解析出的 kinds JSON
/// 按源缓存（不过期，手动刷新才重抓），NexHub 对齐该行为：
/// - 键为源标识（bookSourceUrl / source.id），值与 exploreUrl 绑定，
///   源定义变化时旧缓存自动失效；
/// - 条目带引擎语义版本：解析/脚本兼容修复后升级版本号，旧条目按未命中
///   处理，避免历史坏结果（如 jsLib 解析失败时的脚本兜底项）被永久回放；
/// - 脚本失败不写缓存；`refresh: true` 由调用方清除后重抓。
///
/// 存储按源分键（`<ns>:<key>`，审计 X29）：一个源的缓存写坏只影响那一条。
library;

import 'dart:async';
import 'dart:convert';

import '../../core/models/explore_kind.dart';
import '../../core/utils/app_log.dart';
import 'source_prefs_shard.dart';

class ShuyuanExploreKindsStore {
  static const String _ns = 'shuyuan_explore_kinds_v2';

  /// 旧版单 JSON 键（迁移后删除）。
  static const String _legacyKey = 'shuyuan_explore_kinds_v1';

  /// 条目格式/引擎语义版本。JS 运行时或兼容层的修复可能改变同一
  /// exploreUrl 的求值结果，升级时递增即可让旧缓存整体失效一次。
  ///
  /// v3：`<useweb>` 整页 HTML 曾按文本解析成 1 条巨型分类项并被写盘，
  /// 之后每次打开都直接回放该坏条目（脚本不再执行、也无任何日志）。
  static const int _schemaVersion = 3;

  static const SourcePrefsShard _shard = SourcePrefsShard(_ns);

  /// 内存快照：`key → 条目 JSON`（同一会话内多个源复用；写入后同步更新）。
  static final Map<String, Object?> _cache = <String, Object?>{};

  static bool _migrated = false;
  static Future<void>? _migrating;

  /// 每个 key 一条串行队列：同一 key 的 load / save / clear 按调用顺序执行，
  /// 避免「clear（不 await）→ load 读旧缓存 → save 写回 → 迟到的 remove
  /// 删掉新值」这类竞态。
  static final Map<String, Future<void>> _pending = <String, Future<void>>{};

  /// 迁移只执行一次；并发调用等待同一次迁移完成；失败时清掉在途标记，
  /// 允许后续调用重试（旧实现先置 `_migrated=true`，失败即永久跳过）。
  static Future<void> _ensureMigrated() {
    if (_migrated) return Future<void>.value();
    return _migrating ??= _migrateOnce();
  }

  static Future<void> _migrateOnce() async {
    try {
      await _shard.migrateLegacy(_legacyKey);
      _migrated = true;
    } finally {
      _migrating = null;
    }
  }

  static Future<void> _ensureMigratedSafe() async {
    try {
      await _ensureMigrated();
    } catch (e) {
      AppLog.instance.w('[发现页缓存] 旧缓存迁移失败，本次按未迁移继续: $e');
    }
  }

  static Future<T> _serialized<T>(String key, Future<T> Function() action) {
    final previous = _pending[key] ?? Future<void>.value();
    final gate = Completer<void>();
    final gateFuture = gate.future;
    _pending[key] = gateFuture;
    Future<T> run() async {
      try {
        await previous;
        return await action();
      } finally {
        gate.complete();
        if (identical(_pending[key], gateFuture)) {
          _pending.remove(key);
        }
      }
    }
    return run();
  }

  static Future<Object?> _readOne(String key) async {
    if (_cache.containsKey(key)) return _cache[key];
    await _ensureMigratedSafe();
    final raw = await _shard.readRaw(key);
    if (raw == null || raw.isEmpty) return _cache[key] = null;
    try {
      return _cache[key] = jsonDecode(raw);
    } catch (e) {
      // 单源缓存坏掉：当作未命中重抓，不牵连同 namespace 下其它源。
      AppLog.instance.w('[发现页缓存] 单源读取失败，按未命中处理: $e');
      await _shard.remove(key);
      return _cache[key] = null;
    }
  }

  /// 读取 [key] 的缓存；exploreUrl 与写入时不一致视为失效（返回 null）。
  static Future<List<ExploreKind>?> load(
    String key, {
    required String exploreUrl,
  }) {
    return _serialized(key, () => _loadNow(key, exploreUrl: exploreUrl));
  }

  static Future<List<ExploreKind>?> _loadNow(
    String key, {
    required String exploreUrl,
  }) async {
    final entry = await _readOne(key);
    if (entry is! Map) return null;
    if (entry['v'] != _schemaVersion) return null;
    if ('${entry['url'] ?? ''}' != exploreUrl) return null;
    final list = entry['kinds'];
    if (list is! List) return null;
    try {
      final kinds = <ExploreKind>[
        for (final e in list)
          if (e is Map)
            ExploreKind.fromJson(_normalizeStyleKeys(Map<String, dynamic>.from(e))),
      ];
      // legado 视空白缓存为未命中（重新跑脚本）；历史版本可能把一次网络
      // 抖动产生的空数组固化下来，这里一并按未命中处理以实现自愈。
      if (kinds.isEmpty) return null;
      // 单条「巨型标题」缓存是坏数据：早期版本把整页 HTML 当成一条分类
      // 写盘，之后每次打开都回放它（脚本不执行、界面只显示 1 项）。
      // 按未命中处理，让本轮重新跑脚本。
      if (kinds.length == 1 && kinds.first.title.length > 200) {
        AppLog.instance.w('[发现页缓存] 单条巨型标题缓存，按未命中处理 '
            '(标题 ${kinds.first.title.length} 字)');
        await _shard.remove(key);
        return _cache[key] = null;
      }
      return kinds;
    } catch (e) {
      AppLog.instance.w('[发现页缓存] 解析失败: $e');
      return null;
    }
  }

  static Future<void> save(
    String key,
    String exploreUrl,
    List<ExploreKind> kinds,
  ) {
    if (kinds.isEmpty) {
      // 空结果不落盘（下次展开重跑脚本），并清掉可能的旧条目。
      return clear(key);
    }
    final entry = <String, dynamic>{
      'v': _schemaVersion,
      'url': exploreUrl,
      'kinds': <Map<String, dynamic>>[
        for (final k in kinds) _normalizeStyleKeys(k.toJson())
      ],
    };
    return _serialized(key, () async {
      // 先等迁移结束再写分片：否则迟到的旧键迁移会覆盖本轮新值。
      await _ensureMigratedSafe();
      _cache[key] = entry;
      try {
        await _shard.writeRaw(key, jsonEncode(entry));
      } catch (e) {
        AppLog.instance.w('[发现页缓存] 写入失败: $e');
      }
    });
  }

  /// legado `FlexChildStyle` 的字段名是 `layout_flexBasisPercent`，而宿主
  /// `ExploreKindStyle.toJson` 写的是 camelCase。缓存往返时统一改回 legado
  /// 键名，避免重新加载后布局宽度回落默认值（core 模型不在本模块改动范围）。
  static Map<String, dynamic> _normalizeStyleKeys(Map<String, dynamic> json) {
    final style = json['style'];
    if (style is! Map) return json;
    final normalized = Map<String, dynamic>.from(style);
    final camel = normalized.remove('layoutFlexBasisPercent');
    if (camel != null && !normalized.containsKey('layout_flexBasisPercent')) {
      normalized['layout_flexBasisPercent'] = camel;
    }
    return <String, dynamic>{...json, 'style': normalized};
  }

  static Future<void> clear(String key) {
    return _serialized(key, () async {
      // 先等迁移结束再删：迁移若晚于删除完成，会把旧键重新写回来。
      await _ensureMigratedSafe();
      _cache[key] = null;
      try {
        await _shard.remove(key);
      } catch (e) {
        AppLog.instance.w('[发现页缓存] 清除失败: $e');
      }
    });
  }

  static void resetCacheForTest() {
    _cache.clear();
    _migrated = false;
    _migrating = null;
    _pending.clear();
  }
}
