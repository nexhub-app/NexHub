/// 备份内容分类选择器（导入/导出与云同步共用）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';

import '../../core/services/backup_archive.dart';
import '../../core/utils/app_haptics.dart';

/// 分类 → 本地化标签。
String backupCategoryLabel(AppLocalizations l10n, BackupCategory c) {
  switch (c) {
    case BackupCategory.source:
      return l10n.backupCategorySource;
    case BackupCategory.bookmark:
      return l10n.backupCategoryBookmark;
    case BackupCategory.progress:
      return l10n.backupCategoryProgress;
    case BackupCategory.settings:
      return l10n.backupCategorySettings;
    case BackupCategory.download:
      return l10n.backupCategoryDownload;
    case BackupCategory.danmaku:
      return l10n.backupCategoryDanmaku;
    case BackupCategory.other:
      return l10n.backupCategoryOther;
  }
}

/// 分类勾选之后追加的可选项。
///
/// 不是数据分类，而是「随备份一起执行的同步动作」（云同步页的划线笔记 /
/// 小说导出上传），所以不进 [BackupCategory]，由调用方按需提供；状态归
/// 调用方持久化，这里只负责勾选外观与「全选 / 全不选」联动。
class BackupExtraOption {
  final String title;
  final String? subtitle;
  final bool selected;
  final ValueChanged<bool> onChanged;

  /// 勾选行的 key（设置搜索定位锚点用）。
  final Key? tileKey;

  const BackupExtraOption({
    required this.title,
    this.subtitle,
    required this.selected,
    required this.onChanged,
    this.tileKey,
  });
}

/// 备份分类多选组件。
class BackupCategorySelector extends StatelessWidget {
  final Set<BackupCategory> selected;
  final ValueChanged<Set<BackupCategory>> onChanged;
  final bool showHeader;

  /// 追加在分类之后的可选项（见 [BackupExtraOption]）。
  final List<BackupExtraOption> extraOptions;

  /// 整组选项下方的附属内容（云同步页放同步状态摘要），与勾选项同卡。
  final Widget? footer;

  const BackupCategorySelector({
    super.key,
    required this.selected,
    required this.onChanged,
    this.showHeader = true,
    this.extraOptions = const <BackupExtraOption>[],
    this.footer,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final bool allSelected =
        kSelectableBackupCategories.every(selected.contains) &&
            extraOptions.every((o) => o.selected);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (showHeader)
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  l10n.backupSelectScope,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              TextButton(
                onPressed: () {
                  // 可选项各自持久化，全选 / 全不选时逐个通知到目标值。
                  for (final o in extraOptions) {
                    if (o.selected == allSelected) o.onChanged(!allSelected);
                  }
                  onChanged(
                    allSelected
                        ? <BackupCategory>{}
                        : Set<BackupCategory>.from(kSelectableBackupCategories),
                  );
                },
                child: Text(
                  allSelected ? l10n.deselectAll : l10n.backupSelectAll,
                ),
              ),
            ],
          ),
        ...kSelectableBackupCategories.map(
          (c) => CheckboxListTile(
            title: Text(backupCategoryLabel(l10n, c)),
            value: selected.contains(c),
            onChanged: (v) {
              v == true ? AppHaptics.toggleOn() : AppHaptics.toggleOff();
              final next = Set<BackupCategory>.from(selected);
              if (v == true) {
                next.add(c);
              } else {
                next.remove(c);
              }
              onChanged(next);
            },
            controlAffinity: ListTileControlAffinity.leading,
            dense: true,
          ),
        ),
        if (extraOptions.isNotEmpty) ...<Widget>[
          const Divider(height: 1),
          for (final o in extraOptions)
            CheckboxListTile(
              key: o.tileKey,
              title: Text(o.title),
              subtitle: o.subtitle == null ? null : Text(o.subtitle!),
              value: o.selected,
              onChanged: (v) {
                if (v == null) return;
                v == true ? AppHaptics.toggleOn() : AppHaptics.toggleOff();
                o.onChanged(v);
              },
              controlAffinity: ListTileControlAffinity.leading,
              dense: true,
            ),
        ],
        if (footer != null) footer!,
      ],
    );
  }
}
