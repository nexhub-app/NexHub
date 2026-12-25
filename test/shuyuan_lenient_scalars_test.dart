/// Gson 宽松标量转换回归（2026-11-29）：
/// 书源 JSON 由社区手写，字段类型漂移（数字/布尔/对象）不应让整源失效。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/model/json_lenient.dart';
import 'package:nexhub/features/shuyuan/model/search_book.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book_chapter.dart';

void main() {
  group('lenient 基础语义', () {
    test('字符串：数字/布尔取原文，对象/数组转 JSON，null 仍 null', () {
      expect(lenientString('x'), 'x');
      expect(lenientString(12), '12');
      expect(lenientString(1.5), '1.5');
      expect(lenientString(true), 'true');
      expect(lenientString(<String, String>{'a': 'b'}), '{"a":"b"}');
      expect(lenientString(<int>[1, 2]), '[1,2]');
      expect(lenientString(null), isNull);
      expect(lenientStringOr(null), '');
    });

    test('整数：只认数字（字符串/布尔→null，double 截断）', () {
      expect(lenientInt(3), 3);
      expect(lenientInt(3.9), 3);
      expect(lenientInt('3'), isNull);
      expect(lenientInt(true), isNull);
      expect(lenientIntOr('3', 7), 7);
    });

    test('布尔：bool 与 "true"/"false" 字符串', () {
      expect(lenientBool(true), isTrue);
      expect(lenientBool('TRUE'), isTrue);
      expect(lenientBool('false'), isFalse);
      expect(lenientBool('yes', fallback: true), isTrue);
    });
  });

  group('模型容错', () {
    test('XiaoshuoBook：type 为字符串时不崩，其它字段按宽松口径', () {
      final book = XiaoshuoBook.fromJson(<String, dynamic>{
        'bookUrl': 'https://e.test/b',
        'name': 123,
        'type': '8',
        'originOrder': '3',
        'canUpdate': 'false',
      });
      expect(book.name, '123');
      expect(book.type, 0);
      expect(book.originOrder, 0);
      expect(book.canUpdate, isFalse);
    });

    test('XiaoshuoBookChapter：index 为非数字时回落 0', () {
      final c = XiaoshuoBookChapter.fromJson(<String, dynamic>{
        'bookUrl': 'b',
        'url': 'u',
        'title': 9,
        'index': 'x',
        'isVip': 'true',
      });
      expect(c.title, '9');
      expect(c.index, 0);
      expect(c.isVip, isTrue);
    });

    test('SearchBook：author 为对象时转 JSON 文本', () {
      final sb = SearchBook.fromJson(<String, dynamic>{
        'bookUrl': 'u',
        'name': 'n',
        'author': <String, String>{'name': 'a'},
      });
      expect(sb.author, jsonEncode(<String, String>{'name': 'a'}));
    });

    test('XiaoshuoBookSource：lastUpdateTime 为字符串时取默认值', () {
      final src = XiaoshuoBookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': 'https://s.test',
        'bookSourceName': 's',
        'lastUpdateTime': '2026-11-29',
        'bookSourceType': '0',
        'enabled': 'false',
      });
      expect(src.lastUpdateTime, 0);
      expect(src.bookSourceType, 0);
      expect(src.enabled, isFalse);
    });
  });
}
