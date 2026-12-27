import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/theme/nex_surface_scope.dart';
import 'package:nexhub/core/widgets/app_alert_dialog.dart';
import 'package:nexhub/core/widgets/app_animations.dart';
import 'package:nexhub/core/widgets/app_card.dart';
import 'package:nexhub/core/widgets/app_filter_chip.dart';
import 'package:nexhub/core/widgets/app_icon_button.dart';
import 'package:nexhub/core/widgets/app_loading_indicator.dart';

Widget _host(Widget child,
    {NexSurfaceStyle style = NexSurfaceStyle.expressive,
    bool reduceMotion = false}) {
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

void main() {
  group('NexSurfaceScope', () {
    testWidgets('默认 expressive，focus 子树覆盖父级', (tester) async {
      NexSurfaceStyle? outer;
      NexSurfaceStyle? inner;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (BuildContext context) {
              outer = NexSurfaceScope.of(context);
              return NexSurfaceScope.focus(
                child: Builder(
                  builder: (BuildContext innerContext) {
                    inner = NexSurfaceScope.of(innerContext);
                    return const SizedBox.shrink();
                  },
                ),
              );
            },
          ),
        ),
      );
      expect(outer, NexSurfaceStyle.expressive);
      expect(inner, NexSurfaceStyle.focus);
    });

    testWidgets('关闭动效会禁用 expressive 动效许可', (tester) async {
      bool? allowed;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (BuildContext context) {
              return MediaQuery(
                data: const MediaQueryData(disableAnimations: true),
                child: NexSurfaceScope.expressive(
                  child: Builder(
                    builder: (BuildContext innerContext) {
                      allowed =
                          NexSurfaceScope.allowsExpressiveMotion(innerContext);
                      return const SizedBox.shrink();
                    },
                  ),
                ),
              );
            },
          ),
        ),
      );
      expect(allowed, isFalse);
    });
  });

  group('AppIconButton', () {
    testWidgets('expressive 使用 M3E 图标按钮，focus 与减少动画回退标准 M3', (tester) async {
      Future<StyleVariant?> pumpVariant({
        required NexSurfaceStyle style,
        bool reduceMotion = false,
      }) async {
        await tester.pumpWidget(
          _host(
            AppIconButton(icon: Icons.add, tooltip: 'add', onPressed: () {}),
            style: style,
            reduceMotion: reduceMotion,
          ),
        );
        final BuildContext buttonContext =
            tester.element(find.byType(IconButton));
        return Theme.of(buttonContext).iconButtonTheme.variant;
      }

      expect(await pumpVariant(style: NexSurfaceStyle.expressive),
          StyleVariant.material3Expressive);
      expect(
        await pumpVariant(style: NexSurfaceStyle.focus),
        isNot(StyleVariant.material3Expressive),
      );
      expect(
        await pumpVariant(
            style: NexSurfaceStyle.expressive, reduceMotion: true),
        StyleVariant.material3Expressive,
      );

      // 按压弹簧在 focus / 减少动效下完全不挂载。
      await tester.pumpWidget(
        _host(
          AppIconButton(icon: Icons.add, tooltip: 'add', onPressed: () {}),
          style: NexSurfaceStyle.focus,
        ),
      );
      expect(find.byType(AnimatedScale), findsNothing);
      await tester.pumpWidget(
        _host(
          AppIconButton(icon: Icons.add, tooltip: 'add', onPressed: () {}),
          reduceMotion: true,
        ),
      );
      expect(find.byType(AnimatedScale), findsNothing);
    });
  });

  group('AppCard / AppAlertDialog / AppFilterChip', () {
    testWidgets('卡片与对话框在 expressive 使用大圆角，focus 回退标准 M3', (tester) async {
      Future<double> pumpCardRadius(NexSurfaceStyle style) async {
        await tester.pumpWidget(
          _host(
            const AppCard(child: SizedBox(width: 120, height: 60)),
            style: style,
          ),
        );
        final Material material = tester.widget<Material>(
          find
              .descendant(
                of: find.byType(AppCard),
                matching: find.byType(Material),
              )
              .first,
        );
        final RoundedRectangleBorder shape =
            material.shape! as RoundedRectangleBorder;
        return (shape.borderRadius as BorderRadius).topLeft.x;
      }

      expect(await pumpCardRadius(NexSurfaceStyle.expressive), 28);
      expect(await pumpCardRadius(NexSurfaceStyle.focus), 16);

      await tester.pumpWidget(
        _host(
          const AppAlertDialog(
            title: Text('Title'),
            content: Text('Body'),
          ),
        ),
      );
      final AlertDialog expressiveDialog =
          tester.widget<AlertDialog>(find.byType(AlertDialog));
      final RoundedRectangleBorder dialogShape =
          expressiveDialog.shape! as RoundedRectangleBorder;
      expect((dialogShape.borderRadius as BorderRadius).topLeft.x, 28);
      // expressive + 默认动效：内容弹性入场存在。
      expect(
        find.descendant(
          of: find.byType(AppSheetBody),
          matching: find.byType(FadeTransition),
        ),
        findsOneWidget,
      );
      // 让 Entrance 的零延迟任务与入场动画跑完，避免残留 Timer。
      await tester.pump(const Duration(milliseconds: 600));

      await tester.pumpWidget(
        _host(
          const AppAlertDialog(
            title: Text('Title'),
            content: Text('Body'),
          ),
          style: NexSurfaceStyle.focus,
        ),
      );
      final AlertDialog focusDialog =
          tester.widget<AlertDialog>(find.byType(AlertDialog));
      expect(focusDialog.shape, isNull);
      expect(
        find.descendant(
          of: find.byType(AppSheetBody),
          matching: find.byType(FadeTransition),
        ),
        findsNothing,
      );

      await tester.pumpWidget(
        _host(
          const AppAlertDialog(
            title: Text('Title'),
            content: Text('Body'),
          ),
          reduceMotion: true,
        ),
      );
      expect(
        find.descendant(
          of: find.byType(AppSheetBody),
          matching: find.byType(FadeTransition),
        ),
        findsNothing,
      );
    });

    testWidgets('筛选芯片 expressive 用标准药丸胶囊，focus 回退标准 ChoiceChip',
        (tester) async {
      bool tapped = false;
      await tester.pumpWidget(
        _host(
          AppFilterChip(
            label: const Text('筛选项'),
            selected: false,
            onSelected: (_) => tapped = true,
          ),
        ),
      );
      expect(
        tester.widget<ChoiceChip>(find.byType(ChoiceChip)).shape,
        isA<StadiumBorder>(),
      );
      await tester.tap(find.text('筛选项'));
      expect(tapped, isTrue);

      await tester.pumpWidget(
        _host(
          AppFilterChip(
            label: const Text('筛选项'),
            selected: true,
            onSelected: (_) {},
          ),
          style: NexSurfaceStyle.focus,
        ),
      );
      expect(tester.widget<ChoiceChip>(find.byType(ChoiceChip)).shape, isNull);

      await tester.pumpWidget(
        _host(
          AppFilterChip(
            multiSelect: true,
            label: const Text('多选'),
            selected: false,
            onSelected: (_) {},
          ),
        ),
      );
      expect(
        tester.widget<FilterChip>(find.byType(FilterChip)).shape,
        isA<StadiumBorder>(),
      );
    });

    testWidgets('加载态在 focus / 减少动效下静止，expressive 使用官方变形加载', (tester) async {
      await tester.pumpWidget(
        _host(
          const AppLoadingIndicator(message: '加载中'),
          style: NexSurfaceStyle.focus,
        ),
      );
      // 静止态不生成 Transform.translate / scale，也不应持续请求帧。
      expect(
        find.descendant(
          of: find.byType(AppBouncingDots),
          matching: find.byType(Transform),
        ),
        findsNothing,
      );
      expect(tester.binding.transientCallbackCount, 0);

      await tester.pumpWidget(
        _host(
          const AppLoadingIndicator(message: '加载中'),
          reduceMotion: true,
        ),
      );
      expect(
        find.descendant(
          of: find.byType(AppBouncingDots),
          matching: find.byType(Transform),
        ),
        findsNothing,
      );
      expect(tester.binding.transientCallbackCount, 0);

      await tester.pumpWidget(
        _host(const AppLoadingIndicator(message: '加载中')),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(LoadingIndicator), findsOneWidget);
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      // 释放无限动画，避免测试结束仍有 Ticker 存活。
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('focus 浮层', () {
    testWidgets('focus 对话框、底部弹层与弹出菜单保持在 focus 子树', (tester) async {
      NexSurfaceStyle? dialogStyle;
      NexSurfaceStyle? dialogChildStyle;
      NexSurfaceStyle? sheetStyle;
      NexSurfaceStyle? menuItemStyle;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NexSurfaceScope.expressive(
              child: NexSurfaceScope.focus(
                child: Builder(
                  builder: (BuildContext context) {
                    return Column(
                      children: <Widget>[
                        TextButton(
                          onPressed: () async {
                            await showNexFocusDialog<String>(
                              context: context,
                              builder: (BuildContext dialogContext) {
                                dialogStyle = NexSurfaceScope.of(dialogContext);
                                return AppAlertDialog(
                                  title: const Text('Focus Dialog'),
                                  content: Builder(
                                    builder: (BuildContext childContext) {
                                      dialogChildStyle =
                                          NexSurfaceScope.of(childContext);
                                      return const Text('Dialog Body');
                                    },
                                  ),
                                  actions: <Widget>[
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.of(dialogContext)
                                              .pop('dialog-ok'),
                                      child: const Text('Dialog OK'),
                                    ),
                                  ],
                                );
                              },
                            );
                          },
                          child: const Text('open-dialog'),
                        ),
                        TextButton(
                          onPressed: () {
                            showNexFocusModalBottomSheet<String>(
                              context: context,
                              builder: (BuildContext sheetContext) {
                                sheetStyle = NexSurfaceScope.of(sheetContext);
                                return const SizedBox(
                                  height: 160,
                                  child: Center(child: Text('Focus Sheet')),
                                );
                              },
                            );
                          },
                          child: const Text('open-sheet'),
                        ),
                        PopupMenuButton<String>(
                          tooltip: 'more',
                          onSelected: (_) {},
                          itemBuilder: (BuildContext menuContext) =>
                              <PopupMenuEntry<String>>[
                            PopupMenuItem<String>(
                              value: 'a',
                              child: Builder(
                                builder: (BuildContext itemContext) {
                                  menuItemStyle =
                                      NexSurfaceScope.of(itemContext);
                                  return const Text('Menu Action');
                                },
                              ),
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open-dialog'));
      await tester.pumpAndSettle();
      expect(find.text('Focus Dialog'), findsOneWidget);
      expect(dialogStyle, NexSurfaceStyle.focus);
      expect(dialogChildStyle, NexSurfaceStyle.focus);
      expect(
        tester.widget<AlertDialog>(find.byType(AlertDialog)).shape,
        isNull,
      );
      await tester.tap(find.text('Dialog OK'));
      await tester.pumpAndSettle();
      expect(find.text('Focus Dialog'), findsNothing);

      await tester.tap(find.text('open-sheet'));
      await tester.pumpAndSettle();
      expect(find.text('Focus Sheet'), findsOneWidget);
      expect(sheetStyle, NexSurfaceStyle.focus);
      // 点击遮罩关闭底部弹层。
      await tester.tapAt(const Offset(400, 40));
      await tester.pumpAndSettle();
      expect(find.text('Focus Sheet'), findsNothing);

      await tester.tap(find.byTooltip('more'));
      await tester.pumpAndSettle();
      expect(find.text('Menu Action'), findsOneWidget);
      expect(menuItemStyle, NexSurfaceStyle.focus);
      await tester.tap(find.text('Menu Action'));
      await tester.pumpAndSettle();
    });

    test('三屏源码均包裹 focus，且不再直接打开根层浮层', () {
      const List<String> screens = <String>[
        'lib/features/novel/presentation/novel_reader_screen.dart',
        'lib/features/manga/presentation/comic_reader_screen.dart',
        'lib/features/player/presentation/video_player_screen.dart',
      ];
      for (final String path in screens) {
        final String source = File(path).readAsStringSync();
        expect(source, contains('return NexSurfaceScope.focus('),
            reason: '$path 应包裹 focus');
        expect(source, isNot(contains('showDialog<')),
            reason: '$path 不应直接使用根层 showDialog');
        expect(source, isNot(contains('showModalBottomSheet<')),
            reason: '$path 不应直接使用根层 showModalBottomSheet');
      }
    });
  });
}
