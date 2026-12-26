// 悬浮底栏滚动显隐状态机：向下滚累计收起、向上滚累计弹出、回顶强制展开。

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/widgets/app_nav_bar.dart';

void main() {
  group('NavBarAutoHideState', () {
    test('默认展开', () {
      expect(NavBarAutoHideState().hidden, isFalse);
    });

    test('向下滚动累计达到阈值才收起，未达阈值不触发', () {
      final NavBarAutoHideState s = NavBarAutoHideState();
      expect(s.handleScrollDelta(10), isFalse);
      expect(s.hidden, isFalse);
      expect(s.handleScrollDelta(10), isTrue); // 累计 20 ≥ 16
      expect(s.hidden, isTrue);
    });

    test('收起后向上滚动累计达到阈值就弹出（阈值更小）', () {
      final NavBarAutoHideState s = NavBarAutoHideState();
      s.handleScrollDelta(20);
      expect(s.hidden, isTrue);

      expect(s.handleScrollDelta(-4), isFalse);
      expect(s.hidden, isTrue);
      expect(s.handleScrollDelta(-4), isTrue); // 累计 8 ≥ 8
      expect(s.hidden, isFalse);
    });

    test('反向滚动重置累计，避免来回抖动', () {
      final NavBarAutoHideState s = NavBarAutoHideState();
      expect(s.handleScrollDelta(12), isFalse);
      expect(s.handleScrollDelta(-30), isFalse); // 反向重置
      expect(s.handleScrollDelta(12), isFalse); // 重新累计，未达 16
      expect(s.hidden, isFalse);
    });

    test('回到顶部（pixels ≤ 0）强制弹出', () {
      final NavBarAutoHideState s = NavBarAutoHideState();
      s.handleScrollDelta(20);
      expect(s.hidden, isTrue);
      expect(s.handleScrollDelta(1, pixels: 0), isTrue);
      expect(s.hidden, isFalse);
    });

    test('expand 强制展开，重复调用不再通知', () {
      final NavBarAutoHideState s = NavBarAutoHideState();
      expect(s.expand(), isFalse);
      s.handleScrollDelta(20);
      expect(s.expand(), isTrue);
      expect(s.expand(), isFalse);
      expect(s.hidden, isFalse);
    });
  });
}
