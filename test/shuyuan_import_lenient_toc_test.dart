/// 导入链路宽松反序列化 + `tocUrl` 正典字段回归。
///
/// 背景（对等余量 §27.7.1 / §27.7.3）：
/// - 旧实现按严格 cast 解析，社区源把名称写成数字、布尔写成字符串时抛
///   TypeError，整批导入被外层 catch 吞成空列表；
/// - 顶层 `tocUrl` 是本项目历史合成字段，却抢在 `ruleBookInfo.tocUrl`
///   之前，编辑页改了规则字段仍沿用旧地址。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';

Map<String, dynamic> _source(Map<String, dynamic> extra) => {
      'bookSourceName': '测试源',
      'bookSourceUrl': 'http://src.example',
      'bookSourceType': 0,
      'ruleSearch': {'bookList': '.item', 'name': 'a@text'},
      ...extra,
    };

void main() {
  group('导入：单条类型漂移不再拖垮整批', () {
    test('数字名称 / 字符串布尔 / 数字类型 / 对象 header 均按宽松口径入库', () {
      final text = jsonEncode([
        {
          'bookSourceName': 123,
          'bookSourceUrl': 'http://a.example',
          'bookSourceType': '1',
          'enabled': 'false',
          'header': {'Referer': 'http://ref.example/'},
          'ruleSearch': {'bookList': '.item'},
        },
        {
          'bookSourceName': '正常源',
          'bookSourceUrl': 'http://b.example',
        },
      ]);
      final list = ShuyuanSourceService().parseSources(text);
      expect(list.length, 2);
      expect(list[0].bookSourceName, '123');
      expect(list[0].bookSourceType, 1);
      expect(list[0].enabled, isFalse);
      expect(list[0].header, contains('Referer'));
      expect(list[1].bookSourceName, '正常源');
    });

    test('非对象条目被跳过，其余条目保留', () {
      final text = jsonEncode([
        null,
        42,
        'not-a-source',
        {'bookSourceName': 'ok', 'bookSourceUrl': 'http://c.example'},
      ]);
      final list = ShuyuanSourceService().parseSources(text);
      expect(list.length, 1);
      expect(list.single.bookSourceName, 'ok');
    });

    test('包装键下的数组同样逐条容错', () {
      final text = jsonEncode({
        'bookSources': [
          {'bookSourceName': true, 'bookSourceUrl': 'http://d.example'},
          {'bookSourceName': 'e', 'bookSourceUrl': 'http://e.example'},
        ],
      });
      final list = ShuyuanSourceService().parseSources(text);
      expect(list.length, 2);
      expect(list[0].bookSourceName, 'true');
    });
  });

  group('tocUrl：规则字段是正典，顶层只作缺省', () {
    test('ruleBookInfo.tocUrl 优先于历史顶层值', () {
      final s = ShuyuanSource.fromJson(_source({
        'tocUrl': 'http://old.example/toc',
        'ruleBookInfo': {'tocUrl': 'http://new.example/toc'},
      }));
      expect(s.tocUrl, 'http://new.example/toc');
    });

    test('只有顶层值时仍能读到（历史缺省回落）', () {
      final s = ShuyuanSource.fromJson(_source({
        'tocUrl': 'http://old.example/toc',
      }));
      expect(s.tocUrl, 'http://old.example/toc');
    });

    test('适配器把历史顶层值注入 ruleBookInfo，顶层键原样保留', () {
      final cfg = ShuyuanAdapter.toPluginConfig(ShuyuanSource.fromJson(_source({
        'tocUrl': 'http://old.example/toc',
        'ruleBookInfo': {'name': 'h1@text'},
      })));
      final stored = cfg.selectors?['xiaoshuo'] as Map<String, dynamic>? ?? {};
      final bookInfo = stored['ruleBookInfo'] as Map<String, dynamic>? ?? {};
      expect(bookInfo['tocUrl'], 'http://old.example/toc');
      expect(bookInfo['name'], 'h1@text');
      expect(stored['tocUrl'], 'http://old.example/toc');
    });

    test('规则字段已存在时不改写', () {
      final cfg = ShuyuanAdapter.toPluginConfig(ShuyuanSource.fromJson(_source({
        'tocUrl': 'http://old.example/toc',
        'ruleBookInfo': {'tocUrl': 'http://new.example/toc'},
      })));
      final stored = cfg.selectors?['xiaoshuo'] as Map<String, dynamic>? ?? {};
      final bookInfo = stored['ruleBookInfo'] as Map<String, dynamic>? ?? {};
      expect(bookInfo['tocUrl'], 'http://new.example/toc');
    });
  });
}
