/// 主页「最近阅读」区块：横向滚动展示最近打开过的作品，点按直接跳转详情。
///
/// 取数走 [HomeWidgetEntries.continueCandidates]（与桌面卡片「继续观看」
/// 同一口径）：过滤隐藏源 / 年龄限制拦截源 / 媒体服务器条目，按浏览时间倒序；
/// 点按经 [AppNavigator.openContentDetail] 打开（宽屏自动落入右侧详情栏）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';

import '../../../core/history/history_manager.dart';
import '../../../core/home_widget/home_widget_entries.dart';
import '../../../core/navigation/app_navigator.dart';
import '../../../core/services/source_repository.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/nex_m3e.dart';
import '../../../core/widgets/app_animations.dart';
import '../../../core/widgets/app_cover_image.dart';
import '../../../core/widgets/progress_card.dart' show formatRelativeTime;
import 'home_section_header.dart';

/// 最近阅读最多展示的条目数。
const int kHomeRecentLimit = 20;

// 封面固定 112×160（与网格/其它横排卡片同尺寸），卡片宽 = 封面 + 左右内边距 10×2。
const double _kRecentCardWidth = 132;
const double _kRecentCoverHeight = 160;
const double _kRecentListHeight = 226;

class HomeRecentSection extends StatelessWidget {
  const HomeRecentSection({super.key});

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final HistoryManager? history = context.watch<HistoryManager?>();
    final SourceRepository? sources = context.watch<SourceRepository?>();
    final List<HistoryEntry> items = (history == null || sources == null)
        ? const <HistoryEntry>[]
        : HomeWidgetEntries.continueCandidates(history, sources)
            .take(kHomeRecentLimit)
            .toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        HomeSectionHeader(
          icon: Icons.history_rounded,
          title: l10n.homeRecentReading,
        ),
        if (items.isEmpty)
          // 空态也保留与正常横排卡片行相同的高度占位，不塌陷。
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceLg),
            child: SizedBox(
              height: _kRecentListHeight,
              child: Center(child: _RecentEmpty(l10n: l10n)),
            ),
          )
        else
          SizedBox(
            height: _kRecentListHeight,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(
                horizontal: AppTokens.spaceLg,
              ),
              itemCount: items.length,
              separatorBuilder: (BuildContext context, int index) =>
                  const SizedBox(width: AppTokens.spaceMd),
              itemBuilder: (BuildContext context, int index) => _RecentCard(
                entry: items[index],
                index: index,
              ),
            ),
          ),
      ],
    );
  }
}

/// 单张最近阅读卡：封面 + 标题 + 最近章节（无章节时显示相对时间）。
class _RecentCard extends StatelessWidget {
  final HistoryEntry entry;
  final int index;

  const _RecentCard({required this.entry, required this.index});

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;
    final String name = entry.title.trim().isEmpty ? entry.id : entry.title;
    final String? localCover = entry.localCoverPath;
    final String cover = (localCover != null && localCover.isNotEmpty)
        ? localCover
        : (entry.coverUrl ?? '');
    final String? chapter = entry.lastChapter?.trim();
    final String subtitle;
    if (chapter != null && chapter.isNotEmpty) {
      subtitle = chapter;
    } else if (entry.viewedAt > 0) {
      subtitle = formatRelativeTime(
        l10n,
        DateTime.fromMillisecondsSinceEpoch(entry.viewedAt),
      );
    } else {
      subtitle = '';
    }
    final BorderRadius radius =
        BorderRadius.circular(NexM3E.radiusExtraLarge);

    return SizedBox(
      width: _kRecentCardWidth,
      child: Entrance(
        onceKey: 'home_recent_${entry.sourceType.apiName}_${entry.id}',
        index: index,
        child: AppHoverLift(
          child: Material(
            color: AppTheme.cardContainer(scheme),
            shape: RoundedRectangleBorder(borderRadius: radius),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => AppNavigator.openContentDetail(
                context,
                item: entry.toMediaItem(),
              ),
              customBorder: RoundedRectangleBorder(borderRadius: radius),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    AppCoverImage(
                      coverUrl: cover,
                      title: name,
                      width: double.infinity,
                      height: _kRecentCoverHeight,
                      radius: NexM3E.radiusLarge,
                    ),
                    const SizedBox(height: AppTokens.spaceSm),
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.1,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 空态：还没有任何阅读记录。
class _RecentEmpty extends StatelessWidget {
  final AppLocalizations l10n;

  const _RecentEmpty({required this.l10n});

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppTokens.spaceLg),
      decoration: BoxDecoration(
        color: AppTheme.cardContainer(scheme),
        borderRadius: BorderRadius.circular(NexM3E.radiusExtraLarge),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(NexM3E.radiusLarge),
            ),
            child: Icon(
              Icons.history_rounded,
              color: scheme.onPrimaryContainer,
            ),
          ),
          const SizedBox(width: AppTokens.spaceMd),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  l10n.homeRecentEmpty,
                  style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(
                  l10n.homeRecentEmptyHint,
                  style: text.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
