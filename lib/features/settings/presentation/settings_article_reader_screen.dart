/// 文章阅读设置页（全局）。
///
/// 目前只放「切换文章方式」：在文章详情页左右 / 上下滑动切换上一篇、下一篇。
/// 排版类设置仍在文章页顶部的「阅读设置」弹层里（随读随调更顺手），这里只
/// 放需要提前定好、进文章前就想改的项。
library;

import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';

import '../../../core/article/article_reading_preferences.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/app_haptics.dart';
import '../../../core/widgets/app_glass_bar.dart';
import './widgets/settings_widgets.dart';

class SettingsArticleReaderScreen extends StatelessWidget {
  const SettingsArticleReaderScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final ArticleReadingPreferences prefs =
        context.watch<ArticleReadingPreferencesNotifier>().prefs;
    final bool vertical = prefs.verticalNav;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.articleReadingSettings)),
      body: ListView(
        padding: context.pageInset(AppTokens.spaceLg),
        children: <Widget>[
          SettingsGroup(
            header: l10n.articleReadingSettings,
            children: <Widget>[
              SettingsTile(
                icon: vertical
                    ? Icons.swap_vert_rounded
                    : Icons.swap_horiz_rounded,
                title: l10n.articleSwipeDirection,
                subtitle: l10n.articleSwipeDirectionDesc,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      vertical
                          ? l10n.articleSwipeVertical
                          : l10n.articleSwipeHorizontal,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                    const Icon(Icons.chevron_right_rounded, size: 18),
                  ],
                ),
                onTap: () => _pickDirection(context, vertical),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _pickDirection(BuildContext context, bool vertical) {
    final l10n = AppLocalizations.of(context);
    final ArticleReadingPreferencesNotifier notifier =
        context.read<ArticleReadingPreferencesNotifier>();
    showDialog<void>(
      context: context,
      builder: (BuildContext ctx) => SimpleDialog(
        title: Text(l10n.articleSwipeDirection),
        children: <Widget>[
          for (final MapEntry<bool, String> option
              in <MapEntry<bool, String>>[
            MapEntry<bool, String>(false, l10n.articleSwipeHorizontal),
            MapEntry<bool, String>(true, l10n.articleSwipeVertical),
          ])
            SimpleDialogOption(
              onPressed: () {
                AppHaptics.selectionClick();
                notifier.setNavAxis(option.key ? 1 : 0);
                Navigator.pop(ctx);
              },
              child: Row(
                children: <Widget>[
                  if (vertical == option.key)
                    Icon(
                      Icons.check_rounded,
                      color: Theme.of(ctx).colorScheme.primary,
                    )
                  else
                    const SizedBox(width: AppTokens.spaceXl),
                  const SizedBox(width: AppTokens.spaceSm),
                  Icon(
                    option.key
                        ? Icons.swap_vert_rounded
                        : Icons.swap_horiz_rounded,
                    size: 18,
                  ),
                  const SizedBox(width: AppTokens.spaceSm),
                  Text(option.value),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
