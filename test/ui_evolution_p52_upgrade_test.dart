import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/theme/nex_expressive_theme.dart';
import 'package:nexhub/core/theme/nex_surface_scope.dart';
import 'package:nexhub/core/widgets/app_animations.dart';

Widget _host(
  Widget child, {
  NexSurfaceStyle style = NexSurfaceStyle.expressive,
  bool reduceMotion = false,
}) {
  final Widget scoped = style == NexSurfaceStyle.focus
      ? NexSurfaceScope.focus(child: child)
      : NexSurfaceScope.expressive(child: child);
  return MaterialApp(
    theme: ThemeData(useMaterial3: true),
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: reduceMotion),
      child: Scaffold(body: scoped),
    ),
  );
}

Future<ThemeData> _captureTheme(
  WidgetTester tester, {
  required NexSurfaceStyle style,
  bool reduceMotion = false,
}) async {
  ThemeData? captured;
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduceMotion),
        child: style == NexSurfaceStyle.focus
            ? NexSurfaceScope.focus(
                child: Builder(
                  builder: (BuildContext context) {
                    captured = Theme.of(context);
                    return const SizedBox.shrink();
                  },
                ),
              )
            : NexSurfaceScope.expressive(
                child: Builder(
                  builder: (BuildContext context) {
                    captured = Theme.of(context);
                    return const SizedBox.shrink();
                  },
                ),
              ),
      ),
    ),
  );
  return captured!;
}

Finder _pulseTransform() => find.descendant(
      of: find.byType(AppValuePulse),
      matching: find.byType(Transform),
    );

double _pulseScale(WidgetTester tester) {
  final Transform transform = tester.widget<Transform>(_pulseTransform().first);
  return transform.transform.storage[0];
}

void main() {
  group('P5.2 material_ui 1.14.0 弹簧 API', () {
    test('Springs 常量可访问且与 M3E 曲线对应', () {
      expect(Springs.expressiveDefaultSpatial, isA<SpringDescription>());
      expect(Springs.expressiveFastSpatial, isA<SpringDescription>());
      expect(Springs.standardDefaultSpatial, isA<SpringDescription>());
      expect(Springs.expressiveDefaultSpatial.stiffness, greaterThan(0));
      expect(
        Springs.expressiveDefaultSpatial.stiffness,
        isNot(Springs.standardDefaultSpatial.stiffness),
      );
    });

    test('NexExpressiveTheme.resolve 只切换按钮 variant 并保留 style', () {
      const ButtonStyle style = ButtonStyle(
        minimumSize: WidgetStatePropertyAll<Size>(Size(64, 40)),
      );
      final ThemeData base = ThemeData(
        useMaterial3: true,
        elevatedButtonTheme: const ElevatedButtonThemeData(style: style),
      );
      final ThemeData resolved =
          NexExpressiveTheme.resolve(base, expressive: true);
      expect(resolved.elevatedButtonTheme.variant,
          StyleVariant.material3Expressive);
      expect(resolved.elevatedButtonTheme.style, style);
      final ThemeData standard =
          NexExpressiveTheme.resolve(base, expressive: false);
      expect(standard.elevatedButtonTheme.variant, StyleVariant.material3);
    });
  });

  group('P5.2 作用域按钮 variant', () {
    testWidgets('expressive 下五类按钮主题使用 M3E variant', (tester) async {
      final ThemeData theme = await _captureTheme(
        tester,
        style: NexSurfaceStyle.expressive,
      );
      expect(
          theme.elevatedButtonTheme.variant, StyleVariant.material3Expressive);
      expect(theme.filledButtonTheme.variant, StyleVariant.material3Expressive);
      expect(
          theme.outlinedButtonTheme.variant, StyleVariant.material3Expressive);
      expect(theme.textButtonTheme.variant, StyleVariant.material3Expressive);
      expect(theme.iconButtonTheme.variant, StyleVariant.material3Expressive);
    });

    testWidgets('focus 回退标准 M3 variant，减少动画保留 expressive variant',
        (tester) async {
      final ThemeData focus = await _captureTheme(
        tester,
        style: NexSurfaceStyle.focus,
      );
      expect(focus.elevatedButtonTheme.variant, StyleVariant.material3);
      expect(focus.iconButtonTheme.variant, StyleVariant.material3);
      expect(focus.textButtonTheme.variant, StyleVariant.material3);

      final ThemeData reduced = await _captureTheme(
        tester,
        style: NexSurfaceStyle.expressive,
        reduceMotion: true,
      );
      expect(reduced.elevatedButtonTheme.variant,
          StyleVariant.material3Expressive);
      expect(reduced.iconButtonTheme.variant, StyleVariant.material3Expressive);
    });

    testWidgets('focus 覆盖父级 expressive 且作用域 API 仍可读取', (tester) async {
      NexSurfaceStyle? outer;
      NexSurfaceStyle? inner;
      ThemeData? innerTheme;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: NexSurfaceScope.expressive(
            child: Builder(
              builder: (BuildContext outerContext) {
                outer = NexSurfaceScope.of(outerContext);
                return NexSurfaceScope.focus(
                  child: Builder(
                    builder: (BuildContext innerContext) {
                      inner = NexSurfaceScope.of(innerContext);
                      innerTheme = Theme.of(innerContext);
                      return const SizedBox.shrink();
                    },
                  ),
                );
              },
            ),
          ),
        ),
      );
      expect(outer, NexSurfaceStyle.expressive);
      expect(inner, NexSurfaceStyle.focus);
      expect(innerTheme!.elevatedButtonTheme.variant, StyleVariant.material3);
    });
  });

  group('P5.2 AppValuePulse 物理弹簧', () {
    testWidgets('expressive 下从 from 起跳并回弹到 1.0', (tester) async {
      await tester.pumpWidget(
        _host(
          const AppValuePulse(
            trigger: 0,
            from: 0.8,
            child: SizedBox(width: 24, height: 24),
          ),
        ),
      );
      expect(_pulseScale(tester), closeTo(0.8, 0.001));
      await tester.pump(const Duration(milliseconds: 30));
      expect(_pulseScale(tester), greaterThan(0.8));
      await tester.pumpAndSettle();
      expect(_pulseScale(tester), closeTo(1.0, 0.001));
    });

    testWidgets('trigger 变化会重播脉冲', (tester) async {
      Widget build(int trigger) => _host(
            AppValuePulse(
              trigger: trigger,
              from: 0.8,
              child: const SizedBox(width: 24, height: 24),
            ),
          );
      await tester.pumpWidget(build(0));
      await tester.pumpAndSettle();
      expect(_pulseScale(tester), closeTo(1.0, 0.001));

      await tester.pumpWidget(build(1));
      expect(_pulseScale(tester), closeTo(0.8, 0.001));
      await tester.pumpAndSettle();
      expect(_pulseScale(tester), closeTo(1.0, 0.001));
    });

    testWidgets('focus 下不挂载 Transform 且无瞬态动画回调', (tester) async {
      await tester.pumpWidget(
        _host(
          const AppValuePulse(
            trigger: 0,
            from: 0.8,
            child: SizedBox(width: 24, height: 24),
          ),
          style: NexSurfaceStyle.focus,
        ),
      );
      expect(_pulseTransform(), findsNothing);
      expect(tester.binding.transientCallbackCount, 0);

      await tester.pumpWidget(
        _host(
          const AppValuePulse(
            trigger: 1,
            from: 0.8,
            child: SizedBox(width: 24, height: 24),
          ),
          style: NexSurfaceStyle.focus,
        ),
      );
      expect(_pulseTransform(), findsNothing);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('减少动画下不挂载 Transform，静态底色保留', (tester) async {
      await tester.pumpWidget(
        _host(
          const AppValuePulse(
            trigger: 0,
            from: 0.8,
            color: Colors.red,
            child: SizedBox(width: 24, height: 24),
          ),
          reduceMotion: true,
        ),
      );
      expect(_pulseTransform(), findsNothing);
      expect(tester.binding.transientCallbackCount, 0);
      final Container container = tester.widget<Container>(
        find.descendant(
          of: find.byType(AppValuePulse),
          matching: find.byType(Container),
        ),
      );
      expect((container.decoration! as BoxDecoration).color, Colors.red);
    });

    testWidgets('expressive 动画中途切到 focus 会停止并复位到终态', (tester) async {
      Widget build(NexSurfaceStyle style) => _host(
            const AppValuePulse(
              trigger: 0,
              from: 0.8,
              child: SizedBox(width: 24, height: 24),
            ),
            style: style,
          );
      await tester.pumpWidget(build(NexSurfaceStyle.expressive));
      await tester.pump(const Duration(milliseconds: 20));
      expect(_pulseTransform(), findsOneWidget);
      expect(tester.binding.transientCallbackCount, greaterThan(0));

      await tester.pumpWidget(build(NexSurfaceStyle.focus));
      expect(_pulseTransform(), findsNothing);
      expect(tester.binding.transientCallbackCount, 0);

      // 再切回 expressive 时重新播放一次脉冲并正常收敛。
      await tester.pumpWidget(build(NexSurfaceStyle.expressive));
      expect(_pulseScale(tester), closeTo(0.8, 0.001));
      await tester.pumpAndSettle();
      expect(_pulseScale(tester), closeTo(1.0, 0.001));
    });
  });
}
