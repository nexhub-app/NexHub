/// 源可用性检测的失败报告面板：按失败原因分组勾选，支持批量禁用 / 删除。
///
/// 只处理「不可用」的源：可达但无结果的源不进面板（它们多半只是关键词不
/// 匹配，规则可能仍然有效，批量清理会误伤）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';

import '../../../core/models/plugin_config.dart';
import '../../../core/services/source_probe_service.dart';
import '../../../core/theme/app_tokens.dart';

/// 面板返回的动作。
enum SourceProbeAction { disable, delete }

class SourceProbeReportAction {
  const SourceProbeReportAction(this.action, this.ids);

  final SourceProbeAction action;

  /// 勾选的源 id（与传入失败列表同序）。
  final List<String> ids;
}

/// 打开失败报告面板。返回 null 表示用户直接关闭（不做任何处理）。
Future<SourceProbeReportAction?> showSourceProbeReportSheet(
  BuildContext context, {
  required SourceProbeSummary summary,
  required List<({PluginConfig source, SourceProbeResult result})> failures,
  bool cancelled = false,
}) {
  return showModalBottomSheet<SourceProbeReportAction>(
    context: context,
    isScrollControlled: true,
    builder: (BuildContext ctx) => SourceProbeReportSheet(
      summary: summary,
      failures: failures,
      cancelled: cancelled,
    ),
  );
}

class SourceProbeReportSheet extends StatefulWidget {
  const SourceProbeReportSheet({
    super.key,
    required this.summary,
    required this.failures,
    this.cancelled = false,
  });

  final SourceProbeSummary summary;
  final List<({PluginConfig source, SourceProbeResult result})> failures;

  /// 本轮被用户中途停止：汇总行标注「已停止」（数字只代表已完成部分）。
  final bool cancelled;

  @override
  State<SourceProbeReportSheet> createState() => _SourceProbeReportSheetState();
}

/// 一个原因分组（标题已本地化）。
class _ReasonGroup {
  _ReasonGroup(this.label, {this.showDetail = true});

  final String label;

  /// 逐项副标题是否展示原始报错文本（超时/验证组的原因已由标题说明）。
  final bool showDetail;

  final List<({PluginConfig source, SourceProbeResult result})> items =
      <({PluginConfig source, SourceProbeResult result})>[];
}

class _SourceProbeReportSheetState extends State<SourceProbeReportSheet> {
  /// 默认不勾选：删除不可恢复，让用户按原因自己挑，避免一键清空。
  final Set<String> _selected = <String>{};

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final List<_ReasonGroup> groups = _groupByReason(l10n);
    final int selectedCount = _selected.length;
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
                AppTokens.spaceXxs,
              ),
              child: Text(
                l10n.sourceProbeReportTitle,
                style: theme.textTheme.titleMedium,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppTokens.spaceLg,
                0,
                AppTokens.spaceLg,
                AppTokens.spaceSm,
              ),
              child: Text(
                widget.cancelled
                    ? '${l10n.sourceProbeReportSummary(
                        widget.summary.ok,
                        widget.summary.empty,
                        widget.summary.failed,
                      )} · ${l10n.sourceProbeStopped}'
                    : l10n.sourceProbeReportSummary(
                        widget.summary.ok,
                        widget.summary.empty,
                        widget.summary.failed,
                      ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: groups.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppTokens.spaceLg,
                        vertical: AppTokens.spaceLg,
                      ),
                      child: Text(
                        l10n.sourceProbeNoFailure,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView(
                      shrinkWrap: true,
                      padding:
                          const EdgeInsets.only(bottom: AppTokens.spaceSm),
                      children: <Widget>[
                        for (final _ReasonGroup group in groups) ...<Widget>[
                          _buildGroupHeader(group),
                          for (final ({
                            PluginConfig source,
                            SourceProbeResult result
                          })
                              entry in group.items)
                            _buildEntryTile(theme, group, entry),
                        ],
                      ],
                    ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppTokens.spaceMd,
                AppTokens.spaceSm,
                AppTokens.spaceMd,
                AppTokens.spaceSm,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(
                    onPressed: selectedCount == 0
                        ? null
                        : () => Navigator.of(context).pop(
                              SourceProbeReportAction(
                                SourceProbeAction.disable,
                                _orderedSelectedIds(groups),
                              ),
                            ),
                    child: Text(l10n.sourceProbeDisableSelected(selectedCount)),
                  ),
                  const SizedBox(width: AppTokens.spaceSm),
                  FilledButton(
                    onPressed: selectedCount == 0
                        ? null
                        : () => Navigator.of(context).pop(
                              SourceProbeReportAction(
                                SourceProbeAction.delete,
                                _orderedSelectedIds(groups),
                              ),
                            ),
                    style: FilledButton.styleFrom(
                      backgroundColor: scheme.error,
                      foregroundColor: scheme.onError,
                      disabledBackgroundColor:
                          scheme.errorContainer.withValues(alpha: 0.5),
                      disabledForegroundColor: scheme.onErrorContainer,
                    ),
                    child: Text(l10n.sourceProbeDeleteSelected(selectedCount)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGroupHeader(_ReasonGroup group) {
    final bool allSelected = group.items
        .every((({PluginConfig source, SourceProbeResult result}) e) =>
            _selected.contains(e.source.id));
    final bool noneSelected = group.items
        .every((({PluginConfig source, SourceProbeResult result}) e) =>
            !_selected.contains(e.source.id));
    // 部分选中用 null 触发三态 indeterminate（tristate 必须为 true）。
    final bool? groupValue =
        allSelected ? true : (noneSelected ? false : null);
    return CheckboxListTile(
      dense: true,
      value: groupValue,
      tristate: true,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(
        '${group.label} · ${group.items.length}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelLarge,
      ),
      // 按当前状态反转，忽略回调值：整组已全选时点击一定清空，其余
      // （含部分选中）一律补齐整组。旧实现用回调值判断，全选态点击传的
      // 值不可靠时会出现「点不掉全选」。
      onChanged: (_) => setState(() {
        if (allSelected) {
          _selected.removeAll(
            group.items.map(
                (({PluginConfig source, SourceProbeResult result}) e) =>
                    e.source.id),
          );
        } else {
          _selected.addAll(
            group.items.map(
                (({PluginConfig source, SourceProbeResult result}) e) =>
                    e.source.id),
          );
        }
      }),
    );
  }

  Widget _buildEntryTile(
    ThemeData theme,
    _ReasonGroup group,
    ({PluginConfig source, SourceProbeResult result}) entry,
  ) {
    final String? msg = entry.result.message;
    final bool hasRawMessage = msg != null && msg.isNotEmpty;
    // 组标题已经说明了原因，逐项只在「其他错误」组里补具体的报错文本。
    final String subtitle = group.showDetail && hasRawMessage
        ? msg
        : entry.source.site.baseUrl;
    return CheckboxListTile(
      dense: true,
      value: _selected.contains(entry.source.id),
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(
        entry.source.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      onChanged: (_) => setState(() {
        // 同上：以当前勾选态为准，点了就是反转，不依赖回调值。
        if (_selected.contains(entry.source.id)) {
          _selected.remove(entry.source.id);
        } else {
          _selected.add(entry.source.id);
        }
      }),
    );
  }

  List<String> _orderedSelectedIds(List<_ReasonGroup> groups) => <String>[
        for (final _ReasonGroup group in groups)
          for (final ({PluginConfig source, SourceProbeResult result}) e
              in group.items)
            if (_selected.contains(e.source.id)) e.source.id,
      ];

  /// 按原因分组：超时、需源站验证排在前面，其余按错误文本归并后排序。
  List<_ReasonGroup> _groupByReason(AppLocalizations l10n) {
    final _ReasonGroup timeout =
        _ReasonGroup(l10n.sourceProbeReasonTimeout, showDetail: false);
    final _ReasonGroup verification =
        _ReasonGroup(l10n.sourceProbeReasonVerification, showDetail: false);
    final Map<String, _ReasonGroup> others = <String, _ReasonGroup>{};
    for (final ({PluginConfig source, SourceProbeResult result}) entry
        in widget.failures) {
      switch (entry.result.message) {
        case 'timeout':
          timeout.items.add(entry);
          break;
        case 'verification':
          verification.items.add(entry);
          break;
        default:
          final String raw = (entry.result.message ?? '').trim();
          final String key =
              raw.isEmpty ? l10n.sourceProbeGroupOther : _ellipsis(raw);
          others.putIfAbsent(key, () => _ReasonGroup(key)).items.add(entry);
          break;
      }
    }
    final List<_ReasonGroup> rest = others.values.toList()
      ..sort((_ReasonGroup a, _ReasonGroup b) => a.label.compareTo(b.label));
    return <_ReasonGroup>[
      if (timeout.items.isNotEmpty) timeout,
      if (verification.items.isNotEmpty) verification,
      ...rest,
    ];
  }

  /// 组标题只用一行：原始报错文本过长时截断（完整文本仍在逐项副标题里）。
  static String _ellipsis(String text) =>
      text.length <= 40 ? text : '${text.substring(0, 40)}…';
}
