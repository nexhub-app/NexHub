/// 主页「工具栏」区块：原「浏览」页的五个入口（本地文件 / 网络文件 /
/// 网页爬取 / RSS 订阅 / 嗅探）。
///
/// M3E 设计：一张大圆角卡片承载 3 列「色调图标瓦 + 标签」托盘（手机 3 列、
/// 宽屏 5 列一行），不再使用带描边的小卡片和挤在两行里的副标题；
/// 入口说明保留为长按 / 悬停提示（Tooltip）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';

import '../../../core/navigation/app_page_route.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/nex_m3e.dart';
import '../../../core/widgets/app_animations.dart';
import '../../rss/presentation/rss_feed_list_screen.dart';
import 'browse_local_screen.dart';
import 'browse_network_screen.dart';
import 'browse_sniffer_screen.dart';
import 'browse_web_scrape_screen.dart';
import 'home_section_header.dart';

/// 工具栏入口数据模型。
class _ToolEntry {
  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final Color iconColor;
  final VoidCallback onTap;

  const _ToolEntry({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.iconColor,
    required this.onTap,
  });
}

class HomeToolsSection extends StatelessWidget {
  const HomeToolsSection({super.key});

  void _push(BuildContext context, Widget page) {
    Navigator.of(context).push(
      AppPageRoute<void>(builder: (_) => page),
    );
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;

    final List<_ToolEntry> entries = <_ToolEntry>[
      _ToolEntry(
        icon: Icons.folder_rounded,
        title: l10n.browseLocalFiles,
        subtitle: l10n.browseLocalFilesSubtitle,
        color: scheme.primaryContainer,
        iconColor: scheme.onPrimaryContainer,
        onTap: () => _push(context, const BrowseLocalScreen()),
      ),
      _ToolEntry(
        icon: Icons.cloud_download_rounded,
        title: l10n.browseNetworkFiles,
        subtitle: l10n.browseNetworkFilesSubtitle,
        color: scheme.secondaryContainer,
        iconColor: scheme.onSecondaryContainer,
        onTap: () => _push(context, const BrowseNetworkScreen()),
      ),
      _ToolEntry(
        icon: Icons.travel_explore_rounded,
        title: l10n.browseWebScrape,
        subtitle: l10n.browseWebScrapeSubtitle,
        color: scheme.tertiaryContainer,
        iconColor: scheme.onTertiaryContainer,
        onTap: () => _push(context, const BrowseWebScrapeScreen()),
      ),
      _ToolEntry(
        icon: Icons.rss_feed_rounded,
        title: l10n.browseRss,
        subtitle: l10n.browseRssSubtitle,
        color: scheme.errorContainer,
        iconColor: scheme.onErrorContainer,
        // 浏览页 RSS 显示全局订阅（未绑定模块的订阅源），与设置页入口同源。
        onTap: () => _push(
          context,
          const RssFeedListScreen(moduleType: null),
        ),
      ),
      _ToolEntry(
        icon: Icons.cable_rounded,
        title: l10n.browseSniff,
        subtitle: l10n.browseSniffSubtitle,
        color: scheme.surfaceContainerHighest,
        iconColor: scheme.primary,
        onTap: () => _push(context, const BrowseSnifferScreen()),
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        HomeSectionHeader(icon: Icons.widgets_rounded, title: l10n.homeTools),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceLg),
          child: Material(
            color: AppTheme.cardContainer(scheme),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(NexM3E.radiusExtraLarge),
            ),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(AppTokens.spaceMd),
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  // 手机固定 3 列（两行：3 + 2）；宽屏 5 列一行排开。
                  final int columns = constraints.maxWidth >= 520 ? 5 : 3;
                  return GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    padding: EdgeInsets.zero,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      mainAxisSpacing: AppTokens.spaceXs,
                      crossAxisSpacing: AppTokens.spaceXs,
                      mainAxisExtent: 118,
                    ),
                    itemCount: entries.length,
                    itemBuilder: (BuildContext context, int index) =>
                        _ToolTile(entry: entries[index], index: index),
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 单个工具：大号色调图标瓦 + 居中标签；说明文字放 Tooltip（长按 / 悬停可见）。
class _ToolTile extends StatelessWidget {
  final _ToolEntry entry;
  final int index;

  const _ToolTile({required this.entry, required this.index});

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final BorderRadius radius = BorderRadius.circular(AppTokens.radiusXl);
    return Entrance(
      onceKey: 'home_tool_${entry.title}',
      index: index,
      child: AppHoverLift(
        scale: 1.04,
        lift: 2,
        child: Material(
          color: Colors.transparent,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: entry.onTap,
            customBorder: RoundedRectangleBorder(borderRadius: radius),
            child: Tooltip(
              message: entry.subtitle,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: AppTokens.spaceSm,
                  horizontal: AppTokens.spaceXs,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Container(
                      width: 56,
                      height: 56,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: entry.color,
                        borderRadius: BorderRadius.circular(AppTokens.radiusXl),
                      ),
                      child: Icon(entry.icon, size: 28, color: entry.iconColor),
                    ),
                    const SizedBox(height: AppTokens.spaceSm),
                    Text(
                      entry.title,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.1,
                        height: 1.15,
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
