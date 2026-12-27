/// 插件管理页 —— 统一管理所有已导入的插件（源），支持导入/导出。
library;

import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';

import '../../../core/services/source_repository.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/unified_source_tile.dart';
import '../../sources/presentation/source_export_sheet.dart';
import '../../sources/presentation/source_import_screen.dart';
import '../../sources/presentation/source_mirror_screen.dart';
import '../../../core/widgets/app_glass_bar.dart';
import 'widgets/nex_settings_motion.dart';
import '../../../core/widgets/app_animations.dart';

/// 插件管理主页面（总管理：展示所有类型的源）。
class PluginManagementScreen extends StatefulWidget {
  const PluginManagementScreen({super.key});

  @override
  State<PluginManagementScreen> createState() => _PluginManagementScreenState();
}

class _PluginManagementScreenState extends State<PluginManagementScreen> {
  Future<void> _openImport() async {
    await Navigator.of(context).push(
      NexM3ESettingsPageRoute<void>(builder: (_) => const SourceImportScreen()),
    );
    if (mounted) setState(() {});
  }

  Future<void> _exportPlugins() async {
    // 导出流程（范围选择 + 落盘）抽到共享入口，源管理页顶栏也用同一套。
    await showSourceExportSheet(context);
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final repo = context.watch<SourceRepository>();
    final all = repo.all.where((c) => !repo.isAgeBlocked(c)).toList();

    return AppShrinkTitleScaffold(
      title: Text(l10n.pluginManagement),
      body: all.isEmpty
          ? AppEmptyState(
              icon: Icons.extension_rounded,
              message: l10n.emptySources,
              actionLabel: l10n.addSource,
              onAction: _openImport,
            )
          : Column(
              children: <Widget>[
                // 顶部操作栏
                Padding(
                  padding: const EdgeInsets.all(AppTokens.spaceLg),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _openImport,
                          icon: const Icon(Icons.add_rounded),
                          label: Text(l10n.addSource),
                        ),
                      ),
                      const SizedBox(width: AppTokens.spaceSm),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _exportPlugins,
                          icon: const Icon(Icons.upload_rounded),
                          label: Text(l10n.exportPlugins),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    padding: context.pageInset(AppTokens.spaceMd),
                    itemCount: all.length,
                    itemBuilder: (ctx, i) {
                      final s = all[i];
                      return UnifiedSourceTile(
                        name: s.name,
                        url: s.site.baseUrl,
                        enabled: s.isEnabled,
                        deprecated: s.isDeprecated,
                        ageRating: s.ageRating,
                        deprecatedLabel: l10n.deprecated,
                        mirrorSettingsTooltip: l10n.mirrorSettings,
                        onMirrorSettings: () => Navigator.of(context).push(
                          NexM3ESettingsPageRoute<void>(
                            builder: (_) => SourceMirrorScreen(source: s),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}
