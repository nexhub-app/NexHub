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

  test('规则 JS source.getHeaderMap() 求值 @js: header：java.put/get 只落源变量层', () {
    final src = XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://hdr-rule-js.test',
      'bookSourceName': 'header-rule-js-put',
      'bookSourceType': 0,
      'header': '@js:'
          'var before = java.get("hdrKey");'
          'var bn = java.get("bookName");'
          'var rk = java.get("ruleKey");'
          'java.put("hdrKey", "HV2");'
          'java.put("ruleKey", "fromHeader");'
          'java.put("tmpKey", null);'
          'java.put("delKey", null);'
          'JSON.stringify({"X-A":"1","X-Before":before,'
          '"X-BookName":bn,"X-RuleKey":rk})',
    });
    final book = XiaoshuoBook.fromJson(<String, dynamic>{
      'bookUrl': 'https://hdr-rule-js.test/b/1',
      'name': '种子书',
    });
    final chapter = XiaoshuoBookChapter(
      bookUrl: 'https://hdr-rule-js.test/b/1',
      url: 'https://hdr-rule-js.test/c/1',
      title: '第一章',
      index: 1,
    );
    final ctx = ShuyuanSourceContext('header-rule-js-put')..bindSource(src);
    ctx.sourceVars['__v:hdrKey'] = 'HV1';
    ctx.sourceVars['__v:tmpKey'] = 'T';
    ShuyuanSourceContext.run(ctx, () {
      final rule = AnalyzeRule(book: book, chapter: chapter)
        ..setContent('<div>x</div>');
      // 规则层变量（有章节时落 chapter.variableMap）
      rule.put('ruleKey', 'ruleValue');
      rule.put('delKey', 'keepRule');
      final out = jsonDecode(
              rule.getString('<js>JSON.stringify(source.getHeaderMap())</js>'))
          as Map<String, dynamic>;
      expect(out['X-A'], '1');
      // BaseSource.get 只读 v_<sourceKey>_<key> 源变量：__v:hdrKey 命中；
      // bookName/title 不是 AnalyzeRule 的特例键（书/章节变量不参与）。
      expect(out['X-Before'], 'HV1');
      expect(out['X-BookName'], '');
      // 规则层已有 ruleKey，但 header 脚本的 java.get 只读源变量层。
      expect(out['X-RuleKey'], '');
      // java.put 落 __v: 源变量（覆盖 + 新增），不动规则/书/章节变量层。
      expect(ctx.sourceVars['__v:hdrKey'], 'HV2');
      expect(ctx.sourceVars['__v:ruleKey'], 'fromHeader');
      // java.put(k, null) 只删源 __v: 键，规则层同名变量保留。
      expect(ctx.sourceVars.containsKey('__v:tmpKey'), isFalse);
      expect(chapter.variableMap['delKey'], 'keepRule');
      expect(chapter.variableMap.containsKey('tmpKey'), isFalse);
      expect(chapter.variableMap['ruleKey'], 'ruleValue');
      expect(chapter.variableMap.containsKey('hdrKey'), isFalse);
      expect(book.variableMap.containsKey('hdrKey'), isFalse);
      // 规则 JS 正常口径不受影响：仍读规则层变量。
      final rv = rule.getString("<js>java.get('ruleKey')</js>");
      expect(rv, 'ruleValue');
    });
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
