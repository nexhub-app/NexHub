/// 数据导入 / 导出屏幕 —— 基于统一备份归档模块 [backup_archive]。
///
/// 与云同步共用同一 bundle 结构，支持：
/// - 导出时按分类勾选（源与订阅 / 收藏书签 / 进度历史 / 设置偏好 / 下载 / 弹幕缓存）；
/// - 导入时预览数据条数，并选择「合并（保留本地）」或「覆盖（以备份为准）」；
/// - 本地自动备份（[LocalAutoBackupService]）：按间隔把全部数据备份到本机，
///   并可从备份列表直接恢复。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../../../core/download/download_manager.dart';
import '../../../core/favorites/favorites_manager.dart';
import '../../../core/history/history_manager.dart';
import '../../../core/platform/file_exporter.dart';
import '../../../core/rss/rss_manager.dart';
import '../../../core/rss/rss_article_store.dart';
import '../../../core/services/source_repository.dart';
import '../../../core/platform/platform_service.dart';
import '../../../core/services/backup_archive.dart';
import '../../../core/services/local_auto_backup.dart';
import '../../../core/settings/general_settings.dart';
import '../../../core/utils/app_haptics.dart';
import '../../../core/utils/app_log.dart';
import '../../../core/settings/data_export_config.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/widgets/app_alert_dialog.dart';
import '../../../core/theme/app_theme.dart';
import 'widgets/settings_widgets.dart';
import '../../../core/widgets/backup_category_selector.dart';
import '../../../core/widgets/app_glass_bar.dart';

/// 「保留份数」可选值。
const List<int> _kKeepOptions = <int>[3, 5, 10, 20];

/// 人类可读的文件大小。
String _formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
  return '${(mb / 1024).toStringAsFixed(2)} GB';
}

class SettingsImportExportScreen extends StatefulWidget {
  const SettingsImportExportScreen({super.key});

  @override
  State<SettingsImportExportScreen> createState() =>
      _SettingsImportExportScreenState();
}

class _SettingsImportExportScreenState
    extends State<SettingsImportExportScreen> {
  String _exportFolder = '';
  final DataExportConfigStore _store = DataExportConfigStore();
  Set<BackupCategory> _selected = <BackupCategory>{
    BackupCategory.source,
    BackupCategory.bookmark,
    BackupCategory.progress,
    BackupCategory.settings,
    BackupCategory.download,
    BackupCategory.danmaku,
  };

  final LocalAutoBackupService _autoBackup = LocalAutoBackupService.instance;

  /// 「立即备份」进行中。
  bool _backingUp = false;

  /// 本地备份目录（用于说明行）；取不到（如测试环境）时不显示。
  String _backupDir = '';

  /// 「从本地备份恢复」入口的摘要所用的备份列表；null = 尚未读取。
  List<LocalBackupEntry>? _localBackups;

  @override
  void initState() {
    super.initState();
    _store.load().then((config) {
      if (mounted) setState(() => _exportFolder = config.exportFolder);
    });
    unawaited(_autoBackup.ensureLoaded());
    unawaited(_loadLocalBackups());
    unawaited(_loadBackupDir());
  }

  Future<void> _loadLocalBackups() async {
    final List<LocalBackupEntry> entries = await _autoBackup.listBackups();
    if (mounted) setState(() => _localBackups = entries);
  }

  Future<void> _loadBackupDir() async {
    try {
      final Directory dir = await LocalAutoBackupService.defaultDirectory();
      if (mounted) setState(() => _backupDir = dir.path);
    } on Object {
      // 目录不可用（无平台通道等）：不显示路径。
    }
  }

  Future<String?> _pickExportFolder() async {
    final result = await FilePicker.platform.getDirectoryPath(
      initialDirectory: _exportFolder.isNotEmpty ? _exportFolder : null,
    );
    if (result != null && mounted) {
      setState(() => _exportFolder = result);
      await _store.save(DataExportConfig(exportFolder: result));
      return result;
    }
    return null;
  }

  // ── 导入 ───────────────────────────────────────────────────────────────

  Future<void> _pickImportFile() async {
    final l10n = AppLocalizations.of(context);
    FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        // json = 本地导出；zip = 云端备份（从 WebDAV 下载的原始文件）。
        allowedExtensions: const <String>['json', 'zip'],
      );
    } on Object catch (e) {
      // 原生选择器失败（如鸿蒙插件异常）不应冒泡为未捕获异常。
      AppLog.instance.w('[备份导入] 选择文件失败: $e');
      if (!mounted) return;
      _snack(l10n.importDataFailed);
      return;
    }
    if (result == null || !mounted) return;

    final filePath = result.files.single.path;
    if (filePath == null) {
      _snack(l10n.importDataInvalidFormat);
      return;
    }

    _snack(l10n.importDataParsing);
    try {
      final bytes = await File(filePath).readAsBytes();
      final bundle = decodeBackupBytes(bytes);
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      if (bundle == null || !isValidBackupBundle(bundle)) {
        _snack(l10n.importDataInvalidFormat);
        return;
      }
      await _showImportPreview(bundle);
    } on Object {
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      _snack(l10n.importDataFailed);
    }
  }

  Future<void> _showImportPreview(Map<String, dynamic> bundle) async {
    final l10n = AppLocalizations.of(context);
    final count = countBundleEntries(bundle);
    var merge = true; // 默认合并（更安全）

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setInner) => AppAlertDialog(
          title: Text(l10n.backupPreviewTitle(count)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(l10n.backupImportMode),
              const SizedBox(height: AppTokens.spaceSm),
              SegmentedButton<bool>(
                segments: <ButtonSegment<bool>>[
                  ButtonSegment<bool>(
                    value: true,
                    label: Text(l10n.backupMerge),
                  ),
                  ButtonSegment<bool>(
                    value: false,
                    label: Text(l10n.backupReplace),
                  ),
                ],
                selected: <bool>{merge},
                onSelectionChanged: (sel) => setInner(() => merge = sel.first),
              ),
              const SizedBox(height: AppTokens.spaceXs),
              Text(
                merge ? l10n.backupMergeDesc : l10n.backupReplaceDesc,
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(MaterialLocalizations.of(ctx).cancelButtonLabel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l10n.confirmImport),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || !mounted) return;
    try {
      await applyBackupBundle(bundle, merge: merge);
      if (!mounted) return;
      await refreshAfterBackupRestore(context);
      if (!mounted) return;
      _snack(l10n.importDataSuccess);
    } on Object {
      if (!mounted) return;
      _snack(l10n.importDataFailed);
    }
  }

  // ── 本地自动备份 ──────────────────────────────────────────────────────

  /// 读出一份本地备份并走与文件导入相同的预览 / 确认 / 恢复流程。
  Future<void> _restoreLocalBackup(LocalBackupEntry entry) async {
    final l10n = AppLocalizations.of(context);
    try {
      final bytes = await File(entry.path).readAsBytes();
      final bundle = decodeBackupBytes(bytes);
      if (!mounted) return;
      if (bundle == null || !isValidBackupBundle(bundle)) {
        _snack(l10n.importDataInvalidFormat);
        return;
      }
      await _showImportPreview(bundle);
    } on Object {
      if (!mounted) return;
      _snack(l10n.importDataFailed);
    }
  }

  Future<void> _showLocalBackups(AppLocalizations l10n) async {
    final LocalBackupEntry? picked = await showModalBottomSheet<
        LocalBackupEntry>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTokens.radiusXl),
        ),
      ),
      builder: (_) => _LocalBackupListSheet(service: _autoBackup),
    );
    // 列表里可能删过备份：回到页面后刷新入口摘要。
    await _loadLocalBackups();
    if (picked != null && mounted) await _restoreLocalBackup(picked);
  }

  /// 备份一次。[force] 为 false 时按「到点才备」检查（刚开启自动备份后的首轮
  /// 走这里）；「立即备份」传 true，无视间隔。
  Future<void> _runBackup(AppLocalizations l10n, {bool force = false}) async {
    if (_backingUp) return;
    setState(() => _backingUp = true);
    final LocalBackupResult result =
        await _autoBackup.runIfDue(force: force);
    if (!mounted) return;
    setState(() => _backingUp = false);
    await _loadLocalBackups();
    if (!mounted) return;
    _snack(switch (result) {
      LocalBackupResult.done =>
        l10n.localBackupDone(_autoBackup.config.lastCount),
      // 已有一轮在跑（调度器刚好触发）：不打断，按进行中提示。
      LocalBackupResult.busy => l10n.localBackupInProgress,
      _ => l10n.localBackupFailed,
    });
  }

  String _formatTime(int ts) =>
      GeneralSettingsStore.instance.settings.dateFormat
          .format(DateTime.fromMillisecondsSinceEpoch(ts), withTime: true);

  String _lastBackupLabel(AppLocalizations l10n, LocalAutoBackupConfig cfg) {
    if (cfg.lastAttemptFailed) return l10n.localBackupLastFailed;
    final int? at = cfg.lastBackupAt;
    if (at == null) return l10n.localBackupNever;
    return l10n.localBackupLastAt(_formatTime(at), cfg.lastCount);
  }

  String _intervalLabel(AppLocalizations l10n, LocalBackupInterval interval) {
    switch (interval) {
      case LocalBackupInterval.hour1:
        return l10n.localBackupIntervalHour1;
      case LocalBackupInterval.hours6:
        return l10n.localBackupIntervalHours6;
      case LocalBackupInterval.hours12:
        return l10n.localBackupIntervalHours12;
      case LocalBackupInterval.day1:
        return l10n.localBackupIntervalDay1;
      case LocalBackupInterval.days3:
        return l10n.localBackupIntervalDays3;
      case LocalBackupInterval.week1:
        return l10n.localBackupIntervalWeek1;
    }
  }

  void _showIntervalPicker(AppLocalizations l10n) {
    final LocalBackupInterval current = _autoBackup.config.interval;
    showDialog<void>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(l10n.localBackupInterval),
        children: <Widget>[
          for (final i in LocalBackupInterval.values)
            SimpleDialogOption(
              onPressed: () {
                _autoBackup.setInterval(i);
                Navigator.pop(ctx);
              },
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: i == current
                        ? Icon(
                            Icons.check_rounded,
                            color: Theme.of(ctx).colorScheme.primary,
                          )
                        : null,
                  ),
                  const SizedBox(width: AppTokens.spaceSm),
                  Text(_intervalLabel(l10n, i)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  void _showKeepPicker(AppLocalizations l10n) {
    final int current = _autoBackup.config.keep;
    showDialog<void>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(l10n.localBackupKeep),
        children: <Widget>[
          for (final n in _kKeepOptions)
            SimpleDialogOption(
              onPressed: () {
                _autoBackup.setKeep(n);
                Navigator.pop(ctx);
              },
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: n == current
                        ? Icon(
                            Icons.check_rounded,
                            color: Theme.of(ctx).colorScheme.primary,
                          )
                        : null,
                  ),
                  const SizedBox(width: AppTokens.spaceSm),
                  Text(l10n.localBackupKeepValue(n)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // ── 导出 ───────────────────────────────────────────────────────────────

  Future<void> _showExportSheet() async {
    final l10n = AppLocalizations.of(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTokens.radiusXl),
        ),
      ),
      builder: (_) => StatefulBuilder(
        builder: (_, setSheetState) => DraggableScrollableSheet(
          initialChildSize: 0.7,
          maxChildSize: 0.9,
          minChildSize: 0.5,
          expand: false,
          builder: (sheetCtx, _) => Padding(
            padding: EdgeInsets.only(
              left: AppTokens.spaceLg,
              right: AppTokens.spaceLg,
              top: AppTokens.spaceMd,
              // 键盘弹起时贴键盘，收起时避让系统手势条。
              bottom: math.max(
                    MediaQuery.of(sheetCtx).viewInsets.bottom,
                    MediaQuery.of(sheetCtx).padding.bottom,
                  ) +
                  AppTokens.spaceLg,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Center(
                  child: Container(
                    margin: const EdgeInsets.only(top: AppTokens.spaceMd),
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Theme.of(sheetCtx)
                          .colorScheme
                          .onSurfaceVariant
                          .withValues(alpha: 0.3),
                      borderRadius: BorderRadius.circular(AppTokens.radiusFull),
                    ),
                  ),
                ),
                const SizedBox(height: AppTokens.spaceMd),
                BackupCategorySelector(
                  selected: _selected,
                  // 弹层在独立路由中：必须用 StatefulBuilder 的 setState
                  // 重建弹层，页面级 setState 不会刷新这里的勾选状态。
                  onChanged: (next) => setSheetState(() => _selected = next),
                ),
                const SizedBox(height: AppTokens.spaceMd),
                FilledButton.icon(
                  onPressed: _selected.isEmpty
                      ? null
                      : () {
                          Navigator.pop(sheetCtx);
                          _showFolderThenExport();
                        },
                  icon: const Icon(Icons.file_upload_rounded),
                  label: Text(l10n.exportData),
                ),
                if (_selected.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: AppTokens.spaceSm),
                    child: Text(
                      l10n.backupScopeNone,
                      style: Theme.of(sheetCtx).textTheme.bodySmall?.copyWith(
                            color: Theme.of(sheetCtx).colorScheme.error,
                          ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showFolderThenExport() async {
    final l10n = AppLocalizations.of(context);
    String? folder = _exportFolder.isNotEmpty ? _exportFolder : null;
    // 鸿蒙：目录选择接口不可用（已知缺陷 U2），改走系统「另存为」对话框
    // （原生 nexhub/file_export 通道），由用户选择保存位置。
    if (PlatformService.instance.isOHOS) {
      await _doExport(null);
      return;
    }
    if (folder == null) {
      // 未设置自定义目录：询问默认 or 自定义
      final choice = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppTokens.radiusXl),
          ),
        ),
        builder: (ctx) => ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.85),
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(AppTokens.spaceLg),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  ListTile(
                    leading: const Icon(Icons.folder_special_rounded),
                    title: Text(l10n.exportFolderDefault),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.pop(ctx, 'default'),
                  ),
                  ListTile(
                    leading: const Icon(Icons.save_rounded),
                    title: Text(l10n.exportFolderCustom),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.pop(ctx, 'custom'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      if (choice == 'default') {
        final dir = await getApplicationDocumentsDirectory();
        final exportDir = Directory('${dir.path}/NexHub/Exports');
        if (!exportDir.existsSync()) exportDir.createSync(recursive: true);
        folder = exportDir.path;
      } else if (choice == 'custom') {
        folder = await _pickExportFolder();
      }
    } else {
      // 已设置自定义目录：直接询问是否改用默认
      final choice = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppTokens.radiusXl),
          ),
        ),
        builder: (ctx) => ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.85),
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(AppTokens.spaceLg),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  ListTile(
                    leading: const Icon(Icons.folder_special_rounded),
                    title: Text(l10n.exportFolderDefault),
                    subtitle:
                        _exportFolder.isNotEmpty ? Text(_exportFolder) : null,
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.pop(ctx, 'default'),
                  ),
                  ListTile(
                    leading: const Icon(Icons.save_rounded),
                    title: Text(l10n.exportFolderCustom),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.pop(ctx, 'custom'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      if (choice == 'default') {
        final dir = await getApplicationDocumentsDirectory();
        final exportDir = Directory('${dir.path}/NexHub/Exports');
        if (!exportDir.existsSync()) exportDir.createSync(recursive: true);
        folder = exportDir.path;
      } else if (choice == 'custom') {
        folder = await _pickExportFolder();
      }
    }
    if (folder == null || !mounted) return;
    await _doExport(folder);
  }

  Future<void> _doExport(String? folder) async {
    final l10n = AppLocalizations.of(context);
    if (_selected.isEmpty) {
      _snack(l10n.backupScopeNone);
      return;
    }
    _snack(l10n.exportDataInProgress);
    try {
      final bundle = await buildBackupBundle(categories: _selected);
      final count = countBundleEntries(bundle);
      final stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .replaceAll('.', '-');
      final fileName = 'nexhub_backup_$stamp.json';
      final json = encodeBackupBundle(bundle);
      if (PlatformService.instance.isOHOS) {
        final String? saved = await FileExporter.saveTextFile(
          fileName: fileName,
          content: json,
        );
        if (!mounted) return;
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        // 用户取消另存为：不提示成功/失败。
        if (saved == null) return;
      } else {
        await File('${folder!}/$fileName').writeAsString(json);
        if (!mounted) return;
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
      }
      _snack(l10n.backupExported(count));
    } on Object catch (e) {
      AppLog.instance.w('[备份导出] 保存失败: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      _snack(l10n.exportDataFailed);
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  /// 「从本地备份恢复」入口副标题。
  String _localBackupSubtitle(AppLocalizations l10n) {
    final List<LocalBackupEntry>? entries = _localBackups;
    if (entries == null) return l10n.localBackupRestoreDesc;
    if (entries.isEmpty) return l10n.localBackupRestoreEmpty;
    return l10n.localBackupRestoreSummary(
        entries.length, _formatTime(entries.first.timestamp));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.dataImportExportTitle)),
      body: AnimatedBuilder(
        animation: _autoBackup,
        builder: (context, _) {
          final cfg = _autoBackup.config;
          return ListView(
            padding: context.pageInset(AppTokens.spaceLg),
            children: <Widget>[
              SettingsGroup(
                header: l10n.importData,
                children: <Widget>[
                  SettingsTile(
                    icon: Icons.file_open_rounded,
                    title: l10n.importData,
                    subtitle: l10n.importDataDesc,
                    onTap: () => _pickImportFile(),
                  ),
                  SettingsTile(
                    icon: Icons.settings_backup_restore_rounded,
                    title: l10n.localBackupRestore,
                    subtitle: _localBackupSubtitle(l10n),
                    onTap: () => _showLocalBackups(l10n),
                  ),
                ],
              ),
              const SizedBox(height: AppTokens.spaceLg),
              SettingsGroup(
                header: l10n.exportData,
                children: <Widget>[
                  SettingsTile(
                    icon: Icons.download_rounded,
                    title: l10n.exportData,
                    subtitle: l10n.exportDataDesc,
                    onTap: () => _showExportSheet(),
                  ),
                ],
              ),
              const SizedBox(height: AppTokens.spaceLg),
              SettingsGroup(
                header: l10n.localAutoBackup,
                children: <Widget>[
                  SettingsTile(
                    icon: Icons.backup_rounded,
                    title: l10n.localAutoBackup,
                    subtitle: l10n.localAutoBackupDesc,
                    trailing: Switch(
                      value: cfg.enabled,
                      onChanged: (v) async {
                        v == true
                            ? AppHaptics.toggleOn()
                            : AppHaptics.toggleOff();
                        await _autoBackup.setEnabled(v);
                        // 刚开启：先备一份，不用等到下一个调度 tick。
                        if (v && mounted) await _runBackup(l10n);
                      },
                    ),
                  ),
                  if (cfg.enabled) ...<Widget>[
                    SettingsTile(
                      icon: Icons.schedule_rounded,
                      title: l10n.localBackupInterval,
                      subtitle: _intervalLabel(l10n, cfg.interval),
                      onTap: () => _showIntervalPicker(l10n),
                    ),
                    SettingsTile(
                      icon: Icons.auto_delete_rounded,
                      title: l10n.localBackupKeep,
                      subtitle: l10n.localBackupKeepValue(cfg.keep),
                      onTap: () => _showKeepPicker(l10n),
                    ),
                    SettingsTile(
                      icon: Icons.save_alt_rounded,
                      title: l10n.localBackupNow,
                      subtitle: _backingUp
                          ? l10n.localBackupInProgress
                          : _lastBackupLabel(l10n, cfg),
                      trailing: _backingUp
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2),
                            )
                          : null,
                      onTap: _backingUp
                          ? null
                          : () => _runBackup(l10n, force: true),
                    ),
                  ],
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppTokens.spaceLg,
                  AppTokens.spaceMd,
                  AppTokens.spaceLg,
                  0,
                ),
                child: Text(
                  [
                    if (_backupDir.isNotEmpty)
                      l10n.localBackupLocation(_backupDir),
                    l10n.localBackupHint,
                  ].join('\n'),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
              ),
              const SizedBox(height: AppTokens.spaceLg),
              Padding(
                padding: const EdgeInsets.all(AppTokens.spaceMd),
                child: Container(
                  padding: const EdgeInsets.all(AppTokens.spaceMd),
                  decoration: BoxDecoration(
                    color: AppTheme.cardContainer(Theme.of(context).colorScheme),
                    borderRadius: BorderRadius.circular(AppTokens.radiusLg),
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.info_rounded,
                        size: 18,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: AppTokens.spaceSm),
                      Expanded(
                        child: Text(
                          l10n.selectExportFolder,
                          style:
                              Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 本地备份列表面板：点一份即恢复（返回所选条目），垃圾桶删除单份。
class _LocalBackupListSheet extends StatefulWidget {
  final LocalAutoBackupService service;

  const _LocalBackupListSheet({required this.service});

  @override
  State<_LocalBackupListSheet> createState() => _LocalBackupListSheetState();
}

class _LocalBackupListSheetState extends State<_LocalBackupListSheet> {
  late Future<List<LocalBackupEntry>> _future = widget.service.listBackups();

  String _formatTime(int ts) =>
      GeneralSettingsStore.instance.settings.dateFormat
          .format(DateTime.fromMillisecondsSinceEpoch(ts), withTime: true);

  Future<void> _delete(LocalBackupEntry entry) async {
    final l10n = AppLocalizations.of(context);
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppAlertDialog(
        title: Text(l10n.deleteConfirmTitle),
        content: Text(l10n.localBackupDeleteConfirm),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(MaterialLocalizations.of(ctx).cancelButtonLabel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.service.deleteBackup(entry);
      if (!mounted) return;
      // 必须用块写法：箭头函数会把赋值的 Future 当返回值交给 setState，框架直接抛错。
      setState(() {
        _future = widget.service.listBackups();
      });
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.localBackupDeleteFailed)),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
        child: FutureBuilder<List<LocalBackupEntry>>(
          future: _future,
          builder: (context, snap) => ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: AppTokens.spaceSm),
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppTokens.spaceLg,
                  AppTokens.spaceMd,
                  AppTokens.spaceLg,
                  AppTokens.spaceSm,
                ),
                child: Text(
                  l10n.localBackupRestore,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if (!snap.hasData)
                const Padding(
                  padding: EdgeInsets.all(AppTokens.spaceLg),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (snap.data!.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(AppTokens.spaceLg),
                  child: Text(
                    l10n.localBackupRestoreEmpty,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                )
              else
                for (final e in snap.data!)
                  ListTile(
                    leading: const Icon(Icons.description_rounded),
                    title: Text(_formatTime(e.timestamp)),
                    subtitle: Text(_formatSize(e.sizeBytes)),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline_rounded),
                      tooltip: l10n.delete,
                      onPressed: () => _delete(e),
                    ),
                    onTap: () => Navigator.pop(context, e),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 恢复类操作（本地导入 / 云端拉取）完成后刷新受影响的单例缓存。
///
/// 源列表、RSS 订阅、收藏、历史、下载任务都是「内存缓存 + 磁盘」两份：
/// 备份改写磁盘后内存里仍是旧数据，不刷新则界面看不到恢复结果，且之后任意
/// 写操作会用旧缓存把刚恢复的数据覆盖回去。管理器未注册时静默跳过。
Future<void> refreshAfterBackupRestore(BuildContext context) async {
  // 先同步取齐 Provider（此后不再触碰 context，避免跨 async 缺口）。
  final favorites = Provider.of<FavoritesManager?>(context, listen: false);
  final history = Provider.of<HistoryManager?>(context, listen: false);
  final downloads = Provider.of<DownloadManager?>(context, listen: false);
  final sources = Provider.of<SourceRepository?>(context, listen: false);
  final rss = Provider.of<RssManager?>(context, listen: false);
  if (sources != null) {
    try {
      await sources.reloadFromStorage();
    } on Object catch (e) {
      AppLog.instance.w('[备份恢复] 重载源列表失败: $e');
    }
  }
  if (rss != null) {
    try {
      await rss.reload();
    } on Object catch (e) {
      AppLog.instance.w('[备份恢复] 重载 RSS 订阅失败: $e');
    }
  }
  try {
    await RssArticleStore.instance.reload();
  } on Object catch (e) {
    AppLog.instance.w('[备份恢复] 重载 RSS 条目缓存失败: $e');
  }
  if (favorites != null) {
    try {
      await favorites.reload();
    } on Object catch (e) {
      AppLog.instance.w('[备份恢复] 刷新收藏缓存失败: $e');
    }
  }
  if (history != null) {
    try {
      await history.reload();
    } on Object catch (e) {
      AppLog.instance.w('[备份恢复] 刷新历史缓存失败: $e');
    }
  }
  if (downloads != null) {
    try {
      await downloads.reloadTasks();
    } on Object catch (e) {
      AppLog.instance.w('[备份恢复] 刷新下载任务失败: $e');
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Reusable group header for import/export sections.
// ─────────────────────────────────────────────────────────────────────────────