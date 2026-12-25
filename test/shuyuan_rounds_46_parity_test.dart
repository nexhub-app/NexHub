/// 第四十六轮（R56-01…04）：JS 侧空白口径与 jsoup class 语义。
///
/// - R56-01 `java.htmlFormat` 预置缩进/参数切分用 Java ASCII 空白（不是 JS `\s`）；
/// - R56-02 `@js:` 的 `result`/`source` 元素包装器 classNames/hasClass/add/toggle/remove；
/// - R56-03 `hasText` 只把 ASCII 空白当空白（NBSP/全角空格算正文）；
/// - R56-04 沙箱 DOM Element 的 classNames/hasClass/addClass/toggleClass/removeClass。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _html = '<div id="a" class="Foo\tBar　Baz NBSP\u00A0X">正文</div>'
    '<div id="b" class="Item hot">  </div>'
    '<div id="c">\u00A0</div>'
    '<div id="d">　</div>';

String _doc() => 'var doc = org.jsoup.Jsoup.parse(${jsonEncode(_html)});\n';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  setUp(ShuyuanSourceContext.resetForTest);

  group('R56-01 htmlFormat ASCII 空白口径', () {
    test('块级缩进：首行叠 4 个全角空格，尾随全角不被吞', () {
      final e = JsEngine();
      expect(e.eval("java.htmlFormat('<div>abc</div>')"), '　　　　abc\n　　');
      expect(e.eval("java.htmlFormat('<div>　　abc</div>')"),
          '　　　　　　abc\n　　');
      expect(
          e.eval(
              r'''java.htmlFormat('<p>你好<br>世界</p><img src="a.jpg"><span>x</span>')'''),
          '　　　　你好\n　　世界\n　　<img src="a.jpg">x');
      e.dispose();
    });

    test('NBSP / 全角空格不参与行间空白折叠', () {
      final e = JsEngine();
      // 旧实现用 JS `\\s`：NBSP 会被当作行首空白吞掉，首行只剩 2 个缩进。
      expect(e.eval("java.htmlFormat('<div>a\u00A0b</div>')"),
          '　　　　a\u00A0b\n　　');
      expect(e.eval("java.htmlFormat('<div>a\u3000b</div>')"),
          '　　　　a\u3000b\n　　');
      e.dispose();
    });

    test('模板图片参数切分只认 ASCII 逗号空白', () {
      final e = JsEngine();
      expect(
          e.eval(r'''java.htmlFormat('<img src="http://x/a.jpg ,{a:1}">')'''),
          '<img src="http://x/a.jpg,{a:1}">');
      // 逗号后的全角空格不是 Java `\s`：不切参数，整段留在 src 里。
      expect(
          e.eval(r'''java.htmlFormat('<img src="http://x/a.jpg,　{a:1}">')'''),
          '<img src="http://x/a.jpg,　{a:1}">');
      expect(
          e.eval(r'''java.htmlFormat('<img src="http://x/a.jpg, {a:1}">')'''),
          '<img src="http://x/a.jpg,{a:1}">');
      e.dispose();
    });
  });

  group('R56-04 沙箱 DOM Element class 语义', () {
    test('classNames 只按 ASCII 空白切分，保留原大小写', () {
      final e = JsEngine();
      final d = _doc();
      expect(e.eval("${d}doc.select('#a').first().classNames().length"), '3');
      expect(e.eval("${d}doc.select('#a').first().classNames()[1]"),
          'Bar　Baz');
      expect(e.eval("${d}doc.select('#a').first().classNames()[2]"),
          'NBSP\u00A0X');
      expect(
          e.eval("${d}JSON.stringify(doc.select('#a').first().classNames())"),
          '["Foo","Bar　Baz","NBSP\u00A0X"]');
      e.dispose();
    });

    test('hasClass 忽略大小写；add/toggle/remove 大小写敏感', () {
      final e = JsEngine();
      final d = _doc();
      expect(e.eval("${d}doc.select('#a').first().hasClass('foo')"), 'true');
      expect(e.eval("${d}doc.select('#a').first().hasClass('FOO')"), 'true');
      expect(e.eval("${d}doc.select('#a').first().hasClass('Baz')"), 'false');
      expect(e.eval("${d}doc.select('#a').first().hasClass('bar　baz')"),
          'true');
      expect(e.eval("${d}doc.select('#a').first().hasClass('nbsp\u00A0x')"),
          'true');
      // addClass('foo') 与已有 'Foo' 不同大小写 → 追加。
      expect(e.eval("${d}doc.select('#a').first().addClass('foo').className()"),
          'Foo\tBar　Baz NBSP\u00A0X foo');
      // 已有精确 'Foo' → 不重复追加。
      expect(e.eval("${d}doc.select('#a').first().addClass('Foo').className()"),
          'Foo\tBar　Baz NBSP\u00A0X');
      // toggleClass 按原样大小写：'Foo' 存在 → 移除；'foo' 不存在 → 追加。
      expect(
          e.eval("${d}doc.select('#a').first().toggleClass('Foo').className()"),
          'Bar　Baz NBSP\u00A0X');
      expect(
          e.eval("${d}doc.select('#b').first().toggleClass('ITEM').className()"),
          'Item hot ITEM');
      // removeClass 原样大小写：'HOT' 不匹配 'hot'。
      expect(
          e.eval("${d}doc.select('#b').first().removeClass('HOT').className()"),
          'Item hot');
      expect(e.eval("${d}doc.select('#b').first().removeClass('hot').className()"),
          'Item');
      e.dispose();
    });

    test('hasText 只把 ASCII 空白当空白', () {
      final e = JsEngine();
      final d = _doc();
      expect(e.eval("${d}doc.select('#b').first().hasText()"), 'false');
      expect(e.eval("${d}doc.select('#c').first().hasText()"), 'true');
      expect(e.eval("${d}doc.select('#d').first().hasText()"), 'true');
      expect(e.eval("${d}doc.select('#a').first().hasText()"), 'true');
      e.dispose();
    });
  });

  group('R56-02/R56-03 @js: 元素包装器', () {
    AnalyzeRule rule() => AnalyzeRule()
      ..setContent(_html)
      ..setBaseUrl('https://r56.test/');

    test('包装器 hasClass 忽略大小写、add/toggle/remove 大小写敏感', () {
      final r = rule();
      expect(r.getString("@js:java.getElements('#a').hasClass('foo')"), 'true');
      expect(r.getString("@js:java.getElements('#a').hasClass('baz')"), 'false');
      expect(r.getString("@js:java.getElements('#a').hasClass('bar　baz')"),
          'true');
      expect(r.getString("@js:java.getElements('#a').hasClass('nbsp\u00A0x')"),
          'true');
      expect(
          r.getString(
              "@js:java.getElements('#a').addClass('foo').attr('class')"),
          'Foo\tBar　Baz NBSP\u00A0X foo');
      expect(
          r.getString(
              "@js:java.getElements('#a').toggleClass('Foo').attr('class')"),
          'Bar　Baz NBSP\u00A0X');
      expect(
          r.getString(
              "@js:java.getElements('#b').removeClass('HOT').attr('class')"),
          'Item hot');
      expect(
          r.getString(
              "@js:java.getElements('#b').removeClass('hot').attr('class')"),
          'Item');
    });

    test('包装器 hasText 只认 ASCII 空白', () {
      final r = rule();
      expect(r.getString("@js:java.getElements('#b').hasText()"), 'false');
      expect(r.getString("@js:java.getElements('#c').hasText()"), 'true');
      expect(r.getString("@js:java.getElements('#d').hasText()"), 'true');
    });
  });
}
