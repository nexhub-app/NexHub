import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/features/player/presentation/video_auto_next_countdown.dart';

void main() {
  testWidgets('自动连播倒计时为左下角左对齐紧凑条，不再居中', (WidgetTester tester) async {
    final ValueNotifier<int> left = ValueNotifier<int>(5);
    bool cancelled = false;
    addTearDown(left.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 400,
            child: Align(
              alignment: Alignment.bottomLeft,
              child: PlayerAutoNextCountdown(
                leftListenable: left,
                totalSeconds: 5,
                labelBuilder: (int value) => '5 秒后播放下一集',
                cancelLabel: '取消',
                onCancel: () => cancelled = true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder pill = find.byKey(const Key('player_auto_next_countdown'));
    expect(pill, findsOneWidget);
    final Rect pillRect = tester.getRect(pill);
    // 左下角、按内容自适应宽度：不铺满整行，也不在屏幕中央。
    expect(pillRect.left, lessThan(24));
    expect(pillRect.width, lessThan(420));
    expect(pillRect.bottom, closeTo(400, 0.5));

    final Text label = tester.widget<Text>(
      find.byKey(const Key('player_auto_next_label')),
    );
    expect(label.textAlign, TextAlign.start);
    expect(label.data, '5 秒后播放下一集');

    final CircularProgressIndicator progress =
        tester.widget<CircularProgressIndicator>(
      find.byKey(const Key('player_auto_next_progress')),
    );
    expect(progress.value, closeTo(1.0, 0.001));

    await tester.tap(find.byKey(const Key('player_auto_next_cancel')));
    expect(cancelled, isTrue);
  });

  testWidgets('倒计时逐秒刷新并平滑淡出，取消后不残留', (WidgetTester tester) async {
    final ValueNotifier<int> left = ValueNotifier<int>(5);
    addTearDown(left.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomLeft,
            child: PlayerAutoNextCountdown(
              leftListenable: left,
              totalSeconds: 5,
              labelBuilder: (int value) => '${value}s',
              cancelLabel: '取消',
              onCancel: () {
                left.value = 0;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('5s'), findsOneWidget);

    left.value = 4;
    await tester.pump();
    expect(find.text('4s'), findsOneWidget);
    final CircularProgressIndicator progress =
        tester.widget<CircularProgressIndicator>(
      find.byKey(const Key('player_auto_next_progress')),
    );
    expect(progress.value, closeTo(0.8, 0.001));

    await tester.tap(find.byKey(const Key('player_auto_next_cancel')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    // 淡出期间保留旧内容，避免瞬间消失造成突兀跳变。
    expect(
      find.byKey(const Key('player_auto_next_countdown'), skipOffstage: false),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('player_auto_next_countdown')), findsNothing);
  });
}
