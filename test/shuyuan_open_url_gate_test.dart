/// `java.openUrl` 的入口闸门（审计 RJ107）：超长地址按基准抛错、只把
/// http(s) 交给内置浏览器、其它 scheme 明确返回 false 而不是静默打开。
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

  AnalyzeRule rule() => AnalyzeRule()..setContent('<i>x</i>');

  test('http(s) 地址交给内置浏览器并返回 true', () {
    expect(rule().getString("<js>java.openUrl('https://a.test/p')</js>"),
        'true');
  });

  test('其它 scheme 返回 false，不再静默打开浏览器', () {
    expect(
        rule().getString("<js>java.openUrl('magnet:?xt=urn:btih:1')</js>"),
        'false');
    expect(rule().getString("<js>java.openUrl('intent://x#Intent;end')</js>"),
        'false');
    expect(rule().getString("<js>java.openUrl('legado://import/bookSource')</js>"),
        'false');
  });

  test('超过 64K 的地址抛错（对齐基准 require 长度闸门）', () {
    final long = 'https://a.test/${'a' * 70000}';
    // 抛错被规则层按空完成值处理，但不会再去打开浏览器。
    expect(rule().getString("<js>java.openUrl('$long')</js>"), '');
  });
}
