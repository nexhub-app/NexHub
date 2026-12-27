import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/plugin_config.dart';
import 'config_loader.dart';
import '../../features/shuyuan/shuyuan_adapter.dart';
import '../../features/shuyuan/shuyuan_source_service.dart';
import '../../features/shuyuan/analyze/js_engine.dart';
import '../../features/shuyuan/analyze/source_context.dart';
import '../../features/shuyuan/analyze/concurrent_rate_limiter.dart';
import '../../features/shuyuan/shuyuan_explore_info_store.dart';
import '../../features/shuyuan/shuyuan_explore_kinds_store.dart';

/// 源列表排序方式。
///
/// 基准 `BookSourceViewModel` 提供按键名/URL/权重/更新时间/响应时间排序；
/// 这些字段随书源导入持久化（`selectors['xiaoshuo']`），此前没有任何消费方。
/// 这里只做「自定义拖动顺序」之外的三种字段排序，方向取常用语义：
/// 权重与更新时间降序（高权重/最近更新在前）、响应时间升序（快者在前）。
enum SourceSortMode { custom, weight, lastUpdateTime, respondTime }

/// 已加载的源仓库（内存级，持久化到 SharedPreferences）。
///
/// 负责：
/// - 按类型过滤
/// - 向上层提供 activeSources / getById
/// - 作为单一真源被 MediaApiService / 各模块浏览页消费
///
/// 应用同时运行「内置源」（打包资源 assets/plugins/builtin）与「用户导入的源」。
/// 内置源在启动时由 [loadBuiltins] 从资源包加载，用户导入/编辑/屏蔽状态持久化，
/// 二者按 id 合并（用户导入的版本优先，可覆盖同名内置源）。
///
/// 继承 [ChangeNotifier]：启用/禁用/隐藏等状态变更后通知 UI 刷新。
/// 批量导入解析结果：`configs` 可入库，`issues` 是结构/必填项问题。
///
/// 基准是一次性 `GSON.fromJsonArray` + 必填校验：任一结构错误或 URL 为空即
/// 整批失败。静默丢弃坏项会让用户以为全量导入成功，实际少了源。
class SourceParseResult {
  const SourceParseResult(this.configs, this.issues);

  final List<PluginConfig> configs;
  final List<String> issues;

  bool get hasIssues => issues.isNotEmpty;

  /// 最多取前 [limit] 条问题，避免上千源时报错文案过长。
  String describeIssues({int limit = 3}) {
    final head = issues.take(limit).join('；');
    return issues.length > limit ? '$head 等 ${issues.length} 处' : head;
  }
}

/// 导入动作预判（预览页展示「新增 / 更新 / 跳过」）。
enum SourceImportAction { added, updated, skipped }

class SourceRepository extends ChangeNotifier {
  final List<PluginConfig> _imported;

  /// 内置源（启动时由 [loadBuiltins] 从资源包加载）。
  final List<PluginConfig> _configs = <PluginConfig>[];

  /// 被用户屏蔽（删除/隐藏）的内置源 id 集合（持久化）。
  final Set<String> _suppressedBuiltins = <String>{};

  /// 内置源资源文件名清单（assets/plugins/builtin/<name>.json）。
  /// 缺失的文件在 [loadBuiltins] 中静默跳过，补回文件后下次启动自动加载。
  static const List<String> _builtinAssetNames = <String>[
    'manga_baozimh',
    'manga_goda',
    'pms_dalvdm',
    'pms_girigirilove',
    'pms_m233',
    'novel_yamibo',
    'novel_biquge',
    'novel_linovelib',
    'novel_huanmengacg',
    // 注：曾预留演示用多线路源 demo_multi_line（3 条 HLS 测试流），
    // 但 assets 从未入库，只会触发"跳过（缺失或解析失败）"日志，故移除引用。
  ];

  static const String _builtinOverrideKey = 'source_builtin_overrides_v1';

  /// 可选初始源列表（测试注入用）。
  SourceRepository([List<PluginConfig> initial = const <PluginConfig>[]])
      : _imported = List<PluginConfig>.from(initial) {
    // 无痕判定反查钩子：ConfigLoader 按 sourceId 回退读取源配置自带的
    // stealthMode（HistoryManager 等无 PluginConfig 的场景与之口径一致）。
    ConfigLoader.instance.configResolver = getById;
  }

  /// 测试注入内置源（避免测试依赖资源包与书源解析器）。
  @visibleForTesting
  void seedBuiltinsForTest(List<PluginConfig> builtins) {
    _configs
      ..clear()
      ..addAll(builtins);
    _rowStateIndex = null;
  }

  /// 结构版本：只有会改变「列表里有哪些源、什么顺序」的变更才递增
  /// （增删 / 替换 / 排序 / 隐藏 / 年龄拦截 / 重载）；启用、发现开关这类
  /// 纯行内状态变更不递增。
  ///
  /// 源管理页只 `select` 它而不是整库 `watch`：切一个源的开关时整页不重建，
  /// 只有对应那一行按 [rowStateOf] 自行刷新。上千源的库里一次整页重建要
  /// 重排全部行，是切开关卡顿的根因。
  int get structureVersion => _structureVersion;
  int _structureVersion = 0;

  /// 统一通知出口（本类内所有 [notifyListeners] 都走这里）：结构变更递增
  /// [structureVersion]；[structural] 为 false 表示只有行内状态变化，
  /// 可见集合与顺序都没变。任何变更后行状态索引失效，下次 [rowStateOf] 重建。
  void _notify({bool structural = true}) {
    if (structural) _structureVersion++;
    _rowStateIndex = null;
    notifyListeners();
  }

  /// 单个源的行内状态生效值（启用 / 隐藏 / 发现开关），口径与 [all] 对该源
  /// 的解析一致：导入源（未被内置新版顶替）取自身字段；内置源取自身字段
  /// 叠加状态覆盖。该源不在 [all] 中时返回 null。
  ///
  /// 返回记录按值相等：源管理页的行拿它做 `select`，只有本源状态变化才重建。
  /// O(1)：索引在 [notifyListeners] 后按需重建一次，不随行数重算 [all]。
  ({bool enabled, bool isHidden, bool enabledExplore})? rowStateOf(String id) {
    final _RowStateIndex idx = _rowStateIndex ??= _indexRowState();
    final PluginConfig? imported = idx.imported[id];
    final PluginConfig? builtin = idx.builtin[id];
    final PluginConfig? base =
        imported != null && !idx.staleImports.contains(id) ? imported : builtin;
    if (base == null) return null;
    if (identical(base, imported)) {
      return (
        enabled: base.isEnabled,
        isHidden: base.isHidden,
        enabledExplore: base.enabledExplore,
      );
    }
    final Map<String, dynamic>? override = _stateOverrides[id];
    return (
      enabled: override?['enabled'] as bool? ?? base.isEnabled,
      isHidden: override?['isHidden'] as bool? ?? base.isHidden,
      enabledExplore:
          override?['enabledExplore'] as bool? ?? base.enabledExplore,
    );
  }

  _RowStateIndex? _rowStateIndex;

  /// 按 [all] 的合并规则建一份按 id 的索引（导入表后写覆盖 = 同 id 后者胜）。
  _RowStateIndex _indexRowState() {
    final Map<String, PluginConfig> imported = <String, PluginConfig>{
      for (final PluginConfig c in _imported) c.id: c,
    };
    // 内置同 id 多条时取最高版本判「导入副本是否过期」。
    final Map<String, int> maxBuiltinVersion = <String, int>{};
    for (final PluginConfig c in _configs) {
      final int? prev = maxBuiltinVersion[c.id];
      maxBuiltinVersion[c.id] =
          prev == null || c.version > prev ? c.version : prev;
    }
    final Set<String> staleImports = <String>{
      for (final PluginConfig c in _imported)
        if ((maxBuiltinVersion[c.id] ?? -1) > c.version) c.id,
    };
    final Map<String, PluginConfig> builtin = <String, PluginConfig>{};
    for (final PluginConfig c in _configs) {
      if (_suppressedBuiltins.contains(c.id) && !staleImports.contains(c.id)) {
        continue;
      }
      builtin[c.id] = c;
    }
    return _RowStateIndex(
      imported: imported,
      builtin: builtin,
      staleImports: staleImports,
    );
  }

  /// 全部源 = 未屏蔽的内置源（套用状态覆盖）+ 用户导入源（同名优先）。
  ///
  /// **内置源自动升级**：同名内置源 version 高于用户导入/编辑的副本时，
  /// 以内置新版为准（导入副本视为过期，不参与展示）。这样 App 内置源发新版
  /// （改 JSON + 提 version）后，用户无需手动删源重导即可生效；用户手动
  /// 导入的更新版本（version ≥ 内置）仍优先，尊重用户自定义。
  List<PluginConfig> get all {
    // 预计算过期的导入副本：内置 version > 导入 version 的 id 集合。
    final staleImports = <String>{};
    for (final c in _imported) {
      for (final b in _configs) {
        if (b.id == c.id && b.version > c.version) {
          staleImports.add(c.id);
          break;
        }
      }
    }
    final map = <String, PluginConfig>{};
    for (final c in _configs) {
      // 被屏蔽的内置（用户曾编辑/导入过）：内置新版时解除屏蔽恢复展示。
      if (_suppressedBuiltins.contains(c.id) && !staleImports.contains(c.id)) {
        continue;
      }
      var cfg = c;
      final ov = _stateOverrides[c.id];
      if (ov != null) {
        cfg = cfg.copyWith(
          enabled: ov['enabled'] as bool?,
          isHidden: ov['isHidden'] as bool?,
          enabledExplore: ov['enabledExplore'] as bool?,
        );
      }
      map[c.id] = cfg;
    }
    // 用户导入/编辑过的版本覆盖同名内置源（内置新版胜出的过期副本除外）。
    for (final c in _imported) {
      if (staleImports.contains(c.id)) continue;
      map[c.id] = c;
    }
    return List<PluginConfig>.unmodifiable(_applyOrder(map.values.toList()));
  }

  /// 应用排序：字段排序（权重/更新时间/响应时间）在自定义顺序之上重排，
  /// 同值时保持自定义顺序，避免每次刷新顺序抖动。
  List<PluginConfig> _applyOrder(List<PluginConfig> list) {
    final ordered = _applyCustomOrder(list);
    if (_sortMode == SourceSortMode.custom) return ordered;
    final rank = <String, int>{
      for (var i = 0; i < ordered.length; i++) ordered[i].id: i,
    };
    final key = switch (_sortMode) {
      SourceSortMode.weight => 'weight',
      SourceSortMode.lastUpdateTime => 'lastUpdateTime',
      SourceSortMode.respondTime => 'respondTime',
      SourceSortMode.custom => 'customOrder',
    };
    final ascending = _sortMode == SourceSortMode.respondTime;
    final sorted = List<PluginConfig>.from(ordered);
    sorted.sort((a, b) {
      final av = _sortField(a, key);
      final bv = _sortField(b, key);
      final cmp = ascending ? av.compareTo(bv) : bv.compareTo(av);
      if (cmp != 0) return cmp;
      return (rank[a.id] ?? 0).compareTo(rank[b.id] ?? 0);
    });
    return sorted;
  }

  /// 读排序字段：legado 源字段随导入保存在 `selectors['xiaoshuo']`；
  /// 非书源/缺失一律按 0 处理（与 legado 缺省值一致）。
  static int _sortField(PluginConfig config, String key) {
    final selectors = config.selectors?['xiaoshuo'];
    if (selectors is! Map) return 0;
    final value = selectors[key];
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }

  /// 应用「自定义排序」：按 [_customOrder] 顺序，未记录的源按原始顺序追加在末尾。
  List<PluginConfig> _applyCustomOrder(List<PluginConfig> list) {
    if (_customOrder.isEmpty) return list;
    final byId = <String, PluginConfig>{for (final c in list) c.id: c};
    final ordered = <PluginConfig>[];
    final placed = <String>{};
    for (final id in _customOrder) {
      final c = byId[id];
      if (c != null) {
        ordered.add(c);
        placed.add(id);
      }
    }
    for (final c in list) {
      if (!placed.contains(c.id)) ordered.add(c);
    }
    return ordered;
  }

  SourceSortMode get sortMode => _sortMode;

  /// 切换源列表排序方式（与自定义顺序一起持久化）。
  Future<void> setSortMode(SourceSortMode mode) async {
    if (_sortMode == mode) return;
    _sortMode = mode;
    await _persistOrder();
    _notify();
  }

  /// 应用一次拖动排序结果（传入可见源的新 id 顺序）。
  Future<void> setSourceOrder(List<String> ids) async {    _customOrder
      ..clear()
      ..addAll(ids);
    await _persistOrder();
    _notify();
  }

  /// 可见子集拖动后的顺序合并（legado：只重排可见项在**全表**里的槽位）。
  ///
  /// 直接 `setSourceOrder(可见 id)` 会丢掉未显示源的位置：分类 Tab / 模块
  /// 过滤 / 隐藏源过滤下拖一次，未显示源就被整体推到末尾。这里把新顺序写回
  /// 它们原本占用的槽位，其余 id 原地不动。
  Future<void> setVisibleSourceOrder(List<String> visibleIds) async {
    if (visibleIds.isEmpty) return;
    final current = all.map((c) => c.id).toList();
    if (current.isEmpty) {
      await setSourceOrder(visibleIds);
      return;
    }
    final visible = visibleIds.toSet();
    final queue = <String>[];
    for (final id in visibleIds) {
      if (!queue.contains(id)) queue.add(id);
    }
    var qi = 0;
    final merged = <String>[];
    for (final id in current) {
      if (visible.contains(id)) {
        if (qi < queue.length) merged.add(queue[qi++]);
      } else {
        merged.add(id);
      }
    }
    for (; qi < queue.length; qi++) {
      if (!merged.contains(queue[qi])) merged.add(queue[qi]);
    }
    await setSourceOrder(merged);
  }

  /// 源声明的 `customOrder`（shuyuan 源写在 `selectors['xiaoshuo']` 里）。
  ///
  /// legado 的 customOrder 是实体列并直接参与默认排序；NexHub 的顺序是
  /// 独立 id 列表，导入后从不消费该字段 → 源声明的相对次序整个丢失。
  ///
  /// 零/负数策略（明确）：**只有正整数算声明**。legado 里该列缺省为 0，等于
  /// 「从未排过序」；把 0 也当成声明会让所有默认源挤到最前，反而打乱内置顺序。
  static int? declaredCustomOrder(PluginConfig c) {
    final x = c.selectors?['xiaoshuo'];
    if (x is! Map) return null;
    final v = x['customOrder'];
    final n = v is num ? v.toInt() : int.tryParse('${v ?? ''}'.trim());
    return (n == null || n <= 0) ? null : n;
  }

  /// 把 [added] 中「顺序表里还没有、且声明了 customOrder」的源按升序追加进去。
  ///
  /// 只补未记录的 id：用户手动拖过的源永远保持原位，导入不打断已有排序。
  /// 返回是否有变化，由调用方决定何时持久化——批量导入只在批次结束写一次盘，
  /// 否则每源一次 prefs 写入会退化成 O(N²)。
  bool _mergeDeclaredOrder(Iterable<PluginConfig> added) {
    final known = _customOrder.toSet();
    final pending = <(int, String)>[];
    for (final c in added) {
      if (known.contains(c.id)) continue;
      final order = declaredCustomOrder(c);
      if (order == null) continue;
      pending.add((order, c.id));
    }
    if (pending.isEmpty) return false;
    pending.sort((a, b) => a.$1.compareTo(b.$1));
    _customOrder.addAll(pending.map((e) => e.$2));
    return true;
  }

  /// 启动播种：把全表里未记录且声明了 `customOrder` 的源补进顺序表。
  bool _seedOrderFromCustomOrder() => _mergeDeclaredOrder(all);

  Future<void> _persistOrder() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _orderKey,
      jsonEncode(<String, dynamic>{
        'order': _customOrder,
        'sortMode': _sortMode.name,
      }),
    );
  }

  List<PluginConfig> get importedSources =>
      List<PluginConfig>.unmodifiable(_imported);

  /// 年龄限制开关（true = 隐藏 [SourceAgeRating.mature] 源）。**默认开启**。
  ///
  /// 由 splash 从 `GeneralSettings.ageRestrictionEnabled` 注入、设置页切换时
  /// 调用 [setAgeRestrictionEnabled] 同步。此处不直接依赖设置单例，避免测试
  /// 环境触发 SharedPreferences 插件。
  bool _ageRestrictionEnabled = true;

  bool get ageRestrictionEnabled => _ageRestrictionEnabled;

  /// 更新年龄限制开关并广播（值未变化时空操作）。
  void setAgeRestrictionEnabled(bool value) {
    if (_ageRestrictionEnabled == value) return;
    _ageRestrictionEnabled = value;
    _notify();
  }

  /// 该源当前是否因年龄限制被拦截。
  bool isAgeBlocked(PluginConfig config) =>
      _ageRestrictionEnabled && config.ageRating.isRestricted;

  /// 该源名下的内容当前是否应从展示层隐藏：源被隐藏（[PluginConfig.isHidden]）
  /// 或被年龄限制拦截（[isAgeBlocked]）。
  ///
  /// 书架历史、桌面卡片等「按源过滤历史 / 收藏」的展示层共用这一处判定，
  /// 保证各入口同一口径——桌面卡片钉在系统桌面上，年龄限制开启时成人源的
  /// 作品不能经它露出。[sourceId] 为空（本地 / 导入内容）或源已卸载、无法
  /// 判定分级时按不隐藏处理。逐条判定很多条目时用 [contentHiddenPredicate]。
  bool isSourceContentHidden(String? sourceId) =>
      contentHiddenPredicate()(sourceId);

  /// 取一个语义同 [isSourceContentHidden] 的判定函数，供逐条判定批量使用。
  ///
  /// [isSourceContentHidden] 每次调用都会把 [all] 重算一遍（覆盖 / 去重 /
  /// 排序，源多时毫秒级）；要对成百上千条历史 / 收藏逐条判定时（桌面卡片
  /// 每次刷新），用这里返回的函数——它把 [all] 只取一次做成查询表，之后
  /// 每条都是 O(1)。
  bool Function(String? sourceId) contentHiddenPredicate() {
    final Map<String, PluginConfig> byId = <String, PluginConfig>{
      for (final PluginConfig c in all) c.id: c,
    };
    return (String? sourceId) {
      if (sourceId == null || sourceId.isEmpty) return false;
      final PluginConfig? cfg = byId[sourceId];
      return cfg != null && (cfg.isHidden || isAgeBlocked(cfg));
    };
  }

  /// 因年龄限制被隐藏的源（用于在源管理页提示数量）。
  List<PluginConfig> get ageBlockedSources =>
      all.where(isAgeBlocked).toList(growable: false);

  /// 活跃源（已启用 + 未弃用 + 未隐藏 + 未被年龄限制拦截）。
  List<PluginConfig> get activeSources => all
      .where((c) =>
          c.isEnabled && !c.isDeprecated && !c.isHidden && !isAgeBlocked(c))
      .toList();

  /// 按模块取活跃源。查询影视桶（animeSource）时一并返回视频/音频源
  /// （legado bookSourceType=4/1）——三者共用媒体播放管线与「媒体」栏。
  List<PluginConfig> byType(SourceType type) => activeSources
      .where((c) => c.type.mediaBucket == type.mediaBucket)
      .toList();

  PluginConfig? getById(String id) {
    for (final c in all) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// 批量解析混合源文本，返回可导入的 [PluginConfig] 列表（仅含校验通过者）。
  ///
  /// 大文本（多 MB、上千源）建议用 [parseMixedSourcesAsync]：解析放后台
  /// isolate，主线程只等待结果，避免解析期间 UI 冻结。
  ///
  /// 支持输入形态：
  /// - 单个 PluginConfig（Map）
  /// - JSON 数组（PluginConfig 与通用书源格式可混排）
  /// - 单个通用书源格式对象（缺 `type` 字段）
  /// - 包装对象 `{"bookSources":[...]}` / `{"data":[...]}` 等
  /// - NDJSON（每行一个对象）
  /// - XML（书源 `<source>` / `<bookSource>`）
  ///
  /// 无法识别 / 转换 / 校验失败的源被**静默跳过，不整体抛异常**，
  /// 因此"一次导入小说 + 媒体 + 漫画"时个别坏源不会拖垮整批。
  /// 解析结果：成功的源 + 结构/必填项问题（legado 导入是「整批可见失败」，
  /// 不静默丢弃坏项——静默丢弃会让用户以为导入成功但少了一半源）。
  static SourceParseResult parseMixedSourcesDetailed(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return const SourceParseResult(<PluginConfig>[], <String>[]);
    final service = ShuyuanSourceService();
    try {
      return _parseMixedWithServiceDetail(text, service);
    } finally {
      service.close();
    }
  }

  /// [parseMixedSourcesDetailed] 的后台 isolate 版（大文件不冻结 UI）。
  ///
  /// §193 R72-02：顶层 `{"sourceUrls":[...]}` 订阅包装需要先逐个 URL 抓取再
  /// 递归解析，网络 IO 不能进 compute 纯函数，也不能在同步入口完成——这里
  /// 在主 isolate 异步展开后再映射为 [PluginConfig]，与 Legado
  /// `parseImportSources` 的包装分支对齐。普通文本仍走 compute。
  static Future<SourceParseResult> parseMixedSourcesDetailedAsync(
    String raw,
  ) async {
    final text = raw.trim();
    if (text.isEmpty) {
      return const SourceParseResult(<PluginConfig>[], <String>[]);
    }
    if (ShuyuanSourceService.extractSourceUrls(text) != null) {
      return _parseSourceUrlsWrapperAsync(text);
    }
    return compute(_parseMixedDetailedIsolate, raw);
  }

  /// 展开 `sourceUrls` 订阅包装并映射为 [PluginConfig]（整批可见失败口径同
  /// [_parseMixedWithServiceDetail]：任一必填项问题即取消整批）。
  static Future<SourceParseResult> _parseSourceUrlsWrapperAsync(
    String text,
  ) async {
    final urls = ShuyuanSourceService.extractSourceUrls(text) ?? const <String>[];
    final service = ShuyuanSourceService();
    try {
      final sources = await service.parseSourcesResolvingUrlLists(text);
      final out = <PluginConfig>[];
      final issues = <String>[];
      for (var i = 0; i < sources.length; i++) {
        final src = sources[i];
        try {
          final c = ShuyuanAdapter.toPluginConfig(src);
          final required = _requiredIssues(c, '第 ${i + 1} 项');
          if (required.isNotEmpty) {
            issues.addAll(required);
            continue;
          }
          out.add(c);
        } on Object catch (e) {
          issues.add('${src.bookSourceName}：转换失败（$e）');
        }
      }
      if (urls.isNotEmpty && sources.isEmpty && issues.isEmpty) {
        issues.add('sourceUrls 订阅解析为空');
      }
      return SourceParseResult(
        issues.isEmpty ? out : <PluginConfig>[],
        issues,
      );
    } finally {
      service.close();
    }
  }

  static SourceParseResult _parseMixedDetailedIsolate(String raw) =>
      parseMixedSourcesDetailed(raw);

  static List<PluginConfig> parseMixedSources(String raw) =>
      parseMixedSourcesDetailed(raw).configs;

  /// [parseMixedSources] 的后台 isolate 版：大文件/网络书源列表（可达数 MB、
  /// 上千源）的 jsonDecode + 逐源转换在主线程是秒级冻结，挪到后台执行。
  static Future<List<PluginConfig>> parseMixedSourcesAsync(String raw) async =>
      (await parseMixedSourcesDetailedAsync(raw)).configs;

  static SourceParseResult _parseMixedWithServiceDetail(
    String text,
    ShuyuanSourceService service,
  ) {
    // 单对象（单个 PluginConfig 或单个书源）优先尝试
    final single = _tryParseOneWithService(text, service);
    if (single != null) {
      final issues = _requiredIssues(single, '源');
      return SourceParseResult(
        issues.isEmpty ? <PluginConfig>[single] : <PluginConfig>[],
        issues,
      );
    }

    final out = <PluginConfig>[];
    final issues = <String>[];

    void accept(dynamic e, String where) {
      if (e is! Map<String, dynamic>) {
        issues.add('$where：不是对象');
        return;
      }
      final c = _tryParseMapWithService(e, service);
      if (c == null) {
        final name = e['name'] ?? e['bookSourceName'];
        issues.add('$where：无法解析${name == null ? '' : '（$name）'}');
        return;
      }
      final required = _requiredIssues(c, where);
      if (required.isNotEmpty) {
        issues.addAll(required);
        return;
      }
      out.add(c);
    }

    // JSON 数组（小说 + 媒体 + 漫画可混排）
    if (text.startsWith('[')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is List) {
          for (var i = 0; i < decoded.length; i++) {
            accept(decoded[i], '第 ${i + 1} 项');
          }
        } else {
          issues.add('顶层不是数组');
        }
      } on Object catch (e) {
        issues.add('JSON 解析失败：$e');
      }
    }

    // 包装对象：{"bookSources":[...]} / {"data":[...]} 等
    if (out.isEmpty && issues.isEmpty && text.startsWith('{')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map<String, dynamic>) {
          for (final key in const [
            'bookSources',
            'bookSource',
            'data',
            'sources',
            'items',
            'list',
          ]) {
            final arr = decoded[key];
            if (arr is List) {
              for (var i = 0; i < arr.length; i++) {
                accept(arr[i], '$key 第 ${i + 1} 项');
              }
            }
          }
        } else {
          issues.add('顶层不是对象');
        }
      } on Object {
        // 整串不是合法 JSON：可能是多行 NDJSON（`{...}\n{...}`），不在这里
        // 直接记成解析失败，留给下方逐行分支处理（§193 R72-04）；若逐行也
        // 解不出，逐行分支会对每行补「行「…」无法解析」的可视问题。
      }
    }

    // XML 书源（legado 批量导入格式）
    if (out.isEmpty && issues.isEmpty && text.startsWith('<')) {
      final list = service.parseSources(text);
      if (list.isEmpty) {
        issues.add('XML 书源解析为空');
      }
      for (final src in list) {
        try {
          final c = ShuyuanAdapter.toPluginConfig(src);
          final required = _requiredIssues(c, c.name);
          if (required.isNotEmpty) {
            issues.addAll(required);
            continue;
          }
          out.add(c);
        } on Object catch (e) {
          issues.add('${src.bookSourceName}：转换失败（$e）');
        }
      }
    }

    // NDJSON / 多对象拼接：按行尝试
    if (out.isEmpty && issues.isEmpty) {
      for (final line in const LineSplitter().convert(text)) {
        final t = line.trim();
        if (t.isEmpty || !t.startsWith('{')) continue;
        final c = _tryParseOneWithService(t, service);
        if (c == null) {
          issues.add('行「${t.length > 40 ? '${t.substring(0, 40)}…' : t}」无法解析');
          continue;
        }
        final required = _requiredIssues(c, c.name);
        if (required.isNotEmpty) {
          issues.addAll(required);
          continue;
        }
        out.add(c);
      }
    }

    // 整批语义（legado）：只要有一处结构/必填项问题就不要部分成功。
    return SourceParseResult(
      issues.isEmpty ? out : <PluginConfig>[],
      issues,
    );
  }

  /// 必填项检查（legado：URL 为空的源整批失败，而不是静默丢弃）。
  static List<String> _requiredIssues(PluginConfig c, String where) {
    final issues = <String>[];
    if (c.site.baseUrl.trim().isEmpty) {
      issues.add('$where：缺少 baseUrl');
    }
    if (c.name.trim().isEmpty) {
      issues.add('$where：缺少 name');
    }
    return issues;
  }

  /// 解析单个源文本（单 PluginConfig 或单书源）。失败返回 null。
  static PluginConfig? _tryParseOneWithService(
    String text,
    ShuyuanSourceService service,
  ) {
    final t = text.trim();
    if (t.isEmpty) return null;
    if (t.startsWith('<')) {
      // §193 R72-03：单源优先分支只认「恰好一条」的 XML；多源 XML 返回
      // null 交回批量 XML 分支逐条入库（旧实现取 list.first，静默丢 N-1 条，
      // 且让批量分支成为死代码）。
      final list = service.parseSources(t);
      if (list.length != 1) return null;
      try {
        return ShuyuanAdapter.toPluginConfig(list.first);
      } on Object {
        return null;
      }
    }
    try {
      final json = jsonDecode(t) as Map<String, dynamic>;
      return _tryParseMapWithService(json, service);
    } on Object {
      return null;
    }
  }

  /// 解析单个对象：通用书源格式（缺 type）→ 转 PluginConfig；
  /// 否则按 PluginConfig 解析，校验失败返回 null。
  static PluginConfig? _tryParseMapWithService(
    Map<String, dynamic> json,
    ShuyuanSourceService service,
  ) {
    if (json['bookSourceName'] != null && !json.containsKey('type')) {
      try {
        final shuyuan = ShuyuanSource.fromJson(json);
        return ShuyuanAdapter.toPluginConfig(shuyuan);
      } on Object {
        return null;
      }
    }
    try {
      final config = PluginConfig.fromJson(json);
      return config.validate().isEmpty ? config : null;
    } on Object {
      return null;
    }
  }

  /// 测试注入用。
  factory SourceRepository.fromJsonList(List<Map<String, dynamic>> list) {
    return SourceRepository(list.map(PluginConfig.fromJson).toList());
  }

  static const String _importedKey = 'imported_sources_v1';
  static const String _stateOverridesKey = 'source_state_overrides_v1';
  static const String _orderKey = 'source_order_v1';

  /// 源状态覆盖（启用/隐藏），持久化到 SharedPreferences。
  /// key = sourceId, value = {enabled: bool, isHidden: bool}
  final Map<String, Map<String, dynamic>> _stateOverrides = {};

  /// 用户自定义的源排序（完整 id 顺序）。
  /// 仅记录出现在该列表里的 id；未记录的源按原始顺序追加在末尾。
  final List<String> _customOrder = <String>[];

  /// 当前排序方式（默认自定义拖动顺序）。
  SourceSortMode _sortMode = SourceSortMode.custom;

  /// 添加用户导入的源。
  ///
  /// **版本覆盖规则**（与「源即插件」迭代工作流一致）：
  /// - 同名（id 相同）导入源按 `version` 决策：
  /// - 新版本 **≥** 已安装版本 → 替换（高版本升级 / 同版本重新导入以应用编辑）；
  /// - 新版本 **<** 已安装版本 → 跳过，**不覆盖**（防止误装旧版把新源冲掉）。
  /// 源作者发新版只需把 JSON 里的 `version` 调大，用户重新导入即自动升级。
  void addSource(PluginConfig config) {
    config = config.copyWith(id: _legadoUrlIndex().resolveId(config));
    // 重新导入一个「曾被屏蔽的内置源」时，取消屏蔽使其重新出现。
    if (_configs.any((c) => c.id == config.id) &&
        _suppressedBuiltins.contains(config.id)) {
      _unsuppressBuiltin(config.id);
    }
    final idx = _imported.indexWhere((c) => c.id == config.id);
    if (idx >= 0) {
      final existing = _imported[idx];
      if (config.version < existing.version) {
        debugPrint('[SourceRepository] skip import ${config.id}: '
            'v${config.version} < installed v${existing.version}');
        return; // 低版本不覆盖高版本
      }
      _imported[idx] = config; // 高版本或同版本 → 替换
      // 保留用户此前对该源设置的状态覆盖（启用/隐藏）。
      final override = _stateOverrides[config.id];
      if (override != null) {
        _applyOverride(
          config.id,
          enabled: override['enabled'] as bool?,
          isHidden: override['isHidden'] as bool?,
        );
      }
    } else {
      _imported.add(config);
    }
    // 导入即合并声明顺序（不等下次启动播种），用户手动排过的源不受影响。
    final orderChanged = _mergeDeclaredOrder(<PluginConfig>[config]);
    _persistImported();
    if (orderChanged) unawaited(_persistOrder());
    _notify();
  }

  /// 批量导入用户源（书源/通用源的批量导入入口）。
  ///
  /// 与逐个调用 [addSource] 等价，但整批只做**一次**持久化与**一次**
  /// [notifyListeners]：逐个导入时每次都会把全量导入列表重新 jsonEncode
  /// 写盘（O(N²)，上千源时主线程冻结数十秒甚至被系统判定无响应杀死），
  /// 且每源一次通知引发整页重建风暴。批量导入把这些合并为一拍。
  ///
  /// 返回实际入库数量（新增 + 替换；低版本被跳过的不计）。
  int addSources(List<PluginConfig> configs) {
    final index = _legadoUrlIndex();
    var saved = 0;
    // 本批实际入库的源：批次结束统一合并声明顺序，避免每源一次排序 + 写盘。
    final savedConfigs = <PluginConfig>[];
    for (final raw in configs) {
      final config = raw.copyWith(id: index.resolveId(raw));
      // 重新导入一个「曾被屏蔽的内置源」时，取消屏蔽使其重新出现。
      if (_configs.any((c) => c.id == config.id) &&
          _suppressedBuiltins.contains(config.id)) {
        _unsuppressBuiltin(config.id);
      }
      final idx = _imported.indexWhere((c) => c.id == config.id);
      if (idx >= 0) {
        final existing = _imported[idx];
        if (config.version < existing.version) {
          debugPrint('[SourceRepository] skip import ${config.id}: '
              'v${config.version} < installed v${existing.version}');
          continue; // 低版本不覆盖高版本
        }
        _imported[idx] = config; // 高版本或同版本 → 替换
        index.record(config, wasPresent: true);
        final override = _stateOverrides[config.id];
        if (override != null) {
          _applyOverride(
            config.id,
            enabled: override['enabled'] as bool?,
            isHidden: override['isHidden'] as bool?,
            enabledExplore: override['enabledExplore'] as bool?,
          );
        }
      } else {
        _imported.add(config);
        index.record(config, wasPresent: false);
      }
      savedConfigs.add(config);
      saved++;
    }
    if (saved > 0) {
      final orderChanged = _mergeDeclaredOrder(savedConfigs);
      _persistImported();
      if (orderChanged) unawaited(_persistOrder());
      _notify();
    }
    return saved;
  }

  /// 书源 URL 身份索引：`bookSourceUrl` 精确字符串即主键（对齐 legado
  /// BookSource @PrimaryKey + BookSourceDao REPLACE）。
  ///
  /// 旧 id 由 URL 归一化生成（去 scheme、非字母数字折叠、截断 60 字符），
  /// 仅尾斜杠/`#` 片段/非 ASCII 字符不同的源会撞成同一 id，被导入
  /// 按 id 覆盖而在在线列表中消失。解析身份时校正：
  /// - 同 URL 已入库 → 复用其 id（历史/进度中的 sourceId 引用不变）；
  /// - id 被另一个书源占用 → 确定性追加 URL 哈希后缀，重复导入收敛到同 id。
  ///
  /// 单次导入 O(N) 与线性扫描同级；批量导入复用同一索引把整体降到 O(N)。
  /// 构建顺序与既有扫描语义一致（先导入列表后内置列表，首个命中者持有身份）。
  _LegadoUrlIndex _legadoUrlIndex() =>
      _LegadoUrlIndex(_imported, _configs);

  /// 书源原始 `bookSourceUrl`（legado 身份键）；非书源返回 null。
  static String? _shuyuanUrlOf(PluginConfig config) {
    final xiaoshuo = config.selectors?['xiaoshuo'];
    if (xiaoshuo is! Map) return null;
    final url = xiaoshuo['bookSourceUrl'];
    return url is String && url.isNotEmpty ? url : null;
  }

  static String _shortUrlHash(String url) =>
      crypto.md5.convert(utf8.encode(url)).toString().substring(0, 8);

  static String _fullUrlHash(String url) =>
      crypto.md5.convert(utf8.encode(url)).toString();

  /// 用一份完整的新配置替换同名源（源编辑页保存入口）。
  ///
  /// 找不到同名 id 时直接追加（等同导入一个新源）。返回是否命中并替换了已有源。
  ///
  /// 生命周期对齐基准 `BookSourceEditViewModel.saveSource`：保存旧快照 →
  /// 刷新 `lastUpdateTime` → 按变化定向失效派生缓存（JS 运行时 / 发现选项状态 /
  /// 限流窗口）。旧实现只换配置，改了 jsLib 或地址后仍命中原缓存。
  Future<bool> replaceSource(PluginConfig newConfig) async {
    final idx = _imported.indexWhere((c) => c.id == newConfig.id);
    PluginConfig? previous = idx >= 0 ? _imported[idx] : null;
    if (previous == null) {
      for (final c in _configs) {
        if (c.id == newConfig.id) {
          previous = c;
          break;
        }
      }
    }
    final stamped = _stampLastUpdate(newConfig);
    if (idx < 0) {
      _imported.add(stamped);
    } else {
      _imported[idx] = stamped;
    }
    // 编辑的是内置源 → 屏蔽原内置，使其被编辑后的版本取代（用户导入优先）。
    if (_configs.any((c) => c.id == stamped.id)) {
      _suppressBuiltin(stamped.id);
    }
    await _invalidateDerived(previous, stamped);
    _persistImported();
    _notify();
    return true;
  }

  /// 刷新书源 `lastUpdateTime`（legado 保存时写入 now）。
  static PluginConfig _stampLastUpdate(PluginConfig config) {
    final xiaoshuo = config.selectors?['xiaoshuo'];
    if (xiaoshuo is! Map) return config;
    final selectors = Map<String, dynamic>.from(config.selectors!);
    selectors['xiaoshuo'] = <String, dynamic>{
      ...Map<String, dynamic>.from(xiaoshuo),
      'lastUpdateTime': DateTime.now().millisecondsSinceEpoch,
    };
    return config.copyWith(selectors: selectors);
  }

  /// 按「旧快照 → 新配置」的差异失效派生缓存。
  static Future<void> _invalidateDerived(
    PluginConfig? previous,
    PluginConfig next,
  ) async {
    // JS 运行时按源 id 常驻：jsLib 变了必须重建，否则新库不生效。
    final oldX = previous?.selectors?['xiaoshuo'];
    final newX = next.selectors?['xiaoshuo'];
    final oldMap = oldX is Map ? oldX : const <String, dynamic>{};
    final newMap = newX is Map ? newX : const <String, dynamic>{};
    String str(Map<dynamic, dynamic> m, String k) =>
        '${m[k] ?? ''}'.trim();
    if (previous == null || str(oldMap, 'jsLib') != str(newMap, 'jsLib')) {
      JsEngine.resetReplayCachesFor(next.id);
    }
    final oldUrl =
        previous == null ? '' : str(oldMap, 'bookSourceUrl');
    final newUrl = str(newMap, 'bookSourceUrl');
    // 换地址：旧地址上的发现选项勾选与限流窗口都不再适用。
    if (oldUrl.isNotEmpty && oldUrl != newUrl) {
      await ShuyuanExploreInfoStore.forget(oldUrl);
      await ShuyuanExploreKindsStore.clear(oldUrl);
      ConcurrentRateLimiter.forget(oldUrl);
    }
    if (previous != null &&
        str(oldMap, 'exploreUrl') != str(newMap, 'exploreUrl') &&
        newUrl.isNotEmpty) {
      await ShuyuanExploreInfoStore.forget(newUrl);
      await ShuyuanExploreKindsStore.clear(newUrl);
    }
    if (previous != null &&
        str(oldMap, 'concurrentRate') != str(newMap, 'concurrentRate') &&
        newUrl.isNotEmpty) {
      ConcurrentRateLimiter.forget(newUrl);
    }
  }

  /// 预判一次导入会落到哪种动作（legado：New / Update / Existing）。
  ///
  /// 预览页据此告诉用户「新装 / 覆盖 / 跳过」，不再只有一句「有效」。
  SourceImportAction classifyImport(PluginConfig config) {
    final id = _legadoUrlIndex().resolveId(config);
    for (final c in _imported) {
      if (c.id != id) continue;
      return config.version >= c.version
          ? SourceImportAction.updated
          : SourceImportAction.skipped;
    }
    for (final c in _configs) {
      if (c.id != id) continue;
      if (c.version > config.version) return SourceImportAction.skipped;
      return SourceImportAction.updated;
    }
    return SourceImportAction.added;
  }

  /// Export user-imported sources as a JSON-serializable list.
  List<Map<String, dynamic>> exportToJson() =>
      _imported.map((c) => c.toJson()).toList();

  /// 更新源的 name/baseUrl 字段（兼容旧编辑入口）。
  ///
  /// 已导入源：直接更新 `_imported` 条目并持久化。
  bool updateSource(String id, {String? name, String? baseUrl}) {
    final idx = _imported.indexWhere((c) => c.id == id);
    if (idx < 0) {
      // 可能是内置源：提升为导入源（保留完整配置），并屏蔽原内置，使编辑生效。
      PluginConfig? builtin;
      for (final c in _configs) {
        if (c.id == id) {
          builtin = c;
          break;
        }
      }
      if (builtin != null) {
        final newSite = _newSite(builtin.site, baseUrl);
        final promoted = builtin.copyWith(
          name: name ?? builtin.name,
          site: newSite,
        );
        _imported.add(promoted);
        ConfigLoader.instance.retargetActiveMirrorIfDefault(
          builtin.id,
          builtin.site.baseUrl,
          newSite.baseUrl,
        );
        _suppressBuiltin(builtin.id);
        _persistImported();
        _notify();
        return true;
      }
      return false;
    }
    final old = _imported[idx];
    final newSite = _newSite(old.site, baseUrl);
    _imported[idx] = old.copyWith(name: name ?? old.name, site: newSite);
    // 编辑主域名时，若当前激活镜像仍是旧主域名（用户未手动切到自定义镜像），
    // 则重定向到新主域名，使编辑立即生效；若已选自定义镜像则保持不变。
    ConfigLoader.instance
        .retargetActiveMirrorIfDefault(old.id, old.site.baseUrl, newSite.baseUrl);
    _persistImported();
    _notify();
    return true;
  }

  /// 基于旧 [SiteConfig] 构造编辑后的站点配置，保留发布页/镜像等必要字段。
  SiteConfig _newSite(SiteConfig site, String? baseUrl) => SiteConfig(
        domain: site.domain,
        baseUrl: baseUrl ?? site.baseUrl,
        userAgent: site.userAgent,
        cookies: site.cookies,
        headers: site.headers,
        mirrors: site.mirrors,
        // 必须保留发布页配置，否则编辑后「从发布页提取镜像」失效
        publishPageUrl: site.publishPageUrl,
        publishMirrorSelector: site.publishMirrorSelector,
      );

  /// 删除源（删除确认入口）。返回是否实际删除了内容。
  bool removeSource(String id) {
    final had = _imported.any((c) => c.id == id);
    // 删除前解析按 URL 索引的外围状态键（与编辑路径 _invalidateDerived 同口径）。
    final String? urlKey = _exploreStateKeyFor(
      _imported.where((c) => c.id == id).firstOrNull ??
          _configs.where((c) => c.id == id).firstOrNull,
    );
    _imported.removeWhere((c) => c.id == id);
    // 释放该源的 JS 运行时（池化引擎）与持久化的登录态/变量：源已删除，
    // 不应继续占着原生 QuickJS 上下文或残留 cookie。
    JsEngine.evict(id);
    // fire-and-forget：删除是同步 API，持久化清理失败不影响主流程。
    ShuyuanSourceContext.forget(id);
    // 发现选项 / 分类缓存 / 运行期限流都按书源 URL（而非内部 id）索引，
    // 删除时只拿到 id 会让同 URL 重导继承旧状态。
    if (urlKey != null) _forgetUrlState(urlKey);
    // 移除的是内置源（无论是否已提升为导入源）→ 屏蔽它，使其彻底消失。
    if (_configs.any((c) => c.id == id)) {
      _suppressBuiltin(id);
    }
    _stateOverrides.remove(id);
    _customOrder.remove(id);
    _persistImported();
    _persistStateOverrides();
    _notify();
    return had;
  }

  /// 删除 / 换地址时失效按 URL 索引的发现状态。
  ///
  /// 与 [ShuyuanSourceContext.forget] 同口径：同步删除入口不等待落盘，清理
  /// 失败不影响主流程。
  static void _forgetUrlState(String key) {
    if (key.isEmpty) return;
    ShuyuanExploreInfoStore.forget(key);
    ShuyuanExploreKindsStore.clear(key);
    ConcurrentRateLimiter.forget(key);
  }

  /// 书源发现缓存键：与 ShuyuanNovelResolver._exploreInfoKey 一致。
  /// 非书源不使用按 URL 索引的发现缓存，返回 null。
  static String? _exploreStateKeyFor(PluginConfig? config) {
    final xiaoshuo = config?.selectors?['xiaoshuo'];
    if (xiaoshuo is! Map) return null;
    final url = '${xiaoshuo['bookSourceUrl'] ?? ''}'.trim();
    return url.isNotEmpty ? url : config!.id;
  }

  /// Import sources from a parsed JSON list (merge, dedup by id via addSource).
  void importFromList(List<dynamic> items) {
    for (final item in items) {
      if (item is! Map<String, dynamic>) continue;
      addSource(PluginConfig.fromJson(item));
    }
  }

  /// 启动时从持久化层加载用户导入的源 + 状态覆盖。
  Future<void> loadImported() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_importedKey);
    if (raw != null) {
      // 大库启动：全量 JSON 解码 + 逐源转换放后台 isolate（同写盘理由）。
      final decoded = await compute(_decodeImportedSources, raw);
      if (decoded != null) {
        _imported.addAll(decoded.configs);
        // 迁移回写为 fire-and-forget：写盘队列保证串行落地。
        if (decoded.migrated) _persistImported();
      }
    }

    // 加载状态覆盖并应用到内存中的源
    final stateRaw = prefs.getString(_stateOverridesKey);
    if (stateRaw != null) {
      try {
        final map = jsonDecode(stateRaw) as Map<String, dynamic>;
        _stateOverrides.addAll(
          map.map((k, v) => MapEntry(k, v as Map<String, dynamic>)),
        );
        _applyStateOverrides();
      } catch (_) {
        // 损坏数据忽略
      }
    }

    // 加载源排序 / 置顶
    final orderRaw = prefs.getString(_orderKey);
    if (orderRaw != null) {
      try {
        final m = jsonDecode(orderRaw) as Map<String, dynamic>;
        _customOrder
          ..clear()
          ..addAll(
            ((m['order'] as List?) ?? <dynamic>[])
                .map((e) => e.toString())
                .toList(),
          );
        final mode = m['sortMode'];
        if (mode is String) {
          _sortMode = SourceSortMode.values.firstWhere(
            (e) => e.name == mode,
            orElse: () => SourceSortMode.custom,
          );
        }
      } catch (_) {
        // 损坏数据忽略
      }
    }
    // 首次导入/首次启动：把源声明的 customOrder 纳入初始顺序。
    if (_seedOrderFromCustomOrder()) {
      await _persistOrder();
    }
    _notify();
  }

  /// 备份导入 / 云端恢复后重载：清空内存（导入源 / 状态覆盖 / 排序 / 屏蔽
  /// 集合）后按磁盘重读。
  ///
  /// 不重载的后果：源列表仍是旧内存快照，用户「恢复成功却看不到导入的源」，
  /// 且后续任一写操作会把旧列表覆盖回磁盘，等于把刚恢复的源冲掉。
  Future<void> reloadFromStorage() async {
    _imported.clear();
    _configs.clear();
    _suppressedBuiltins.clear();
    _stateOverrides.clear();
    _customOrder.clear();
    _sortMode = SourceSortMode.custom;
    await loadBuiltins();
    await loadImported();
    _notify();
  }

  /// 启动时从资源包加载内置源（assets/plugins/builtin/<name>.json）。
  ///
  /// 缺失或解析失败的文件（如尚未补回的内置源）将被静默跳过，
  /// 补回文件后下次启动会自动加载。已屏蔽的内置源不会出现在 [all] 中。
  Future<void> loadBuiltins() async {
    // 先加载屏蔽集合（持久化于 SharedPreferences）。
    final prefs = await SharedPreferences.getInstance();
    final suppressedRaw = prefs.getString(_builtinOverrideKey);
    if (suppressedRaw != null) {
      try {
        final list = jsonDecode(suppressedRaw) as List<dynamic>;
        _suppressedBuiltins.clear();
        for (final e in list) {
          if (e is String) _suppressedBuiltins.add(e);
        }
      } catch (_) {
        // 损坏数据忽略
      }
    }

    _configs.clear();
    for (final name in _builtinAssetNames) {
      try {
        final raw = await rootBundle.loadString('plugins/builtin/$name.json');
        final parsed = SourceRepository.parseMixedSources(raw);
        if (parsed.isEmpty) {
          debugPrint('[SourceRepository] 内置源 $name 解析为空（格式不支持）');
          continue;
        }
        _configs.addAll(parsed);
      } on Object {
        debugPrint('[SourceRepository] 内置源 $name 跳过（缺失或解析失败）');
      }
    }
    _notify();
  }

  void _suppressBuiltin(String id) {
    _suppressedBuiltins.add(id);
    _persistSuppressed();
  }

  void _unsuppressBuiltin(String id) {
    _suppressedBuiltins.remove(id);
    _persistSuppressed();
  }

  Future<void> _persistSuppressed() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _builtinOverrideKey,
      jsonEncode(_suppressedBuiltins.toList()),
    );
  }

  /// 将状态覆盖应用到内存中的源（替换 _imported 中的条目）。
  void _applyStateOverrides() {
    for (final entry in _stateOverrides.entries) {
      final id = entry.key;
      final state = entry.value;
      final enabled = state['enabled'] as bool?;
      final isHidden = state['isHidden'] as bool?;
      final enabledExplore = state['enabledExplore'] as bool?;
      _applyOverride(
        id,
        enabled: enabled,
        isHidden: isHidden,
        enabledExplore: enabledExplore,
      );
    }
  }

  void _applyOverride(
    String id, {
    bool? enabled,
    bool? isHidden,
    bool? enabledExplore,
  }) {
    for (var i = 0; i < _imported.length; i++) {
      if (_imported[i].id == id) {
        _imported[i] = _imported[i].copyWith(
          enabled: enabled,
          isHidden: isHidden,
          enabledExplore: enabledExplore,
        );
        break;
      }
    }
  }

  /// 设置源的启用/禁用状态。
  Future<void> setEnabled(String id, bool enabled) async {
    _applyOverride(id, enabled: enabled);
    _stateOverrides[id] = <String, dynamic>{
      ..._stateOverrides[id] ?? <String, dynamic>{},
      'enabled': enabled,
    };
    await _persistStateOverrides();
    _notify(structural: false);
  }

  /// 设置源是否参与「发现页」（legado `enabledExplore`，与启用状态独立）。
  ///
  /// 关掉只影响发现/分类入口，不影响搜索与书架里的在线阅读。
  Future<void> setEnabledExplore(String id, bool enabledExplore) async {
    _applyOverride(id, enabledExplore: enabledExplore);
    _stateOverrides[id] = <String, dynamic>{
      ..._stateOverrides[id] ?? <String, dynamic>{},
      'enabledExplore': enabledExplore,
    };
    await _persistStateOverrides();
    _notify(structural: false);
  }

  /// 设置源的隐藏/显示状态。
  Future<void> setHidden(String id, bool hidden) async {
    _applyOverride(id, isHidden: hidden);
    _stateOverrides[id] = <String, dynamic>{
      ..._stateOverrides[id] ?? <String, dynamic>{},
      'isHidden': hidden,
    };
    await _persistStateOverrides();
    _notify();
  }

  /// 导入源写盘状态：写盘进行中又有变更时置脏，本轮结束后补写一次。
  /// 既合并同帧高频导入的重复全量编码，也避免多个异步写盘乱序落地
  /// （旧实现并发写盘时后完成的旧快照可能覆盖新快照，导致入库丢源）。
  bool _persistRunning = false;
  bool _persistPending = false;

  void _persistImported() {
    if (_persistRunning) {
      _persistPending = true;
      return;
    }
    _persistRunning = true;
    unawaited(_runPersistImported());
  }

  Future<void> _runPersistImported() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // 浅拷贝 toJson 在主线程（以引用为主，代价低）；全量字符串编码
      // 放后台 isolate——大库（上千源、数十 MB JSON）的 jsonEncode 在
      // 主线程是数百毫秒到秒级的冻结。
      final snapshot = _imported.map((c) => c.toJson()).toList();
      final encoded = await compute(jsonEncode, snapshot);
      await prefs.setString(_importedKey, encoded);
    } catch (e) {
      debugPrint('[SourceRepository] persist imported failed: $e');
    } finally {
      _persistRunning = false;
      if (_persistPending) {
        _persistPending = false;
        _persistImported();
      }
    }
  }

  Future<void> _persistStateOverrides() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_stateOverridesKey, jsonEncode(_stateOverrides));
  }
}

/// isolate 入口：启动时在后台解码导入源 JSON（含旧 Referer 注入迁移）。
///
/// 返回 null 表示数据损坏（与旧实现一致：忽略损坏数据）。
({List<PluginConfig> configs, bool migrated})? _decodeImportedSources(
  String raw,
) {
  try {
    final list = jsonDecode(raw) as List<dynamic>;
    var migrated = false;
    final out = <PluginConfig>[];
    for (final e in list) {
      final configJson = e is Map<String, dynamic>
          ? e
          : Map<String, dynamic>.from(e as Map);
      // 旧版适配器注入的默认 Referer 会随配置持久化，导致图片请求被
      // 签名 CDN 拒绝（封面全灰）。载入时清理并回写一次。
      if (ShuyuanAdapter.migrateLegacyInjectedReferer(configJson)) {
        migrated = true;
      }
      out.add(PluginConfig.fromJson(configJson));
    }
    return (configs: out, migrated: migrated);
  } catch (_) {
    return null;
  }
}

/// [SourceRepository.rowStateOf] 的按 id 索引快照（见 `_indexRowState`）。
class _RowStateIndex {
  const _RowStateIndex({
    required this.imported,
    required this.builtin,
    required this.staleImports,
  });

  /// 导入源：id → 配置（同 id 后者胜，与 [SourceRepository.all] 一致）。
  final Map<String, PluginConfig> imported;

  /// 未被屏蔽的内置源：id → 配置。
  final Map<String, PluginConfig> builtin;

  /// 被内置新版顶替的导入副本 id（`all` 中不出现，由内置源顶上）。
  final Set<String> staleImports;
}

/// 书源身份规则索引：把「逐源扫描（先导入后内置）」蒸馏为两张查找表，
/// [resolveId] 与原逐条扫描逐分支等价，[record] 在源入库后增量维护，
/// 使批量导入整体 O(N)。
class _LegadoUrlIndex {
  /// 导入列表（随导入动态维护）：url → 持有者 id 列表（按列表顺序）。
  final Map<String, List<String>> _importedUrlHolders =
      <String, List<String>>{};

  /// 导入列表：id → 首个出现者的书源 URL（仅书源占用者记录）。
  final Map<String, String> _importedIdToUrl = <String, String>{};

  /// 导入列表全部 id（含非书源占用者）。
  final Set<String> _importedIds = <String>{};

  /// 内置列表（快照，导入过程中不变）。
  final Map<String, List<String>> _builtinUrlHolders =
      <String, List<String>>{};
  final Map<String, String> _builtinIdToUrl = <String, String>{};
  final Set<String> _builtinIds = <String>{};

  _LegadoUrlIndex(
    Iterable<PluginConfig> imported,
    Iterable<PluginConfig> builtins,
  ) {
    _addAll(imported, _importedUrlHolders, _importedIdToUrl, _importedIds);
    _addAll(builtins, _builtinUrlHolders, _builtinIdToUrl, _builtinIds);
  }

  static void _addAll(
    Iterable<PluginConfig> configs,
    Map<String, List<String>> urlHolders,
    Map<String, String> idToUrl,
    Set<String> idsSeen,
  ) {
    for (final c in configs) {
      final url = SourceRepository._shuyuanUrlOf(c);
      if (url != null) {
        urlHolders.putIfAbsent(url, () => <String>[]).add(c.id);
      }
      // 首个出现者持有 id 的占用身份（含非书源：仅记入 idsSeen）。
      if (idsSeen.add(c.id) && url != null) {
        idToUrl[c.id] = url;
      }
    }
  }

  /// id 的占用者（先导入后内置）：返回 (占用者的书源 URL, 是否被占用)。
  /// 占用者为非书源时 url 为 null 但 found 为 true。
  (String?, bool) _ownerLookup(String id) {
    if (_importedIds.contains(id)) {
      return (_importedIdToUrl[id], true);
    }
    if (_builtinIds.contains(id)) {
      return (_builtinIdToUrl[id], true);
    }
    return (null, false);
  }

  /// 解析导入源的最终身份 id（与原逐源扫描语义逐分支一致）：
  /// - 同 URL 已被其他 id 持有（先导入后内置，首个命中）→ 复用其 id；
  /// - id 未被占用 / 占用者非书源 / 占用者即同一 URL → 维持原 id；
  /// - id 被其他书源占用 → 确定性追加 URL 哈希后缀（短哈希再撞则全长哈希）。
  String resolveId(PluginConfig config) {
    final url = SourceRepository._shuyuanUrlOf(config);
    if (url == null) return config.id;

    for (final holder in _importedUrlHolders[url] ?? const <String>[]) {
      if (holder != config.id) return holder;
    }
    for (final holder in _builtinUrlHolders[url] ?? const <String>[]) {
      if (holder != config.id) return holder;
    }

    final (ownerUrl, found) = _ownerLookup(config.id);
    if (!found || ownerUrl == null || ownerUrl == url) return config.id;

    final suffixed = '${config.id}_${SourceRepository._shortUrlHash(url)}';
    final (suffixedUrl, suffixedFound) = _ownerLookup(suffixed);
    if (!suffixedFound || suffixedUrl == url) return suffixed;
    return '${config.id}_${SourceRepository._fullUrlHash(url)}';
  }

  /// 源入库（新增或替换）后增量维护导入侧索引，
  /// 使同批后续源的解析看到最新状态（与逐源重扫等价）。
  void record(PluginConfig config, {required bool wasPresent}) {
    final url = SourceRepository._shuyuanUrlOf(config);
    final previousUrl = _importedIdToUrl[config.id];
    if (wasPresent && previousUrl != null && previousUrl != url) {
      _importedUrlHolders[previousUrl]?.remove(config.id);
    }
    _importedIds.add(config.id);
    if (url == null) {
      _importedIdToUrl.remove(config.id);
      return;
    }
    _importedIdToUrl[config.id] = url;
    _importedUrlHolders
        .putIfAbsent(url, () => <String>[])
      ..remove(config.id)
      ..add(config.id);
  }
}
