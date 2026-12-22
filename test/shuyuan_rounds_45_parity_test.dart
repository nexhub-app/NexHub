/// 第四十五轮（R55-01）：JsEngine 完成值归一按 JS 值类型区分
/// undefined/null 值与字符串 "undefined"/"null"。
///
/// 基准 legado `AnalyzeRule.getString`（AnalyzeRule.kt:360-361）：脚本返回的
/// 字符串原样保留（`typeof x` 得 "undefined"）；只有 null 值归空串。
/// 旧实现只看 stringResult 文本，把字符串结果一并吞成空串。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('R55-01 完成值归一按 JS 值类型', () {
    test('typeof / 字符串字面量保留 "undefined"/"null"', () {
      final e = JsEngine();
      expect(e.eval('typeof noSuchVar'), 'undefined');
      expect(e.eval("'undefined'"), 'undefined');
      expect(e.eval("'null'"), 'null');
      expect(e.eval('String(undefined)'), 'undefined');
      expect(e.eval('String(null)'), 'null');
      expect(e.eval('JSON.stringify(null)'), 'null');
      expect(e.eval('typeof null'), 'object');
      e.dispose();
    });

    test('真正的 undefined/null 值仍归空串', () {
      final e = JsEngine();
      expect(e.eval('void 0'), '');
      expect(e.eval('undefined'), '');
      expect(e.eval('null'), '');
      expect(e.eval('var x = 1;'), '');
      expect(e.eval('(function () { return undefined; })()'), '');
      expect(e.eval('(function () { return null; })()'), '');
      e.dispose();
    });

    test('字符串结果参与拼接 / 条件判断不被误吞', () {
      final e = JsEngine();
      expect(e.eval("typeof missing + '!'"), 'undefined!');
      expect(e.eval("typeof missing === 'undefined' ? 'yes' : 'no'"), 'yes');
      expect(e.eval('var v = typeof missing; String(v)'), 'undefined');
      e.dispose();
    });
  });
}
