/// §186 R65-01..R65-04 回归测试：规则桥重放的顺序语义。
/// - R65-01：推测轮（会被回滚重跑的轮次）里 `put` / syOp 写入宿主变量表与 ctx
///   变量层的值，必须在重跑前撤回，不能污染书/章节/源变量。
/// - R65-02：嵌套 `_evalJs` 读 `__javaVars` 只能看到外层脚本在它之前完成的
///   `java.put`（按 `__syopSeq` 序号过滤，不能看到外层在嵌套调用之后才 put 的值）。
/// - R65-03：嵌套 `_evalJs` 的 `chapter.*` 读到的应是外层刚直改过的章节状态
///   （引擎快照覆盖实体旧值），而不是等外层收敛才回写的宿主实体旧值。
/// - R65-04：解析规则 op 触发的嵌套求值不得用嵌套自己的排空快照覆盖外层的
///   `_lastJava*`（外层尾部回写必须用外层这一轮的结果）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book_chapter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('R65-01 推测轮 put 不污染宿主变量', () {
    test('条件分支为真的推测写入回滚后书变量保持旧值', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '书')
        ..putVariable('k', '原');
      final ctx = ShuyuanSourceContext('r65-speculative-book-put');
      final r = AnalyzeRule(book: book)..setContent('<p>x</p>');
      ShuyuanSourceContext.run(ctx, () {
        r.getString(
            "@js:var g = '@' + 'get:{k}'; "
            "if (!java.getString(g)) { java.put('k', 'leak'); } "
            "java.getString(g)");
        // 第 0 轮看到占位空串、put 了 leak；收敛轮重跑后该写入必须撤回。
        expect(book.getVariable('k'), '原');
        // 紧接着的下一条规则读取也不能看到 leak。
        expect(r.getString('@get:{k}'), '原');
      });
    });

    test('条件分支为真的推测写入回滚后章节变量保持旧值', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '书');
      final chapter = XiaoshuoBookChapter(
        bookUrl: 'https://x.test/b',
        url: 'https://x.test/1',
        title: '章',
      )..putVariable('ck', '旧章');
      final ctx = ShuyuanSourceContext('r65-speculative-chapter-put');
      final r = AnalyzeRule(book: book, chapter: chapter)
        ..setContent('<p>x</p>');
      ShuyuanSourceContext.run(ctx, () {
        r.getString(
            "@js:var g = '@' + 'get:{ck}'; "
            "if (!java.getString(g)) { java.put('ck', 'leak'); } "
            "java.getString(g)");
        expect(chapter.getVariable('ck'), '旧章');
        expect(r.getString('@get:{ck}'), '旧章');
      });
    });

    test('收敛轮的写入才是最终值', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '书')
        ..putVariable('k', '原');
      final ctx = ShuyuanSourceContext('r65-committed-book-put');
      final r = AnalyzeRule(book: book)..setContent('<p>x</p>');
      ShuyuanSourceContext.run(ctx, () {
        final out = r.getString(
            "@js:var g = '@' + 'get:{k}'; "
            "if (java.getString(g) == '原') { java.put('k', '新'); } "
            "java.getString(g)");
        expect(out, '新');
        expect(book.getVariable('k'), '新');
      });
    });
  });

  group('R65-02 嵌套 java.get 只看嵌套调用点之前的 java.put', () {
    test('嵌套在两次 put 之间调用：读旧 put 值而不是第二次 put 的未来值', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '书')
        ..putVariable('k', '原');
      final ctx = ShuyuanSourceContext('r65-nested-java-get-order');
      final r = AnalyzeRule(book: book)..setContent('<p>x</p>');
      ShuyuanSourceContext.run(ctx, () {
        final out = r.getString(
            "@js:var g = '@' + 'get:{k}'; "
            "java.put('k', '旧2'); "
            "var inner = java.getString(\"@js:java.get('k')\"); "
            "java.put('k', '新2'); "
            "inner + '|' + java.getString(g)");
        expect(out, '旧2|新2');
        expect(book.getVariable('k'), '新2');
      });
    });
  });

  group('R65-03 嵌套 chapter 绑定看到外层刚直改的状态', () {
    test('外层 chapter.putVariable 后嵌套 @js:chapter.getVariable 读到新值', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '书');
      final chapter = XiaoshuoBookChapter(
        bookUrl: 'https://x.test/b',
        url: 'https://x.test/1',
        title: '章',
      )..putVariable('ck', '旧章');
      final ctx = ShuyuanSourceContext('r65-nested-chapter-put');
      final r = AnalyzeRule(book: book, chapter: chapter)
        ..setContent('<p>x</p>');
      ShuyuanSourceContext.run(ctx, () {
        final out = r.getString(
            "@js:chapter.putVariable('ck', '新章'); "
            "java.getString(\"@js:chapter.getVariable('ck')\")");
        expect(out, '新章');
        expect(chapter.getVariable('ck'), '新章');
      });
    });

    test('外层直改 chapter.variableMap 后嵌套读新值', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '书');
      final chapter = XiaoshuoBookChapter(
        bookUrl: 'https://x.test/b',
        url: 'https://x.test/1',
        title: '章',
      )..putVariable('ck', '旧章');
      final ctx = ShuyuanSourceContext('r65-nested-chapter-map');
      final r = AnalyzeRule(book: book, chapter: chapter)
        ..setContent('<p>x</p>');
      ShuyuanSourceContext.run(ctx, () {
        final out = r.getString(
            "@js:chapter.variableMap['ck'] = '直改'; "
            "java.getString(\"@js:chapter.getVariable('ck')\")");
        expect(out, '直改');
        expect(chapter.getVariable('ck'), '直改');
      });
    });

    test('外层 chapter 删除后嵌套读回空串', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '书');
      final chapter = XiaoshuoBookChapter(
        bookUrl: 'https://x.test/b',
        url: 'https://x.test/1',
        title: '章',
      )..putVariable('ck', '旧章');
      final ctx = ShuyuanSourceContext('r65-nested-chapter-delete');
      final r = AnalyzeRule(book: book, chapter: chapter)
        ..setContent('<p>x</p>');
      ShuyuanSourceContext.run(ctx, () {
        final out = r.getString(
            "@js:chapter.putVariable('ck', null); "
            "java.getString(\"@js:chapter.getVariable('ck')\")");
        expect(out, '');
        expect(chapter.getVariable('ck'), '');
      });
    });
  });

  group('R65-04 嵌套求值不覆盖外层排空快照', () {
    test('非收敛轮尾部回写仍用外层本轮快照（嵌套 java.put 不顶替）', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '书')
        ..putVariable('n', '0');
      final ctx = ShuyuanSourceContext('r65-nested-drain-snapshot');
      final r = AnalyzeRule(book: book)..setContent('<p>x</p>');
      ShuyuanSourceContext.run(ctx, () {
        // 第二个规则文本含随机数 → 每轮缓存键都不同，强制 5 轮都不收敛。
        r.getString(
            "@js:java.put('n', 'v1'); "
            "java.getString(\"@js:java.put('inner', 'x'); java.get('n')\"); "
            "java.getString(\"@js:'a' + Math.random()\")");
        // 外层第 4 轮 put 的 n='v1' 必须经外层快照回写，而不是被嵌套快照吞掉。
        expect(book.getVariable('n'), 'v1');
        // 嵌套自身收敛的写入照常落下。
        expect(book.getVariable('inner'), 'x');
      });
    });
  });
}
