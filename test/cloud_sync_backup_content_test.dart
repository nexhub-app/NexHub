/// 云同步页「备份内容」：划线笔记 / 小说导出上传并入勾选，同步状态并入同一张卡。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/novel/novel_highlight_manager.dart';
import 'package:nexhub/core/services/auto_sync_scheduler.dart';
import 'package:nexhub/core/services/backup_archive.dart';
import 'package:nexhub/core/services/cloud_sync_service.dart';
import 'package:nexhub/features/settings/presentation/settings_cloud_sync_screen.dart';
import 'package:nexhub/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只记录调用、不联网的云同步服务（页面与调度器共用同一个实例）。
class _RecordingCloudSyncService extends CloudSyncService {
  int syncCalls = 0;

  @override
  Future<bool> syncNow({Set<BackupCategory>? scope}) async {
    syncCalls++;
    return true;
  }
}

Widget _wrap(Widget child, CloudSyncService service) =>
    ChangeNotifierProvider<CloudSyncService>.value(
      value: service,
      child: MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const <Locale>[Locale('zh'), Locale('en')],
        // 控件来自 material_ui 分叉库：须用它的 GlobalMaterialLocalizations。
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: Scaffold(body: child),
      ),
    );

Finder _checkbox(String title) =>
    find.widgetWithText(CheckboxListTile, title);

bool _checked(WidgetTester tester, String title) =>
    tester.widget<CheckboxListTile>(_checkbox(title)).value!;

/// 整页高度拉满，让 ListView 把所有行都构建出来（否则屏外的行找不到）。
void _useTallScreen(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 8400);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.reset);
}

void main() {
  // 页面一进来就读本机划线统计（开 Hive 盒）：测试里给 Hive 一个临时目录，
  // 否则 Hive 抛「未初始化」并被测试框架当成未捕获异常。
  late Directory hiveDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    hiveDir = Directory.systemTemp.createTempSync('nexhub_cloud_sync_screen');
    Hive.init(hiveDir.path);
  });

  tearDown(() async {
    await Hive.close();
    if (hiveDir.existsSync()) hiveDir.deleteSync(recursive: true);
  });

  /// 渲染页面并等划线统计回来：开盒是真实 I/O，假异步时钟推不动它，
  /// 所以放进 runAsync，并以「盒已打开」为完成信号。
  Future<void> pumpScreen(WidgetTester tester, CloudSyncService service) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(_wrap(const SettingsCloudSyncScreen(), service));
      final DateTime deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!Hive.isBoxOpen(NovelHighlightManager.boxName) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
    });
  }

  testWidgets('划线笔记 / 小说导出上传 / 同步状态都收在备份内容卡里，旧的独立控件已移除',
      (WidgetTester tester) async {
    _useTallScreen(tester);
    final service = CloudSyncService();
    await pumpScreen(tester, service);

    // 与数据分类同一张卡。
    final Finder card =
        find.ancestor(
            of: _checkbox('源与订阅'), matching: find.byType(SettingsCard));
    expect(
      find.descendant(of: card, matching: _checkbox('划线笔记')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: _checkbox('小说导出自动上传')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: find.text('同步状态')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: find.text('上传备份')),
      findsOneWidget,
    );
    expect(find.byType(SettingsCard), findsOneWidget);

    // 旧的独立「划线笔记同步」按钮与状态卡、独立上传开关都不在了。
    expect(find.text('同步划线笔记'), findsNothing);
    expect(find.text('划线笔记同步'), findsNothing);
    // 页面上只剩「自动同步」一个开关（上传改成了勾选）。
    expect(find.byType(Switch), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);

    // 本机划线统计改成「划线笔记」这一行的副标题。
    expect(find.text('本机划线 0 条 · 0 本书'), findsOneWidget);

    // 设置搜索的定位锚点还挂在「小说导出自动上传」这一行上。
    final Finder anchor =
        find.byKey(const ValueKey<String>('cloud.novelAutoUpload'));
    expect(anchor, findsOneWidget);
    expect(tester.widget(anchor), isA<CheckboxListTile>());
  });

  testWidgets('缺省：划线笔记已勾选、小说导出上传未勾选；勾选即落盘', (tester) async {
    _useTallScreen(tester);
    final service = CloudSyncService();
    await pumpScreen(tester, service);

    expect(_checked(tester, '划线笔记'), isTrue);
    expect(_checked(tester, '小说导出自动上传'), isFalse);
    expect(service.config.highlightsSyncEnabled, isTrue);
    expect(service.config.autoUploadNovelExports, isFalse);

    await tester.tap(_checkbox('小说导出自动上传'));
    await tester.pump();
    expect(service.config.autoUploadNovelExports, isTrue);
    expect(_checked(tester, '小说导出自动上传'), isTrue);
    // 其他项不受影响。
    expect(service.config.syncHighlights, isNull);

    await tester.tap(_checkbox('划线笔记'));
    await tester.pump();
    expect(service.config.syncHighlights, isFalse);
    expect(_checked(tester, '划线笔记'), isFalse);
  });

  testWidgets('全选 / 全不选连带两个同步选项一起切换，且互不覆盖', (tester) async {
    _useTallScreen(tester);
    final service = CloudSyncService();
    await pumpScreen(tester, service);

    // 初始：上传未勾 → 未全选，按钮是「全选」。
    expect(find.text('全选'), findsOneWidget);
    await tester.tap(find.text('全选'));
    await tester.pump();
    // 划线笔记本就是默认开启：全选不会重写它，但生效值仍为开。
    expect(service.config.highlightsSyncEnabled, isTrue);
    expect(service.config.autoUploadNovelExports, isTrue);
    expect(find.text('全不选'), findsOneWidget);

    await tester.tap(find.text('全不选'));
    await tester.pump();
    expect(service.config.highlightsSyncEnabled, isFalse);
    expect(service.config.autoUploadNovelExports, isFalse);
    expect(_checked(tester, '源与订阅'), isFalse);
    expect(_checked(tester, '弹幕缓存'), isFalse);
    expect(find.text('全选'), findsOneWidget);
  });

  testWidgets('打开自动同步 / 改频率时立刻查一次到点：从未同步过也马上同步',
      (tester) async {
    _useTallScreen(tester);
    // 自动同步关着、频率已是「每天」、从未上传过；关掉划线同步以免测试里联网。
    final service = _RecordingCloudSyncService();
    await service.updateConfig(
      const CloudSyncConfig(
        autoSync: false,
        frequency: SyncFrequency.daily,
        syncHighlights: false,
      ),
      null,
    );
    AutoSyncScheduler.instance.start(service);
    addTearDown(AutoSyncScheduler.instance.stop);

    await pumpScreen(tester, service);
    expect(service.syncCalls, 0);

    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(service.config.autoSync, isTrue);
    expect(service.syncCalls, 1);

    // 改频率同样立刻查一次（录制服务不更新「上次」，所以仍算到点）。
    await tester.tap(find.text('每周'));
    await tester.pump();
    expect(service.config.frequency, SyncFrequency.weekly);
    expect(service.syncCalls, 2);

    // 调度器的定时器必须在用例体结束前停掉（addTearDown 晚于框架的挂起检查）。
    AutoSyncScheduler.instance.stop();
  });
}
