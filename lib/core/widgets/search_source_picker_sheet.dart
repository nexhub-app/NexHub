/// 搜索页多选源弹层（M3E 风格）。
///
/// 搜索页不再在页头铺一条源勾选行：改为字段分类左侧的源下拉，点开本弹层
/// 快速勾选参与搜索的源（多选），点「完成」回传勾选集。
library;

import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';

import '../models/plugin_config.dart';
import '../theme/app_tokens.dart';
import '../theme/nex_m3e.dart';
import '../utils/app_haptics.dart';
import 'app_animations.dart';
import 'app_filter_chip.dart';
import 'app_list_tile.dart';
import 'app_search_field.dart';

/// 搜索源弹层的勾选结果。
class SearchSourceSelection {
  const SearchSourceSelection({
    required this.sourceIds,
    required this.mediaServer,
  });

  /// 勾选的源 id 集合。
  final Set<String> sourceIds;

  /// 媒体服务器是否参与搜索（仅媒体类模块有意义）。
  final bool mediaServer;
}

/// 打开搜索源选择弹层：多选 + 搜索 + 全选/全不选，点「完成」返回勾选结果。
///
/// 直接关闭弹层返回 null（视为放弃修改）。
Future<SearchSourceSelection?> showSearchSourcePicker(
  BuildContext context, {
  required List<PluginConfig> sources,
  required Set<String> selectedIds,
  required bool mediaServerSelected,
  required bool showMediaServer,
}) {
  final ColorScheme scheme = Theme.of(context).colorScheme;
  return showModalBottomSheet<SearchSourceSelection>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: scheme.surfaceContainerLow,
    shape: NexM3E.sheetShape,
    clipBehavior: Clip.antiAlias,
    builder: (BuildContext ctx) => _SearchSourcePickerSheet(
      sources: sources,
      selectedIds: selectedIds,
      mediaServerSelected: mediaServerSelected,
      showMediaServer: showMediaServer,
    ),
  );
}

class _SearchSourcePickerSheet extends StatefulWidget {
  const _SearchSourcePickerSheet({
    required this.sources,
    required this.selectedIds,
    required this.mediaServerSelected,
    required this.showMediaServer,
  });

  final List<PluginConfig> sources;
  final Set<String> selectedIds;
  final bool mediaServerSelected;
  final bool showMediaServer;

  @override
  State<_SearchSourcePickerSheet> createState() =>
      _SearchSourcePickerSheetState();
}

class _SearchSourcePickerSheetState extends State<_SearchSourcePickerSheet> {
  late final Set<String> _selected = <String>{...widget.selectedIds};
  late bool _mediaServer = widget.mediaServerSelected;
  String _query = '';

  /// 源站 host（如 `www.example.com`）：与同名源区分，解析失败则不显示。
  String? _hostOf(PluginConfig s) {
    final Uri? uri = Uri.tryParse(s.site.baseUrl);
    final String? host = uri?.host;
    return (host == null || host.isEmpty) ? null : host;
  }

  /// 是否已勾选全部（含媒体服务器）。
  bool get _allSelected =>
      widget.sources.every((s) => _selected.contains(s.id)) &&
      (!widget.showMediaServer || _mediaServer);

  void _selectAll() {
    AppHaptics.selectionClick();
    setState(() {
      _selected
        ..clear()
        ..addAll(widget.sources.map((s) => s.id));
      if (widget.showMediaServer) _mediaServer = true;
    });
  }

  void _deselectAll() {
    AppHaptics.selectionClick();
    setState(() {
      _selected.clear();
      _mediaServer = false;
    });
  }

  void _toggleSource(PluginConfig s) {
    AppHaptics.selectionClick();
    setState(() {
      if (!_selected.remove(s.id)) _selected.add(s.id);
    });
  }

  void _confirm() {
    AppHaptics.tick();
    Navigator.of(context).pop(
      SearchSourceSelection(
        sourceIds: Set<String>.unmodifiable(_selected),
        mediaServer: _mediaServer,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextTheme textTheme = theme.textTheme;
    final double bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final String q = _query.trim().toLowerCase();

    final List<PluginConfig> filtered = q.isEmpty
        ? widget.sources
        : widget.sources
            .where((s) =>
                s.name.toLowerCase().contains(q) ||
                s.id.toLowerCase().contains(q) ||
                (_hostOf(s) ?? '').toLowerCase().contains(q))
            .toList(growable: false);
    final String mediaServerName = l10n.mediaServerSettings;
    final bool showMediaServerItem = widget.showMediaServer &&
        (q.isEmpty || mediaServerName.toLowerCase().contains(q));

    final int total = widget.sources.length + (widget.showMediaServer ? 1 : 0);
    final int selectedCount = _selected.length + (_mediaServer ? 1 : 0);

    final List<Widget> items = <Widget>[
      if (showMediaServerItem) _mediaServerTile(l10n, scheme, textTheme),
      for (final PluginConfig s in filtered) _sourceTile(s, scheme, textTheme),
    ];

    return AppSheetBody(
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.75,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // ── 标题 + 已选计数 ──
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppTokens.spaceLg,
                  0,
                  AppTokens.spaceLg,
                  AppTokens.spaceMd,
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        l10n.sourceExportScopePick,
                        style: textTheme.titleLarge,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: AppTokens.spaceMd),
                    Text(
                      l10n.selectedCount(selectedCount, total),
                      style: textTheme.labelMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              // ── 搜索框（药丸） ──
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppTokens.spaceLg,
                ),
                child: AppSearchField(
                  hint: l10n.searchSourceHint,
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  onChanged: (String v) => setState(() => _query = v),
                ),
              ),
              const SizedBox(height: AppTokens.spaceSm),
              // ── 快捷操作：全选 / 全不选 ──
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppTokens.spaceLg,
                ),
                child: Row(
                  children: <Widget>[
                    AppFilterChip(
                      label: Text(l10n.selectAll),
                      selected: _allSelected,
                      onSelected: (_) => _selectAll(),
                    ),
                    const SizedBox(width: AppTokens.spaceXs),
                    AppFilterChip(
                      label: Text(l10n.deselectAll),
                      selected: selectedCount == 0,
                      onSelected: (_) => _deselectAll(),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppTokens.spaceXs),
              // ── 源列表（M3E 选中态） ──
              Flexible(
                child: items.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: AppTokens.spaceXl,
                        ),
                        child: Text(
                          l10n.noResults,
                          textAlign: TextAlign.center,
                          style: textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppTokens.spaceSm,
                          vertical: AppTokens.spaceXs,
                        ),
                        itemCount: items.length,
                        separatorBuilder: (_, __) =>
                            const SizedBox(height: AppTokens.spaceXs),
                        itemBuilder: (_, int i) => items[i],
                      ),
              ),
              // ── 底部确认 ──
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppTokens.spaceLg,
                    AppTokens.spaceSm,
                    AppTokens.spaceLg,
                    AppTokens.spaceLg,
                  ),
                  child: FilledButton(
                    onPressed: _confirm,
                    child: Text(l10n.doneButton),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _checkIcon(bool selected, ColorScheme scheme) => Icon(
        selected
            ? Icons.check_circle_rounded
            : Icons.radio_button_unchecked_rounded,
        color: selected ? scheme.primary : scheme.onSurfaceVariant,
      );

  Widget _sourceTile(
    PluginConfig s,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    final bool selected = _selected.contains(s.id);
    final String? host = _hostOf(s);
    return AppListTile(
      selected: selected,
      leading: CircleAvatar(
        backgroundColor: selected ? scheme.primary : scheme.primaryContainer,
        foregroundColor:
            selected ? scheme.onPrimary : scheme.onPrimaryContainer,
        child: Text(
          s.name.isNotEmpty ? s.name[0].toUpperCase() : '?',
          style: textTheme.titleMedium?.copyWith(
            color: selected ? scheme.onPrimary : scheme.onPrimaryContainer,
          ),
        ),
      ),
      title: Text(
        s.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: host == null
          ? null
          : Text(host, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: _checkIcon(selected, scheme),
      onTap: () => _toggleSource(s),
    );
  }

  Widget _mediaServerTile(
    AppLocalizations l10n,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    final bool selected = _mediaServer;
    return AppListTile(
      selected: selected,
      leading: CircleAvatar(
        backgroundColor: selected ? scheme.primary : scheme.primaryContainer,
        foregroundColor:
            selected ? scheme.onPrimary : scheme.onPrimaryContainer,
        child: Icon(
          Icons.dns_rounded,
          color: selected ? scheme.onPrimary : scheme.onPrimaryContainer,
        ),
      ),
      title: Text(
        l10n.mediaServerSettings,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        l10n.mediaServerSettingsSubtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: _checkIcon(selected, scheme),
      onTap: () {
        AppHaptics.selectionClick();
        setState(() => _mediaServer = !_mediaServer);
      },
    );
  }
}
