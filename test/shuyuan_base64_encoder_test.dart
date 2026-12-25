/// `java.util.Base64` 编码器语义（审计 §72.3.2）：填充与换行是 **encoder 状态**，
/// 不是 url-safe 的副作用。
///
/// Java 8 口径：
/// - `getEncoder()` / `getUrlEncoder()` 都用 `=` 填充，区别只在字母表；
/// - `withoutPadding()` 返回新实例，原 encoder 不变；
/// - `getMimeEncoder()` 标准字母表、保留填充，每 76 字符插 `\r\n`（行间插入）。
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

  test('getEncoder / getUrlEncoder 都保留填充，只有字母表不同', () {
    expect(
      run("<js>java.util.Base64.getEncoder()"
          ".encodeToString(java.base64Decode('+/8='))</js>"),
      '+/8=',
    );
    expect(
      run("<js>java.util.Base64.getUrlEncoder()"
          ".encodeToString(java.base64Decode('+/8='))</js>"),
      '-_8=',
    );
  });

  test('withoutPadding 去填充且返回新实例，原 encoder 不变', () {
    expect(
      run("<js>java.util.Base64.getEncoder().withoutPadding()"
          ".encodeToString(java.base64Decode('YWI='))</js>"),
      'YWI',
    );
    expect(
      run("<js>var e = java.util.Base64.getEncoder();"
          "e.withoutPadding();"
          "e.encodeToString(java.base64Decode('YWI='))</js>"),
      'YWI=',
    );
    expect(
      run("<js>java.util.Base64.getUrlEncoder().withoutPadding()"
          ".encodeToString(java.base64Decode('+/8='))</js>"),
      '-_8',
    );
  });

  test('getMimeEncoder 每 76 字符插 \\r\\n，行间插入且末尾不加', () {
    // 60 字节 → 80 个 base64 字符 → 76 + 4 两行、1 个分隔符。
    expect(
      run("<js>var b = []; for (var i = 0; i < 60; i++) b.push(97);"
          "var s = java.util.Base64.getMimeEncoder().encodeToString(b);"
          "[s.indexOf('\\r\\n'), s.split('\\r\\n').length, "
          "s.length, s.charAt(s.length - 1) !== '\\n'].join('|')</js>"),
      '76|2|81|true',
    );
  });

  test('getMimeEncoder(lineLength, lineSeparator) 用自定义分隔字节', () {
    expect(
      run("<js>var b = []; for (var i = 0; i < 30; i++) b.push(97);"
          "var s = java.util.Base64.getMimeEncoder(20, [10]).encodeToString(b);"
          "[s.split('\\n').length, s.indexOf('\\r')].join('|')</js>"),
      // 30 字节 → 40 字符 → 两行 20 字符 + 1 个换行。
      '2|-1',
    );
  });

  test('getMimeDecoder 忽略换行等字母表外字符', () {
    expect(
      run("<js>var s = java.util.Base64.getMimeEncoder()"
          ".encodeToString(java.base64Decode('YWJj'));"
          "java.hexEncodeToString("
          "java.util.Base64.getMimeDecoder().decode(s))</js>"),
      '616263',
    );
  });
}
