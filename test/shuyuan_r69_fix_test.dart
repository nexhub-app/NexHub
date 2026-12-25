/// 对等扫描 §190（R69-01/02）修复回归：
/// - R69-01 缺省 UA 每次求值 / WebView 重放按目标 URL 实时解析（全局 UA /
///   宿主级覆盖变化后 getHeaderMap 与重放快照随之变化，不再沿用绑定种子）；
///   源 header 显式声明的 UA 与登录头 UA 保留；
/// - R69-02 URL 选项 headers 嵌套 Map/List 头值按 Java `toString()` 文本化
///   （`{k=v, k2=v2}` / `[a, b]`），不是 Dart 的 `{k: v}`。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/core/scraper/http_fetcher.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/analyze/webview_fetcher.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';

XiaoshuoBookSource _source({String? header}) {
  return XiaoshuoBookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': 'https://a.test',
    'bookSourceName': 'r69-test',
    'bookSourceType': 0,
    if (header != null) 'header': header,
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  setUp(() {
    ShuyuanSourceContext.resetForTest();
    ShuyuanWebviewFetcher.debugFetchOverride = null;
    HttpFetcher.instance.debugClearHostUserAgents();
  });
  tearDown(() {
    ShuyuanWebviewFetcher.debugFetchOverride = null;
    HttpFetcher.instance.debugClearHostUserAgents();
  });

  group('R69-01 缺省 UA 实时解析', () {
    test('getHeaderMap 缺省 UA 随宿主实时 UA 变化', () {
      final ctx = ShuyuanSourceContext('r69_ua_live');
      ctx.bindSource(_source());
      final e = JsEngine();
      final before = ShuyuanSourceContext.run(
          ctx, () => e.eval('JSON.stringify(source.getHeaderMap())'));
      final beforeHdr = jsonDecode(before) as Map<String, dynamic>;
      expect(beforeHdr['User-Agent'],
          HttpFetcher.instance.userAgentForUrl('https://a.test'));

      // 绑定后宿主级 UA 覆盖变化（验证屏 / 登录屏注册的浏览器 UA）。
      HttpFetcher.instance.registerHostUserAgent('a.test', 'LiveUA/2');
      final after = ShuyuanSourceContext.run(
          ctx, () => e.eval('JSON.stringify(source.getHeaderMap())'));
      final afterHdr = jsonDecode(after) as Map<String, dynamic>;
      expect(afterHdr['User-Agent'], 'LiveUA/2');
    });

    test('显式传入的 userAgent 优先于缺省 UA', () {
      final ctx = ShuyuanSourceContext('r69_ua_explicit');
      ctx.bindSource(_source(header: '{"X-From":"src"}'));
      HttpFetcher.instance.registerHostUserAgent('a.test', 'LiveUA/2');
      final e = JsEngine();
      final ret = ShuyuanSourceContext.run(ctx,
          () => e.eval("JSON.stringify(source.getHeaderMap('Explicit/3'))"));
      final hdr = jsonDecode(ret) as Map<String, dynamic>;
      expect(hdr['User-Agent'], 'Explicit/3');
      expect(hdr['X-From'], 'src');
    });

    test('源 header 显式声明 UA 时不被宿主实时 UA 覆盖', () {
      final ctx = ShuyuanSourceContext('r69_ua_declared');
      ctx.bindSource(_source(header: '{"User-Agent":"Declared/1"}'));
      HttpFetcher.instance.registerHostUserAgent('a.test', 'LiveUA/2');
      final e = JsEngine();
      final ret = ShuyuanSourceContext.run(
          ctx, () => e.eval('JSON.stringify(source.getHeaderMap())'));
      final hdr = jsonDecode(ret) as Map<String, dynamic>;
      expect(hdr['User-Agent'], 'Declared/1');
    });

    test('webView 重放快照不固化缺省 UA，settleWebview 按目标 host 实时补齐', () async {
      final ctx = ShuyuanSourceContext('r69_wv_live');
      ctx.bindSource(_source(header: '{"Referer":"https://r.test/"}'));
      HttpFetcher.instance.registerHostUserAgent('v.test', 'TargetUA/9');
      final e = JsEngine();
      ShuyuanSourceContext.run(ctx, () {
        final ret = e.eval(
            "java.webViewGetSource('', 'https://v.test/p', '', 'x', false, 0)");
        expect(ret, startsWith('__WEBVIEW_SRC_'));
      });
      final key = ctx.webviewPending.single;
      final snap = jsonDecode(ctx.webviewArgs[key]![9]) as Map<String, dynamic>;
      expect(snap['Referer'], 'https://r.test/');
      // §190 R69-01：缺省 UA 不在 JS 侧固化（源主页 / 绑定时的值），
      // 避免宿主覆盖已切换后 WebView 仍带旧 UA。
      expect(snap.keys.any((k) => k.toLowerCase() == 'user-agent'), isFalse);

      Map<String, String>? seen;
      ShuyuanWebviewFetcher.debugFetchOverride = ({
        String? html,
        String? url,
        String? js,
        int delayMs = 0,
        Map<String, String>? headers,
        String? sourceRegex,
        String? overrideUrlRegex,
      }) async {
        seen = Map<String, String>.from(headers ?? const <String, String>{});
        return const ShuyuanWebviewResult(
            html: '', finalUrl: 'https://v.test/p');
      };
      await ShuyuanSourceContext.settleWebview(ctx);
      expect(seen?['User-Agent'], 'TargetUA/9');
      expect(seen?['User-Agent'],
          HttpFetcher.instance.userAgentForUrl('https://v.test/p'));
      expect(seen?['Referer'], 'https://r.test/');
    });

    test('源 header 显式声明的 UA 保留在 webView 重放快照里', () async {
      final ctx = ShuyuanSourceContext('r69_wv_declared');
      ctx.bindSource(_source(header: '{"User-Agent":"Declared/1"}'));
      HttpFetcher.instance.registerHostUserAgent('v.test', 'TargetUA/9');
      final e = JsEngine();
      ShuyuanSourceContext.run(ctx, () {
        e.eval("java.webView('', 'https://v.test/p', '')");
      });
      final key = ctx.webviewPending.single;
      final snap = jsonDecode(ctx.webviewArgs[key]![9]) as Map<String, dynamic>;
      expect(snap['User-Agent'], 'Declared/1');

      Map<String, String>? seen;
      ShuyuanWebviewFetcher.debugFetchOverride = ({
        String? html,
        String? url,
        String? js,
        int delayMs = 0,
        Map<String, String>? headers,
        String? sourceRegex,
        String? overrideUrlRegex,
      }) async {
        seen = Map<String, String>.from(headers ?? const <String, String>{});
        return const ShuyuanWebviewResult(
            html: '', finalUrl: 'https://v.test/p');
      };
      await ShuyuanSourceContext.settleWebview(ctx);
      expect(seen?['User-Agent'], 'Declared/1');
    });

    test('@webjs 规则快照的缺省 UA 取目标 URL 实时 UA', () {
      final ctx = ShuyuanSourceContext('r69_webjs_live');
      ctx.bindSource(_source());
      HttpFetcher.instance.registerHostUserAgent('book.test', 'BookUA/1');
      final ar = AnalyzeRule()
        ..setContent('<div id="t">x</div>', 'https://book.test/ch');
      ShuyuanSourceContext.run(ctx, () {
        // @webjs 脚本段至少 5 字符才会被 splitSourceRule 识别（与 legado 一致）
        ar.getString('#t@webjs:1+1+1');
      });
      final key = ctx.webviewPending.single;
      final snap = jsonDecode(ctx.webviewArgs[key]![9]) as Map<String, dynamic>;
      expect(snap['User-Agent'], 'BookUA/1');
    });
  });

  group('R69-02 headers 嵌套值 Java toString 文本化', () {
    test('嵌套 Map/List 头值输出 {k=v} / [a, b]，数字保留 .0', () {
      final au = AnalyzeUrl(
        url: 'https://h.test/p,{"headers":{"A":"1","N":1,'
            '"Obj":{"k":2,"s":"v"},"Arr":[1,"x",true,null]}}',
        baseUrl: 'https://h.test/',
      );
      expect(au.headerMap['A'], '1');
      expect(au.headerMap['N'], '1.0');
      expect(au.headerMap['Obj'], '{k=2.0, s=v}');
      expect(au.headerMap['Arr'], '[1.0, x, true, null]');
    });

    test('字符串形态 headers 同样按 Java toString 文本化', () {
      final au = AnalyzeUrl(
        url: 'https://h.test/p,{"headers":"{\\"Obj\\":{\\"k\\":2}}"}',
        baseUrl: 'https://h.test/',
      );
      expect(au.headerMap['Obj'], '{k=2.0}');
    });
  });
}
