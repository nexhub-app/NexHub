import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/stats/stats_models.dart';
import 'package:nexhub/core/stats/stats_repository.dart';
import 'package:nexhub/core/stats/stats_summary.dart';

WorkReadingStats _work(
  StatsMediaType type, {
  String id = 'w',
  int durationSec = 0,
  int sessions = 0,
  int lastReadAtMs = 0,
}) {
  return WorkReadingStats(
    workId: id,
    sourceId: 's',
    type: type,
    totalDurationSec: durationSec,
    sessionCount: sessions,
    lastReadAtMs: lastReadAtMs,
  );
}

void main() {
  test('总览：小说 / 媒体 / 漫画三模块叠加', () {
    final r = statsOverviewSum(<WorkReadingStats>[
      _work(StatsMediaType.novel, id: 'n1', durationSec: 120, sessions: 2),
      _work(StatsMediaType.media, id: 'm1', durationSec: 300, sessions: 3),
      _work(StatsMediaType.comic, id: 'c1', durationSec: 60, sessions: 1),
    ]);
    expect(r.totalSec, 480);
    expect(r.works, 3);
    expect(r.sessions, 6);
  });

  test('每日总时长：三模块日聚合相加', () {
    const day = DailyReadingStats(
      day: '2026-12-26',
      totalDurationSec: 999,
      mediaDurationSec: 100,
      comicDurationSec: 40,
      novelDurationSec: 60,
      sessionCount: 5,
    );
    expect(statsTotalDurationOfDay(day), 200);
  });

  test('节奏：平均会话时长按三模块合计（时长 ÷ 会话次数）', () {
    final r = statsPaceSum(StatsRepository.instance, <WorkReadingStats>[
      _work(StatsMediaType.novel, id: 'n1', durationSec: 120, sessions: 2),
      _work(StatsMediaType.media, id: 'm1', durationSec: 300, sessions: 4),
      _work(StatsMediaType.comic, id: 'c1', durationSec: 60, sessions: 0),
    ]);
    expect(r.avgSec, 80); // (120+300+60) / (2+4)
  });

  test('活跃：近 7 天 / 近 30 天按三模块合并后的作品计数', () {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final int old = now - const Duration(days: 60).inMilliseconds;
    final int in10d = now - const Duration(days: 10).inMilliseconds;
    final r = statsActivitySum(StatsRepository.instance, <WorkReadingStats>[
      _work(StatsMediaType.novel, id: 'n1', lastReadAtMs: now),
      _work(StatsMediaType.media, id: 'm1', lastReadAtMs: in10d),
      _work(StatsMediaType.comic, id: 'c1', lastReadAtMs: old),
      _work(StatsMediaType.comic, id: 'c2', lastReadAtMs: now),
    ]);
    expect(r.days7, 2);
    expect(r.days30, 3);
  });
}
