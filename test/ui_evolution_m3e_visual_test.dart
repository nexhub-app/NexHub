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
import 'package:nexhub/features/home/presentation/browse_page.dart';
import 'package:nexhub/generated/app_localizations.dart';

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
  testWidgets('首页 expressive：主题渐变 Hero + 28 圆角大卡片，无溢出', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 640 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_host(const BrowsePage()));
    await tester.pump(const Duration(milliseconds: 900));
    expect(tester.takeException(), isNull);

    expect(find.text('NexHub'), findsOneWidget);
    expect(find.text('Browse'), findsOneWidget);
    expect(find.text('Craft your personal media space'), findsOneWidget);
    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(find.byType(GridView), findsNothing);

    final Iterable<Material> cards = tester
        .widgetList<Material>(find.byType(Material))
        .where((Material m) =>
            m.shape is RoundedRectangleBorder &&
            (m.shape! as RoundedRectangleBorder).borderRadius ==
                BorderRadius.circular(28));
    expect(cards, isNotEmpty);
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

  testWidgets('首页 focus：保留旧 AppBar + 紧凑宫格', (tester) async {
    await tester.pumpWidget(_host(const BrowsePage(), expressive: false));
    await tester.pump(const Duration(milliseconds: 900));
    expect(tester.takeException(), isNull);

    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(GridView), findsOneWidget);
    expect(find.text('Craft your personal media space'), findsNothing);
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
