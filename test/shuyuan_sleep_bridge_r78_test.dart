/// 审计 §199 R78-01 / R78-02 回归：
/// - 同参数 WebView 两次调用按调用序号拆键，重放轮生成同组键；
/// - Thread.sleep 的等待随下一条「真正由宿主异步落地的桥 op」透传
///   （ajax / ajaxBytes / webview …），宿主在发请求/弹窗前等待；
/// - 缓存命中（不产生 op）时丢弃等待，不串到后面的无关调用；
/// - 宿主等待不因重放预算判超时（effectiveDeadline / waited 归还）。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  setUp(() {
    ShuyuanSourceContext.resetForTest();
  });

  test('R78-02 sleep 后接 java.webView：等待挂在 webview op 上', () {
    final ctx = ShuyuanSourceContext('sleep_webview');
    ShuyuanSourceContext.run(ctx, () {
      final e = JsEngine();
      e.eval("java.lang.Thread.sleep(120);"
          "java.webView('<html><body>x</body></html>', 'https://x.com/p', '')");
      expect(ctx.webviewPending.length, 1);
      final key = ctx.webviewPending.single;
      expect(ctx.webviewDelays[key], 120);
    });
  });

  test('R78-01 同参 webView 两次调用拆成两个键，重放轮键集合稳定', () {
    final ctx = ShuyuanSourceContext('webview_dup_keys');
    ShuyuanSourceContext.run(ctx, () {
      final e = JsEngine();
      const script = "java.webView('<html></html>', 'https://x.com/p', '');"
          "java.webView('<html></html>', 'https://x.com/p', '')";
      e.eval(script);
      expect(ctx.webviewPending.length, 2, reason: '两次调用不能共用一个键');
      final first = ctx.webviewPending.toList();
      expect(first[0], isNot(first[1]));
      // 重放轮跑同一段脚本必须生成同组键，才能命中上一轮缓存。
      ctx.webviewPending.clear();
      e.eval(script);
      expect(ctx.webviewPending.toList(), first);
    });
  });

  test('R78-02 ajaxBytes 的等待挂到请求 op 上', () {
    final ctx = ShuyuanSourceContext('sleep_bytes');
    ShuyuanSourceContext.run(ctx, () {
      final e = JsEngine();
      e.eval("java.lang.Thread.sleep(70);"
          "java.downloadFile('https://x.com/a.bin')");
      expect(ctx.ajaxBytesPending, contains('https://x.com/a.bin'));
      expect(ctx.ajaxDelays['https://x.com/a.bin'], 70);
    });
  });

  test('R78-02 缓存命中丢弃等待，不串到后面的无关调用', () {
    final ctx = ShuyuanSourceContext('sleep_cache_hit')
      ..ajaxCache['https://x.com/hit'] = 'HIT';
    ShuyuanSourceContext.run(ctx, () {
      final e = JsEngine();
      final out = e.eval("java.lang.Thread.sleep(100);"
          "var a = java.ajax('https://x.com/hit');"
          "java.ajax('https://x.com/next');"
          "String(a)");
      expect(out, 'HIT');
      expect(ctx.ajaxPending, ['https://x.com/next']);
      expect(ctx.ajaxDelays['https://x.com/next'], isNull);
    });
  });

  test('R78-02 settleAjax 在真正发请求前等待 sleep', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {
      req.response.write('OK');
      req.response.close();
    });
    final url = 'http://127.0.0.1:${server.port}/s';
    final source = XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'http://127.0.0.1:${server.port}',
      'bookSourceName': 'r78-sleep',
    });
    final ctx = ShuyuanSourceContext('r78_sleep_settle')..bindSource(source);
    try {
      await ShuyuanSourceContext.run(ctx, () async {
        final e = JsEngine();
        e.eval("java.lang.Thread.sleep(150); java.ajax('$url')");
        final t0 = DateTime.now();
        await ShuyuanSourceContext.settleAjax(ctx, source,
            deadline: DateTime.now().add(const Duration(seconds: 10)));
        final elapsed = DateTime.now().difference(t0);
        expect(elapsed.inMilliseconds, greaterThanOrEqualTo(130),
            reason: '发请求前应先等完脚本 sleep');
        expect(ctx.ajaxDelays.containsKey(url), isFalse);
        expect(e.eval("java.ajax('$url')"), 'OK');
      });
    } finally {
      await server.close(force: true);
    }
  });
}
