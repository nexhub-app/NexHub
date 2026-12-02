/// 书级大变量（审计 M29-01）：`putVariable` 在 10000 字符处分流到
/// `bigVariableMap`，不进 `variableMap`/`variable`；`getVariable` 回退读取，
/// null 删除两层；JS `book.putVariable/putBigVariable` 走同一条链路。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';

String _big(int n) => 'x' * n;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ShuyuanSourceContext.resetForTest();
    JsEngine.resetPoolForTest();
  });

  test('putVariable：≥10000 字符转大变量，不进 variable JSON', () {
    final book = XiaoshuoBook(bookUrl: 'https://b.test/1', name: '书');
    book.putVariable('small', 'v');
    book.putVariable('big', _big(10000));

    expect(book.variableMap['small'], 'v');
    expect(book.variableMap.containsKey('big'), isFalse);
    expect(book.bigVariableMap['big']!.length, 10000);
    expect(book.variable, contains('small'));
    expect(book.variable, isNot(contains('big')));
    expect(book.getVariable('big').length, 10000);
    expect(book.getVariable('small'), 'v');

    // 落回小值：从大变量搬回普通表。
    book.putVariable('big', 'v2');
    expect(book.variableMap['big'], 'v2');
    expect(book.bigVariableMap.containsKey('big'), isFalse);
  });

  test('putVariable(null) 同时删除两层', () {
    final book = XiaoshuoBook(bookUrl: 'https://b.test/1', name: '书');
    book.putVariable('big', _big(12000));
    expect(book.getVariable('big'), isNotEmpty);
    book.putVariable('big', null);
    expect(book.bigVariableMap.containsKey('big'), isFalse);
    expect(book.getVariable('big'), '');
  });

  test('JS book.putVariable 走阈值分流并回写宿主书对象', () {
    final book = XiaoshuoBook(bookUrl: 'https://b.test/1', name: '书');
    final ctx = ShuyuanSourceContext('book-big-var');
    final rule = AnalyzeRule(book: book)..setContent('<i>x</i>');
    final out = ShuyuanSourceContext.run(
      ctx,
      () => rule.getString(
          "<js>book.putVariable('big', 'x'.repeat(12000));"
          "book.getVariable('big').length</js>"),
    );
    expect(out, '12000');
    expect(book.bigVariableMap['big']!.length, 12000);
    expect(book.variableMap.containsKey('big'), isFalse);
    expect(book.getVariable('big').length, 12000);
  });

  test('JS book.putBigVariable/getBigVariable 直读直写', () {
    final book = XiaoshuoBook(bookUrl: 'https://b.test/1', name: '书');
    final ctx = ShuyuanSourceContext('book-big-api');
    final rule = AnalyzeRule(book: book)..setContent('<i>x</i>');
    final out = ShuyuanSourceContext.run(
      ctx,
      () => rule.getString(
          "<js>book.putBigVariable('k', 'vv');"
          "book.getBigVariable('k')</js>"),
    );
    expect(out, 'vv');
    expect(book.bigVariableMap['k'], 'vv');
    // 大变量不影响 variable JSON。
    expect(book.variable, isNull);
  });
}
