/// 书源交互式重放的应用内浏览器（startBrowserAwait / 登录 URL）。
///
/// 完成时回传 outerHTML、最终地址与相关域 Cookie；Cookie 只交给调用方
/// 写入 per-source 覆盖层，不直接写全局 HttpFetcher jar。
library;

import 'dart:async';
import 'dart:collection';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
// `LayoutMode` 未随主库导出（仅内部注解生成器使用），直接引文件；
// OHOS ArkWeb 没有 useWideViewPort，等价开关是 Web 组件的 layoutMode。
// ignore: implementation_imports, depend_on_referenced_packages
import 'package:flutter_inappwebview_platform_interface/src/types/layout_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';

import '../../../core/models/plugin_config.dart';
import '../../../core/navigation/app_page_route.dart';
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
  /// 打开源自带的 `<useweb>HTML</useweb>` 发现页（整页浏览，非底部面板）。
  ///
  /// 源脚本把整个发现页声明成 HTML 时，该 HTML 作为选项项的 url 字段回传。
  /// 这里剥掉 `<useweb>` 包裹并交给通用源页面浏览器渲染（含 source 桥）。
  static Future<ShuyuanBrowserOutcome?> openUsewebPage(
    BuildContext context, {
    required PluginConfig source,
    required String html,
    String title = '',
  }) {
    final String raw = html.trim();
    final String body = raw.toLowerCase().startsWith('<useweb>')
        ? raw.substring('<useweb>'.length)
        : raw;
    final String page = body.toLowerCase().endsWith('</useweb>')
        ? body.substring(0, body.length - '</useweb>'.length)
        : body;
    return Navigator.of(context).push<ShuyuanBrowserOutcome>(
      AppPageRoute<ShuyuanBrowserOutcome>(
        builder: (_) => ShuyuanBrowserScreen(
          url: source.site.baseUrl,
          html: page,
          title: title,
          source: source,
        ),
      ),
    );
  }

  const ShuyuanBrowserScreen({
    super.key,
    required this.url,
    this.html = '',
    this.title = '',
    this.source,
    this.requestHeaders = const <String, String>{},
    this.embedded = false,
  });

  final String url;
  final String html;
  final String title;
  final PluginConfig? source;

  /// true = 作为底部面板内容（阅读器内弹段评页），不渲染整页 Scaffold/AppBar。
  final bool embedded;

  /// 与源请求同一套认证头（源 header + 登录头 + Cookie 覆盖层 + UA）。
  ///
  /// 登录页大多按会话/UA 渲染，缺头时表现为「页面能开、登录后仍拿不到
  /// Cookie」（审计 UN25）；确认后重载也用同一份头。
  final Map<String, String> requestHeaders;

  /// data: URL → 可注入 WebView 的 HTML（WebView2 禁止顶层 data: 导航）。
  static String? dataUrlToHtml(String url) =>
      ShuyuanWebviewFetcher.dataUrlToHtml(url);

  /// 注入用桥脚本（先声明本平台有没有 prompt 通道，再跑桥本体）。
  static String bridgeScript({required bool promptChannel}) =>
      _ShuyuanBrowserScreenState.bridgeScript(promptChannel: promptChannel);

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

  /// 面板尺寸只记一次（embedded 面板 build 会随 setState 重跑）。
  bool _loggedPanelSize = false;

  /// 页面已销毁：面板下滑关闭时可能还有 prompt 求值在途，回调里访问
  /// controller/求值结果会触发平台通道异常（表现为「加载崩溃」）。
  bool _disposed = false;

  /// 桥接求值串行队列：页面可能并发发多条 `run`（列表 + 表情 + 回复），
  /// 而源 JS 上下文是每源单例，并发求值会互相覆盖 `java` 变量/重放队列。
  Future<void> _evalQueue = Future<void>.value();

  /// 分块回传的单段字符数（prompt 单条消息有长度上限，整段 JSON 会被截断）。
  static const int _promptChunk = 1500;

  /// 最近一次求值结果：`nexhubEvalLen` 求值后缓存，`nexhubEvalPart:i` 分段取。
  String _pendingPromptResult = '';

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
  // 注入 HTML 以 `data:` 文档加载，来源是「不透明来源」，ArkWeb 会拒绝
  // `localStorage`/`sessionStorage`（SecurityError）。源筛选页
  // 读 localStorage 决定主题，异常会打断后续渲染 → 选项框空白。这里先
  // 探测可用性，不可用就换成内存实现（语义等价，仅本页生命周期内有效）。
  function memStore() {
    var m = {};
    return {
      getItem: function (k) {
        k = String(k);
        return Object.prototype.hasOwnProperty.call(m, k) ? m[k] : null;
      },
      setItem: function (k, v) { m[String(k)] = String(v); },
      removeItem: function (k) { delete m[String(k)]; },
      clear: function () { m = {}; },
      key: function (i) {
        var ks = Object.keys(m);
        return i >= 0 && i < ks.length ? ks[i] : null;
      },
      get length() { return Object.keys(m).length; }
    };
  }
  function patchStorage(name) {
    var usable = false;
    try {
      var s = window[name];
      s.setItem('__nexhub_probe', '1');
      s.removeItem('__nexhub_probe');
      usable = true;
    } catch (e) {}
    if (usable) return;
    var fallback = memStore();
    try { delete window[name]; } catch (e2) {}
    try {
      Object.defineProperty(window, name, {
        configurable: true,
        get: function () { return fallback; }
      });
    } catch (e3) {
      try { window[name] = fallback; } catch (e4) {}
    }
  }
  patchStorage('localStorage');
  patchStorage('sessionStorage');
  function call(code) {
    var payload = String(code == null ? '' : code);
    // 首选 `prompt` 同步桥：宿主 onJsPrompt 里同步求值并回传，不依赖插件
    // 对 `callHandler` 的分发实现（鸿蒙 ArkWeb 上 callHandler 存在但回调
    // 可能不落到 Dart，页面会永远卡在「正在加载」）。
    if (window.__nexhubPromptBridge) {
      try {
        // 分块回传：ArkWeb 的 prompt 回传（handlePromptConfirm）对单条消息
        // 有长度上限，段评 JSON 动辄 8k+ 字符，整条回传会被截断 → 页面
        // JSON.parse 失败。先问长度，再按固定块大小逐段取，页面侧拼回。
        var total = parseInt(window.prompt('nexhubEvalLen:' + payload, ''), 10);
        if (isNaN(total) || total < 0) total = 0;
        var chunk = 1500;
        var parts = [];
        for (var i = 0; i * chunk < total; i++) {
          var part = window.prompt('nexhubEvalPart:' + i + ':' + payload, '');
          parts.push(part == null ? '' : String(part));
        }
        return Promise.resolve(parts.join(''));
      } catch (e) {}
    }
    if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      try {
        return window.flutter_inappwebview.callHandler('nexhubEval', payload);
      } catch (e2) {}
    }
    return Promise.resolve('');
  }
  // 探测 prompt 桥是否真的被宿主接管。宿主声明本平台没有 JS 对话框通道时
  // 不能发探测：没人接管的 prompt 会弹浏览器的原生输入框。
  try {
    window.__nexhubPromptBridge = window.__nexhubPromptChannel === true &&
        window.prompt('nexhubProbe', '') === 'nexhub-ok';
  } catch (eProbe) {
    window.__nexhubPromptBridge = false;
  }
  window.run = function (jsCode) { return call(jsCode); };
  window.qmRun = window.run;
  window.fqRun = window.run;
  window.legado = window.run;
  function forward(prefix) {
    if (typeof Proxy === 'function') {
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
    // 没有 Proxy 的老引擎：至少把常用方法名给出（返回空串），免得页面脚本
    // 因为「source.getVariable is not a function」直接抛错、整页白掉。
    var names = prefix === 'source'
        ? ['getKey', 'getName', 'getTag', 'getVariable', 'setVariable',
           'putVariable', 'get', 'put', 'getLoginInfo', 'refreshExplore',
           'refreshJSLib', 'putConcurrent']
        : (prefix === 'cache'
            ? ['get', 'put', 'remove', 'delete']
            : ['ajax', 'get', 'post', 'connect', 'log', 'toast', 'longToast',
               'base64Encode', 'base64Decode', 'md5Encode', 'md5Encode16']);
    var stub = {};
    for (var i = 0; i < names.length; i++) {
      stub[names[i]] = function () { return ''; };
    }
    return stub;
  }
  // 先落一份「一定存在」的桩：页面脚本常在解析阶段就同步调用
  // `source.getVariable(...)` / `java.xxx(...)`，桥本体（Proxy / prompt 探测）
  // 任一环节抛错都会让这些名字变成 undefined → 页面直接
  // `ReferenceError: 'source' is not defined`。桩先占位，桥能装则升级。
  function stub(prefix) {
    var names = prefix === 'source'
        ? ['getKey', 'getName', 'getTag', 'getVariable', 'setVariable',
           'putVariable', 'get', 'put', 'getLoginInfo', 'refreshExplore',
           'refreshJSLib']
        : (prefix === 'cache'
            ? ['get', 'put', 'remove', 'delete']
            : ['ajax', 'get', 'post', 'connect', 'log', 'toast', 'longToast',
               'base64Encode', 'base64Decode', 'md5Encode', 'md5Encode16']);
    var o = {};
    for (var i = 0; i < names.length; i++) {
      o[names[i]] = function () { return ''; };
    }
    return o;
  }
  var __syStubs = {
    source: stub('source'),
    java: stub('java'),
    cache: stub('cache')
  };
  var prefixes = ['java', 'source', 'cache'];
  for (var p = 0; p < prefixes.length; p++) {
    var name = prefixes[p];
    if (window[name]) continue;
    var value = __syStubs[name];
    try {
      if (typeof Proxy === 'function') value = forward(name);
    } catch (eBridge) {
      value = __syStubs[name];
    }
    window[name] = value || __syStubs[name];
  }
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

  /// 注入用桥脚本：先声明本平台有没有 JS 对话框通道，再跑桥本体（桥靠它
  /// 决定要不要发 prompt 探测）。
  static String bridgeScript({required bool promptChannel}) =>
      'window.__nexhubPromptChannel = ${promptChannel ? 'true' : 'false'};\n'
      '$_sourceBridgeScript';

  /// 平台原生层是否接了 JS 对话框通道（`onJsPrompt`）。Android / iOS /
  /// macOS / 鸿蒙有；Windows 插件只在 Dart 侧收回调、原生从不调用，探测
  /// 本身会弹出 WebView2 的默认输入框，只能走 callHandler。
  static bool get _promptChannelSupported =>
      PlatformService.instance.isAndroid ||
      PlatformService.instance.isIOS ||
      PlatformService.instance.isMacOS ||
      PlatformService.instance.isOHOS;

  static String get _bridgeScript =>
      bridgeScript(promptChannel: _promptChannelSupported);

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
    return _withSourceBridge(raw, baseHref: widget.url);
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
  static String _withSourceBridge(String html, {String baseHref = ''}) {
    final String bridge = '<script>$_bridgeScript</script>';
    // 用 `<base>` 承载相对地址基准，`loadData` 的 baseUrl 就能固定为
    // about:blank——否则 ArkWeb 会把 baseUrl 当成真实历史地址先导航一次
    // （真实基址 404 白屏闪一下，看起来像「加载崩溃」）。
    final String base = (baseHref.startsWith('http://') ||
            baseHref.startsWith('https://'))
        ? '<base href="${baseHref.replaceAll('"', '&quot;')}">'
        : '';
    final String inject = '$base$bridge';
    final int head = html.toLowerCase().indexOf('<head');
    if (head >= 0) {
      final int end = html.indexOf('>', head);
      if (end > 0) {
        return '${html.substring(0, end + 1)}$inject${html.substring(end + 1)}';
      }
    }
    return '$inject$html';
  }

  String get _baseUrl {
    if (widget.url.startsWith('http://') ||
        widget.url.startsWith('https://')) {
      return widget.url;
    }
    return 'about:blank';
  }

  /// 桌面形态（Windows / macOS / Linux / 鸿蒙 PC）。
  ///
  /// 视口与 UA 都按它分流：手机/平板锁设备宽度 + 系统移动 UA；桌面形态才
  /// 允许 980px 宽布局 + 桌面 UA。**不能**直接套抓取层的指纹——那三套 UA
  /// 全是 Windows/macOS 桌面串，手机上的 WebView 会被渲染成桌面版。
  bool get _desktopForm => PlatformService.instance.isDesktopForm;

  String? get _userAgent {
    // 源显式声明的 UA 优先（登录态/Cookie 绑定），与 legado 一致。
    for (final MapEntry<String, String> e in widget.requestHeaders.entries) {
      if (e.key.toLowerCase() == 'user-agent' && e.value.trim().isNotEmpty) {
        return e.value.trim();
      }
    }
    // 移动端交给 WebView 默认 UA（系统移动串），不要用抓取层的桌面指纹。
    if (!_desktopForm) return null;
    try {
      final String ua = HttpFetcher.instance.userAgentForUrl(_baseUrl);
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
    _disposed = true;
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
    final Widget body = !_supported
          ? Center(child: Text(l10n.webViewNotAvailable))
          : !_envReady
              ? const Center(child: CircularProgressIndicator())
              : InAppWebView(
                  webViewEnvironment: _env,
                  initialUserScripts: !_needsSourceBridge
                      ? null
                      : UnmodifiableListView<UserScript>(<UserScript>[
                          UserScript(
                            source: _bridgeScript,
                            injectionTime:
                                UserScriptInjectionTime.AT_DOCUMENT_START,
                          ),
                        ]),
                  // 源自带的 HTML（段评页 / 发现筛选页）在创建时一次加载。旧实现
                  // 先请求 about:blank、再在 onWebViewCreated 里 loadData：两次
                  // 导航抢先后，移动端上晚到的空白页会盖掉 HTML（页面心跳
                  // body:0——桥在、页面脚本一个都没跑）。
                  initialData: _inlineHtml == null
                      ? null
                      : InAppWebViewInitialData(
                          data: _inlineHtml!,
                          baseUrl: WebUri(_baseUrl),
                        ),
                  initialUrlRequest: _inlineHtml != null
                      ? null
                      : URLRequest(
                          url: WebUri(widget.url),
                          headers: widget.requestHeaders.isEmpty
                              ? null
                              : Map<String, String>.from(
                                  widget.requestHeaders),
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
                    // 按设备形态分流（对照 legado `BottomWebViewDialog`）：
                    // 手机/平板锁设备宽度（页面 `width=device-width` 生效，
                    // 不会被排成 980px 桌面版）；桌面形态才启用宽视口 + 概览。
                    useWideViewPort: _desktopForm,
                    loadWithOverviewMode: _desktopForm,
                    // ArkWeb 没有 useWideViewPort，布局宽度由 layoutMode 决定。
                    // FIT_CONTENT 的真实语义是「Web 组件尺寸跟随网页内容的渲染
                    // 宽高」——壳页面没写死宽度时内容按默认 980px 桌面宽排版，
                    // 视口不再等于组件宽度（meta viewport 失效），段评/筛选页
                    // 会排成桌面版并在面板里被裁剪、触摸映射错位。NONE 才是
                    // 「组件自身宽高 = 页面视口」，与 Android
                    // useWideViewPort=false 同口径。
                    layoutMode: LayoutMode.NONE,
                    textZoom: 100,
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
                    // 形态与 UA 决定「ArkWeb 要不要认页面 viewport 声明」，
                    // 排查「页面被排成桌面版」时先看这两个值。
                    final String ua = _userAgent ?? '(default)';
                    AppLog.instance.i('[源页面桥接] 载入 url=${widget.url} '
                        'html=${widget.html.length} inline=${inline?.length ?? -1} '
                        'desktop=$_desktopForm '
                        'ua=${ua.length > 120 ? '${ua.substring(0, 120)}…' : ua} '
                        'head=${(inline ?? '').length > 80 ? inline!.substring(0, 80) : (inline ?? '')}');
                  },
                  onJsAlert: (controller, request) async =>
                      JsAlertResponse(handledByClient: true),
                  onJsConfirm: (controller, request) async =>
                      JsConfirmResponse(handledByClient: true),
                  // `prompt` 同步桥：桥脚本优先走它（不依赖插件对 callHandler
                  // 的分发），这里同步求值并回传字符串（页面侧再包成 Promise，
                  // 语义与 callHandler 一致）。
                  onJsPrompt: (controller, request) async {
                    if (_disposed) {
                      return JsPromptResponse(
                        handledByClient: true,
                        action: JsPromptResponseAction.CONFIRM,
                        value: '',
                      );
                    }
                    final String msg = request.message ?? '';
                    if (msg == 'nexhubProbe') {
                      return JsPromptResponse(
                        handledByClient: true,
                        action: JsPromptResponseAction.CONFIRM,
                        value: 'nexhub-ok',
                      );
                    }
                    // 分块回传协议：Len → 求值并缓存全文；Part:i → 取第 i 段。
                    // 单条 prompt 回传有长度上限，整段 JSON 会被截断。
                    const String lenPrefix = 'nexhubEvalLen:';
                    if (msg.startsWith(lenPrefix)) {
                      _pendingPromptResult =
                          await _evalInSource(msg.substring(lenPrefix.length));
                      return JsPromptResponse(
                        handledByClient: true,
                        action: JsPromptResponseAction.CONFIRM,
                        value: '${_pendingPromptResult.length}',
                      );
                    }
                    const String partPrefix = 'nexhubEvalPart:';
                    if (msg.startsWith(partPrefix)) {
                      final String rest = msg.substring(partPrefix.length);
                      final int sep = rest.indexOf(':');
                      final int index =
                          sep > 0 ? (int.tryParse(rest.substring(0, sep)) ?? 0) : 0;
                      final int total = _pendingPromptResult.length;
                      final int start = index * _promptChunk;
                      var end = start + _promptChunk;
                      if (end > total) end = total;
                      final String part =
                          start >= 0 && start < total
                              ? _pendingPromptResult.substring(start, end)
                              : '';
                      return JsPromptResponse(
                        handledByClient: true,
                        action: JsPromptResponseAction.CONFIRM,
                        value: part,
                      );
                    }
                    const String prefix = 'nexhubEval:';
                    if (!msg.startsWith(prefix)) {
                      return JsPromptResponse(handledByClient: false);
                    }
                    final String out =
                        await _evalInSource(msg.substring(prefix.length));
                    // 插件语义：回给页面 `window.prompt()` 的是 `value`，且
                    // `action` 缺省为 CANCEL——不显式 CONFIRM 时原生侧调用
                    // cancel()，页面永远拿到 null（探测恒失败、求值恒空串）。
                    return JsPromptResponse(
                      handledByClient: true,
                      action: JsPromptResponseAction.CONFIRM,
                      value: out,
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
                            source: _bridgeScript);
                      } catch (_) {}
                      // 桥容器是否就绪是「页面取不到数据」的第一嫌疑：
                      // 没有 `window.flutter_inappwebview` 时 `call()` 只能
                      // 轮询超时返回空串，页面表现为「暂无评论」。
                      // 视口字段用于定位「页面被排成桌面版」：vw 是页面逻辑
                      // 宽度（≈组件宽才说明 meta viewport 生效），dpr 是像素
                      // 比，mq6 是紧凑断点是否命中，ua 里的 ArkWeb/Mobile 可
                      // 判断内核与设备形态。
                      try {
                        final Object? probe = await controller
                            .evaluateJavascript(
                                source: 'JSON.stringify({'
                                    'container: typeof window.flutter_inappwebview,'
                                    'callHandler: typeof (window.flutter_inappwebview'
                                    ' && window.flutter_inappwebview.callHandler),'
                                    'run: typeof window.run,'
                                    'qmRun: typeof window.qmRun,'
                                    'fqRun: typeof window.fqRun,'
                                    'vw: window.innerWidth,'
                                    'vh: window.innerHeight,'
                                    'cw: document.documentElement.clientWidth,'
                                    'dpr: window.devicePixelRatio,'
                                    'mq6: window.matchMedia'
                                    '("(max-width:620px)").matches,'
                                    'ua: navigator.userAgent})');
                        AppLog.instance.i('[源页面桥接] 探针 $probe url=$url');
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
                );

    if (widget.embedded) {
      // 面板逻辑尺寸决定 WebView 可用宽度，是「页面排成桌面版」的另一半
      // 证据：宽度正常但页面视口仍 980，说明 viewport 声明没被内核采纳。
      if (!_loggedPanelSize) {
        _loggedPanelSize = true;
        final Size panel = MediaQuery.sizeOf(context);
        AppLog.instance.i('[源页面面板] 逻辑尺寸 '
            '${panel.width.toStringAsFixed(1)}x${panel.height.toStringAsFixed(1)} '
            'dpr=${MediaQuery.devicePixelRatioOf(context).toStringAsFixed(2)}');
      }
      // legado `BottomWebViewDialog`：段评/话题页在阅读器内以底部面板弹出，
      // 不跳整页路由。面板内只留拖拽条 + 标题，关闭靠下滑/点遮罩。
      // 背景用 MD3 `surfaceContainerLow`（BottomSheet 默认容器色），与
      // 页面自带的浅色底、标题栏形成正确的层次；旧值 surface 与页面底色
      // 过近，看起来像「一整块没有边界的网页」。
      return Material(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        child: Column(
          children: <Widget>[
            _buildSheetHeader(context, l10n),
            Expanded(child: body),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        // 源自带 HTML 的页面（段评/话题）没有标题参数：显示源名比「登录」准确。
        title: Text(widget.title.trim().isNotEmpty
            ? widget.title
            : (_needsSourceBridge
                ? (widget.source?.name ?? l10n.bookSourceLogin)
                : l10n.bookSourceLogin)),
      ),
      body: body,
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

  /// 底部面板头部：拖拽条 + 标题（+ 关闭）。对齐 legado `BottomWebViewDialog`
  /// 的 `isHideable` 观感，不占整页 AppBar。
  Widget _buildSheetHeader(BuildContext context, AppLocalizations l10n) {
    final String title = widget.title.trim().isNotEmpty
        ? widget.title
        : (widget.source?.name ?? l10n.bookSourceLogin);
    return SafeArea(
      bottom: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const SizedBox(height: AppTokens.spaceSm),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.outlineVariant,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
                AppTokens.spaceLg, AppTokens.spaceSm, AppTokens.spaceSm, 0),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ],
            ),
          ),
        ],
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
    if (_disposed || source == null || code.trim().isEmpty) {
      return Future<String>.value('');
    }
    final String brief =
        code.length > 60 ? '${code.substring(0, 60)}…' : code;
    AppLog.instance.i('[源页面桥接] 调用 len=${code.length} $brief');
    final next = _evalQueue.then((_) async {
      if (_disposed) return '';
      try {
        final String out = await ResolverRegistry.instance
            .evalSourceScript(source, code);
        final String head =
            out.length > 200 ? '${out.substring(0, 200)}…' : out;
        AppLog.instance.i('[源页面桥接] 返回 len=${out.length} head=$head');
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
