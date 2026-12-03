/// 书源交互式重放的应用内浏览器（startBrowserAwait / 登录 URL）。
///
/// 完成时回传 outerHTML、最终地址与相关域 Cookie；Cookie 只交给调用方
/// 写入 per-source 覆盖层，不直接写全局 HttpFetcher jar。
library;

import 'dart:async';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';

import '../../../core/models/plugin_config.dart';
import '../../../core/network/runtime/webview_source_network.dart';
import '../../../core/platform/platform_service.dart';
import '../../../core/scraper/http_fetcher.dart';
import '../../../core/theme/app_tokens.dart';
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

  bool get _supported =>
      PlatformService.instance.isAndroid ||
      PlatformService.instance.isIOS ||
      PlatformService.instance.isWindows ||
      PlatformService.instance.isOHOS;

  String? get _inlineHtml {
    if (widget.html.trim().isNotEmpty) return widget.html;
    return ShuyuanBrowserScreen.dataUrlToHtml(widget.url);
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
        title: Text(widget.title.trim().isEmpty
            ? l10n.bookSourceLogin
            : widget.title),
      ),
      body: !_supported
          ? Center(child: Text(l10n.webViewNotAvailable))
          : !_envReady
              ? const Center(child: CircularProgressIndicator())
              : InAppWebView(
                  webViewEnvironment: _env,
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
                  onLoadStop: (controller, url) async {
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
