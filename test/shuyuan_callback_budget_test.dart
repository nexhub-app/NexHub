/// 事件回调的时限分档（基准 `SourceCallBack` 三个入口）。
///
/// `callBackBook` 是整次回调 60 秒、`callBackSource` 30 秒、`callBackBtn`
/// 不设上限（沙箱保留引擎按次预算兜底）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/source_callback_budget.dart';

void main() {
  final DateTime now = DateTime(2026, 12, 4, 18, 0, 0);

  test('书籍 / 阅读进度事件：整次回调 60 秒', () {
    for (final String event in <String>[
      'addBookShelf',
      'delBookShelf',
      'startRead',
      'saveRead',
      'endRead',
      'startShelfRefresh',
      'endShelfRefresh',
    ]) {
      expect(
        shuyuanCallbackDeadline(event, now: now),
        now.add(const Duration(seconds: 60)),
        reason: event,
      );
    }
  });

  test('源级事件：30 秒', () {
    expect(
      shuyuanCallbackDeadline('addBookSource', now: now),
      now.add(const Duration(seconds: 30)),
    );
  });

  test('按钮类事件不设总时限（沿用引擎按次预算）', () {
    for (final String event in <String>[
      'clickAuthor',
      'longClickAuthor',
      'clickCustomButton',
      'clickCopyBookUrl',
      'clickCopyTocUrl',
      'clickCopyPlayUrl',
      'clickClearCache',
    ]) {
      expect(shuyuanCallbackDeadline(event, now: now), isNull, reason: event);
    }
  });

  test('未知事件不额外限制', () {
    expect(shuyuanCallbackDeadline('', now: now), isNull);
    expect(shuyuanCallbackDeadline('somethingElse', now: now), isNull);
  });
}
