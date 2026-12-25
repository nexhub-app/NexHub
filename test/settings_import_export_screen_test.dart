/// 备份导入 / 导出：勾选实时刷新、全选切换、选择器异常降级、本地自动备份。
library;

import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/services/backup_archive.dart';
import 'package:nexhub/core/services/local_auto_backup.dart';
import 'package:nexhub/core/widgets/backup_category_selector.dart';
import 'package:nexhub/features/settings/presentation/settings_import_export_screen.dart';
import 'package:nexhub/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(Widget child) => MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const <Locale>[Locale('zh'), Locale('en')],
      // 控件来自 material_ui 分叉库：必须用它的 GlobalMaterialLocalizations，
      // gen-l10n 默认那份（官方 flutter_localizations）类型对不上，AppBar 直接报
      // 「No MaterialLocalizations found」。
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      home: Scaffold(body: child),
    );

/// 把自动备份服务换成「备份到临时目录」的实例，并预置初始配置。
LocalAutoBackupService useTempBackupDir(Map<String, Object> prefs) {
  final Directory dir =
      Directory.systemTemp.createTempSync('nexhub_local_backup_screen');
  SharedPreferences.setMockInitialValues(<String, Object>{
    ...prefs,
  });
  final LocalAutoBackupService svc =
      LocalAutoBackupService(dirProvider: () async => dir);
  LocalAutoBackupService.instance = svc;
  addTearDown(() {
    LocalAutoBackupService.instance = LocalAutoBackupService();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return svc;
}

/// 等待真实异步工作（isolate 编码 + 文件 I/O）在 [predicate] 成立前跑完。
Future<void> waitFor(bool Function() predicate) async {
  final DateTime deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!predicate() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

/// 模拟鸿蒙 file_picker 取消选择时抛出的原生异常。
class _ThrowingFilePicker extends FilePicker {
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    throw PlatformException(
      code: 'unknown_activity',
      message: 'Unknown activity error, please fill an issue.',
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('全选按钮在全选时显示「全不选」并可清空', (WidgetTester tester) async {
    Set<BackupCategory> selected =
        Set<BackupCategory>.from(kSelectableBackupCategories);

    await tester.pumpWidget(_wrap(
      StatefulBuilder(
        builder: (context, setState) => BackupCategorySelector(
          selected: selected,
          onChanged: (next) => setState(() => selected = next),
        ),
      ),
    ));

    expect(find.text('全不选'), findsOneWidget);
    expect(find.text('全选'), findsNothing);

    await tester.tap(find.text('全不选'));
    await tester.pump();
    expect(selected, isEmpty);
    expect(find.text('全选'), findsOneWidget);

    await tester.tap(find.text('全选'));
    await tester.pump();
    expect(selected.length, kSelectableBackupCategories.length);
    expect(find.text('全不选'), findsOneWidget);
  });

  testWidgets('导出弹层勾选实时刷新，全选状态随之切换', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_wrap(const SettingsImportExportScreen()));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.download_rounded));
    await tester.pumpAndSettle();

    // 初始全选：提示「全不选」。
    expect(find.text('全不选'), findsOneWidget);

    final sourceTile = find.widgetWithText(CheckboxListTile, '源与订阅');
    expect(tester.widget<CheckboxListTile>(sourceTile).value, isTrue);

    // 取消一类后立即显示为未勾选，且按钮切回「全选」。
    await tester.tap(sourceTile);
    await tester.pump();
    expect(tester.widget<CheckboxListTile>(sourceTile).value, isFalse);
    expect(find.text('全选'), findsOneWidget);

    // 点「全选」恢复全选，按钮切回「全不选」。
    await tester.tap(find.text('全选'));
    await tester.pump();
    expect(tester.widget<CheckboxListTile>(sourceTile).value, isTrue);
    expect(find.text('全不选'), findsOneWidget);
  });

  testWidgets('导入选择器抛原生异常时提示失败，不产生未捕获异常', (WidgetTester tester) async {
    // file_picker 的平台实例平时由应用启动时的插件注册写入，测试里没人注册：
    // 直接装上会抛异常的实现，结束后还原成真实实现。
    FilePicker.platform = _ThrowingFilePicker();
    addTearDown(() => FilePicker.platform = FilePickerIO());

    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_wrap(const SettingsImportExportScreen()));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.file_open_rounded));
    await tester.pumpAndSettle();

    expect(find.text('导入失败'), findsOneWidget);
  });

  // ── 本地自动备份 ──────────────────────────────────────────────────────
  //
  // 页面初始化 / 备份 / 恢复都要做真实文件 I/O（备份编码还在 isolate 里跑），
  // 假异步时钟不会推进这类工作，相关步骤必须放进 tester.runAsync。

  Future<void> pumpScreen(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(_wrap(const SettingsImportExportScreen()));
      // 入口摘要要等「列出备份目录」的真实 I/O 回来后才渲染。
      for (var i = 0;
          i < 100 && find.text('从本机的自动备份里选一份恢复').evaluate().isNotEmpty;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
    });
  }

  void usePhoneScreen(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
  }

  /// 打开「从本地备份恢复」面板，并等列表读完目录、入场动画走完。
  Future<void> openBackupList(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.tap(find.text('从本地备份恢复'));
      for (var i = 0;
          i < 100 && find.byIcon(Icons.description_rounded).evaluate().isEmpty;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
      // 面板从屏幕底部滑入：动画没推进时条目在屏幕外，点不中。
      await tester.pump(const Duration(milliseconds: 500));
    });
  }

  testWidgets('自动备份默认关闭：只有开关行，间隔 / 保留 / 立即备份三行隐藏',
      (WidgetTester tester) async {
    usePhoneScreen(tester);
    final svc = useTempBackupDir(<String, Object>{});
    await pumpScreen(tester);

    expect(svc.config.enabled, isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(find.widgetWithText(SettingsTile, '自动备份到本地'), findsOneWidget);
    expect(find.text('备份间隔'), findsNothing);
    expect(find.text('保留份数'), findsNothing);
    expect(find.text('立即备份'), findsNothing);
    expect(find.widgetWithText(SettingsTile, '从本地备份恢复'), findsOneWidget);
    expect(find.text('还没有本地备份'), findsOneWidget);
  });

  testWidgets('已开启时显示间隔 / 保留份数 / 立即备份，点开可选并落盘',
      (WidgetTester tester) async {
    usePhoneScreen(tester);
    final svc = useTempBackupDir(<String, Object>{
      'local_auto_backup_config_v1': jsonEncode(
        const LocalAutoBackupConfig(
          enabled: true,
          interval: LocalBackupInterval.week1,
          keep: 3,
        ).toJson(),
      ),
    });
    await pumpScreen(tester);

    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    expect(find.text('每周'), findsOneWidget);
    expect(find.text('3 份'), findsOneWidget);
    // 上次备份子标题与「保留份数」的「3 份」不同文案，不冲突。
    expect(find.text('尚未备份'), findsOneWidget);

    await tester.tap(find.widgetWithText(SettingsTile, '备份间隔'));
    await tester.pumpAndSettle();
    // 只在弹窗里数：背景那行的副标题也是「每周」，会一起被找到。
    final Finder dialog = find.byType(SimpleDialog);
    expect(dialog, findsOneWidget);
    for (final label in const <String>[
      '每 1 小时',
      '每 6 小时',
      '每 12 小时',
      '每天',
      '每 3 天',
      '每周',
    ]) {
      expect(
        find.descendant(of: dialog, matching: find.text(label)),
        findsOneWidget,
        reason: label,
      );
    }
    await tester.tap(find.text('每 6 小时'));
    await tester.pumpAndSettle();
    expect(svc.config.interval, LocalBackupInterval.hours6);
    expect(find.text('每 6 小时'), findsOneWidget);

    await tester.tap(find.widgetWithText(SettingsTile, '保留份数'));
    await tester.pumpAndSettle();
    final Finder keepDialog = find.byType(SimpleDialog);
    expect(
      find.descendant(of: keepDialog, matching: find.text('5 份')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: keepDialog, matching: find.text('20 份')),
      findsOneWidget,
    );
    await tester.tap(find.text('5 份'));
    await tester.pumpAndSettle();
    expect(svc.config.keep, 5);
    expect(find.text('5 份'), findsOneWidget);
  });

  testWidgets('开启开关后立即先备一份；「立即备份」再写一份', (tester) async {
    usePhoneScreen(tester);
    final svc = useTempBackupDir(<String, Object>{});
    await pumpScreen(tester);

    await tester.runAsync(() async {
      await tester.tap(find.byType(Switch));
      await waitFor(() => svc.config.lastBackupAt != null);
      await tester.pump();
    });
    expect(svc.config.enabled, isTrue);
    expect(find.textContaining('已备份到本地'), findsOneWidget);
    // 开启后三行设置出现。
    expect(find.text('备份间隔'), findsOneWidget);
    expect(find.text('保留份数'), findsOneWidget);
    expect(find.text('立即备份'), findsOneWidget);
    expect(find.textContaining('1 份 · 最近'), findsOneWidget);

    final int? firstAt = svc.config.lastBackupAt;
    await tester.runAsync(() async {
      await tester.tap(find.text('立即备份'));
      await waitFor(() => svc.config.lastBackupAt != firstAt);
      await tester.pump();
    });
    final List<LocalBackupEntry> files = (await tester.runAsync(
      () => svc.listBackups(),
    ))!;
    expect(files, hasLength(2));
    expect(find.textContaining('2 份 · 最近'), findsOneWidget);
  });

  testWidgets('从本地备份恢复：列出备份，点选进入恢复预览，取消不动数据',
      (tester) async {
    usePhoneScreen(tester);
    final svc = useTempBackupDir(<String, Object>{});
    await tester.runAsync(() async {
      expect(await svc.runIfDue(force: true), LocalBackupResult.done);
    });
    await pumpScreen(tester);
    expect(find.textContaining('1 份 · 最近'), findsOneWidget);

    await openBackupList(tester);
    expect(find.byIcon(Icons.description_rounded), findsOneWidget);

    // 点条目 → 读文件 → 走与文件导入相同的恢复预览。
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.description_rounded));
      for (var i = 0;
          i < 100 && find.textContaining('即将恢复').evaluate().isEmpty;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
      // 预览弹窗的入场动画推到结束，否则「取消」还没到可点的位置。
      await tester.pump(const Duration(milliseconds: 500));
    });
    expect(find.textContaining('即将恢复'), findsOneWidget);
    expect(find.text('合并（保留本地）'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.textContaining('即将恢复'), findsNothing);
    // 取消不动数据：备份还在。
    final List<LocalBackupEntry> kept = (await tester.runAsync(
      () => svc.listBackups(),
    ))!;
    expect(kept, hasLength(1));
  });

  testWidgets('本地备份列表里删除单份备份要二次确认，删后入口摘要更新',
      (tester) async {
    usePhoneScreen(tester);
    final svc = useTempBackupDir(<String, Object>{});
    await tester.runAsync(() async {
      expect(await svc.runIfDue(force: true), LocalBackupResult.done);
    });
    await pumpScreen(tester);
    await openBackupList(tester);

    // 删除流程整体放在 runAsync 里：确认之后的删文件 / 重读目录是真实 I/O，
    // 这条异步链从哪个区（zone）发起就得在哪儿等它。
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.delete_outline_rounded));
      for (var i = 0;
          i < 100 &&
          find.text('删除这份本地备份？此操作不可撤销。').evaluate().isEmpty;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
      expect(find.text('删除这份本地备份？此操作不可撤销。'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      // 删后列表重新读目录：等面板显示「还没有本地备份」。
      for (var i = 0;
          i < 100 && find.text('还没有本地备份').evaluate().isEmpty;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
    });
    expect(find.byIcon(Icons.description_rounded), findsNothing);
    // 确认弹窗的退场动画走完，再点面板外关闭；入口摘要在面板关闭后刷新
    //（要重读目录，仍是真实 I/O）。
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tapAt(const Offset(20, 20));
      await tester.pump(const Duration(milliseconds: 500));
      for (var i = 0;
          i < 100 && find.text('还没有本地备份').evaluate().isEmpty;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
    });
    expect(find.text('还没有本地备份'), findsOneWidget);
    final List<LocalBackupEntry> rest = (await tester.runAsync(
      () => svc.listBackups(),
    ))!;
    expect(rest, isEmpty);
  });
}
