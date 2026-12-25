/// 对等扫描 §189（R68-01..09）修复回归：
/// - R68-01 `cookie.setCookie` 按域整串覆盖；`cookie.clear()` 清整个源上下文；
/// - R68-02 POST 全空白 body 走零长度表单而不是 JSON `"   "`；
/// - R68-03 URL 求值期（选项 `js`）`java.headerMap` 可见源 header；
/// - R68-05 UrlOption 字段严格类型校验 + headers/body 的 Gson 数字口径；
/// - R68-06 `java.webView*` 注入源 header 快照（含缺省 UA）；
/// - R68-07 `settleWebview` 使用 args[9] header 快照并回退 UA；
/// - R68-08 `putBigVariable` 非空写入移除同名小变量并刷新 `variable` JSON。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/analyze/webview_fetcher.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book_chapter.dart';

XiaoshuoBookSource _source({String? header}) {
  return XiaoshuoBookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': 'https://a.test',
    'bookSourceName': 'r68-test',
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
  });
  tearDown(() => ShuyuanWebviewFetcher.debugFetchOverride = null);

  group('R68-01 cookie.setCookie 按域整串覆盖 / clear', () {
    test('第二次 setCookie 同一 host 旧键消失，clear 清空', () {
      final ctx = ShuyuanSourceContext('r68_cookie');
      final e = JsEngine();
      ShuyuanSourceContext.run(ctx, () {
        e.eval("cookie.setCookie('https://a.test/p', 'a=1')");
        expect(ctx.cookies.values.map((m) => m['value']).toSet(), {'1'});
        // legado CookieStore.setCookie：按域整串覆盖，旧串没有的键必须消失。
        e.eval("cookie.setCookie('https://a.test/q', 'b=2')");
        expect(ctx.cookies.values.map((m) => m['value']).toSet(), {'2'});
        // legado CookieStore.clear：删除全部 okhttp cookie。
        e.eval('cookie.clear()');
        expect(ctx.cookies, isEmpty);
      });
    });
  });

  group('R68-02 空白 POST body', () {
    test('全空白 body 走零长度表单', () {
      final au = AnalyzeUrl(
        url: 'http://h.test/a,{"method":"POST","body":"   "}',
        baseUrl: 'http://h.test/',
      );
      expect(au.method, 'POST');
      expect(au.encodedForm, '');
      expect(au.requestBody, '');
    });
  });

  group('R68-03 URL 求值阶段 java.headerMap 种子', () {
    test('选项 js 可见源 header', () {
      final au = AnalyzeUrl(
        url:
            "https://a.test/x,{\"js\":\"result = 'https://a.test/' + java.headerMap.get('X-From')\"}",
        baseUrl: 'https://a.test',
        source: _source(header: '{"X-From":"source"}'),
      );
      expect(au.url, 'https://a.test/source');
    });
  });

  group('R68-05 UrlOption 强类型严格校验', () {
    test('retry 为非整数字符串/小数/布尔/越界时整块选项忽略', () {
      for (final bad in <String>[
        '"abc"',
        '1.5',
        'true',
        '2147483648',
        '[]',
        '{"a":1}',
      ]) {
        final au = AnalyzeUrl(
          url:
              'http://h.test/a,{"method":"POST","headers":{"X-T":"1"},"retry":$bad}',
          baseUrl: 'http://h.test/',
        );
        expect(au.method, isNot('POST'), reason: bad);
        expect(au.headerMap.containsKey('X-T'), isFalse, reason: bad);
      }
    });

    test('serverID/webViewDelayTime 类型错误整块忽略，数字字符串 Gson 接受', () {
      // Gson 的 Long/Int 适配器对 STRING token 也走 Long.parseLong/
      // Integer.parseInt：`"12"`、`"500"` 合法（选项整体生效）。
      expect(
        AnalyzeUrl(
          url: 'http://h.test/a,{"method":"POST","serverID":"12"}',
          baseUrl: 'http://h.test/',
        ).method,
        'POST',
      );
      expect(
        AnalyzeUrl(
          url: 'http://h.test/a,{"method":"POST","serverID":1.5}',
          baseUrl: 'http://h.test/',
        ).method,
        isNot('POST'),
      );
      expect(
        AnalyzeUrl(
          url: 'http://h.test/a,{"method":"POST","webViewDelayTime":"500"}',
          baseUrl: 'http://h.test/',
        ).method,
        'POST',
      );
      expect(
        AnalyzeUrl(
          url: 'http://h.test/a,{"method":"POST","webViewDelayTime":1.5}',
          baseUrl: 'http://h.test/',
        ).method,
        isNot('POST'),
      );
      expect(
        AnalyzeUrl(
          url: 'http://h.test/a,{"method":"POST","serverID":true}',
          baseUrl: 'http://h.test/',
        ).method,
        isNot('POST'),
      );
    });

    test('合法整数正常应用', () {
      final au = AnalyzeUrl(
        url: 'http://h.test/a,{"method":"POST","retry":2,"body":"a=1"}',
        baseUrl: 'http://h.test/',
      );
      expect(au.method, 'POST');
      expect(au.retry, 2);
      // Gson 对 STRING token 同样走 Integer.parseInt：`"3"` 也是合法值。
      final fromString = AnalyzeUrl(
        url: 'http://h.test/a,{"method":"POST","retry":"3"}',
        baseUrl: 'http://h.test/',
      );
      expect(fromString.retry, 3);
    });

    test('headers 与 body 数字按 Gson 口径（整数带 .0）', () {
      final au = AnalyzeUrl(
        url:
            'http://h.test/a,{"method":"POST","headers":{"X-N":1,"X-B":true,"X-S":"s"},"body":{"k":1,"arr":[2,"3"]}}',
        baseUrl: 'http://h.test/',
      );
      expect(au.headerMap['X-N'], '1.0');
      expect(au.headerMap['X-B'], 'true');
      expect(au.headerMap['X-S'], 's');
      expect(au.body, '{"k":1.0,"arr":[2.0,"3"]}');
    });
  });

  group('R68-06 webView 载荷带源 header 快照', () {
    test('args[9] 含源 header，缺省 UA 不固化进快照（§190 R69-01）', () {
      final ctx = ShuyuanSourceContext('r68_wv');
      ctx.bindSource(
          _source(header: '{"X-From":"src","Referer":"https://r.test/"}'));
      final e = JsEngine();
      ShuyuanSourceContext.run(ctx, () {
        final ret = e.eval(
            "java.webViewGetSource('', 'https://v.test/p', '', 'x', false, 0)");
        expect(ret, startsWith('__WEBVIEW_SRC_'));
      });
      final args = ctx.webviewArgs[ctx.webviewPending.single]!;
      expect(args.length, 10);
      final hdr = jsonDecode(args[9]) as Map<String, dynamic>;
      expect(hdr['X-From'], 'src');
      expect(hdr['Referer'], 'https://r.test/');
      // §190 R69-01：缺省 UA 由宿主 settleWebview 按目标 URL 实时解析，
      // 不在 JS 侧固化进快照（源显式声明的 UA 仍会保留，见 r69 测试）。
      expect(hdr.keys.any((k) => k.toLowerCase() == 'user-agent'), isFalse);
    });
  });

  group('R68-07 settleWebview 使用 args[9] 快照头', () {
    test('快照头传给 fetcher，缺 UA 时回退宿主 UA', () async {
      final ctx = ShuyuanSourceContext('r68_settle');
      ctx.webviewArgs['wv:1'] = <String>[
        '',
        'https://wv.test/a',
        '',
        '800',
        '',
        '',
        '',
        '0',
        '0',
        '{"X-Snap":"snap","User-Agent":"SnapUA/1"}',
      ];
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
        seen = headers;
        return const ShuyuanWebviewResult(html: 'ok', finalUrl: '');
      };
      ctx.webviewPending.add('wv:1');
      expect(await ShuyuanSourceContext.settleWebview(ctx), 1);
      expect(seen?['X-Snap'], 'snap');
      expect(seen?['User-Agent'] ?? seen?['user-agent'], 'SnapUA/1');

      // 第二个条目：快照缺少 UA → 回退宿主 UA（User-Agent 键不区分大小写）。
      // 新上下文：settle 只消费本轮登记在 webviewPending 的项。
      final ctx2 = ShuyuanSourceContext('r68_settle_2');
      ctx2.webviewArgs['wv:1'] = <String>[
        '',
        'https://wv.test/b',
        '',
        '0',
        '',
        '',
        '',
        '0',
        '0',
        '{"X-Snap":"snap2"}',
      ];
      ctx2.webviewPending.add('wv:1');
      expect(await ShuyuanSourceContext.settleWebview(ctx2), 1);
      expect(seen?['X-Snap'], 'snap2');
      expect(
        seen?.keys.any((k) => k.toLowerCase() == 'user-agent'),
        isTrue,
      );
    });
  });

  group('R68-08 putBigVariable 清同名小变量', () {
    test('章节：先小后大，getVariable 返回大值，variable JSON 不含该键', () {
      final ch = XiaoshuoBookChapter(bookUrl: 'https://s.test/b');
      ch.putVariable('k', 'small');
      ch.putVariable('keep', 'v');
      ch.putBigVariable('k', 'big');
      expect(ch.getVariable('k'), 'big');
      final json = jsonDecode(ch.variable!) as Map<String, dynamic>;
      expect(json.containsKey('k'), isFalse);
      expect(json['keep'], 'v');
    });

    test('书：先小后大，getVariable 返回大值，variable JSON 不含该键', () {
      final book = XiaoshuoBook(bookUrl: 'https://s.test/b', name: 'b');
      book.putVariable('k', 'small');
      book.putVariable('keep', 'v');
      book.putBigVariable('k', 'big');
      expect(book.getVariable('k'), 'big');
      final json = jsonDecode(book.variable!) as Map<String, dynamic>;
      expect(json.containsKey('k'), isFalse);
      expect(json['keep'], 'v');
    });
  });
}
