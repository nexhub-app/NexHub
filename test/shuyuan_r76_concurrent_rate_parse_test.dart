/// R76-01 回归：并发率字符串解析对齐 legado `ConcurrentRateLimiter.fetchStart()`。
///
/// 基准解析口径（Kotlin `toIntOrNull() ?: 默认`，不 trim）：
/// - `"limit/interval"`：`limit = 次数.toIntOrNull() ?: 1`、`interval = 毫秒.toIntOrNull() ?: 0`；
/// - 纯数字：`limit = 1`、`interval = N.toIntOrNull() ?: 0`；
/// - 仅 `null` / 空串 / 字面量 `"0"` 直接放行；`interval <= 0` 不限速；
/// - `limit <= 0` 等价于每窗口 1 次（首请求放行，后续等待到窗口重置）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/concurrent_rate_limiter.dart';

void main() {
  group('R76-01 gate 解析口径', () {
    test('"0/100"：limit=0 等价每窗口 1 次，第二次需等窗口重置', () async {
      const key = 'r76-zero-limit';
      final sw = Stopwatch()..start();
      await ConcurrentRateLimiter.gate('0/100', key);
      final first = sw.elapsedMilliseconds;
      await ConcurrentRateLimiter.gate('0/100', key);
      sw.stop();
      expect(first, lessThan(60));
      expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(80));
    });

    test('"-1/100"：负 limit 同样等价每窗口 1 次（非不限速）', () async {
      const key = 'r76-neg-limit';
      final sw = Stopwatch()..start();
      await ConcurrentRateLimiter.gate('-1/100', key);
      await ConcurrentRateLimiter.gate('-1/100', key);
      sw.stop();
      expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(80));
    });

    test('"abc/100"：limit 解析失败回落 1（仍限速），而非不限速', () async {
      const key = 'r76-bad-limit';
      final sw = Stopwatch()..start();
      await ConcurrentRateLimiter.gate('abc/100', key);
      await ConcurrentRateLimiter.gate('abc/100', key);
      sw.stop();
      expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(80));
    });

    test('" 5/100"（前导空白）：Kotlin toIntOrNull 为 null → limit 回落 1', () async {
      const key = 'r76-padded-limit';
      final sw = Stopwatch()..start();
      await ConcurrentRateLimiter.gate(' 5/100', key);
      await ConcurrentRateLimiter.gate(' 5/100', key);
      sw.stop();
      // 若误 trim 成 5/100，第二次会立即放行（耗时 ~0）；对齐后为 1/100。
      expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(80));
    });

    test('"5/100 "（尾随空白）：interval 解析失败回落 0 → 不限速', () async {
      const key = 'r76-padded-interval';
      final sw = Stopwatch()..start();
      await ConcurrentRateLimiter.gate('5/100 ', key);
      await ConcurrentRateLimiter.gate('5/100 ', key);
      await ConcurrentRateLimiter.gate('5/100 ', key);
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(80));
    });

    test('" 100"（带空白纯数字）：toIntOrNull 为 null → interval 0 → 不限速', () async {
      const key = 'r76-padded-number';
      final sw = Stopwatch()..start();
      await ConcurrentRateLimiter.gate(' 100', key);
      await ConcurrentRateLimiter.gate(' 100', key);
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(80));
    });

    test('interval 无法解析或 <= 0 → 不限速（5/abc、5/0、5/-1、溢出、空白）', () async {
      final sw = Stopwatch()..start();
      await ConcurrentRateLimiter.gate('5/abc', 'r76-i1');
      await ConcurrentRateLimiter.gate('5/abc', 'r76-i1');
      await ConcurrentRateLimiter.gate('5/0', 'r76-i2');
      await ConcurrentRateLimiter.gate('5/0', 'r76-i2');
      await ConcurrentRateLimiter.gate('5/-1', 'r76-i3');
      await ConcurrentRateLimiter.gate('5/-1', 'r76-i3');
      await ConcurrentRateLimiter.gate('1/3000000000', 'r76-i4'); // Int 上溢 → null
      await ConcurrentRateLimiter.gate('1/3000000000', 'r76-i4');
      await ConcurrentRateLimiter.gate(' ', 'r76-i5');
      await ConcurrentRateLimiter.gate(' ', 'r76-i5');
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(80));
    });

    test('空 / "0" / 未声明仍直接放行；合法形态仍限速', () async {
      final sw = Stopwatch()..start();
      await ConcurrentRateLimiter.gate(null, 'r76-null');
      await ConcurrentRateLimiter.gate('', 'r76-empty');
      await ConcurrentRateLimiter.gate('0', 'r76-zero');
      await ConcurrentRateLimiter.gate('0', 'r76-zero');
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(80));

      // 合法纯数字与 limit/interval 仍正常限速。
      final sw2 = Stopwatch()..start();
      await ConcurrentRateLimiter.gate('100', 'r76-ok-n');
      await ConcurrentRateLimiter.gate('100', 'r76-ok-n');
      sw2.stop();
      expect(sw2.elapsedMilliseconds, greaterThanOrEqualTo(80));
    });
  });

  group('R76-01 updateConcurrentRate 严格解析（不 trim）', () {
    const key = 'r76-update-src';

    setUp(() {
      ConcurrentRateLimiter.forget(key);
    });

    test('带空白 / 无法解析 / <= 0 的值不写入覆盖，保留旧记录', () {
      expect(ConcurrentRateLimiter.effectiveRate('declared', key), 'declared');

      // 旧实现先 trim，这些会被误当合法值写入覆盖。
      ConcurrentRateLimiter.updateConcurrentRate(key, ' 2/100');
      ConcurrentRateLimiter.updateConcurrentRate(key, '2/100 ');
      ConcurrentRateLimiter.updateConcurrentRate(key, ' 200');
      ConcurrentRateLimiter.updateConcurrentRate(key, '200 ');
      ConcurrentRateLimiter.updateConcurrentRate(key, '0/100');
      ConcurrentRateLimiter.updateConcurrentRate(key, '-1/100');
      ConcurrentRateLimiter.updateConcurrentRate(key, 'abc/100');
      ConcurrentRateLimiter.updateConcurrentRate(key, '2/0');
      ConcurrentRateLimiter.updateConcurrentRate(key, '2/abc');
      ConcurrentRateLimiter.updateConcurrentRate(key, '/100');
      ConcurrentRateLimiter.updateConcurrentRate(key, '2/');
      ConcurrentRateLimiter.updateConcurrentRate(key, '99999999999999999999/100');
      expect(ConcurrentRateLimiter.effectiveRate('declared', key), 'declared');
    });

    test('合法值写入覆盖；其后非法值保留既有覆盖', () {
      ConcurrentRateLimiter.updateConcurrentRate(key, '2/100');
      expect(ConcurrentRateLimiter.effectiveRate('declared', key), '2/100');

      ConcurrentRateLimiter.updateConcurrentRate(key, ' 3/100');
      ConcurrentRateLimiter.updateConcurrentRate(key, '0');
      ConcurrentRateLimiter.updateConcurrentRate(key, '');
      expect(ConcurrentRateLimiter.effectiveRate('declared', key), '2/100');

      ConcurrentRateLimiter.updateConcurrentRate(key, '150');
      expect(ConcurrentRateLimiter.effectiveRate('declared', key), '150');

      ConcurrentRateLimiter.forget(key);
      expect(ConcurrentRateLimiter.effectiveRate('declared', key), 'declared');
    });
  });
}
