/// 源导出（共享入口）：插件管理页与源管理页共用。
///
/// 流程：选范围（全部 / 仅启用 / 仅导入）→ 按源管理显示顺序写出 JSON 数组。
/// 鸿蒙走系统「另存为」（目录选择不可用），其余平台选目录写文件。
library;

import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';

import '../../../core/models/plugin_config.dart';
import '../../../core/platform/file_exporter.dart';
import '../../../core/platform/platform_service.dart';
import '../../../core/services/source_repository.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/app_log.dart';
import '../../../core/widgets/app_search_field.dart';

/// 打开源导出流程（范围选择 + 落盘）。调用方自备 ScaffoldMessenger 反馈。
Future<void> showSourceExportSheet(BuildContext context) async {
  final AppLocalizations l10n = AppLocalizations.of(context);
  final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(context);
  final SourceRepository repo = context.read<SourceRepository>();
  // 与源管理页同口径：年龄门槛内可见的源才参与导出。
  final List<PluginConfig> all =
      repo.all.where((PluginConfig c) => !repo.isAgeBlocked(c)).toList();
  if (all.isEmpty) {
    messenger?.showSnackBar(SnackBar(content: Text(l10n.emptySources)));
    return;
  }
  final Set<String> importedIds =
      repo.importedSources.map((PluginConfig c) => c.id).toSet();

  final String? scope = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (BuildContext ctx) => SourceExportScopeSheet(
      total: all.length,
      enabled: all.where((PluginConfig c) => c.isEnabled).length,
      imported: all.where((PluginConfig c) => importedIds.contains(c.id)).length,
    ),
  );
  if (scope == null) return;
  if (!context.mounted) return; // 选范围弹层关闭后的异步间隙防护

  List<PluginConfig> picked;
  if (scope == 'enabled') {
    picked = all.where((PluginConfig c) => c.isEnabled).toList();
  } else if (scope == 'pick') {
    // 选择源：从导入的源中勾选（内置源不参与勾选）。
    final List<PluginConfig> importedSources =
        all.where((PluginConfig c) => importedIds.contains(c.id)).toList();
    final List<String>? ids = await showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext ctx) =>
          SourceExportPickSheet(sources: importedSources),
    );
    if (ids == null || ids.isEmpty) return;
    picked = all
        .where((PluginConfig c) => ids.contains(c.id))
        .toList(); // 顺序沿用源管理显示顺序
  } else {
    picked = all;
  }
  if (picked.isEmpty) {
    messenger?.showSnackBar(
      SnackBar(content: Text(l10n.sourceExportEmptyScope)),
    );
    return;
  }

  // 顺序沿用源管理页显示顺序（含自定义排序），重新导入时按数组顺序入库，
  // 顺序可往返。
  final List<Map<String, dynamic>> exportList =
      picked.map((PluginConfig c) => c.toJson()).toList();
  final String jsonString = jsonEncode(exportList);

  final String stamp = DateTime.now()
      .toIso8601String()
      .replaceAll(':', '-')
      .replaceAll('.', '-');
  final String fileName = 'nexhub_sources_${scope}_$stamp.json';

  // 鸿蒙：目录选择接口不可用，改走系统「另存为」对话框
  // （原生 nexhub/file_export 通道），由用户选择保存位置。
  if (PlatformService.instance.isOHOS) {
    try {
      final String? saved = await FileExporter.saveTextFile(
        fileName: fileName,
        content: jsonString,
      );
      // 用户取消另存为：不提示成功/失败。
      if (saved == null) return;
      messenger?.showSnackBar(SnackBar(content: Text(l10n.exportDataSuccess)));
    } on Object catch (e) {
      AppLog.instance.w('[源导出] 保存失败: $e');
      messenger?.showSnackBar(SnackBar(content: Text(l10n.exportDataFailed)));
    }
    return;
  }

  // 选择导出目录
  final String? dir = await FilePicker.platform.getDirectoryPath();
  if (dir == null) return;
  try {
    final File file = File('$dir/$fileName');
    await file.writeAsString(jsonString);
    messenger?.showSnackBar(SnackBar(content: Text(l10n.exportDataSuccess)));
  } on Object catch (e) {
    AppLog.instance.w('[源导出] 保存失败: $e');
    messenger?.showSnackBar(SnackBar(content: Text(l10n.exportDataFailed)));
  }
}

/// 导出范围选择（全量 / 仅启用 / 仅导入）。
class SourceExportScopeSheet extends StatelessWidget {
  const SourceExportScopeSheet({
    super.key,
    required this.total,
    required this.enabled,
    required this.imported,
  });

  final int total;
  final int enabled;
  final int imported;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ThemeData theme = Theme.of(context);
    final List<(String, String, int)> options = <(String, String, int)>[
      ('all', l10n.sourceExportScopeAll, total),
      ('enabled', l10n.sourceExportScopeEnabled, enabled),
      ('pick', l10n.sourceExportScopePick, imported),
    ];
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppTokens.spaceLg,
                  AppTokens.spaceLg,
                  AppTokens.spaceLg,
                  AppTokens.spaceSm,
                ),
                child: Text(
                  l10n.sourceExportScopeTitle,
                  style: theme.textTheme.titleMedium,
                ),
              ),
              for (final (String value, String label, int count) in options)
                ListTile(
                  title: Text(label),
                  subtitle: Text(
                    value == 'pick'
                        ? l10n.sourceExportScopePickHint
                        : l10n.sourceExportScopeHint(count),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).pop(value),
                ),
              const SizedBox(height: AppTokens.spaceSm),
            ],
          ),
        ),
      ),
    );
  }
}

/// 选择要导出的源：仅列出导入的源，默认全选，确认后回传勾选的 id 列表。
class SourceExportPickSheet extends StatefulWidget {
  const SourceExportPickSheet({super.key, required this.sources});

  /// 可勾选的源（导入的源，年龄门槛内）。
  final List<PluginConfig> sources;

  @override
  State<SourceExportPickSheet> createState() => _SourceExportPickSheetState();
}

class _SourceExportPickSheetState extends State<SourceExportPickSheet> {
  late final Set<String> _selected =
      <String>{for (final PluginConfig s in widget.sources) s.id};

  /// 名称/地址过滤：源多时（几百个书源）没有搜索基本没法用。
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  /// 当前过滤后可见的源（大小写不敏感，匹配名称与地址）。
  List<PluginConfig> get _visible {
    final String q = _query.trim().toLowerCase();
    if (q.isEmpty) return widget.sources;
    return widget.sources
        .where((PluginConfig s) =>
            s.name.toLowerCase().contains(q) ||
            s.site.baseUrl.toLowerCase().contains(q))
        .toList();
  }

  bool get _allVisibleSelected =>
      _visible.isNotEmpty &&
      _visible.every((PluginConfig s) => _selected.contains(s.id));

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ThemeData theme = Theme.of(context);
    final List<PluginConfig> visible = _visible;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppTokens.spaceLg,
                AppTokens.spaceLg,
                AppTokens.spaceLg,
                AppTokens.spaceSm,
              ),
              child: Text(
                l10n.sourceExportPickTitle,
                style: theme.textTheme.titleMedium,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppTokens.spaceLg,
              ),
              child: AppSearchField(
                controller: _searchCtrl,
                hint: l10n.searchSourceHint,
                onChanged: (String v) => setState(() => _query = v),
              ),
            ),
            CheckboxListTile(
              dense: true,
              value: _allVisibleSelected,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(l10n.selectAll),
              onChanged: (bool? v) => setState(() {
                if (v == true) {
                  _selected.addAll(visible.map((PluginConfig s) => s.id));
                } else {
                  _selected
                      .removeAll(visible.map((PluginConfig s) => s.id));
                }
              }),
            ),
            const Divider(height: 1),
            Flexible(
              child: visible.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(AppTokens.spaceLg),
                      child: Text(
                        l10n.emptySearch,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.only(bottom: AppTokens.spaceSm),
                      children: <Widget>[
                        for (final PluginConfig s in visible)
                          CheckboxListTile(
                            dense: true,
                            value: _selected.contains(s.id),
                            controlAffinity: ListTileControlAffinity.leading,
                            title: Text(
                              s.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              s.site.baseUrl,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            onChanged: (bool? v) => setState(() {
                              if (v == true) {
                                _selected.add(s.id);
                              } else {
                                _selected.remove(s.id);
                              }
                            }),
                          ),
                      ],
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppTokens.spaceLg,
                AppTokens.spaceSm,
                AppTokens.spaceLg,
                AppTokens.spaceLg,
              ),
              child: FilledButton(
                onPressed: _selected.isEmpty
                    ? null
                    : () => Navigator.of(context)
                        .pop(List<String>.of(_selected)),
                child: Text(l10n.sourceExportPickConfirm(_selected.length)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
