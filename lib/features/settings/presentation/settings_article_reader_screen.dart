/// 文章阅读设置页（全局）。
///
/// 原先这些设置只在文章页底部的弹层里，得先打开一篇文章才改得到；现在统一
/// 收进设置页，文章页不再挂设置入口。面板实现见
/// [ArticleReadingSettingsPanel]（与文章正文渲染共用同一份偏好）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';

import '../../rss/presentation/article_reading_settings_panel.dart';
import '../../../core/widgets/app_animations.dart';

class SettingsArticleReaderScreen extends StatelessWidget {
  const SettingsArticleReaderScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AppShrinkTitleScaffold(
      title: Text(l10n.rssArticleReadingSettings),
      body: const ArticleReadingSettingsPanel(),
    );
  }
}
