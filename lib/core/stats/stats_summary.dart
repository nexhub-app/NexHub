/// 统计汇总：主页统计小组件的取数口径（小说 / 媒体 / 漫画三模块叠加）。
///
/// 主页把统计页的总览 / 活跃 / 节奏 / 趋势拆成独立小组件，这里集中实现
/// 计算逻辑，并统一：
/// - **三模块叠加**：总时长、作品数、会话次数、活跃、节奏、每日趋势全部
///   按「小说 + 媒体 + 漫画」合计，不再分模块切换；
/// - 过滤隐藏源与年龄限制拦截源的记录（与统计页同一口径，避免把不可见
///   源的阅读时长暴露在主页上）；
/// - 所有读取 Hive box 的调用都带兜底（box 未就绪时返回 0 / 空，不抛异常，
///   保证主页在启动早期或测试环境也能渲染）。
library;

import '../../generated/app_localizations.dart';
import '../services/source_repository.dart';
import 'stats_models.dart';
import 'stats_repository.dart';

/// 把秒数格式化为「h 时 m 分 / m 分 s 秒 / s 秒」（l10n 键承载单位）。
String formatStatsDuration(AppLocalizations l10n, int seconds) {
  if (seconds < 0) seconds = 0;
  if (seconds < 60) return l10n.statsDurSec(seconds);
  final int h = seconds ~/ 3600;
  final int m = (seconds % 3600) ~/ 60;
  final int s = seconds % 60;
  if (h > 0) {
    if (m == 0) return l10n.statsDurHours(h);
    return l10n.statsDurHm(h, m);
  }
  return l10n.statsDurMs(m, s);
}

/// 对用户可见的作品统计 —— 小说 / 媒体 / 漫画三模块合并，按最后阅读时间倒序。
///
/// [sources] 为 null（未注入源的独立预览）时不做源过滤。
List<WorkReadingStats> visibleStatsWorks(SourceRepository? sources) {
  final bool Function(String? sourceId)? hidden =
      sources?.contentHiddenPredicate();
  final List<WorkReadingStats> result = <WorkReadingStats>[];
  for (final StatsMediaType type in StatsMediaType.values) {
    for (final WorkReadingStats s in StatsRepository.instance.statsBy(type)) {
      if (hidden != null && hidden(s.sourceId)) continue;
      result.add(s);
    }
  }
  result.sort(
    (WorkReadingStats a, WorkReadingStats b) =>
        b.lastReadAtMs.compareTo(a.lastReadAtMs),
  );
  return result;
}

/// 某天的总时长（秒）：小说 + 媒体 + 漫画叠加。
int statsTotalDurationOfDay(DailyReadingStats day) =>
    day.mediaDurationSec + day.comicDurationSec + day.novelDurationSec;

/// 总览：总时长（秒）/ 作品数 / 会话次数（三模块合计）。
({int totalSec, int works, int sessions}) statsOverviewSum(
  List<WorkReadingStats> list,
) {
  var totalSec = 0;
  var sessions = 0;
  for (final WorkReadingStats s in list) {
    totalSec += s.totalDurationSec;
    sessions += s.sessionCount;
  }
  return (totalSec: totalSec, works: list.length, sessions: sessions);
}

/// 活跃：近 7 天活跃作品数 / 近 30 天活跃作品数 / 活跃天数（三模块合计）。
///
/// 近 7/30 天按可见列表的 lastReadAtMs 统计；活跃天数来自日聚合，
/// 只要当天任一模块有阅读 / 观看时长即计为活跃。
({int days7, int days30, int activeDays}) statsActivitySum(
  StatsRepository repo,
  List<WorkReadingStats> list,
) {
  final DateTime now = DateTime.now();
  final int cutoff7 =
      now.subtract(const Duration(days: 7)).millisecondsSinceEpoch;
  final int cutoff30 =
      now.subtract(const Duration(days: 30)).millisecondsSinceEpoch;
  var days7 = 0;
  var days30 = 0;
  var minMs = 0;
  for (final WorkReadingStats s in list) {
    if (s.lastReadAtMs >= cutoff30) days30 += 1;
    if (s.lastReadAtMs >= cutoff7) days7 += 1;
    if (s.lastReadAtMs > 0 && (minMs == 0 || s.lastReadAtMs < minMs)) {
      minMs = s.lastReadAtMs;
    }
  }
  var activeDays = 0;
  if (minMs > 0) {
    final DateTime start = DateTime.fromMillisecondsSinceEpoch(minMs);
    for (final DailyReadingStats d in _dailySafe(repo, start, now)) {
      if (statsTotalDurationOfDay(d) > 0) activeDays += 1;
    }
  }
  return (days7: days7, days30: days30, activeDays: activeDays);
}

/// 节奏：平均会话时长（秒）/ 最长单日（秒）/ 当前连续天数（三模块合计）。
({int avgSec, int maxDailySec, int streak}) statsPaceSum(
  StatsRepository repo,
  List<WorkReadingStats> list,
) {
  var totalSec = 0;
  var totalSessions = 0;
  for (final WorkReadingStats s in list) {
    totalSec += s.totalDurationSec;
    totalSessions += s.sessionCount;
  }
  final int avgSec = totalSessions == 0 ? 0 : totalSec ~/ totalSessions;
  final DateTime now = DateTime.now();
  var maxSec = 0;
  for (var m = 1; m <= 12; m++) {
    final DateTime monthStart = DateTime(now.year, m, 1);
    final int monthMax = _safeInt(
      () => repo.monthlyMaxDaily(monthStart, null),
    );
    if (monthMax > maxSec) maxSec = monthMax;
  }
  final int streak = _safeInt(() => repo.currentStreak(null));
  return (avgSec: avgSec, maxDailySec: maxSec, streak: streak);
}

/// 趋势：近 [days] 天每日总时长（秒，三模块叠加）与起始日。
({List<int> dailySec, DateTime start}) statsTrendSeries(
  StatsRepository repo,
  int days,
) {
  final DateTime now = DateTime.now();
  final DateTime today = DateTime(now.year, now.month, now.day);
  final DateTime start = today.subtract(Duration(days: days - 1));
  final List<DailyReadingStats> dailys = _dailySafe(repo, start, today);
  final List<int> secs = <int>[
    for (final DailyReadingStats d in dailys) statsTotalDurationOfDay(d),
  ];
  // 日聚合缺失时仍给足长度，折线图显示为零基线。
  while (secs.length < days) {
    secs.add(0);
  }
  return (dailySec: secs, start: start);
}

List<DailyReadingStats> _dailySafe(
  StatsRepository repo,
  DateTime start,
  DateTime end,
) {
  try {
    return repo.dailyForRange(start, end);
  } on Object {
    return const <DailyReadingStats>[];
  }
}

int _safeInt(int Function() read) {
  try {
    return read();
  } on Object {
    return 0;
  }
}
