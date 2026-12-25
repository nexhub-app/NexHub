/// JSONPath 显式 null 与路径缺失的区分（审计 N29-05）。
///
/// legado（jayway + AnalyzeByJSonPath）：
/// - 显式 null 单值按 `toString()` 文本化为 "null"；
/// - 缺失路径给空结果；
/// - 数组里的显式 null 保留为 null（文本化后是 "null"）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_json.dart';

void main() {
  const doc = '{"a":null,"b":"v","list":[null,"x"],'
      '"items":[{"cover":null},{"cover":"c"},{"n":1}]}';
  final json = AnalyzeByJson(doc);

  group('单值', () {
    test('显式 null 文本化为 null', () {
      expect(json.getString(r'$.a'), 'null');
    });
    test('缺失路径给空串', () {
      expect(json.getString(r'$.nope'), '');
    });
    test('普通值原样', () {
      expect(json.getString(r'$.b'), 'v');
    });
  });

  group('列表', () {
    test('显式 null 单值列表化', () {
      expect(json.getStringList(r'$.a'), ['null']);
    });
    test('缺失路径给空列表', () {
      expect(json.getStringList(r'$.nope'), isEmpty);
    });
    test('数组内显式 null 保留并文本化', () {
      expect(json.getStringList(r'$.list'), ['null', 'x']);
      expect(json.getString(r'$.list'), 'null\nx');
    });
    test('getList 保留 null 项', () {
      expect(json.getList(r'$.list').length, 2);
      expect(json.getList(r'$.list').first, isNull);
      expect(json.getList(r'$.nope'), isEmpty);
    });
  });

  group('getObject 与内层占位符', () {
    test('getObject 缺失与显式 null 都返回 null', () {
      expect(json.getObject(r'$.a'), isNull);
      expect(json.getObject(r'$.nope'), isNull);
    });
    test('内层占位符：缺失保留字面量，显式 null 文本化', () {
      expect(json.getString(r'https://x/{$.nope}'), '');
      expect(json.getString(r'https://x/{$.a}'), 'https://x/null');
      expect(json.getString(r'https://x/{$.b}'), 'https://x/v');
    });
  });

  group('过滤器', () {
    test('显式 null 与缺失键都不算命中', () {
      expect(json.getList(r'$.items[?(@.cover)]').length, 1);
      expect(json.getList(r'$.items[?(@.n)]').length, 1);
    });

    test('缺失路径不与 null 比较相等，只有显式 null 命中（§163 R49-01）', () {
      final missing = AnalyzeByJson('{"a":[{"x":1},{}]}');
      expect(missing.getList(r'$.a[?(@.missing==null)]'), isEmpty);
      expect(missing.getList(r'$.a[?(@.missing!=null)]'), isEmpty);
      final explicit = AnalyzeByJson('{"a":[{"x":null},{"x":1}]}');
      expect(explicit.getList(r'$.a[?(@.x==null)]').length, 1);
      expect(explicit.getList(r'$.a[?(@.x!=null)]').length, 1);
    });

    test('两侧路径都缺失时 @.x == @.y 不成立', () {
      final j = AnalyzeByJson('{"a":[{}]}');
      expect(j.getList(r'$.a[?(@.x==@.y)]'), isEmpty);
      final bothNull = AnalyzeByJson('{"a":[{"x":null,"y":null}]}');
      expect(bothNull.getList(r'$.a[?(@.x==@.y)]').length, 1);
    });
  });
}
