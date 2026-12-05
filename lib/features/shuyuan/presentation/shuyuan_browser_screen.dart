/// 书源交互式重放的应用内浏览器（startBrowserAwait / 登录 URL）。
///
/// 完成时回传 outerHTML、最终地址与相关域 Cookie；Cookie 只交给调用方
/// 写入 per-source 覆盖层，不直接写全局 HttpFetcher jar。
library;

import 'dart:async';
import 'dart:collection';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';

import '../../../core/models/plugin_config.dart';
import '../../../core/network/runtime/webview_source_network.dart';
import '../../../core/platform/platform_service.dart';
import '../../../core/resolver/resolver_registry.dart';
import '../../../core/scraper/http_fetcher.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/app_log.dart';
import '../analyze/webview_cookie_reader.dart';
import '../analyze/webview_fetcher.dart';

class ShuyuanBrowserOutcome {
  const ShuyuanBrowserOutcome({
    required this.html,
    this.finalUrl = '',
    this.cookieHeaders = const <String, String>{},
  });

  final String html;
  final String finalUrl;

  /// host → `name=value; ...`（只含该域可回放的 Cookie）。
  final Map<String, String> cookieHeaders;
}

class ShuyuanBrowserScreen extends StatefulWidget {
  const ShuyuanBrowserScreen({
    super.key,
    required this.url,
    this.html = '',
    this.title = '',
    this.source,
    this.requestHeaders = const <String, String>{},
  });

  final String url;
  final String html;
  final String title;
  final PluginConfig? source;

  /// 与源请求同一套认证头（源 header + 登录头 + Cookie 覆盖层 + UA）。
  ///
  /// 登录页大多按会话/UA 渲染，缺头时表现为「页面能开、登录后仍拿不到
  /// Cookie」（审计 UN25）；确认后重载也用同一份头。
  final Map<String, String> requestHeaders;

  /// data: URL → 可注入 WebView 的 HTML（WebView2 禁止顶层 data: 导航）。
  static String? dataUrlToHtml(String url) =>
      ShuyuanWebviewFetcher.dataUrlToHtml(url);

  /// 最终地址兜底：注入 HTML 的页面经 `loadData` 落地时，Windows 实现会丢弃
  /// `baseUrl`（`NavigateToString`），`getUrl()` 因此返回 `about:blank`，对
  /// 调用方没有意义。空值或 `about` scheme 时回退到打开的 URL；真实的 http(s)
  /// 跳转地址保持原样。
  static String resolveFinalUrl(String? reported, String requested) {
    final raw = (reported ?? '').trim();
    if (raw.isEmpty) return requested;
    final uri = Uri.tryParse(raw);
    if (uri != null && uri.scheme.toLowerCase() == 'about') return requested;
    return raw;
  }

  @override
  State<ShuyuanBrowserScreen> createState() => _ShuyuanBrowserScreenState();
}

class _ShuyuanBrowserScreenState extends State<ShuyuanBrowserScreen> {
  InAppWebViewController? _controller;
  WebViewEnvironment? _env;
  bool _envReady = false;
  Future<void>? _applyFuture;

  /// legado `SourceLoginViewModel.checkingCookie`：点「完成」后先按初始地址 +
  /// 认证头重载一次，等下一次 pageFinished 才读取 Cookie 收尾。
  bool _checkingCookie = false;
  Timer? _checkTimeout;

  /// 收尾只做一次（pageFinished 与超时兜底可能同时到达）。
  bool _completed = false;

  /// 桥接求值串行队列：页面可能并发发多条 `run`（列表 + 表情 + 回复），
  /// 而源 JS 上下文是每源单例，并发求值会互相覆盖 `java` 变量/重放队列。
  Future<void> _evalQueue = Future<void>.value();

  /// 源内嵌页面的 JS 桥（legado `WebJsExtensions.JS_INJECTION` 等价）。
  ///
  /// 源在正文里放内嵌图标，点击后 `java.showBrowser(url, html, preloadJs)`
  /// 打开自带的 HTML 页面；页面里的 `window.qmRun` / `window.fqRun` / `run`
  /// 必须回到**源 JS 作用域**执行（jsLib 已加载、`java`/`source` 已绑定、
  /// `java.ajax` 走确定性重放）。这里在文档开始时就注入桥，保证页面脚本
  /// 首次 `loadMore()` 就能拿到 `qmRun`（`showBrowser` 的 preload 拼在
  /// HTML 尾部，晚于页面脚本执行，不能只靠它）。
  static const String _sourceBridgeScript = r'''
(function () {
  if (window.__nexhubSourceBridge) return;
  window.__nexhubSourceBridge = true;
  function call(code) {
    var payload = String(code == null ? '' : code);
    // 首选 `prompt` 同步桥：宿主 onJsPrompt 里同步求值并回传，不依赖插件
    // 对 `callHandler` 的分发实现（鸿蒙 ArkWeb 上 callHandler 存在但回调
    // 可能不落到 Dart，页面会永远卡在「正在加载」）。
    if (window.__nexhubPromptBridge) {
      try {
        var r = window.prompt('nexhubEval:' + payload, '');
        return Promise.resolve(r == null ? '' : String(r));
      } catch (e) {}
    }
    if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      try {
        return window.flutter_inappwebview.callHandler('nexhubEval', payload);
      } catch (e2) {}
    }
    return Promise.resolve('');
  }
  // 探测 prompt 桥是否真的被宿主接管（未被接管时浏览器会弹原生输入框，
  // 必须提前排除）。
  try {
    window.__nexhubPromptBridge =
        window.prompt('nexhubProbe', '') === 'nexhub-ok';
  } catch (eProbe) {
    window.__nexhubPromptBridge = false;
  }
  window.run = function (jsCode) { return call(jsCode); };
  window.qmRun = window.run;
  window.fqRun = window.run;
  window.legado = window.run;
  function forward(prefix) {
    if (typeof Proxy !== 'function') return {};
    return new Proxy({}, {
      get: function (target, prop) {
        if (typeof prop !== 'string' || prop === 'then' || prop === 'toJSON') {
          return undefined;
        }
        return function () {
          var args = Array.prototype.slice.call(arguments).map(function (v) {
            return typeof v === 'undefined' ? null : v;
          });
          var payload;
          try { payload = JSON.stringify(args); } catch (e) { payload = '[]'; }
          return call(prefix + '.' + prop + '.apply(null,' + payload + ')');
        };
      },
      set: function () { return true; }
    });
  }
  window.java = window.java || forward('java');
  window.source = window.source || forward('source');
  window.cache = window.cache || forward('cache');
  // 页面侧心跳：把桥/脚本状态写进 document.title，宿主在 onLoadStop 后读取。
  // 这是唯一不依赖 JS 通道的回传方式——prompt/callHandler 都失效时仍能定位
  // 「页面脚本有没有跑、桥有没有定义、有没有 JS 报错」。
  window.__nexhubLastErr = '';
  try {
    window.addEventListener('error', function (e) {
      try {
        window.__nexhubLastErr = String(e.message || e.error || '').slice(0, 80);
      } catch (_) {}
    });
  } catch (eHook) {}
  setTimeout(function () {
    try {
      document.title = 'NX|run:' + (typeof window.run) +
          '|qm:' + (typeof window.qmRun) +
          '|pb:' + (window.__nexhubPromptBridge ? 1 : 0) +
          '|body:' + ((document.body && document.body.innerHTML || '').length) +
          '|err:' + (window.__nexhubLastErr || '-');
    } catch (eTitle) {}
  }, 2500);
})();
''';

  bool get _supported =>
      PlatformService.instance.isAndroid ||
      PlatformService.instance.isIOS ||
      PlatformService.instance.isWindows ||
      PlatformService.instance.isOHOS;

  String? get _inlineHtml {
    final String? raw = widget.html.trim().isNotEmpty
        ? widget.html
        : ShuyuanBrowserScreen.dataUrlToHtml(widget.url);
    if (raw == null || raw.isEmpty) return raw;
    if (!_needsSourceBridge) return raw;
    return _withSourceBridge(raw);
  }

  /// 是否注入源页面桥。
  ///
  /// 只在「渲染源自带的 HTML」（段评/话题页）时注入：普通登录页是真实站点，
  /// 页面可能有自己的 `java`/`run` 全局名，不该被桥覆盖。
  bool get _needsSourceBridge {
    if (widget.source == null) return false;
    if (widget.html.trim().isNotEmpty) return true;
    return ShuyuanBrowserScreen.dataUrlToHtml(widget.url) != null;
  }

  /// 把桥脚本插到文档最前面：`loadData` 注入的页面在部分平台上不执行
  /// `initialUserScripts`，而页面脚本（段评页末尾的 `loadMore()`）在
  /// 解析时就同步调用 `window.qmRun`——只有内联到 `<head>` 才来得及。
  static String _withSourceBridge(String html) {
    const String bridge = '<script>$_sourceBridgeScript</script>';
    final int head = html.toLowerCase().indexOf('<head');
    if (head >= 0) {
      final int end = html.indexOf('>', head);
      if (end > 0) {
        return '${html.substring(0, end + 1)}$bridge${html.substring(end + 1)}';
      }
    }
    return '$bridge$html';
  }

  String get _baseUrl {
    if (widget.url.startsWith('http://') ||
        widget.url.startsWith('https://')) {
      return widget.url;
    }
    return 'about:blank';
  }

  String? get _userAgent {
    try {
      final ua = HttpFetcher.instance.userAgentForUrl(_baseUrl);
      return ua.isEmpty ? null : ua;
    } catch (_) {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    final source = widget.source;
    if (source == null) {
      _env = WebviewSourceNetwork.instance.activeEnvironment;
      _envReady = true;
    } else {
      _applyFuture =
          WebviewSourceNetwork.instance.applyForSource(source).then((_) {
        if (!mounted) return;
        setState(() {
          _env = WebviewSourceNetwork.instance.activeEnvironment;
          _envReady = true;
        });
      });
    }
  }

  @override
  void dispose() {
    _checkTimeout?.cancel();
    if (widget.source != null) {
      final apply = _applyFuture;
      if (apply != null) {
        unawaited(apply.whenComplete(
          () => WebviewSourceNetwork.instance.releaseForSource(),
        ));
      } else {
        unawaited(WebviewSourceNetwork.instance.releaseForSource());
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        // 源自带 HTML 的页面（段评/话题）没有标题参数：显示源名比「登录」准确。
        title: Text(widget.title.trim().isNotEmpty
            ? widget.title
            : (_needsSourceBridge
                ? (widget.source?.name ?? l10n.bookSourceLogin)
                : l10n.bookSourceLogin)),
      ),
      body: !_supported
          ? Center(child: Text(l10n.webViewNotAvailable))
          : !_envReady
              ? const Center(child: CircularProgressIndicator())
              : InAppWebView(
                  webViewEnvironment: _env,
                  initialUserScripts: !_needsSourceBridge
                      ? null
                      : UnmodifiableListView<UserScript>(<UserScript>[
                          UserScript(
                            source: _sourceBridgeScript,
                            injectionTime:
                                UserScriptInjectionTime.AT_DOCUMENT_START,
                          ),
                        ]),
                  initialUrlRequest: URLRequest(
                    url: WebUri(
                        _inlineHtml == null ? widget.url : 'about:blank'),
                    headers: widget.requestHeaders.isEmpty
                        ? null
                        : Map<String, String>.from(widget.requestHeaders),
                  ),
                  initialSettings: InAppWebViewSettings(
                    javaScriptEnabled: true,
                    userAgent: _userAgent,
                    // 可见浏览器与无头取数同口径（legado 登录 WebView 设置）：
                    // 登录页/前端路由把令牌放 localStorage 或第三方 iframe，
                    // 缺 DOM storage 与第三方 Cookie 会表现为「页面能开、
                    // 登录后仍拿不到 Cookie」（审计 UN26）。
                    domStorageEnabled: true,
                    databaseEnabled: true,
                    thirdPartyCookiesEnabled: true,
                    mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
                    useWideViewPort: true,
                    loadWithOverviewMode: true,
                    supportZoom: true,
                    builtInZoomControls: true,
                    // legado `displayZoomControls = false`：支持手势缩放但不显示
                    // 那对 +/− 悬浮按钮。
                    displayZoomControls: false,
                    allowContentAccess: true,
                    allowFileAccess: true,
                  ),
                  onWebViewCreated: (controller) {
                    _controller = controller;
                    _installSourceBridge(controller);
                    final inline = _inlineHtml;
                    if (inline != null) {
                      controller.loadData(
                        data: inline,
                        mimeType: 'text/html',
                        encoding: 'utf8',
                        baseUrl: WebUri(_baseUrl),
                      );
                    }
                  },
                  onJsAlert: (controller, request) async =>
                      JsAlertResponse(handledByClient: true),
                  onJsConfirm: (controller, request) async =>
                      JsConfirmResponse(handledByClient: true),
                  // `prompt` 同步桥：`loadData` 页面拿不到插件的 callHandler 时，
                  // 桥脚本退回 `window.prompt('nexhubEval:<js>')`，这里同步求值
                  // 并回传字符串（页面侧再包成 Promise，语义与 callHandler 一致）。
                  onJsPrompt: (controller, request) async {
                    final String msg = request.message ?? '';
                    if (msg == 'nexhubProbe') {
                      return JsPromptResponse(
                        handledByClient: true,
                        message: 'nexhub-ok',
                      );
                    }
                    const String prefix = 'nexhubEval:';
                    if (!msg.startsWith(prefix)) {
                      return JsPromptResponse(handledByClient: false);
                    }
                    final String out =
                        await _evalInSource(msg.substring(prefix.length));
                    return JsPromptResponse(
                      handledByClient: true,
                      message: out,
                    );
                  },
                  // 源自带页面的 JS 报错（语法错误/取数失败）只出现在控制台，
                  // 不进 AppLog；转存一条便于定位「页面空白」。
                  onConsoleMessage: (controller, message) async {
                    final String text = message.message;
                    if (text.trim().isEmpty) return;
                    AppLog.instance.w('[源页面控制台] ${message.messageLevel}: '
                        '${text.length > 200 ? '${text.substring(0, 200)}…' : text}');
                  },
                  onLoadStop: (controller, url) async {
                    // 部分平台对 `loadData` 不执行 initialUserScripts（文档开始
                    // 注入只在真实导航上生效）：加载完成后再补一次，桥自身有
                    // 幂等标记，重复注入无副作用。
                    if (_needsSourceBridge) {
                      try {
                        await controller.evaluateJavascript(
                            source: _sourceBridgeScript);
                      } catch (_) {}
                      // 桥容器是否就绪是「页面取不到数据」的第一嫌疑：
                      // 没有 `window.flutter_inappwebview` 时 `call()` 只能
                      // 轮询超时返回空串，页面表现为「暂无评论」。
                      try {
                        final Object? probe = await controller
                            .evaluateJavascript(
                                source: 'JSON.stringify({'
                                    'container: typeof window.flutter_inappwebview,'
                                    'callHandler: typeof (window.flutter_inappwebview'
                                    ' && window.flutter_inappwebview.callHandler),'
                                    'run: typeof window.run,'
                                    'qmRun: typeof window.qmRun,'
                                    'fqRun: typeof window.fqRun})');
                        AppLog.instance.i('[源页面桥接] 探针 $probe');
                      } catch (e) {
                        AppLog.instance.w('[源页面桥接] 探针失败: $e');
                      }
                      // 3s 后读页面心跳（桥状态 + body 长度 + JS 报错），
                      // 覆盖「prompt/callHandler 都不通、页面静默空白」的场景。
                      unawaited(Future<void>.delayed(
                        const Duration(seconds: 3),
                        () async {
                          try {
                            final String? title =
                                await controller.getTitle();
                            if (title != null && title.startsWith('NX|')) {
                              AppLog.instance.i('[源页面桥接] 心跳 $title');
                            }
                          } catch (_) {}
                        },
                      ));
                    }
                    // 确认后的重载落地：legado 以下一次 pageFinished 作为
                    // 完成条件（Cookie 已被这次重载刷新）。
                    if (_checkingCookie) await _complete();
                  },
                ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.spaceMd),
          child: FilledButton(
            onPressed: _finish,
            child: Text(l10n.doneButton),
          ),
        ),
      ),
    );
  }

  /// 注册源页面桥接的 Dart 侧处理器（`window.run` → 源 JS 作用域求值）。
  void _installSourceBridge(InAppWebViewController controller) {
    if (!_needsSourceBridge) return;
    try {
      controller.addJavaScriptHandler(
        handlerName: 'nexhubEval',
        callback: (List<dynamic> args) {
          final code = args.isEmpty ? '' : '${args.first ?? ''}';
          return _evalInSource(code);
        },
      );
    } on Object catch (e) {
      // 平台实现不支持 JS handler（部分 OHOS/桌面后端）时退化为「无数据」，
      // 不能因此打不开段评/登录页。
      AppLog.instance.w('[源页面桥接] 注册失败: $e');
      return;
    }
    AppLog.instance.i('[源页面桥接] 已注入 源=${widget.source?.name ?? ''}');
  }

  /// 在源作用域执行页面请求的 JS 片段，返回字符串结果（页面按 JSON 解析）。
  Future<String> _evalInSource(String code) {
    final source = widget.source;
    if (source == null || code.trim().isEmpty) return Future<String>.value('');
    final String brief =
        code.length > 60 ? '${code.substring(0, 60)}…' : code;
    AppLog.instance.i('[源页面桥接] 调用 len=${code.length} $brief');
    final next = _evalQueue.then((_) async {
      try {
        final String out = await ResolverRegistry.instance
            .evalSourceScript(source, code);
        AppLog.instance.i('[源页面桥接] 返回 len=${out.length}');
        return out;
      } on Object catch (e) {
        AppLog.instance.w('[源页面桥接] 求值失败: $e');
        return '';
      }
    });
    // 队列只关心「上一条结束」，失败不阻塞后续请求。
    _evalQueue = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  Future<void> _finish() async {
    if (!_supported) {
      Navigator.of(context).pop();
      return;
    }
    // 登录场景（带源）：先按初始地址 + 认证头重载，等下一次 pageFinished
    // 再收尾——直接读当前页会漏掉站点在重载时才下发的会话 Cookie。
    if (widget.source != null && !_checkingCookie && _canReload) {
      setState(() => _checkingCookie = true);
      // 重载不带旧 Cookie 头：登录期间写下的会话 Cookie 在 WebView 自己的
      // 罐里，继续钉住打开时的覆盖层 Cookie 会把新会话顶掉。其余认证头
      // （源 header/登录头/UA）保持不变。
      final reloadHeaders = <String, String>{
        for (final e in widget.requestHeaders.entries)
          if (e.key.toLowerCase() != 'cookie') e.key: e.value,
      };
      try {
        await _controller?.loadUrl(
          urlRequest: URLRequest(
            url: WebUri(widget.url),
            headers: reloadHeaders.isEmpty ? null : reloadHeaders,
          ),
        );
      } catch (_) {}
      // 兜底：页面迟迟不 finished（或被站点拦住）也要能结束。
      _checkTimeout =
          Timer(const Duration(seconds: 20), () => unawaited(_complete()));
      return;
    }
    await _complete();
  }

  /// 重载后才会用同一地址重开：data:/about 页无意义，注入 HTML 场景保持旧行为。
  bool get _canReload {
    if (_controller == null) return false;
    if (_inlineHtml != null) return false;
    final lower = widget.url.toLowerCase();
    return lower.startsWith('http://') || lower.startsWith('https://');
  }

  Future<void> _complete() async {
    if (_completed || !mounted) return;
    _completed = true;
    _checkTimeout?.cancel();
    final controller = _controller;
    var html = '';
    var finalUrl = widget.url;
    var cookieHeaders = const <String, String>{};
    if (controller != null) {
      try {
        html = await controller.getHtml() ?? '';
      } catch (_) {}
      try {
        finalUrl = ShuyuanBrowserScreen.resolveFinalUrl(
          (await controller.getUrl())?.toString(),
          widget.url,
        );
      } catch (_) {}
      cookieHeaders = await _readCookieHeaders(controller, finalUrl);
    }
    if (!mounted) return;
    Navigator.of(context).pop(ShuyuanBrowserOutcome(
      html: html,
      finalUrl: finalUrl,
      cookieHeaders: cookieHeaders,
    ));
  }

  /// 读取最终页与起始页相关域的 Cookie 头（host → `name=value; ...`）。
  ///
  /// 分层读取（全页地址 → 站点根 → 全量枚举）与去重细节见
  /// [readWebviewCookieHeaders]；与无头取源共用同一实现。只读：返回给调用方，
  /// 不写入任何全局 Cookie jar。
  Future<Map<String, String>> _readCookieHeaders(
    InAppWebViewController controller,
    String finalUrl,
  ) =>
      readWebviewCookieHeaders(
        manager: CookieManager.instance(webViewEnvironment: _env),
        controller: controller,
        finalUrl: finalUrl,
        startUrl: widget.url,
      );
}
