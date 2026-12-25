/// 书源 WebView 重放抓取：把规则层声明的 UA/Cookie 带进无头页面，
/// 返回正文 HTML、最终 URL 与页面写下的 Cookie。
///
/// Cookie 只回传，不直接写全局 jar；由宿主写入 per-source 覆盖层。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../../core/platform/platform_service.dart';
import 'charset_registry.dart';
import 'webview_cookie_reader.dart';

/// WebView 抓取结果。
class ShuyuanWebviewResult {
  const ShuyuanWebviewResult({
    required this.html,
    this.finalUrl = '',
    this.cookieHeaders = const <String, String>{},
    this.matchedUrl,
    this.ruleWrites,
  });

  final String html;

  /// 页面自身的最终地址（导航后的 URL）。资源嗅探命中时**不**替换成本
  /// 命中地址——legado `BackstageWebView` 返回的 `res.url` 仍是页面 URL，
  /// 命中 URL 只作为正文。
  final String finalUrl;

  /// host → `name=value; ...`（只含该域可回放的 Cookie）。
  final Map<String, String> cookieHeaders;

  /// `sourceRegex`/`overrideUrlRegex` 命中的资源 URL（legado 嗅探正文）。
  final String? matchedUrl;

  /// 规则模式下页面脚本对 `source`/`cache` 的写（`vars`/`cache`/`cacheDel`）。
  final Map<String, dynamic>? ruleWrites;
}

/// WebView 抓取时序参数（legado `BackstageWebView` 对照可调）。
///
/// 默认值等于此前硬编码的口径：1200ms 渲染沉降、600ms JS 沉降、1s×30 次
/// 且 30s 总预算的空结果重试。规则层需要复现基准的严格时序时显式传入。
class ShuyuanWebviewTuning {
  const ShuyuanWebviewTuning({
    this.renderSettle = const Duration(milliseconds: 1200),
    this.jsSettle = const Duration(milliseconds: 600),
    this.jsRetryMax = 30,
    this.jsRetryBudget = const Duration(seconds: 30),
    this.jsEmptyFallsBackToHtml = true,
    this.loadTimeout = const Duration(seconds: 45),
  });

  /// 页面加载完成后的固定沉降（等前端路由/懒加载渲染）。
  final Duration renderSettle;

  /// JS 求值成功后的固定沉降（等脚本写入的异步副作用落地）。
  final Duration jsSettle;

  /// 空结果重试上限（legado `retry > 30` 判超时）。
  final int jsRetryMax;

  /// 空结果重试总预算。
  final Duration jsRetryBudget;

  /// JS 重试耗尽后是否回退 `getHtml()`。
  ///
  /// legado 直接报「js执行超时」；NexHub 默认保留更稳健的回退，需要严格
  /// 对齐时把此项置 false。
  final bool jsEmptyFallsBackToHtml;

  /// 单次页面加载超时（legado `BackstageWebView` 的 45s 口径，可按源注入）。
  ///
  /// 超时后主动 `stopLoading` 并放弃本次渲染：旧实现只放弃 `loaded` 等待，
  /// WebView 仍在后台继续加载/执行脚本，句柄要等下一次 GC 或销毁（审计 U32）。
  final Duration loadTimeout;
}

/// 规则模式页面的宿主回取：在源作用域执行 `java.<method>(…)`，返回给页面
/// 的 JSON 封装串（见 `ShuyuanSourceContext.evalPageHostCall`）。
typedef ShuyuanPageHostCall = Future<String> Function(
    String method, List<Object?> args);

class ShuyuanWebviewFetcher {
  ShuyuanWebviewFetcher._();


  /// 测试注入：返回 null 表示模拟失败。
  @visibleForTesting
  static Future<ShuyuanWebviewResult?> Function({
    String? html,
    String? url,
    String? js,
    int delayMs,
    Map<String, String>? headers,
    String? sourceRegex,
    String? overrideUrlRegex,
  })? debugFetchOverride;

  /// 最近一次 [fetch] 收到的 `cacheFirst`（供测试断言宿主透传口径）。
  @visibleForTesting
  static bool lastFetchCacheFirst = false;

  /// legado `BackstageWebView.EvalJsRunnable`：JS 结果为空/`null` 时每秒
  /// 重试，`retry > 30` 才判超时（次数/预算见 [ShuyuanWebviewTuning]）。
  static const Duration _jsRetryInterval = Duration(seconds: 1);
  static const String _defaultUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  // ── 规则模式宿主回取的 prompt 协议（页面 ↔ 宿主，UN28） ──
  //
  // 页面脚本同步调用 `java.ajax` 等时，JS 停在 `window.prompt()` 上等结果，
  // 宿主这边可以从容做完网络请求再 confirm。双向都分块：单条 prompt 的
  // 消息与回传值都有长度上限（ArkWeb 会截断）。
  /// 上行：回传值的总长度（宿主收到后开始执行）。
  static const String hostLen = 'nexhubHostLen:';

  /// 上行：请求负载第 i 段（此前先发 [hostBegin] 报总长）。
  static const String hostPut = 'nexhubHostPut:';

  /// 上行：请求负载总长。
  static const String hostBegin = 'nexhubHostBegin:';

  /// 下行：结果第 i 段。
  static const String hostPart = 'nexhubHostPart:';

  /// 宿主接管探测的应答。
  static const String hostProbe = 'nexhubHostProbe';

  /// 单段字符数。
  static const int hostChunk = 1500;

  /// 平台原生层是否接了 JS 对话框通道（`onJsPrompt`）。Windows 插件只在
  /// Dart 侧收回调、原生从不调用，发探测会弹 WebView2 的默认输入框。
  static bool get promptChannelSupported =>
      PlatformService.instance.isAndroid ||
      PlatformService.instance.isIOS ||
      PlatformService.instance.isMacOS ||
      PlatformService.instance.isOHOS;

  /// 宿主回取协议里跨 prompt 保留的状态：已收到的请求负载与待分发的结果。
  @visibleForTesting
  static Future<JsPromptResponse> pageHostPrompt(
    ShuyuanPageHostCall call,
    ShuyuanPageHostState state,
    String message,
  ) async {
    JsPromptResponse confirm(String value) => JsPromptResponse(
          handledByClient: true,
          action: JsPromptResponseAction.CONFIRM,
          value: value,
        );
    if (message == hostProbe) return confirm('nexhub-ok');
    if (message.startsWith(hostBegin)) {
      state.upload = '';
      return confirm('');
    }
    if (message.startsWith(hostPut)) {
      final rest = message.substring(hostPut.length);
      final sep = rest.indexOf(':');
      if (sep > 0) state.upload += rest.substring(sep + 1);
      return confirm('');
    }
    if (message.startsWith(hostLen)) {
      state.result = await _runPageHostCall(call, state.upload);
      return confirm('${state.result.length}');
    }
    if (message.startsWith(hostPart)) {
      final index =
          int.tryParse(message.substring(hostPart.length)) ?? -1;
      final start = index < 0 ? -1 : index * hostChunk;
      var end = start + hostChunk;
      if (end > state.result.length) end = state.result.length;
      return confirm(start >= 0 && start < state.result.length
          ? state.result.substring(start, end)
          : '');
    }
    return confirm('');
  }

  /// 执行一次页面发起的 `java.<method>` 调用；异常一律转成失败封装，页面
  /// 侧按 `throw` 处理（基准的 JavascriptInterface 同样把异常抛回脚本）。
  static Future<String> _runPageHostCall(
      ShuyuanPageHostCall call, String payload) async {
    const String malformed = '{"ok":false,"e":"宿主回取请求格式非法"}';
    try {
      final request = jsonDecode(payload);
      if (request is Map && request['m'] is String && request['a'] is List) {
        return await call(
            request['m'] as String, (request['a'] as List).toList());
      }
      return malformed;
    } on Object catch (e) {
      return jsonEncode(<String, Object?>{'ok': false, 'e': '$e'});
    }
  }

  /// data: URL → 可注入 WebView 的 HTML。
  /// 文本按 percent/base64 解码；图片包成 `<img>`（WebView2 禁止顶层
  /// data: 导航，注入 about:blank 后可正常渲染）。
  ///
  /// 解码字符集取 data URL 自己声明的 `charset=`（缺省 UTF-8）：基准先把
  /// data URI 解成字节，再按响应声明的字符集解码；固定按 UTF-8 会让
  /// `data:text/html;charset=gbk;base64,…` 整页乱码（审计 §83）。
  static String? dataUrlToHtml(String url) {
    if (!url.startsWith('data:')) return null;
    final comma = url.indexOf(',');
    if (comma <= 5) return null;
    final meta = url.substring(5, comma).toLowerCase();
    final payload = url.substring(comma + 1);
    if (meta.startsWith('image/')) {
      final src = url.replaceAll('"', '%22');
      return '<html><body><img src="$src"></body></html>';
    }
    if (!meta.startsWith('text/html') && !meta.contains('html')) return null;
    final label = RegExp(r'charset=([^;]+)').firstMatch(meta)?.group(1)?.trim();
    try {
      if (meta.contains(';base64')) {
        return _decodeDataBytes(base64Decode(payload), label);
      }
      return _decodeDataBytes(_percentDecodeBytes(payload), label);
    } catch (_) {
      return null;
    }
  }

  /// 按 data URL 声明的字符集解码字节；未声明或注册表不认识时按 UTF-8
  /// 容错解码（与响应正文的缺省口径一致）。
  static String _decodeDataBytes(List<int> bytes, String? label) {
    if (label == null || label.isEmpty) {
      return utf8.decode(bytes, allowMalformed: true);
    }
    final norm = label.toLowerCase().replaceAll('_', '-');
    if (norm == 'utf-8' || norm == 'utf8') {
      return utf8.decode(bytes, allowMalformed: true);
    }
    try {
      // 与 Java `new String(bytes, cs)` 一致：合法字符集遇坏字节替换
      // U+FFFD 继续解，不整体回落成 UTF-8 乱码。
      return ShuyuanCharset.decodeLenient(bytes, label);
    } on Object {
      return utf8.decode(bytes, allowMalformed: true);
    }
  }

  /// percent 编码 → 原始字节（data URL 里未转义的字符按 UTF-8 落字节）。
  static List<int> _percentDecodeBytes(String payload) {
    final out = <int>[];
    var i = 0;
    while (i < payload.length) {
      final c = payload[i];
      if (c == '%' && i + 2 < payload.length) {
        final v = int.tryParse(payload.substring(i + 1, i + 3), radix: 16);
        if (v != null) {
          out.add(v);
          i += 3;
          continue;
        }
      }
      final rune = payload.codeUnitAt(i);
      if (rune < 0x80) {
        out.add(rune);
        i++;
        continue;
      }
      // 非 ASCII 直接写在 data URL 里：按 UTF-8（含代理对）落字节。
      final cp = (rune >= 0xD800 &&
              rune <= 0xDBFF &&
              i + 1 < payload.length &&
              payload.codeUnitAt(i + 1) >= 0xDC00 &&
              payload.codeUnitAt(i + 1) <= 0xDFFF)
          ? 0x10000 +
              ((rune - 0xD800) << 10) +
              (payload.codeUnitAt(i + 1) - 0xDC00)
          : rune;
      i += cp > 0xFFFF ? 2 : 1;
      out.addAll(utf8.encode(String.fromCharCode(cp)));
    }
    return out;
  }

  static Future<ShuyuanWebviewResult?> fetch({
    String? html,
    String? url,
    String? js,
    int delayMs = 0,
    Map<String, String>? headers,
    String? sourceRegex,
    String? overrideUrlRegex,
    bool cacheFirst = false,
    ShuyuanWebviewTuning tuning = const ShuyuanWebviewTuning(),
    String? rulePrelude,
    ShuyuanPageHostCall? hostCall,
  }) async {
    lastFetchCacheFirst = cacheFirst;
    final override = debugFetchOverride;
    if (override != null) {
      return override(
        html: html,
        url: url,
        js: js,
        delayMs: delayMs,
        headers: headers,
        sourceRegex: sourceRegex,
        overrideUrlRegex: overrideUrlRegex,
      );
    }
    if (!PlatformService.instance.isAndroid &&
        !PlatformService.instance.isIOS &&
        !PlatformService.instance.isWindows &&
        !PlatformService.instance.isOHOS) {
      return null;
    }

    var data = html ?? '';
    var pageUrl = (url ?? '').trim();
    final requestHeaders = <String, String>{...?headers};
    String takeHeader(String name) {
      for (final k in requestHeaders.keys.toList()) {
        if (k.toLowerCase() == name.toLowerCase()) {
          return requestHeaders.remove(k) ?? '';
        }
      }
      return '';
    }

    final cookieHeader = takeHeader('Cookie');
    final ua = takeHeader('User-Agent');
    if (data.trim().isEmpty && pageUrl.startsWith('data:')) {
      data = dataUrlToHtml(pageUrl) ?? '';
      if (data.isNotEmpty) pageUrl = '';
    }
    final hasHtml = data.trim().isNotEmpty;
    final startUrl = pageUrl;
    final hasUrl = startUrl.isNotEmpty;
    if (!hasHtml && !hasUrl) return null;

    final cookiePairs = _parseCookieHeader(cookieHeader);
    final directNavigation = hasUrl && cookiePairs.isEmpty;
    // 嗅探模式（legado SnifferWebClient）：任一正则命中即把命中的 URL
    // 作为正文返回，不再执行 JS。
    final sniffing = _nonEmpty(sourceRegex) || _nonEmpty(overrideUrlRegex);
    String? matchedUrl;

    HeadlessInAppWebView? webview;
    final created = Completer<InAppWebViewController>();
    final loaded = Completer<void>();
    // 渲染进程崩溃（Android 26+）/主框架硬失败：结果不可信，直接返回 null，
    // 不能让 `finally` 的清理掩盖成「空正文」。
    var renderGone = false;
    String? mainFrameError;
    // 宿主回取协议的跨 prompt 状态：页面在整段往返期间停在 prompt 上，请求
    // 严格串行，只会有一段回取在途。
    final hostState = ShuyuanPageHostState();
    try {
      webview = HeadlessInAppWebView(
        initialUrlRequest: URLRequest(
          url: WebUri(hasHtml || !directNavigation ? 'about:blank' : startUrl),
          headers: directNavigation && requestHeaders.isNotEmpty
              ? requestHeaders
              : null,
        ),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          userAgent: ua.isEmpty ? (hasHtml ? _defaultUa : null) : ua,
          // 对齐 legado BackstageWebView.createWebView：DOM storage 必须开启
          // （登录页/前端路由把令牌放 localStorage），混合内容一律放行。
          domStorageEnabled: true,
          databaseEnabled: true,
          mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
          // legado BackstageWebView：cacheFirst=true 走 LOAD_CACHE_ELSE_NETWORK
          // （有缓存就用，过期也先用），否则 WebView 默认 LOAD_DEFAULT。
          cacheMode: cacheFirst
              ? CacheMode.LOAD_CACHE_ELSE_NETWORK
              : CacheMode.LOAD_DEFAULT,
          // 基准默认 blockNetworkImage=true（后台取 HTML 不需要图片）；
          // 嗅探模式例外——图片 URL 本身就是我们要的正文，不能拦。
          blockNetworkImage: !sniffing,
          useOnLoadResource: sniffing,
          useShouldOverrideUrlLoading: sniffing,
        ),
        onWebViewCreated: (c) {
          if (!created.isCompleted) created.complete(c);
        },
        onLoadResource: (controller, request) {
          final u = request.url.toString();
          if (!_fullMatch(sourceRegex, u)) return;
          matchedUrl ??= u;
          if (!loaded.isCompleted) loaded.complete();
        },
        shouldOverrideUrlLoading: (controller, action) async {
          final u = action.request.url.toString();
          if (_fullMatch(overrideUrlRegex, u)) {
            matchedUrl ??= u;
            if (!loaded.isCompleted) loaded.complete();
            return NavigationActionPolicy.CANCEL;
          }
          return NavigationActionPolicy.ALLOW;
        },
        onLoadStop: (_, uri) {
          // 带 Cookie 时必须先落 about:blank 再 setCookie，about: 的
          // 加载完成不算目标页就绪，只认 http(s) 导航。
          final scheme = uri?.scheme ?? '';
          if ((scheme == 'http' || scheme == 'https') && !loaded.isCompleted) {
            loaded.complete();
          }
        },
        onReceivedError: (_, request, error) {
          final scheme = request.url.scheme;
          // legado 只把主框架失败当作页面结束；子资源（图片/统计/广告）
          // 加载失败不应提前完成——否则拿到的是半渲染的 DOM。
          final isMain = request.isForMainFrame ?? true;
          if ((scheme == 'http' || scheme == 'https') && isMain) {
            mainFrameError ??= '${error.type}: ${error.description}';
            if (!loaded.isCompleted) loaded.complete();
          }
        },
        // legado WebViewClient.onReceivedSslError 一律 `proceed()`：书源站点
        // 常见自签/过期证书，后台取数不承担证书校验职责。
        onReceivedServerTrustAuthRequest: (_, challenge) async =>
            ServerTrustAuthResponse(
                action: ServerTrustAuthResponseAction.PROCEED),
        // 渲染进程退出：清理由 finally 负责，这里只标记失败原因。
        onRenderProcessGone: (_, detail) {
          renderGone = true;
          mainFrameError ??=
              'render process gone (didCrash=${detail.didCrash})';
          if (!loaded.isCompleted) loaded.complete();
        },
        // headless 无 UI：站点的 alert/confirm 必须接管，否则阻塞 JS 队列。
        onJsAlert: (controller, request) async =>
            JsAlertResponse(handledByClient: true),
        onJsConfirm: (controller, request) async =>
            JsConfirmResponse(handledByClient: true),
        // headless 没有 UI：站点自己弹的输入框没人点，JS 队列会永久停住，
        // 非桥消息一律接管并取消（页面拿到 null）。桥消息（规则模式宿主回取）
        // 见 [pageHostPrompt]：页面 JS 停在 prompt 上，等宿主做完再 confirm。
        onJsPrompt: (controller, request) async {
          final call = hostCall;
          if (call == null) {
            return JsPromptResponse(handledByClient: true);
          }
          return pageHostPrompt(call, hostState, request.message ?? '');
        },
      );
      await webview.run();
      final c = await created.future.timeout(tuning.loadTimeout);

      if (cookiePairs.isNotEmpty) {
        final uri = Uri.tryParse(startUrl);
        if (uri != null && uri.host.isNotEmpty) {
          for (final p in cookiePairs) {
            try {
              await CookieManager.instance().setCookie(
                url: WebUri('${uri.scheme}://${uri.host}'),
                name: p.$1,
                value: p.$2,
              );
            } catch (_) {}
          }
        }
      }

      if (hasHtml) {
        await c.loadData(
          data: data,
          mimeType: 'text/html',
          encoding: 'utf8',
          baseUrl: WebUri(hasUrl ? startUrl : 'about:blank'),
        );
        if (matchedUrl == null) {
          await Future<void>.delayed(tuning.renderSettle);
        }
      } else {
        if (!directNavigation) {
          await c.loadUrl(
            urlRequest: URLRequest(
              url: WebUri(startUrl),
              headers: requestHeaders.isEmpty ? null : requestHeaders,
            ),
          );
        }
        var loadTimedOut = false;
        await loaded.future.timeout(
          tuning.loadTimeout,
          onTimeout: () => loadTimedOut = true,
        );
        if (loadTimedOut) {
          // 超时即停：不留后台加载/执行脚本的 WebView 句柄（审计 U32）。
          try {
            await c.stopLoading();
          } catch (_) {}
          debugPrint('[书源webView] 加载超时，放弃本次抓取：$startUrl');
          return null;
        }
        if (matchedUrl == null) {
          await Future<void>.delayed(tuning.renderSettle);
        }
      }

      // 任一加载路径在求值前都必须确认渲染进程还活着（审计 §66.3.1）：
      // 崩溃页 / 半截 DOM 不能当成正常结果交给规则层或回灌缓存。
      if (renderGone) {
        debugPrint('[书源webView] 渲染进程退出，放弃本次抓取：$mainFrameError');
        return null;
      }

      String? evaluated;
      if (matchedUrl == null) {
        if (delayMs > 0) {
          await Future<void>.delayed(Duration(milliseconds: delayMs));
        }
        final rawJs = (js ?? '').trim();
        // 规则模式：先装 cache/source/java 别名，再跑规则脚本（legado
        // BackstageWebView 的 `var cache=…,source=…,java=…` 前置同形）。
        final jsCode = (rulePrelude == null || rulePrelude.trim().isEmpty)
            ? rawJs
            : '${rulePrelude.trim()}\n$rawJs';
        if (jsCode.isNotEmpty) {
          // legado：结果为空（或 "null"）时每秒重试，最多 30 次；这里同样
          // 有界重试，并用总预算兜底，避免慢页面把整次抓取拖死。
          // 重试耗尽后按 [ShuyuanWebviewTuning.jsEmptyFallsBackToHtml] 决定
          // 回退 `getHtml()`（默认保留 NexHub 更稳健的回退；置 false 时与
          // 基准一致——空结果即失败）。
          final retryDeadline = DateTime.now().add(tuning.jsRetryBudget);
          var retry = 0;
          while (true) {
            try {
              final r = await c.evaluateJavascript(source: jsCode);
              final normalized = _normalizeJsResult(r);
              // 基准在结果为空或字面量 `null`/`undefined` 时重试：旧实现
              // 只判空串，第一轮就把尚未取到内容的 "null" 当成功交给规则层，
              // 后续重试与 getHtml() 回退都不再触发（审计 §93）。
              if (_hasJsResult(normalized)) {
                evaluated = normalized;
                break;
              }
            } on Object catch (e) {
              debugPrint('[书源webView] js 执行失败(忽略): $e');
            }
            retry++;
            if (retry > tuning.jsRetryMax ||
                !DateTime.now().isBefore(retryDeadline)) {
              break;
            }
            await Future<void>.delayed(_jsRetryInterval);
          }
          if ((evaluated == null || evaluated.isEmpty) &&
              !tuning.jsEmptyFallsBackToHtml) {
            debugPrint('[书源webView] js 执行超时且未回退 getHtml()');
            return null;
          }
          await Future<void>.delayed(tuning.jsSettle);
        }
      }
      // 规则模式的写缓冲：脚本跑完再取一次，避免每步回主 isolate。
      // 嗅探命中（matchedUrl 非空）时基准已回调并 destroy()，不再执行页内
      // 求值——这里同样不该再读写缓冲（多一次求值会与销毁竞态）。
      Map<String, dynamic>? ruleWrites;
      if (matchedUrl == null &&
          rulePrelude != null &&
          rulePrelude.trim().isNotEmpty) {
        try {
          final raw = await c.evaluateJavascript(
              source: 'JSON.stringify(window.__syRuleWrites||null)');
          final text = raw?.toString() ?? '';
          if (text.isNotEmpty && text != 'null') {
            final decoded = jsonDecode(text);
            if (decoded is Map) {
              ruleWrites = Map<String, dynamic>.from(decoded);
            }
          }
        } on Object catch (e) {
          debugPrint('[书源webView] 规则写缓冲读取失败(忽略): $e');
        }
      }
      final pageUrl = (await c.getUrl())?.toString() ?? '';
      final finalUrl = pageUrl.isNotEmpty ? pageUrl : startUrl;
      // 求值期间渲染进程崩溃同样按失败返回（审计 §66.3.1）：否则会拿崩溃前的
      // 半截 DOM 或空串冒充结果，上层当成解析成功、还可能写进回灌缓存。
      if (renderGone) {
        debugPrint('[书源webView] 求值期间渲染进程退出：$mainFrameError');
        return null;
      }
      final out = matchedUrl ??
          ((evaluated != null && evaluated.isNotEmpty)
              ? evaluated
              : await c.getHtml() ?? '');
      final cookieHeaders = await readWebviewCookieHeaders(
        manager: CookieManager.instance(),
        controller: c,
        finalUrl: finalUrl,
        startUrl: startUrl,
      );
      return ShuyuanWebviewResult(
        html: out,
        finalUrl: finalUrl,
        cookieHeaders: cookieHeaders,
        matchedUrl: matchedUrl,
        ruleWrites: ruleWrites,
      );
    } on Object catch (e) {
      debugPrint('[书源webView] 无头取源失败: $e');
      return null;
    } finally {
      try {
        await webview?.dispose();
      } on Object {
        // 释放失败不影响已取到的内容。
      }
    }
  }

  static bool _nonEmpty(String? s) => s != null && s.trim().isNotEmpty;

  /// legado `url.matches(regex.toRegex())`：整串匹配（非子串查找）。
  static bool _fullMatch(String? pattern, String input) {
    if (!_nonEmpty(pattern)) return false;
    try {
      return RegExp('^(?:${pattern!.trim()})\$').hasMatch(input);
    } catch (_) {
      return false;
    }
  }

  static List<(String, String)> _parseCookieHeader(String header) {
    final out = <(String, String)>[];
    for (final part in header.split(';')) {
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final name = part.substring(0, eq).trim();
      final value = part.substring(eq + 1).trim();
      if (name.isNotEmpty) out.add((name, value));
    }
    return out;
  }

  /// 结果是否算「取到了」：空串与 JS 的 `null`/`undefined` 字面量都按未取到
  /// 处理，与基准的重试条件（空或 `"null"`）一致。
  static bool _hasJsResult(String s) {
    if (s.isEmpty) return false;
    final t = s.trim();
    return t != 'null' && t != 'undefined';
  }

  /// 对齐 legado unescapeJson：WebView 的结果在部分平台是 JSON 再编码一层的
  /// 字符串（`"<div>..."`），只在「外层被引号包裹」时按 JSON 规则解一层；
  /// 未包裹的文本原样返回。旧实现无条件全局替换 `\"`/`\n`，会把 JSON 字段
  /// 或 HTML 属性里的合法转义改成裸字符（审计 §93）。
  static String _normalizeJsResult(Object? raw) {
    if (raw == null) return '';
    // getElement/getElements 的 @webjs 结果在部分平台已解码为 Map/List，
    // 统一还原成 JSON 文本供规则层按 legado GSON 语义解析。
    if (raw is Map || raw is List) {
      try {
        return jsonEncode(raw);
      } catch (_) {}
    }
    final s = raw.toString();
    if (s.length < 2 || !s.startsWith('"') || !s.endsWith('"')) return s;
    try {
      final decoded = jsonDecode(s);
      if (decoded is String) return decoded;
    } catch (_) {}
    // 外层是引号但内部不是合法 JSON（脚本手工拼串）：单次遍历解转义，
    // 非法序列保留原文，不再整段字符串替换。
    return _unescapeJsonQuoted(s.substring(1, s.length - 1));
  }

  /// JSON 字符串内部的单次反转义（`\\` 优先于 `\"`，`\uXXXX` 按 4 位十六进制）。
  static String _unescapeJsonQuoted(String inner) {
    final out = StringBuffer();
    for (var i = 0; i < inner.length; i++) {
      final c = inner[i];
      if (c != '\\' || i + 1 >= inner.length) {
        out.write(c);
        continue;
      }
      final n = inner[++i];
      if (n == 'n') {
        out.write('\n');
      } else if (n == 'r') {
        out.write('\r');
      } else if (n == 't') {
        out.write('\t');
      } else if (n == 'b') {
        out.write('\b');
      } else if (n == 'f') {
        out.write('\f');
      } else if (n == '"' || n == '\\' || n == '/') {
        out.write(n);
      } else if (n == 'u' && i + 4 < inner.length) {
        final code = int.tryParse(inner.substring(i + 1, i + 5), radix: 16);
        if (code != null) {
          out.write(String.fromCharCode(code));
          i += 4;
        } else {
          out.write('\\u');
        }
      } else {
        out.write('\\');
        out.write(n);
      }
    }
    return out.toString();
  }

  /// 测试用入口：WebView 结果的归一化口径（`@webjs` 重试与反转义断言）。
  @visibleForTesting
  static String debugNormalizeJsResult(Object? raw) =>
      _normalizeJsResult(raw);

  /// 测试用入口：结果是否会被当作「取到内容」（空 / `null` 会触发重试）。
  @visibleForTesting
  static bool debugHasJsResult(Object? raw) =>
      _hasJsResult(_normalizeJsResult(raw));
}

/// 规则模式宿主回取里跨 prompt 保留的状态：已收到的请求负载与待分发的结果。
class ShuyuanPageHostState {
  String upload = '';
  String result = '';
}
