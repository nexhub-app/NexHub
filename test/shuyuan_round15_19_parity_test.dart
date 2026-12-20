/// 书源解析第十五至十八轮复审修复的对等回归：
/// - 普通列表条目保留全量 `latestChapterTitle`，整页回退按构造器截 200；
/// - 列表规则 `@put` 变量对条目字段可见；
/// - `source.getHeaderMap` 参数 / 默认 UA / 登录头开关；
/// - 源 header `@js:` 的 `java.put` 落源变量持久层；
/// - 规则 JS 的 `chapter` 字段面与 `getFileName` 的 `titleMD5` 覆盖；
/// - `preUpdateJs` 绑定 `fromBookInfo=false`。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book_chapter.dart';
import 'package:nexhub/features/shuyuan/web_book/book_list.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ShuyuanSourceContext.resetForTest();
    JsEngine.resetPoolForTest();
  });

  test('普通列表条目带全量最新章节；列表规则 @put 对字段可见', () {
    final source = XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://list.test',
      'bookSourceName': 'list-full-latest',
      'bookSourceType': 0,
      'ruleSearch': <String, dynamic>{
        'bookList': '#list li@put:{sig:"a@href"}',
        'bookName': "<js>java.get('sig') ? '书' + java.get('sig') : ''</js>",
        'bookUrl': 'a@href',
        'bookLastChapter':
            "<js>var s='';for(var i=0;i<250;i++){s+='章';} s</js>",
      },
    });
    const html = '<ul id="list">'
        '<li><a href="https://list.test/b/1">x</a></li>'
        '</ul>';
    final books = BookList.analyzeBookList(
      bookSource: source,
      baseUrl: 'https://list.test/',
      body: html,
      isSearch: true,
    );
    expect(books, hasLength(1));
    expect(books.single.name, '书https://list.test/b/1');
    expect(books.single.lastChapter?.length, 200);
    expect(books.single.latestChapterTitle?.length, 250);
  });

  test('整页详情回退的 latestChapterTitle 按构造器截 200', () {
    final source = XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://detail.test',
      'bookSourceName': 'detail-fallback-cap',
      'bookSourceType': 0,
      'bookUrlPattern': '.*',
      'ruleBookInfo': <String, dynamic>{
        'name': 'h1@text',
        'lastChapter':
            "<js>var s='';for(var i=0;i<250;i++){s+='章';} s</js>",
      },
    });
    final books = BookList.analyzeBookList(
      bookSource: source,
      baseUrl: 'https://detail.test/book/1',
      body: '<h1>书名</h1>',
      isSearch: true,
    );
    expect(books, hasLength(1));
    expect(books.single.name, '书名');
    expect(books.single.lastChapter?.length, 200);
    expect(books.single.latestChapterTitle?.length, 200);
  });

  test('source.getHeaderMap 参数：默认 UA 与 hasLoginHeader 开关', () {
    final src = XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://hdr.test',
      'bookSourceName': 'header-args',
      'bookSourceType': 0,
      'header': jsonEncode(<String, String>{'X-Src': '1'}),
    });
    final ctx = ShuyuanSourceContext('header-args')..bindSource(src);
    ctx.loginHeader['Cookie'] = 'sid=1';
    ctx.loginHeader['Authorization'] = 'Bearer t';
    final engine = JsEngine();
    try {
      ShuyuanSourceContext.run(ctx, () {
        final plain = jsonDecode(
                engine.eval('JSON.stringify(source.getHeaderMap("UA-Test"))'))
            as Map<String, dynamic>;
        expect(plain['X-Src'], '1');
        expect(plain['User-Agent'], 'UA-Test');
        expect(plain.containsKey('Cookie'), isFalse);
        final login = jsonDecode(engine.eval(
                'JSON.stringify(source.getHeaderMap("UA-Test", true))'))
            as Map<String, dynamic>;
        expect(login['Cookie'], 'sid=1');
        expect(login['Authorization'], 'Bearer t');
        final autoUa =
            jsonDecode(engine.eval('JSON.stringify(source.getHeaderMap())'))
                as Map<String, dynamic>;
        expect(autoUa['User-Agent'], isNotEmpty);
        expect(autoUa.containsKey('Cookie'), isFalse);
      });
    } finally {
      engine.dispose();
    }
  });

  test('源 header @js: 的 java.put 落源变量持久层', () {
    final src = XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://hdr-js.test',
      'bookSourceName': 'header-java-put',
      'bookSourceType': 0,
      'header':
          '@js:java.put("hdrKey","HV"); JSON.stringify({"X-A":"1"})',
    });
    final ctx = ShuyuanSourceContext('header-java-put')..bindSource(src);
    late String value;
    ShuyuanSourceContext.run(ctx, () {
      final au = AnalyzeUrl(
        url: 'https://hdr-js.test/x',
        baseUrl: 'https://hdr-js.test',
        source: src,
      );
      value = au.resolveRequestHeaders()['X-A'] ?? '';
    });
    expect(value, '1');
    expect(ctx.sourceVars['__v:hdrKey'], 'HV');
  });

  test('规则 JS 的 chapter 字段面与 getFileName 采用已设 titleMD5', () {
    final ch = XiaoshuoBookChapter(
      bookUrl: 'https://ch.test/b/1',
      url: 'https://ch.test/c/1.html',
      title: '第一章',
      index: 1,
      wordCount: '100',
      reviewImg: 'https://img.test/r.png',
      resourceUrl: 'res://chapter/1',
      tocLevel: 2,
      start: 10,
      end: 20,
      startFragmentId: 'sf',
      endFragmentId: 'ef',
      variable: '{"v":"1"}',
      titleMD5: 'tm123',
    );
    final rule = AnalyzeRule(
      book: XiaoshuoBook(bookUrl: 'https://ch.test/b/1', name: '书'),
      chapter: ch,
    )..setContent('<p>x</p>');
    final fields = rule.getString(
        "<js>[chapter.resourceUrl, chapter.tocLevel, chapter.start, "
        "chapter.end, chapter.titleMD5, chapter.wordCount, chapter.reviewImg, "
        "chapter.startFragmentId, chapter.endFragmentId].join('|')</js>");
    expect(fields,
        'res://chapter/1|2|10|20|tm123|100|https://img.test/r.png|sf|ef');
    final name = rule.getString("<js>chapter.getFileName('txt')</js>");
    expect(name, '00001-tm123.txt');
  });

  test('preUpdateJs 绑定 fromBookInfo=false', () {
    final book = XiaoshuoBook(bookUrl: 'https://pre.test/b/1', name: '书');
    final pre = AnalyzeRule(book: book, preUpdateJs: true)
      ..setContent('<p>x</p>');
    expect(pre.getString('<js>String(fromBookInfo)</js>'), 'false');
    final normal = AnalyzeRule(book: book)..setContent('<p>x</p>');
    expect(normal.getString('<js>String(fromBookInfo)</js>'), 'false');
  });
}
