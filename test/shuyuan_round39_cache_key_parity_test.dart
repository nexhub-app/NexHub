/// §162 R48-01：阶段页面缓存键纳入 `requestType` / `bodyJs` / 请求形态内部
/// 标记；同 URL 同阶段切换后处理或 hex 不得复用旧响应。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  setUp(ShuyuanSourceContext.resetForTest);

  test('同 URL 带/不带 bodyJs 分别请求，不复用阶段缓存', () async {
    var hits = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      hits++;
      req.response.write('OK');
      await req.response.close();
    });
    try {
      final origin = 'http://${server.address.address}:${server.port}';
      final src = XiaoshuoBookSource(
        bookSourceUrl: '$origin/',
        bookSourceName: '缓存键测试',
      );
      final ctx = ShuyuanSourceContext('r48-cache-key')..bindSource(src);
      await ShuyuanSourceContext.run(ctx, () async {
        final withPost = AnalyzeUrl(
          url: '$origin/p,{"bodyJs":"result = \'J\' + result;"}',
          baseUrl: origin,
          source: src,
        );
        expect(await withPost.getStrResponse(), 'JOK');
        final plain = AnalyzeUrl(
          url: '$origin/p',
          baseUrl: origin,
          source: src,
        );
        expect(await plain.getStrResponse(), 'OK');
      });
      expect(hits, 2);
    } finally {
      await server.close(force: true);
    }
  });

  test('同 URL 普通与 type:hex 切换不复用阶段缓存', () async {
    var hits = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      hits++;
      req.response.add(<int>[0x41, 0x42]); // AB
      await req.response.close();
    });
    try {
      final origin = 'http://${server.address.address}:${server.port}';
      final src = XiaoshuoBookSource(
        bookSourceUrl: '$origin/',
        bookSourceName: '缓存键测试2',
      );
      final ctx = ShuyuanSourceContext('r48-cache-hex')..bindSource(src);
      await ShuyuanSourceContext.run(ctx, () async {
        final hex = AnalyzeUrl(
          url: '$origin/p,{"type":"hex"}',
          baseUrl: origin,
          source: src,
        );
        expect(await hex.getStrResponse(), '4142');
        final plain = AnalyzeUrl(
          url: '$origin/p',
          baseUrl: origin,
          source: src,
        );
        expect(await plain.getStrResponse(), 'AB');
      });
      expect(hits, 2);
    } finally {
      await server.close(force: true);
    }
  });
}
