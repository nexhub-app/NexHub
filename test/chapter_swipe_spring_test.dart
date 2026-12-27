/// 详情页章节列表左右滑动的 M3E 弹簧回弹验证。
///
/// 覆盖：
/// - expressive 表面松手后走弹簧回弹，带轻微过冲并最终收敛到 0；
/// - focus 表面与系统「减少动画」直接归位，不播放弹簧；
/// - 满滑仍按用户设置触发对应快捷动作。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/models/episode.dart';
import 'package:nexhub/core/theme/nex_surface_scope.dart';
import 'package:nexhub/core/widgets/chapter_list_section.dart';
import 'package:nexhub/generated/app_localizations.dart';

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
    localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
      AppLocalizations.delegate,
      DefaultMaterialLocalizations.delegate,
      DefaultWidgetsLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: reduceMotion),
      child: Scaffold(body: scoped),
    ),
  );
}

Widget _chapterList({
  required Future<void> Function(Episode, int) onToggleRead,
}) {
  return SizedBox(
    width: 400, // < compactBreakpoint(600)，启用左右滑动快捷动作
    child: ChapterListSection(
      chapters: const <Episode>[
        Episode(id: 'c1', title: '第 1 章', url: 'https://example.invalid/1'),
      ],
      onTapChapter: (_, __) {},
      onToggleRead: onToggleRead,
      onDownloadChapter: (_, __) async {},
    ),
  );
}

/// 动作层里露出的图标（白色图标）。
Finder _actionIcon() => find.descendant(
      of: find.byWidgetPredicate(
        (Widget w) => w.runtimeType.toString() == '_SwipeActionRow',
      ),
      matching: find.byWidgetPredicate(
        (Widget w) => w is Icon && w.color == Colors.white,
      ),
    );

/// 取条目层（Transform.translate）当前的水平位移。
double _rowDx(WidgetTester tester) {
  final Transform transform = find
      .ancestor(
        of: find.byType(ListTile),
        matching: find.byType(Transform),
      )
      .first
      .evaluate()
      .single
      .widget as Transform;
  return transform.transform.storage[12];
}

/// 分步水平拖动（一次大跳会先被 touchSlop 吃掉而进不了拖拽态）。
Future<TestGesture> _dragBy(
  WidgetTester tester,
  Offset offset, {
  int steps = 6,
}) async {
  final Offset center = tester.getCenter(find.byType(ListTile));
  final TestGesture gesture = await tester.startGesture(center);
  for (int step = 1; step <= steps; step++) {
    await gesture.moveBy(Offset(offset.dx / steps, offset.dy / steps));
    await tester.pump(const Duration(milliseconds: 16));
  }
  return gesture;
}

Future<List<double>> _swipeAndSample(
  WidgetTester tester, {
  required Offset offset,
}) async {
  final TestGesture gesture = await _dragBy(tester, offset);
  final double dragged = _rowDx(tester);
  expect(dragged, offset.dx > 0 ? greaterThan(10) : lessThan(-10));

  await gesture.up();
  final List<double> samples = <double>[];
  for (int i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    samples.add(_rowDx(tester));
  }
  return samples;
}

void main() {
  testWidgets('expressive 表面左右滑动松手走弹簧回弹并带轻微过冲',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(_chapterList(onToggleRead: (_, __) async {})),
    );
    await tester.pumpAndSettle();

    // 右滑：弹簧回到 0 时越过原位形成轻微反向过冲，再收敛。
    final List<double> right = await _swipeAndSample(
      tester,
      offset: const Offset(60, 0),
    );
    expect(right.any((double dx) => dx < -0.2), isTrue,
        reason: '右滑回弹应越过原位产生弹簧过冲');
    await tester.pumpAndSettle();
    expect(_rowDx(tester), closeTo(0, 0.01));

    // 左滑：对称弹簧过冲。
    final List<double> left = await _swipeAndSample(
      tester,
      offset: const Offset(-60, 0),
    );
    expect(left.any((double dx) => dx > 0.2), isTrue,
        reason: '左滑回弹应越过原位产生弹簧过冲');
    await tester.pumpAndSettle();
    expect(_rowDx(tester), closeTo(0, 0.01));
  });

  testWidgets('focus 表面与减少动画直接归位，不播放弹簧',
      (WidgetTester tester) async {
    for (final bool reduceMotion in <bool>[true, false]) {
      await tester.pumpWidget(
        _host(
          _chapterList(onToggleRead: (_, __) async {}),
          style:
              reduceMotion ? NexSurfaceStyle.expressive : NexSurfaceStyle.focus,
          reduceMotion: reduceMotion,
        ),
      );
      await tester.pumpAndSettle();

      final TestGesture gesture = await _dragBy(
        tester,
        const Offset(60, 0),
      );
      expect(_rowDx(tester), greaterThan(10));
      await gesture.up();
      await tester.pump();
      expect(_rowDx(tester), 0,
          reason: 'focus / reduceMotion 下应立即归位，无弹簧过冲');
    }
  });

  testWidgets('松手回弹过程中动作图标不会反复闪现', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(_chapterList(onToggleRead: (_, __) async {})),
    );
    await tester.pumpAndSettle();

    final TestGesture gesture = await _dragBy(
      tester,
      const Offset(80, 0),
    );
    expect(_actionIcon(), findsOneWidget);
    await gesture.up();

    bool disappeared = false;
    for (int i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (_actionIcon().evaluate().isEmpty) {
        disappeared = true;
      } else if (disappeared) {
        fail('回弹越过原位后动作图标不应再次出现（第 $i 帧）');
      }
    }
    expect(disappeared, isTrue);
  });

  testWidgets('拖拽展开时动作按钮尺寸与图标相对位置固定不变',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(_chapterList(onToggleRead: (_, __) async {})),
    );
    await tester.pumpAndSettle();

    final TestGesture gesture = await _dragBy(
      tester,
      const Offset(60, 0),
    );
    final List<double> relativeIconCenters = <double>[];
    for (int step = 0; step < 4; step++) {
      await gesture.moveBy(const Offset(8, 0));
      await tester.pump(const Duration(milliseconds: 16));
      if (_actionIcon().evaluate().isEmpty) continue;
      final Finder button = find.ancestor(
        of: _actionIcon(),
        matching: find.byType(Container),
      );
      expect(tester.getSize(button.first).width, 72);
      final double iconCenter = tester.getCenter(_actionIcon()).dx;
      // 图标中心相对条目左边缘恒为半个动作槽宽（36）。
      relativeIconCenters.add(iconCenter - _rowDx(tester));
    }
    expect(relativeIconCenters.length, greaterThan(1));
    for (final double relative in relativeIconCenters) {
      expect(relative, closeTo(relativeIconCenters.first, 0.01));
    }
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('满滑仍触发对应快捷动作', (WidgetTester tester) async {
    int readCalls = 0;
    await tester.pumpWidget(
      _host(_chapterList(onToggleRead: (_, __) async {
        readCalls++;
      })),
    );
    await tester.pumpAndSettle();

    await _swipeAndSample(tester, offset: const Offset(100, 0));
    expect(readCalls, 1);
    await tester.pumpAndSettle();
    expect(_rowDx(tester), closeTo(0, 0.01));
  });
}
