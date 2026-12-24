/// 第六十六轮修复回归（§194）：
/// R73-01 JSONPath 内嵌 `{$.x}` 空结果后的扫描起点（`}` 之后再跳过 3 个字符）；
/// R73-02 `bodyJs` 里 `java.initUrl()` 在响应期重跑模板并重放 bodyJs；
/// R73-03 源库页年龄探测与导入改走异步解析入口（展开 sourceUrls 包装）。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_json.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('R73-01 空结果后从 } 之后再跳过 3 个字符', () {
    final j = AnalyzeByJson('{"name":"n"}');

    test('紧随其后的占位符被整段跳过：不产生夹带字面量的非空串', () {
      // 基准唯一占位符求值为空 → 回退整条 JSONPath 读取失败 → ""。
      expect(j.getString(r'A{$.missing}B{$.name}C'), '');
      expect(j.getStringList(r'A{$.missing}B{$.name}C'), isEmpty);
      expect(j.getString(r'{$.a}/{$.b}'), '');
    });

    test('已有成功替换后再遇空占位符：被越过的占位符按字面量带出', () {
      final j2 = AnalyzeByJson('{"ok":"值","name":"n"}');
      expect(
        j2.getString(r'{$.ok} {$.missing}/{$.name}'),
        r'值 {$.missing}/{$.name}',
      );
    });

    test('间隔恰为 3 个字符的占位符仍会被扫描到', () {
      expect(j.getString(r'{$.missing}xxx{$.name}'), r'{$.missing}xxxn');
    });

    test('既有「混合命中与缺失」用例不变', () {
      final j3 = AnalyzeByJson('{"meta":{"a":1}}');
      expect(
        j3.getString(r'x={$.meta.a} y={$.meta.zz}'),
        r'x=1 y={$.meta.zz}',
      );
    });
  });

  group('R73-02 bodyJs 里的 java.initUrl()', () {
    test('响应期重跑模板并重放 bodyJs：java.url 返回重算后的地址', () async {
      final hits = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) {
        hits.add(req.uri.toString());
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.text
          ..write('OK');
        req.response.close();
      });
      final origin = 'http://${server.address.address}:${server.port}';
      try {
        // 模板 {{}} 每次求值自增 nonce：构造期 n=1，响应期 initUrl 重解析 n=2。
        final au = AnalyzeUrl(
            url: '$origin/api?n='
                '{{(globalThis.__nonce = (globalThis.__nonce || 0) + 1)}},'
              '{"bodyJs":"java.initUrl(); java.url"}',
          baseUrl: origin,
        );
        expect(au.url, '$origin/api?n=1');
        final body = await au.getStrResponse();
        // 重放后的 bodyJs 在 initUrl() 之后读 java.url，拿到重算地址。
        expect(body, '$origin/api?n=2');
        expect(au.url, '$origin/api?n=2');
        // initUrl 只重算对象状态，不额外发请求（基准同）。
        expect(hits, ['/api?n=1']);
      } finally {
        await server.close(force: true);
      }
    });
  });

  group('R73-03 源库页异步解析入口', () {
    test('不再使用同步 parseMixedSources，三处均走 parseMixedSourcesAsync', () {
      final src = File(
        'lib/features/sources/presentation/library_sources_screen.dart',
      ).readAsStringSync();
      expect(src.contains('SourceRepository.parseMixedSources('), isFalse);
      expect(
        RegExp(r'await SourceRepository\.parseMixedSourcesAsync\(')
            .allMatches(src)
            .length,
        3,
      );
    });
  });
}
