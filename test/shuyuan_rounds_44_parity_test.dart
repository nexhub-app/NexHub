/// §170 对齐回归（R52-01…R52-05，JSoup DOM shim / JS 沙箱路径）：
/// 重复属性首值、nodeName 大小写、rawtext/plaintext 解析、HTML5 实体解码、
/// 注释与 doctype 节点。期望口径：jsoup 1.16.2。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';

String _cps(String s) => s.codeUnits
    .map((c) => 'U+${c.toRadixString(16).toUpperCase().padLeft(4, '0')}')
    .join(' ');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late JsEngine e;
  setUp(() {
    e = JsEngine();
  });

  String parse(String html, [String? base]) =>
      'var doc = org.jsoup.Jsoup.parse(${jsonEncode(html)}'
      '${base == null ? '' : ', ${jsonEncode(base)}'});\n';

  group('R52-01 重复属性取首个值', () {
    test('id/class/自定义属性与选择器', () {
      final src = parse('<div id=a id=b class=x class=y data-k="1" data-k=2>x</div>');
      expect(e.eval("${src}doc.selectFirst('div').attr('id')"), 'a');
      expect(e.eval("${src}doc.selectFirst('div').attr('class')"), 'x');
      expect(e.eval("${src}doc.selectFirst('div').attr('data-k')"), '1');
      expect(e.eval("${src}doc.select('#a').length"), '1');
      expect(e.eval("${src}doc.select('#b').length"), '0');
    });
  });

  group('R52-02 nodeName', () {
    test('元素/文本/注释/doctype/文档节点名', () {
      final src = parse('<!doctype html><div>t<!--c--></div>');
      expect(e.eval('${src}doc.nodeName()'), '#document');
      expect(e.eval("${src}doc.selectFirst('div').nodeName()"), 'div');
      expect(e.eval("${src}doc.selectFirst('div').childNode(0).nodeName()"),
          '#text');
      expect(e.eval("${src}doc.selectFirst('div').childNode(1).nodeName()"),
          '#comment');
      expect(e.eval('${src}doc.childNode(0).nodeName()'), '#doctype');
      expect(e.eval("${src}doc.selectFirst('div').tagName()"), 'div');
    });
  });

  group('R52-03 rawtext / plaintext 解析', () {
    test('iframe/xmp/noembed/noframes/textarea/title 不建子元素', () {
      for (final tag in [
        'iframe',
        'xmp',
        'noembed',
        'noframes',
        'textarea',
        'title'
      ]) {
        final src = parse('<$tag><b>x</b></$tag>');
        expect(e.eval("${src}doc.selectFirst('$tag').text()"), '<b>x</b>',
            reason: tag);
        expect(e.eval("${src}doc.selectFirst('$tag').children().size()"), '0',
            reason: tag);
        expect(e.eval("${src}doc.selectFirst('$tag').data()"), '',
            reason: tag);
        expect(e.eval("${src}doc.selectFirst('$tag').html()"),
            '&lt;b&gt;x&lt;/b&gt;',
            reason: tag);
      }
    });

    test('script 是 data 节点，plaintext 吞到 EOF', () {
      final script = parse('<script><b>x</b></script>');
      expect(e.eval("${script}doc.selectFirst('script').data()"),
          '<b>x</b>');
      expect(e.eval("${script}doc.selectFirst('script').text()"), '');
      expect(e.eval("${script}doc.selectFirst('script').outerHtml()"),
          '<script><b>x</b></script>');
      final plain = parse('<plaintext><b>x</b></p>tail');
      expect(e.eval('${plain}doc.body().text()'), '<b>x</b></p>tail');
      expect(e.eval('${plain}doc.body().children().size()'), '1');
    });
  });

  group('R52-04 HTML5 实体解码', () {
    test('命名实体含分号/无分号与属性上下文', () {
      final src = parse('<p>&equals;|&lang;|&notin;|&Alpha;|&copy|&nbsp|'
          '&equals|&NBSP;|&ampx|&amp=1</p>');
      expect(
          _cps(e.eval("${src}doc.selectFirst('p').wholeText()")),
          _cps('=|\u27E8|\u2209|\u0391|\u00A9|\u00A0|&equals|\u00A0|'
              '&ampx|&=1'));
      // 经 JS 桥返回值在 NUL 处会被截断，码点比较放在 JS 侧完成。
      String codes(String expr) => e.eval('$expr.split("").map(function(c){'
          'return c.charCodeAt(0);}).join(",")');
      final a = parse('<a title="&#x80;&#x81;&amp=2&amp;=&copy=3&equals=4'
          '&equals;&#0;">x</a>');
      expect(codes("${a}doc.selectFirst('a').attr('title')"),
          codes("'\\u20AC\\u0081&amp=2&=&copy=3&equals=4=\\u0000'"));
    });

    test('数字实体：C1 映射、代理区/越界替换、NUL 保留', () {
      final cases = <String, String>{
        '&#x80;': '\u20AC',
        '&#x81;': '\u0081',
        '&#x82;': '\u201A',
        '&#x85;': '\u2026',
        '&#x8D;': '\u008D',
        '&#x9D;': '\u009D',
        '&#x9F;': '\u0178',
        '&#0;': '\u0000',
        '&#xD800;': '\uFFFD',
        '&#xDFFF;': '\uFFFD',
        '&#x110000;': '\uFFFD',
        '&#x7FFFFFFF;': '\uFFFD',
        '&#xFFFE;': '\uFFFE',
        '&#xFFFF;': '\uFFFF',
        '&#x10FFFF;': '\u{10FFFF}',
        '&#128;': '\u20AC',
        '&#153;': '\u2122',
        '&#65;': 'A',
      };
      cases.forEach((src, want) {
        final p = parse('<p>$src</p>');
        // NUL 等控制字符经 JS 桥返回值会被截断，码点比较放在 JS 侧完成。
        final got = e.eval("${p}doc.selectFirst('p').text()"
            '.split("").map(function(c){return c.charCodeAt(0);}).join(",")');
        final exp = want.codeUnits.join(',');
        expect(got, exp, reason: src);
      });
    });
  });

  group('R52-05 注释与 doctype 节点', () {
    test('doctype/注释序列化、data、ownText', () {
      final src = parse('<!DOCTYPE html><html><body><!--top-->'
          '<div>a<!--in-->b</div></body></html>');
      expect(e.eval('${src}doc.html()'),
          '<!doctype html><html><head></head><body><!--top-->'
          '<div>a<!--in-->b</div></body></html>');
      expect(e.eval('${src}doc.data()'), 'topin');
      expect(e.eval('${src}doc.body().ownText()'), '');
      expect(e.eval("${src}doc.selectFirst('div').ownText()"), 'ab');
      expect(e.eval("${src}doc.selectFirst('div').wholeText()"), 'ab');
      // R29 既有保留：doc.select("*") 基准含 Document(#root)，NexHub 不含。
      expect(e.eval("${src}doc.select('*').size()"), '4');
      expect(e.eval('${src}doc.childNode(0).nodeName()'), '#doctype');
      expect(e.eval('${src}doc.childNode(0).outerHtml()'), '<!doctype html>');
    });

    test('文档级注释/doctype 归属与排序', () {
      final src = parse('<!--a--><!DOCTYPE html><!--b--><html><head></head>'
          '<body><!--c--><div>x</div></body></html><!--d-->');
      expect(e.eval('${src}doc.data()'), 'abcd');
      expect(e.eval('${src}doc.body().html()'),
          '<!--c--><div>x</div><!--d-->');
      expect(e.eval('${src}doc.childNode(0).nodeName()'), '#comment');
      expect(e.eval('${src}doc.childNode(1).nodeName()'), '#doctype');
      expect(e.eval('${src}doc.childNode(2).nodeName()'), '#comment');
      expect(e.eval('${src}doc.childNode(3).nodeName()'), 'html');
      final src2 = parse('<!--pre--><div>x</div><!--post-->');
      expect(e.eval('${src2}doc.data()'), 'prepost');
      expect(e.eval('${src2}doc.body().html()'),
          '<div>x</div><!--post-->');
      expect(e.eval('${src2}doc.childNode(0).nodeName()'), '#comment');
      expect(e.eval('${src2}doc.childNode(1).nodeName()'), 'html');
    });

    test('doctype 后 title/p 进 head/body；注释可克隆/设置/移除', () {
      final src = parse('<!DOCTYPE html><title>T</title><p>x</p>');
      expect(e.eval('${src}doc.childNode(0).nodeName()'), '#doctype');
      expect(e.eval('${src}doc.childNode(1).nodeName()'), 'html');
      expect(e.eval('${src}doc.head().html()'), '<title>T</title>');
      expect(e.eval('${src}doc.body().html()'), '<p>x</p>');
      final dc = parse('<div>a<!--c--></div>');
      expect(e.eval("${dc}doc.selectFirst('div').html()"), 'a<!--c-->');
      expect(e.eval("${dc}doc.selectFirst('div').childNode(1).toString()"),
          '<!--c-->');
      expect(e.eval("${dc}doc.selectFirst('div').childNode(1).outerHtml()"),
          '<!--c-->');
      expect(e.eval("${dc}doc.selectFirst('div').clone().html()"),
          'a<!--c-->');
      expect(e.eval("${dc}doc.selectFirst('div').html('x<!--k-->y').html()"),
          'x<!--k-->y');
      expect(e.eval("${dc}doc.selectFirst('div').childNode(1).remove().__kind"),
          'comment');
      // 每次 eval 都会重新 parse（src 以 var doc = parse(...) 开头），
      // 连续修改要放在同一段脚本里。
      expect(
          e.eval("${parse('<div>a<!--c--></div>')}"
              "var d2 = doc.selectFirst('div');"
              "d2.childNode(1).remove();d2.html()"),
          'a');
      expect(e.eval("${parse('<div><!--k--></div>')}"
          "doc.selectFirst('div').data()"), 'k');
      expect(e.eval("${parse('<title>a<!--c-->b</title>')}doc.title()"),
          'a<!--c-->b');
      final dt = parse('<!DOCTYPE html><div>x</div>');
      expect(e.eval('${dt}doc.childNode(0).toString()'), '<!doctype html>');
      expect(e.eval('${dt}doc.children().size()'), '1');
      expect(e.eval('${dt}doc.child(0).tagName()'), 'html');
    });
  });
}
