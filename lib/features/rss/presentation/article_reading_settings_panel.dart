/// 文章阅读设置面板（整页）。
///
/// 原先这份设置只存在于文章页底部的弹层里，读文章时才想起来改；现在收进
/// 「设置 → 阅读设置」，文章页不再挂设置入口。内容与原来弹层逐项一致，另加
/// 「切换文章方式」（左右 / 上下滑动切上一篇、下一篇）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:file_picker/file_picker.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';

import '../../../core/article/article_font_loader.dart';
import '../../../core/article/article_reading_preferences.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/reader_tokens.dart';
import '../../../core/utils/app_haptics.dart';
import '../../../core/widgets/app_alert_dialog.dart';
import 'package:nexhub/core/widgets/app_filter_chip.dart';

class ArticleReadingSettingsPanel extends StatelessWidget {
  const ArticleReadingSettingsPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Consumer<ArticleReadingPreferencesNotifier>(
      builder: (
        BuildContext context,
        ArticleReadingPreferencesNotifier notifier,
        Widget? _,
      ) {
        final ArticleReadingPreferences prefs = notifier.prefs;
        return ListView(
          padding: EdgeInsets.fromLTRB(
            AppTokens.spaceLg,
            AppTokens.spaceSm + MediaQuery.paddingOf(context).top,
            AppTokens.spaceLg,
            AppTokens.spaceLg + MediaQuery.paddingOf(context).bottom,
          ),
          children: <Widget>[
            // —— 切换文章方式 ——
            _ArticleSectionHeader(title: l10n.articleSwipeDirection),
            Text(
              l10n.articleSwipeDirectionDesc,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: AppTokens.spaceSm),
            SegmentedButton<int>(
              segments: <ButtonSegment<int>>[
                ButtonSegment<int>(
                  value: 0,
                  label: Text(l10n.articleSwipeHorizontal),
                  icon: const Icon(Icons.swap_horiz_rounded),
                ),
                ButtonSegment<int>(
                  value: 1,
                  label: Text(l10n.articleSwipeVertical),
                  icon: const Icon(Icons.swap_vert_rounded),
                ),
              ],
              selected: <int>{prefs.navAxis},
              onSelectionChanged: (Set<int> s) {
                AppHaptics.selectionClick();
                notifier.setNavAxis(s.first);
              },
            ),
            const Divider(),
            // —— 排版 ——
            _ArticleSectionHeader(title: l10n.articleSecTypography),
            Text(l10n.articleFontSize),
            Row(
              children: <Widget>[
                const Text('A'),
                Expanded(
                  child: Slider(
                    min: 12,
                    max: 24,
                    divisions: 12,
                    value: prefs.fontSize,
                    label: prefs.fontSize.toStringAsFixed(0),
                    onChangeStart: (_) => AppHaptics.light(),
                    onChanged: notifier.setFontSize,
                  ),
                ),
                const Text('A', style: TextStyle(fontSize: 22)),
              ],
            ),
            const SizedBox(height: AppTokens.spaceSm),
            Text(l10n.articleLineHeight),
            Slider(
              min: 1.0,
              max: 2.5,
              divisions: 15,
              value: prefs.lineHeight,
              label: prefs.lineHeight.toStringAsFixed(1),
              onChangeStart: (_) => AppHaptics.light(),
              onChanged: notifier.setLineHeight,
            ),
            const SizedBox(height: AppTokens.spaceSm),
            // 夜间模式已同步应用主题，不再提供独立开关。
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.articleJustify),
              value: prefs.justify,
              onChanged: (bool v) {
                v ? AppHaptics.toggleOn() : AppHaptics.toggleOff();
                notifier.setJustify(v);
              },
            ),
            Text(l10n.articleParagraphSpacing),
            Slider(
              min: 0,
              max: 24,
              divisions: 12,
              value: prefs.paragraphSpacing,
              label: prefs.paragraphSpacing.toStringAsFixed(0),
              onChangeStart: (_) => AppHaptics.light(),
              onChanged: notifier.setParagraphSpacing,
            ),
            const SizedBox(height: AppTokens.spaceSm),
            Text(l10n.articleContentWidth),
            SegmentedButton<int>(
              segments: <ButtonSegment<int>>[
                ButtonSegment<int>(
                  value: 0,
                  label: Text(l10n.articleWidthNarrow),
                ),
                ButtonSegment<int>(
                  value: 1,
                  label: Text(l10n.articleWidthNormal),
                ),
                ButtonSegment<int>(
                  value: 2,
                  label: Text(l10n.articleWidthWide),
                ),
              ],
              selected: <int>{prefs.contentWidthMode},
              onSelectionChanged: (Set<int> s) =>
                  notifier.setContentWidthMode(s.first),
            ),
            const SizedBox(height: AppTokens.spaceSm),
            Text(l10n.articleFontFamily),
            const SizedBox(height: AppTokens.spaceXs),
            SegmentedButton<int>(
              segments: <ButtonSegment<int>>[
                ButtonSegment<int>(
                  value: 0,
                  label: Text(l10n.fontSystem),
                ),
                ButtonSegment<int>(
                  value: 1,
                  label: Text(l10n.fontSerif),
                ),
                ButtonSegment<int>(
                  value: 2,
                  label: Text(l10n.fontMono),
                ),
              ],
              selected: <int>{prefs.fontFamilyMode},
              onSelectionChanged: (Set<int> s) {
                AppHaptics.selectionClick();
                notifier.setFontFamilyMode(s.first);
              },
            ),
            const SizedBox(height: AppTokens.spaceSm),
            Text(l10n.articleLetterSpacing),
            Slider(
              min: -1,
              max: 3,
              divisions: 8,
              value: prefs.letterSpacing,
              label: prefs.letterSpacing.toStringAsFixed(1),
              onChangeStart: (_) => AppHaptics.light(),
              onChanged: notifier.setLetterSpacing,
            ),
            const Divider(),
            // —— 文字样式 ——
            _ArticleSectionHeader(title: l10n.articleSecTextStyle),
            Text(l10n.articleMargin),
            Slider(
              min: 0,
              max: 48,
              divisions: 12,
              value: prefs.margin,
              label: prefs.margin.toStringAsFixed(0),
              onChangeStart: (_) => AppHaptics.light(),
              onChanged: notifier.setMargin,
            ),
            const SizedBox(height: AppTokens.spaceXs),
            Wrap(
              spacing: AppTokens.spaceXs,
              runSpacing: 4,
              children: <Widget>[
                AppFilterChip(
                  multiSelect: true,
                  label: Text(l10n.fontBold),
                  selected: prefs.fontBold,
                  onSelected: notifier.setFontBold,
                ),
                AppFilterChip(
                  multiSelect: true,
                  label: Text(l10n.fontItalic),
                  selected: prefs.fontItalic,
                  onSelected: notifier.setFontItalic,
                ),
                AppFilterChip(
                  multiSelect: true,
                  label: Text(l10n.articleFontUnderline),
                  selected: prefs.fontUnderline,
                  onSelected: notifier.setFontUnderline,
                ),
                if (prefs.fontUnderline)
                  AppFilterChip(
                    multiSelect: true,
                    label: Text(l10n.articleUnderlineDashed),
                    selected: prefs.underlineDashed,
                    onSelected: notifier.setUnderlineDashed,
                  ),
              ],
            ),
            if (prefs.fontUnderline) ...<Widget>[
              const SizedBox(height: AppTokens.spaceSm),
              Text(l10n.articleUnderlineThickness),
              Slider(
                min: 0.5,
                max: 4,
                divisions: 7,
                value: prefs.underlineThickness,
                label: prefs.underlineThickness.toStringAsFixed(1),
                onChangeStart: (_) => AppHaptics.light(),
                onChanged: notifier.setUnderlineThickness,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: _ArticleColorSwatch(color: prefs.underlineColor),
                title: Text(l10n.articleUnderlineColor),
                trailing: const Icon(Icons.palette_rounded),
                onTap: () async {
                  final int? v = await _pickArticleColor(context,
                      title: l10n.articleUnderlineColor);
                  if (v == null || !context.mounted) return;
                  notifier.setUnderlineColor(v == -1 ? null : v);
                },
              ),
            ],
            const Divider(),
            // —— 颜色与背景 ——
            _ArticleSectionHeader(title: l10n.articleSecColor),
            Text(l10n.articleBackground),
            const SizedBox(height: AppTokens.spaceXs),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (int i = 0; i < ReaderTokens.bgPresets.length; i++)
                  InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () {
                      AppHaptics.selectionClick();
                      notifier.setBgPresetIndex(i);
                    },
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: ReaderTokens.bgPresets[i],
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: prefs.bgPresetIndex == i
                              ? Theme.of(context).colorScheme.primary
                              : Colors.grey.shade400,
                          width: prefs.bgPresetIndex == i ? 3 : 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppTokens.spaceXs),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: _ArticleColorSwatch(color: prefs.customBgColor),
              title: Text(l10n.articleTextColor),
              subtitle: Text(l10n.articleBackground),
              trailing: const Icon(Icons.palette_rounded),
              onTap: () async {
                final int? v = await _pickArticleColor(context,
                    title: l10n.articleBackground);
                if (v == null || !context.mounted) return;
                notifier.setCustomBgColor(v == -1 ? null : v);
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: _ArticleColorSwatch(color: prefs.customTextColor),
              title: Text(l10n.articleTextColor),
              trailing: const Icon(Icons.palette_rounded),
              onTap: () async {
                final int? v = await _pickArticleColor(context,
                    title: l10n.articleTextColor);
                if (v == null || !context.mounted) return;
                notifier.setCustomTextColor(v == -1 ? null : v);
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: _ArticleColorSwatch(color: prefs.emphasisColor),
              title: Text(l10n.articleEmphasisColor),
              trailing: const Icon(Icons.palette_rounded),
              onTap: () async {
                final int? v = await _pickArticleColor(context,
                    title: l10n.articleEmphasisColor);
                if (v == null || !context.mounted) return;
                notifier.setEmphasisColor(v == -1 ? null : v);
              },
            ),
            const Divider(),
            // —— 阴影 ——
            _ArticleSectionHeader(title: l10n.articleSecShadow),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.articleShadow),
              value: prefs.shadow,
              onChanged: (bool v) {
                v ? AppHaptics.toggleOn() : AppHaptics.toggleOff();
                notifier.setShadow(v);
              },
            ),
            if (prefs.shadow) ...<Widget>[
              Text(l10n.articleShadowBlur),
              Slider(
                min: 0,
                max: 12,
                divisions: 12,
                value: prefs.shadowBlur,
                label: prefs.shadowBlur.toStringAsFixed(1),
                onChangeStart: (_) => AppHaptics.light(),
                onChanged: notifier.setShadowBlur,
              ),
              Text(l10n.articleShadowOffsetX),
              Slider(
                min: -6,
                max: 6,
                divisions: 12,
                value: prefs.shadowOffsetX,
                label: prefs.shadowOffsetX.toStringAsFixed(0),
                onChangeStart: (_) => AppHaptics.light(),
                onChanged: notifier.setShadowOffsetX,
              ),
              Text(l10n.articleShadowOffsetY),
              Slider(
                min: -6,
                max: 6,
                divisions: 12,
                value: prefs.shadowOffsetY,
                label: prefs.shadowOffsetY.toStringAsFixed(0),
                onChangeStart: (_) => AppHaptics.light(),
                onChanged: notifier.setShadowOffsetY,
              ),
            ],
            const Divider(),
            // —— 字体 ——
            _ArticleSectionHeader(title: l10n.articleSecFont),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.font_download_rounded),
              title: Text(l10n.articleChooseFont),
              subtitle: prefs.customFontPath != null
                  ? Text(
                      prefs.customFontPath!.split(RegExp(r'[/\\]')).last,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    )
                  : null,
              trailing: prefs.customFontPath != null
                  ? IconButton(
                      icon: const Icon(Icons.delete_rounded),
                      tooltip: l10n.articleClearFont,
                      onPressed: () => notifier.setCustomFontPath(null),
                    )
                  : null,
              onTap: () async {
                String? path;
                try {
                  final FilePickerResult? result =
                      await FilePicker.platform.pickFiles(
                    type: FileType.custom,
                    allowedExtensions: <String>['ttf', 'otf'],
                  );
                  path = result?.files.single.path;
                } on Object {
                  path = null;
                }
                if (path == null || !context.mounted) return;
                await ensureArticleFontLoaded(path);
                notifier.setCustomFontPath(path);
              },
            ),
            const Divider(),
            // —— 标题样式 ——
            _ArticleSectionHeader(title: l10n.articleSecTitle),
            Text(l10n.articleTitleScale),
            Slider(
              min: 0.8,
              max: 1.6,
              divisions: 8,
              value: prefs.titleFontScale,
              label: prefs.titleFontScale.toStringAsFixed(2),
              onChangeStart: (_) => AppHaptics.light(),
              onChanged: notifier.setTitleFontScale,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.articleTitleBold),
              value: prefs.titleBold,
              onChanged: (bool v) {
                v ? AppHaptics.toggleOn() : AppHaptics.toggleOff();
                notifier.setTitleBold(v);
              },
            ),
            const SizedBox(height: AppTokens.spaceXs),
            Text(l10n.articleTitleAlign),
            SegmentedButton<int>(
              segments: <ButtonSegment<int>>[
                ButtonSegment<int>(
                  value: 0,
                  label: Text(l10n.alignLeft),
                ),
                ButtonSegment<int>(
                  value: 1,
                  label: Text(l10n.alignCenter),
                ),
                ButtonSegment<int>(
                  value: 2,
                  label: Text(l10n.alignRight),
                ),
              ],
              selected: <int>{prefs.titleAlign},
              onSelectionChanged: (Set<int> s) =>
                  notifier.setTitleAlign(s.first),
            ),
            const SizedBox(height: AppTokens.spaceSm),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: _ArticleColorSwatch(color: prefs.titleColor),
              title: Text(l10n.articleTitleColor),
              trailing: const Icon(Icons.palette_rounded),
              onTap: () async {
                final int? v = await _pickArticleColor(context,
                    title: l10n.articleTitleColor);
                if (v == null || !context.mounted) return;
                notifier.setTitleColor(v == -1 ? null : v);
              },
            ),
          ],
        );
      },
    );
  }
}

/// 颜色选择对话框：返回 `-1`=跟随默认、`>=0`=选中的 ARGB、`null`=取消。
Future<int?> _pickArticleColor(
  BuildContext ctx, {
  required String title,
}) async {
  final AppLocalizations l10n = AppLocalizations.of(ctx);
  const List<int> palette = <int>[
    0xFF000000,
    0xFFFFFFFF,
    0xFF9E9E9E,
    0xFF616161,
    0xFFF44336,
    0xFFE91E63,
    0xFF9C27B0,
    0xFF673AB7,
    0xFF3F51B5,
    0xFF2196F3,
    0xFF03A9F4,
    0xFF00BCD4,
    0xFF009688,
    0xFF4CAF50,
    0xFF8BC34A,
    0xFFFFEB3B,
    0xFFFFC107,
    0xFFFF9800,
    0xFFFF5722,
    0xFF795548,
  ];
  return showDialog<int>(
    context: ctx,
    builder: (BuildContext dctx) => AppAlertDialog(
      title: Text(title),
      content: Wrap(
        spacing: 10,
        runSpacing: 10,
        alignment: WrapAlignment.center,
        children: <Widget>[
          for (final int c in palette)
            InkWell(
              customBorder: const CircleBorder(),
              onTap: () => Navigator.of(dctx).pop(c),
              child: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: Color(c),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Theme.of(dctx).colorScheme.outlineVariant,
                  ),
                ),
              ),
            ),
        ],
      ),
      actions: <Widget>[
        TextButton.icon(
          onPressed: () => Navigator.of(dctx).pop(-1),
          icon: const Icon(Icons.restart_alt_rounded, size: 18),
          label: Text(l10n.colorFollowDefault),
        ),
      ],
    ),
  );
}

/// 颜色选择项的左侧色块：`null`（跟随默认）显示自动图标占位。
class _ArticleColorSwatch extends StatelessWidget {
  final int? color;

  const _ArticleColorSwatch({this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        color: color != null ? Color(color!) : null,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.grey.shade400),
      ),
      child: color == null
          ? const Icon(Icons.brightness_auto_rounded,
              size: 16, color: Colors.grey)
          : null,
    );
  }
}

/// 阅读设置面板的分节标题。
class _ArticleSectionHeader extends StatelessWidget {
  final String title;

  const _ArticleSectionHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: AppTokens.spaceMd),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }
}
