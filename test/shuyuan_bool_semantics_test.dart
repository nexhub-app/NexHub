/// 布尔缺省 / 显式非法值语义回归（对等余量 PE13）。
///
/// 基准 Gson 默认布尔适配器：缺失/null 走 Kotlin 构造默认值；字符串只有
/// `"true"`（忽略大小写）为真，其余显式值一律 false；数字非 0 为真。
/// 旧实现把非法字符串也回退到 fallback，导致「显式关掉」的源又被当成开启。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/model/json_lenient.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';

Map<String, dynamic> _raw(Map<String, dynamic> extra) => <String, dynamic>{
      'bookSourceName': '源',
      'bookSourceUrl': 'http://src.example',
      'bookSourceType': 0,
      'ruleSearch': <String, dynamic>{'bookList': '.item'},
      ...extra,
    };

void main() {
  group('lenientBool：只有缺失/null 用 fallback', () {
    test('null 与缺失', () {
      expect(lenientBool(null, fallback: true), isTrue);
      expect(lenientBool(null), isFalse);
    });

    test('字符串只认 true（忽略大小写）', () {
      expect(lenientBool('true'), isTrue);
      expect(lenientBool('TRUE'), isTrue);
      expect(lenientBool(' true '), isTrue);
      expect(lenientBool('false'), isFalse);
      expect(lenientBool('abc', fallback: true), isFalse);
      expect(lenientBool('', fallback: true), isFalse);
    });

    test('数字与布尔原值', () {
      expect(lenientBool(1), isTrue);
      expect(lenientBool(0), isFalse);
      expect(lenientBool(true, fallback: false), isTrue);
    });
  });

  group('书源布尔字段：导入与运行期同口径', () {
    test('enabledCookieJar 显式 "false" 两个模型都关闭', () {
      final dto = ShuyuanSource.fromJson(_raw({'enabledCookieJar': 'false'}));
      expect(dto.enabledCookieJar, isFalse);
      final runtime =
          XiaoshuoBookSource.fromJson(_raw({'enabledCookieJar': 'false'}));
      expect(runtime.enabledCookieJar, isFalse);
    });

    test('enabledCookieJar 非法字符串按 false，不回退为启用', () {
      final dto = ShuyuanSource.fromJson(_raw({'enabledCookieJar': 'abc'}));
      expect(dto.enabledCookieJar, isFalse);
      final runtime =
          XiaoshuoBookSource.fromJson(_raw({'enabledCookieJar': 'abc'}));
      expect(runtime.enabledCookieJar, isFalse);
    });

    test('缺失/null 走默认启用', () {
      expect(ShuyuanSource.fromJson(_raw({})).enabledCookieJar, isNull);
      expect(ShuyuanSource.fromJson(_raw({'enabledCookieJar': null}))
          .enabledCookieJar, isNull);
      expect(XiaoshuoBookSource.fromJson(_raw({})).enabledCookieJar, isTrue);
      expect(
          XiaoshuoBookSource.fromJson(_raw({'enabledCookieJar': null}))
              .enabledCookieJar,
          isTrue);
    });

    test('enabled 显式非法值不吞成 true', () {
      expect(XiaoshuoBookSource.fromJson(_raw({'enabled': 'nope'})).enabled,
          isFalse);
      expect(XiaoshuoBookSource.fromJson(_raw({'enabled': 'true'})).enabled,
          isTrue);
      expect(XiaoshuoBookSource.fromJson(_raw({'enabled': '0'})).enabled,
          isFalse);
    });

    test('适配器往返：显式 false 不丢', () {
      final config = ShuyuanAdapter.toPluginConfig(
        ShuyuanSource.fromJson(_raw({'enabledCookieJar': 'false'})),
      );
      // raw 整图保留原值（'false' 字符串），运行期按宽松布尔解析。
      final stored =
          config.selectors?['xiaoshuo'] as Map<String, dynamic>? ?? {};
      expect(stored['enabledCookieJar'], 'false');
      final back = ShuyuanAdapter.fromPluginConfig(config);
      expect(back?.enabledCookieJar, isFalse);
      expect(XiaoshuoBookSource.fromJson(stored).enabledCookieJar, isFalse);
    });
  });

  group('Book 默认值与往返', () {
    test('缺省值：类型 0、时间 0、canUpdate 默认允许更新', () {
      final book = XiaoshuoBook.fromJson(<String, dynamic>{'bookUrl': 'u'});
      expect(book.type, 0);
      expect(book.latestChapterTime, 0);
      expect(book.canUpdate, isTrue);
    });

    test('显式值与默认值都能往返', () {
      final book = XiaoshuoBook.fromJson(<String, dynamic>{
        'bookUrl': 'u',
        'type': 8,
        'latestChapterTime': 1700000000000,
        'canUpdate': false,
      });
      final back = XiaoshuoBook.fromJson(book.toJson());
      expect(back.type, 8);
      expect(back.latestChapterTime, 1700000000000);
      expect(back.canUpdate, isFalse);
    });

    test('缺省写回不再注入非零时间', () {
      final book = XiaoshuoBook(bookUrl: 'u', name: 'n');
      final json = book.toJson();
      expect(json.containsKey('latestChapterTime'), isFalse);
      expect(json['type'], 0);
    });
  });
}
