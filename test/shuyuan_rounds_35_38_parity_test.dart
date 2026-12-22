/// §158–§161（第三十五~三十八轮）收口回归：
/// - R42-01 Map/List 内容的 `src` 绑定保持原始对象；
/// - R43-01/02/03 正文插图选项进入 replaceRegex 输入、同 URL 各用各的选项、
///   普通子资源 URL 不继承前缀选项；
/// - R44-01/02/03 Java URLEncoder/URLDecoder 字符集与错误语义、TextUtils.equals null；
/// - R47-02 method 空白不 trim（对齐基准降级 GET）。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/novel_block.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/model/rule_content.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book_chapter.dart';
import 'package:nexhub/features/shuyuan/web_book/book_content.dart';
import 'package:shared_preferences/shared_preferences.dart';

XiaoshuoBookSource _source() => XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://src.test',
      'bookSourceName': 'round35-image-options',
      'ruleContent': <String, dynamic>{'content': '#c@html'},
    });

List<NovelBlock> _parse(String body) => BookContent.analyzeContent(
      bookSource: _source(),
      book: XiaoshuoBook(bookUrl: 'https://src.test/b', name: '书'),
      bookChapter: XiaoshuoBookChapter(
        bookUrl: 'https://src.test/b',
        url: 'https://src.test/c/1.html',
      ),
      baseUrl: 'https://src.test/c/1.html',
      redirectUrl: 'https://src.test/c/1.html',
      body: body,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  group('R42-01 src 绑定', () {
    test('Map 内容 src 保持对象，可 src.name / src["k"]', () {
      final r = AnalyzeRule()
        ..setContent(<String, dynamic>{'name': '书名', 'items': <dynamic>[1, 2]});
      expect(r.getString('@js:src.name'), '书名');
      expect(r.getString('@js:src["items"].length'), '2');
      expect(r.getString('@js:Array.isArray(src.items) ? "Y" : "N"'), 'Y');
    });

    test('List 内容 src 保持数组', () {
      final r = AnalyzeRule()..setContent(<String>['甲', '乙']);
      expect(r.getString("@js:src.length + '|' + src[1]"), '2|乙');
    });
  });

  group('R43-01/02/03 正文插图选项与 replaceRegex 输入', () {
    test('replaceRegex 输入保留图片 URL 选项尾巴', () {
      final out = BookContent.finalizeChapter(
        blocks: <NovelBlock>[
          const NovelImageBlock('https://cdn.test/i.png',
              clickScript: 'a()', rawParam: ',{"click":"a()"}'),
        ],
        contentRule: ContentRule(
            replaceRegex:
                r'''@js:result.indexOf(',{"click":"a()"}') >= 0 ? 'FOUND' : 'MISS' '''),
        analyzeRule: AnalyzeRule(),
        mediaSource: false,
      );
      final texts = out.whereType<NovelTextBlock>().map((b) => b.text.trim());
      expect(texts, contains('FOUND'));
    });

    test('同 URL 多张图各自保留自己的选项', () {
      final blocks = _parse('<div id="c"><p>'
          '<img src="https://cdn.test/i.png,{&quot;style&quot;:&quot;text&quot;,'
          '&quot;click&quot;:&quot;a()&quot;}">'
          '<img src="https://cdn.test/i.png,{&quot;click&quot;:&quot;b()&quot;}">'
          '</p></div>');
      final images = blocks.whereType<NovelImageBlock>().toList();
      expect(images.length, 2);
      expect(images[0].clickScript, 'a()');
      expect(images[0].inline, isTrue);
      expect(images[1].clickScript, 'b()');
      expect(images[1].inline, isFalse);
    });

    test('普通子资源 URL 不继承前缀图片的选项', () {
      final blocks = _parse('<div id="c"><p>'
          '<img src="https://cdn.test/i.png,{&quot;click&quot;:&quot;a()&quot;}">'
          '<img src="https://cdn.test/i.png?w=2">'
          '</p></div>');
      final images = blocks.whereType<NovelImageBlock>().toList();
      expect(images.length, 2);
      expect(images[0].clickScript, 'a()');
      expect(images[1].url, 'https://cdn.test/i.png?w=2');
      expect(images[1].clickScript, isNull);
    });
  });

  group('R44-01/02/03 Java 编解码与文本工具', () {
    test('URLEncoder/URLDecoder 支持 GBK 与 UTF-8', () {
      final e = JsEngine();
      final out = e.eval('''
(function () {
  return JSON.stringify({
    gbk: Packages.java.net.URLEncoder.encode('中文', 'GBK'),
    gbkBack: Packages.java.net.URLDecoder.decode('%D6%D0%CE%C4', 'GBK'),
    utf8: Packages.java.net.URLEncoder.encode('a b&c=中文', 'UTF-8'),
    utf8Back: Packages.java.net.URLDecoder.decode('a+b%26c%3D%E4%B8%AD%E6%96%87', 'UTF-8')
  });
})()
''');
      e.dispose();
      final m = jsonDecode(out) as Map<String, dynamic>;
      expect(m['gbk'], '%D6%D0%CE%C4');
      expect(m['gbkBack'], '中文');
      expect(m['utf8'], 'a+b%26c%3D%E4%B8%AD%E6%96%87');
      expect(m['utf8Back'], 'a b&c=中文');
    });

    test('URLDecoder 截断 % 抛 IllegalArgumentException；非法 UTF-8 产替换符', () {
      final e = JsEngine();
      final out = e.eval('''
(function () {
  var err = '';
  try {
    Packages.java.net.URLDecoder.decode('a%2', 'UTF-8');
    err = 'NOERR';
  } catch (e) {
    err = String(e);
  }
  var bad = Packages.java.net.URLDecoder.decode('%D6%D0%CE%C4', 'UTF-8');
  return JSON.stringify({err: err, badHasRepl: bad.indexOf('\\uFFFD') >= 0, badHasPct: bad.indexOf('%') >= 0});
})()
''');
      e.dispose();
      final m = jsonDecode(out) as Map<String, dynamic>;
      expect(m['err'], contains('Incomplete trailing escape'));
      expect(m['badHasRepl'], isTrue);
      expect(m['badHasPct'], isFalse);
    });

    test('TextUtils.equals null 不与空串相等', () {
      final e = JsEngine();
      final out = e.eval('''
JSON.stringify([
  Packages.android.text.TextUtils.equals(null, ''),
  Packages.android.text.TextUtils.equals('', null),
  Packages.android.text.TextUtils.equals(null, null),
  Packages.android.text.TextUtils.equals('', '')
])''');
      e.dispose();
      expect(jsonDecode(out), <bool>[false, false, true, true]);
    });
  });

  group('R47-02 URL 选项 method 带空白按基准降级 GET', () {
    test('" POST " 不 trim，落入 GET', () {
      final a = AnalyzeUrl(
        url: 'https://h.test/api,{"method":" POST ","body":"a=1"}',
        baseUrl: 'https://h.test/',
      );
      expect(a.method, 'GET');
      final b = AnalyzeUrl(
        url: 'https://h.test/api,{"method":"POST"}',
        baseUrl: 'https://h.test/',
      );
      expect(b.method, 'POST');
    });
  });
}
