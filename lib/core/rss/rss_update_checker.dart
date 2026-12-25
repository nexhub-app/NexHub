/// RSS 更新检测器（文档 + 16.13 RSS 更新通知）。
///
/// 定期轮询已订阅的 RSS 源，对比上次记录的已见条目，检测到新条目时通过
/// [ChangeNotifier] 驱动 UI 显示未读数 badge，并在启用时发送 OS 系统通知。
///
/// 设计说明：
/// - 应用进程存活时由前台轮询（Timer.periodic）驱动；应用未打开时由系统
///   定时唤醒，两种触发跑的都是同一份 [checkAllFeeds]（见 rss_background.dart）。
/// - OS 通知经 [RssNotificationService]（flutter_local_notifications）发送，
///   **平台降级**：Web/Windows 无官方后端，自动跳过、仅保留应用内未读 badge。
/// - 持久化每条 feed 的已见条目键 + lastCheckedAt + newCount，
///   key = `rss_feed_states_v1`；系统通知开关存于 `rss_update_settings_v1`；
///   最近一次检测的摘要存于 `rss_last_check_v1`（设置页展示 + 回前台补查依据）。
/// - 判定为新条目的文章，所在订阅开着「自动抓取全文」时挂上「待抓正文」，
///   本轮检测收尾后在主 isolate 里补抓（见 [_scheduleFullTextFetch]）；
///   后台 isolate 只留标记，等主 isolate 下次检测时补。
library;

import 'dart:async';
import 'dart:convert';

import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/foundation.dart';

import '../../generated/app_localizations.dart';
import '../comic/models/reader_preferences.dart';
import 'rss_article_store.dart';
import 'rss_background.dart';
import 'rss_feed.dart';
import 'rss_manager.dart';
import 'rss_notification_content.dart';
import 'rss_notification_service.dart';

/// 单条 RSS 订阅源的检测状态。
class RssFeedState {
  /// 最新已记录的条目标题（用于去重对比，保留向后兼容旧数据）。
  final String? lastItemTitle;

  /// 上次检测时已见条目的稳定键集合（优先用 [seenKeys]，[lastItemTitle] 仅旧数据）。
  final List<String> seenKeys;

  /// 上次检测时间（毫秒时间戳）。
  final int? lastCheckedAt;

  /// 未读新条目数（用户查看后清零）。
  final int newCount;

  const RssFeedState({
    this.lastItemTitle,
    this.seenKeys = const <String>[],
    this.lastCheckedAt,
    this.newCount = 0,
  });

  RssFeedState copyWith({
    String? lastItemTitle,
    List<String>? seenKeys,
    int? lastCheckedAt,
    int? newCount,
  }) =>
      RssFeedState(
        lastItemTitle: lastItemTitle ?? this.lastItemTitle,
        seenKeys: seenKeys ?? this.seenKeys,
        lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
        newCount: newCount ?? this.newCount,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'lastItemTitle': lastItemTitle,
        'seenKeys': seenKeys,
        'lastCheckedAt': lastCheckedAt,
        'newCount': newCount,
      };

  factory RssFeedState.fromJson(Map<String, dynamic> json) => RssFeedState(
        lastItemTitle: json['lastItemTitle'] as String?,
        seenKeys: (json['seenKeys'] as List<dynamic>?)
                ?.map((e) => e as String)
                .toList() ??
            const <String>[],
        lastCheckedAt: json['lastCheckedAt'] as int?,
        newCount: json['newCount'] as int? ?? 0,
      );
}

/// 轮询间隔预设。
enum RssUpdateInterval {
  minutes15,
  minutes30,
  hour1,
  hours2,
  hours4;

  Duration get duration => switch (this) {
        RssUpdateInterval.minutes15 => const Duration(minutes: 15),
        RssUpdateInterval.minutes30 => const Duration(minutes: 30),
        RssUpdateInterval.hour1 => const Duration(hours: 1),
        RssUpdateInterval.hours2 => const Duration(hours: 2),
        RssUpdateInterval.hours4 => const Duration(hours: 4),
      };

  String get l10nKey => switch (this) {
        RssUpdateInterval.minutes15 => 'interval15m',
        RssUpdateInterval.minutes30 => 'interval30m',
        RssUpdateInterval.hour1 => 'interval1h',
        RssUpdateInterval.hours2 => 'interval2h',
        RssUpdateInterval.hours4 => 'interval4h',
      };
}

/// 一次检测的触发来源。
enum RssCheckTrigger {
  /// 打开应用。
  startup,

  /// 前台定时器到点。
  timer,

  /// 接入充电器。
  charging,

  /// 用户点了「立即检测」。
  manual,

  /// 回到前台且距上次检测已超过一个间隔。
  resume,

  /// 系统定时唤醒（应用在后台或未打开）。
  background,
}

/// 一条被判定为「新」的条目：通知展示与点击跳转用。
class RssNewItem {
  const RssNewItem({
    required this.feedId,
    required this.feedTitle,
    required this.title,
    required this.url,
  });

  final String feedId;
  final String feedTitle;
  final String title;
  final String url;
}

/// 一次检测的结果摘要。
class RssCheckResult {
  const RssCheckResult({
    required this.trigger,
    required this.newItems,
    required this.feedCount,
    required this.failedFeeds,
    required this.truncated,
    required this.elapsed,
    required this.notificationShown,
  });

  final RssCheckTrigger trigger;

  /// 本轮判定为新条目的文章（已按未读上限截断，与未读数口径一致）。
  final List<RssNewItem> newItems;

  final int feedCount;
  final int failedFeeds;

  /// 是否因时间预算用尽而没查完全部订阅源。
  final bool truncated;

  final Duration elapsed;

  /// 系统通知是否已由通知插件发出。
  final bool notificationShown;

  int get newCount => newItems.length;

  /// 交给原生的结果：有新内容且通知没发出去时，原生按同一份内容自己逐条发
  /// （应用未运行时走的兜底路径）。
  Map<String, Object?> toNativeMap({
    required AppLocalizations l10n,
    required bool hideContent,
  }) {
    final List<RssItemNotification> notifications = newItems.isEmpty
        ? const <RssItemNotification>[]
        : buildRssItemNotifications(
            newItems,
            l10n: l10n,
            hideContent: hideContent,
          );
    return <String, Object?>{
      'newCount': newCount,
      'feedCount': feedCount,
      'failedFeeds': failedFeeds,
      'truncated': truncated,
      'elapsedMs': elapsed.inMilliseconds,
      'notificationShown': notifications.isNotEmpty && notificationShown,
      if (notifications.isNotEmpty)
        'notifications': notifications
            .map((RssItemNotification n) => n.toMap())
            .toList(growable: false),
    };
  }
}

/// 最近一次检测的记录。
class RssLastCheck {
  const RssLastCheck({
    required this.at,
    required this.trigger,
    required this.newCount,
    required this.failedFeeds,
  });

  final DateTime at;
  final RssCheckTrigger trigger;
  final int newCount;
  final int failedFeeds;

  factory RssLastCheck.of(RssCheckResult result) => RssLastCheck(
        at: DateTime.now(),
        trigger: result.trigger,
        newCount: result.newCount,
        failedFeeds: result.failedFeeds,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'at': at.millisecondsSinceEpoch,
        'trigger': trigger.name,
        'newCount': newCount,
        'failedFeeds': failedFeeds,
      };

  static RssLastCheck? fromJson(Object? json) {
    if (json is! Map) return null;
    final Object? at = json['at'];
    if (at is! num) return null;
    return RssLastCheck(
      at: DateTime.fromMillisecondsSinceEpoch(at.toInt()),
      trigger: RssCheckTrigger.values.firstWhere(
        (RssCheckTrigger t) => t.name == json['trigger'],
        orElse: () => RssCheckTrigger.manual,
      ),
      newCount: (json['newCount'] as num?)?.toInt() ?? 0,
      failedFeeds: (json['failedFeeds'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 单个订阅源的检测结论。
class _FeedOutcome {
  const _FeedOutcome(this.items, this.failed);

  final List<RssNewItem> items;
  final bool failed;
}

/// RSS 更新检测器——全应用单例（Provider 注入）。
class RssUpdateChecker extends ChangeNotifier {
  RssUpdateChecker({
    required this.rssManager,
    PrefsBackend? backend,
    RssBackgroundPort? backgroundPort,
    bool isBackgroundIsolate = false,
  })  : _backend = backend ?? const SharedPrefsBackend(),
        _backgroundPort =
            backgroundPort ?? const MethodChannelRssBackgroundPort(),
        _isBackgroundIsolate = isBackgroundIsolate,
        _lockToken = newRssLockToken();

  final RssManager rssManager;
  final PrefsBackend _backend;
  final RssBackgroundPort _backgroundPort;

  /// 是否运行在后台检测 isolate 里（无界面、无定时器、不自己发通知）。
  final bool _isBackgroundIsolate;

  /// 检测互斥锁的持有者标识，见 rss_background.dart。
  final String _lockToken;

  static const String _stateKey = 'rss_feed_states_v1';
  static const String _settingsKey = 'rss_update_settings_v1';
  static const String _lastCheckKey = 'rss_last_check_v1';

  final Map<String, RssFeedState> _states = {};
  bool _enabled = false;
  RssUpdateInterval _interval = RssUpdateInterval.hour1;
  bool _systemNotification = false;

  /// 标题关键词自动已读：刷新时命中任一关键词的新文章不计入未读数，
  /// 并同步在文章库标记已读（信息降噪，关键词为空 = 功能关闭）。
  List<String> _autoReadKeywords = const <String>[];
  Timer? _timer;
  StreamSubscription<BatteryState>? _batterySub;

  /// 正在进行的那次检测；期间的重复触发并入它，不并发写同一份状态。
  Future<RssCheckResult?>? _inflight;

  /// 已采纳进内存的最近一次「后台 isolate 检测」，见 [_adoptBackgroundWrites]。
  RssLastCheck? _adoptedBackgroundCheck;

  /// 订阅源列表的指纹（只看 id 集合），变化时才需要重新登记后台任务。
  String _feedSignature = '';

  /// 上一次**请求**给原生的后台检测间隔（分钟），持久化。
  ///
  /// 为什么不能只看原生回报的「生效间隔」：鸿蒙会把 15 分钟抬到 2 小时，
  /// 用户把间隔从 15 改成 30 时生效值仍是 2 小时，无法据此判断要不要重登。
  /// 存请求值才能做到「设置没变就不重登」——重复登记会重置系统的下一次
  /// 执行时刻（鸿蒙 startWork 尤其如此），开一次应用就把后台检测往后推一次。
  int? _requestedIntervalMinutes;

  /// 是否启用更新检测。
  bool get enabled => _enabled;

  /// 是否在支持的平台发 OS 系统通知（-3）。Windows/Web 无后端，实际不发送。
  bool get systemNotification => _systemNotification;

  /// 当前轮询间隔。
  RssUpdateInterval get interval => _interval;

  /// 最近一次检测的记录（本进程内的，或启动时从磁盘读到的）。
  RssLastCheck? get lastCheck => _lastCheck;
  RssLastCheck? _lastCheck;

  /// 后台检测（应用未打开时由系统唤醒）的状态。
  RssBackgroundState get backgroundState => _backgroundState;
  RssBackgroundState _backgroundState = RssBackgroundState.unsupported;

  /// 系统实际生效的后台检测间隔（分钟）；平台下限高于用户所选时以原生为准。
  int? get backgroundIntervalMinutes => _backgroundIntervalMinutes;
  int? _backgroundIntervalMinutes;

  /// 当前设置下是否需要「应用未打开也检测」。
  ///
  /// 只在同时开了系统通知时成立：没开通知时后台检测没有任何可见结果，
  /// 白白消耗电量和系统的后台配额。
  bool get shouldRunInBackground =>
      _enabled && _systemNotification && rssManager.feeds.isNotEmpty;

  /// 自动已读关键词（只读快照）。
  List<String> get autoReadKeywords => List.unmodifiable(_autoReadKeywords);

  /// 标题是否命中自动已读关键词（大小写不敏感的包含匹配）。
  bool matchesAutoRead(String? title) {
    if (title == null || title.isEmpty || _autoReadKeywords.isEmpty) {
      return false;
    }
    final t = title.toLowerCase();
    for (final k in _autoReadKeywords) {
      if (k.isNotEmpty && t.contains(k.toLowerCase())) return true;
    }
    return false;
  }

  /// 设置自动已读关键词（自动去空白、去空项；空列表 = 关闭）。
  Future<void> setAutoReadKeywords(List<String> keywords) async {
    _autoReadKeywords = keywords
        .map((k) => k.trim())
        .where((k) => k.isNotEmpty)
        .toList(growable: false);
    await _saveSettings();
    notifyListeners();
  }

  /// 所有 feed 的状态（只读）。
  Map<String, RssFeedState> get states => Map.unmodifiable(_states);

  /// 某条 feed 的未读数。
  int newCountFor(String feedId) => _states[feedId]?.newCount ?? 0;

  /// 总未读数（所有 feed 之和）。
  int get totalNewCount => _states.values.fold(0, (sum, s) => sum + s.newCount);

  /// 新条目检测回调（由 UI 层订阅以触发 SnackBar / badge）。
  VoidCallback? onNewItemsDetected;

  /// 初始化：加载持久化状态 + 设置 + 若启用则启动定时器。
  Future<void> init() async {
    await _loadStates();
    await _loadSettings();
    await _loadLastCheck();
    // 后台 isolate 只负责跑一次检测：不建定时器、不监听生命周期、不登记调度。
    if (_isBackgroundIsolate) return;
    rssManager.addListener(_onFeedsChanged);
    _feedSignature = _signatureOf(rssManager.feeds);
    if (_backgroundPort.isSupported) {
      _backgroundPort.setRunHandler(_onNativeRun);
      unawaited(_syncBackgroundSchedule());
    }
    if (_enabled) {
      _startTimer();
      _setupBatteryCheck();
      // 打开应用即检查一次（触发条件：打开应用），不等首个周期。
      unawaited(checkAllFeeds(trigger: RssCheckTrigger.startup));
    }
    notifyListeners();
  }

  /// 设置启用状态。
  Future<void> setEnabled(bool value) async {
    _enabled = value;
    if (value) {
      _startTimer();
      _setupBatteryCheck();
    } else {
      _stopTimer();
      await _teardownBatteryCheck();
    }
    await _saveSettings();
    // 等调度登记完成再返回：开关切完，下面显示的后台状态必须已经是新状态。
    await _syncBackgroundSchedule();
    notifyListeners();
  }

  /// 充电时自动检测开关（触发条件：充电）。
  bool _chargeCheck = false;
  bool get chargeCheck => _chargeCheck;

  /// 设置充电时自动检测。
  Future<void> setChargeCheck(bool value) async {
    _chargeCheck = value;
    if (_enabled) {
      if (value) {
        _setupBatteryCheck();
      } else {
        await _teardownBatteryCheck();
      }
    }
    await _saveSettings();
    notifyListeners();
  }

  /// 订阅电池状态：进入充电状态即触发一次全量检测。
  void _setupBatteryCheck() {
    if (!_chargeCheck) return;
    _batterySub ??= Battery().onBatteryStateChanged.listen((BatteryState s) {
      if (s == BatteryState.charging || s == BatteryState.full) {
        unawaited(checkAllFeeds(trigger: RssCheckTrigger.charging));
      }
    });
  }

  Future<void> _teardownBatteryCheck() async {
    await _batterySub?.cancel();
    _batterySub = null;
  }

  /// 设置轮询间隔。
  Future<void> setInterval(RssUpdateInterval value) async {
    _interval = value;
    if (_enabled) {
      _stopTimer();
      _startTimer();
    }
    await _saveSettings();
    await _syncBackgroundSchedule();
    notifyListeners();
  }

  /// 设置是否发送 OS 系统通知（-3）。开启时请求权限（Android 13+）。
  Future<void> setSystemNotification(bool value) async {
    _systemNotification = value;
    if (value) {
      await RssNotificationService.instance.requestPermission();
    }
    await _saveSettings();
    await _syncBackgroundSchedule();
    notifyListeners();
  }

  /// 标记某条 feed 的未读数清零（用户查看后调用）。
  Future<void> markRead(String feedId) async {
    final s = _states[feedId];
    if (s == null || s.newCount == 0) return;
    _states[feedId] = s.copyWith(newCount: 0);
    await _saveStates();
    notifyListeners();
  }

  /// 回到前台：距上次检测已超过一个间隔就补查一次。
  ///
  /// 后台任务会被省电策略推迟甚至跳过，这一步保证「打开应用马上看到最新内容」。
  void onAppResumed() {
    if (_isBackgroundIsolate || !_enabled) return;
    final DateTime? last = _lastCheck?.at;
    final bool overdue =
        last == null || DateTime.now().difference(last) >= _interval.duration;
    if (overdue) {
      unawaited(checkAllFeeds(trigger: RssCheckTrigger.resume));
    }
  }

  /// 立即执行一次检测（忽略定时器）。
  ///
  /// 同一时刻只有一次检测在跑：重复触发（定时器 + 手动 + 系统唤醒叠加）会
  /// 并入正在进行的这一次。后台 isolate 拿不到互斥锁时返回 null（让路）。
  Future<RssCheckResult?> checkAllFeeds({
    RssCheckTrigger trigger = RssCheckTrigger.manual,
    Duration? budget,
  }) {
    final Future<RssCheckResult?>? running = _inflight;
    if (running != null) return running;
    late final Future<RssCheckResult?> future;
    future = _guardedCheck(trigger, budget).whenComplete(() {
      if (identical(_inflight, future)) _inflight = null;
    });
    _inflight = future;
    return future;
  }

  Future<RssCheckResult?> _guardedCheck(
    RssCheckTrigger trigger,
    Duration? budget,
  ) async {
    final RssBackgroundPort port = _backgroundPort;
    bool locked = false;
    if (port.isSupported) {
      // 后台 isolate 是「客」：主 isolate 正在检测（或恰好在冷启动）就让路。
      // 主 isolate 拿不到锁也照常检测——不能让用户点了「立即检测」却没反应。
      locked = await _acquireLock(port);
      if (!locked && _isBackgroundIsolate) return null;
      if (locked && !_isBackgroundIsolate) await _adoptBackgroundWrites();
    }
    try {
      return await _runCheck(trigger, budget);
    } finally {
      if (locked) {
        try {
          await port.releaseLock(token: _lockToken);
        } on Object {
          // 锁在原生侧带过期时间，没释放掉也会自行失效。
        }
      }
    }
  }

  Future<bool> _acquireLock(RssBackgroundPort port) async {
    try {
      // 后台检测有时间预算，不能把预算耗在等锁上。
      return await port.acquireLock(
        token: _lockToken,
        timeoutMs: _isBackgroundIsolate ? 3000 : 30000,
      );
    } on Object {
      // 原生未注册通道（旧安装包 / 桌面端）：按不需要锁处理。
      return false;
    }
  }

  /// 拿到锁之后：若这期间有后台 isolate 写过盘，重读它改过的三份数据。
  ///
  /// 应用冷启动恰好撞上一次后台检测时，本 isolate 的内存副本是旧的，直接
  /// 写回去会覆盖掉对方的结果（同一批文章被再算一次未读、再通知一次）。
  Future<void> _adoptBackgroundWrites() async {
    final RssLastCheck? onDisk = await _readLastCheck();
    if (onDisk == null || onDisk.trigger != RssCheckTrigger.background) return;
    final RssLastCheck? seen = _adoptedBackgroundCheck;
    if (seen != null && !onDisk.at.isAfter(seen.at)) return;
    _adoptedBackgroundCheck = onDisk;
    await _loadStates();
    await rssManager.reload();
    await RssArticleStore.instance.reload();
  }

  Future<RssCheckResult> _runCheck(
    RssCheckTrigger trigger,
    Duration? budget,
  ) async {
    final Stopwatch sw = Stopwatch()..start();
    final DateTime? deadline =
        budget == null ? null : DateTime.now().add(budget);
    final List<RssNewItem> newItems = <RssNewItem>[];
    int failed = 0;
    bool truncated = false;
    final List<RssFeed> feeds = rssManager.feeds;
    for (final feed in feeds) {
      if (deadline != null && DateTime.now().isAfter(deadline)) {
        truncated = true;
        break;
      }
      final _FeedOutcome outcome = await _checkFeed(feed);
      if (outcome.failed) failed++;
      newItems.addAll(outcome.items);
    }
    await _saveStates();

    bool shown = false;
    if (!_isBackgroundIsolate) {
      if (newItems.isNotEmpty) onNewItemsDetected?.call();
      if (_systemNotification && newItems.isNotEmpty) {
        shown = await RssNotificationService.instance.showNewItems(newItems);
      }
    }

    final RssCheckResult result = RssCheckResult(
      trigger: trigger,
      newItems: newItems,
      feedCount: feeds.length,
      failedFeeds: failed,
      truncated: truncated,
      elapsed: sw.elapsed,
      notificationShown: shown,
    );
    _lastCheck = RssLastCheck.of(result);
    if (trigger == RssCheckTrigger.background) {
      _adoptedBackgroundCheck = _lastCheck;
    }
    await _saveLastCheck(_lastCheck!);
    notifyListeners();
    _scheduleFullTextFetch();
    return result;
  }

  // ── 自动抓正文（检测收尾的附带工作） ──────────────────────────────

  /// 一轮检测后自动抓正文的篇数上限：单订阅 / 全部订阅合计。超出的留到
  /// 下一轮，标记一直挂着不会丢。
  static const int kFullTextFetchPerFeed = 10;
  static const int kFullTextFetchPerRound = 40;

  /// 正在跑的那次自动抓正文（同一时刻只跑一个）。
  Future<void>? _fullTextFetch;

  /// 一轮检测收尾：给开着「自动抓取全文」的订阅补抓新文章正文。
  ///
  /// 不占检测互斥锁，也不拖住检测结果——未读数和通知先落地，正文在后面
  /// 慢慢抓（只写文章库）。应用没打开时跑的后台 isolate 不抓：它的引擎在
  /// 交回检测结果时就被销毁，「待抓」标记留在文章库里，等主 isolate 下次
  /// 检测（通常是打开应用那一次）再补。
  void _scheduleFullTextFetch() {
    if (_isBackgroundIsolate || _fullTextFetch != null) return;
    late final Future<void> future;
    future = _fetchPendingFullText().whenComplete(() {
      if (identical(_fullTextFetch, future)) _fullTextFetch = null;
    });
    _fullTextFetch = future;
  }

  Future<void> _fetchPendingFullText() async {
    final RssArticleStore store = RssArticleStore.instance;
    int budget = kFullTextFetchPerRound;
    for (final RssFeed feed in rssManager.feeds) {
      if (budget <= 0) break;
      if (!feed.autoFetchFullText) continue;
      try {
        final ({int fetched, int handled}) result = await store
            .autoFetchPendingFullText(feed.id, limit: kFullTextFetchPerFeed);
        budget -= result.handled;
      } on Object {
        // 正文是附带好处：某个订阅抓不成，不影响其它订阅和已完成的结果。
      }
    }
  }

  /// 测试用：等正在跑的自动抓正文结束（没有在跑则立即返回）。
  @visibleForTesting
  Future<void> debugFlushFullTextFetch() async {
    await _fullTextFetch;
  }

  /// 系统定时唤醒、且主 isolate 还在时由原生回调：在本 isolate 里检测。
  Future<Map<String, Object?>> _onNativeRun(Map<Object?, Object?> args) async {
    if (!shouldRunInBackground) return <String, Object?>{'skipped': 'disabled'};
    final int budgetMs = (args['budgetMs'] as num?)?.toInt() ?? 0;
    final RssCheckResult? result = await checkAllFeeds(
      trigger: RssCheckTrigger.background,
      budget: budgetMs > 0 ? Duration(milliseconds: budgetMs) : null,
    );
    if (result == null) return <String, Object?>{'skipped': 'busy'};
    return result.toNativeMap(
      l10n: await RssNotificationService.instance.l10n(),
      hideContent: RssNotificationService.instance.hideContent,
    );
  }

  /// 检测单条 feed 的新条目。
  ///
  /// 以条目的稳定键（[RssItem.url]，缺失时回退标题）判断新条目，避免标题
  /// 变更/重排导致误判。从列表顶部往下数，遇到第一个已在「已见集合」
  /// 中的键即停止，之前的都算新；若整个列表都是新键（源正常轮换旧条目），
  /// 限制新条目上限，避免每次刷新把全部标为新造成未读刷屏。
  Future<_FeedOutcome> _checkFeed(RssFeed feed) async {
    try {
      final parsed = await rssManager.fetchFeed(feed);
      final items = parsed.items;
      if (items.isEmpty) return const _FeedOutcome(<RssNewItem>[], false);

      // 新内容拉取后写入本地缓存（列表/详情优先读缓存，断网/慢网也能秒开；
      // 详情页手动刷新才绕过缓存重新抓取）。
      try {
        await RssArticleStore.instance.cacheFeed(feed.id, items);
      } on Object {
        // 缓存写入失败不影响本次检测。
      }

      String itemKey(RssItem i) => i.url.isNotEmpty ? i.url : i.title;
      final currentKeys = items.map(itemKey).toList();
      final prevState = _states[feed.id];
      final prevSeen = prevState?.seenKeys ?? const <String>[];

      // 首次记录：不报新条目，仅记录当前已见键集合
      if (prevSeen.isEmpty && prevState?.lastItemTitle == null) {
        _states[feed.id] = RssFeedState(
          lastItemTitle: items.first.title,
          seenKeys: currentKeys,
          lastCheckedAt: DateTime.now().millisecondsSinceEpoch,
          newCount: 0,
        );
        return const _FeedOutcome(<RssNewItem>[], false);
      }

      // 计算新条目：从顶部往下，遇到第一个已见键即停止。
      // 命中自动已读关键词的条目不计入未读，并同步标记文章库已读。
      final prevSeenSet = Set<String>.from(prevSeen);
      final fresh = <RssNewItem>[];
      final freshItems = <RssItem>[];
      for (final item in items) {
        if (prevSeenSet.contains(itemKey(item))) break;
        if (matchesAutoRead(item.title)) {
          await RssArticleStore.instance.markRead(feed.id, item);
          continue;
        }
        fresh.add(RssNewItem(
          feedId: feed.id,
          feedTitle: feed.title,
          title: item.title,
          url: item.url,
        ));
        freshItems.add(item);
      }

      // 防止轮换/全量更新导致未读刷屏：新条目上限为列表长度的一半（至少 1）。
      const int kMaxNewRatio = 2;
      final int cap = (currentKeys.length / kMaxNewRatio).ceil();
      if (fresh.length > cap) {
        fresh.length = cap;
        freshItems.length = cap;
      }

      // 开着「自动抓取全文」的订阅：新文章挂上「待抓正文」，本轮检测收尾时
      // 统一补抓（不在这里抓，检测要先出结果）。标记写不进去只是这次不自动
      // 抓，用户点开时仍会抓。
      if (feed.autoFetchFullText && freshItems.isNotEmpty) {
        try {
          await RssArticleStore.instance
              .markFullTextPending(feed.id, freshItems);
        } on Object {
          // 见上。
        }
      }

      final prevNewCount = prevState?.newCount ?? 0;
      // 合并已见集合（保留上限，避免无限增长）。
      final mergedSeen = <String>{
        ...prevSeenSet,
        ...currentKeys,
      };
      final trimmedSeen =
          mergedSeen.length > 500 ? currentKeys : mergedSeen.toList();

      _states[feed.id] = RssFeedState(
        lastItemTitle: items.first.title,
        seenKeys: trimmedSeen,
        lastCheckedAt: DateTime.now().millisecondsSinceEpoch,
        newCount: prevNewCount + fresh.length,
      );

      return _FeedOutcome(fresh, false);
    } on Object {
      // 网络错误等忽略，下次再试
      return const _FeedOutcome(<RssNewItem>[], true);
    }
  }

  // ── 后台调度 ────────────────────────────────────────────────────

  /// 重新登记后台检测（登记失败后设置页的「重试」入口）。
  Future<void> retryBackgroundSchedule() => _syncBackgroundSchedule();

  static String _signatureOf(List<RssFeed> feeds) =>
      feeds.map((RssFeed f) => f.id).join('\n');

  void _onFeedsChanged() {
    // 订阅源增删才重新登记；抓取回写 etag 之类的通知不算。
    final String next = _signatureOf(rssManager.feeds);
    if (next == _feedSignature) return;
    _feedSignature = next;
    unawaited(_syncBackgroundSchedule());
  }

  /// 让原生调度与当前设置保持一致：需要就登记，不需要就取消。
  Future<void> _syncBackgroundSchedule() async {
    if (_isBackgroundIsolate) return;
    final RssBackgroundPort port = _backgroundPort;
    if (!port.isSupported) {
      _backgroundState = RssBackgroundState.unsupported;
      _backgroundIntervalMinutes = null;
      notifyListeners();
      return;
    }
    if (!shouldRunInBackground) {
      _backgroundState = RssBackgroundState.off;
      _backgroundIntervalMinutes = null;
      _requestedIntervalMinutes = null;
      try {
        await port.cancel();
      } on Object {
        // 原生未注册通道（旧安装包）：维持 off 即可。
      }
      await _saveSettings();
      notifyListeners();
      return;
    }
    final int wanted = _interval.duration.inMinutes;
    try {
      // 设置没变且系统那边还在调度：不要重复登记。WorkManager 的 UPDATE 与
      // 鸿蒙的 startWork 都会把下一次执行时刻往后推，每次冷启动都重登等于
      // 「应用一打开，后台检测就永远等不到点」。
      final Map<String, Object?>? current = await port.status();
      if (current?['scheduled'] == true &&
          _requestedIntervalMinutes == wanted) {
        _backgroundState = RssBackgroundState.scheduled;
        _backgroundIntervalMinutes =
            (current?['intervalMinutes'] as num?)?.toInt() ?? wanted;
        notifyListeners();
        return;
      }
      await port.schedule(intervalMinutes: wanted);
      _requestedIntervalMinutes = wanted;
      await _saveSettings();
      final Map<String, Object?>? status = await port.status();
      _backgroundState = status?['scheduled'] == true
          ? RssBackgroundState.scheduled
          : RssBackgroundState.failed;
      _backgroundIntervalMinutes =
          (status?['intervalMinutes'] as num?)?.toInt() ?? wanted;
    } on Object {
      _backgroundState = RssBackgroundState.failed;
      _backgroundIntervalMinutes = null;
    }
    notifyListeners();
  }

  // ── 定时器 ──────────────────────────────────────────────────────

  void _startTimer() {
    _stopTimer();
    _timer = Timer.periodic(
      _interval.duration,
      (_) => unawaited(checkAllFeeds(trigger: RssCheckTrigger.timer)),
    );
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  // ── 持久化 ──────────────────────────────────────────────────────

  Future<void> _loadStates() async {
    final raw = await _backend.get(_stateKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      _states.clear();
      for (final entry in map.entries) {
        _states[entry.key] =
            RssFeedState.fromJson(entry.value as Map<String, dynamic>);
      }
    } catch (_) {
      // 损坏数据忽略
    }
  }

  Future<void> _saveStates() async {
    final map = <String, dynamic>{};
    for (final entry in _states.entries) {
      map[entry.key] = entry.value.toJson();
    }
    await _backend.set(_stateKey, jsonEncode(map));
  }

  Future<void> _loadSettings() async {
    final raw = await _backend.get(_settingsKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      _enabled = map['enabled'] as bool? ?? false;
      _systemNotification = map['systemNotification'] as bool? ?? false;
      final intervalIndex = map['interval'] as int? ?? 2;
      _interval = RssUpdateInterval.values.elementAtOrNull(intervalIndex) ??
          RssUpdateInterval.hour1;
      _autoReadKeywords =
          (map['autoReadKeywords'] as List<dynamic>? ?? const [])
              .whereType<String>()
              .toList(growable: false);
      _chargeCheck = map['chargeCheck'] as bool? ?? false;
      // 上次登记给原生的间隔：冷启动时据此判断「还用不用再登记一次」。
      _requestedIntervalMinutes =
          (map['backgroundRequestMinutes'] as num?)?.toInt();
    } catch (_) {
      // 损坏数据忽略
    }
  }

  Future<void> _saveSettings() async {
    final map = <String, dynamic>{
      'enabled': _enabled,
      'systemNotification': _systemNotification,
      'interval': _interval.index,
      'autoReadKeywords': _autoReadKeywords,
      'chargeCheck': _chargeCheck,
      'backgroundRequestMinutes': _requestedIntervalMinutes,
    };
    await _backend.set(_settingsKey, jsonEncode(map));
  }

  Future<void> _loadLastCheck() async {
    final RssLastCheck? last = await _readLastCheck();
    _lastCheck = last;
    // 启动时读到的这份若是后台 isolate 写的，内存数据本来就是它写完之后
    // 读的，视为已采纳，免得首次检测再多做一轮重读。
    if (last != null && last.trigger == RssCheckTrigger.background) {
      _adoptedBackgroundCheck = last;
    }
  }

  Future<RssLastCheck?> _readLastCheck() async {
    try {
      final String? raw = await _backend.get(_lastCheckKey);
      if (raw == null || raw.isEmpty) return null;
      return RssLastCheck.fromJson(jsonDecode(raw));
    } on Object {
      return null;
    }
  }

  Future<void> _saveLastCheck(RssLastCheck last) async {
    try {
      await _backend.set(_lastCheckKey, jsonEncode(last.toJson()));
    } on Object {
      // 摘要只用于展示与补查，写失败不影响检测。
    }
  }

  @override
  void dispose() {
    _stopTimer();
    _teardownBatteryCheck();
    rssManager.removeListener(_onFeedsChanged);
    super.dispose();
  }
}
