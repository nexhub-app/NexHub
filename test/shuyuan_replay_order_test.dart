/// 重放顺序（RJ02）：JS 侧 op 的跨类别单调序号、宿主顺序表与分段结果。
///
/// 只覆盖「顺序」这一层，不发起真实请求：分段后的抓取语义由
/// `shuyuan_replay_*` 系列测试与真机走查承担。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  setUp(() => ShuyuanSourceContext.resetForTest());

  test('op 序号跨类别单调，顺序表按脚本调用顺序登记', () {
    final ctx = ShuyuanSourceContext('src_order_1');
    ShuyuanSourceContext.run(ctx, () {
      final e = JsEngine();
      e.eval("java.webView('https://e.invalid/w', null);"
          "java.ajax('https://e.invalid/a');");
      expect(ctx.replayOrder.map((s) => s.kind).toList(),
          <String>['webview', 'ajax']);
      expect(ctx.replayOrder[0].seq, lessThan(ctx.replayOrder[1].seq));
      expect(ctx.replaySegments().map((s) => s.kind).toList(),
          <String>['webview', 'ajax']);
    });
  });

  test('同类相邻调用合成一段，交错调用切成多段', () {
    final ctx = ShuyuanSourceContext('src_order_2');
    ShuyuanSourceContext.run(ctx, () {
      final e = JsEngine();
      e.eval("java.ajax('https://e.invalid/a');"
          "java.ajax('https://e.invalid/b');"
          "java.webView('https://e.invalid/w', null);"
          "java.ajax('https://e.invalid/c');");
      final segs = ctx.replaySegments();
      expect(segs.map((s) => s.kind).toList(), <String>['ajax', 'webview', 'ajax']);
      expect(segs.first.keys,
          <String>{'https://e.invalid/a', 'https://e.invalid/b'});
      expect(segs.last.keys, <String>{'https://e.invalid/c'});
    });
  });

  test('没有序号记录时退化为 ajax → webview 全量', () {
    final ctx = ShuyuanSourceContext('src_order_3');
    ctx.ajaxPending.add('https://e.invalid/a');
    ctx.webviewPending.add('wv:1');
    final segs = ctx.replaySegments();
    expect(segs.map((s) => s.kind).toList(), <String>['ajax', 'webview']);
    expect(segs.first.keys, <String>{'https://e.invalid/a'});
    expect(segs.last.keys, <String>{'wv:1'});
  });

  test('交互式调用按脚本顺序参与分段', () {
    final ctx = ShuyuanSourceContext('src_order_5');
    ShuyuanSourceContext.run(ctx, () {
      final e = JsEngine();
      e.eval("java.startBrowserAwait('https://e.invalid/ba', 't', false);"
          "java.ajax('https://e.invalid/a');");
      expect(ctx.replaySegments().map((s) => s.kind).toList(),
          <String>['interactive', 'ajax']);
      expect(ctx.browserAwaitPending, isNotEmpty);
      expect(ctx.ajaxPending, <String>['https://e.invalid/a']);
    });
  });

  test('阶段清理会一并清空顺序表', () {
    final ctx = ShuyuanSourceContext('src_order_4');
    ShuyuanSourceContext.run(ctx, () {
      JsEngine().eval("java.ajax('https://e.invalid/a');");
      expect(ctx.replayOrder, isNotEmpty);
      ctx.clearStageCaches();
      expect(ctx.replayOrder, isEmpty);
      expect(ctx.ajaxPending, isEmpty);
    });
  });
}
