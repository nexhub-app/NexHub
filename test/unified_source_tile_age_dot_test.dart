import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/core/widgets/source_age_dot.dart';
import 'package:nexhub/core/widgets/unified_source_tile.dart';
import 'package:nexhub/generated/app_localizations.dart';

/// 源管理列表的年龄分级展示：名称前的色点（与在线列表一致），
/// 不再是标题下方的文字 Chip。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpTile(
    WidgetTester tester, {
    SourceAgeRating? ageRating,
    String name = '测试源',
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const <Locale>[Locale('zh'), Locale('en')],
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: Scaffold(
          body: UnifiedSourceTile(
            name: name,
            url: 'https://example.com',
            deprecatedLabel: '弃用',
            mirrorSettingsTooltip: '镜像设置',
            ageRating: ageRating,
          ),
        ),
      ),
    );
  }

  testWidgets('年龄分级显示为名称前的色点（成人=error 色）', (WidgetTester tester) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    await pumpTile(tester, ageRating: SourceAgeRating.mature);

    // 色点出现且只出现一个。
    expect(find.byType(SourceAgeDot), findsOneWidget);
    // 不再有「成人 (18+)」文字 Chip。
    expect(find.text('成人 (18+)'), findsNothing);

    // 颜色与在线列表一致：mature => colorScheme.error。
    final BuildContext ctx = tester.element(find.byType(UnifiedSourceTile));
    final Color expected = Theme.of(ctx).colorScheme.error;
    final Container dotBox = tester.widget<Container>(
      find.descendant(
        of: find.byType(SourceAgeDot),
        matching: find.byType(Container),
      ),
    );
    expect((dotBox.decoration! as BoxDecoration).color, expected);

    // 无障碍文案保留（色点本身不显示文字）。
    expect(
      find.byWidgetPredicate(
        (Widget w) => w is Semantics && w.properties.label == '成人 (18+)',
      ),
      findsOneWidget,
    );

    semantics.dispose();
  });

  testWidgets('色点位于名称左侧且与名称行垂直居中', (WidgetTester tester) async {
    await pumpTile(tester, ageRating: SourceAgeRating.teen);

    final Rect dot = tester.getRect(find.byType(SourceAgeDot));
    final Rect name = tester.getRect(find.text('测试源'));

    // 色点在名称左边（中间留 spaceSm 间距）。
    expect(dot.right, lessThanOrEqualTo(name.left));
    expect(name.left - dot.right, lessThanOrEqualTo(16));
    // 与名称首行垂直居中。
    expect((dot.center.dy - name.center.dy).abs(), lessThan(3));
  });

  testWidgets('未声明年龄分级时不显示色点', (WidgetTester tester) async {
    await pumpTile(tester);

    expect(find.byType(SourceAgeDot), findsNothing);
    expect(find.text('测试源'), findsOneWidget);
  });
}
