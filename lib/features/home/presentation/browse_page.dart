/// 浏览首页：图文宫格式布局，提供五大入口（本地文件、网络文件、网页爬取、嗅探、RSS 订阅）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';

import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/nex_m3e.dart';
import '../../../core/theme/nex_surface_scope.dart';
import '../../../core/widgets/app_animations.dart';
import '../../../core/widgets/app_chrome.dart';

import 'browse_local_screen.dart';
import 'browse_network_screen.dart';
import 'browse_sniffer_screen.dart';
import 'browse_web_scrape_screen.dart';
import '../../rss/presentation/rss_feed_list_screen.dart';
import 'package:nexhub/core/navigation/app_page_route.dart';

/// 浏览页入口项数据模型。
class _BrowseEntry {
  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final Color iconColor;
  final VoidCallback onTap;

  const _BrowseEntry({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.iconColor,
    required this.onTap,
  });
}

/// 宫格卡片：上方图标 + 背景色，下方标题与副标题。
class _BrowseGridCard extends StatelessWidget {
  final _BrowseEntry entry;
  const _BrowseGridCard({required this.entry});

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AppTokens.radiusMd),
      clipBehavior: Clip.antiAlias,
      elevation: 0,
      child: InkWell(
        onTap: entry.onTap,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // 上半部：图标 + 背景色
            Expanded(
              child: Container(
                color: entry.color,
                alignment: Alignment.center,
                child: Icon(entry.icon, size: 40, color: entry.iconColor),
              ),
            ),
            // 下半部：标题 + 副标题（固定高度，居中对齐）
            SizedBox(
              height: 56,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppTokens.spaceSm,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.max,
                  children: <Widget>[
                    Text(
                      entry.title,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: AppTokens.spaceXs),
                    Text(
                      entry.subtitle,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Expressive 首页 Hero：大圆角主题色渐变 + 超大标题 + 装饰图形。
class _BrowseHero extends StatelessWidget {
  final String title;
  final String tagline;
  final String brand;

  const _BrowseHero({
    required this.title,
    required this.tagline,
    required this.brand,
  });

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;
    return Container(
      height: 196,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(NexM3E.radiusExtraLarge),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            scheme.primaryContainer,
            scheme.tertiaryContainer,
          ],
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: scheme.primary.withValues(alpha: 0.22),
            blurRadius: 30,
            spreadRadius: -6,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: Stack(
        children: <Widget>[
          Positioned(
            right: -30,
            top: -34,
            child: Container(
              width: 156,
              height: 156,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: scheme.primary.withValues(alpha: 0.18),
              ),
            ),
          ),
          Positioned(
            right: 28,
            bottom: -34,
            child: Container(
              width: 112,
              height: 112,
              decoration: BoxDecoration(
                color: scheme.tertiary.withValues(alpha: 0.24),
                borderRadius: BorderRadius.circular(40),
              ),
            ),
          ),
          Positioned(
            right: 34,
            top: 30,
            child: Icon(
              Icons.auto_awesome_rounded,
              size: 44,
              color: scheme.onTertiaryContainer.withValues(alpha: 0.55),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(AppTokens.spaceLg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppTokens.spaceMd,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.surface.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(NexM3E.radiusFull),
                  ),
                  child: Text(
                    brand,
                    style: text.labelMedium?.copyWith(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.4,
                    ),
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.displaySmall?.copyWith(
                        color: scheme.onPrimaryContainer,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.8,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      tagline,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyMedium?.copyWith(
                        color:
                            scheme.onPrimaryContainer.withValues(alpha: 0.82),
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Expressive 入口卡片：28 圆角、胶囊图标底座、加粗标题。
class _ExpressiveBrowseCard extends StatelessWidget {
  final _BrowseEntry entry;

  const _ExpressiveBrowseCard({required this.entry});

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;
    final BorderRadius radius = BorderRadius.circular(NexM3E.radiusExtraLarge);
    return Material(
      color: scheme.surfaceContainerHigh.withValues(alpha: 0.86),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: entry.onTap,
        borderRadius: radius,
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.spaceMd),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: <Widget>[
                  Container(
                    width: 54,
                    height: 54,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: entry.color,
                      borderRadius: BorderRadius.circular(NexM3E.radiusLarge),
                    ),
                    child: Icon(
                      entry.icon,
                      size: 28,
                      color: entry.iconColor,
                    ),
                  ),
                  Icon(
                    Icons.arrow_outward_rounded,
                    size: 20,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
                  ),
                ],
              ),
              const Spacer(),
              Text(
                entry.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                entry.subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 浏览页面：图文宫格式布局，无 AppBar 操作按钮。
class BrowsePage extends StatelessWidget {
  const BrowsePage({super.key});

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;

    final List<_BrowseEntry> entries = <_BrowseEntry>[
      _BrowseEntry(
        icon: Icons.folder_rounded,
        title: l10n.browseLocalFiles,
        subtitle: l10n.browseLocalFilesSubtitle,
        color: scheme.primaryContainer,
        iconColor: scheme.onPrimaryContainer,
        onTap: () => Navigator.of(context).push(
          AppPageRoute<void>(
            builder: (_) => const BrowseLocalScreen(),
          ),
        ),
      ),
      _BrowseEntry(
        icon: Icons.cloud_download_rounded,
        title: l10n.browseNetworkFiles,
        subtitle: l10n.browseNetworkFilesSubtitle,
        color: scheme.secondaryContainer,
        iconColor: scheme.onSecondaryContainer,
        onTap: () => Navigator.of(context).push(
          AppPageRoute<void>(
            builder: (_) => const BrowseNetworkScreen(),
          ),
        ),
      ),
      _BrowseEntry(
        icon: Icons.travel_explore_rounded,
        title: l10n.browseWebScrape,
        subtitle: l10n.browseWebScrapeSubtitle,
        color: scheme.tertiaryContainer,
        iconColor: scheme.onTertiaryContainer,
        onTap: () => Navigator.of(context).push(
          AppPageRoute<void>(
            builder: (_) => const BrowseWebScrapeScreen(),
          ),
        ),
      ),
      _BrowseEntry(
        icon: Icons.rss_feed_rounded,
        title: l10n.browseRss,
        subtitle: l10n.browseRssSubtitle,
        color: scheme.errorContainer,
        iconColor: scheme.onErrorContainer,
        onTap: () => Navigator.of(context).push(
          AppPageRoute<void>(
            // 浏览页 RSS 显示全局订阅（未绑定模块的订阅源），
            // 与设置页「RSS 订阅」入口同源。
            builder: (_) => const RssFeedListScreen(moduleType: null),
          ),
        ),
      ),
      _BrowseEntry(
        icon: Icons.cable_rounded,
        title: l10n.browseSniff,
        subtitle: l10n.browseSniffSubtitle,
        color: scheme.secondaryContainer,
        iconColor: scheme.onSecondaryContainer,
        onTap: () => Navigator.of(context).push(
          AppPageRoute<void>(
            builder: (_) => const BrowseSnifferScreen(),
          ),
        ),
      ),
    ];

    final bool expressive = NexSurfaceScope.isExpressive(context);
    if (expressive) {
      final double bottomInset =
          AppTokens.spaceXl + MediaQuery.paddingOf(context).bottom;
      return Scaffold(
        // 让 HomeScreen 的主题色氛围底从首页内容区透出。
        backgroundColor: Colors.transparent,
        body: CustomScrollView(
          slivers: <Widget>[
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(
                AppTokens.spaceLg,
                AppTokens.spaceLg,
                AppTokens.spaceLg,
                AppTokens.spaceSm,
              ),
              sliver: SliverToBoxAdapter(
                child: Entrance(
                  onceKey: 'browse-expressive-hero',
                  offset: 12,
                  child: _BrowseHero(
                    title: l10n.browsePageTitle,
                    tagline: l10n.settingsTagline,
                    brand: l10n.appTitle,
                  ),
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                AppTokens.spaceLg,
                AppTokens.spaceSm,
                AppTokens.spaceLg,
                bottomInset,
              ),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 240,
                  mainAxisExtent: 184,
                  mainAxisSpacing: AppTokens.spaceSm,
                  crossAxisSpacing: AppTokens.spaceSm,
                ),
                delegate: SliverChildBuilderDelegate(
                  (BuildContext context, int index) => Entrance(
                    onceKey: entries[index].title,
                    delay: Duration(milliseconds: 60 * index),
                    offset: 14,
                    fromScale: 0.96,
                    child: AppHoverLift(
                      child: _ExpressiveBrowseCard(entry: entries[index]),
                    ),
                  ),
                  childCount: entries.length,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppTopBar(
        title: Text(l10n.browsePageTitle),
      ),
      body: GridView.builder(
        // 移动端保留底部避让，收尾卡片能滚出玻璃底栏遮挡区。
        padding: EdgeInsets.fromLTRB(
          AppTokens.spaceSm,
          AppTokens.spaceSm,
          AppTokens.spaceSm,
          AppTokens.spaceSm + MediaQuery.paddingOf(context).bottom,
        ),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 160,
          childAspectRatio: 0.95,
          mainAxisSpacing: AppTokens.spaceSm,
          crossAxisSpacing: AppTokens.spaceSm,
        ),
        itemCount: entries.length,
        itemBuilder: (context, index) => Entrance(
          // 四宫格依次错峰入场（每次 60ms），形成灵动瀑布感。
          onceKey: entries[index].title,
          delay: Duration(milliseconds: 60 * index),
          offset: 14,
          fromScale: 0.96,
          // 桌面端鼠标悬停时轻轻放大上浮（触摸屏不触发）。
          child: AppHoverLift(child: _BrowseGridCard(entry: entries[index])),
        ),
      ),
    );
  }
}
