/// 重放顺序的端到端验收：段顺序 → 真实请求顺序。
///
/// 上面那组 [_replay_order_test] 只验证「顺序表 / 切段」；这里补最后一跳：
/// `settleShuyuanReplay` 真的先跑 webview 段再跑 ajax 段（或反之），用
/// 本地 HTTP 服务与 WebView 桩分别记录调用顺序。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/analyze/webview_fetcher.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_interactive.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  late HttpServer server;
  late String origin;
  final events = <String>[];

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {
      events.add('ajax:${req.uri.path}');
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType.html
        ..write('<div id="c">ok</div>');
      req.response.close();
    });
    origin = 'http://127.0.0.1:${server.port}';
  });

  tearDownAll(() => server.close(force: true));

  setUp(() {
    events.clear();
    ShuyuanSourceContext.resetForTest();
    ShuyuanWebviewFetcher.debugFetchOverride = null;
  });

  tearDown(() => ShuyuanWebviewFetcher.debugFetchOverride = null);

  ({XiaoshuoBookSource bookSource, PluginConfig plugin}) sources(String url) {
    final raw = ShuyuanSource.fromJson(<String, dynamic>{
      'bookSourceUrl': url,
      'bookSourceName': 'replay-seq-test',
      'bookSourceType': 0,
      'ruleContent': <String, dynamic>{'content': '#c@html'},
    });
    return (
      bookSource: raw.toBookSource(),
      plugin: ShuyuanAdapter.toPluginConfig(raw),
    );
  }

  void stubWebview() {
    ShuyuanWebviewFetcher.debugFetchOverride = ({
      String? html,
      String? url,
      String? js,
      int delayMs = 0,
      Map<String, String>? headers,
      String? sourceRegex,
      String? overrideUrlRegex,
    }) async {
      events.add('webview');
      return const ShuyuanWebviewResult(
        html: '<div id="c">rendered</div>',
        finalUrl: 'https://web.test/final',
      );
    };
  }

  test('脚本先 webview 后 ajax：请求按同一顺序发出', () async {
    stubWebview();
    final pair = sources(origin);
    final ctx = ShuyuanSourceContext('src_seq_wv_first');
    ctx.webviewArgs['wv:k1'] = <String>['', '$origin/w', ''];
    ctx.webviewPending.add('wv:k1');
    ctx.replayOrder.add(const ShuyuanReplayStep(1, 'webview', 'wv:k1'));
    ctx.ajaxPending.add('$origin/a');
    ctx.replayOrder.add(ShuyuanReplayStep(2, 'ajax', '$origin/a'));

    final result = await settleShuyuanReplay(
      ctx,
      pair.bookSource,
      pluginSource: pair.plugin,
    );

    expect(events, <String>['webview', 'ajax:/a']);
    expect(result.fetched, 2);
    expect(ctx.replayOrder, isEmpty);
  });

  test('脚本先 ajax 后 webview：顺序同样保持', () async {
    stubWebview();
    final pair = sources(origin);
    final ctx = ShuyuanSourceContext('src_seq_ajax_first');
    ctx.ajaxPending.add('$origin/b');
    ctx.replayOrder.add(ShuyuanReplayStep(1, 'ajax', '$origin/b'));
    ctx.webviewArgs['wv:k2'] = <String>['', '$origin/w', ''];
    ctx.webviewPending.add('wv:k2');
    ctx.replayOrder.add(const ShuyuanReplayStep(2, 'webview', 'wv:k2'));

    await settleShuyuanReplay(
      ctx,
      pair.bookSource,
      pluginSource: pair.plugin,
    );

    expect(events, <String>['ajax:/b', 'webview']);
  });

  test('没有顺序表时退化为 ajax → webview（改造前行为）', () async {
    stubWebview();
    final pair = sources(origin);
    final ctx = ShuyuanSourceContext('src_seq_legacy');
    ctx.ajaxPending.add('$origin/c');
    ctx.webviewArgs['wv:k3'] = <String>['', '$origin/w', ''];
    ctx.webviewPending.add('wv:k3');

    await settleShuyuanReplay(
      ctx,
      pair.bookSource,
      pluginSource: pair.plugin,
    );

    expect(events, <String>['ajax:/c', 'webview']);
  });
}
