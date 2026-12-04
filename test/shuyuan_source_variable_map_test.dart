/// 源变量归一（审计 PE201 拍板：整段字符串 `__variable` 为权威，键值表是
/// 兼容层），以及键值读取的回落顺序。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/source_variable_map.dart';

void main() {
  group('normalizeSourceVariables', () {
    test('整段是 JSON 对象：镜像由它重建，旧镜像多出的键丢弃', () {
      final out = normalizeSourceVariables(<String, String>{
        kSourceVariableWholeKey: jsonEncode(<String, Object>{'a': 1, 'b': 'x'}),
        'a': '1',
        'stale': 'old',
      });
      expect(out[kSourceVariableWholeKey],
          jsonEncode(<String, Object>{'a': 1, 'b': 'x'}));
      expect(out['a'], '1');
      expect(out['b'], 'x');
      expect(out.containsKey('stale'), isFalse);
    });

    test('整段为空 / 非 JSON：原样保留（纯文本变量不清镜像）', () {
      final plain = <String, String>{'k': 'v', kSourceVariableWholeKey: 'cookie=1'};
      expect(normalizeSourceVariables(plain), plain);
      final noWhole = <String, String>{'k': 'v'};
      expect(normalizeSourceVariables(noWhole), noWhole);
    });

    test('内部命名空间（__v: 缓存）不参与镜像重建', () {
      final out = normalizeSourceVariables(<String, String>{
        kSourceVariableWholeKey: '{"a":1}',
        '__v:token': 'keep',
      });
      expect(out['__v:token'], 'keep');
      expect(out['a'], '1');
    });

    test('空表返回空表', () {
      expect(normalizeSourceVariables(<String, String>{}), isEmpty);
    });
  });

  group('readSourceVariable', () {
    test('镜像优先', () {
      expect(
        readSourceVariable(<String, String>{'a': 'mirror'}, 'a'),
        'mirror',
      );
    });

    test('镜像未命中时解析权威整段', () {
      expect(
        readSourceVariable(
            <String, String>{kSourceVariableWholeKey: '{"a":7}'}, 'a'),
        '7',
      );
    });

    test('纯文本整段没有可读键', () {
      expect(
        readSourceVariable(
            <String, String>{kSourceVariableWholeKey: 'cookie=1'}, 'a'),
        '',
      );
    });
  });
}
