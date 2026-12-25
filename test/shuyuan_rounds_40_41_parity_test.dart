/// §163/§164 对齐回归（第四十/四十一轮可对齐缺口，超集项不在本文件断言）：
/// R49-06 Dart CSS class 大小写、R49-09 script/style DataNode、
/// R49-10 XPath text()[N]；R50-01/02/03/04/06 JSoup DOM shim；
/// R50-07…R50-10 Java→Dart 正则兼容。
///
/// 期望口径：jsoup 1.16.2 / JsoupXpath 2.5.5 / Java Pattern。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_jsoup.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_xpath.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/regex_compat.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:shared_preferences/shared_preferences.dart';

RegExp _re(String p) {
  final r = RegexCompat.translate(p);
  return RegExp(r.pattern,
      caseSensitive: r.caseSensitive,
      multiLine: r.multiLine,
      dotAll: r.dotAll,
      unicode: r.unicode);
}

List<String> _m(String p, String input) =>
    _re(p).allMatches(input).map((m) => m.group(0)!).toList();

void _throws(String p) {
  expect(() {
    final r = RegexCompat.translate(p);
    RegExp(r.pattern,
        caseSensitive: r.caseSensitive,
        multiLine: r.multiLine,
        dotAll: r.dotAll,
        unicode: r.unicode);
  }, throwsA(anything), reason: p);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});
  setUp(ShuyuanSourceContext.resetForTest);

  group('R49-06 JSoup CSS class 大小写（Dart 路径）', () {
    const html = '<div class="Foo Bar">x</div><span class="foo">y</span>';
    final j = AnalyzeByJsoup(html);
    test('类选择器大小写不敏感', () {
      expect(j.getStringList('.foo@text'), ['x', 'y']);
      expect(j.getStringList('.FOO@text'), ['x', 'y']);
      expect(j.getStringList('div.foo@text'), ['x']);
      expect(j.getStringList('div.foo.bar@text'), ['x']);
      expect(j.getStringList('@css:div.foo@text'), ['x']);
    });
    test(':not(.class) 走扩展路径且按 hasClass 口径', () {
      expect(j.getStringList('div:not(.foo)@text'), <String>[]);
      expect(j.getStringList('span:not(.bar)@text'), ['y']);
    });
  });

  group('R49-09 script/style 内容是 DataNode', () {
    const html = '<div>hi<script>var a=1;</script>tail'
        '<style>.x{}</style></div><script>alert(1)</script>';
    final j = AnalyzeByJsoup(html);
    test('ownText / textNodes 不含脚本样式源码', () {
      expect(j.getStringList('script@owntext'), <String>[]);
      expect(j.getStringList('script@textnodes'), <String>[]);
      expect(j.getStringList('style@textnodes'), <String>[]);
      expect(j.getStringList('div@owntext'), ['hitail']);
      expect(j.getStringList('script@text'), <String>[]);
    });
  });

  group('R49-10 XPath text() 位置谓词', () {
    const html = '<div><p>a<b>b</b>c</p><p>d</p>'
        '<p>e<i>i</i>f<u>u</u>g</p></div>';
    final x = AnalyzeByXPath(html);
    test('每个父节点内按直接文本节点计序', () {
      expect(x.getStringList('//p/text()[2]'), ['c', 'f']);
      expect(x.getStringList('//p/text()[1]'), ['a', 'd', 'e']);
      expect(x.getStringList('//p/text()[last()]'), ['c', 'd', 'g']);
      expect(x.getStringList('//p/text()[position()=2]'), ['c', 'f']);
      expect(x.getStringList('//p/text()[last()-1]'), ['a', 'f']);
      expect(x.getStringList('//p/text()'), ['a', 'c', 'd', 'e', 'f', 'g']);
      expect(x.getStringList('//p[3]/text()[3]'), ['g']);
      expect(x.getStringList('//text()[2]'), ['c', 'f']);
      expect(x.getStringList('//p//text()[2]'), ['c', 'f']);
      expect(x.getString('//p/text()[2]'), 'c\nf');
      expect(x.getStringList('//p[1]/text()[2] | //p[2]/text()[1]'),
          ['c', 'd']);
    });
  });

  group('R50 JSoup DOM shim（JS 沙箱路径）', () {
    late JsEngine e;
    setUp(() {
      e = JsEngine();
    });
    String parse(String html, [String? base]) => 'var doc = org.jsoup.Jsoup.parse('
        '${jsonEncode(html)}${base == null ? '' : ', ${jsonEncode(base)}'});\n';

    test('R50-01 base 只有 host 时相对地址补全', () {
      expect(
          e.eval('${parse('<a href=a.html>x</a>', 'https://example.com')}'
              "doc.select('a').first().attr('abs:href')"),
          'https://example.com/a.html');
      expect(
          e.eval('${parse('<a href=a.html>x</a>', 'https://example.com:8080')}'
              "doc.select('a').first().attr('abs:href')"),
          'https://example.com:8080/a.html');
      expect(
          e.eval('${parse('<a href=a.html>x</a>', 'https://example.com/dir/')}'
              "doc.select('a').first().attr('abs:href')"),
          'https://example.com/dir/a.html');
    });

    test('R50-02 选择结果按当前文档序', () {
      expect(
          e.eval('${parse('<div id=r><i id=x></i><i id=y></i></div>')}'
              "doc.select('#y').first().before('<i id=z></i>');"
              "doc.select('i').eachAttr('id').join(',')"),
          'x,z,y');
      expect(
          e.eval('${parse('<div id=r><i id=x></i><i id=y></i></div>')}'
              "doc.select('#y').first().after(doc.select('#x').first());"
              "doc.select('i').eachAttr('id').join(',')"),
          'y,x');
      expect(
          e.eval('${parse('<div id=r><i id=x></i><i id=y></i></div>')}'
              "doc.select('#x').first().after(doc.select('#y').first());"
              "doc.select('i').eachAttr('id').join(',')"),
          // jsoup 1.16.2 实测：#y 原本已在 #x 之后，after 移动后顺序仍为 x,y。
          'x,y');
      expect(
          e.eval('${parse('<div id=r><i id=x></i><i id=y></i></div>')}'
              "doc.select('#r').first().prependChild(doc.select('#y').first());"
              "doc.select('i').eachAttr('id').join(',')"),
          'y,x');
      expect(
          e.eval('${parse('<div id=r><i id=x></i><i id=y></i></div>')}'
              "doc.select('#x').first().append('<b id=w></b>');"
              "doc.select('i, b').eachAttr('id').join(',')"),
          'x,w,y');
      expect(
          e.eval('${parse('<div id=r><i id=x></i><i id=y></i></div>')}'
              "doc.select('div').select('i').eachAttr('id').join(',')"),
          'x,y');
    });

    test('R50-03 自闭合斜杠只对 void 元素生效', () {
      expect(e.eval('${parse('<div/>z</div>')}'
          "doc.select('div').first().text()"), 'z');
      expect(e.eval('${parse('<div/>z</div>')}'
          "doc.select('div').first().outerHtml()"), '<div>z</div>');
      expect(e.eval('${parse('<a href=x/>y</a>')}'
          "doc.select('a').first().attr('href')"), 'x/');
      expect(e.eval('${parse('<a href=x/>y</a>')}'
          "doc.select('a').first().text()"), 'y');
      expect(e.eval('${parse('<p>a<br/>b</p>')}'
          "doc.select('p').first().text()"), 'a b');
      expect(e.eval('${parse('<span/><b>z</b>')}'
          "doc.select('span').first().text()"), 'z');
    });

    test('R50-04 显式 html 缺 head 时补 head 并迁移 title/meta', () {
      const html = '<html><title>T</title><meta charset=utf-8>'
          '<body><p>x</p></body></html>';
      expect(e.eval('${parse(html)}doc.head().tagName()'), 'head');
      expect(e.eval('${parse(html)}doc.select(\'head title\').text()'), 'T');
      expect(e.eval('${parse(html)}doc.select(\'head meta\').size()'), '1');
      expect(e.eval('${parse(html)}doc.select(\'html > title\').size()'), '0');
      expect(e.eval('${parse(html)}doc.body().text()'), 'x');
      expect(e.eval('${parse(html)}'
          'doc.select(\'html\').first().children().first().tagName()'), 'head');
    });

    test('R50-06 shim hasClass 大小写与 NBSP', () {
      expect(e.eval('${parse('<div class="Foo Bar"></div>')}'
          "doc.select('div.foo').size()"), '1');
      expect(e.eval('${parse('<div class="Foo Bar"></div>')}'
          "doc.select('div').first().hasClass('FOO')"), 'true');
      expect(e.eval('${parse('<div class="Foo\u00a0Bar"></div>')}'
          "doc.select('div.Bar').size()"), '0');
      expect(e.eval('${parse('<div class="Foo\u00a0Bar"></div>')}'
          "doc.select('div').first().hasClass('Foo\u00a0Bar')"), 'true');
      expect(e.eval('${parse('<div class="a\tb\nc"></div>')}'
          "doc.select('div.c').size()"), '1');
    });
  });

  group('R50-07…R50-10 Java→Dart 正则兼容', () {
    test('R50-07 非 MULTILINE 的 \$ 匹配末尾行终止符前', () {
      expect(_m(r'abc$', 'abc\n'), ['abc']);
      expect(_m(r'abc$', 'abc\r\n'), ['abc']);
      expect(_m(r'abc$', 'abc\n\n'), <String>[]);
      expect(_m(r'abc$', 'abc\nx'), <String>[]);
      expect(_m(r'abc$', 'abc'), ['abc']);
      expect(_m(r'(?m)abc$', 'abc\nx'), ['abc']);
      expect(_m(r'a$', 'a\u2028'), ['a']);
      expect(_m(r'a$', 'a\u0085'), ['a']);
      expect(_m(r'a$|b$', 'b\n'), ['b']);
    });

    test('R50-08 Java 专有转义', () {
      expect(_m(r'\Aab', 'ab'), ['ab']);
      expect(_m(r'\Aab', 'xab'), <String>[]);
      expect(_m(r'abc\z', 'abc'), ['abc']);
      expect(_m(r'abc\z', 'abc\n'), <String>[]);
      expect(_m(r'abc\Z', 'abc\n'), ['abc']);
      expect(_m(r'abc\Z', 'abc\r\n'), ['abc']);
      expect(_m(r'abc\Z', 'abc\nx'), <String>[]);
      expect(_m(r'a\Rb', 'a\r\nb'), ['a\r\nb']);
      expect(_m(r'a\Rb', 'a\u2028b'), ['a\u2028b']);
      expect(_m(r'a\Rb', 'a\x0bb'), ['a\x0bb']);
      expect(_m(r'a\Rb', 'a b'), <String>[]);
      expect(_m(r'a\hb', 'a\u00A0b'), ['a\u00A0b']);
      expect(_m(r'a\hb', 'a\u3000b'), ['a\u3000b']);
      expect(_m(r'a\hb', 'a\nb'), <String>[]);
      expect(_m(r'a\Hb', 'a b'), <String>[]);
      expect(_m(r'a\Hb', 'a\nb'), ['a\nb']);
      expect(_m(r'a\vb', 'a\u2028b'), ['a\u2028b']);
      expect(_m(r'a\vb', 'a b'), <String>[]);
      expect(_m(r'a\Vb', 'a b'), ['a b']);
      expect(_m(r'\x{4e2d}', '中'), ['中']);
      expect(_m(r'[\x{41}-\x{43}]', 'B'), ['B']);
      expect(_m(r'\x{24}', r'$'), [r'$']);
      _throws(r'\G');
      _throws(r'a\Gb');
      _throws(r'[\A]');
      _throws(r'\x{ZZ}');
    });

    test('R50-09 COMMENTS 在字符类内也忽略空白/#', () {
      expect(_m(r'(?x)a b', 'ab'), ['ab']);
      expect(_m(r'(?x)[a b]', 'a'), ['a']);
      expect(_m(r'(?x)[a b]', ' '), <String>[]);
      expect(_m('(?x)[a#x\nb]', 'b'), ['b']);
      expect(_m('(?x)[a#x\nb]', 'x'), <String>[]);
      expect(_m('(?x)a#comment\nb', 'ab'), ['ab']);
      expect(_m(r'(?x)[\ ]', ' '), [' ']);
      expect(_m(r'(?x)[\#]', '#'), ['#']);
      expect(_m(r'(?x)[\h]', '\u3000'), ['\u3000']);
      _throws('(?x)[ ]');
      _throws('(?x)[a#b]c');
    });

    test('R50-10 类首 ]、类内 \\Q…\\E、转义十六进制大小写折叠', () {
      expect(_m(r'[]a]', ']'), [']']);
      expect(_m(r'[]a]', 'a'), ['a']);
      expect(_m(r'[]a]', 'b'), <String>[]);
      expect(_m(r'[^]a]', 'b'), ['b']);
      expect(_m(r'[^]a]', ']'), <String>[]);
      expect(_m(r'(?i)[]a]', 'A'), ['A']);
      expect(_m(r'(?x)[] a]', ']'), [']']);
      expect(_m(r'[\Qa-z\E]', '-'), ['-']);
      expect(_m(r'[\Qa-z\E]', 'b'), <String>[]);
      expect(_m(r'[\Qa-z\E]', 'a'), ['a']);
      expect(_m(r'(?i:\x41)', 'a'), ['a']);
      expect(_m(r'(?i:\x41)', 'A'), ['A']);
      expect(_m(r'(?i:\u0041)', 'a'), ['a']);
      expect(_m(r'(?i)[\x41]', 'a'), ['a']);
      expect(_m(r'(?i:\x{41})', 'a'), ['a']);
      expect(_m(r'(?i:\x{41})', 'b'), <String>[]);
      expect(_m(r'(?-i:\x41)', 'a'), <String>[]);
      expect(_m(r'(?-i:\x41)', 'A'), ['A']);
    });

    test('既有口径回归（不因翻译管线改动回退）', () {
      expect(_m(r'(?i)abc', 'AbC'), ['AbC']);
      expect(_m(r'a.*b', 'a\nb'), <String>[]);
      expect(_m(r'(?s)a.*b', 'a\nb'), ['a\nb']);
      expect(_m(r'\d+', 'a12b3'), ['12', '3']);
      expect(_m(r'(?U)\w+', '中a'), ['中a']);
      expect(_m(r'\p{IsHan}+', '中a'), ['中']);
      expect(_m(r'[0-9]++', '123'), ['123']);
      expect(_m(r'(a)?+', ''), ['']);
      expect(_m(r'(?i)straße', 'STRASSE'), <String>[]);
      expect(_m(r'(?i)straße', 'STRAßE'), ['STRAßE']);
      expect(_m(r'(?m)^a$', 'x\na\ny'), ['a']);
      expect(_m(r'a.b', 'a\u2028b'), <String>[]);
    });
  });
}
