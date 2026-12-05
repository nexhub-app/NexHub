/// 并发闸门回归：并行度上限、排队顺序、异常后名额回收。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/utils/concurrency_limiter.dart';

void main() {
  test('并行度不超过上限，超出部分按提交顺序排队', () async {
    final gate = ConcurrencyLimiter(2);
    final started = <int>[];
    final releases = <Completer<void>>[];
    final futures = <Future<void>>[];
    for (var i = 0; i < 5; i++) {
      final release = Completer<void>();
      releases.add(release);
      futures.add(gate.run(() async {
        started.add(i);
        await release.future;
      }));
    }
    // 先提交的 2 个立刻执行，其余 3 个排队。
    await Future<void>.delayed(Duration.zero);
    expect(started, <int>[0, 1]);
    expect(gate.pending, 3);

    for (final release in releases) {
      release.complete();
      await Future<void>.delayed(Duration.zero);
    }
    await Future.wait(futures);
    expect(started, <int>[0, 1, 2, 3, 4]);
    expect(gate.pending, 0);
  });

  test('任务抛错不影响名额回收：后续任务照常执行', () async {
    final gate = ConcurrencyLimiter(1);
    await expectLater(
      gate.run<void>(() async => throw StateError('boom')),
      throwsA(isA<StateError>()),
    );
    expect(await gate.run<int>(() async => 42), 42);
  });
}
