/// 交互动作的宿主抽象与确定性 settle。
///
/// JS 侧首轮只登记 op；这里弹 UI、等待用户完成，把结果写入 per-source
/// 缓存，下一轮重放脚本即可命中。等待时长单独回传，供编排层延长预算。
library;

import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/plugin_config.dart';
import '../../../core/navigation/app_navigator.dart';
import '../../../core/navigation/app_page_route.dart';
import '../../../core/scraper/http_fetcher.dart';
import '../analyze/analyze_url.dart';
import '../analyze/source_context.dart';
import '../model/book_source.dart';
import 'shuyuan_browser_screen.dart';
import 'shuyuan_verification_code_screen.dart';

abstract class ShuyuanInteractiveHost {
  Future<ShuyuanBrowserOutcome?> openBrowser({
    required String url,
    required String title,
    required bool refetchAfterSuccess,
    String html = '',
    String options = '',
    PluginConfig? source,
  });

  Future<String?> getVerificationCode(
    String imageUrl, {
    String? title,
    Map<String, String> headers = const <String, String>{},
  });
}

class _DefaultShuyuanInteractiveHost implements ShuyuanInteractiveHost {
  const _DefaultShuyuanInteractiveHost();

  /// 组装可见浏览器的认证头；无源/无上下文时返回空表（浏览器仍可打开）。
  static Map<String, String> _authHeadersFor(
    PluginConfig? source,
    String url,
  ) {
    if (source == null) return const <String, String>{};
    final ctx = ShuyuanSourceContext.current;
    if (ctx == null) return const <String, String>{};
    final xiaoshuo = source.selectors?['xiaoshuo'];
    if (xiaoshuo is! Map) return const <String, String>{};
    try {
      final bookSource = XiaoshuoBookSource.fromJson(
        Map<String, dynamic>.from(xiaoshuo),
      );
      return AnalyzeUrl.buildAuthHeaders(
        url: url,
        source: bookSource,
        ctx: ctx,
      );
    } catch (_) {
      return const <String, String>{};
    }
  }

  /// 解析 `showBrowser` 第 4 参数（legado `BottomWebViewDialog` 选项 JSON）
  /// 里的面板高度比例。`heightPercentage` ∈ (0,1] 直接采用；>1 视为百分数
  /// （/100）；缺失或越界回退 0.88。其余选项（isHideable / dismissOnTouchOutside
  /// 等）面板行为已覆盖，不解析。
  static double _panelHeightFraction(String options) {
    const double fallback = 0.88;
    final String raw = options.trim();
    if (raw.isEmpty) return fallback;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) return fallback;
      final String v = '${decoded['heightPercentage'] ?? ''}'.trim();
      if (v.isEmpty) return fallback;
      final double? hv = double.tryParse(v.replaceAll(RegExp(r'[^\d.]'), ''));
      if (hv == null || hv <= 0) return fallback;
      final double pct = hv > 1 ? hv / 100 : hv;
      if (pct <= 0.1 || pct > 1) return fallback;
      return pct;
    } catch (_) {
      return fallback;
    }
  }

  /// 解析面板顶部圆角（legado `expandedCornersRadius`）。缺省 16，上限 50；
  /// 与底部面板的圆角观感（MD3 `BottomSheet` large shape）保持一致。
  static double _panelCornerRadius(String options) {
    const double fallback = 16;
    final String raw = options.trim();
    if (raw.isEmpty) return fallback;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) return fallback;
      final String v = '${decoded['expandedCornersRadius'] ?? ''}'.trim();
      if (v.isEmpty) return fallback;
      final double? rv = double.tryParse(v.replaceAll(RegExp(r'[^\d.]'), ''));
      if (rv == null || rv < 0) return fallback;
      return rv > 50 ? 50 : rv;
    } catch (_) {
      return fallback;
    }
  }

  @override
  Future<ShuyuanBrowserOutcome?> openBrowser({
    required String url,
    required String title,
    required bool refetchAfterSuccess,
    String html = '',
    String options = '',
    PluginConfig? source,
  }) async {
    final navigator = AppNavigator.navigator;
    if (navigator == null) return null;
    // 可见浏览器与源请求共用认证上下文（源 header + 登录头 + Cookie 覆盖层 +
    // UA）：验证页/登录页按会话渲染，缺头时表现为「验证通过但请求仍是未登录
    // 状态」（审计 UN25）。
    final headers = _authHeadersFor(source, url);
    // legado `java.showBrowser(url, html, …)` 用 `BottomWebViewDialog`：源自带
    // 页面（段评/话题）在**当前阅读器内**以底部面板弹出，不跳整页。只有登录
    // /验证这类真实站点页面才走整页路由（需要 AppBar 与「完成」按钮收 Cookie）。
    if (html.trim().isNotEmpty) {
      // 书源可用第 4 参数声明面板高度比例（legado `heightPercentage`）：
      // 部分源筛选弹窗声明 0.6、段评声明 0.88。不声明或越界时回退 0.88。
      final double heightFraction = _panelHeightFraction(options);
      // 顶部圆角同样读源声明（legado `expandedCornersRadius`）。
      final double cornerRadius = _panelCornerRadius(options);
      final BuildContext sheetContext = navigator.context;
      return showModalBottomSheet<ShuyuanBrowserOutcome>(
        context: sheetContext,
        isScrollControlled: true,
        useSafeArea: true,
        // 面板内是网页，垂直拖动必须交给 WebView 滚动；`enableDrag: true`
        // 会把下滑手势截走，表现为「页面无法翻动」。关闭走标题栏按钮/遮罩。
        enableDrag: false,
        backgroundColor: Colors.transparent,
        barrierColor: Colors.black54,
        builder: (BuildContext ctx) {
          final double height = MediaQuery.sizeOf(ctx).height * heightFraction;
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: height),
            child: ClipRRect(
              borderRadius: BorderRadius.vertical(
                top: Radius.circular(cornerRadius),
              ),
              child: ShuyuanBrowserScreen(
                url: url,
                html: html,
                title: title,
                source: source,
                requestHeaders: headers,
                embedded: true,
              ),
            ),
          );
        },
      );
    }
    return navigator.push<ShuyuanBrowserOutcome>(
      AppPageRoute<ShuyuanBrowserOutcome>(
        builder: (_) => ShuyuanBrowserScreen(
          url: url,
          html: html,
          title: title,
          source: source,
          requestHeaders: headers,
        ),
      ),
    );
  }

  @override
  Future<String?> getVerificationCode(
    String imageUrl, {
    String? title,
    Map<String, String> headers = const <String, String>{},
  }) async {
    final navigator = AppNavigator.navigator;
    final context = navigator?.overlay?.context ?? navigator?.context;
    if (context == null) return null;
    return ShuyuanVerificationCodeScreen.show(
      context,
      imageUrl: imageUrl,
      title: title,
      imageHeaders: headers,
    );
  }
}

const ShuyuanInteractiveHost defaultShuyuanInteractiveHost =
    _DefaultShuyuanInteractiveHost();

ShuyuanInteractiveHost shuyuanInteractiveHost = defaultShuyuanInteractiveHost;

String shuyuanBrowserOpenKey(String url, String title, String html) =>
    '$url\u0001$title\u0001$html';

/// 取走脚本登记的界面跳转请求并清空队列（`java.open` / `java.searchBook`）。
///
/// `searchBook` 归一成 `open(search)` 形态：`title` 为关键字，`url` 为原始
/// 搜索范围串（`书源名::bookSourceUrl`），由回调宿主解析成搜索页的源范围。
/// 调用方在求值结束、界面动作落地之前调用，避免上一轮的请求迟到重放。
List<Map<String, String>> takeSourceOpenRequests(ShuyuanSourceContext ctx) {
  final out = <Map<String, String>>[
    ...ctx.openRequests,
    for (final r in ctx.searchRequests)
      <String, String>{
        'name': 'search',
        'url': r['title'] ?? '',
        'title': r['key'] ?? '',
        'origin': '',
      },
  ];
  ctx
    ..openRequests.clear()
    ..searchRequests.clear();
  return out;
}

bool hasPendingInteractive(
  ShuyuanSourceContext ctx, {
  bool includeOpenBrowsers = true,
}) {
  if (ctx.browserAwaitPending.isNotEmpty) return true;
  if (ctx.verificationPending.isNotEmpty) return true;
  if (!includeOpenBrowsers) return false;
  for (final open in ctx.kindBrowserOpens) {
    final key = shuyuanBrowserOpenKey(
      open['url'] ?? '',
      open['title'] ?? '',
      open['html'] ?? '',
    );
    if (!ctx.browserOpened.contains(key)) return true;
  }
  return false;
}

class ShuyuanInteractiveSettleResult {
  const ShuyuanInteractiveSettleResult(this.fetched, this.waited);

  final int fetched;
  final Duration waited;
}

/// 处理单个 `startBrowserAwait` 待办：打开浏览器 → 回灌 Cookie → 可选重取 →
/// 写缓存。返回本次完成数（成功即 1）；取消/网络异常直接上抛。
Future<int> _settleBrowserAwait(
  ShuyuanSourceContext ctx,
  String key,
  XiaoshuoBookSource bookSource,
  PluginConfig pluginSource,
) async {
  final args = ctx.browserAwaitArgs[key] ?? const <String>[];
  final url = args.isNotEmpty ? args[0] : '';
  final title = args.length > 1 ? args[1] : '';
  final refetch = args.length > 2 ? args[2] != '0' : true;
  final html = args.length > 3 ? args[3] : '';
  final outcome = await shuyuanInteractiveHost.openBrowser(
    url: url,
    title: title,
    refetchAfterSuccess: refetch,
    html: html,
    source: pluginSource,
  );
  if (outcome == null) {
    // 用户取消/浏览器没有返回：基准按「验证结果为空」失败，不写成功缓存。
    // 旧实现写 body='' code=0 继续重放，脚本会把空响应当成成功响应解析
    // （整章空正文且无提示，审计 U32/U29-20）。
    throw Exception('浏览器未返回结果（已取消）：$url');
  }
  var body = '';
  var code = 0;
  var finalUrl = url;
  var responseHeaders = const <String, String>{};
  for (final e in outcome.cookieHeaders.entries) {
    ctx.syncCookies(e.key, e.value);
  }
  if (refetch && url.isNotEmpty) {
    final analyze = AnalyzeUrl(
      url: url,
      baseUrl: pluginSource.site.baseUrl,
      source: bookSource,
    );
    // legado `JsExtensions.startBrowserAwait`：重取走真实请求，异常
    // （验证/网络）直接上抛——把失败吞成 code=0 会让脚本把「没拿到」
    // 当成成功响应继续解析，最终表现为整章空正文且无任何提示。
    body = await analyze.getStrResponse().timeout(const Duration(seconds: 45));
    code = analyze.lastStatusCode ?? 200;
    finalUrl = analyze.lastFinalUrl ?? url;
    final headers = analyze.lastResponseHeaders;
    if (headers != null) {
      responseHeaders = <String, String>{
        for (final e in headers.entries)
          if (e.value.isNotEmpty) e.key: e.value.last,
      };
    }
  } else {
    body = outcome.html;
    finalUrl = outcome.finalUrl.isEmpty ? url : outcome.finalUrl;
    code = body.isEmpty ? 0 : 200;
  }
  ctx.browserAwaitCache[key] = jsonEncode(<String, dynamic>{
    'body': body,
    'code': code,
    'url': finalUrl,
    'headers': responseHeaders,
  });
  return 1;
}

Future<ShuyuanInteractiveSettleResult> settleShuyuanInteractive(
  ShuyuanSourceContext ctx,
  XiaoshuoBookSource bookSource, {
  required PluginConfig pluginSource,
  bool openBrowsers = false,
  Set<String>? onlyKeys,
}) async {
  final started = DateTime.now();
  var fetched = 0;

  // [onlyKeys] 非空时只处理这一段（分段结算），其余留在队列给其它段。
  //
  // 逐个处理：成功/失败只移除**本键**，未处理的键留在队列——旧实现在循环前
  // 整批清空，同批多个验证码/浏览器等待时第一个失败就把后面的待办一起吞掉，
  // 重放轮再也不知道还有这些键（审计 §83）。
  final awaitKeys = ctx.browserAwaitPending
      .where((k) => onlyKeys == null || onlyKeys.contains(k))
      .toList();
  for (final key in awaitKeys) {
    try {
      fetched += await _settleBrowserAwait(
        ctx,
        key,
        bookSource,
        pluginSource,
      );
    } finally {
      ctx.browserAwaitPending.remove(key);
    }
  }

  if (openBrowsers && onlyKeys == null) {
    final opens = List<Map<String, String>>.from(ctx.kindBrowserOpens);
    ctx.kindBrowserOpens.clear();
    for (final open in opens) {
      final url = open['url'] ?? '';
      final title = open['title'] ?? '';
      final html = open['html'] ?? '';
      final key = shuyuanBrowserOpenKey(url, title, html);
      if (!ctx.browserOpened.add(key)) continue;
      final outcome = await shuyuanInteractiveHost.openBrowser(
        url: url,
        title: title,
        refetchAfterSuccess: false,
        html: html,
        options: open['options'] ?? '',
        source: pluginSource,
      );
      if (outcome != null) {
        for (final e in outcome.cookieHeaders.entries) {
          ctx.syncCookies(e.key, e.value);
        }
      }
      fetched++;
    }
  }

  final codeKeys = ctx.verificationPending
      .where((k) => onlyKeys == null || onlyKeys.contains(k))
      .toList();
  if (onlyKeys == null) {
    ctx.verificationPending.clear();
  } else {
    ctx.verificationPending.removeWhere(onlyKeys.contains);
  }
  for (final key in codeKeys) {
    final imageUrl = ctx.verificationArgs[key] ?? '';
    if (imageUrl.isEmpty) {
      ctx.verificationCodeCache[key] = '';
      continue;
    }
    final headers = <String, String>{};
    final imgUri = Uri.tryParse(imageUrl);
    final hostName = imgUri?.host.toLowerCase() ?? '';
    if (hostName.isNotEmpty) {
      try {
        headers['User-Agent'] =
            HttpFetcher.instance.userAgentForUrl(imageUrl);
      } catch (_) {}
      final overlay = ctx.cookiesForHost(
        hostName,
        path: imgUri?.path ?? '/',
        secure: imgUri?.scheme.toLowerCase() == 'https',
      );
      if (overlay.isNotEmpty) {
        headers['Cookie'] =
            overlay.entries.map((e) => '${e.key}=${e.value}').join('; ');
      }
    }
    final input = await shuyuanInteractiveHost.getVerificationCode(
      imageUrl,
      headers: headers,
    );
    // legado `SourceVerificationHelp`：等待方对空结果抛「验证结果为空」。
    // 把空串当成功值缓存，会让脚本带着空验证码继续请求，真实失败原因
    //（验证未完成）被完全掩盖。
    if (input == null || input.isEmpty) {
      throw Exception('验证结果为空：用户取消或未填写验证码');
    }
    ctx.verificationCodeCache[key] = input;
    fetched++;
  }

  // 浏览器/登录窗捕获的 Cookie 必须即时落盘：settle 返回后解析器可能复用
  // 缓存的另一 ctx 实例，未落盘的写入既读不到，也会在 dirty 期间让
  // refreshCookiesFromStore 变成 no-op，最终被陈旧快照覆盖。
  await ctx.persistIfNeeded();

  return ShuyuanInteractiveSettleResult(
    fetched,
    DateTime.now().difference(started),
  );
}

/// 按脚本调用顺序结算本轮全部重放待办（ajax / webview / 交互式）。
///
/// 基准里 `java.ajax`、`java.webView`、`startBrowserAwait`、
/// `getVerificationCode` 都是同步桥：调用点就是执行点，脚本先取渲染页
/// 再发请求时顺序也如此。这里按 `ctx.replaySegments()` 的同类相邻段逐段
/// 结算，段内保持原批量语义（普通 ajax 逐条串行、ajaxAll 同批并发）。
///
/// `startBrowser`（事件回调阶段）没有稳定键、顺序不敏感，仍排在最后。
Future<ShuyuanInteractiveSettleResult> settleShuyuanReplay(
  ShuyuanSourceContext ctx,
  XiaoshuoBookSource bookSource, {
  required PluginConfig pluginSource,
  bool openBrowsers = false,
  DateTime? deadline,
}) async {
  var fetched = 0;
  var waited = Duration.zero;
  for (final seg in ctx.replaySegments()) {
    switch (seg.kind) {
      case 'webview':
        fetched += await ShuyuanSourceContext.settleWebview(
          ctx,
          deadline: deadline,
          onlyKeys: seg.keys,
        );
      case 'fileOp':
        // 文件/归档族本地运算：基准是同步桥，调用点即完成，按脚本顺序结算。
        fetched += await ShuyuanSourceContext.settleFileOps(
          ctx,
          onlyKeys: seg.keys,
        );
      case 'interactive':
        final r = await settleShuyuanInteractive(
          ctx,
          bookSource,
          pluginSource: pluginSource,
          onlyKeys: seg.keys,
        );
        fetched += r.fetched;
        waited += r.waited;
      default:
        fetched += await ShuyuanSourceContext.settleAjax(
          ctx,
          bookSource,
          deadline: deadline,
          onlyKeys: seg.keys,
        );
    }
  }
  if (openBrowsers) {
    // 只剩 startBrowser：await / 验证码已由上面的段消费完（残留键也会被
    // 这里兜底处理，不会漏）。
    final r = await settleShuyuanInteractive(
      ctx,
      bookSource,
      pluginSource: pluginSource,
      openBrowsers: true,
    );
    fetched += r.fetched;
    waited += r.waited;
  }
  ctx.replayOrder.clear();
  return ShuyuanInteractiveSettleResult(fetched, waited);
}
