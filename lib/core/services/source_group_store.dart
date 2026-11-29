/// 源分组持久化（v2：分组按模块隔离）。
///
/// 每个分组归属一个模块（scope = [SourceType.mediaBucket] 桶：
/// novelSource / animeSource / mangaSource），分组定义、归属表与「未分组」
/// 虚拟段都只在本模块生效——分组不再跨模块共用，空组只出现在所属模块。
/// 折叠状态按组 id（含各模块的未分组段 id）持久化。
///
/// 直接读写 SharedPreferences 而非走抽象后端：该文件被
/// 源管理页/在线列表/单元测试共同依赖，保持导入图极简（不拖入
/// material_ui 等 UI 包），`flutter test` 才能在标准 SDK 下编译。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/plugin_config.dart' show PluginConfig, SourceType;

/// 单个源分组（模块内自定义，可重命名/重排/删除）。
class SourceGroup {
  final String id;
  final String name;
  final int order;

  /// 所属模块（mediaBucket 桶）。
  final SourceType scope;

  const SourceGroup({
    required this.id,
    required this.name,
    required this.order,
    required this.scope,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'order': order,
        'scope': scope.name,
      };

  factory SourceGroup.fromJson(Map<String, dynamic> json) {
    final SourceType scope = SourceType.values
        .where((t) => t.name == json['scope'])
        .firstOrNull ??
        SourceType.novelSource;
    return SourceGroup(
      id: json['id'] as String,
      name: json['name'] as String? ?? '',
      order: (json['order'] as num?)?.toInt() ?? 0,
      scope: scope,
    );
  }
}

/// 源分组存储（SharedPreferences 持久化 + ChangeNotifier 广播）。
///
/// 归属表里已删除源的残留键无害（仅按组统计时读不到成员），不做清理；
/// 指向已删除分组的归属按未分组兜底（视图层判 group 存在性）。
class SourceGroupStore extends ChangeNotifier {
  static const String prefsKey = 'source_groups_v2';

  /// 「未分组」虚拟段 id 前缀；各模块段 id = 前缀 + scope.name。
  static const String ungroupedKeyPrefix = '__ungrouped__:';

  /// 模块的「未分组」虚拟段 id（折叠状态键；不落组定义）。
  static String ungroupedIdFor(SourceType scope) =>
      '$ungroupedKeyPrefix${scope.name}';

  /// 源所属模块（mediaBucket 桶）。
  static SourceType scopeOfSource(PluginConfig source) =>
      source.type.mediaBucket;

  final List<SourceGroup> _groups = <SourceGroup>[];
  final Map<String, String> _assign = <String, String>{};
  final Set<String> _collapsed = <String>{};

  /// 结构变更版本号：建/删/改名/重排/归属变化时递增，折叠不变。
  /// 页面用 `select` 读它——结构变化才整页重切段；折叠变化只重建对应卡。
  int _structureVersion = 0;
  bool _loaded = false;

  int get structureVersion => _structureVersion;

  SourceGroupStore();

  /// 模块内的分组定义（按 [SourceGroup.order] 升序）。
  List<SourceGroup> groupsFor(SourceType scope) {
    final List<SourceGroup> scoped = _groups
        .where((g) => g.scope == scope)
        .toList()
      ..sort((a, b) => a.order.compareTo(b.order));
    return List.unmodifiable(scoped);
  }

  /// 源当前归属的 groupId；未归组返回 null（未分组段）。
  String? groupIdOf(String sourceId) => _assign[sourceId];

  /// 源当前归属的分组名；未归组返回 null。
  String? groupNameOf(String sourceId) {
    final String? gid = _assign[sourceId];
    if (gid == null) return null;
    for (final SourceGroup g in _groups) {
      if (g.id == gid) return g.name;
    }
    return null;
  }

  /// 该组是否已折叠（含各模块未分组段；默认展开）。
  bool isCollapsed(String groupId) => _collapsed.contains(groupId);

  /// 组内成员总数（跨全部源类型，供管理面板展示）。
  int memberCount(String groupId) =>
      _assign.values.where((g) => g == groupId).length;

  /// 该组在全部源里是否一个成员都没有（新建组尚未分配源时为 true）。
  bool hasNoMember(String groupId) => !_assign.values.contains(groupId);

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? raw = prefs.getString(prefsKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final Map<String, dynamic> map =
          jsonDecode(raw) as Map<String, dynamic>;
      final List<dynamic> rawGroups = map['groups'] as List<dynamic>? ??
          const <dynamic>[];
      _groups
        ..clear()
        ..addAll(rawGroups
            .whereType<Map<String, dynamic>>()
            .map(SourceGroup.fromJson));
      final Map<String, dynamic> rawAssign =
          map['assign'] as Map<String, dynamic>? ?? <String, dynamic>{};
      _assign
        ..clear()
        ..addEntries(rawAssign.entries
            .where((e) => e.value is String)
            .map((e) => MapEntry(e.key, e.value as String)));
      final List<dynamic> rawCollapsed =
          map['collapsed'] as List<dynamic>? ?? const <dynamic>[];
      _collapsed
        ..clear()
        ..addAll(rawCollapsed.whereType<String>());
    } on Object {
      // 损坏数据忽略，按无分组启动
    }
    notifyListeners();
  }

  /// 折叠/展开一组（含各模块未分组段），立即持久化。
  /// 只通知不递增结构版本：折叠变化由对应卡自己的 select 消费。
  Future<void> setCollapsed(String groupId, bool collapsed) async {
    if (collapsed ? !_collapsed.add(groupId) : !_collapsed.remove(groupId)) {
      return;
    }
    notifyListeners();
    await _persist();
  }

  /// 生成唯一组 id：时间戳 + 碰撞尾号。Windows 计时器量化下连续建组
  /// 可能落进同一微秒，不做防护会让重排/删除按 id 串组。
  String _newGroupId() {
    final int ts = DateTime.now().microsecondsSinceEpoch;
    String id = 'g$ts';
    int n = 0;
    while (_groups.any((g) => g.id == id)) {
      id = 'g${ts}_${++n}';
    }
    return id;
  }

  /// 新建分组（重名校验由调用方对话框在 [scope] 模块内完成），
  /// 返回新建结果供随后分配。
  Future<SourceGroup> createGroup(String name, SourceType scope) async {
    int maxOrder = -1;
    for (final SourceGroup g in _groups) {
      if (g.scope == scope && g.order > maxOrder) maxOrder = g.order;
    }
    final SourceGroup group = SourceGroup(
      id: _newGroupId(),
      name: name,
      order: maxOrder + 1,
      scope: scope,
    );
    _groups.add(group);
    _bumpStructure();
    await _persist();
    return group;
  }

  Future<void> renameGroup(String id, String name) async {
    final int i = _groups.indexWhere((g) => g.id == id);
    if (i < 0 || _groups[i].name == name) return;
    _groups[i] = SourceGroup(
      id: id,
      name: name,
      order: _groups[i].order,
      scope: _groups[i].scope,
    );
    _bumpStructure();
    await _persist();
  }

  /// 删除分组：仅解除组内源的归属（回到未分组），不删除源本身。
  Future<void> deleteGroup(String id) async {
    final int membersBefore = _assign.length;
    final int groupsBefore = _groups.length;
    _assign.removeWhere((_, v) => v == id);
    _groups.removeWhere((g) => g.id == id);
    _collapsed.remove(id);
    // 分组不存在且无成员变化时无事发生，不写盘。
    if (_assign.length == membersBefore && _groups.length == groupsBefore) {
      return;
    }
    _bumpStructure();
    await _persist();
  }

  /// 按传入 id 顺序重排分组（管理面板拖拽；列表须同属一个模块）。
  Future<void> reorderGroups(List<String> idsInOrder) async {
    for (int i = 0; i < idsInOrder.length; i++) {
      final int j = _groups.indexWhere((g) => g.id == idsInOrder[i]);
      if (j >= 0 && _groups[j].order != i) {
        _groups[j] = SourceGroup(
          id: _groups[j].id,
          name: _groups[j].name,
          order: i,
          scope: _groups[j].scope,
        );
      }
    }
    _bumpStructure();
    await _persist();
  }

  /// 把源移入分组；[groupId] 为 null 表示移回未分组。
  Future<void> assign(String sourceId, String? groupId) async {
    if (groupId != null && !_groups.any((g) => g.id == groupId)) return;
    if (_assign[sourceId] == groupId) return;
    if (groupId == null) {
      _assign.remove(sourceId);
    } else {
      _assign[sourceId] = groupId;
    }
    _bumpStructure();
    await _persist();
  }

  void _bumpStructure() {
    _structureVersion++;
    notifyListeners();
  }

  Future<void> _persist() async {
    final List<SourceGroup> sorted = List<SourceGroup>.of(_groups)
      ..sort((a, b) => a.order.compareTo(b.order));
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      prefsKey,
      jsonEncode(<String, dynamic>{
        'groups': sorted.map((g) => g.toJson()).toList(),
        'assign': _assign,
        'collapsed': _collapsed.toList(),
      }),
    );
  }
}
