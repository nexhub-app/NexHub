/// §185 R64-01 / R64-02 回归测试：
/// - R64-01：同一脚本内 `java.getString('@get:{k}')` 与 `java.put` 的先后顺序
///   必须还原脚本调用顺序（先 get 后 put 的读取看到旧值，put 后的读取看到新值）；
/// - R64-02：规则桥 op 解析触发的嵌套 `_evalJs` 必须读到外层实时写入
///   （book 字段 / book 变量 / java 变量），不得清掉或回写旧值。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('R64-01 java.get/put 调用顺序', () {
    test('先 get 后 put：get 读旧值，put 后读新值', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '书')
        ..putVariable('k', '旧');
      final ctx = ShuyuanSourceContext('r64-order-get-before-put');
      final r = AnalyzeRule(book: book)..setContent('<p>x</p>');
      ShuyuanSourceContext.run(ctx, () {
        final out = r.getString(
            "@js:var g = '@' + 'get:{k}'; "
            "var a = java.getString(g); "
            "java.put('k', '新'); "
            "var b = java.getString(g); "
            "a + '|' + b");
        expect(out, '旧|新');
        expect(book.getVariable('k'), '新');
      });
    });

    test('put 后 get 立即看到新值（R41-02 语义保留）', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '书')
        ..putVariable('k', '旧');
      final ctx = ShuyuanSourceContext('r64-order-put-before-get');
      final r = AnalyzeRule(book: book)..setContent('<p>x</p>');
      ShuyuanSourceContext.run(ctx, () {
        final out = r.getString(
            "@js:java.put('k', 'a'); "
            "var g = '@' + 'get:{k}'; "
            "var x = java.getString(g); "
            "java.put('k', 'b'); "
            "var y = java.getString(g); "
            "x + '|' + y");
        expect(out, 'a|b');
        expect(book.getVariable('k'), 'b');
      });
    });

    test('先 get 后删除：删除前的 get 仍读旧值', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '书')
        ..putVariable('k', '旧');
      final ctx = ShuyuanSourceContext('r64-order-delete');
      final r = AnalyzeRule(book: book)..setContent('<p>x</p>');
      ShuyuanSourceContext.run(ctx, () {
        final out = r.getString(
            "@js:var g = '@' + 'get:{k}'; "
            "var a = java.getString(g); "
            "java.put('k', null); "
            "var b = java.getString(g); "
            "a + '|' + b");
        expect(out, '旧|');
        expect(book.getVariable('k'), '');
      });
    });
  });

  group('R64-02 嵌套 _evalJs 读取外层实时写入', () {
    test('外层改 book.name 后嵌套 @js 读到新标题且不回退实体', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '原标题');
      final ctx = ShuyuanSourceContext('r64-nested-book-field');
      final r = AnalyzeRule(book: book)..setContent('<p>x</p>');
      ShuyuanSourceContext.run(ctx, () {
        final out = r.getString(
            "@js:book.name = '新标题'; java.getString('@js:book.name')");
        expect(out, '新标题');
        expect(book.name, '新标题');
      });
    });

    test('外层 book.putVariable 后嵌套 @js 读到新变量且已落到书实体', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '书');
      final ctx = ShuyuanSourceContext('r64-nested-book-var');
      final r = AnalyzeRule(book: book)..setContent('<p>x</p>');
      ShuyuanSourceContext.run(ctx, () {
        final out = r.getString(
            "@js:book.putVariable('k', 'v'); "
            "java.getString(\"@js:book.getVariable('k')\")");
        expect(out, 'v');
        expect(book.getVariable('k'), 'v');
      });
    });

    test('外层 java.put 后嵌套 @js:java.get 读到新值', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '书')
        ..putVariable('k', '旧');
      final ctx = ShuyuanSourceContext('r64-nested-java-var');
      final r = AnalyzeRule(book: book)..setContent('<p>x</p>');
      ShuyuanSourceContext.run(ctx, () {
        final out = r.getString(
            "@js:java.put('k', 'x'); "
            "java.getString(\"@js:java.get('k')\")");
        expect(out, 'x');
        expect(book.getVariable('k'), 'x');
      });
    });
  });
}
