/// 主页：可自定义的小组件式首页（M3E 风格）。
///
/// 取代原「浏览」页，默认从上到下依次为：
/// 1. **最近阅读** —— 横向滚动，点按直接打开作品详情；
/// 2. **统计小组件** —— 统计页的总览 / 活跃 / 节奏 / 趋势拆成独立卡片，
///    每张卡片可切换模块（小说 / 影视 / 漫画）；
/// 3. **工具栏** —— 原本地文件 / 网络文件 / 网页爬取 / RSS / 嗅探入口，
///    移动端 3 列。
///
/// 顺序与显隐由 [HomeLayoutStore] 持久化：右上角「自定义」打开排序面板，
/// 可拖动调整位置、开关控制显示、一键恢复默认。
library;

import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';

import '../../../core/settings/home_layout_settings.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/nex_m3e.dart';
import '../../../core/widgets/app_animations.dart';
import 'home_recent_section.dart';
import 'home_stats_widgets.dart';
import 'home_tools_section.dart';

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  Widget _buildSection(HomeSectionId id) => switch (id) {
        HomeSectionId.recent => const HomeRecentSection(),
        HomeSectionId.tools => const HomeToolsSection(),
        HomeSectionId.statsOverview ||
        HomeSectionId.statsActivity ||
        HomeSectionId.statsPace ||
        HomeSectionId.statsTrend =>
          HomeStatsSection(id: id),
      };

  Future<void> _openCustomize(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: scheme.surfaceContainerLow,
      shape: NexM3E.sheetShape,
      clipBehavior: Clip.antiAlias,
      builder: (BuildContext context) => const _HomeCustomizeSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: HomeLayoutStore.instance,
      builder: (BuildContext context, Widget? _) {
        final AppLocalizations l10n = AppLocalizations.of(context);
        final MediaQueryData mq = MediaQuery.of(context);
        final double topInset = mq.padding.top + AppTokens.spaceLg;
        final double bottomInset = AppTokens.space2xl + mq.padding.bottom;
        final HomeLayoutSettings layout = HomeLayoutStore.instance.settings;
        final List<HomeSectionId> visible = layout.visibleOrder;

        final List<Widget> slivers = <Widget>[
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                AppTokens.spaceLg,
                topInset,
                AppTokens.spaceLg,
                AppTokens.spaceMd,
              ),
              child: _HomeHeader(
                onCustomize: () => _openCustomize(context),
              ),
            ),
          ),
        ];

        if (visible.isEmpty) {
          slivers.add(
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  AppTokens.spaceLg,
                  AppTokens.spaceSm,
                  AppTokens.spaceLg,
                  bottomInset,
                ),
                child: _EmptyHome(
                  l10n: l10n,
                  onCustomize: () => _openCustomize(context),
                ),
              ),
            ),
          );
        } else {
          final List<Widget> children = <Widget>[];
          for (int i = 0; i < visible.length; i++) {
            final HomeSectionId id = visible[i];
            children.add(
              KeyedSubtree(
                key: ValueKey<HomeSectionId>(id),
                child: Entrance(
                  onceKey: 'home_section_${id.name}',
                  offset: 14,
                  child: _buildSection(id),
                ),
              ),
            );
            if (i < visible.length - 1) {
              children.add(const SizedBox(height: AppTokens.spaceXl));
            }
          }
          slivers.add(
            SliverPadding(
              padding: EdgeInsets.only(bottom: bottomInset),
              sliver: SliverList(
                delegate: SliverChildListDelegate(children),
              ),
            ),
          );
        }

        return Scaffold(
          // 让 HomeScreen 的主题色氛围底 / 背景图从首页内容区透出。
          backgroundColor: Colors.transparent,
          body: CustomScrollView(slivers: slivers),
        );
      },
    );
  }
}

/// 主页页头：大标题 + 胶囊「自定义」按钮。
class _HomeHeader extends StatelessWidget {
  final VoidCallback onCustomize;

  const _HomeHeader({required this.onCustomize});

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final TextTheme text = Theme.of(context).textTheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Expanded(
          child: Text(
            l10n.homeTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.displaySmall?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: -0.8,
            ),
          ),
        ),
        const SizedBox(width: AppTokens.spaceMd),
        FilledButton.tonalIcon(
          onPressed: onCustomize,
          icon: const Icon(Icons.tune_rounded, size: 18),
          label: Text(l10n.homeCustomize),
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceLg),
            minimumSize: const Size(0, 40),
            visualDensity: VisualDensity.compact,
          ),
        ),
      ],
    );
  }
}

/// 所有小组件都被隐藏时的占位引导。
class _EmptyHome extends StatelessWidget {
  final AppLocalizations l10n;
  final VoidCallback onCustomize;

  const _EmptyHome({required this.l10n, required this.onCustomize});

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppTokens.spaceXl),
      decoration: BoxDecoration(
        color: AppTheme.cardContainer(scheme),
        borderRadius: BorderRadius.circular(NexM3E.radiusExtraLarge),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(NexM3E.radiusLarge),
            ),
            child: Icon(
              Icons.widgets_rounded,
              color: scheme.onPrimaryContainer,
            ),
          ),
          const SizedBox(height: AppTokens.spaceLg),
          Text(
            l10n.homeEmptyWidgets,
            textAlign: TextAlign.center,
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: AppTokens.spaceLg),
          FilledButton.tonalIcon(
            onPressed: onCustomize,
            icon: const Icon(Icons.tune_rounded, size: 18),
            label: Text(l10n.homeCustomize),
          ),
        ],
      ),
    );
  }
}

/// 自定义主页面板：拖动排序 + 开关显隐 + 恢复默认。
class _HomeCustomizeSheet extends StatelessWidget {
  const _HomeCustomizeSheet();

  String _title(AppLocalizations l10n, HomeSectionId id) => switch (id) {
        HomeSectionId.recent => l10n.homeRecentReading,
        HomeSectionId.statsOverview => l10n.statsSectionOverview,
        HomeSectionId.statsActivity => l10n.statsSectionActivity,
        HomeSectionId.statsPace => l10n.statsSectionPace,
        HomeSectionId.statsTrend => l10n.statsSectionTrend,
        HomeSectionId.tools => l10n.homeTools,
      };

  String _description(AppLocalizations l10n, HomeSectionId id) =>
      switch (id) {
        HomeSectionId.recent => l10n.homeWidgetRecentDesc,
        HomeSectionId.statsOverview => l10n.homeWidgetOverviewDesc,
        HomeSectionId.statsActivity => l10n.homeWidgetActivityDesc,
        HomeSectionId.statsPace => l10n.homeWidgetPaceDesc,
        HomeSectionId.statsTrend => l10n.homeWidgetTrendDesc,
        HomeSectionId.tools => l10n.homeWidgetToolsDesc,
      };

  IconData _icon(HomeSectionId id) => switch (id) {
        HomeSectionId.recent => Icons.history_rounded,
        HomeSectionId.statsOverview => Icons.insights_rounded,
        HomeSectionId.statsActivity => Icons.calendar_month_rounded,
        HomeSectionId.statsPace => Icons.speed_rounded,
        HomeSectionId.statsTrend => Icons.show_chart_rounded,
        HomeSectionId.tools => Icons.widgets_rounded,
      };

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final TextTheme text = Theme.of(context).textTheme;
    final double sheetHeight = MediaQuery.sizeOf(context).height * 0.72;
    final HomeLayoutStore store = HomeLayoutStore.instance;

    return SizedBox(
      height: sheetHeight,
      child: ListenableBuilder(
        listenable: store,
        builder: (BuildContext context, Widget? _) {
          final HomeLayoutSettings layout = store.settings;
          final ColorScheme scheme = Theme.of(context).colorScheme;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppTokens.spaceXl,
                  0,
                  AppTokens.spaceXl,
                  AppTokens.spaceMd,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      l10n.homeCustomizeTitle,
                      style: text.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                      ),
                    ),
                    const SizedBox(height: AppTokens.spaceXs),
                    Text(
                      l10n.homeCustomizeDesc,
                      style: text.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ReorderableListView.builder(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppTokens.spaceMd,
                  ),
                  buildDefaultDragHandles: false,
                  itemCount: layout.order.length,
                  onReorderItem: (int oldIndex, int newIndex) {
                    // onReorderItem 已按「移除后」修正 newIndex，直接插入即可。
                    final List<HomeSectionId> order =
                        List<HomeSectionId>.of(layout.order);
                    final HomeSectionId moved = order.removeAt(oldIndex);
                    order.insert(newIndex, moved);
                    store.setOrder(order);
                  },
                  itemBuilder: (BuildContext context, int index) {
                    final HomeSectionId id = layout.order[index];
                    final bool visible = layout.isVisible(id);
                    return Padding(
                      key: ValueKey<String>('home_customize_${id.name}'),
                      padding: const EdgeInsets.only(bottom: AppTokens.spaceSm),
                      child: Material(
                        color: scheme.surfaceContainerHigh,
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppTokens.radiusXl),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(
                            AppTokens.spaceMd,
                            AppTokens.spaceSm,
                            AppTokens.spaceXs,
                            AppTokens.spaceSm,
                          ),
                          child: Row(
                            children: <Widget>[
                              Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: visible
                                      ? scheme.primaryContainer
                                      : scheme.surfaceContainerHighest,
                                  borderRadius:
                                      BorderRadius.circular(NexM3E.radiusLarge),
                                ),
                                child: Icon(
                                  _icon(id),
                                  size: 20,
                                  color: visible
                                      ? scheme.onPrimaryContainer
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(width: AppTokens.spaceMd),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      _title(l10n, id),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: text.titleSmall?.copyWith(
                                        fontWeight: FontWeight.w700,
                                        color: visible
                                            ? scheme.onSurface
                                            : scheme.onSurfaceVariant,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      _description(l10n, id),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: text.bodySmall?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Switch(
                                value: visible,
                                onChanged: (bool value) {
                                  store.setVisible(id, value);
                                },
                              ),
                              ReorderableDragStartListener(
                                index: index,
                                child: Padding(
                                  padding: const EdgeInsets.all(
                                    AppTokens.spaceSm,
                                  ),
                                  child: Icon(
                                    Icons.drag_handle_rounded,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppTokens.spaceLg,
                    AppTokens.spaceSm,
                    AppTokens.spaceLg,
                    AppTokens.spaceMd,
                  ),
                  // 用 Wrap 而非 Row：大字号 / 测试字体下两个按钮会自动换行，不溢出。
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: AppTokens.spaceSm,
                    runSpacing: AppTokens.spaceXs,
                    children: <Widget>[
                      TextButton.icon(
                        onPressed: () {
                          store.reset();
                        },
                        icon: const Icon(Icons.restart_alt_rounded, size: 18),
                        label: Text(l10n.restoreDefault),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: Text(l10n.homeCustomizeDone),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
