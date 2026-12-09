/// 书源批量加载的协作取消契约（审计 U32）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/load_cancel.dart';

void main() {
  setUp(ShuyuanLoadCancel.resetForTest);

  test('开始加载后未被取消', () {
    final key = ShuyuanLoadCancel.keyFor('src', 'book');
    final at = ShuyuanLoadCancel.begin(key);
    expect(ShuyuanLoadCancel.isCancelled(key, at), isFalse);
  });

  test('取消后旧快照失效，重新开始拿到新快照', () {
    final key = ShuyuanLoadCancel.keyFor('src', 'book');
    final first = ShuyuanLoadCancel.begin(key);
    ShuyuanLoadCancel.cancel(key);
    expect(ShuyuanLoadCancel.isCancelled(key, first), isTrue);

    // 再次打开同一本书：新快照立刻有效，不会「一上来就被取消」。
    final second = ShuyuanLoadCancel.begin(key);
    expect(ShuyuanLoadCancel.isCancelled(key, second), isFalse);
    expect(ShuyuanLoadCancel.isCancelled(key, first), isTrue);
  });

  test('不同源/不同书的键互不影响', () {
    final a = ShuyuanLoadCancel.keyFor('src1', 'book');
    final b = ShuyuanLoadCancel.keyFor('src2', 'book');
    final c = ShuyuanLoadCancel.keyFor('src1', 'book2');
    expect(a, isNot(b));
    expect(a, isNot(c));

    final atA = ShuyuanLoadCancel.begin(a);
    final atB = ShuyuanLoadCancel.begin(b);
    ShuyuanLoadCancel.cancel(a);
    expect(ShuyuanLoadCancel.isCancelled(a, atA), isTrue);
    expect(ShuyuanLoadCancel.isCancelled(b, atB), isFalse);
  });

  test('从未 begin 过的键不会误判为已取消', () {
    final key = ShuyuanLoadCancel.keyFor('src', 'never');
    expect(ShuyuanLoadCancel.isCancelled(key, 0), isFalse);
  });
}
