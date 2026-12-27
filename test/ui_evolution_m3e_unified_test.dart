import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/theme/app_theme.dart';
import 'package:nexhub/core/theme/app_tokens.dart';
import 'package:nexhub/core/theme/nex_expressive_theme.dart';
import 'package:nexhub/core/theme/nex_m3e.dart';
import 'package:nexhub/core/theme/nex_surface_scope.dart';
import 'package:nexhub/core/widgets/app_form_field.dart';
import 'package:nexhub/core/widgets/app_search_field.dart';
import 'package:nexhub/core/widgets/app_segmented_tabs.dart';
import 'package:nexhub/core/widgets/app_url_input_bar.dart';

Widget _host(Widget child, {bool expressive = true}) {
  final ThemeData base = AppTheme.light();
  return MaterialApp(
    theme: NexExpressiveTheme.resolve(base, expressive: expressive),
    home: Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(AppTokens.spaceMd),
        child: expressive
            ? NexSurfaceScope.expressive(child: child)
            : NexSurfaceScope.focus(child: child),
      ),
    ),
  );
}

RoundedRectangleBorder _shape(BorderRadiusGeometry expected) {
  return RoundedRectangleBorder(borderRadius: expected);
}

void main() {
  test('expressive 主题统一注入 M3E 形状与组件 variant', () {
    final ThemeData theme = NexExpressiveTheme.resolve(
      AppTheme.light(),
      expressive: true,
    );
    expect(
      theme.cardTheme.shape,
      _shape(const BorderRadius.all(Radius.circular(NexM3E.radiusExtraLarge))),
    );
    expect(
      theme.dialogTheme.shape,
      _shape(const BorderRadius.all(Radius.circular(NexM3E.radiusExtraLarge))),
    );
    expect(
      theme.popupMenuTheme.shape,
      _shape(const BorderRadius.all(Radius.circular(NexM3E.radiusLarge))),
    );
    expect(
      theme.snackBarTheme.shape,
      _shape(const BorderRadius.all(Radius.circular(NexM3E.radiusLarge))),
    );
    expect(theme.sliderTheme.trackHeight, 16);
    expect(theme.progressIndicatorTheme.color, theme.colorScheme.primary);
    final BoxDecoration indicator =
        theme.tabBarTheme.indicator! as BoxDecoration;
    expect(indicator.borderRadius, BorderRadius.circular(NexM3E.radiusFull));
    expect(theme.brightness, Brightness.light);
    // Expressive 字阶与顶部栏：更大更重，第一眼可感知。
    expect(theme.textTheme.displaySmall?.fontSize, 36);
    expect(theme.textTheme.displaySmall?.fontWeight, FontWeight.w800);
    expect(theme.textTheme.titleLarge?.fontSize, 22);
    expect(theme.textTheme.titleLarge?.fontWeight, FontWeight.w700);
    expect(theme.appBarTheme.toolbarHeight, 68);
    expect(theme.appBarTheme.titleTextStyle?.fontSize, 24);
    expect(theme.appBarTheme.titleTextStyle?.fontWeight, FontWeight.w800);
  });

  test('focus 主题回退标准 M3 形状与组件', () {
    final ThemeData theme = NexExpressiveTheme.resolve(
      AppTheme.light(),
      expressive: false,
    );
    expect(
      theme.cardTheme.shape,
      _shape(BorderRadius.circular(AppTokens.radiusLg)),
    );
    expect(
      theme.dialogTheme.shape,
      _shape(BorderRadius.circular(AppTokens.radiusLg)),
    );
    expect(theme.sliderTheme.trackHeight, isNull);
    expect(theme.progressIndicatorTheme.color, theme.colorScheme.primary);
    expect(theme.tabBarTheme.indicator, isNull);
    // Focus 回退标准 M3 字阶与标准顶部栏高度。
    expect(theme.textTheme.displaySmall?.fontSize, 32);
    expect(theme.textTheme.titleLarge?.fontSize, 19);
    expect(theme.appBarTheme.toolbarHeight, isNot(68));
  });

  testWidgets('搜索框：M3E 纯填充药丸，无主色描边包围', (tester) async {
    await tester.pumpWidget(_host(const AppSearchField(hint: '搜索')));
    final ColorScheme scheme = Theme.of(
      tester.element(find.byType(AppSearchField)),
    ).colorScheme;
    BoxDecoration decorationOf() => (tester
        .widget<AnimatedContainer>(find.byType(AnimatedContainer))
        .decoration! as BoxDecoration);

    expect(
        decorationOf().borderRadius, BorderRadius.circular(NexM3E.radiusFull));
    expect(decorationOf().border, isNull);
    expect(decorationOf().color, scheme.surfaceContainerHigh);
    // 高度固定为统一输入高度：与并排 40 视觉尺寸的图标按钮对齐。
    expect(
      tester.getSize(find.byType(AppSearchField)).height,
      AppTokens.inputHeight,
    );

    // 聚焦靠表面色加深 + 中性轻阴影，不出主色描边或主色上染。
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(decorationOf().border, isNull);
    expect(decorationOf().color, scheme.surfaceContainerHighest);
    expect(decorationOf().boxShadow, isNotNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      _host(const AppSearchField(hint: '搜索'), expressive: false),
    );
    final BoxDecoration focusDecoration = decorationOf();
    expect(
      focusDecoration.borderRadius,
      BorderRadius.circular(AppTokens.radiusMd),
    );
    expect(focusDecoration.border, isNull);
    expect(focusDecoration.color, scheme.surfaceContainerLow);
    expect(
      tester.getSize(find.byType(AppSearchField)).height,
      AppTokens.inputHeight,
    );
  });

  testWidgets('表单字段：expressive 大圆角填充，focus 回退圆角描边', (tester) async {
    await tester.pumpWidget(_host(const AppFormField(label: '地址')));
    final AnimatedContainer expressiveBox =
        tester.widget<AnimatedContainer>(find.byType(AnimatedContainer));
    expect(
      (expressiveBox.decoration! as BoxDecoration).borderRadius,
      BorderRadius.circular(NexM3E.radiusLarge),
    );

    await tester.pumpWidget(
      _host(const AppFormField(label: '地址'), expressive: false),
    );
    final AnimatedContainer focusBox =
        tester.widget<AnimatedContainer>(find.byType(AnimatedContainer));
    expect(
      (focusBox.decoration! as BoxDecoration).borderRadius,
      BorderRadius.circular(AppTokens.radiusMd),
    );
  });

  testWidgets('等宽分段：expressive 48 高全圆角，focus 保持 40 高', (tester) async {
    Widget tabs() => AppSegmentedTabs<int>(
          selected: const <int>{0},
          onSelectionChanged: (_) {},
          segments: const <ButtonSegment<int>>[
            ButtonSegment<int>(value: 0, label: Text('本地')),
            ButtonSegment<int>(value: 1, label: Text('收藏')),
          ],
        );
    await tester.pumpWidget(_host(tabs()));
    final Container expressiveContainer = tester.widget<Container>(
      find
          .descendant(
            of: find.byType(AppSegmentedTabs<int>),
            matching: find.byType(Container),
          )
          .first,
    );
    expect(expressiveContainer.constraints?.maxHeight, 48);
    expect(
      (expressiveContainer.decoration! as BoxDecoration).borderRadius,
      BorderRadius.circular(NexM3E.radiusFull),
    );

    await tester.pumpWidget(_host(tabs(), expressive: false));
    final Container focusContainer = tester.widget<Container>(
      find
          .descendant(
            of: find.byType(AppSegmentedTabs<int>),
            matching: find.byType(Container),
          )
          .first,
    );
    expect(focusContainer.constraints?.maxHeight, 40);
    expect(
      (focusContainer.decoration! as BoxDecoration).borderRadius,
      BorderRadius.circular(AppTokens.radiusSm),
    );
  });

  testWidgets('URL 输入条：expressive 药丸，focus 回退圆角', (tester) async {
    Widget bar() => AppUrlInputBar(
          hintText: 'https://example.com',
          submitLabel: '打开',
          onSubmit: (_) {},
        );
    await tester.pumpWidget(_host(bar()));
    TextField field = tester.widget<TextField>(find.byType(TextField));
    expect(
      (field.decoration!.border! as OutlineInputBorder).borderRadius,
      BorderRadius.circular(NexM3E.radiusFull),
    );

    await tester.pumpWidget(_host(bar(), expressive: false));
    field = tester.widget<TextField>(find.byType(TextField));
    expect(
      (field.decoration!.border! as OutlineInputBorder).borderRadius,
      BorderRadius.circular(AppTokens.radiusMd),
    );
  });
}
