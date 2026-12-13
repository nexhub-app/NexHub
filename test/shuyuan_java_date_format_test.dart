/// `java.text.SimpleDateFormat` 字段宽度语义（审计 §74.3.2）：宽度 = 模式里
/// 连续字母个数、最少位数 1，且 `E`/`a`/`z` 要出真实值而不是把模式原样吐出。
///
/// 断言一律与设备时区无关（相对比较），避免 CI 在别的时区失败。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ShuyuanSourceContext.resetForTest();
    JsEngine.resetPoolForTest();
  });

  String run(String js) {
    final rule = AnalyzeRule()..setContent('<i>x</i>');
    return rule.getString(js);
  }

  test('单字母字段不补零、双字母补零', () {
    final out = run("<js>var d = new java.util.Date(1700000000000);"
        "var pairs = [['M','MM'],['d','dd'],['H','HH'],['m','mm'],['s','ss']];"
        "var bad = [];"
        "for (var i = 0; i < pairs.length; i++) {"
        "  var s = new java.text.SimpleDateFormat(pairs[i][0]).format(d);"
        "  var l = new java.text.SimpleDateFormat(pairs[i][1]).format(d);"
        "  if (s !== String(Number(l)) || l.length !== 2) bad.push(pairs[i][0]);"
        "}"
        "bad.join(',')</js>");
    expect(out, '');
  });

  test('毫秒字段按宽度截取，S 与 SSS 同值', () {
    final out = run("<js>var d = new java.util.Date(1700000000000);"
        "var s = new java.text.SimpleDateFormat('S').format(d);"
        "var t = new java.text.SimpleDateFormat('SSS').format(d);"
        "[String(Number(t)), s, t.length].join('|')</js>");
    final parts = out.split('|');
    expect(parts[0], parts[1]); // S 与 SSS 的数值一致（只是宽度不同）
    expect(parts[2], '3');
  });

  test('E / a / z 出真实值，不是字面模式', () {
    // `z` 的文本来自宿主注入的设备时区名（`__syTzName`），这里固定成 CST
    // 断言注入生效；未注入时按偏移退成 `GMT+08:00`（审计 §78）。
    final out = run("<js>globalThis.__syTzName = 'CST';"
        "var d = new java.util.Date(1700000000000);"
        "function f(p) { return new java.text.SimpleDateFormat(p).format(d); }"
        "[f('E'), f('EEEE'), f('a'), f('z'), f('zzzz')].join('|')</js>");
    final parts = out.split('|');
    expect(RegExp(r'^(周|星期)[日一二三四五六]$').hasMatch(parts[0]), isTrue);
    expect(RegExp(r'^星期[日一二三四五六]$').hasMatch(parts[1]), isTrue);
    expect(RegExp(r'^(上午|下午)$').hasMatch(parts[2]), isTrue);
    expect(parts[3], 'CST');
    expect(parts[4], 'CST');
  });

  test('引号段按字面量；毫秒数与 Date 实例等价；applyPattern 生效', () {
    expect(
      run("<js>var d = new java.util.Date(1700000000000);"
          "var y = new java.text.SimpleDateFormat('yyyy').format(d);"
          "var m = new java.text.SimpleDateFormat('MM').format(d);"
          "(new java.text.SimpleDateFormat(\"yyyy'年'MM'月'\").format(d)"
          "=== y + '年' + m + '月')</js>"),
      'true',
    );
    expect(
      run("<js>var d = new java.util.Date(1700000000000);"
          "(new java.text.SimpleDateFormat('yyyyMMdd').format(d.getTime())"
          "===new java.text.SimpleDateFormat('yyyyMMdd').format(d))</js>"),
      'true',
    );
    expect(
      run("<js>var d = new java.util.Date(1700000000000);"
          "var f = new java.text.SimpleDateFormat('yyyy');"
          "f.applyPattern('MM');"
          "(f.format(d) === new java.text.SimpleDateFormat('MM').format(d))</js>"),
      'true',
    );
  });
}
