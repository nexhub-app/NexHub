import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/theme/app_theme.dart';
import 'package:nexhub/core/theme/nex_expressive_theme.dart';
import 'package:nexhub/core/theme/nex_m3e.dart';
import 'package:nexhub/core/theme/nex_surface_scope.dart';
import 'package:nexhub/core/widgets/app_empty_state.dart';
import 'package:nexhub/core/widgets/app_error_state.dart';
import 'package:nexhub/core/widgets/app_animations.dart';
import 'package:nexhub/core/widgets/app_chrome.dart';
import 'package:nexhub/core/widgets/app_list_tile.dart';
import 'package:nexhub/core/widgets/app_source_list_tile.dart';
import 'package:nexhub/core/widgets/nex_ambient_background.dart';
import 'package:nexhub/core/settings/home_layout_settings.dart';
import 'package:nexhub/features/home/presentation/home_page.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _host(Widget home, {bool expressive = true}) {
  return NexSurfaceScope(
    style: expressive ? NexSurfaceStyle.expressive : NexSurfaceStyle.focus,
    child: MaterialApp(
      theme: AppTheme.light(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (BuildContext context, Widget? child) {
        return Theme(
          data: NexExpressiveTheme.resolve(
            Theme.of(context),
            expressive: NexSurfaceScope.isExpressive(context),
          ),
          child: child!,
        );
      },
      home: home,
    ),
  );
}

void main() {
  testWidgets('主页 expressive：最近阅读 + 统计小组件 + 工具栏 3 列，无溢出', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tester.view.physicalSize = const Size(360 * 3, 640 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_host(const HomePage()));
    await tester.pump(const Duration(milliseconds: 900));
    expect(tester.takeException(), isNull);

    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Recently Read'), findsOneWidget);
    expect(find.byType(CustomScrollView), findsOneWidget);

    // 首页各区块（28 圆角 M3E 卡片存在）。
    final Iterable<Material> cards = tester
        .widgetList<Material>(find.byType(Material))
        .where((Material m) =>
            m.shape is RoundedRectangleBorder &&
            (m.shape! as RoundedRectangleBorder).borderRadius ==
                BorderRadius.circular(28));
    expect(cards, isNotEmpty);

    // 滚到底部：工具栏区块标题出现，移动端 3 列。
    await tester.scrollUntilVisible(
      find.text('Toolbox'),
      320,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.takeException(), isNull);
    expect(find.text('Toolbox'), findsOneWidget);
    final GridView grid = tester.widget<GridView>(find.byType(GridView));
    final SliverGridDelegateWithFixedCrossAxisCount delegate =
        grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
    expect(delegate.crossAxisCount, 3);
  });

  testWidgets('自定义主页：开关可隐藏小组件', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await HomeLayoutStore.instance.reset();
    addTearDown(() => HomeLayoutStore.instance.reset());

    await tester.pumpWidget(_host(const HomePage()));
    await tester.pump(const Duration(milliseconds: 600));

    tester.view.physicalSize = const Size(360 * 3, 640 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('Customize'));
    await tester.pumpAndSettle();
    expect(find.text('Customize Home'), findsOneWidget);
    expect(find.byType(ReorderableListView), findsOneWidget);

    // 关闭第一项（最近阅读）的显示开关。
    await tester.tap(find.byType(Switch).first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      HomeLayoutStore.instance.settings.isVisible(HomeSectionId.recent),
      isFalse,
    );
  });

  testWidgets('M3E 顶栏：expressive 下 AppTopBar 按主题 68 高完整渲染', (tester) async {
    await tester.pumpWidget(_host(
      const AppShrinkTitleScaffold(
        title: Text('设置'),
        body: SizedBox.shrink(),
      ),
    ));
    await tester.pump();
    final AppTopBar bar = tester.widget<AppTopBar>(find.byType(AppTopBar));
    expect(bar.preferredSize.height, 68);
    expect(tester.getSize(find.byType(AppBar)).height, 68);
  });

  testWidgets('主页在没有 Provider 的独立子树下也不崩（空态兜底）', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await tester.pumpWidget(_host(const HomePage()));
    await tester.pump(const Duration(milliseconds: 900));
    expect(tester.takeException(), isNull);
    expect(find.text('Nothing read yet'), findsOneWidget);
  });

  testWidgets('氛围背景：允许动效时流动，减少动画时保持静态渐变', (tester) async {
    await tester.pumpWidget(
      _host(const NexAmbientBackground(child: SizedBox.expand())),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      find.descendant(
        of: find.byType(NexAmbientBackground),
        matching: find.byType(AnimatedBuilder),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(NexAmbientBackground),
        matching: find.byType(CustomPaint),
      ),
      findsOneWidget,
    );

    await tester.pumpWidget(
      _host(
        const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: NexAmbientBackground(child: SizedBox.expand()),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(NexAmbientBackground),
        matching: find.byType(AnimatedBuilder),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(NexAmbientBackground),
        matching: find.byType(CustomPaint),
      ),
      findsOneWidget,
    );
  });

  testWidgets('列表选中项：expressive 为 16 圆角高亮块，focus 保持原样', (tester) async {
    Widget tileHost({required bool expressive}) => _host(
          const Scaffold(
            body: AppListTile(selected: true, title: Text('条目')),
          ),
          expressive: expressive,
        );

    await tester.pumpWidget(tileHost(expressive: true));
    final ListTile expressiveTile =
        tester.widget<ListTile>(find.byType(ListTile));
    expect(
      expressiveTile.shape,
      const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(16)),
      ),
    );
    final ColorScheme scheme =
        Theme.of(tester.element(find.byType(AppListTile))).colorScheme;
    expect(expressiveTile.selectedTileColor, scheme.secondaryContainer);
    expect(expressiveTile.selectedColor, scheme.onSecondaryContainer);

    await tester.pumpWidget(tileHost(expressive: false));
    final ListTile focusTile = tester.widget<ListTile>(find.byType(ListTile));
    expect(focusTile.shape, isNull);
  });

  test('胶囊形状使用正半圆 StadiumBorder，而非拉伸成椭圆的 MaterialShapeBorder', () {
    expect(NexM3E.chipShape, isA<StadiumBorder>());
  });

  testWidgets('空 / 错状态 expressive 使用 28 圆角主题容器，focus 回退裸图标', (tester) async {
    Finder well() => find.byWidgetPredicate(
          (Widget w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration! as BoxDecoration).borderRadius ==
                  BorderRadius.circular(28),
        );

    await tester.pumpWidget(
      _host(
        const Scaffold(
          body: AppEmptyState(icon: Icons.inbox_rounded, message: 'empty'),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(well(), findsOneWidget);

    await tester.pumpWidget(
      _host(
        const Scaffold(
          body: AppErrorState(message: 'error'),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(well(), findsOneWidget);

    await tester.pumpWidget(
      _host(
        const Scaffold(
          body: AppEmptyState(icon: Icons.inbox_rounded, message: 'empty'),
        ),
        expressive: false,
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(well(), findsNothing);
  });

  testWidgets('源列表项 expressive：药丸状态芯片 + 16 圆角列表项，focus 回退标准形状', (tester) async {
    Widget tileHost({required bool expressive}) => _host(
          const Scaffold(
            body: AppSourceListTile(
              name: 'Source',
              deprecatedLabel: 'Deprecated',
              healthyLabel: 'Healthy',
              disabledLabel: 'Disabled',
              mirrorSettingsTooltip: 'Mirror',
            ),
          ),
          expressive: expressive,
        );

    await tester.pumpWidget(tileHost(expressive: true));
    await tester.pump(const Duration(milliseconds: 400));
    final Chip expressiveChip = tester.widget<Chip>(find.byType(Chip));
    expect(expressiveChip.shape, isA<StadiumBorder>());
    final ListTile expressiveTile =
        tester.widget<ListTile>(find.byType(ListTile));
    expect(
      expressiveTile.shape,
      const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(16)),
      ),
    );

    await tester.pumpWidget(tileHost(expressive: false));
    await tester.pump(const Duration(milliseconds: 400));
    final Chip focusChip = tester.widget<Chip>(find.byType(Chip));
    expect(focusChip.shape, isNull);
    final ListTile focusTile = tester.widget<ListTile>(find.byType(ListTile));
    expect(focusTile.shape, isNull);
  });
}
