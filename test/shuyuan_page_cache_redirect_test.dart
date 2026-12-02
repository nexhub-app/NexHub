/// 阶段缓存命中恢复 30x 事实（对等余量 §27.5.1）。
///
/// legado 的重放等价于重跑：`res.isRedirect` 来自 `priorResponse`，
/// 命中缓存也必须带上。旧实现每轮先清零 `_httpRedirected`、缓存只恢复
/// URL/状态/头/字节，重放轮把曾跟随过重定向的响应当成直连响应。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<HttpServer> _startServer() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) {
    if (req.uri.path == '/r') {
      req.response
        ..statusCode = 302
        ..headers.set(HttpHeaders.locationHeader, '/page');
      req.response.close();
      return;
    }
    req.response
      ..statusCode = 200
      ..headers.contentType = ContentType.html
      ..write('<html><body>ok</body></html>');
    req.response.close();
  });
  return server;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  test('302 响应命中阶段缓存后仍报告 isRedirect', () async {
    final server = await _startServer();
    try {
      final origin = 'http://${server.address.address}:${server.port}';
      final ctx = ShuyuanSourceContext('cache_redirect');
      await ShuyuanSourceContext.run(ctx, () async {
        final first = AnalyzeUrl(url: '$origin/r', baseUrl: origin);
        await first.getStrResponse();
        expect(first.isRedirect, isTrue, reason: '首次真实请求跟随后应记录 30x');

        final second = AnalyzeUrl(url: '$origin/r', baseUrl: origin);
        final body = await second.getStrResponse();
        expect(body, contains('ok'));
        expect(second.isRedirect, isTrue, reason: '缓存命中需恢复同一事实位');
      });
    } finally {
      await server.close(force: true);
    }
  });

  test('直连 200 命中缓存不误报 isRedirect', () async {
    final server = await _startServer();
    try {
      final origin = 'http://${server.address.address}:${server.port}';
      final ctx = ShuyuanSourceContext('cache_plain');
      await ShuyuanSourceContext.run(ctx, () async {
        final first = AnalyzeUrl(url: '$origin/page', baseUrl: origin);
        await first.getStrResponse();
        expect(first.isRedirect, isFalse);

        final second = AnalyzeUrl(url: '$origin/page', baseUrl: origin);
        await second.getStrResponse();
        expect(second.isRedirect, isFalse);
      });
    } finally {
      await server.close(force: true);
    }
  });
}
