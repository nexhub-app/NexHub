import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/theme/nex_surface_scope.dart';
import 'package:nexhub/core/widgets/app_filter_chip.dart';
import 'package:nexhub/features/settings/presentation/settings_novel_reader_screen.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('小说阅读默认设置：加粗/下划线参数紧跟开关自上而下展开，不再散落跨卡片',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: const <Locale>[Locale('zh'), Locale('en')],
        home: NexSurfaceScope.expressive(
          child: const SettingsNovelReaderScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder fontCard = find.byKey(const ValueKey<String>('novel.font'));
    expect(fontCard, findsOneWidget);
    await tester.tap(find.text('字体样式').first);
    await tester.pumpAndSettle();

    // 打开加粗与下划线：两者的依赖项都应在「字体样式」卡片内。
    await tester.tap(find.widgetWithText(AppFilterChip, '加粗'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppFilterChip, '下划线'));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: fontCard,
        matching: find.byKey(const ValueKey<String>('novel.fontWeightFine')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: fontCard, matching: find.text('下划线样式')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: fontCard, matching: find.text('下划线颜色')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: fontCard, matching: find.text('下划线线宽')),
      findsOneWidget,
    );

    double topOf(Finder finder) => tester.getTopLeft(finder).dy;
    final double fontWeightTop =
        topOf(find.byKey(const ValueKey<String>('novel.fontWeightFine')));
    final double underlineStyleTop =
        topOf(find.descendant(of: fontCard, matching: find.text('下划线样式')));
    final double underlineColorTop =
        topOf(find.descendant(of: fontCard, matching: find.text('下划线颜色')));
    final double underlineThicknessTop =
        topOf(find.descendant(of: fontCard, matching: find.text('下划线线宽')));
    final double customFontTop =
        topOf(find.descendant(of: fontCard, matching: find.text('自定义字体')));
    expect(fontWeightTop, lessThan(underlineStyleTop));
    expect(underlineStyleTop, lessThan(underlineColorTop));
    expect(underlineColorTop, lessThan(underlineThicknessTop));
    expect(underlineThicknessTop, lessThan(customFontTop));

    // 关闭再打开下划线：依赖项原位回归，仍位于自定义字体之前。
    await tester.tap(find.widgetWithText(AppFilterChip, '下划线'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: fontCard, matching: find.text('下划线颜色')),
      findsNothing,
    );
    await tester.tap(find.widgetWithText(AppFilterChip, '下划线'));
    await tester.pumpAndSettle();
    expect(
      topOf(find.descendant(of: fontCard, matching: find.text('下划线颜色'))),
      lessThan(customFontTop),
    );

    // 「小说排版」卡片不再夹带下划线样式。
    await tester.tap(find.text('小说排版'));
    await tester.pumpAndSettle();
    final Finder typographyCard =
        find.byKey(const ValueKey<String>('novel.typography'));
    expect(
      find.descendant(of: typographyCard, matching: find.text('下划线样式')),
      findsNothing,
    );

    // 原「阴影与下划线」卡片已收拢为「阴影」，不再散落下划线参数。
    await tester.tap(find.text('阴影').first);
    await tester.pumpAndSettle();
    final Finder shadowCard =
        find.byKey(const ValueKey<String>('novel.shadowUnderline'));
    expect(
      find.descendant(of: shadowCard, matching: find.text('文字阴影')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: shadowCard, matching: find.text('下划线颜色')),
      findsNothing,
    );
    expect(
      find.descendant(of: shadowCard, matching: find.text('下划线线宽')),
      findsNothing,
    );
  });
}
