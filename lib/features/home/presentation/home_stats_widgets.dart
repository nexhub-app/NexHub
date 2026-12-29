/// 主页「统计」小组件：把统计页的总览 / 活跃 / 节奏 / 趋势拆成独立卡片。
///
/// 数据为**小说 + 媒体 + 漫画三模块叠加**（卡片右上角「全部」标识），
/// 不再按模块切换；监听 [StatsRepository.instance]，阅读 / 播放提交后主页
/// 即时刷新；取数口径统一走 `core/stats/stats_summary.dart`（过滤隐藏源与
/// 年龄限制源）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';

import '../../../core/services/source_repository.dart';
import '../../../core/settings/home_layout_settings.dart';
import '../../../core/stats/stats_models.dart';
import '../../../core/stats/stats_repository.dart';
import '../../../core/stats/stats_summary.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/nex_m3e.dart';
import '../../../core/widgets/app_animations.dart';
import '../../../core/widgets/app_segmented_tabs.dart';
import '../../stats/presentation/trend_chart.dart';

/// 单条指标的展示数据。
typedef _MetricData = ({String value, String label, IconData icon});

/// 统计小组件入口：按 [id] 渲染对应卡片（全部模块合计）。
class HomeStatsSection extends StatelessWidget {
  final HomeSectionId id;

  const HomeStatsSection({super.key, required this.id});

  @override
  Widget build(BuildContext context) {
    final SourceRepository? sources = context.watch<SourceRepository?>();
    // 与页头 / 最近阅读 / 工具栏左右对齐：统计卡必须内缩同一边距，
    // 否则在手机上卡片会贴住屏幕左右边缘铺满，看不到空隙。
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceLg),
      child: ListenableBuilder(
        listenable: StatsRepository.instance,
        builder: (BuildContext context, Widget? _) {
          final AppLocalizations l10n = AppLocalizations.of(context);
          // 小说 / 媒体 / 漫画三模块作品合并统计。
          final List<WorkReadingStats> works = visibleStatsWorks(sources);
          switch (id) {
            case HomeSectionId.statsOverview:
              final r = statsOverviewSum(works);
              return _StatsCard(
                tonal: true,
                icon: Icons.insights_rounded,
                title: l10n.statsSectionOverview,
                child: _MetricsRow(
                  tonal: true,
                  items: <_MetricData>[
                    (
                      value: formatStatsDuration(l10n, r.totalSec),
                      label: l10n.statsTotalDuration,
                      icon: Icons.timer_rounded,
                    ),
                    (
                      value: '${r.works}',
                      label: l10n.statsWorkCount,
                      icon: Icons.menu_book_rounded,
                    ),
                    (
                      value: '${r.sessions}',
                      label: l10n.statsSessionCount,
                      icon: Icons.repeat_rounded,
                    ),
                  ],
                ),
              );
            case HomeSectionId.statsActivity:
              final r = statsActivitySum(StatsRepository.instance, works);
              return _StatsCard(
                icon: Icons.calendar_month_rounded,
                title: l10n.statsSectionActivity,
                child: _MetricsRow(
                  items: <_MetricData>[
                    (
                      value: '${r.days7}',
                      label: l10n.stats7dActive,
                      icon: Icons.calendar_view_week_rounded,
                    ),
                    (
                      value: '${r.days30}',
                      label: l10n.stats30dActive,
                      icon: Icons.calendar_month_rounded,
                    ),
                    (
                      value: '${r.activeDays}',
                      label: l10n.statsActiveDays,
                      icon: Icons.local_fire_department_rounded,
                    ),
                  ],
                ),
              );
            case HomeSectionId.statsPace:
              final r = statsPaceSum(StatsRepository.instance, works);
              return _StatsCard(
                icon: Icons.speed_rounded,
                title: l10n.statsSectionPace,
                child: _MetricsRow(
                  items: <_MetricData>[
                    (
                      value: formatStatsDuration(l10n, r.avgSec),
                      label: l10n.statsAvgSession,
                      icon: Icons.av_timer_rounded,
                    ),
                    (
                      value: formatStatsDuration(l10n, r.maxDailySec),
                      label: l10n.statsMaxDaily,
                      icon: Icons.emoji_events_rounded,
                    ),
                    (
                      value: '${r.streak}',
                      label: l10n.statsStreak,
                      icon: Icons.whatshot_rounded,
                    ),
                  ],
                ),
              );
            case HomeSectionId.statsTrend:
              return const _TrendCard();
            case HomeSectionId.recent:
            case HomeSectionId.tools:
              return const SizedBox.shrink();
          }
        },
      ),
    );
  }
}

/// 统计卡片外壳：标题 + 「全部」标识 + 内容；总览卡用主题渐变强调。
class _StatsCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final Widget child;
  final bool tonal;

  const _StatsCard({
    required this.title,
    required this.icon,
    required this.child,
    this.tonal = false,
  });

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;
    final BorderRadius radius = BorderRadius.circular(NexM3E.radiusExtraLarge);

    final Widget body = Padding(
      padding: const EdgeInsets.fromLTRB(
        AppTokens.spaceLg + 2,
        AppTokens.spaceLg + 2,
        AppTokens.spaceLg,
        AppTokens.spaceLg + 4,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: tonal
                      ? scheme.surface.withValues(alpha: 0.55)
                      : scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(NexM3E.radiusLarge),
                ),
                child: Icon(icon, size: 22, color: scheme.onPrimaryContainer),
              ),
              const SizedBox(width: AppTokens.spaceMd),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                    color: tonal ? scheme.onPrimaryContainer : null,
                  ),
                ),
              ),
              const SizedBox(width: AppTokens.spaceSm),
              _AllBadge(tonal: tonal),
            ],
          ),
          const SizedBox(height: AppTokens.spaceLg),
          child,
        ],
      ),
    );

    if (!tonal) {
      return Material(
        color: AppTheme.cardContainer(scheme),
        shape: RoundedRectangleBorder(borderRadius: radius),
        clipBehavior: Clip.antiAlias,
        child: body,
      );
    }

    return Container(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[scheme.primaryContainer, scheme.tertiaryContainer],
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: scheme.primary.withValues(alpha: 0.18),
            blurRadius: 26,
            spreadRadius: -8,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: body,
    );
  }
}

/// 卡片右上角的「全部」标识：说明数据为小说 / 媒体 / 漫画三模块合计。
class _AllBadge extends StatelessWidget {
  final bool tonal;

  const _AllBadge({required this.tonal});

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.spaceMd,
        vertical: 5,
      ),
      decoration: BoxDecoration(
        color: tonal
            ? scheme.surface.withValues(alpha: 0.55)
            : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(NexM3E.radiusFull),
      ),
      child: Text(
        l10n.statsAll,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: tonal ? scheme.onPrimaryContainer : scheme.onSurface,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }
}

/// 三列指标行。
class _MetricsRow extends StatelessWidget {
  final List<_MetricData> items;
  final bool tonal;

  const _MetricsRow({required this.items, this.tonal = false});

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<Color> accents = <Color>[
      scheme.primary,
      scheme.tertiary,
      scheme.secondary,
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (int i = 0; i < items.length; i++)
          Expanded(
            child: _Metric(
              data: items[i],
              color: tonal ? scheme.onPrimaryContainer : accents[i % 3],
              labelColor: tonal
                  ? scheme.onPrimaryContainer.withValues(alpha: 0.8)
                  : scheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

/// 单个指标：大数字（数值变化时脉冲）+ 图标 + 小标签。
class _Metric extends StatelessWidget {
  final _MetricData data;
  final Color color;
  final Color labelColor;

  const _Metric({
    required this.data,
    required this.color,
    required this.labelColor,
  });

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        AppValuePulse(
          trigger: data.value,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              data.value,
              maxLines: 1,
              style: text.headlineSmall?.copyWith(
                color: color,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Icon(data.icon, size: 18, color: color.withValues(alpha: 0.85)),
        const SizedBox(height: AppTokens.spaceXs),
        Text(
          data.label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: text.bodySmall?.copyWith(
            color: labelColor,
            height: 1.2,
          ),
        ),
      ],
    );
  }
}

/// 趋势卡片：7 / 30 天切换 + 折线图（三模块叠加后的每日总时长）。
class _TrendCard extends StatefulWidget {
  const _TrendCard();

  @override
  State<_TrendCard> createState() => _TrendCardState();
}

class _TrendCardState extends State<_TrendCard> {
  int _days = 30;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final ({List<int> dailySec, DateTime start}) series =
        statsTrendSeries(StatsRepository.instance, _days);
    return _StatsCard(
      icon: Icons.show_chart_rounded,
      title: l10n.statsSectionTrend,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          AppSegmentedTabs<int>(
            selected: <int>{_days},
            onSelectionChanged: (Set<int> s) {
              if (s.isEmpty) return;
              setState(() => _days = s.first);
            },
            segments: <ButtonSegment<int>>[
              ButtonSegment<int>(value: 7, label: Text(l10n.statsTrend7d)),
              ButtonSegment<int>(value: 30, label: Text(l10n.statsTrend30d)),
            ],
          ),
          const SizedBox(height: AppTokens.spaceLg),
          TrendChart(
            dailySec: series.dailySec,
            startDate: series.start,
            lineColor: scheme.primary,
          ),
        ],
      ),
    );
  }
}
