/// 规则求值绑定对齐（审计 N29-06 / N29-07）：
/// - 无书上下文时 JS `book` 为 null，有书时是同一个代理对象；
/// - 列表条目在字段求值前就带上 URL 阶段变量与来源元数据；
/// - jsLib 首个库失败/未就绪时主脚本不执行，恢复后照常执行；
/// - 上一轮注入、当前轮不再提供的绑定键回到未定义。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/web_book/book_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

XiaoshuoBookSource _source(Map<String, dynamic> json) {
  return XiaoshuoBookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': 'https://bind.test',
    'bookSourceName': 'bind-test',
    'bookSourceType': 0,
    ...json,
  });
}

const _listHtml = '''
<ul id="list">
  <li class="item"><a class="name" href="/book/a.html">占位</a></li>
</ul>''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ShuyuanSourceContext.resetForTest();
    JsEngine.resetPoolForTest();
  });

  group('book 绑定可空', () {
    test('无书上下文：JS 读到的 book 是 null', () {
      final ctx = ShuyuanSourceContext('bind-none');
      final rule = AnalyzeRule()..setContent('<i>x</i>');
      final out = ShuyuanSourceContext.run(
        ctx,
        () => rule.getString("<js>book === null ? 'YES' : 'NO'</js>"),
      );
      expect(out, 'YES');
    });

    test('有书上下文：JS 读到同一个书对象字段', () {
      final ctx = ShuyuanSourceContext('bind-book');
      final book = XiaoshuoBook(bookUrl: 'https://bind.test/b/1', name: '书名')
        ..author = '作者';
      final rule = AnalyzeRule(book: book)..setContent('<i>x</i>');
      final out = ShuyuanSourceContext.run(
        ctx,
        () => rule.getString("<js>book === null ? 'NO' : book.name</js>"),
      );
      expect(out, '书名');
    });

    test('脚本把 book 置 null 后，下一轮求值重新发布书对象', () {
      final ctx = ShuyuanSourceContext('bind-reset');
      final book = XiaoshuoBook(bookUrl: 'https://bind.test/b/2', name: '二书');
      final rule = AnalyzeRule(book: book)..setContent('<i>x</i>');
      ShuyuanSourceContext.run(
        ctx,
        () => rule.getString('<js>book = null; "ok"</js>'),
      );
      final out = ShuyuanSourceContext.run(
        ctx,
        () => rule.getString("<js>book === null ? 'NO' : book.name</js>"),
      );
      expect(out, '二书');
    });
  });

  group('book.useReplaceRule（legado Book 属性）', () {
    XiaoshuoBook newBook() =>
        XiaoshuoBook(bookUrl: 'https://bind.test/b/replace', name: '替换规则');

    test('setUseReplaceRule 可调用不抛错，getUseReplaceRule 读回 false', () {
      final ctx = ShuyuanSourceContext('bind-replace-set');
      final rule = AnalyzeRule(book: newBook())..setContent('<i>x</i>');
      final out = ShuyuanSourceContext.run(
        ctx,
        () => rule.getString(
          "<js>book.setUseReplaceRule(false); "
          "String(book.getUseReplaceRule()) + '|' + String(book.useReplaceRule)</js>",
        ),
      );
      expect(out, 'false|false');
    });

    test('未设置时 getUseReplaceRule 为 null，属性赋值同样生效', () {
      final ctx = ShuyuanSourceContext('bind-replace-default');
      final rule = AnalyzeRule(book: newBook())..setContent('<i>x</i>');
      final before = ShuyuanSourceContext.run(
        ctx,
        () => rule.getString(
          "<js>book.getUseReplaceRule() === null ? 'null' : 'set'</js>",
        ),
      );
      expect(before, 'null');
      final after = ShuyuanSourceContext.run(
        ctx,
        () => rule.getString(
          "<js>book.useReplaceRule = true; "
          "String(book.getUseReplaceRule())</js>",
        ),
      );
      expect(after, 'true');
    });

    test('正文规则脚本里调用后仍返回规则结果（不再整段判空）', () {
      final ctx = ShuyuanSourceContext('bind-replace-content');
      final rule = AnalyzeRule(book: newBook())..setContent('<p>正文</p>');
      final out = ShuyuanSourceContext.run(
        ctx,
        () => rule.getString(
          "<js>book.setUseReplaceRule(false); '内容OK'</js>",
        ),
      );
      expect(out, '内容OK');
    });
  });

  group('列表阶段的 Book 播种', () {
    test('字段规则求值前就能读到 URL 阶段变量与来源元数据', () {
      final source = _source(<String, dynamic>{
        'ruleSearch': <String, dynamic>{
          'bookList': '#list .item',
          'name':
              "<js>(book === null ? 'X' : book.origin) + '|' + book.getVariable('sign')</js>",
          'bookUrl': 'a@href',
        },
      });
      final ctx = ShuyuanSourceContext('bind-list')..bindSource(source);
      final books = ShuyuanSourceContext.run(
        ctx,
        () => BookList.analyzeBookList(
          bookSource: source,
          baseUrl: 'https://bind.test/search?q=1',
          body: _listHtml,
          isSearch: true,
          ruleData: const <String, String>{'sign': 'v1'},
        ),
      );
      expect(books, hasLength(1));
      expect(books.first.name, 'https://bind.test|v1');
      // URL 阶段变量随书带走，后续阶段 @get/java.get 仍可读。
      expect(books.first.variableMap['sign'], 'v1');
    });

    test('整页回退同样接收 URL 阶段变量', () {
      final source = _source(<String, dynamic>{
        'ruleSearch': <String, dynamic>{
          // 列表规则命中为空 → 整页按详情解析
          'bookList': '#nope',
        },
        'ruleBookInfo': <String, dynamic>{
          'name': "<js>book.getVariable('sign')</js>",
        },
      });
      final ctx = ShuyuanSourceContext('bind-detail')..bindSource(source);
      final books = ShuyuanSourceContext.run(
        ctx,
        () => BookList.analyzeBookList(
          bookSource: source,
          baseUrl: 'https://bind.test/detail/1',
          body: _listHtml,
          isSearch: true,
          ruleData: const <String, String>{'sign': 'v2'},
        ),
      );
      expect(books, hasLength(1));
      expect(books.first.name, 'v2');
    });
  });

  group('jsLib 生命周期', () {
    test('首个库执行失败：本轮主脚本不执行，库修好后照常执行', () {
      final ctx = ShuyuanSourceContext('bind-lib-fail')
        ..jsLib = '{"lib":"https://bind.test/lib.js"}';
      ctx.ajaxCache['https://bind.test/lib.js'] = 'throw new Error("broken");';
      final rule = AnalyzeRule()..setContent('<i>x</i>');
      final blocked = ShuyuanSourceContext.run(
        ctx,
        () => rule.getString("<js>'ran'</js>"),
      );
      expect(blocked, '');
      // 修好库内容后重试（引擎仍按源池化，标记未应用）。
      ctx.ajaxCache['https://bind.test/lib.js'] = r'var libReady = 1;';
      final ok = ShuyuanSourceContext.run(
        ctx,
        () => rule.getString("<js>libReady === 1 ? 'ran' : 'no'</js>"),
      );
      expect(ok, 'ran');
    });

    test('库还未下载：登记待抓取并阻断本轮主脚本', () {
      final ctx = ShuyuanSourceContext('bind-lib-pending')
        ..jsLib = '{"lib":"https://bind.test/lazy.js"}';
      final rule = AnalyzeRule()..setContent('<i>x</i>');
      final out = ShuyuanSourceContext.run(
        ctx,
        () => rule.getString("<js>'ran'</js>"),
      );
      expect(out, '');
      expect(ctx.ajaxPending, contains('https://bind.test/lazy.js'));
    });
  });

  group('绑定残留', () {
    test('本轮未提供的绑定键回到未定义', () {
      final engine = JsEngine.forSource(null);
      expect(engine.eval('typeof onlyThisRound', bindings: {
        'onlyThisRound': 1,
      }), 'number');
      expect(engine.eval('typeof onlyThisRound'), 'undefined');
      engine.dispose();
    });
  });
}
