/// 主页布局设置（小组件顺序 / 显隐）。
///
/// 持久化到 SharedPreferences（key: `home_layout_v1`），
/// 复用 [PrefsBackend] 抽象以便测试注入。
///
/// 主页由若干可自由排序、可显隐的小组件组成：
/// - 最近阅读（横向滚动，点按直接打开详情）；
/// - 统计页拆出的四块小组件（总览 / 活跃 / 节奏 / 趋势，小说+媒体+漫画叠加）；
/// - 工具栏（本地文件 / 网络文件 / 网页爬取 / RSS / 嗅探）。
///
/// 默认顺序按 `HomeSectionId.values` 排列，未写入过的字段一律回落默认值；
/// 旧版本 JSON 缺少某字段 / 含未知 id 时容错忽略，不丢用户已保存的布局。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../comic/models/reader_preferences.dart';

/// 主页可摆放的小组件。
enum HomeSectionId {
  /// 最近阅读：横向滚动，点封面 / 卡片直接跳转。
  recent,

  /// 统计 · 总览：总时长 / 作品数 / 会话次数。
  statsOverview,

  /// 统计 · 活跃：近 7 天活跃 / 近 30 天活跃 / 活跃天数。
  statsActivity,

  /// 统计 · 节奏：平均会话时长 / 最长单日 / 当前连续。
  statsPace,

  /// 统计 · 趋势：近 7 / 30 天阅读时长折线。
  statsTrend,

  /// 工具栏：原「浏览」页的五个入口。
  tools,
}

/// 主页布局设置。
class HomeLayoutSettings {
  /// 全部小组件的排列顺序（含已隐藏项，重新打开时回到原位置）。
  final List<HomeSectionId> order;

  /// 已隐藏的小组件。
  final Set<HomeSectionId> hidden;

  const HomeLayoutSettings({
    this.order = defaultOrder,
    this.hidden = const <HomeSectionId>{},
  });

  /// 默认顺序：最近阅读 → 统计四块 → 工具栏。
  static const List<HomeSectionId> defaultOrder = <HomeSectionId>[
    HomeSectionId.recent,
    HomeSectionId.statsOverview,
    HomeSectionId.statsActivity,
    HomeSectionId.statsPace,
    HomeSectionId.statsTrend,
    HomeSectionId.tools,
  ];

  /// 当前可见的小组件（按用户顺序）。
  List<HomeSectionId> get visibleOrder => order
      .where((HomeSectionId id) => !hidden.contains(id))
      .toList(growable: false);

  bool isVisible(HomeSectionId id) => !hidden.contains(id);

  HomeLayoutSettings copyWith({
    List<HomeSectionId>? order,
    Set<HomeSectionId>? hidden,
  }) =>
      HomeLayoutSettings(
        order: order ?? this.order,
        hidden: hidden ?? this.hidden,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'order': order.map((HomeSectionId id) => id.name).toList(),
        'hidden': hidden.map((HomeSectionId id) => id.name).toList(),
      };

  factory HomeLayoutSettings.fromJson(Map<String, dynamic> json) {
    final List<HomeSectionId> parsedOrder = <HomeSectionId>[];
    final Object? rawOrder = json['order'];
    if (rawOrder is List) {
      for (final Object? raw in rawOrder) {
        final HomeSectionId? id = _parseId(raw);
        if (id != null && !parsedOrder.contains(id)) parsedOrder.add(id);
      }
    }
    // 旧数据 / 损坏数据缺失的项按默认顺序补齐，保证所有小组件都有位置。
    for (final HomeSectionId id in defaultOrder) {
      if (!parsedOrder.contains(id)) parsedOrder.add(id);
    }

    final Set<HomeSectionId> parsedHidden = <HomeSectionId>{};
    final Object? rawHidden = json['hidden'];
    if (rawHidden is List) {
      for (final Object? raw in rawHidden) {
        final HomeSectionId? id = _parseId(raw);
        if (id != null) parsedHidden.add(id);
      }
    }

    return HomeLayoutSettings(
      order: List<HomeSectionId>.unmodifiable(parsedOrder),
      hidden: Set<HomeSectionId>.unmodifiable(parsedHidden),
    );
  }

  static HomeSectionId? _parseId(Object? raw) {
    if (raw is! String) return null;
    for (final HomeSectionId id in HomeSectionId.values) {
      if (id.name == raw) return id;
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HomeLayoutSettings &&
          listEquals(order, other.order) &&
          setEquals(hidden, other.hidden);

  @override
  int get hashCode => Object.hash(
        Object.hashAll(order),
        Object.hashAllUnordered(hidden),
      );
}

/// 主页布局持久化存储 + 变更广播（key: `home_layout_v1`）。
class HomeLayoutStore extends ChangeNotifier {
  static const String _key = 'home_layout_v1';

  final PrefsBackend _backend;
  HomeLayoutSettings _settings = const HomeLayoutSettings();
  bool _loaded = false;

  HomeLayoutStore({PrefsBackend? backend})
      : _backend = backend ?? const SharedPrefsBackend();

  /// 全局共享单例：主页与自定义面板共用，写入后双方即时刷新。
  static HomeLayoutStore? _instance;
  static HomeLayoutStore get instance {
    _instance ??= HomeLayoutStore();
    if (!_instance!._loaded) {
      _instance!.load();
    }
    return _instance!;
  }

  HomeLayoutSettings get settings => _settings;
  bool get loaded => _loaded;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final String? raw = await _backend.get(_key);
      if (raw != null && raw.isNotEmpty) {
        _settings = HomeLayoutSettings.fromJson(
          jsonDecode(raw) as Map<String, dynamic>,
        );
      }
    } on Object {
      _settings = const HomeLayoutSettings();
    }
    notifyListeners();
  }

  /// 更新小组件顺序（含隐藏项，顺序数组始终包含全部小组件）。
  Future<void> setOrder(List<HomeSectionId> order) {
    final List<HomeSectionId> next = <HomeSectionId>[];
    for (final HomeSectionId id in order) {
      if (!next.contains(id)) next.add(id);
    }
    for (final HomeSectionId id in HomeSectionId.values) {
      if (!next.contains(id)) next.add(id);
    }
    return _save(_settings.copyWith(
      order: List<HomeSectionId>.unmodifiable(next),
    ));
  }

  /// 显示 / 隐藏某个小组件。
  Future<void> setVisible(HomeSectionId id, bool visible) {
    final Set<HomeSectionId> hidden = Set<HomeSectionId>.of(_settings.hidden);
    if (visible) {
      hidden.remove(id);
    } else {
      hidden.add(id);
    }
    return _save(_settings.copyWith(
      hidden: Set<HomeSectionId>.unmodifiable(hidden),
    ));
  }

  /// 恢复默认布局（顺序 / 显隐全部复位）。
  Future<void> reset() => _save(const HomeLayoutSettings());

  Future<void> _save(HomeLayoutSettings next) async {
    _settings = next;
    notifyListeners();
    try {
      await _backend.set(_key, jsonEncode(next.toJson()));
    } on Object {
      // 写入失败不影响当前会话内的界面状态。
    }
  }
}
