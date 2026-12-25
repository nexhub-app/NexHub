/// 源分组 UI 三件套：分组管理底部面板 / 「移动到分组」对话框 / 分组名输入。
///
/// 版式对齐收藏分组管理面板（[ favorite_group_manage_sheet.dart ]）：
/// 拖条 + titleMedium 标题 + 可拖拽重排的分组列表 + 底部新建按钮。
/// 数据层为 [SourceGroupStore]——分组按模块隔离（scope = mediaBucket 桶），
/// 面板/对话框只看到并只操作传入模块的分组。
library;

import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';

import '../../../core/models/plugin_config.dart';
import '../../../core/services/source_group_store.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/app_haptics.dart';
import '../../../core/widgets/app_alert_dialog.dart';
import '../../../core/widgets/app_animations.dart';

/// 唤起 [scope] 模块的分组管理底部面板（源管理页搜索框旁入口）。
Future<void> showSourceGroupManageSheet(
  BuildContext context,
  SourceType scope,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(AppTokens.radiusLg),
      ),
    ),
    builder: (BuildContext ctx) => _SourceGroupManageSheet(scope: scope),
  );
}

/// 弹出分组名输入对话框（新建 / 重命名共用，重名在 [scope] 模块内校验）。
/// 返回用户确认的合法名称；取消返回 null。
Future<String?> promptSourceGroupName(
  BuildContext context, {
  required String title,
  String? initialName,
  required SourceType scope,
}) {
  final AppLocalizations l10n = AppLocalizations.of(context);
  final SourceGroupStore store = context.read<SourceGroupStore>();
  final TextEditingController controller =
      TextEditingController(text: initialName ?? '');
  String? errorText;

  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        void submit() {
          final String name = controller.text.trim();
          if (name.isEmpty) {
            setState(() => errorText = l10n.groupNameEmpty);
            return;
          }
          final bool duplicate = store
              .groupsFor(scope)
              .any((g) => g.name == name && g.name != initialName);
          if (duplicate) {
            setState(() => errorText = l10n.groupNameDuplicate);
            return;
          }
          Navigator.of(ctx).pop(name);
        }

        return AppAlertDialog(
          title: Text(title),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 20,
            decoration: InputDecoration(
              labelText: l10n.groupName,
              errorText: errorText,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppTokens.radiusMd),
              ),
            ),
            onSubmitted: (_) => submit(),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: submit,
              child: Text(l10n.confirm),
            ),
          ],
        );
      },
    ),
  );
}

/// 弹出「移动到分组」对话框：单选源所属模块内的分组 + 未分组，
/// 底部可就地新建分组。[source] 当前归属直接回显；选中即写入并关闭。
Future<void> showSourceGroupAssignDialog(
  BuildContext context,
  PluginConfig source,
) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => _SourceGroupAssignDialog(
      sourceId: source.id,
      scope: SourceGroupStore.scopeOfSource(source),
    ),
  );
}

class _SourceGroupAssignDialog extends StatelessWidget {
  final String sourceId;
  final SourceType scope;

  const _SourceGroupAssignDialog({
    required this.sourceId,
    required this.scope,
  });

  Future<void> _createAndAssign(BuildContext context) async {
    final AppLocalizations l10n = AppLocalizations.of(context);
    // 跨 async gap 使用，先取引用再弹输入框。
    final SourceGroupStore store = context.read<SourceGroupStore>();
    final String? name = await promptSourceGroupName(
      context,
      title: l10n.newGroup,
      scope: scope,
    );
    if (name == null) return;
    final SourceGroup group = await store.createGroup(name, scope);
    await store.assign(sourceId, group.id);
  }

  /// 选中即写入并关闭（不再二次确认）。
  void _pick(BuildContext context, String? groupId) {
    final SourceGroupStore store = context.read<SourceGroupStore>();
    Navigator.of(context).pop();
    store.assign(sourceId, groupId);
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ThemeData theme = Theme.of(context);
    final SourceGroupStore store = context.watch<SourceGroupStore>();
    final List<SourceGroup> groups = store.groupsFor(scope);
    final String? current = store.groupIdOf(sourceId);

    return AppAlertDialog(
      title: Text(l10n.sourceGroupAssignTitle),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Flexible(
              child: SingleChildScrollView(
                child: RadioGroup<String?>(
                  // null = 未分组；选中即写入并关闭（见 [_pick]）。
                  groupValue: current,
                  onChanged: (String? value) => _pick(context, value),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      RadioListTile<String?>(
                        value: null,
                        dense: true,
                        title: Text(l10n.groupUngrouped),
                      ),
                      for (final SourceGroup g in groups)
                        RadioListTile<String?>(
                          value: g.id,
                          dense: true,
                          title: Text(g.name),
                          secondary: Text(
                            l10n.sourceGroupCount(store.memberCount(g.id)),
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppTokens.spaceXs),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(l10n.newGroup),
                onPressed: () => _createAndAssign(context),
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
      ],
    );
  }
}

/// [scope] 模块的源分组管理底部面板：列出该模块全部分组（可拖拽重排），
/// 重命名 / 删除（二次确认，组内源移回未分组）/ 新建分组。
class _SourceGroupManageSheet extends StatelessWidget {
  final SourceType scope;

  const _SourceGroupManageSheet({required this.scope});

  Future<void> _create(BuildContext context) async {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final SourceGroupStore store = context.read<SourceGroupStore>();
    final String? name = await promptSourceGroupName(
      context,
      title: l10n.newGroup,
      scope: scope,
    );
    if (name == null) return;
    await store.createGroup(name, scope);
  }

  Future<void> _rename(BuildContext context, SourceGroup group) async {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final SourceGroupStore store = context.read<SourceGroupStore>();
    final String? name = await promptSourceGroupName(
      context,
      title: l10n.renameGroup,
      initialName: group.name,
      scope: scope,
    );
    if (name == null || name == group.name) return;
    await store.renameGroup(group.id, name);
  }

  Future<void> _delete(BuildContext context, SourceGroup group) async {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final SourceGroupStore store = context.read<SourceGroupStore>();
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppAlertDialog(
        title: Text(l10n.deleteGroup),
        // 明确告知组内源只是回到未分组，源本身保留。
        content: Text(l10n.sourceGroupDeleteConfirm(group.name)),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (ok == true) await store.deleteGroup(group.id);
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ThemeData theme = Theme.of(context);
    final SourceGroupStore store = context.watch<SourceGroupStore>();
    final List<SourceGroup> groups = store.groupsFor(scope);

    return AppSheetBody(
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppTokens.spaceMd,
            AppTokens.spaceSm,
            AppTokens.spaceMd,
            AppTokens.spaceMd,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: AppTokens.spaceXs),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.onSurfaceVariant
                        .withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: AppTokens.spaceSm),
              Text(l10n.manageGroups, style: theme.textTheme.titleMedium),
              const SizedBox(height: AppTokens.spaceMd),
              if (groups.isEmpty)
                Padding(
                  padding:
                      const EdgeInsets.symmetric(vertical: AppTokens.spaceLg),
                  child: Text(
                    l10n.noGroups,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                Flexible(
                  child: ReorderableListView.builder(
                    shrinkWrap: true,
                    buildDefaultDragHandles: false,
                    onReorderStart: (_) => AppHaptics.thunk(),
                    itemCount: groups.length,
                    onReorderItem: (oldIndex, newIndex) {
                      final List<String> ids =
                          groups.map((g) => g.id).toList();
                      final String moved = ids.removeAt(oldIndex);
                      ids.insert(newIndex, moved);
                      store.reorderGroups(ids);
                    },
                    itemBuilder: (ctx, i) {
                      final SourceGroup g = groups[i];
                      return ListTile(
                        key: ValueKey<String>(g.id),
                        contentPadding: EdgeInsets.zero,
                        leading: ReorderableDragStartListener(
                          index: i,
                          child: const Icon(Icons.drag_handle_rounded),
                        ),
                        title: Text(
                          g.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          l10n.sourceGroupCount(store.memberCount(g.id)),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.edit_rounded),
                              tooltip: l10n.renameGroup,
                              onPressed: () => _rename(context, g),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.delete_rounded),
                              tooltip: l10n.deleteGroup,
                              onPressed: () => _delete(context, g),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              const SizedBox(height: AppTokens.spaceMd),
              FilledButton.icon(
                icon: const Icon(Icons.add_rounded),
                label: Text(l10n.newGroup),
                onPressed: () => _create(context),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
