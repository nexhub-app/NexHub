// 悬浮底栏（窄屏 AppNavBar）：
// - 开关关闭：贴底通栏，宽满屏、高 68、无圆角裁切；
// - 开关开启：圆角胶囊悬浮，左右留白 16、高 64，并避开底部安全区再加 8。

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/comic/models/reader_preferences.dart';
import 'package:nexhub/core/settings/general_settings.dart';
import 'package:nexhub/core/widgets/app_glass_bar.dart';
import 'package:nexhub/core/widgets/app_nav_bar.dart';

Future<GeneralSettingsStore> _store({required bool floating}) async {
  final GeneralSettingsStore store =
      GeneralSettingsStore(backend: InMemoryBackend());
  await store.load();
  await store.setFloatingBottomNav(floating);
  return store;
}

Widget _host(GeneralSettingsStore store, {bool hidden = false}) {
  return MaterialApp(
    home: Scaffold(
      bottomNavigationBar: AppNavBar(
        store: store,
        hidden: hidden,
        selectedIndex: 0,
        onDestinationSelected: (_) {},
        destinations: const <NavigationDestination>[
          NavigationDestination(icon: Icon(Icons.home_rounded), label: 'A'),
          NavigationDestination(icon: Icon(Icons.star_rounded), label: 'B'),
        ],
      ),
    ),
  );
}

void main() {
  testWidgets('关闭时贴底通栏：无圆角裁切，宽满屏、高 68', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_host(await _store(floating: false)));
    await tester.pump();

    expect(
      find.descendant(
        of: find.byType(AppNavBar),
        matching: find.byType(ClipRRect),
      ),
      findsNothing,
    );
    final Size glassSize = tester.getSize(find.byType(AppGlassBar));
    expect(glassSize.width, 390);
    expect(glassSize.height, 68);
  });

  testWidgets('开启时悬浮胶囊：左右各留 16，避开底部安全区 8', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    tester.view.padding = const FakeViewPadding(bottom: 24 * 3);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_host(await _store(floating: true)));
    await tester.pump();

    expect(
      find.descendant(
        of: find.byType(AppNavBar),
        matching: find.byType(ClipRRect),
      ),
      findsOneWidget,
    );
    final Size glassSize = tester.getSize(find.byType(AppGlassBar));
    expect(glassSize.width, 390 - 16 * 2);
    expect(glassSize.height, 64);
    expect(tester.getSize(find.byType(AppNavBar)).height, 64 + 24 + 8);
  });

  testWidgets('悬浮模式 hidden：向下滑出屏外，恢复后弹回原位', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    tester.view.padding = const FakeViewPadding(bottom: 24 * 3);
    addTearDown(tester.view.reset);

    final GeneralSettingsStore store = await _store(floating: true);
    await tester.pumpWidget(_host(store, hidden: true));
    await tester.pump();

    // 收起态：胶囊边向中间缩到 40%，并整体滑出 844 高的屏幕底边。
    final Rect hiddenRect = tester.getRect(find.byType(AppGlassBar));
    expect(hiddenRect.width, closeTo((390 - 16 * 2) * 0.4, 0.5));
    expect(hiddenRect.height, closeTo(64 * 0.4, 0.5));
    expect(hiddenRect.top, greaterThanOrEqualTo(844));

    // 弹出：弹簧动画结束后回到落点（顶部 = 844 - (24 安全区 + 8 间距 + 64 高)）。
    await tester.pumpWidget(_host(store, hidden: false));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final Rect shown = tester.getRect(find.byType(AppGlassBar));
    expect(shown.top, closeTo(844 - (24 + 8 + 64), 0.5));
    expect(shown.height, 64);

    // 再次收起：加速曲线滑出，250ms 后完全在屏外。
    await tester.pumpWidget(_host(store, hidden: true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester.getRect(find.byType(AppGlassBar)).top,
      greaterThanOrEqualTo(844),
    );
  });

  testWidgets('贴底通栏忽略 hidden（不悬浮就没有收起）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester
        .pumpWidget(_host(await _store(floating: false), hidden: true));
    await tester.pump();

    final Size glassSize = tester.getSize(find.byType(AppGlassBar));
    expect(glassSize.width, 390);
    expect(glassSize.height, 68);
    expect(tester.getRect(find.byType(AppGlassBar)).bottom, 844);
  });
}
