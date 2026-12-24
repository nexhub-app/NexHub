/// R77-01~04 回归：交互桥同轮重试拆键、段内脚本调用顺序、验证码逐键移除与
/// Cookie 落盘。全部走合成 host，不访问网络。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_browser_screen.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_interactive.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingHost implements ShuyuanInteractiveHost {
  _RecordingHost({this.code, this.outcome});

  String? code;
  ShuyuanBrowserOutcome? outcome;
  final List<String> calls = <String>[];

  @override
  Future<ShuyuanBrowserOutcome?> openBrowser({
    required String url,
    required String title,
    required bool refetchAfterSuccess,
    String html = '',
    String options = '',
    PluginConfig? source,
  }) async {
    calls.add('open:$url');
    return outcome;
  }

  @override
  Future<String?> getVerificationCode(
    String imageUrl, {
    String? title,
    Map<String, String> headers = const <String, String>{},
  }) async {
    calls.add('vc:$imageUrl');
    return code;
  }
}

({XiaoshuoBookSource bookSource, PluginConfig plugin}) _sources(String url) {
  final raw = ShuyuanSource.fromJson(<String, dynamic>{
    'bookSourceUrl': url,
    'bookSourceName': 'r77-test',
    'bookSourceType': 0,
    'ruleContent': <String, dynamic>{'content': '#c@html'},
  });
  return (
    bookSource: raw.toBookSource(),
    plugin: ShuyuanAdapter.toPluginConfig(raw),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});
  setUp(ShuyuanSourceContext.resetForTest);
  tearDown(() => shuyuanInteractiveHost = defaultShuyuanInteractiveHost);

  test('R77-01 验证码同一次求值内第二次调用拆新键，重放分别命中各自缓存', () {
    final ctx = ShuyuanSourceContext('src_r77_vc_dup');
    ShuyuanSourceContext.run(ctx, () {
      final engine = JsEngine();
      const script = 'var a = java.getVerificationCode("https://img.test/c.png");'
          'var b = java.getVerificationCode("https://img.test/c.png");'
          'a + "|" + b;';
      expect(engine.eval(script), '|');
      expect(ctx.verificationPending, hasLength(2));
      final k1 = ctx.verificationPending[0];
      final k2 = ctx.verificationPending[1];
      expect(k2, '$k1||DUP||2');
      expect(ctx.verificationArgs[k2], 'https://img.test/c.png');
      ctx.verificationCodeCache[k1] = 'BAD';
      ctx.verificationCodeCache[k2] = 'GOOD';
      expect(engine.eval(script), 'BAD|GOOD');
    });
  });

  test('R77-02 浏览器等待同一次求值内第二次调用拆新键并各自命中缓存', () {
    final ctx = ShuyuanSourceContext('src_r77_ba_dup');
    ShuyuanSourceContext.run(ctx, () {
      final engine = JsEngine();
      const script =
          'var x = java.startBrowserAwait("https://login.test/p", "登录", false);'
          'var y = java.startBrowserAwait("https://login.test/p", "登录", false);'
          'x.body() + "|" + y.body();';
      expect(engine.eval(script), '|');
      expect(ctx.browserAwaitPending, hasLength(2));
      final k1 = ctx.browserAwaitPending[0];
      final k2 = ctx.browserAwaitPending[1];
      expect(k2, '$k1||DUP||2');
      ctx.browserAwaitCache[k1] = jsonEncode(<String, dynamic>{
        'body': 'one',
        'code': 200,
        'url': 'https://login.test/1',
        'headers': <String, dynamic>{},
      });
      ctx.browserAwaitCache[k2] = jsonEncode(<String, dynamic>{
        'body': 'two',
        'code': 200,
        'url': 'https://login.test/2',
        'headers': <String, dynamic>{},
      });
      expect(engine.eval(script), 'one|two');
    });
  });

  test('R77-03 段内按脚本交错顺序结算验证码/浏览器等待', () async {
    final host = _RecordingHost(
      code: 'C1',
      outcome: const ShuyuanBrowserOutcome(
        html: '<div>ok</div>',
        finalUrl: 'https://login.test/home',
      ),
    );
    shuyuanInteractiveHost = host;
    final ctx = ShuyuanSourceContext('src_r77_order');
    final pair = _sources('https://login.test');
    ShuyuanSourceContext.run(ctx, () {
      JsEngine().eval(
          'var a = java.getVerificationCode("https://img.test/1.png");'
          'var r = java.startBrowserAwait("https://login.test/p", "登录", false);'
          'var b = java.getVerificationCode("https://img.test/2.png");'
          'a + "|" + r.body() + "|" + b;');
    });
    expect(ctx.verificationPending, hasLength(2));
    expect(ctx.browserAwaitPending, hasLength(1));

    final result = await settleShuyuanReplay(
      ctx,
      pair.bookSource,
      pluginSource: pair.plugin,
      openBrowsers: true,
    );
    // 旧实现先批量结算浏览器等待再批量结算验证码，会把交错次序
    // 「验证码 → 浏览器 → 验证码」重排成「浏览器 → 验证码 → 验证码」。
    expect(host.calls, <String>[
      'vc:https://img.test/1.png',
      'open:https://login.test/p',
      'vc:https://img.test/2.png',
    ]);
    expect(result.fetched, 3);
    expect(ctx.verificationPending, isEmpty);
    expect(ctx.browserAwaitPending, isEmpty);
    expect(ctx.verificationCodeCache.values, everyElement('C1'));
    expect(ctx.browserAwaitCache, hasLength(1));
  });

  test('R77-04 验证码取消只移除本键且异常路径仍落盘 Cookie', () async {
    final host = _RecordingHost(code: null);
    shuyuanInteractiveHost = host;
    final ctx = ShuyuanSourceContext('src_r77_vc_cancel');
    ctx.syncCookies('example.com', 'sid=abc');
    ctx.verificationArgs['vc:a'] = 'https://img.test/a.png';
    ctx.verificationArgs['vc:b'] = 'https://img.test/b.png';
    ctx.verificationPending.addAll(<String>['vc:a', 'vc:b']);
    final pair = _sources('https://login.test');
    await expectLater(
      settleShuyuanInteractive(
        ctx,
        pair.bookSource,
        pluginSource: pair.plugin,
      ),
      throwsA(isA<Exception>()),
    );
    expect(ctx.verificationPending, <String>['vc:b']);
    expect(ctx.verificationCodeCache.containsKey('vc:a'), isFalse);

    // 前序步骤已写入的 Cookie 在取消/失败上抛时也必须落盘。
    final fresh = ShuyuanSourceContext('src_r77_vc_cancel');
    await fresh.refreshCookiesFromStore();
    expect(fresh.cookiesForHost('example.com'), containsPair('sid', 'abc'));

    // 未处理的键留在队列，再次结算可继续消费。
    host.code = 'B2';
    final r = await settleShuyuanInteractive(
      ctx,
      pair.bookSource,
      pluginSource: pair.plugin,
    );
    expect(r.fetched, 1);
    expect(ctx.verificationCodeCache['vc:b'], 'B2');
    expect(ctx.verificationPending, isEmpty);
  });
}
