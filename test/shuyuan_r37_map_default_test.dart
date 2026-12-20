/// 审计 R37-01 / §138.3 对齐回归：
/// - Map 内容（`@js:` 返回对象、`java.getStringList(rule, obj)` 等）走默认模式
///   字段直读时，显式 `null` 与缺键都不执行 `##` 替换、最终回落空串（列表语境
///   空列表）；有值字段照常替换。
/// - 嵌套 Map/List 文本化保留紧凑 JSON（相对基准 Rhino/Java `toString` 的
///   有意增强，用户 2026-12-20 拍板）；`@json:` 显式 null → `"null"` 不变。
/// - 详情 `kind` 空命中不覆盖搜索/发现带入的种子，非空时 join 后截断 1000。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/web_book/book_info.dart';

AnalyzeRule _rule() => AnalyzeRule()
  ..setContent('<html><body></body></html>', 'https://x.test/')
  ..setBaseUrl('https://x.test/');

XiaoshuoBookSource _source(String kindRule) {
  return XiaoshuoBookSource.fromJson(<String, dynamic>{
    'bookSourceName': 'r37-test',
    'bookSourceUrl': 'https://x.test',
    'bookSourceType': 0,
    'ruleBookInfo': <String, dynamic>{'kind': kindRule},
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ShuyuanSourceContext.resetForTest();
  });

  group('R37-01 Map 内容默认模式字段直读', () {
    test('显式 null：getString 回落空串且不执行 ## 替换', () {
      final r = _rule();
      final content = <String, dynamic>{'meta': null};
      expect(r.getString('meta', mContent: content), '');
      // 替换正则能匹配空串（`^$`）时，基准因 `?.let` 不执行替换。
      expect(r.getString(r'meta##^$##默认', mContent: content), '');
      // 同理，替换规则即使匹配字面量 null 也不会生效。
      expect(r.getString('meta##null##N', mContent: content), '');
    });

    test('缺键：getString 回落空串且不执行 ## 替换', () {
      final r = _rule();
      final content = <String, dynamic>{'name': 'abc'};
      expect(r.getString('missing', mContent: content), '');
      expect(r.getString(r'missing##^$##默认', mContent: content), '');
      expect(r.getString('missing##^##前缀', mContent: content), '');
    });

    test('缺键 / 显式 null：getStringList 得到空列表（替换不执行）', () {
      final r = _rule();
      expect(r.getStringList('missing', mContent: {'name': 'abc'}), []);
      expect(r.getStringList(r'missing##^$##默认', mContent: {'name': 'abc'}),
          []);
      expect(r.getStringList('meta', mContent: {'meta': null}), []);
      expect(r.getStringList(r'meta##^$##默认', mContent: {'meta': null}), []);
    });

    test('有值字段照常取值与替换；显式空串仍执行替换', () {
      final r = _rule();
      final content = <String, dynamic>{'name': 'abc', 'empty': ''};
      expect(r.getString('name', mContent: content), 'abc');
      expect(r.getString('name##b##B', mContent: content), 'aBc');
      expect(r.getStringList('name##b##B', mContent: content), ['aBc']);
      // 显式空串是「有值」：基准 `"".toString()` 非 null，替换照常执行。
      expect(r.getString(r'empty##^$##默认', mContent: content), '默认');
      expect(r.getString('empty', mContent: content), '');
    });

    test('嵌套 Map/List 保留紧凑 JSON 增强（有值文本化不变）', () {
      final r = _rule();
      final content = <String, dynamic>{
        'obj': {'a': 1, 'tags': ['x', 'y']},
        'arr': ['x', 'y'],
      };
      expect(r.getString('obj', mContent: content), '{"a":1,"tags":["x","y"]}');
      expect(r.getString('arr', mContent: content), 'x\ny');
      expect(r.getStringList('arr', mContent: content), ['x', 'y']);
      expect(r.getStringList('obj', mContent: content), ['{"a":1,"tags":["x","y"]}']);
    });

    test('列表字段：数组按项做 ## 替换，不按换行二次拆分（§105.5 残余）', () {
      final r = _rule();
      final content = <String, dynamic>{
        'arr': ['xa', 'xb'],
        'multi': ['a\nb', 'c'],
      };
      expect(r.getStringList(r'arr##^x##y', mContent: content), ['ya', 'yb']);
      expect(r.getStringList('arr', mContent: content), ['xa', 'xb']);
      expect(r.getStringList('multi', mContent: content), ['a\nb', 'c']);
      // 字符串字段仍整体替换后按换行拆分
      expect(r.getStringList(r'txt##^x##y', mContent: {'txt': 'xa\nxb'}),
          ['ya', 'xb']);
    });

    test('@ 开头规则与空规则返回空且不触发替换', () {
      final r = _rule();
      final content = <String, dynamic>{'a': 'b'};
      expect(r.getString(r'@text##^$##x', mContent: content), '');
      expect(r.getStringList(r'@text##^$##x', mContent: content), []);
    });

    test('Mode.Json 口径不变：@json: 显式 null 仍文本化为 "null"', () {
      final r = _rule();
      final content = <String, dynamic>{'meta': null};
      expect(r.getString(r'@json:$.meta', mContent: content), 'null');
      expect(r.getStringList(r'@json:$.meta', mContent: content), ['null']);
    });

    test('JS 结构化对象条目：字段 null / 缺失不触发替换，有值正常', () {
      final r = _rule();
      final list = r.getElements(
          '@js:[{name:"一", note:null}, {name:"二"}]');
      expect(list.length, 2);
      final first = list[0] as Map;
      final second = list[1] as Map;
      expect(r.getString('name', mContent: first), '一');
      expect(r.getString(r'note##^$##默认', mContent: first), '');
      expect(r.getString('note', mContent: first), '');
      expect(r.getString(r'note##^$##默认', mContent: second), '');
      expect(r.getStringList(r'note##^$##默认', mContent: second), []);
      expect(r.getString('name##一##壹', mContent: first), '壹');
    });

    test('既有超集保留：Map 内容字段仍可走 JSON 路径取值', () {
      final r = _rule();
      final content = <String, dynamic>{
        'data': {'bid': 42},
      };
      expect(r.getString('data.bid', mContent: content), '42');
    });
  });

  group('§138.3 详情 kind 空命中不覆盖种子', () {
    test('规则未命中（getStringList 返回 [""]）时不覆盖种子 kind', () {
      final book = XiaoshuoBook(
          bookUrl: 'https://x.test/book/1', name: '书', kind: '玄幻');
      BookInfo.analyzeBookInfo(
        bookSource: _source('span.missing@text'),
        book: book,
        baseUrl: 'https://x.test/book/1',
        redirectUrl: 'https://x.test/book/1',
        body: '<span class="other">x</span>',
      );
      expect(book.kind, '玄幻');
    });

    test('命中空串节点（[""]）时不覆盖种子 kind', () {
      final book = XiaoshuoBook(
          bookUrl: 'https://x.test/book/1', name: '书', kind: '都市');
      BookInfo.analyzeBookInfo(
        bookSource: _source('span.kind@text'),
        book: book,
        baseUrl: 'https://x.test/book/1',
        redirectUrl: 'https://x.test/book/1',
        body: '<span class="kind"></span>',
      );
      expect(book.kind, '都市');
    });

    test('无种子时空命中保持 null / 空', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/book/1', name: '书');
      BookInfo.analyzeBookInfo(
        bookSource: _source('span.missing@text'),
        book: book,
        baseUrl: 'https://x.test/book/1',
        redirectUrl: 'https://x.test/book/1',
        body: '<div>x</div>',
      );
      expect(book.kind ?? '', '');
    });

    test('正常命中：多个 kind 以逗号连接并覆盖种子', () {
      final book = XiaoshuoBook(
          bookUrl: 'https://x.test/book/1', name: '书', kind: '种子');
      BookInfo.analyzeBookInfo(
        bookSource: _source('span.kind@text'),
        book: book,
        baseUrl: 'https://x.test/book/1',
        redirectUrl: 'https://x.test/book/1',
        body: '<span class="kind">玄幻</span><span class="kind">都市</span>',
      );
      expect(book.kind, '玄幻,都市');
    });

    test('超过 1000 字符截断', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/book/1', name: '书');
      BookInfo.analyzeBookInfo(
        bookSource: _source('@js:"字".repeat(1200)'),
        book: book,
        baseUrl: 'https://x.test/book/1',
        redirectUrl: 'https://x.test/book/1',
        body: '<div>x</div>',
      );
      expect(book.kind!.length, 1000);
      expect(book.kind, '字' * 1000);
    });
  });
}
