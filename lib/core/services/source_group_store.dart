/// 源分组持久化（源管理 / 在线列表按分组渲染圆角卡）。
///
/// 分组是贴在源 id 上的标签：一份全局分组定义（名称+顺序）+
/// sourceId→groupId 归属表+ 每组折叠状态。任何视图（源管理的
/// 分类页签、各模块在线列表）按当前过滤集展示所属成员；未归组的源
/// 落入虚拟「未分组」段（[ungroupedId]），折叠状态同样持久化。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 单个源分组（用户自定义，可重命名/重排/删除）。
class SourceGroup {
  final String id;
  final String name;
  final int order;

  const SourceGroup({required this.id, required this.name, required this.order});

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'order': order,
      };

  factory SourceGroup.fromJson(Map<String, dynamic> json) => SourceGroup(
        id: json['id'] as String,
        name: json['name'] as String? ?? '',
        order: (json['order'] as num?)?.toInt() ?? 0,
      );
}

/// 源分组存储（SharedPreferences 持久化 + ChangeNotifier 广播）。
///
/// 直接读写 SharedPreferences 而非走抽象后端：该文件被
/// 源管理页/在线列表/单元测试共同依赖，保持导入图极简（不拖入
/// material_ui 等 UI 包），`flutter test` 才能在标准 SDK 下编译。
/// 归属表里已删除源的残留键无害（仅按组统计时读不到成员），不做清理。
class SourceGroupStore extends ChangeNotifier {
  static const String prefsKey = 'source_groups_v1';

  /// 虚拟「未分组」段的 id（不落组定义，仅用于折叠状态与排序键）。
  static const String ungroupedId = '__ungrouped__';

  final List<SourceGroup> _groups = <SourceGroup>[];
  final Map<String, String> _assign = <String, String>{};
  final Set<String> _collapsed = <String>{};
  bool _loaded = false;

  SourceGroupStore();

  /// 分组定义（按 [SourceGroup.order] 升序）。
  List<SourceGroup> get groups {
    final List<SourceGroup> sorted = List<SourceGroup>.of(_groups)
      ..sort((a, b) => a.order.compareTo(b.order));
    return List.unmodifiable(sorted);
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

  /// 该组是否已折叠（含未分组段；默认展开）。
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

  /// 折叠/展开一组（含未分组段），立即持久化。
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

  /// 新建分组（重名校验由调用方对话框完成），返回新建结果供随后分配。
  Future<SourceGroup> createGroup(String name) async {
    int maxOrder = -1;
    for (final SourceGroup g in _groups) {
      if (g.order > maxOrder) maxOrder = g.order;
    }
    final SourceGroup group = SourceGroup(
      id: _newGroupId(),
      name: name,
      order: maxOrder + 1,
    );
    _groups.add(group);
    notifyListeners();
    await _persist();
    return group;
  }

  Future<void> renameGroup(String id, String name) async {
    final int i = _groups.indexWhere((g) => g.id == id);
    if (i < 0 || _groups[i].name == name) return;
    _groups[i] = SourceGroup(id: id, name: name, order: _groups[i].order);
    notifyListeners();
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
    notifyListeners();
    await _persist();
  }

  /// 按传入 id 顺序重排分组（管理面板拖拽）。
  Future<void> reorderGroups(List<String> idsInOrder) async {
    for (int i = 0; i < idsInOrder.length; i++) {
      final int j = _groups.indexWhere((g) => g.id == idsInOrder[i]);
      if (j >= 0 && _groups[j].order != i) {
        _groups[j] = SourceGroup(
            id: _groups[j].id, name: _groups[j].name, order: i);
      }
    }
    notifyListeners();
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
    notifyListeners();
    await _persist();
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
