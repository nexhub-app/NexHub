/// 第六十五轮导入链顺序修复回归（§193）：
/// R72-01 字符串形态 ruleBookInfo 不被 tocUrl 注入整块覆盖；
/// R72-02 活入口 SourceRepository 展开 sourceUrls 订阅包装；
/// R72-03 多源 XML 全量入库且保持文档顺序；
/// R72-04 NDJSON 多行对象走兜底逐行解析（sync + async）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/services/source_repository.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';

Map<String, dynamic> _bookSource(String name, String url) => <String, dynamic>{
      'bookSourceName': name,
      'bookSourceUrl': url,
    };

Map<String, dynamic> _x(Map<String, dynamic>? sel) =>
    (sel!['xiaoshuo'] as Map).cast<String, dynamic>();

void main() {
  group('R72-01 ruleBookInfo 为 JSON 字符串', () {
    test('字符串无 tocUrl + 顶层 tocUrl：解码后合并，详情规则保留', () {
      final src = ShuyuanSource.fromJson(<String, dynamic>{
        'bookSourceName': 'S1',
        'bookSourceUrl': 'https://s1.test',
        'tocUrl': '/toc-top',
        'ruleBookInfo':
            '{"name":"h1","author":".au","coverUrl":".cv","intro":".in"}',
      });
      final cfg = ShuyuanAdapter.toPluginConfig(src);
      final x = _x(cfg.selectors);
      final info = x['ruleBookInfo'] as Map<String, dynamic>;
      expect(info['name'], 'h1');
      expect(info['author'], '.au');
      expect(info['coverUrl'], '.cv');
      expect(info['intro'], '.in');
      expect(info['tocUrl'], '/toc-top');
    });

    test('字符串自带 tocUrl：原样保留，不被注入覆盖', () {
      const rawInfo =
          '{"name":"h1","author":".au","tocUrl":"/toc-rule"}';
      final src = ShuyuanSource.fromJson(<String, dynamic>{
        'bookSourceName': 'S2',
        'bookSourceUrl': 'https://s2.test',
        'tocUrl': '/toc-top',
        'ruleBookInfo': rawInfo,
      });
      final cfg = ShuyuanAdapter.toPluginConfig(src);
      final x = _x(cfg.selectors);
      expect(x['ruleBookInfo'], rawInfo);
    });

    test('Map 形态行为不变：缺 tocUrl 时合并，已有则不动', () {
      final merged = ShuyuanAdapter.toPluginConfig(ShuyuanSource.fromJson(
        <String, dynamic>{
          'bookSourceName': 'S3',
          'bookSourceUrl': 'https://s3.test',
          'tocUrl': '/toc-top',
          'ruleBookInfo': <String, dynamic>{'name': 'h1', 'intro': '.in'},
        },
      ));
      final m1 =
          _x(merged.selectors)['ruleBookInfo']
              as Map<String, dynamic>;
      expect(m1['name'], 'h1');
      expect(m1['intro'], '.in');
      expect(m1['tocUrl'], '/toc-top');

      final kept = ShuyuanAdapter.toPluginConfig(ShuyuanSource.fromJson(
        <String, dynamic>{
          'bookSourceName': 'S4',
          'bookSourceUrl': 'https://s4.test',
          'tocUrl': '/toc-top',
          'ruleBookInfo': <String, dynamic>{
            'name': 'h2',
            'tocUrl': '/toc-rule',
          },
        },
      ));
      final m2 =
          _x(kept.selectors)['ruleBookInfo']
              as Map<String, dynamic>;
      expect(m2['tocUrl'], '/toc-rule');
      expect(m2['name'], 'h2');
    });

    test('非法 JSON 字符串保留原值，不借注入清空', () {
      final src = ShuyuanSource.fromJson(<String, dynamic>{
        'bookSourceName': 'S5',
        'bookSourceUrl': 'https://s5.test',
        'tocUrl': '/toc-top',
        'ruleBookInfo': '{broken',
      });
      final cfg = ShuyuanAdapter.toPluginConfig(src);
      final x = _x(cfg.selectors);
      expect(x['ruleBookInfo'], '{broken');
    });

    test('经 parseMixedSourcesDetailed 导入后落库字段完整', () {
      final r = SourceRepository.parseMixedSourcesDetailed(jsonEncode(
        <String, dynamic>{
          'bookSourceName': 'S6',
          'bookSourceUrl': 'https://s6.test',
          'tocUrl': '/toc-top',
          'ruleBookInfo':
              '{"name":"h1","author":".au","coverUrl":".cv"}',
        },
      ));
      expect(r.issues, isEmpty);
      expect(r.configs, hasLength(1));
      final info = _x(r.configs.first.selectors)['ruleBookInfo']
          as Map<String, dynamic>;
      expect(info['name'], 'h1');
      expect(info['author'], '.au');
      expect(info['coverUrl'], '.cv');
      expect(info['tocUrl'], '/toc-top');
    });
  });

  group('R72-02 活入口 sourceUrls 订阅包装', () {
    late HttpServer server;
    late String base;
    final seenUa = <String, String>{};

    setUp(() async {
      seenUa.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final path = req.uri.path;
        seenUa[path] = req.headers.value('user-agent') ?? '';
        req.response.headers.contentType = ContentType.json;
        if (path == '/list.json') {
          req.response.write(jsonEncode(<String, dynamic>{
            'sourceUrls': <String>[
              '$base/s1.json',
              '$base/s2.json#requestWithoutUA',
            ],
          }));
        } else if (path == '/s1.json') {
          req.response.write(jsonEncode(<dynamic>[
            _bookSource('A', 'https://a.example.com'),
          ]));
        } else if (path == '/s2.json') {
          req.response.write(jsonEncode(
            _bookSource('B', 'https://b.example.com'),
          ));
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });
      base = 'http://${server.address.address}:${server.port}';
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('parseMixedSourcesDetailedAsync 展开并映射为 PluginConfig', () async {
      final r = await SourceRepository.parseMixedSourcesDetailedAsync(
        '{"sourceUrls":["$base/list.json"]}',
      );
      expect(r.issues, isEmpty);
      expect(r.configs.map((c) => c.name).toList(), <String>['A', 'B']);
      expect(r.configs.map((c) => c.site.baseUrl).toList(),
          <String>['https://a.example.com', 'https://b.example.com']);
      // #requestWithoutUA：UA 置 "null"，另一条保持常规 UA
      expect(seenUa['/s2.json'], 'null');
      expect(seenUa['/s1.json'], isNot('null'));
    });

    test('parseMixedSourcesAsync 同样展开包装', () async {
      final list = await SourceRepository.parseMixedSourcesAsync(
        '{"sourceUrls":["$base/list.json"]}',
      );
      expect(list.map((c) => c.name).toList(), <String>['A', 'B']);
    });

    test('订阅地址全部失败时给出可见问题而不是静默空结果', () async {
      final r = await SourceRepository.parseMixedSourcesDetailedAsync(
        '{"sourceUrls":["$base/missing.json"]}',
      );
      expect(r.configs, isEmpty);
      expect(r.hasIssues, isTrue);
    });

    test('普通 JSON 包装不受影响（仍走原解析）', () async {
      final r = await SourceRepository.parseMixedSourcesDetailedAsync(
        jsonEncode(<String, dynamic>{
          'bookSources': <dynamic>[
            _bookSource('C', 'https://c.example.com'),
          ],
        }),
      );
      expect(r.issues, isEmpty);
      expect(r.configs.single.name, 'C');
    });
  });

  group('R72-03 多源 XML', () {
    test('多源 XML 全量入库，不再静默只留第一条', () {
      const xml = '<sources>'
          '<source><bookSourceName>G1</bookSourceName>'
          '<bookSourceUrl>https://g1.test</bookSourceUrl></source>'
          '<source><bookSourceName>G2</bookSourceName>'
          '<bookSourceUrl>https://g2.test</bookSourceUrl></source>'
          '</sources>';
      final r = SourceRepository.parseMixedSourcesDetailed(xml);
      expect(r.issues, isEmpty);
      expect(r.configs.map((c) => c.name).toList(), <String>['G1', 'G2']);
    });

    test('source / bookSource 混合标签保持文档顺序', () {
      const xml = '<sources>'
          '<bookSource><bookSourceName>B1</bookSourceName>'
          '<bookSourceUrl>https://b1.test</bookSourceUrl></bookSource>'
          '<source><bookSourceName>S1</bookSourceName>'
          '<bookSourceUrl>https://s1.test</bookSourceUrl></source>'
          '<bookSource><bookSourceName>B2</bookSourceName>'
          '<bookSourceUrl>https://b2.test</bookSourceUrl></bookSource>'
          '</sources>';
      final r = SourceRepository.parseMixedSourcesDetailed(xml);
      expect(r.issues, isEmpty);
      expect(
        r.configs.map((c) => c.name).toList(),
        <String>['B1', 'S1', 'B2'],
      );
    });

    test('单源 XML 仍正常导入', () {
      const xml = '<sources><source><bookSourceName>S1</bookSourceName>'
          '<bookSourceUrl>https://s1.test</bookSourceUrl></source></sources>';
      final r = SourceRepository.parseMixedSourcesDetailed(xml);
      expect(r.issues, isEmpty);
      expect(r.configs.single.name, 'S1');
    });
  });

  group('R72-04 NDJSON 多行对象', () {
    const ndjson = '{"bookSourceName":"N1","bookSourceUrl":"https://n1.test"}\n'
        '{"bookSourceName":"N2","bookSourceUrl":"https://n2.test"}\n';

    test('service.parseSources 逐行兜底', () {
      final svc = ShuyuanSourceService();
      try {
        final list = svc.parseSources(ndjson);
        expect(list.map((s) => s.bookSourceName).toList(), <String>['N1', 'N2']);
      } finally {
        svc.close();
      }
    });

    test('SourceRepository 同步入口逐行兜底', () {
      final r = SourceRepository.parseMixedSourcesDetailed(ndjson);
      expect(r.issues, isEmpty);
      expect(r.configs.map((c) => c.name).toList(), <String>['N1', 'N2']);
    });

    test('SourceRepository 异步入口逐行兜底', () async {
      final r = await SourceRepository.parseMixedSourcesDetailedAsync(ndjson);
      expect(r.issues, isEmpty);
      expect(r.configs.map((c) => c.name).toList(), <String>['N1', 'N2']);
    });

    test('含坏行的 NDJSON 整批可见失败', () {
      final r = SourceRepository.parseMixedSourcesDetailed(
        '{"bookSourceName":"N1","bookSourceUrl":"https://n1.test"}\n'
        '{"bookSourceName":"坏行","bookSourceUrl":}\n',
      );
      expect(r.configs, isEmpty);
      expect(r.hasIssues, isTrue);
    });

    test('整形单对象（多行合法 JSON）仍整串解析不误入逐行', () {
      const pretty = '{\n  "bookSourceName": "P1",\n'
          '  "bookSourceUrl": "https://p1.test"\n}';
      final r = SourceRepository.parseMixedSourcesDetailed(pretty);
      expect(r.issues, isEmpty);
      expect(r.configs.single.name, 'P1');
    });

    test('坏 JSON 对象仍给出可见问题', () {
      final r = SourceRepository.parseMixedSourcesDetailed('{"bookSourceName": ');
      expect(r.configs, isEmpty);
      expect(r.hasIssues, isTrue);
    });
  });
}

