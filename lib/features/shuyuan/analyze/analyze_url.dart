/// URL 解析器：处理书源 URL 中的 `{{key}}`/`{{page}}`/`{{...JS...}}` 占位符、
/// `,{"method":"POST","body":"...","charset":"gbk"}` 选项后缀、`<js>`/`@js:` 内嵌脚本，
/// 并执行 HTTP 请求（含 GBK 等字符集解码与重定向跟随）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'concurrent_rate_limiter.dart';
import 'package:dio/io.dart';
import 'package:enough_convert/big5.dart' show Big5Codec;
import 'package:fast_gbk/fast_gbk.dart';
import '../../../core/download/download_abort.dart';
import '../../../core/utils/app_log.dart';
import 'analyze_rule.dart';
import 'charset_registry.dart';
import 'js_engine.dart';
import 'legado_bool.dart';
import 'webview_fetcher.dart';
import '../../../core/network/runtime/socks_dialer.dart';
import '../../../core/scraper/browser_faithful_adapter.dart';
import '../../../core/scraper/verification_detector.dart';
import '../../../core/scraper/http_fetcher.dart';
import '../model/xiaoshuo_book.dart';
import '../model/xiaoshuo_book_chapter.dart';
import '../model/book_source.dart';
import 'source_context.dart';

/// 请求超出「总调用截止」（审计 UN12 / U32）。
///
/// 单独成类型而不是抛通用 Exception：分页这类批量调用需要把「预算用完」
/// 与「这一页真失败」区分开——前者截断目录（保留已拿到的部分），后者按
/// legado 语义整体失败。字符串匹配异常消息太脆，给个类型。
class ShuyuanDeadlineExceededException implements Exception {
  ShuyuanDeadlineExceededException(this.message);
  final String message;

  @override
  String toString() => message;
}

class AnalyzeUrl {
  /// legado `AnalyzeUrl.paramPattern`：`, {json}` 选项串（逗号两侧允许空白）。
  /// 图片请求头快路径判「URL 无选项串」时必须用同一口径（R79-01）。
  static final RegExp paramPattern = RegExp(r'\s*,\s*(?=\{)');

  String url;
  String? baseUrl;
  XiaoshuoBookSource? source;
  XiaoshuoBook? ruleData;

  /// 搜索条目上下文（API 返回的 URL 字段含 {{\$.field}} 模板时，URL 级
  /// 规则求值的根）。由 WebBook 从搜索阶段暂存、详情/目录阶段传入。
  Object? itemContext;
  XiaoshuoBookChapter? chapter;
  /// 页码。未传 = null（对齐 legado `AnalyzeUrl.page: Int? = null`）：
  /// 未分页的 URL 模板里 `{{page}}`/`<page>` 求值为空串，旧实现默认 1
  /// 会凭空多出一个页码段。
  int? page;
  String? key;
  String? speakText;
  int? speakSpeed;

  /// 听书源 URL 模板绑定（legado `AnalyzeUrl` 同名构造参数）：朗读接口常把
  /// 音色/发音人/情感写进 URL 的 `{{currentToneID}}` 等占位符，缺绑定会以
  /// 空串请求（服务端回默认音色或直接失败）。
  String? currentToneID;
  String? currentSpeakerName;
  String? currentEmotionName;
  String? currentEmotionTag;

  final Map<String, String> headerMap = {};
  String? body;
  String? method;
  String? charset;
  int retry = 0;
  bool useWebView = false;
  String? webJs;
  String? bodyJs;

  /// legado `BackstageWebView.overrideUrlRegex`：导航拦截正则，命中即把
  /// 跳转目标当作正文地址（与资源嗅探 `sourceRegex` 并行）。URL 选项
  /// `{"overrideUrlRegex":"…"}` 或内部标记 `_syOverrideUrlRegex` 写入。
  String? overrideUrlRegex;
  String? proxy;
  String? dnsIp;
  String? requestType;
  int webViewDelayTime = 0;

  /// legado `AnalyzeUrl.serverID`（URL 选项 `serverID`）：当前无消费点，仅
  /// 保留解析结果供脚本/日志排查。
  int? serverID;

  /// legado `AnalyzeUrl.urlNoQuery`：剥离 query 的请求基址。
  /// GET/HEAD 请求 = `urlNoQuery + '?' + encodedQuery`。
  String urlNoQuery = '';

  /// legado `AnalyzeUrl.encodedQuery/encodedForm`：按源 charset 编码后的
  /// GET query / POST 表单。**不改写** [url] / [body] 原文——基准只存这两
  /// 个派生值，`url` 字段始终是模板展开后的原始形态（同名参数二次编码、
  /// `java.ruleUrl`/请求头求值都读它）。
  String? encodedQuery;
  String? encodedForm;

  /// 构造时的原始 URL 模板（`initUrl()` 重新解析的起点）。
  late final String _rawUrl;

  /// URL 求值期脚本调用 `java.initUrl()` 的标记（§157 R41-06）与防递归。
  bool _urlInitRequested = false;
  bool _initUrlRunning = false;

  /// 是否已进入 `analyzeUrl()` 选项阶段：基准 `java.url` 在 `analyzeJs()` /
  /// `replaceKeyPageJs()` 阶段仍为空串（`url` 字段到 `analyzeUrl()` 才赋值），
  /// 选项 `js` 与 `bodyJs` 阶段才是绝对地址。
  bool _urlPhaseParsed = false;

  /// legado `AnalyzeUrl.ruleUrl`：`<js>`/`{{}}` 展开后、选项后缀剥离前的
  /// 形态。loginCheckJs 里 `java.ruleUrl` 读它（重试请求定位用）。
  String ruleUrl = '';

  /// 请求头替换模式（legado `headerMapF` 语义）：true 时请求头只由
  /// [headerMap] + 显式 headers 参数组成，不再叠加默认 UA/Accept、
  /// 源 header 与登录头；Cookie 通道保留（legado `setCookie()` 在
  /// headerMapF 下仍合并 CookieStore，显式 Cookie 优先）。
  bool _headerMapReplaced = false;

  /// 内部标记 `_syArbitraryMethod`：okhttp3 垫片显式声明「任意 HTTP 方法」。
  /// 普通 URL 选项里的未知 method 按 legado `UrlOption.setMethod` 降为 GET，
  /// 只有这条通道保留 PUT/DELETE/PATCH/OPTIONS 原值。
  bool _arbitraryMethod = false;

  /// 代理串解析缓存（按原串失效）。
  _ProxySpec? _parsedProxyCache;
  String? _parsedProxyFrom;

  /// 规范化后的代理（legado `getProxyClient` 的字符串口径）。
  _ProxySpec? get _parsedProxy {
    final raw = proxy;
    if (raw == null || raw.isEmpty) return null;
    if (_parsedProxyFrom == raw) return _parsedProxyCache;
    _parsedProxyFrom = raw;
    _parsedProxyCache = _parseProxy(raw);
    return _parsedProxyCache;
  }

  /// 本实例最后一次真实抓取写入的阶段缓存键。loginCheck 重取同一地址前
  /// 移除它：legado 的 `java.getStrResponse()` 是真实请求，不能命中首取
  /// 写入的阶段缓存（否则重取原样返回旧墙页）。
  String? _lastCacheKey;

  /// 内部标记 `_sySourceRegex`：loginCheckJs 里
  /// `java.getStrResponse(jsStr, sourceRegex)` 的 sniff 正则。legado 把它
  /// 交给 BackstageWebView 在资源层嗅探，本实现沿用同一条 fetcher 通道。
  String? _injectedSourceRegex;

  /// 最近一次 [getStrResponse] 的原始响应字节（未解码）。
  /// `org.jsoup…bodyAsBytes()` 的 settle 重放需要无损二进制
  /// （AES 密文按 UTF-8 容错解码会丢字节，无法还原明文）。
  Uint8List? lastResponseBytes;

  /// 最近一次真实请求的响应元数据（settle 回放给 java.connect/get/post/head：
  /// `statusCode()` / `headers()` / `header("Location")` / `cookies()` /
  /// `.raw().request().url()` 都依赖它）。页面缓存命中时为 null（无新请求）。
  int? lastStatusCode;
  Map<String, List<String>>? lastResponseHeaders;

  /// HTTP 原因短语（legado `StrResponse.message`）。loginCheck 脚本里
  /// `result.message()` 读它；阶段缓存命中时按快照恢复。
  String? lastStatusMessage;

  /// 最近一次请求耗时（毫秒，legado `StrResponse.callTime`）。
  int? lastCallTimeMs;
  String? lastFinalUrl;

  /// 是否发生 **HTTP 层** 重定向（30x）。
  ///
  /// 与「loginCheck 替换响应 URL」分开：后者同样改写 [lastFinalUrl]，但网络
  /// 事实没有重定向，按 URL 变化反推会把业务响应替换误判成重定向，整页详情
  /// 的 bookUrl 随之被改成墙页地址（审计 L9/L29-11）。
  bool _httpRedirected = false;

  /// legado `StrResponse.isRedirect`：整页详情回退的书籍地址按它分支
  /// （重定向取最终地址，否则取规则 URL）。
  bool get isRedirect => _httpRedirected;

  /// URL 阶段（模板/`<js>`/`{{}}` 求值）写入的变量快照。
  ///
  /// legado 把同一个 RuleData 传给 AnalyzeUrl 与 BookList，URL 脚本
  /// `java.put` 的签名参数在列表规则里可直接 `@get`。沙箱里 URL 求值发生在
  /// [_urlRule] 上，列表解析是另一个 AnalyzeRule 实例，必须显式传递。
  Map<String, String> get urlVariables => _urlRule?.variables ?? const {};

  /// 源 header 的求值结果（构造期一次，请求期复用）。
  ///
  /// legado `BaseSource.getHeaderMap`：源 header 为 JS/JSON 时在构造
  /// AnalyzeUrl 时求值，**早于** URL 模板展开；同一实例的每次请求复用同一份
  /// 结果（不重复触发脚副作用）。旧实现直到发请求才求值，URL 模板里刚写入
  /// 的变量读不到，header 脚本的副作用也随重试次数叠加。
  Map<String, String>? _sourceHeaderCache;

  /// URL 选项 `followRedirects`：`java.get/post/head` 对齐 legado 的
  /// Jsoup `followRedirects(false)`（302 响应头 Location 是搜索 URL 的
  /// 常见来源）；`java.connect`/`java.ajax` 走默认跟随（重定向后的最终
  /// 地址是 `raw().request().url()` 的基址发现来源）。null = 跟随。
  bool? followRedirects;

  /// 内部标记 `_syRawBody`：`java.post` 对齐 legado Jsoup
  /// `RequestBody.create(null, body)` —— 原文发送，不做表单重编码、
  /// 不自动补 Content-Type。
  bool _syRawBody = false;

  /// 内部标记（Jsoup.connect 垫片）：POST 表单编码字符集与 form Content-Type。
  /// 真实 jsoup 1.16.2 的表单头为 `application/x-www-form-urlencoded;
  /// charset=…`（默认 UTF-8 / `postDataCharset`），且 `postDataCharset` 不影响
  /// 响应解码；legado 书源 URL 选项不传这两个键，保持原有无后缀口径。
  String? _syFormCharset;
  String? _syFormContentType;

  /// 自动补出的 POST `Content-Type`（表单 / JSON）。
  ///
  /// 基准 AnalyzeUrl 只在请求组装时由 `postForm`/`postJson` 携带类型，从不把
  /// 自动类型写回 `headerMap`（审计 §133.3.3）：写回会污染 `java.headerMap`
  /// 快照，并在 `java.initUrl()` 重解析后让旧类型残留。这里只作为本次请求
  /// 组装头部的局部值，声明型 `headerMap` 保持原样。
  String? _autoContentType;

  /// 内部标记 `_syBodyB64`：okhttp3 垫片的二进制请求体（base64）。
  /// legado 走真实 OkHttp，`RequestBody.create(mediaType, byte[])` 原样发送
  /// 字节；本实现只有解析后的文本通道会破坏密文，故单独传原始字节。
  String? _bodyB64;

  /// 跳过 HTTP 阶段缓存（settleAjax 为 java.ajax 发请求时使用）：
  /// legado 桥是同步真实请求，同一 URL 的第二次 java.ajax 必须真的再发
  /// 一次，不能命中阶段缓存被去重。
  bool skipPageCache;

  /// legado `getStrResponseAwait(skipRateLimit = true)`：跳过 concurrentRate
  /// 限流（`java.ajaxAll(urls, skipRateLimit)` 批请求专用）。
  bool skipRateLimit;

  /// 交给 URL 模板里 `{{...}}` 的额外 JS 绑定（键名即占位符名）。
  ///
  /// 供非 legado 原生占位符使用（如段评的 `{{paragraph}}`=段落序号）：
  /// 值直接进 JS 绑定表，字符串/数字都按 JS 语义参与表达式。
  /// 同名键优先于内置绑定（`page`/`key` 等仍由构造参数提供）。
  final Map<String, dynamic> extraBindings = <String, dynamic>{};

  /// URL 内 JS 的求值器（同一 AnalyzeUrl 内复用，连同其 JS 引擎）。
  /// 一个 URL 模板常有多个 `{{...}}`，旧实现每个都 new AnalyzeRule →
  /// new QuickJS 运行时且从不释放。
  AnalyzeRule? _urlRule;

  // 静态 Dio 实例提升性能
  // 超时对齐书源基准：连接/写入 15s、读取 60s（慢页不再在 30s 被切断；
  // 旧值 receive 30s 会让大目录/慢接口稳定超时）。
  static final Dio _dio = Dio()
    ..options.connectTimeout = const Duration(seconds: 15)
    ..options.sendTimeout = const Duration(seconds: 15)
    ..options.receiveTimeout = const Duration(seconds: 60)
    ..options.validateStatus =
        ((status) => status != null && status >= 200 && status < 300)
    // 书源直连链路改用浏览器一致的原始请求（Host 首行 + Title-Case
    // 头名）：部分 Cloudflare 站（如笔趣阁）会按 Dart HttpClient 固定的「小写
    // 头名 + Host 排末行」机器指纹直接返回 403 挑战壳，使验证无法通过。
    ..httpClientAdapter = BrowserFaithfulHttpClientAdapter();

  AnalyzeUrl({
    required this.url,
    this.baseUrl,
    this.source,
    this.ruleData,
    this.itemContext,
    this.chapter,
    this.page,
    this.key,
    this.speakText,
    this.speakSpeed,
    this.currentToneID,
    this.currentSpeakerName,
    this.currentEmotionName,
    this.currentEmotionTag,
    this.skipPageCache = false,
    this.skipRateLimit = false,
    Map<String, String>? headerMapF,
    Map<String, dynamic>? extraBindings,
  }) {
    if (extraBindings != null && extraBindings.isNotEmpty) {
      this.extraBindings.addAll(extraBindings);
    }
    _rawUrl = url;
    // legado `AnalyzeUrl` init：baseUrl 命中 URL 选项串即截断（发现号前的
    // 空白一并去掉，对齐基准 `\s*,\s*(?=\{)`；审计 §120.3.5），后续任何
    // `getAbsoluteURL(baseUrl, …)` 都不会把 `,{...}` 卷进基准路径。
    final baseOption = RegExp(r'\s*,\s*(?=\{)').firstMatch(baseUrl ?? '');
    if (baseOption != null) {
      baseUrl = baseUrl!.substring(0, baseOption.start);
    }
    if (headerMapF != null) {
      _headerMapReplaced = true;
      headerMap.addAll(headerMapF);
      if (headerMapF.containsKey('proxy')) {
        proxy = headerMapF['proxy'];
        headerMap.remove('proxy');
      }
    }

    // legado AnalyzeUrl init：源 header 先于 URL 模板求值（同一实例只算一次），
    // 随后才展开 searchUrl/categoryUrl 里的 `<js>`/`{{}}`。
    _sourceHeaders();
    _extractSourceHeaderProxy();
    _initUrl();
  }

  /// `UrlUtil.getFileName(analyzeUrl)` 的 HEAD 探测实例。
  ///
  /// 基准直接 `url.openConnection()`，把**已解析的** `analyzeUrl.headerMap`
  /// 逐个 `setRequestProperty`，只覆盖 `requestMethod=HEAD` 与
  /// `instanceFollowRedirects=false`（`UrlUtil.getFileNameFromResponseHeader`），
  /// 鉴权头/Cookie/Referer/retry/charset/type 全部沿用原请求身份。
  ///
  /// 旧实现拿已剥掉 URL 选项的 `analyzeUrl.url` 重新构造 AnalyzeUrl：源 header
  /// 还要再求值一遍（`@js` 副作用叠加），URL 选项里的鉴权头、method、retry、
  /// charset、type 全部丢失，需要鉴权的下载链接连 HEAD 都过不了（审计
  /// N29-03 / F29-07）。
  AnalyzeUrl headProbe() => AnalyzeUrl._headProbe(this);

  /// 复制已解析的请求身份，不重跑模板与选项求值（见 [headProbe]）。
  AnalyzeUrl._headProbe(AnalyzeUrl origin)
      : url = origin.url,
        baseUrl = origin.baseUrl,
        source = origin.source,
        ruleData = origin.ruleData,
        itemContext = origin.itemContext,
        chapter = origin.chapter,
        page = origin.page,
        key = origin.key,
        speakText = origin.speakText,
        speakSpeed = origin.speakSpeed,
        currentToneID = origin.currentToneID,
        currentSpeakerName = origin.currentSpeakerName,
        currentEmotionName = origin.currentEmotionName,
        currentEmotionTag = origin.currentEmotionTag,
        ruleUrl = origin.ruleUrl,
        method = 'HEAD',
        // 基准 HEAD 不跟随 30x（Location 头才是真实地址）。
        followRedirects = false,
        retry = origin.retry,
        charset = origin.charset,
        requestType = origin.requestType,
        proxy = origin.proxy,
        dnsIp = origin.dnsIp,
        serverID = origin.serverID,
        // 复用已算好的 query 编码：url 已是展开后的形态，重算会二次编码。
        urlNoQuery = origin.urlNoQuery,
        encodedQuery = origin.encodedQuery,
        // 基准 HEAD 是独立连接、不进阶段缓存；若复用阶段键，HEAD 的空正文会被
        // 后续同地址 GET 命中（键里没有 method）。
        skipPageCache = true,
        skipRateLimit = origin.skipRateLimit {
    _rawUrl = origin.url;
    // 基准 `headerMap` = 源 header（含 loginHeader）+ URL 选项 headers
    //（`AnalyzeUrl.init` 里 `source.getHeaderMap(...)` 一次求值后合并）。
    // 这里复用源 header 的已求值结果，不再重跑 `@js`/`<js>`（否则副作用叠加）；
    // Cookie 不在此层，克隆实例的请求路径会按同一上下文重新合并。
    if (!origin._headerMapReplaced) {
      origin._sourceHeaders().forEach((k, v) => _putHeader(headerMap, k, v));
      ShuyuanSourceContext.current?.loginHeader.forEach((k, v) {
        // 空串值也是合法声明：legado `getHeaderMap` 对登录头是 `putAll`，
        // 空值同样生效并覆盖源 header 的同名键（R81-02）。
        if (k.isNotEmpty) _putHeader(headerMap, k, v);
      });
    }
    headerMap.addAll(origin.headerMap);
    // 置替换位：后续请求不再叠加一遍源 header / 登录头。
    _headerMapReplaced = true;
    _sourceHeaderCache = const <String, String>{};
  }

  /// 当前实例的源 header（含 `@js:`/`<js>` 表达式求值）。
  ///
  /// 只读语义：返回的 Map 不可被调用方修改（需要剔除/改写首部时先 copy）。
  Map<String, String> _sourceHeaders() {
    final cached = _sourceHeaderCache;
    if (cached != null) return cached;
    if (_headerMapReplaced) {
      return _sourceHeaderCache = const <String, String>{};
    }
    final header = source?.header;
    if (header == null || header.isEmpty) {
      return _sourceHeaderCache = const <String, String>{};
    }
    try {
      return _sourceHeaderCache = _parseHeader(header);
    } catch (_) {
      return _sourceHeaderCache = const <String, String>{};
    }
  }

  /// legado `AnalyzeUrl` 构造期：源 header 求值结果里的 `proxy` 键提取为
  /// 本请求代理并从请求头移除（基准 `AnalyzeUrl.kt:144-157`；审计 §117.2.1）。
  /// 替换模式（`headerMapF`）已在构造期处理过，不重复。
  void _extractSourceHeaderProxy() {
    if (_headerMapReplaced) return;
    final headers = _sourceHeaderCache;
    if (headers == null || headers.isEmpty) return;
    String? proxyKey;
    for (final k in headers.keys) {
      if (k.toLowerCase() == 'proxy') {
        proxyKey = k;
        break;
      }
    }
    if (proxyKey == null) return;
    final value = headers.remove(proxyKey)?.trim() ?? '';
    if (value.isNotEmpty && (proxy == null || proxy!.isEmpty)) {
      proxy = value;
    }
  }

  void _initUrl() {
    if (_initUrlRunning) {
      _urlInitRequested = true;
      return;
    }
    _initUrlRunning = true;
    try {
      var restarts = 0;
      do {
        // URL 模板里的脚本（`{{}}`/`@js`/选项 `js`）调用 `java.initUrl()`
        // 时按基准回到原始模板重跑一遍展开；限制重跑次数防无条件递归。
        if (restarts > 0) url = _rawUrl;
        _urlInitRequested = false;
        _urlPhaseParsed = false;
        // 对照 legado `AnalyzeUrl.initUrl()`：`ruleUrl = mUrl` 是**第一行**，
        // 随后 analyzeJs 才更新它。URL 模板里的脚本读 `java.ruleUrl` 时拿到
        // 的是原始模板（拼接重试地址/去参数依赖它）；旧实现放在最后，求值期
        // 恒为空串。
        ruleUrl = url;
        analyzeJs();
        ruleUrl = url;
        replaceKeyPageJs();
        ruleUrl = url;
        analyzeUrl();
        restarts++;
      } while (_urlInitRequested && restarts <= 2);
    } finally {
      _initUrlRunning = false;
      _urlInitRequested = false;
    }
  }

  /// legado `AnalyzeUrl.initUrl()` 的再解析：回到原始模板重新展开。
  /// loginCheckJs 里脚本在重试请求前调用，通常是让模板重新读当前会话
  /// 状态（时间戳/随机数参数）；同步 JS 内无法回跳宿主，由宿主在求值前
  /// 按脚本声明预执行一次。
  void reinitUrl() {
    url = _rawUrl;
    _initUrl();
  }

  void analyzeJs() {
    final jsPattern = RegExp(r'<js>([\w\W]*?)</js>|@js:([\w\W]*)', caseSensitive: false);
    final matches = jsPattern.allMatches(url).toList();
    var start = 0;
    var result = url;

    for (final match in matches) {
      if (match.start > start) {
        final segment = url.substring(start, match.start).trim();
        if (segment.isNotEmpty) {
          result = segment.replaceAll('@result', result);
        }
      }
      final jsCode = match.group(2) ?? match.group(1) ?? '';
      final jsResult = _evalJs(jsCode, result);
      result = jsResult;
      start = match.end;
    }

    if (url.length > start) {
      final segment = url.substring(start).trim();
      if (segment.isNotEmpty) {
        result = segment.replaceAll('@result', result);
      }
    }

    url = result;
  }

  void replaceKeyPageJs() {
    if (url.contains('{{') && url.contains('}}')) {
      url = _expandBracedExpressions(url);
    }

    // 通用书源格式兼容：搜索/发现 URL 普遍使用尖括号占位符
    // `<searchKey>`/`<key>`/`<page>`（部分老源用中文书名号《searchKey》/《page》）。
    // 同样替换为原始关键词，编码延后统一处理。
    if (key != null && key!.isNotEmpty) {
      url = url
          .replaceAll('<searchKey>', key!)
          .replaceAll('<key>', key!)
          .replaceAll('《searchKey》', key!)
          .replaceAll('《key》', key!);
    }
    url = url.replaceAll('<page>', page?.toString() ?? '');
    url = url.replaceAll('《page》', page?.toString() ?? '');

    // 兜底：确保任何残留的 {{key}}/{{page}} 被替换（极少见，
    // 仅当上面的扫描未覆盖时触发）。
    if (key != null && key!.isNotEmpty) {
      url = url.replaceAll('{{key}}', key!);
    }
    url = url.replaceAll('{{page}}', page?.toString() ?? '');

    // legado 页数备选写法 `<a,b,c>`：按页取第 page 段，超出取最后一段
    // （如分页路径 `/list<,_2,_3>.html` → 第 1 页 /list.html、第 2 页
    // /list_2.html、第 3 页起 /list_3.html）。须在 `<page>` 字面量替换之后，
    // 否则 `<page>` 会被当作只有一个备选段。
    // legado 只在 `page?.let` 内替换：非分页模板（page=null）里的尖括号
    // 片段原样保留，不能被当成第 1 页备选改写。
    if (page != null) {
      final pageIndex = page! - 1;
      url = url.replaceAllMapped(RegExp(r'<(.*?)>'), (m) {
        final pages = m.group(1)!.split(',');
        final picked =
            pageIndex < pages.length ? pages[pageIndex] : pages.last;
        return picked.trim();
      });
    }
  }

  /// 展开 URL 模板里的 `{{表达式}}`。
  ///
  /// 逐字符平衡扫描（不是非贪婪正则）：表达式内部可以再出现 `}}`（嵌套对象
  /// 字面量、字符串里的 `}}`），旧的非贪婪正则会在第一个 `}}` 处截断，把
  /// `{{ () => ({a:{b:1}})() }}` 这类写法切成非法表达式 → 求值失败、模板
  /// 残留。扫描器对引号内文本与 `[...]` 嵌套按代码语义跳过；括号不平衡时
  /// 回落到「第一个 `}}`」（与旧行为一致，保证坏模板不会把整条 URL 吞掉）。
  String _expandBracedExpressions(String src) {
    final out = StringBuffer();
    var i = 0;
    while (i < src.length) {
      final open = src.indexOf('{{', i);
      if (open < 0) {
        out.write(src.substring(i));
        break;
      }
      out.write(src.substring(i, open));
      final end = _findBracedEnd(src, open);
      if (end < 0) {
        // 无闭合：`{{` 当普通字面量，原样保留剩余内容。
        out.write(src.substring(open));
        break;
      }
      out.write(_evalBracedExpression(src.substring(open + 2, end - 2)));
      i = end;
    }
    return out.toString();
  }

  /// 从 [open]（指向 `{{` 的第一个 `{`）起找平衡的 `}}` 结束位置，
  /// 返回结束标记之后的偏移；找不到返回 -1。
  ///
  /// 语义对齐 legado `RuleAnalyzer.chompCodeBalanced`：`\` 转义下一字符，
  /// 引号内不参与计数，`[...]` 内部不参与 `{}` 计数。
  static int _findBracedEnd(String src, int open) {
    var pos = open;
    var bracketDepth = 0;
    var braceDepth = 0;
    var inSingleQuote = false;
    var inDoubleQuote = false;
    while (pos < src.length) {
      final c = src[pos++];
      if (c == r'\') {
        pos++; // 转义字符：跳过后一个字符
        continue;
      }
      if (c == "'" && !inDoubleQuote) {
        inSingleQuote = !inSingleQuote;
        continue;
      }
      if (c == '"' && !inSingleQuote) {
        inDoubleQuote = !inDoubleQuote;
        continue;
      }
      if (inSingleQuote || inDoubleQuote) continue;
      if (c == '[') {
        bracketDepth++;
        continue;
      }
      if (c == ']') {
        bracketDepth--;
        continue;
      }
      if (bracketDepth > 0) continue;
      if (c == '{') {
        braceDepth++;
      } else if (c == '}') {
        braceDepth--;
        if (braceDepth <= 0) return pos;
      }
    }
    // 不平衡：回落「第一个 `}}`」（旧非贪婪正则行为）。
    final fallback = src.indexOf('}}', open + 2);
    return fallback < 0 ? -1 : fallback + 2;
  }

  /// 求值单个 `{{...}}` 内的表达式。
  String _evalBracedExpression(String expr) {
    if (expr == 'page') {
      // legado：page 为 null 时 `{{page}}` 求值为空串（不是 "null"/"1"）。
      return page?.toString() ?? '';
    }
    if (expr == 'key') {
      // 占位符替换为「原始关键词」而非预编码值：编码统一延迟到
      // [analyzeUrl] 之后按源声明的 charset 处理（GBK 站点按 GBK 编码，
      // 其余按 UTF-8），避免 GBK 站点收到 UTF-8 乱码而搜索无结果。
      return key ?? '';
    }
    final trimmed = expr.trim();
    // 规则形态（$. / $[ / @ / // 开头）→ 规则引擎对 itemContext 求值
    // （legado makeUpRule isRule 路由；API 返回的模板 URL 字段依赖此
    // 通道解析 bid/sourceId 等条目字段）。
    if (itemContext != null &&
        (trimmed.startsWith(r'$.') ||
            trimmed.startsWith(r'$[') ||
            trimmed.startsWith('@') ||
            trimmed.startsWith('//'))) {
      final ar = AnalyzeRule()..setContent(itemContext);
      return ar.getString(trimmed);
    }
    // 基准 `AnalyzeUrl.replaceKeyPageJs` 的 `{{expr}}` 走 `evalJS(it)`：
    // `result` 缺省为 null（不是当前 URL 文本，§157 R41-03）。
    return _evalJs(expr, null);
  }

  /// legado `UrlOption.setMethod`：只认 GET/POST/HEAD（大小写不敏感），
  /// 其余取值在 `AnalyzeUrl` 的 if/else 分派里等价于 GET。
  ///
  /// 唯一例外是 okhttp3 垫片（内部标记 [arbitrary]）：脚本用
  /// `Request.Builder().put(...)` 时方法必须是真实 PUT，不能被降级。
  static String? _normalizeOptionMethod(String? raw, {bool arbitrary = false}) {
    // 基准 `UrlOption.getMethod()` 不 trim：带首尾空白的 `" POST "` 经
    // `uppercase()` 后不匹配，落入 GET（§161 R47-02）。
    final m = raw?.toUpperCase();
    if (m == null || m.isEmpty) return null;
    if (m == 'GET' || m == 'POST' || m == 'HEAD') return m;
    return arbitrary ? m : 'GET';
  }

  void analyzeUrl() {
    final originalUrl = url;
    final paramMatch = paramPattern.firstMatch(originalUrl);
    final urlNoOption = paramMatch != null ? originalUrl.substring(0, paramMatch.start) : originalUrl;

    // 对齐 legado AnalyzeUrl.analyzeUrl：先绝对化再解析选项，选项 js 看到
    // 的是绝对地址与刷新后的 baseUrl；js 结果直接采用，不再二次绝对化。
    url = _getAbsoluteUrl(urlNoOption);
    final legadoBase = _getBaseUrl(url);
    if (legadoBase != null) baseUrl = legadoBase;
    _urlPhaseParsed = true;

    if (paramMatch != null && urlNoOption.length != originalUrl.length) {
      final optionStr = originalUrl.substring(paramMatch.end);
      final option = parseJsonLenient(optionStr);
      // legado `UrlOption` 的 retry/serverID/webViewDelayTime 是 Int?/Long?
      // 强类型字段，经 Gson `JsonReader.nextInt/nextLong` 反序列化：整数文本
      // 优先解析，失败退化为 double 并要求整值（`1.0`、`2e2`、`"1e3"` 合法，
      // `1.5` 非法），Long 越界饱和、Int 越界失败（§203 R82-01）。整对象任一
      // 字段非法即反序列化失败（option = null），method/headers/body 等全部
      // 不生效。校验前置，失败时不应用任何字段。
      if (option != null &&
          _isGsonInt32(option['retry']) &&
          _isGsonInt64(option['serverID']) &&
          _isGsonInt64(option['webViewDelayTime'])) {
        if (option['_syArbitraryMethod'] == true) _arbitraryMethod = true;
        // 字段处理次序对齐 legado `AnalyzeUrl.analyzeUrl`：
        // method → headers → body → type → charset → retry → webView →
        // webJs → bodyJs → dnsIp → js → serverID → webViewDelayTime。
        // 选项 js 永远最后执行，且此前所有字段都已就位。
        method = _normalizeOptionMethod(option['method']?.toString(),
            arbitrary: option['_syArbitraryMethod'] == true);

        final headers = option['headers'];
        if (headers is Map) {
          for (final entry in headers.entries) {
            headerMap[entry.key.toString()] = _gsonHeaderValue(entry.value);
          }
        } else if (headers is String && headers.trim().isNotEmpty) {
          // legado UrlOption.getHeaderMap 兼容字符串形态：`"headers":
          // "{Referer:'https://x'}"`（单引号伪 JSON，社区源常见）。
          final decoded = parseJsonLenient(headers);
          if (decoded != null) {
            for (final entry in decoded.entries) {
              headerMap[entry.key.toString()] = _gsonHeaderValue(entry.value);
            }
          }
        }

        // body 可为字符串或 JSON 对象/数组（QQ 等 API 源的
        // `"body":{"key":"{{key}}"}` 写法）：对象须按 JSON 序列化，
        // 此前 toString() 产出 Dart Map 字面量 `{key: value}` 导致服务端
        // 解析失败 → API 型源搜索全空。
        final rawBody = option['body'];
        if (rawBody is String) {
          body = rawBody;
        } else if (rawBody != null) {
          // legado `UrlOption.body` 是 `Map<String,Any>`，Gson 反序列化后
          // 数值一律是 Double（1 → 1.0），再经 GSON.toJson 回写成 `1.0`。
          // 旧实现用 Dart 原生数值序列化，`"size":1` 变 `1`，校验整数的
          // 服务端/签名会拒绝。
          body = jsonEncode(_gsonNumbers(rawBody));
        }
        requestType = option['type']?.toString();
        charset = option['charset']?.toString();
        // 上方已按 Gson 口径校验（Int32 范围，整值小数/指数串/空白串均可）；
        // null 表示未声明 → 0（legado `option.getRetry() ?: 0`）。
        final retryRaw = option['retry'];
        retry = retryRaw == null ? 0 : (_gsonInt32Value(retryRaw) ?? 0);
        // legado URL 选项键是 `webView`；`useWebView` 是历史兼容写法。
        final wvRaw = option['webView'] ?? option['useWebView'];
        useWebView = legadoUseWebView(wvRaw);
        webJs = option['webJs']?.toString();
        bodyJs = option['bodyJs']?.toString();
        dnsIp = option['dnsIp']?.toString();
        // 内部标记：loginCheckJs 重取时的代理快照（legado 在同一 AnalyzeUrl
        // 实例上重取，proxy 由源 headerMapF 带入，本实现的快照通道沿用同名键）。
        final optProxy = option['proxy']?.toString();
        if (optProxy != null && optProxy.trim().isNotEmpty) {
          proxy = optProxy.trim();
        }
        // 内部标记：loginCheckJs 的 `java.getStrResponse(js, regex)` 把
        // sourceRegex 透传给 fetcher（legado 在 BackstageWebView 资源层嗅探）。
        final injectedRegex = option['_sySourceRegex']?.toString();
        if (injectedRegex != null && injectedRegex.trim().isNotEmpty) {
          _injectedSourceRegex = injectedRegex.trim();
        }
        // 跳转拦截嗅探：legado 的 BackstageWebView 支持 overrideUrlRegex，
        // 旧实现只在 fetcher 里实现参数、URL 链路从不透传，依赖导航拦截的
        // 源在书源路径永远只有资源嗅探可用。
        final overrideRegex =
            option['overrideUrlRegex'] ?? option['_syOverrideUrlRegex'];
        if (overrideRegex != null && '$overrideRegex'.trim().isNotEmpty) {
          overrideUrlRegex = '$overrideRegex'.trim();
        }

        // 内部标记：JS 垫片（java.connect/get/post/head、Jsoup）声明本次
        // 请求按 legado headerMapF 的替换语义发头。
        if (option['_syHeaderMode'] == 'replace') {
          _headerMapReplaced = true;
        }
        // 内部标记：java.post 的请求体是「原始字节」语义（见字段注释）。
        if (option['_syRawBody'] == true) {
          _syRawBody = true;
        }
        _syFormCharset = option['_syFormCharset']?.toString();
        _syFormContentType = option['_syFormContentType']?.toString();
        // 内部标记：okhttp3 垫片把二进制 RequestBody 以 base64 送来（见字段注释）。
        final bodyB64 = option['_syBodyB64']?.toString();
        if (bodyB64 != null && bodyB64.isNotEmpty) _bodyB64 = bodyB64;

        final js = option['js']?.toString();
        if (js != null && js.isNotEmpty) {
          final nextUrl = _evalJs(js, url);
          // legado `evalJS(jsStr, url)?.toString()?.let { url = it }`：只做
          // 副作用（写变量/改头）的脚本返回 null/undefined 时保留已绝对化的
          // 旧 URL；旧实现无条件把 url 覆盖成空串 → 整条请求报 Invalid URL
          // （审计 §106.3.3）。空串/失败按既有 R46 口径也当无返回值保留。
          if (nextUrl.isNotEmpty) url = nextUrl;
        }

        final sid = option['serverID'];
        if (sid != null) {
          serverID = _gsonInt64Value(sid);
        }
        // legado `max(0, option.webViewDelayTime ?: 0)`：页面加载后额外等待。
        final wvDelay = option['webViewDelayTime'];
        webViewDelayTime =
            wvDelay == null ? 0 : (_gsonInt64Value(wvDelay) ?? 0);
        if (webViewDelayTime < 0) webViewDelayTime = 0;
        final frRaw = option['followRedirects'];
        if (frRaw != null) {
          followRedirects = frRaw == true || '$frRaw' == 'true';
        }
      }
    }

    // 参数编码：只生成派生值（legado analyzeQuery/analyzeFields 次序），
    // 不改写 url/body 原文。
    _prepareRequestParams();
  }

  /// 请求的 `Content-Type` 判定：合并次序对齐基准 `BaseSource.getHeaderMap`
  /// + `AnalyzeUrl.init`（源 header → 登录头 → URL 选项头，后者覆盖），
  /// POST 表单编码判定看得到登录头声明的类型（审计 §120.3.2、§177 R59U-01）。
  String? _declaredContentType() {
    // legado `headerMap["Content-Type"].isNullOrEmpty()`：空串等同未声明
    //（R81-02 后空值登录头/源 header 也会原样写入请求头，判定需同口径）。
    final optionType = _nonEmptyHeader(headerMap, 'Content-Type');
    if (optionType != null) return optionType;
    if (_headerMapReplaced) return null;
    final loginType = _nonEmptyHeader(
        ShuyuanSourceContext.current?.loginHeader ?? const {},
        'Content-Type');
    if (loginType != null) return loginType;
    return _nonEmptyHeader(_sourceHeaders(), 'Content-Type');
  }

  /// 生成 `urlNoQuery` / `encodedQuery` / `encodedForm`，对齐 legado
  /// `AnalyzeUrl.analyzeUrl` 尾部按 method 分派：
  /// - GET：`urlNoQuery = url`，含 `?` 时切出 query 交给 `encodeParams(…, true)`；
  /// - POST：不切 query，仅按需生成 `encodedForm`（未声明 Content-Type、
  ///   且 body 非 JSON/XML 时）；
  /// - HEAD：保留原始 query 原样发送（不切分、不按 charset 编码）。
  ///
  /// 与旧实现的差别：`url` / `body` 字段保持原文，请求时由
  /// [_requestUrl] / `encodedForm` 组装。同一实例二次请求不会「已编码再编
  /// 码」，`java.ruleUrl`/请求头求值也不再看到被改写过的地址。
  void _prepareRequestParams() {
    final cs = _normalizeCharset(charset);
    final m = method?.toUpperCase();
    urlNoQuery = url;
    encodedQuery = null;
    encodedForm = null;
    _autoContentType = null;

    // data: 内联载荷不是网络地址：`?` 属于 base64/参数内容，不能按 query
    // 切分（切了会把载荷截断成无效 URI）。
    if (url.startsWith('data:')) return;

    // okhttp3 垫片透传的任意方法（PUT/DELETE/PATCH/OPTIONS）：legado 这里
    // 走真实 OkHttp，不经过 AnalyzeUrl 的 query/form 编码。保持 URL 原文，
    // 避免已编码 query 被二次编码（`%E4%B8%AD` → `%25E4...`）。
    // jsoup 1.16.2 的带请求体方法（PUT/DELETE/PATCH）例外：`data()` 表单
    // 未声明 Content-Type 时补 `application/x-www-form-urlencoded;
    // charset=…`，并按 postDataCharset 编码表单体（审计 §109.6）。
    if (m != null && m != 'GET' && m != 'POST' && m != 'HEAD') {
      if (_syFormContentType != null) {
        if (_declaredContentType() == null) {
          _autoContentType = _syFormContentType;
        }
        final b = body;
        if (b != null && b.isNotEmpty && _syFormCharset != null) {
          encodedForm = _encodeFormLegado(b, _syFormCharset);
        }
      }
      return;
    }

    if (m == 'POST') {
      // java.post：原文发送，不编码、不补 Content-Type（legado Jsoup
      // RequestBody.create(null, body)）。
      if (_syRawBody) return;
      final b = body;
      // legado POST 判空用 `body.isNullOrBlank()`（空白 body 也走零长度
      // 表单）；旧实现只判 isEmpty，全空白 body 会被送去表单/结构化判定。
      if (b == null || b.trim().isEmpty) {
        // legado：空/缺失 body 仍走 `postForm(encodedForm ?: "")` 发零长度
        // 表单体，未声明 Content-Type 时用表单类型；旧实现直接 return，请求
        // 变成无 Content-Type 的空 POST（审计 §106.3.4）。
        encodedForm = '';
        if (_declaredContentType() == null) {
          _autoContentType =
              _syFormContentType ?? 'application/x-www-form-urlencoded';
        }
        return;
      }
      if (_looksLikeStructuredBody(b)) {
        // JSON/XML 请求体：按原文发送；基准 `AnalyzeUrl` 对非表单且无
        // Content-Type 的 POST 统一走 `postJson(body)`（JSON 与 XML 都补
        // `application/json; charset=UTF-8`，§157 R41-05 更正旧口径）。
        if (_declaredContentType() == null) {
          _autoContentType = 'application/json; charset=UTF-8';
        }
        return;
      }
      // legado analyzeFields 仅在未声明 Content-Type 时执行（源 header 的
      // 声明同样算已声明；审计 §120.3.2）。
      // jsoup 1.16.2 的 `data()` 表单例外：即便显式声明了 Content-Type
      // （如 application/json），带明确字符集的表单仍按 postDataCharset
      // 编码键值（实测 CT=application/json 时体仍是 `q=%E4%B8%AD%E6%96%87`）。
      if (_declaredContentType() != null) {
        if (_syFormCharset != null && b.isNotEmpty) {
          encodedForm = _encodeFormLegado(b, _syFormCharset);
        }
        return;
      }
      encodedForm = _encodeFormLegado(b, _syFormCharset ?? cs);
      _autoContentType =
          _syFormContentType ?? 'application/x-www-form-urlencoded';
      return;
    }

    // legado `AnalyzeUrl` 的 HEAD 分支为 Unit：不切 query、不按 charset
    // 重编码，原始 query 随 URL 原样发送（审计 §119.3.5）。
    if (m == 'HEAD') return;

    // GET：切出 query（path 由源模板给出，保持原样）。
    final qIdx = url.indexOf('?');
    if (qIdx < 0) return;
    urlNoQuery = url.substring(0, qIdx);
    final query = url.substring(qIdx + 1);
    if (query.isEmpty) return;
    if (cs == 'escape') {
      encodedQuery = _encodeFormLegado(query, cs);
      return;
    }
    // legado `NetworkUtils.encodedQuery`：整串无需编码时原样保留
    // （ASCII 安全字符之外的空格/引号等仍会按 charset 编码）。
    encodedQuery = _encodedQuery(query) ? query : _encodeQueryLegado(query, cs);
  }

  /// GET/HEAD 的实际请求地址：`urlNoQuery + '?' + encodedQuery`。
  /// `encodedQuery` 为空时就是 `urlNoQuery`（legado `get(urlNoQuery, null)`）。
  String get _requestUrl =>
      (encodedQuery != null && encodedQuery!.isNotEmpty)
          ? '$urlNoQuery?$encodedQuery'
          : urlNoQuery;

  /// 诊断用只读快照：实际发出的请求地址（编码后的 query 已拼好）。
  ///
  /// `url` 字段始终保留模板展开后的原文（`java.ruleUrl`/请求头求值依赖它），
  /// 排查「源声明的字符集/编码是否符合预期」时看这个值。
  String get requestUrl => _requestUrl;

  /// 诊断用只读快照：实际发送的载荷（声明了 charset 或 jsoup 表单垫片时为
  /// 表单编码结果，其余情况与 [body] 相同）。
  String? get requestBody => encodedForm ?? body;

  /// JSON / XML 请求体判定（这类体不做 form 编码，按原文发送）。
  ///
  /// legado `String.isJson()/isXml()`：先 trim，再要求首尾成对
  /// （`{…}` / `[…]` / `<…>`），不是只看首字符——首字符命中的半截文本
  /// 仍应走 form 编码。
  bool _looksLikeStructuredBody(String b) =>
      _looksLikeJsonBody(b) || _looksLikeXmlBody(b);

  bool _looksLikeJsonBody(String b) {
    final t = b.trim();
    return (t.startsWith('{') && t.endsWith('}')) ||
        (t.startsWith('[') && t.endsWith(']'));
  }

  bool _looksLikeXmlBody(String b) {
    final t = b.trim();
    return t.startsWith('<') && t.endsWith('>');
  }

  /// legado `NetworkUtils.encodedQuery`：全部字符为 query 安全字符或合法
  /// `%XX` 序列时视为已编码。
  bool _encodedQuery(String s) {
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c < 128 && _queryNoEncodeChars.contains(s[i])) continue;
      if (c == 0x25 &&
          i + 2 < s.length &&
          _isHexDigit(s.codeUnitAt(i + 1)) &&
          _isHexDigit(s.codeUnitAt(i + 2))) {
        i += 2;
        continue;
      }
      return false;
    }
    return true;
  }

  /// legado `encodeQueryParams`（AnalyzeUrl.kt:849-864）：安全字符原样，其余
  /// 按 **Kotlin `for (c in str)` 的 UTF-16 Char 逐码元** 取字符再按 charset
  /// 编码——emoji/扩展区字符的代理对被拆成两个孤立代理，Java 编码器各替换
  /// 为 `?`（`%3F%3F`）。旧实现按 `runes` 完整码点编码（`%F0%9F…`），与
  /// 基准分叉（审计 §106.3.2）。
  String _encodeQueryLegado(String query, String? charsetLower) {
    final sb = StringBuffer();
    for (var i = 0; i < query.length; i++) {
      final unit = query.codeUnitAt(i);
      final ch = query[i];
      if (unit < 128 && _querySafeChars.contains(ch)) {
        sb.write(ch);
        continue;
      }
      final List<int> bytes;
      if (unit >= 0xD800 && unit <= 0xDFFF) {
        bytes = const <int>[0x3F];
      } else {
        bytes = _charsetBytes(ch, charsetLower);
      }
      for (final b in bytes) {
        sb.write('%${b.toRadixString(16).toUpperCase().padLeft(2, '0')}');
      }
    }
    return sb.toString();
  }

  /// legado `AnalyzeUrl.encodeParams` 通用分支（POST form / escape query）。
  String _encodeFormLegado(String form, String? rawCharset) {
    final checkEncoded = rawCharset == null || rawCharset.isEmpty;
    final escapeMode = rawCharset == 'escape';
    String encodeValue(String value) {
      if (checkEncoded && _encodedForm(value)) return value;
      if (escapeMode) return _jsEscape(value);
      return _urlEncodeForm(value, rawCharset);
    }

    final out = <String>[];
    for (final pair in form.split('&')) {
      final eq = pair.indexOf('=');
      if (eq < 0) {
        out.add(encodeValue(pair));
      } else {
        out.add('${encodeValue(pair.substring(0, eq))}'
            '=${encodeValue(pair.substring(eq + 1))}');
      }
    }
    return out.join('&');
  }

  /// legado `NetworkUtils.encodedForm`：全为 form 安全字符（字母数字与
  /// `*-._`）或合法 `%XX` 时视为已编码。
  bool _encodedForm(String s) {
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c < 128 && _formNoEncodeChars.contains(s[i])) continue;
      if (c == 0x25 &&
          i + 2 < s.length &&
          _isHexDigit(s.codeUnitAt(i + 1)) &&
          _isHexDigit(s.codeUnitAt(i + 2))) {
        i += 2;
        continue;
      }
      return false;
    }
    return true;
  }

  bool _isHexDigit(int c) =>
      (c >= 0x30 && c <= 0x39) ||
      (c >= 0x41 && c <= 0x46) ||
      (c >= 0x61 && c <= 0x66);

  /// Java `URLEncoder.encode`：字母数字与 `.-*_` 保留，空格转 `+`，其余
  /// 按 charset 字节编码（大写十六进制）。
  String _urlEncodeForm(String value, String? charsetLower) {
    final sb = StringBuffer();
    for (final b in _charsetBytes(value, charsetLower)) {
      final keep = (b >= 0x30 && b <= 0x39) ||
          (b >= 0x41 && b <= 0x5a) ||
          (b >= 0x61 && b <= 0x7a) ||
          b == 0x2e ||
          b == 0x2d ||
          b == 0x2a ||
          b == 0x5f;
      if (keep) {
        sb.writeCharCode(b);
      } else if (b == 0x20) {
        sb.write('+');
      } else {
        sb.write('%${b.toRadixString(16).toUpperCase().padLeft(2, '0')}');
      }
    }
    return sb.toString();
  }

  /// legado `EncoderUtils.escape`：字母数字保留，其余按 UTF-16 code unit
  /// 转 `%0x` / `%xx` / `%uXXXX`（小写十六进制，与 legado 一致）。
  String _jsEscape(String value) {
    final sb = StringBuffer();
    for (var i = 0; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      final isAlnum = (code >= 0x30 && code <= 0x39) ||
          (code >= 0x41 && code <= 0x5a) ||
          (code >= 0x61 && code <= 0x7a);
      if (isAlnum) {
        sb.write(value[i]);
        continue;
      }
      final prefix = code < 16 ? '%0' : (code < 256 ? '%' : '%u');
      sb.write('$prefix${code.toRadixString(16)}');
    }
    return sb.toString();
  }

  /// 按声明字符集取字节。
  ///
  /// 对齐 Java `Charset.forName`：已知标签（含 Big5 / ISO-8859-x /
  /// windows-125x / KOI8 / UTF-16 与 GBK 系）按各自编码取字节；**未知标签
  /// 显式报错**，不再静默回落 UTF-8（旧实现只有 GBK 系，其余一律 UTF-8，
  /// 非 GBK 站点收到的搜索词/表单就是乱码且无任何提示）。
  /// 已声明字符集但个别字符编不出来时按 Java `getBytes`/`URLEncoder` 口径
  /// 逐码点写 `?`(0x3F)——不能整串回落 UTF-8（那会把声明为单字节编码的
  /// 参数发成多字节乱码，审计 §177 R59U-02）；仅未知字符集仍走
  /// [ShuyuanUnsupportedCharsetException] 由调用方处理。
  List<int> _charsetBytes(String value, String? charsetLower) {
    try {
      return ShuyuanCharset.encode(value, charsetLower);
    } on ShuyuanUnsupportedCharsetException {
      rethrow;
    } catch (e) {
      AppLog.instance
          .w('[书源URL] 字符集编码失败(charset=$charsetLower)，不可映射字符按 ? 替换：$e');
      final out = <int>[];
      for (final rune in value.runes) {
        final ch = String.fromCharCode(rune);
        try {
          out.addAll(ShuyuanCharset.encode(ch, charsetLower));
        } on ShuyuanUnsupportedCharsetException {
          rethrow;
        } catch (_) {
          out.add(0x3F);
        }
      }
      return out;
    }
  }

  static const String _queryNoEncodeChars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'
      'abcdefghijklmnopqrstuvwxyz'
      '0123456789'
      r'!$&()*+,-./:;=?@[\]^_`{|}~';

  static const String _querySafeChars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'
      'abcdefghijklmnopqrstuvwxyz'
      '0123456789'
      r'_.-~!$%&()*+,/:;=?@[\]^`{|}';

  static const String _formNoEncodeChars =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789*-._';

  String _getAbsoluteUrl(String urlStr) {
    // 对齐 legado NetworkUtils.getAbsoluteURL：先 trim（`{{js}}\n/path`
    // 类模板替换后残留换行，直接 resolve 会被编码成 `/%0A/path` → 400）、
    // `http` / `data:` 原样、`javascript` 开头返回空串，其余按 base 解析。
    // `//host` 协议相对地址由 Uri.resolve 保留页面协议。
    urlStr = urlStr.trim();
    final base = baseUrl;
    if (base == null || base.isEmpty) return urlStr;
    // 绝对地址判定对齐 legado `String.isAbsUrl()`：只认 `http://`/`https://`
    // （大小写不敏感）。旧实现 `startsWith('http')` 把 `httpfoo:bar`、
    // `httpsx://…` 当绝对地址原样返回。
    final lower = urlStr.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return urlStr;
    }
    if (urlStr.startsWith('data:')) return urlStr;
    if (urlStr.startsWith('javascript')) return '';
    // legado 解析 base 前按首个逗号截断（URL 选项后缀残留）。
    final baseNoOption = base.split(',').first;
    // legado 用 java.net.URL(base, relative)：只解析 path，query/fragment
    // 原样保留。Dart Uri.resolve 会把整串重新百分号编码（GBK 查询值会被
    // 改成 UTF-8 字节），故拆出 path 交给 Uri，query/fragment 原样回拼。
    final q = urlStr.indexOf('?');
    final h = urlStr.indexOf('#');
    var split = -1;
    if (q >= 0 && h >= 0) {
      split = q < h ? q : h;
    } else if (q >= 0) {
      split = q;
    } else if (h >= 0) {
      split = h;
    }
    final pathPart = split >= 0 ? urlStr.substring(0, split) : urlStr;
    final suffix = split >= 0 ? urlStr.substring(split) : '';
    if (pathPart.isEmpty && suffix.isEmpty) return baseNoOption;
    try {
      final baseUri = Uri.parse(baseNoOption);
      if (pathPart.isEmpty) {
        // `#frag`：先截掉 base 自带 fragment，保留 query 再接新 fragment。
        if (suffix.startsWith('#')) {
          final hb = baseNoOption.indexOf('#');
          final noFrag =
              hb >= 0 ? baseNoOption.substring(0, hb) : baseNoOption;
          return '$noFrag$suffix';
        }
        // `?query[#frag]`：替换 base 的 query 并丢弃旧 fragment（RFC 3986 /
        // 浏览器与 `Uri.resolve` 同口径；旧实现只切 `#`，把旧 query 与新
        // query 叠成 `?x=1?page=2`，审计 §106.3.1）。实测 Java `new URL`
        // 对 `?query` 还会丢掉 base 路径末段，不采用该遗留行为。
        var cut = baseNoOption.length;
        final qb = baseNoOption.indexOf('?');
        final hb = baseNoOption.indexOf('#');
        if (qb >= 0 && qb < cut) cut = qb;
        if (hb >= 0 && hb < cut) cut = hb;
        return '${baseNoOption.substring(0, cut)}$suffix';
      }
      return '${baseUri.resolve(pathPart)}$suffix';
    } catch (_) {
      return urlStr;
    }
  }

  /// legado `NetworkUtils.getBaseUrl`：http(s) 取下标 9 起首个 `/` 之前的
  /// 部分（保留端口）；其余协议返回 null（保持原 baseUrl）。
  static String? _getBaseUrl(String u) {
    final lower = u.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return null;
    }
    final idx = u.indexOf('/', 9);
    return idx == -1 ? u : u.substring(0, idx);
  }

  /// URL 求值阶段 `java.headerMap` 的种子（legado `AnalyzeUrl.init`）：
  /// 基准把 `source.getHeaderMap(userAgent, hasLoginHeader = true)`
  /// （源 header + 缺省 UA + 登录头）或 `headerMapF` 整体装入 `headerMap`，
  /// 之后 URL 选项 `headers` 逐个覆盖。旧实现只种了选项级 `headerMap`，
  /// 脚本在 `@js:`/选项 js 里读 `java.headerMap` 看不到源声明的 UA/Referer
  /// 与登录头，按 `java.headerMap.get(...)` 做分支或二次计算的源行为失真。
  Map<String, String> _urlEvalHeaderSeed() {
    final out = <String, String>{};
    if (!_headerMapReplaced && source != null) {
      if (source?.header != null && source!.header!.isNotEmpty) {
        try {
          _sourceHeaders().forEach((k, v) => _putHeader(out, k, v));
        } catch (_) {}
      }
      var hasUa = false;
      for (final k in out.keys) {
        if (k.toLowerCase() == 'user-agent') {
          hasUa = true;
          break;
        }
      }
      if (!hasUa) {
        try {
          final ua = HttpFetcher.instance.userAgentForUrl(url);
          if (ua.isNotEmpty) out['User-Agent'] = ua;
        } catch (_) {}
      }
      final activeCtx = ShuyuanSourceContext.current;
      if (activeCtx != null) {
        activeCtx.loginHeader.forEach((k, v) {
          if (k.isNotEmpty) _putHeader(out, k, v);
        });
      }
    }
    headerMap.forEach((k, v) => _putHeader(out, k, v));
    return out;
  }

  /// URL 模板 / `bodyJs` 的脚本求值。
  ///
  /// 异常**原样传播**（对齐 legado `AnalyzeUrl.evalJS`：Rhino 异常不捕获）。
  /// 旧实现 catch 后返回 `currentResult`，坏脚本会被当成可继续的 URL/正文，
  /// 最终发出半展开地址或把未处理响应当成功结果——失败必须可见。
  String _evalJs(String jsCode, dynamic currentResult) {
    final analyzeRule = _urlRule ??= AnalyzeRule(book: ruleData, chapter: chapter);
    // baseUrl 可能在绝对化后被刷新、或 reinitUrl 后变化，每次求值前同步。
    analyzeRule.setBaseUrl(baseUrl);
    // URL 内 JS 的宿主绑定（对齐 legado AnalyzeUrl.evalJS）：
    // 分页偏移（`page-1`）、关键词处理等表达式依赖 page/key。
    try {
      final out = analyzeRule.evalJs(jsCode, currentResult, extraBindings: {
        'page': page,
        'key': key ?? '',
        'speakText': speakText ?? '',
        // legado AnalyzeUrl.evalJS 的听书绑定：speakSpeed/音色/发音人/情感。
        'speakSpeed': speakSpeed ?? 0,
        'currentToneID': currentToneID ?? '',
        'currentSpeakerName': currentSpeakerName ?? '',
        'currentEmotionName': currentEmotionName ?? '',
        'currentEmotionTag': currentEmotionTag ?? '',
        // legado 绑定 `java = this`（AnalyzeUrl 实体），URL 模板脚本读
        // `java.ruleUrl` 拿到的是**当前**规则地址：analyzeJs 期间是原始
        // 模板，之后是展开结果。沙箱不持有宿主对象，按次注入当前值。
        '__syRuleUrl': ruleUrl,
        // URL 求值期 `java.url`/`java.headerMap`/`java.initUrl()` 的当前快照
        //（§157 R41-06）：脚本写入经 `__syUrlEnv` 回传，下方统一写回。
        '__syUrlSeed': <String, dynamic>{
          // 基准 AnalyzeUrl.url 到 analyzeUrl() 才赋值：模板展开阶段为空串，
          // 选项 js / bodyJs 阶段是绝对地址（§157 R41-06）。
          'url': _urlPhaseParsed ? url : '',
          'headers': _urlEvalHeaderSeed(),
        },
        // 调用方追加占位符（如段评的 `paragraph`）：放在内置绑定之后，
        // 同名键覆盖内置值（调用方明确知道自己在覆盖什么）。
        ...extraBindings,
      });
      return out;
    } finally {
      final envJson = analyzeRule.takeJsUrlEnvJson();
      if (envJson != null) {
        try {
          final env = jsonDecode(envJson);
          if (env is Map) {
            final rawHeaders = env['headerMap'];
            if (rawHeaders is Map) {
              headerMap
                ..clear()
                ..addAll(<String, String>{
                  for (final e in rawHeaders.entries)
                    e.key.toString(): e.value?.toString() ?? '',
                });
            }
            final newUrl = env['url']?.toString() ?? '';
            if (_urlPhaseParsed && newUrl.isNotEmpty && newUrl != url) {
              url = newUrl;
            }
            if (env['initUrlCalled'] == true) _urlInitRequested = true;
          }
        } catch (_) {}
      }
    }
  }

  bool get _isValidHttpUrl {
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      return false;
    }
    try {
      final uri = Uri.parse(url);
      return uri.host.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// 组装声明型请求头（源 header + URL 选项 headers + 登录头 + Cookie），
  /// **不发起网络请求**。供视频/音频直链解析：播放器拉 m3u8/分片必须带
  /// 同一套 Referer/UA/Cookie，否则 CDN 403 全程黑屏。
  Map<String, String> resolveRequestHeaders() {
    final out = <String, String>{};
    // 默认请求头：legado BaseSource.getHeaderMap 对源未声明的 UA 补全局默认
    // UA，与 _buildRequestHeaders 的默认头保持同一口径；源 header / 登录头 /
    // URL 选项头随后按原优先级覆盖（大小写不敏感）。
    out['User-Agent'] = HttpFetcher.instance.userAgentForUrl(url);
    out['Accept'] =
        'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8';
    out['Accept-Language'] = 'zh-CN,zh;q=0.9,en;q=0.8';
    if (!_headerMapReplaced && source?.header != null && source!.header!.isNotEmpty) {
      _sourceHeaders().forEach((k, v) => _putHeader(out, k, v));
    }
    final activeCtx = ShuyuanSourceContext.current;
    // 登录头先于 URL 选项头合并（legado BaseSource.getHeaderMap 把
    // loginHeader 并进源 header，选项 headers 最后写入覆盖）——选项头优先。
    if (activeCtx != null && !_headerMapReplaced) {
      activeCtx.loginHeader.forEach((k, v) {
        // legado 登录头 `putAll`：空值项同样覆盖源 header 同名键（R81-02）。
        if (k.isNotEmpty) _putHeader(out, k, v);
      });
    }
    headerMap.forEach((k, v) => _putHeader(out, k, v));
    final cookieJar = activeCtx?.cookieJarEnabled ?? true;
    if (activeCtx != null && cookieJar) {
      final uri = Uri.tryParse(url);
      final overlay = activeCtx.cookiesForHost(
        uri?.host ?? '',
        path: uri?.path ?? '/',
        secure: uri?.scheme.toLowerCase() == 'https',
      );
      if (overlay.isNotEmpty) {
        final overlayStr =
            overlay.entries.map((e) => '${e.key}=${e.value}').join('; ');
        _putHeader(out, 'Cookie',
            _mergeCookieStrings(_headerValue(out, 'Cookie'), overlayStr));
      }
    }
    final sharedCookie =
        cookieJar ? HttpFetcher.instance.cookieHeaderForUrl(url) : null;
    if (sharedCookie != null && sharedCookie.isNotEmpty) {
      _putHeader(out, 'Cookie',
          _mergeCookieStrings(_headerValue(out, 'Cookie'), sharedCookie));
    }
    // 待重放占位符的头部对播放器无意义，剔除而不是把占位符发给 CDN。
    out.removeWhere((_, v) => _hasReplayPlaceholder(v));
    return out;
  }

  /// WebView 分支的 POST 预取（legado `executeStrRequest` 的 POST 分支）：
  /// 先按原 method/body/header 真发一次请求拿到 HTML 与最终地址，再把它交给
  /// WebView 渲染。预取是**原始**响应：不做 bodyJs/sourceRegex 后处理（legado
  /// 在 BackstageWebView 里才跑这两个），也不重复过并发限流（外层已 gate）。
  Future<String> _postPrefetchForWebView({Map<String, String>? headers}) {
    final savedWebView = useWebView;
    final savedSkipRateLimit = skipRateLimit;
    final savedSkipPageCache = skipPageCache;
    final savedBodyJs = bodyJs;
    final savedPrefetch = _webviewPrefetch;
    useWebView = false;
    skipRateLimit = true;
    skipPageCache = true;
    bodyJs = null;
    // 预取只是把 POST 的原始响应交给随后的 WebView 渲染（legado
    // `executeStrRequest` 的 POST 分支）：不做 412 会话建立这类额外请求——
    // 那会在渲染前多发一次站点根请求，并对 POST 再放一次（可能重复提交），
    // 与「渲染前只发一次」的基准不符（审计 UN24）。
    _webviewPrefetch = true;
    // legado `executeStrRequest` 的 POST 分支直接调用 `postForm(...)` /
    // `postJson(body)`，由它们自带 Content-Type：表单固定
    // `application/x-www-form-urlencoded`（无 charset），其余固定
    // `application/json; charset=UTF-8`；请求头里源声明的 Content-Type
    // 在这条路径上不生效。预取走同一个 getStrResponse，explicit headers
    // 会覆盖选项/源声明，需在这里按同一口径强制覆盖，否则「先预取、再
    // 渲染」发出的 POST 与基准（无预取直发）的 Content-Type 不一致。
    Map<String, String>? prefetchHeaders = headers;
    if ((method ?? '').toUpperCase() == 'POST') {
      final blankBody = body == null || body!.trim().isEmpty;
      final useForm =
          (encodedForm != null && encodedForm!.isNotEmpty) || blankBody;
      prefetchHeaders = <String, String>{
        ...?headers,
        'Content-Type': useForm
            ? 'application/x-www-form-urlencoded'
            : 'application/json; charset=UTF-8',
      };
    }
    return getStrResponse(headers: prefetchHeaders).whenComplete(() {
      useWebView = savedWebView;
      skipRateLimit = savedSkipRateLimit;
      skipPageCache = savedSkipPageCache;
      bodyJs = savedBodyJs;
      _webviewPrefetch = savedPrefetch;
    });
  }

  /// 是否处于「WebView POST 预取」阶段（见 [_postPrefetchForWebView]）。
  /// 预取只负责拿到原始响应，额外的会话建立/重试不得插在渲染之前。
  bool _webviewPrefetch = false;

  /// 本次请求实际使用的 Dio（PE202：流式下载与 [getStrResponse] 同源）。
  ///
  /// 源声明 `proxy` 时临时建一个带代理的实例（不污染全局默认 Dio）：HTTP 代理
  /// 走 `findProxy`，SOCKS 走 connectionFactory 握手；代理串无法解析时显式
  /// 直连并留日志，不静默当成 HTTP 代理。
  Dio _dioForRequest() {
    // 代理：源声明的 proxy 字段此前解析但未使用；此处落地——非空时改用带
    // IOHttpClientAdapter(findProxy) 的临时 Dio 发起本次请求，不影响全局默认 Dio。
    final hasProxy = proxy != null && proxy!.isNotEmpty;
    if (hasProxy && dnsIp != null && dnsIp!.trim().isNotEmpty) {
      // legado 在 proxy client 上继续应用 dnsIp；代理链路由代理端解析域名，
      // 本实现无法把 dnsIp 叠加到 CONNECT 隧道上——显式记录而不是静默丢弃。
      AppLog.instance.w(
          '[书源HTTP] 同时声明 proxy 与 dnsIp：代理链路按代理端解析，dnsIp 不生效 $url');
    }
    final Dio dio = hasProxy
        ? (Dio()
          // 与默认 client 一致的超时：代理慢时不能无限等待，也不能沿用
          // Dio 默认的 0（无超时）把整条链路挂死。
          ..options.connectTimeout = _dio.options.connectTimeout
          ..options.sendTimeout = _dio.options.sendTimeout
          ..options.receiveTimeout = _dio.options.receiveTimeout
          ..httpClientAdapter = IOHttpClientAdapter(
            createHttpClient: () {
              final client = HttpClient()
                ..connectionTimeout = _dio.options.connectTimeout;
              final spec = _parsedProxy;
              if (spec == null) {
                // 解析失败/不支持的协议：显式直连（不要拿原始串塞给
                // findProxy，Dart 会把整串当主机名，请求变成必然失败）。
                client.findProxy = (_) => 'DIRECT';
                AppLog.instance.w('[书源HTTP] proxy 无法解析，已直连：$proxy');
              } else if (spec.isSocks) {
                // dart:io 的 findProxy 只认 PROXY/DIRECT（`SOCKS host:port`
                // 会被 SDK 判为非法配置），SOCKS 经 connectionFactory 握手
                // （UN14）。证书放行口径与默认 client 一致：书源站点常见自签。
                bindSocksProxy(
                  client,
                  SocksProxy(
                    host: spec.host,
                    port: spec.port,
                    username: spec.user,
                    password: spec.pass,
                    socks4: spec.type == 'socks4',
                  ),
                  onBadCertificate: (_) => true,
                );
              } else {
                client.findProxy = (_) => 'PROXY ${spec.authority}';
                if (spec.user.isNotEmpty && spec.pass.isNotEmpty) {
                  // legado `proxyAuthenticator`（407 时回 Basic 凭证）。
                  // 用 authenticateProxy 而不是预置请求头：后者会把代理
                  // 账号随请求发给源站。
                  client.authenticateProxy =
                      (host, port, scheme, realm) async {
                    client.addProxyCredentials(host, port, realm ?? '',
                        HttpClientBasicCredentials(spec.user, spec.pass));
                    return true;
                  };
                }
              }
              return client;
            },
          ))
        : _dio;

    return dio;
  }

  /// 构造本次请求实际发出的请求头（PE202：流式下载与 [getStrResponse] 共用）。
  ///
  /// 顺序即优先级：默认浏览器头 → 源 header（UA 单独提取并注册到 HttpFetcher，
  /// 保证 WebView 验证与重试同 UA）→ 登录头 → URL 选项头 → 显式 headers →
  /// per-source Cookie 覆盖层 → 共享 Cookie 罐。
  ///
  /// 含待重放占位符（源 header 的 `@js` 调了 `java.ajax`）时抛异常，由外层
  /// settle 循环重放——带占位符发请求只会拿到 401/空页。
  Map<String, String> _buildRequestHeaders(
    ShuyuanSourceContext? activeCtx,
    Map<String, String>? headers, {
    bool includeRuntimeCookies = true,
  }) {
    final requestHeaders = <String, String>{};
    // 全应用统一 UA（中心真源）：过验证的 UA 与后续 HttpFetcher 重试的
    // UA 必须一致，否则反爬把 Cookie 绑定到 UA+IP，UA 漂移 → Cookie 失效
    // → 验证死循环。最终 UA：默认中心化指纹 UA；若源 header 显式声明 UA
    // （如移动端 UA），则改用源的 UA——移动站点加固反爬后会拒绝桌面 UA。
    // 无论哪种 UA，都按 host 注册到 HttpFetcher，保证 WebView 验证与后续
    // 重试复用同一 UA → 会话 Cookie 绑定一致，避免验证死循环。
    //
    // 默认头不注入 Referer（legado AnalyzeUrl 同样只补 UA/Accept）。replace
    // 头模式（headerMapF）也补缺失的默认值：基准构造期 headerMap 已含
    // getHeaderMap(全局 UA) 的默认头，仅替换源 header/登录头（§134.3.4）。
    requestHeaders['User-Agent'] =
        HttpFetcher.instance.userAgentForUrl(url);
    requestHeaders['Accept'] =
        'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8';
    requestHeaders['Accept-Language'] = 'zh-CN,zh;q=0.9,en;q=0.8';

    if (!_headerMapReplaced &&
        source?.header != null &&
        source!.header!.isNotEmpty) {
      try {
        final sourceHeader = Map<String, String>.from(_sourceHeaders());
        // 源 header 的 User-Agent 必须生效（尊重「源即插件」：源作者配的
        // UA 即意图）。注册时机延后到占位符校验通过之后（§134.3.2）：源
        // header 的 @js 可能用 java.ajax 得到 `__AJAX_n__` 占位符，校验前
        // 注册会把占位符当 host UA 污染 settle 抓取。
        String? sourceUa;
        for (final key in sourceHeader.keys.toList()) {
          if (key.toLowerCase() == 'user-agent') {
            sourceUa = sourceHeader.remove(key);
            break;
          }
        }
        // legado `has(UA_NAME, true)` 以「键是否存在」判定是否补默认 UA：
        // 源显式声明空 UA 也算已声明，保留空串随请求发送，不回退默认 UA
        // （R81-01）。空串必须在 remove 之后写回，否则 forEach 里已无该键。
        if (sourceUa != null) {
          requestHeaders['User-Agent'] = sourceUa;
        }
        sourceHeader.forEach((k, v) => _putHeader(requestHeaders, k, v));
      } catch (_) {}
    }

    // 登录头在 URL 选项头之前合并（legado：loginHeader 属于源 header，
    // 选项 headers 最后写入覆盖）——选项头优先级高于登录头。
    // 替换模式跳过（legado headerMapF 已完全替换登录头来源）。
    if (activeCtx != null && !_headerMapReplaced) {
      activeCtx.loginHeader.forEach((k, v) {
        // legado 登录头 `putAll`：空值项同样生效并覆盖源 header/选项头
        // 的同名键（如 `{"Referer": ""}` 撤下源 Referer，R81-02）。
        if (k.isNotEmpty) _putHeader(requestHeaders, k, v);
      });
    }

    // URL 选项 headers（书源 searchUrl 的 `,{"headers":{...}}` 声明 + POST
    // Content-Type 补全）此前从未并入实际请求，源声明的请求头全部丢失；
    // 此处统一并入（选项头在源 header 之后、显式 headers 参数之前生效）。
    // 替换模式下它是唯一来源（headerMapF 已在构造时并入 headerMap）。
    if (headerMap.isNotEmpty) {
      headerMap.forEach((k, v) => _putHeader(requestHeaders, k, v));
    }

    if (headers != null) {
      headers.forEach((k, v) => _putHeader(requestHeaders, k, v));
    }

    // 自动补出的 POST Content-Type（表单/JSON）只在请求组装时携带，不写回
    // 声明型 headerMap；显式声明/显式 headers 已给出类型时不覆盖（§133.3.3）。
    final autoCt = _autoContentType;
    final existingCt = _headerValue(requestHeaders, 'Content-Type');
    // legado 判 `headerMap["Content-Type"].isNullOrEmpty()`：空串等同未声明，
    // 自动补出的类型覆盖空的登录头/源 header 声明（R81-02 配套）。
    if (autoCt != null && (existingCt == null || existingCt.isEmpty)) {
      _putHeader(requestHeaders, 'Content-Type', autoCt);
    }

    // 请求级 Cookie 覆盖层与共享罐在真正发请求前（并发闸门之后）才合并，
    // 对齐基准 `withLimit { setCookie(); … }`（审计 §119.3.3）；缓存键计算
    // 另用一份独立的副本（见 `_mergeRuntimeCookies` 调用点），不影响原有
    // 「缓存命中不占名额」设计。
    if (includeRuntimeCookies) {
      _applyRuntimeCookies(requestHeaders, activeCtx);
    }

    // 源 header 的 @js 可能调用 java.ajax：首轮拿到的是 __AJAX_n__ 占位符，
    // 真实请求必须等 settle 抓取回填后重放。带着占位符发请求只会得到
    // 401/空页，整条链路归零——此处提前抛出让外层 settle 循环重放。
    if (requestHeaders.values.any(_hasReplayPlaceholder)) {
      throw Exception('请求头含待重放占位符，等待 settle 抓取：$url');
    }

    // 最终 UA（经由源 header / loginHeader / URL 选项头 / 显式 headers 覆盖
    // 之后）注册到 HttpFetcher：WebView 验证、重试与同 host 后续请求才能与
    // 当前请求 UA 一致（§134.3.3）。replace 头模式来自基准 headerMapF 语义，
    // 不注册（保持既有替换语义，§133.3.3/§134.3.3）。
    if (!_headerMapReplaced) {
      final host = Uri.tryParse(url)?.host;
      final finalUa = _headerValue(requestHeaders, 'User-Agent');
      if (host != null &&
          host.isNotEmpty &&
          finalUa != null &&
          finalUa.isNotEmpty) {
        HttpFetcher.instance.registerHostUserAgent(host, finalUa);
      }
    }

    return requestHeaders;
  }

  /// 把 per-source Cookie 覆盖层与共享 Cookie 罐合并进 [requestHeaders]。
  ///
  /// 显式 Cookie（源 header / URL 选项 / 显式 headers）优先于覆盖层，覆盖层
  /// 优先于共享罐（legado 三通道口径）。调用时机在并发闸门之后、真正发请求
  /// 之前——排队期间其它请求轮换的会话 Cookie 才能被本次请求看到（审计
  /// §119.3.3）。`enabledCookieJar` 是 Cookie 总闸，关罐源不读这两层。
  void _applyRuntimeCookies(
    Map<String, String> requestHeaders,
    ShuyuanSourceContext? activeCtx,
  ) {
    if (activeCtx != null && activeCtx.cookieJarEnabled) {
      _mergeCtxCookieOverlay(requestHeaders, url, activeCtx);
    }
    // 复用 HttpFetcher 共享 Cookie 存储：验证系统在 WebView（内置浏览器）里被
    // 通过后，会话 Cookie 已由 HttpBrowserScreen 同步进 HttpFetcher；AnalyzeUrl
    // 用独立 Dio，不读那个 jar，若不回带，验证重试仍会被反爬系统拦截（之前
    // 幻梦ACG「系统安全验证」即因此反复返空列表 / 「该分类暂无内容」）。
    // 首次请求时 jar 为空 → 此步为空操作，无副作用。
    final sharedCookie = (activeCtx == null || activeCtx.cookieJarEnabled)
        ? HttpFetcher.instance.cookieHeaderForUrl(url)
        : null;
    if (sharedCookie != null && sharedCookie.isNotEmpty) {
      _putHeader(
          requestHeaders,
          'Cookie',
          _mergeCookieStrings(
              _headerValue(requestHeaders, 'Cookie'), sharedCookie));
    }
  }

  /// 流式下载到文件（PE202）。
  ///
  /// 与 [getStrResponse] 共用请求头构造与网络档案（源 header / 登录头 / URL
  /// 选项头 / Cookie 覆盖层 / proxy / dnsIp / 同 host 节流），但响应体由 Dio
  /// 直接写入 [savePath]，不驻留内存——归档、音频这类大文件不再整块读进内存。
  ///
  /// [cancelToken] 由调用方持有：取消后 Dio 停止写入并抛异常；未完成的文件由
  /// 调用方按自己的临时文件策略清理（本方法不删，避免与「原子发布」打架）。
  Future<void> downloadToFile(
    String savePath, {
    CancelToken? cancelToken,
    void Function(int received, int total)? onProgress,
  }) async {
    if (!_isValidHttpUrl) {
      throw Exception('Invalid URL: $url');
    }
    final activeCtx = ShuyuanSourceContext.current;
    final requestHeaders =
        _buildRequestHeaders(activeCtx, null, includeRuntimeCookies: false);
    await HttpFetcher.instance.runGate(url);
    _applyRuntimeCookies(requestHeaders, activeCtx);
    final hopCookies = <Map<String, dynamic>>[];
    AppLog.instance.d('[书源HTTP] DOWNLOAD $url → $savePath');
    final Dio dio = _dioForRequest();
    final Options options = Options(
      headers: requestHeaders,
      followRedirects: followRedirects ?? true,
      // 与 getStrResponse 同一 dnsIp 语义（Host/SNI 仍用原域名）；中间跳
      // Set-Cookie 收集槽透传进适配器（审计 §119.3.2）。
      extra: <String, dynamic>{
        BrowserFaithfulHttpClientAdapter.hopCookiesExtraKey: hopCookies,
        if (dnsIp != null && dnsIp!.trim().isNotEmpty)
          BrowserFaithfulHttpClientAdapter.dnsIpExtraKey: dnsIp!.trim(),
      },
    );
    // 与 getStrResponse 同一套容错：HTTP 412 先取站点会话 Cookie 再重试一次；
    // 其余网络异常按 URL 选项 `retry` 重试。Dio 的 download 在出错时默认删除
    // 半截文件，重试不会把两次响应拼在一起。
    var cookiePrimed = false;
    var attempt = 0;
    late Response<dynamic> resp;
    while (true) {
      hopCookies.clear();
      try {
        resp = await dio.download(
          _requestUrl,
          savePath,
          options: options,
          cancelToken: cancelToken,
          onReceiveProgress: onProgress,
        );
        break;
      } on DioException catch (e) {
        if (e.response?.statusCode == 412 &&
            !cookiePrimed &&
            (source?.enabledCookieJar ?? false) &&
            await _primeSessionCookies(dio, url, requestHeaders, activeCtx)) {
          cookiePrimed = true;
          continue;
        }
        attempt += 1;
        if (attempt > retry) rethrow;
      }
    }
    lastStatusCode = resp.statusCode;
    lastFinalUrl = resp.realUri.toString();
    lastStatusMessage = resp.statusMessage ?? '';
    lastResponseHeaders = resp.headers.map;
    _httpRedirected = resp.isRedirect;
    // 下载同样可能下发会话 Cookie（登录后才可取的附件）：先按中间跳地址
    // 逐跳落库，再按跟随后的最终地址归属（与 GET 路径同口径）。
    _storeHopCookies(activeCtx, hopCookies);
    _storeResponseCookies(
        activeCtx, lastFinalUrl ?? resp.realUri.toString(), resp.headers.map);
  }

  Future<String> getStrResponse({
    String? jsStr,
    String? sourceRegex,
    Map<String, String>? headers,
  }) async {
    // legado `AnalyzeUrl.getStrResponseAwait`：声明 URL 选项 `type` 时响应体
    // 改为原始字节的 hex 字符串（音频等二进制内容），且不走 WebView、不做
    // jsStr/sourceRegex/bodyJs 文本后处理。
    final typeHex = requestType != null && requestType!.trim().isNotEmpty;

    // legado `getByteArrayIfDataUri`：`data:…;base64,<载荷>` 不发起 HTTP 请求，
    // 直接取 base64 解码字节（type 选项存在时返回字节 hex）。视频/音频源常把
    // 章节地址写成 data: 携带 aid&cid 等参数，正文脚本再 hexDecodeToString 还原。
    if (url.startsWith('data:')) {
      final dataBytes = _decodeDataUri(url);
      if (dataBytes != null) {
        lastStatusCode = 200;
        lastFinalUrl = url;
        lastResponseBytes = dataBytes;
        return typeHex
            ? _toHex(dataBytes)
            : utf8.decode(dataBytes, allowMalformed: true);
      }
    }

    if (!_isValidHttpUrl) {
      throw Exception('Invalid URL: $url');
    }
    // 元数据随请求走：缓存命中/失败分支不得复用上一条请求的状态。
    // 除 code/headers/finalUrl 外，message/callTime/bytes 也要清——否则
    // WebView 分支（不产生真实响应头）会把上一条请求的 reason phrase 与
    // 耗时带给后续消费者（审计 U29-15）。
    lastStatusCode = null;
    lastResponseHeaders = null;
    lastFinalUrl = null;
    lastStatusMessage = null;
    lastCallTimeMs = null;
    lastResponseBytes = null;
    _httpRedirected = false;

    // 阶段级页面缓存：settle 重放会整段重跑，命中则直接返回上一次的响应
    // （含 jsStr/sourceRegex 后处理结果，故 key 里带上这两项）。
    // 无活动上下文（离线调用/测试）时不缓存。
    // WebView 与 HTTP 分支的 key 都在请求上下文（源 header / 登录头 /
    // Cookie / 选项头）组装完成后计算：同一 URL 换 UA/会话不能复用旧页。
    final activeCtx = ShuyuanSourceContext.current;
    String? webviewCacheKey;

    // legado URL 选项 `webView:true`：页面必须经 WebView 渲染——直连拿到的
    // 多半是 JS 壳。渲染成功直接用渲染 HTML；失败/命中挑战页 → 抛 WebView
    // 异常走可见浏览器回灌（与源级 useWebview 同一条用户路径）。
    // 无头取源失败且平台不支持时也走同一回灌，不会静默返回壳页。
    if (useWebView && !typeHex) {
      // legado BackstageWebView：`javaScript = webJs ?: jsStr` ——
      // URL 选项 webJs 优先，其次调用方传入的页内取值脚本（正文 webJs）。
      // 源 header 与 per-source Cookie 覆盖层透传给 WebView，页面写下的
      // Cookie 回写覆盖层（不写全局 jar）。
      final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
      final webHeaders = <String, String>{};
      if (!_headerMapReplaced) {
        try {
          webHeaders['User-Agent'] = HttpFetcher.instance.userAgentForUrl(url);
        } catch (_) {}
        final rawHeader = source?.header ?? '';
        if (rawHeader.isNotEmpty) {
          try {
            final sourceHeader = Map<String, String>.from(_sourceHeaders());
            // 与下方 HTTP 分支同款语义：源 header 的 User-Agent 必须生效，
            // 且要大小写不敏感地覆盖宿主 UA（源常写成 `user-agent`）。
            // 直接 addAll 会让两个大小写不同的键并存 → WebView 用哪个不确定，
            // registerHostUserAgent 注册到 HttpFetcher 的也仍是宿主 UA。
            String? sourceUa;
            for (final key in sourceHeader.keys.toList()) {
              if (key.toLowerCase() == 'user-agent') {
                sourceUa = sourceHeader.remove(key);
                break;
              }
            }
            // 与 HTTP 分支/legado `has(UA_NAME, true)` 同口径：显式空 UA 保留
            // 空串，不回退宿主默认 UA（R81-01）。
            if (sourceUa != null) {
              webHeaders['User-Agent'] = sourceUa;
            }
            sourceHeader.forEach((k, v) => _putHeader(webHeaders, k, v));
          } catch (_) {}
        }
      }
      // legado BackstageWebView 的 headerMap = 源 header（或 headerMapF）
      // + 登录头 + URL 选项 headers 的并集（选项头最后写入、优先级最高）；
      // 显式 headers 参数与 HTTP 分支同序补上。
      if (activeCtx != null && !_headerMapReplaced) {
        activeCtx.loginHeader.forEach((k, v) {
          if (k.isNotEmpty) _putHeader(webHeaders, k, v);
        });
      }
      headerMap.forEach((k, v) => _putHeader(webHeaders, k, v));
      if (headers != null) {
        headers.forEach((k, v) => _putHeader(webHeaders, k, v));
      }
      // Cookie 覆盖层推迟到并发闸门之后再合并（基准 `withLimit` 内才读
      // CookieStore，审计 §119.3.3）；缓存键先用带 Cookie 的副本算，保持
      // 「同 URL 换会话必须重新渲染」。
      Map<String, String>? webviewKeyHeaders;
      if (activeCtx != null) {
        webviewKeyHeaders = Map<String, String>.from(webHeaders);
        _applyRuntimeCookies(webviewKeyHeaders, activeCtx);
      }
      webviewCacheKey = activeCtx == null
          ? null
          : _pageCacheKey(jsStr, sourceRegex ?? _injectedSourceRegex,
              webviewKeyHeaders ?? webHeaders);
      // skipPageCache（同脚本重复 java.ajax 的 DUP 标记 / 登录检查 / HEAD 探测）
      // 必须绕过阶段缓存，与 HTTP 分支同口径（审计 §133.3.1）。
      if (activeCtx != null && webviewCacheKey != null && !skipPageCache) {
        final hit = activeCtx.pageCache[webviewCacheKey];
        if (hit != null) {
          // 重放命中：恢复该响应当初的最终地址（legado 重放=重跑，res.url 不变）。
          lastFinalUrl = activeCtx.pageCacheFinalUrl[webviewCacheKey];
          // WebView 渲染结果没有 HTTP 状态/响应头/原始字节：清掉上一次请求
          // 的残留，避免 loginCheck/字节消费者读到别人的响应（同 HTTP 分支）。
          lastStatusCode = activeCtx.pageCacheStatus[webviewCacheKey];
          lastStatusMessage = activeCtx.pageCacheMessage[webviewCacheKey];
          lastResponseHeaders = activeCtx.pageCacheHeaders[webviewCacheKey];
          lastResponseBytes = activeCtx.pageCacheBytes[webviewCacheKey];
          // 与 HTTP 分支同款：记录本次响应对应的缓存键，loginCheck 重取前
          // 才会被精确撤销（否则重取命中旧墙页/旧登录态）。
          _lastCacheKey = webviewCacheKey;
          // 缓存命中不占并发名额（legado 只对真实访问 withLimit）；WebView
          // 渲染不产生 30x 重定向事实，标志位保持本请求的缺省值。
          _httpRedirected = activeCtx.pageCacheRedirect[webviewCacheKey] ?? false;
          AppLog.instance.d('[书源HTTP] 阶段缓存命中 $url');
          return hit;
        }
      }
      // legado getStrResponseAwait 的 withLimit 同时覆盖 WebView 与直连取数；
      // skipRateLimit（java.ajaxAll 批请求）整批放行。放在缓存判定之后：
      // 命中缓存的重复请求不应排队等并发窗口。
      final rateKey = source?.bookSourceUrl ?? url;
      if (!skipRateLimit) {
        await ConcurrentRateLimiter.gate(
            ConcurrentRateLimiter.effectiveRate(source?.concurrentRate, rateKey),
            rateKey);
      }
      _applyRuntimeCookies(webHeaders, activeCtx);
      // 与下方 HTTP 分支同款护栏：源 header 的 @js 可能调用 java.ajax，首轮
      // 拿到的是 __AJAX_n__ 占位符（`__WEBVIEW_n__` 同理）。带着占位符进
      // WebView 既取不到真页，还会把占位符 UA 按 host 注册进 HttpFetcher
      // 污染后续请求——注册/抓取前提前抛出让外层 settle 重放。
      if (webHeaders.values.any(_hasReplayPlaceholder)) {
        throw Exception('请求头含待重放占位符，等待 settle 抓取：$url');
      }
      final ua = _headerValue(webHeaders, 'User-Agent');
      if (host.isNotEmpty && ua != null && ua.isNotEmpty) {
        HttpFetcher.instance.registerHostUserAgent(host, ua);
      }
      // legado `executeStrRequest`：method 为 POST 且要走 WebView 时，先按原
      // body/header 真发一次 POST，再用响应 HTML 与最终地址渲染。POST 壳页
      // 常常靠 body 里的参数/令牌决定内容，直接把请求地址交给 WebView 只会
      // 发成 GET，落到空壳或验证页。
      var renderUrl = _requestUrl;
      String? renderHtml;
      if ((method ?? 'GET').toUpperCase() == 'POST') {
        renderHtml = await _postPrefetchForWebView(headers: headers);
        final prefetchUrl = lastFinalUrl;
        if (prefetchUrl != null && prefetchUrl.isNotEmpty) {
          renderUrl = prefetchUrl;
        }
        if (renderHtml.isEmpty) renderHtml = null;
      }
      final webviewWatch = Stopwatch()..start();
      final result = await ShuyuanWebviewFetcher.fetch(
        // WebView 与 HTTP 分支同源取数：GET 用编码后的 query（旧实现编码
        // 直接改写 url，行为等价；raw 非 ASCII 参数在 WebView2/OHOS 上
        // 可能被丢弃）。POST 已在上方预取，这里以预取到的最终地址与 HTML
        // 渲染（legado BackstageWebView(url = res.url, html = res.body)）。
        url: renderUrl,
        html: renderHtml,
        js: webJs ?? jsStr,
        delayMs: webViewDelayTime,
        headers: webHeaders,
        // legado：sourceRegex 由 BackstageWebView 在资源/导航层整串嗅探，
        // 命中即返回资源 URL 作为正文（不是对渲染后的 HTML 再做捕获组正则）。
        sourceRegex: sourceRegex ?? _injectedSourceRegex,
        overrideUrlRegex: overrideUrlRegex,
      ).timeout(const Duration(seconds: 60));
      final rendered = result?.html ?? '';
      // 先回写 Cookie 再判定是否抛错（legado `onPageFinished` 首行
      // `setCookie(url)`）：渲染为空（JS 超时/未就绪）时页面已写入的
      // 会话 Cookie 若被跳过，后续重取仍拿空结果；挑战页分支同样依赖它。
      if (activeCtx != null && activeCtx.cookieJarEnabled && result != null) {
        for (final e in result.cookieHeaders.entries) {
          activeCtx.syncCookies(e.key, e.value);
        }
      }
      if (rendered.isEmpty) {
        throw VerificationRequiredException(
          url: url,
          body: '',
          statusCode: null,
          preferWebView: true,
          webJs: webJs,
        );
      }
      // WebView 没有可读状态行与响应头：按基准写 200/OK 并回填本次耗时，
      // 让 `ajaxTestAll` 的 ct 与脚本里的 `res.code()/message()` 不再读到
      // 上一条请求的残留（审计 U29-15）。
      lastStatusCode = 200;
      lastStatusMessage = 'OK';
      lastResponseHeaders = const <String, List<String>>{};
      lastCallTimeMs = webviewWatch.elapsedMilliseconds;
      // 采用渲染后的最终 URL（与 HTTP 分支 `lastFinalUrl = response.realUri`
      // 同语义）：settleAjax 元数据重放与「最终 URL」约定都依赖它。只接受
      // 绝对 http(s) + 非空 host；空值、about:、data: 一律忽略。不改 `url`
      // 字段——请求地址保持源声明值。
      final renderedFinalUrl = result?.finalUrl.trim() ?? '';
      if (renderedFinalUrl.isNotEmpty) {
        final finalUri = Uri.tryParse(renderedFinalUrl);
        if (finalUri != null &&
            (finalUri.scheme == 'http' || finalUri.scheme == 'https') &&
            finalUri.host.isNotEmpty) {
          lastFinalUrl = renderedFinalUrl;
          // WebView 页面发生跳转（渲染后最终地址与请求地址不同）：置重定向
          // 事实，供整页回退的 bookUrl 走最终地址、并随阶段缓存重放
          //（基准 BackstageWebView 的 shouldOverrideUrlLoading 维护
          // isRedirect，审计 §127.3.3）。loginCheck 改写 lastFinalUrl 不经过
          // 本分支，不会误置（保持 L29-11）。
          if (renderedFinalUrl != renderUrl) _httpRedirected = true;
        }
      }
      if (_looksLikeVerificationChallenge(rendered)) {
        throw VerificationRequiredException(
          url: url,
          body: rendered,
          statusCode: null,
          preferWebView: true,
          webJs: webJs,
        );
      }
      final sniffedUrl = result?.matchedUrl;
      var out = rendered;
      if (sniffedUrl != null && sniffedUrl.isNotEmpty) {
        // legado `BackstageWebView`：sourceRegex 命中后正文 = 命中 URL，
        // 不再对 HTML 做二次正则（旧实现对已命中结果再跑捕获组，可能把
        // 媒体地址改写成空串/片段）。
        out = sniffedUrl;
      } else if (sourceRegex != null && sourceRegex.isNotEmpty) {
        try {
          final regex = RegExp(sourceRegex, dotAll: true);
          final m = regex.firstMatch(out);
          if (m != null) out = m.groupCount > 0 ? (m.group(1) ?? out) : out;
        } catch (_) {}
      }
      if (activeCtx != null && webviewCacheKey != null && !skipPageCache) {
        _lastCacheKey = webviewCacheKey;
        activeCtx.pageCachePut(webviewCacheKey, out,
            finalUrl: lastFinalUrl, redirected: _httpRedirected);
      }
      lastResponseBytes = Uint8List.fromList(utf8.encode(out));
      return out;
    }

    final requestHeaders =
        _buildRequestHeaders(activeCtx, headers, includeRuntimeCookies: false);

    // HTTP 分支阶段缓存：请求头（含源 header 的 @js 求值结果与请求时的
    // Cookie 快照）参与 key，避免 settle 重放时把旧头取到的响应错配给新头
    // 请求。真正发请求的 Cookie 会在并发闸门后重新合并（审计 §119.3.3）。
    final effectiveSourceRegex = sourceRegex ?? _injectedSourceRegex;
    Map<String, String>? cacheKeyHeaders;
    if (activeCtx != null) {
      cacheKeyHeaders = Map<String, String>.from(requestHeaders);
      _applyRuntimeCookies(cacheKeyHeaders, activeCtx);
    }
    final cacheKey = activeCtx == null
        ? null
        : _pageCacheKey(jsStr, effectiveSourceRegex, cacheKeyHeaders!);
    if (activeCtx != null && cacheKey != null && !skipPageCache) {
      final hit = activeCtx.pageCache[cacheKey];
      if (hit != null) {
        // 重放命中：恢复该响应当初的最终地址（legado 重放=重跑，res.url 不变）。
        lastFinalUrl = activeCtx.pageCacheFinalUrl[cacheKey];
        // 状态码/原因短语/响应头/原始字节一并恢复：只还原正文会让
        // loginCheck 的 `result.code()`、字节消费者读到上一次请求的残留值。
        lastStatusCode = activeCtx.pageCacheStatus[cacheKey];
        lastStatusMessage = activeCtx.pageCacheMessage[cacheKey];
        lastResponseHeaders = activeCtx.pageCacheHeaders[cacheKey];
        final cachedBytes = activeCtx.pageCacheBytes[cacheKey];
        lastResponseBytes = cachedBytes;
        // 30x 事实也是响应身份的一部分：复用过 30x 的响应当非重定向会让
        // `bookUrlPattern` / 相对基址在重放轮走错分支（legado 由
        // `priorResponse` 还原，重放等价于重跑）。
        _httpRedirected = activeCtx.pageCacheRedirect[cacheKey] ?? false;
        AppLog.instance.d('[书源HTTP] 阶段缓存命中 $url');
        return hit;
      }
    }

    String body;
    // 重定向中间跳 Set-Cookie 收集槽（每次尝试开始清空，审计 §119.3.2）：
    // 放在外层 try 之前，失败 attempt 重抛时外层异常兜底也能补存（§155 R39-01）。
    final hopCookies = <Map<String, dynamic>>[];
    try {
      // 同 host 节流 + 验证冷却（复用 HttpFetcher 闸门）：书源链路用独立 Dio，
      // 若不过闸门，目录分页/详情/推荐背靠背连发会触发 Cloudflare 临时挑战
      // （笔趣阁反代即因此循环弹验证）。长目录变慢由渐进批次保障首屏体验。
      await HttpFetcher.instance.runGate(url);
      AppLog.instance.d('[书源HTTP] ${method?.toUpperCase() ?? 'GET'} $url');

      final Dio dio = _dioForRequest();

      Options buildOptions({String? httpMethod}) => Options(
            method: httpMethod,
            headers: requestHeaders,
            responseType: ResponseType.bytes,
            followRedirects: followRedirects ?? true,
            // legado UrlOption.dnsIp / 中间跳 Cookie 收集槽：经 Options.extra
            // 交给 BrowserFaithfulHttpClientAdapter（Host/SNI 仍用原域名）。
            extra: <String, dynamic>{
              BrowserFaithfulHttpClientAdapter.hopCookiesExtraKey: hopCookies,
              if (dnsIp != null && dnsIp!.trim().isNotEmpty)
                BrowserFaithfulHttpClientAdapter.dnsIpExtraKey:
                    dnsIp!.trim(),
            },
            // 不跟随重定向时 3xx 是正常结果（Location 头即脚本要的答案），
            // 不能按错误抛出。
            validateStatus: (status) => status != null &&
                (status >= 200 && status < 300 ||
                    (followRedirects == false && status >= 300 && status < 400)),
          );

      // concurrentRate 限速（legado ConcurrentRateLimiter 等效，书源侧
      // 包装——按源计数，媒体源链路零影响）。运行期 putConcurrent 覆盖优先；
      // skipRateLimit（java.ajaxAll 批请求）整批放行。legado `type=hex` 的
      // getStrResponseAwait 经 getByteArrayAwait → getResponseAwait 仍进入
      // `concurrentRateLimiter.withLimit`，所以同样占并发名额（§128.3.7 更正
      // 旧结论；type 只影响响应体/后处理，不参与限流判断）。
      final rateKey = source?.bookSourceUrl ?? url;
      if (!skipRateLimit) {
        await ConcurrentRateLimiter.gate(
            ConcurrentRateLimiter.effectiveRate(source?.concurrentRate, rateKey),
            rateKey);
      }
      // 基准 `withLimit { setCookie(); … }`：排队期间会话 Cookie 可能已被
      // 其它请求轮换，进闸后再合并最新覆盖层与共享罐（审计 §119.3.3）。
      // 每个 attempt 发起前都从基线显式 Cookie 重新组装：失败 attempt 下发
      // 的新 Cookie 立即落库后，下一次重试的 Cookie 头才能带上并覆盖旧值
      //（§155 R39-01）。
      final baseCookie = _headerValue(requestHeaders, 'Cookie');
      void refreshRuntimeCookies() {
        if (baseCookie == null) {
          requestHeaders.removeWhere((k, _) => k.toLowerCase() == 'cookie');
        } else {
          _putHeader(requestHeaders, 'Cookie', baseCookie);
        }
        _applyRuntimeCookies(requestHeaders, activeCtx);
      }
      refreshRuntimeCookies();

      Response<List<int>>? response;
      var attempt = 0;
      var cookiePrimed = false;
      // 实际请求地址（GET/HEAD）：legado 用 `urlNoQuery + encodedQuery`，
      // `url` 字段保持模板展开后的原文；POST 用 `urlNoQuery` +
      // `encodedForm`（表单）或 body 原文。
      final requestUrl = _requestUrl;
      final requestWatch = Stopwatch()..start();
      // 总调用截止（审计 UN12）：整体时限覆盖建连、写入、首字节、读取与重试
      // 预算；到点主动 cancel 在飞请求，不让连接和回调继续跑。
      // 有阶段截止时以它为准（resolver 登记在 ctx 上），否则用默认预算。
      final DateTime callDeadline =
          activeCtx?.phaseDeadline ?? DateTime.now().add(httpCallBudget);
      final CancelToken callCancel = CancelToken();
      final Duration callRemain = callDeadline.difference(DateTime.now());
      final Timer callTimer = Timer(
        callRemain.isNegative ? Duration.zero : callRemain,
        () {
          if (!callCancel.isCancelled) {
            callCancel.cancel('总调用超时: $url');
          }
        },
      );
      // 协作取消（审计 U32）：搜索换关键词/退出页面时上层只置一个探针，
      // 这里轮询它并取消在飞请求——不用把 CancelToken 逐层传下来。
      final bool Function()? cancelProbe = activeCtx?.cancelProbe;
      // 下载暂停/取消同样要能中断在飞请求：下载探针挂在 Zone 上，只有
      // 下载执行体内发起的请求看得到（不误伤用户同时浏览的其它页面）。
      final bool watchDownloadAbort = DownloadAbort.hasProbeHere();
      Timer? probeTimer;
      if (cancelProbe != null || watchDownloadAbort) {
        probeTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
          if (callCancel.isCancelled) return;
          if (cancelProbe?.call() ?? false) {
            callCancel.cancel('已取消（搜索已切换或页面已退出）: $url');
          } else if (watchDownloadAbort && DownloadAbort.requestedHere()) {
            callCancel.cancel('已取消（下载已暂停或移除）: $url');
          }
        });
      }
      try {
      while (true) {
        hopCookies.clear();
        try {
          final m = method?.toUpperCase();
          if (m == 'POST') {
            // `_syRawBody` 用字节载荷：Dio 的 ImplyContentTypeInterceptor 会
            // 给 String 载荷补 application/json，legado RequestBody.create
            // (null, body) 则是无 Content-Type 的原文发送。
            final payload = _syRawBody
                ? utf8.encode(this.body ?? '')
                : (encodedForm ?? this.body);
            response = await dio.post<List<int>>(
              urlNoQuery.isEmpty ? url : urlNoQuery,
              data: payload,
              options: buildOptions(),
              cancelToken: callCancel,
            );
          } else if (m == 'HEAD') {
            response = await dio.head<List<int>>(
              requestUrl,
              options: buildOptions(),
              cancelToken: callCancel,
            );
          } else if (m != null && m != 'GET') {
            // okhttp3 垫片的 PUT/DELETE/PATCH/OPTIONS：legado 用真实 OkHttp
            // 原样发送方法与请求体（不做表单编码、不降级 GET）。请求体优先
            // 取二进制通道（`_syBodyB64`），其次 jsoup 表单编码结果（带
            // charset 时）或按原文发送 body。
            final textBody = encodedForm ?? this.body;
            final payload = _bodyB64 != null
                ? base64Decode(_bodyB64!)
                : (textBody == null ? null : utf8.encode(textBody));
            response = await dio.request<List<int>>(
              requestUrl,
              data: payload,
              options: buildOptions(httpMethod: m),
              cancelToken: callCancel,
            );
          } else {
            response = await dio.get<List<int>>(
              requestUrl,
              options: buildOptions(),
              cancelToken: callCancel,
            );
          }
          break;
        } on DioException catch (e) {
          // 总截止到点主动取消：不再走重试（令牌已失效，重试只会立刻再抛）。
          if (callCancel.isCancelled) {
            throw ShuyuanDeadlineExceededException(
                '书源请求超出总调用截止（${httpCallBudget.inSeconds}s 或阶段预算）: $url');
          }
          // 失败 attempt 的 Cookie 先落库：基准 Cookie 拦截器对任何状态码
          // 无差别保存（且按该跳真实地址归属），重试 attempt / 后续请求才
          // 能看到首响应下发的会话 Cookie（§155 R39-01）。中间跳按收集槽
          // 逐跳归属，末响应按最终地址（不是起始 url）。
          _storeHopCookies(activeCtx, hopCookies);
          final errResp = e.response;
          if (errResp != null) {
            _storeResponseCookies(
              activeCtx,
              _responseRealUrl(errResp, url),
              errResp.headers.map,
            );
          }
          // HTTP 412 风控（缺站点会话 Cookie）：先访问站点根域取首页下发的
          // 种子 Cookie（浏览器同款会话建立方式），并把新 Cookie 并入请求头，
          // 再原请求重试一次。站点根按上下文去重；取不到 Cookie 不重试。
          if (e.response?.statusCode == 412 &&
              !cookiePrimed &&
              !_webviewPrefetch &&
              (source?.enabledCookieJar ?? false) &&
              await _primeSessionCookies(dio, url, requestHeaders, activeCtx)) {
            cookiePrimed = true;
            refreshRuntimeCookies();
            continue;
          }
          // legado OkHttpUtils 不按状态码抛错：非 2xx 的响应（含空体
          // 404/500——审计 U11 最小对齐口径，规则层拿空串而非「网络请求
          // 失败」）原样交给解析。401/403 是验证/鉴权例外，空体无解析
          // 价值——两者仍走下方异常路径（登录墙检测为有意超集，保留）。
          final errStatus = e.response?.statusCode;
          final errData = e.response?.data;
          if (errStatus != null &&
              errStatus >= 400 &&
              errStatus != 401 &&
              errStatus != 403) {
            final errResponse = e.response!;
            response = Response<List<int>>(
              requestOptions: errResponse.requestOptions,
              data: errData is List<int> ? errData : const <int>[],
              statusCode: errStatus,
              statusMessage: errResponse.statusMessage,
              headers: errResponse.headers,
              redirects: errResponse.redirects,
              isRedirect: errResponse.isRedirect,
              extra: errResponse.extra,
            );
            // legado `OkHttpUtils`：非 2xx 同样按 `retry` 重发（循环到
            // isSuccessful 才返回），最终返回最后一次响应。声明了 retry 的
            // 源多拿几次机会；未声明（retry=0）时行为与旧实现一致。
            attempt += 1;
            if (attempt > retry) break;
            refreshRuntimeCookies();
            continue;
          }
          // retry：书源 URL 选项声明的重试次数（网络异常/连接失败重试；
          // 验证挑战异常不在此层——由下方挑战检测分支处理）。
          attempt += 1;
          if (attempt > retry) rethrow;
          refreshRuntimeCookies();
        }
      }
      } finally {
        // 成功/失败/重试耗尽都停掉定时器：它持有 CancelToken，留着会继续
        // 计时并在稍后 cancel 一个已经结束的调用（噪声日志）。
        callTimer.cancel();
        probeTimer?.cancel();
      }

      final bytes = Uint8List.fromList(response.data ?? <int>[]);
      lastResponseBytes = bytes;
      lastStatusCode = response.statusCode;
      lastStatusMessage = response.statusMessage ?? '';
      lastCallTimeMs = requestWatch.elapsedMilliseconds;
      lastResponseHeaders = response.headers.map;
      lastFinalUrl = response.realUri.toString();
      // 网络层的重定向事实只在 HTTP 分支记录（Dio `isRedirect` 由适配器的
      // 30x 计数得出）；WebView 渲染与 loginCheck 替换不参与。
      _httpRedirected = response.isRedirect;
      // 重定向中间跳的 Set-Cookie 按各跳地址先落库（会话 Cookie 常由 302
      // 中间跳下发；审计 §119.3.2），末跳再按最终地址归属。
      _storeHopCookies(activeCtx, hopCookies);
      // Set-Cookie 归属**跟随后**的地址（legado 用 `response.request.url`）：
      // 跨站 302 下发的会话 Cookie 挂到起始 host 会带不上，登录态直接丢。
      _storeResponseCookies(
          activeCtx, lastFinalUrl ?? response.realUri.toString(),
          response.headers.map);
      final contentType = _extractHeaderValue(
        response.headers['content-type'],
      );
      String charsetLabel;
      if (typeHex) {
        body = _toHex(bytes);
        charsetLabel = 'hex';
      } else {
        final decoded = _decodeBodyDetailed(bytes, charset, contentType);
        body = decoded.text;
        charsetLabel = decoded.charset;
      }
      AppLog.instance.d(
          '[书源HTTP] ← ${response.statusCode} ${body.length}字符 '
          'charset=$charsetLabel');

      // 解码后统一检测「验证/反爬挑战页」（覆盖 Cloudflare、以及 PTCMS 等站点
      // 自带的「系统安全验证」等）。命中则抛 [VerificationRequiredException]，
      // 交由既有 WebView 验证回灌流程过验证，而非静默返回空结果或抛普通异常被上层吞掉。
      // type=hex 的二进制响应不做文本挑战检测。
      // 注意：webJs 选项只在 WebView 分支消费（legado `AnalyzeUrl`：直连
      // 拿到响应后直接走规则解析，不因 webJs 声明强制转 WebView；
      // webJs 的页面内执行由 useWebView 分支与挑战回灌各自携带）。
      if (!typeHex && _looksLikeVerificationChallenge(body)) {
        throw VerificationRequiredException(
          url: url,
          body: body,
          statusCode: response.statusCode,
          preferWebView: useWebView,
          webJs: webJs,
        );
      }

      // legado AnalyzeUrl：XML 响应且正文未带声明时补 `<?xml version="1.0"?>`；
      // 原实现该分支先于 bodyJs 命中（补声明时不执行 bodyJs）。
      // 基准 `contentType.matches(xmlContentTypeRegex)` 是整串匹配；Dart 的
      // `hasMatch` 是部分匹配，必须锚定整串，否则 `x-application/xml`、
      // `application/octet-stream; text/xml` 类畸形/复合头会被误判为 XML，
      // 导致补声明并跳过 bodyJs（R71-01）。
      final isXmlResponse = contentType != null &&
          RegExp(r'^(?:application|text)/\w*\+?xml.*$').hasMatch(contentType);
      if (!typeHex &&
          isXmlResponse &&
          !body.trim().toLowerCase().startsWith('<?xml')) {
        body = '<?xml version="1.0"?>$body';
      } else if (!typeHex && bodyJs != null && bodyJs!.trim().isNotEmpty) {
        // legado bodyJs：响应体作为 `result` 再过一遍 JS（JSON 解包等）。
        final rawBody = body;
        body = _evalJs(bodyJs!, rawBody);
        // legado `AnalyzeUrl.evalJS`（AnalyzeUrl.kt:523-525）：bodyJs 里的
        // `java.initUrl()` 在调用点同步重跑 URL 模板。沙箱 JS 不能回调宿主，
        // `_evalJs` 只记标记（§157 R41-06）；这里补上消费：按基准重解析后
        // 用同一份原始响应体重放一次 bodyJs，使 `java.initUrl(); java.url` 这类在
        // initUrl() 之后读取新地址/请求头的脚本拿到重算结果（R73-02）。
        // 重放只做一次（与 loginCheck 的沙箱重放同形）；若脚本在 initUrl
        // 之前有非幂等副作用（自增变量等），可能叠加一次。
        if (_urlInitRequested) {
          _urlInitRequested = false;
          url = _rawUrl;
          _initUrl();
          body = _evalJs(bodyJs!, rawBody);
          // 第二遍里再次调用 initUrl() 不再回跳（防递归）。
          _urlInitRequested = false;
        }
      }

      // legado `AnalyzeUrl`：`url` 字段只在 analyzeUrl() 里赋值，重定向后
      // **不改写**——最终地址由 `StrResponse.url`（本实现的 lastFinalUrl）
      // 单独暴露。旧实现把 `redirects.last.location` 写回 url，Dio 的
      // location 可能是相对路径，写回后 resolveRequestHeaders/二次请求
      // 都拿到相对地址（WebView 分支一直是「不改 url」的语义）。
    } on DioException catch (e) {
      AppLog.instance.w('[书源HTTP] Dio异常 ${e.response?.statusCode} $url');
      final status = e.response?.statusCode;
      // 错误响应（403 挑战页 / 重定向等）同样可能携带 Set-Cookie
      //（如防爬系统在挑战页下发校验 cookie），先落库再判定异常类型，
      // 让后续验证重试/下一请求能回放（legado 拦截器对状态码无差别保存）。
      // 归属地址用响应真实最终地址（旧实现传起始 url，跨站跳转后会话
      // Cookie 挂错 host，§155 R39-01）；中间跳 Slot 补落库。
      _storeHopCookies(activeCtx, hopCookies);
      final errResp = e.response;
      _storeResponseCookies(
        activeCtx,
        errResp == null
            ? (lastFinalUrl ?? url)
            : _responseRealUrl(errResp, lastFinalUrl ?? url),
        errResp?.headers.map,
      );
      // 非 2xx 也可能是「验证 / 反爬挑战页」：PTCMS「系统安全验证」常以 403
      // 返回挑战 HTML，此时 validateStatus 已拒收、请求体被丢给上层前必须先过
      // 一遍挑战检测；否则异常类型不对（普通 Exception 而非
      // VerificationRequiredException），验证链路不会触发 → 列表空 + 不跳 WebView。
      final errData = e.response?.data;
      if (errData is List<int> && errData.isNotEmpty) {
        final decoded = _decodeBody(
          Uint8List.fromList(errData),
          charset,
          _extractHeaderValue(e.response?.headers['content-type']),
        );
        if (_looksLikeVerificationChallenge(decoded)) {
          throw VerificationRequiredException(
            url: url,
            body: decoded,
            statusCode: status,
          );
        }
      }
      // 状态码 401/403 一律按验证处理（与 VerificationDetector 语义对齐）：
      // CF 临时挑战可能返回短壳/空体 403，不命中挑战特征也必须进验证流程，
      // 否则从历史/浏览任一入口撞 403 都成死错误（无验证入口、一直加载）。
      if (status == 401 || status == 403) {
        throw VerificationRequiredException(
          url: url,
          body: '',
          statusCode: status,
        );
      }
      throw Exception('网络请求失败[$status]：$url，${e.message}');
    } catch (e) {
      // 关键：验证异常必须原样透传，绝不能包成普通 Exception。否则上层
      // VerificationNavigator.isVerificationError 判定失败 → 不跳 WebView，
      // 列表解析空壳 → 没封面、也不触发验证（幻梦ACG _guard 滑块挑战即此坑）。
      if (e is VerificationRequiredException) rethrow;
      // 登录失效同理：类型透传供上层识别并引导用户完成书源登录。
      if (e is ShuyuanLoginRequiredException) rethrow;
      throw Exception('网络请求失败：$url，${e.toString()}');
    }

    // legado：jsStr 仅在 WebView 路径作为页内脚本消费（Java 直连分支不处理），
    // 此处保持一致；sourceRegex 在直连分支继续应用（NexHub 既有扩展语义）。
    if (!typeHex &&
        effectiveSourceRegex != null &&
        effectiveSourceRegex.isNotEmpty) {
      try {
        final regex = RegExp(effectiveSourceRegex, dotAll: true);
        final match = regex.firstMatch(body);
        if (match != null) {
          if (match.groupCount > 0) {
            body = match.group(1) ?? body;
          } else {
            body = match.group(0) ?? body;
          }
        }
      } catch (_) {}
    }

    if (activeCtx != null && cacheKey != null && !skipPageCache) {
      _lastCacheKey = cacheKey;
      activeCtx.pageCachePut(
        cacheKey,
        body,
        finalUrl: lastFinalUrl,
        statusCode: lastStatusCode,
        statusMessage: lastStatusMessage,
        headers: lastResponseHeaders,
        bytes: lastResponseBytes,
        redirected: _httpRedirected,
      );
    }
    return body;
  }

  /// loginCheck 重放安全阀（legado `WebBook.loginCheck` 的独立超时口径）。
  ///
  /// 审计 U29-18：旧值硬编码 60 秒、与 resolver 的阶段预算（120 秒）互不
  /// 相干，且耗尽时静默退出——仍有新请求在收敛的链会被无声截断。这里做成
  /// 显式可配置项：调用方传入阶段截止时间时取更早者（共享同一截止语义），
  /// 触发截断时写日志，避免把「超预算」误当成「检查完成」。
  static Duration loginCheckBudget = const Duration(seconds: 60);

  /// 单次 HTTP 调用的**总**时限（审计 UN12）。
  ///
  /// Dio 的 `connectTimeout`/`receiveTimeout` 分别只管建连与「两个数据块之间」
  /// 的间隔：服务端慢速滴灌（每 10 秒一个字节）可以让一次调用拖到分钟级，
  /// 外层 Future 超时也不会真正取消底层连接。这里给整次调用（含重试）一个
  /// 上限，到点主动 cancel 在飞请求。
  ///
  /// 取 90 秒：比 resolver 阶段预算（120s）短，留出重放与收尾的余量；源声明
  /// 的超长分页请求仍受阶段预算约束。
  static Duration httpCallBudget = const Duration(seconds: 90);

  /// 入口级 loginCheck（legado WebBook 五个 await 入口的 `check` 语义）：
  /// 书源声明 loginCheckJs 时，对**首响应**求值一次并返回可能被改写的响应体。
  /// 仅在 WebBook 入口调用——分页、目录翻页、loginCheck 内部重取都不再触发，
  /// 且脚本看到的 `url()`/`headers()` 是本次响应的最终地址与真实响应头。
  ///
  /// [deadline] 是调用方（resolver 阶段）的剩余预算；与
  /// [loginCheckBudget] 取更早者，让检查不会越过所在阶段的总时限。
  Future<String> applyLoginCheck(String body, {DateTime? deadline}) async {
    final checkJs = source?.loginCheckJs;
    if (checkJs == null || checkJs.trim().isEmpty) return body;
    // 首取刚写入的阶段缓存先撤掉：检查脚本里的 getStrResponse() 必须走
    // 真实重取（legado 无阶段缓存），否则只会拿回同一个响应。
    final staged = _lastCacheKey;
    if (staged != null) {
      _lastCacheKey = null;
      ShuyuanSourceContext.current?.pageCacheRemove(staged);
    }
    final outcome = await _runLoginCheck(
      checkJs,
      lastStatusCode ?? 200,
      body,
      responseUrl: lastFinalUrl ?? url,
      responseHeaders: lastResponseHeaders,
      responseMessage: lastStatusMessage,
      callTimeMs: lastCallTimeMs,
      // 调用方未显式传截止时间时，复用当前阶段的截止（resolver 登记在
      // ctx 上），让检查与阶段预算共享同一时限。
      externalDeadline:
          deadline ?? ShuyuanSourceContext.current?.phaseDeadline,
    );
    if (outcome.code == 500) {
      throw ShuyuanLoginRequiredException(
          url: url, sourceName: source?.bookSourceName ?? '');
    }
    // legado：检查脚本返回的 StrResponse 整体替换原响应，后续规则读到的是
    // 新响应的 url/code/headers——只换正文会让相对链接、bookUrlPattern、
    // tocUrl 兜底都按首取基址解析，错位到墙页地址。
    lastStatusCode = outcome.code;
    final newUrl = outcome.url;
    if (newUrl != null && newUrl.isNotEmpty) lastFinalUrl = newUrl;
    final newHeaders = outcome.headers;
    if (newHeaders != null) {
      lastResponseHeaders = {
        for (final e in newHeaders.entries)
          if (e.value.isNotEmpty) e.key: <String>[e.value],
      };
    }
    final newBody = outcome.body;
    if (newBody != null) {
      lastResponseBytes = Uint8List.fromList(utf8.encode(newBody));
      // 整体替换语义：检查脚本返回的新响应，其 message/callTime 也要覆盖
      // 首取值，否则后续 `java.ajaxTestAll` 的 ct 与状态文本仍是旧响应
      //（审计 U29-17）。
      final newMsg = outcome.message;
      if (newMsg != null && newMsg.isNotEmpty) lastStatusMessage = newMsg;
      final newCt = outcome.callTimeMs;
      if (newCt != null) lastCallTimeMs = newCt;
      return newBody;
    }
    return body;
  }

  /// 阶段缓存键：同 URL 但 method/body/请求头/后处理不同时不能复用。
  String _pageCacheKey(String? jsStr, String? sourceRegex,
      [Map<String, String>? headers]) {
    final m = method?.toUpperCase() ?? 'GET';
    final h = headers == null || headers.isEmpty
        ? ''
        : ((headers.entries.toList()
                  ..sort((a, b) => a.key.toLowerCase().compareTo(
                      b.key.toLowerCase())))
                .map((e) => '${e.key.toLowerCase()}:${e.value}')
                .join('\n'));
    return '$m\n$_requestUrl\n${body ?? ''}\n${_bodyB64 ?? ''}\n${jsStr ?? ''}\n${sourceRegex ?? ''}\n'
        '${followRedirects == false ? 'noredir' : ''}\n'
        // 影响响应的网络/解码选项也必须进 key：重放轮次里 proxy、dnsIp、
        // retry、webJs、delay、charset 变化时不能复用上一轮的页面。
        '${proxy ?? ''}\n${dnsIp ?? ''}\n$retry\n'
        '${useWebView ? 'wv' : ''}\n${webJs ?? ''}\n$webViewDelayTime\n'
        '${overrideUrlRegex ?? ''}\n'
        '${charset ?? ''}\n'
        // 响应后处理/请求形态身份（§162 R48-01）：`type`（是否 hex）与
        // `bodyJs` 决定同一 URL 的返回形态；rawBody/表单字符集/表单头改变
        // 实际字节与请求头，不能与普通请求共用阶段缓存。
        '${requestType ?? ''}\n${bodyJs ?? ''}\n'
        '${_syRawBody ? 'raw' : ''}\n${_syFormCharset ?? ''}\n'
        '${_syFormContentType ?? ''}\n'
        '$h${_arbitraryMethod ? '\narb' : ''}';
  }

  /// 响应 Set-Cookie 落库（legado `CookieManager.saveResponse` 对等）。
  ///
  /// 无活动上下文（离线调用/非书源链路）时不写：cookie 只进 per-source
  /// 覆盖层，绝不写全局 HttpFetcher 罐（三通道隔离红线）。
  /// 组装源的认证请求头：源 header（含 `@js:` 求值）+ 登录头 + per-source
  /// Cookie 覆盖层 + 宿主 UA。
  ///
  /// 可见登录浏览器、验证页等「不走 AnalyzeUrl」的通道也要带同一套认证
  /// 上下文，否则站点按未登录处理：登录页能打开、提交后仍拿不到会话
  /// Cookie（审计 UN25）。
  static Map<String, String> buildAuthHeaders({
    required String url,
    XiaoshuoBookSource? source,
    ShuyuanSourceContext? ctx,
  }) {
    final headers = <String, String>{};
    if (source != null) {
      try {
        // 借实例复用源 header 的解析/求值口径（`@js:`、JSON、逐行文本）。
        final probe = AnalyzeUrl(url: url, baseUrl: url, source: source);
        headers.addAll(probe._sourceHeaders());
      } catch (_) {}
    }
    // 源 header 未声明 UA 时补宿主 UA（大小写不敏感：源常写 `user-agent`）。
    final hasUa = headers.keys.any((k) => k.toLowerCase() == 'user-agent');
    if (!hasUa) {
      try {
        final ua = HttpFetcher.instance.userAgentForUrl(url);
        if (ua.isNotEmpty) headers['User-Agent'] = ua;
      } catch (_) {}
    }
    if (ctx == null) return headers;
    ctx.loginHeader.forEach((k, v) {
      if (v.trim().isNotEmpty) headers[k] = v;
    });
    if (ctx.cookieJarEnabled) {
      final uri = Uri.tryParse(url);
      final overlay = ctx.cookiesForHost(
        uri?.host.toLowerCase() ?? '',
        path: uri?.path ?? '/',
        secure: uri?.scheme.toLowerCase() == 'https',
      );
      if (overlay.isNotEmpty) {
        final cookie =
            overlay.entries.map((e) => '${e.key}=${e.value}').join('; ');
        final existing = headers.entries
            .where((e) => e.key.toLowerCase() == 'cookie')
            .map((e) => e.value)
            .join('; ');
        headers.removeWhere((k, _) => k.toLowerCase() == 'cookie');
        headers['Cookie'] = existing.isEmpty ? cookie : '$existing; $cookie';
      }
    }
    return headers;
  }

  /// 响应实际最终地址（跟随重定向后）；`realUri` 不可用时回落 [fallback]。
  static String _responseRealUrl(Response<dynamic> resp, String fallback) {
    try {
      final u = resp.realUri.toString();
      if (u.isNotEmpty) return u;
    } catch (_) {}
    return fallback;
  }

  static void _storeResponseCookies(ShuyuanSourceContext? ctx, String url,
      Map<String, List<String>>? headers) {
    // legado `enabledCookieJar` 总闸：关罐源不吸收响应 Set-Cookie。
    if (ctx == null || !ctx.cookieJarEnabled) return;
    final setCookies = _setCookieHeaders(headers);
    if (setCookies == null || setCookies.isEmpty) return;
    ctx.applyResponseCookies(url, setCookies);
    // 持久化沿用排空同一入口（fire-and-forget，下一请求读内存镜像）。
    ctx.persistIfNeeded();
  }

  /// 重定向中间跳的 Set-Cookie 逐跳落库：适配器把每跳的响应头随跳地址
  /// 记进收集槽（`BrowserFaithfulHttpClientAdapter.hopCookiesExtraKey`），
  /// 这里按跳地址归属保存（基准 cookie 拦截器在重定向循环内逐跳保存，
  /// 审计 §119.3.2）。
  static void _storeHopCookies(
      ShuyuanSourceContext? ctx, List<Map<String, dynamic>> hops) {
    for (final hop in hops) {
      final hopUrl = hop['url']?.toString() ?? '';
      final raw = hop['cookies'];
      if (hopUrl.isEmpty || raw is! List || raw.isEmpty) continue;
      _storeResponseCookies(ctx, hopUrl, <String, List<String>>{
        'set-cookie': <String>[for (final c in raw) c.toString()],
      });
    }
  }

  /// 取响应头里的全部 Set-Cookie 值（Dio 可能合并为单值逗号串，也可能是
  /// 多值列表；键大小写不敏感）。
  static List<String>? _setCookieHeaders(Map<String, List<String>>? headers) {
    if (headers == null) return null;
    for (final e in headers.entries) {
      if (e.key.toLowerCase() != 'set-cookie') continue;
      if (e.value.isEmpty) return null;
      // Dio 默认把多个 Set-Cookie 收进列表；个别适配器合并成单个逗号串时
      // 不能按逗号拆分（Expires 也含逗号），整串交给解析器按分号处理即可。
      return e.value;
    }
    return null;
  }

  /// 合并两段 Cookie 字符串；**首参（显式 Cookie）优先**。
  ///
  /// 对齐 legado `AnalyzeUrl.setCookie()`：`mergeCookies(jarCookie,
  /// headerMap["Cookie"])`——同名 Cookie 由后者（URL 选项/源 header 的
  /// 显式值）覆盖罐里的值，即「urlOption 临时 cookie > 数据库 cookie」。
  /// 签名类源把与 Cookie 绑定的签名头（如 Secret）和当时的 Cookie 值一起
  /// 放进 URL 选项：若让罐里轮换后的新值覆盖显式旧值，服务端会因
  /// 「签名与 Cookie 不一致」直接拒绝（200 + 业务错误码），整条链路失败。
  static String _mergeCookieStrings(String? existing, String incoming) {
    if (existing == null || existing.trim().isEmpty) return incoming;
    final merged = <String, String>{};
    final parts = <String>[
      ...incoming.split(';'),
      ...existing.split(';'),
    ];
    for (final part in parts) {
      final pair = part.trim();
      if (pair.isEmpty) continue;
      final eq = pair.indexOf('=');
      if (eq <= 0) continue;
      merged[pair.substring(0, eq).trim()] = pair.substring(eq + 1).trim();
    }
    if (merged.isEmpty) return incoming;
    return merged.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  /// per-source cookie 覆盖层按 host 并入请求头（请求组装与 412 种子 Cookie
  /// 重试共用；只读合并，不写全局罐）。
  static void _mergeCtxCookieOverlay(
    Map<String, String> requestHeaders,
    String url,
    ShuyuanSourceContext? ctx,
  ) {
    if (ctx == null) return;
    final uri = Uri.tryParse(url);
    final overlay = ctx.cookiesForHost(
      uri?.host ?? '',
      path: uri?.path ?? '/',
      secure: uri?.scheme.toLowerCase() == 'https',
    );
    if (overlay.isEmpty) return;
    final overlayStr =
        overlay.entries.map((e) => '${e.key}=${e.value}').join('; ');
    _putHeader(
        requestHeaders,
        'Cookie',
        _mergeCookieStrings(_headerValue(requestHeaders, 'Cookie'), overlayStr));
  }

  /// HTTP 412 风控的通用会话建立：访问站点根域（IP/localhost 用同源根），
  /// 把首页 Set-Cookie 落进 per-source cookie 覆盖层，并并入重试请求头。
  ///
  /// 返回 true 表示拿到了对该请求 host 生效的新 Cookie，调用方可重试一次。
  /// 同一上下文同一根域只尝试一次；根域请求失败或未下发 Cookie 返回 false，
  /// 避免「412 → 首页 → 仍 412」的循环放大请求。
  static Future<bool> _primeSessionCookies(
    Dio dio,
    String failingUrl,
    Map<String, String> requestHeaders,
    ShuyuanSourceContext? ctx,
  ) async {
    if (ctx == null) return false;
    final rootUrl = _siteRootUrlOf(failingUrl);
    if (rootUrl == null) return false;
    if (!ctx.cookiePrimedRoots.add(rootUrl)) return false;
    final host = Uri.tryParse(failingUrl)?.host.toLowerCase() ?? '';
    final uri = Uri.tryParse(failingUrl);
    final reqPath = uri?.path ?? '/';
    final reqSecure = uri?.scheme.toLowerCase() == 'https';
    final before = ctx.cookiesForHost(host, path: reqPath, secure: reqSecure);
    try {
      final resp = await dio.get<List<int>>(
        rootUrl,
        options: Options(
          headers: <String, String>{
            'User-Agent': _headerValue(requestHeaders, 'User-Agent') ??
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
                    'AppleWebKit/537.36 (KHTML, like Gecko) '
                    'Chrome/120.0.0.0 Safari/537.36',
            'Accept':
                'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
            'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
          },
          responseType: ResponseType.bytes,
          followRedirects: true,
          validateStatus: (_) => true,
        ),
      );
      _storeResponseCookies(ctx, rootUrl, resp.headers.map);
    } catch (_) {
      return false;
    }
    final after = ctx.cookiesForHost(host, path: reqPath, secure: reqSecure);
    if (after.isEmpty) return false;
    final changed = after.length != before.length ||
        after.entries.any((e) => before[e.key] != e.value);
    if (!changed) return false;
    _mergeCtxCookieOverlay(requestHeaders, failingUrl, ctx);
    return true;
  }

  /// 请求 URL 的站点根：域名取可注册域（含常见二级后缀），IP/localhost
  /// 取同源。用于 412 种子 Cookie 预处理。
  static String? _siteRootUrlOf(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return null;
    final scheme = uri.scheme.isEmpty ? 'https' : uri.scheme;
    final host = uri.host.toLowerCase();
    final isIp = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host) ||
        host.contains(':') ||
        host == 'localhost';
    if (isIp) {
      final port = uri.hasPort ? ':${uri.port}' : '';
      return '$scheme://$host$port/';
    }
    final labels = host.split('.');
    if (labels.length <= 2) return '$scheme://$host/';
    const twoLabelSuffixes = <String>{
      'com.cn', 'net.cn', 'org.cn', 'gov.cn', 'edu.cn', 'ac.cn',
      'com.hk', 'com.tw', 'co.uk', 'org.uk', 'co.jp', 'co.kr',
      'com.au', 'com.sg', 'com.br', 'com.mx',
    };
    final tail2 = labels.sublist(labels.length - 2).join('.');
    final take = twoLabelSuffixes.contains(tail2) ? 3 : 2;
    return '$scheme://${labels.sublist(labels.length - take).join('.')}/';
  }

  /// 大小写不敏感的请求头写入：同名旧键先移除，避免 `User-Agent` 与
  /// `user-agent` 并存（Dio 合并顺序不确定 → 源声明的 UA 可能失效）。
  static void _putHeader(Map<String, String> target, String key, String value) {
    final lower = key.toLowerCase();
    target.removeWhere((k, _) => k.toLowerCase() == lower);
    target[key] = value;
  }

  /// 大小写不敏感的请求头读取。
  static String? _headerValue(Map<String, String> headers, String name) {
    final lower = name.toLowerCase();
    for (final e in headers.entries) {
      if (e.key.toLowerCase() == lower) return e.value;
    }
    return null;
  }

  /// 大小写不敏感读取且把空串视为未声明（legado `isNullOrEmpty` 口径）。
  static String? _nonEmptyHeader(Map<String, String> headers, String name) {
    final value = _headerValue(headers, name);
    return (value == null || value.isEmpty) ? null : value;
  }

  /// legado `UrlOption.retry`（Int?）的 Gson `JsonReader.nextInt` 口径
  /// （Gson 2.14，§203 R82-01）：JSON 整数 / 可带空白与正负号的十进制整数
  /// 文本先按整数解析；失败退化为 double，要求有限且为整值（`1.0`、`2e2`、
  /// `"2e2"` 合法），Int32 越界或非整值失败（`1.5`、`2147483648`、`1e10`
  /// 非法）。null 表示未声明。
  static bool _isGsonInt32(dynamic v) =>
      v == null || _gsonInt32Value(v) != null;

  /// 解析为 Gson Int32；失败返回 null（仅非 null 输入调用）。
  static int? _gsonInt32Value(dynamic v) {
    if (v is int) {
      return (v >= -2147483648 && v <= 2147483647) ? v : null;
    }
    if (v is double) return _gsonDoubleToInt32(v);
    if (v is String) {
      final t = v.trim();
      if (_gsonIntText.hasMatch(t)) {
        final n = int.tryParse(t);
        return (n != null && n >= -2147483648 && n <= 2147483647) ? n : null;
      }
      return _gsonDoubleToInt32(_parseGsonNumberText(t));
    }
    return null;
  }

  /// legado `UrlOption.serverID` / `webViewDelayTime`（Long?）的 Gson
  /// `JsonReader.nextLong` 口径：整数字面量/文本优先，失败退化为 double 并
  /// 要求整值；Long 越界按 Java `(long)` 转换饱和到 Long.MAX/MIN
  ///（`"9223372036854775808"` → Long.MAX，§203 R82-01）。非整值（`1.5`）、
  /// 非数字、超出 Long 可表示范围的 double（`1e20`）、布尔等失败。null 表示
  /// 未声明。
  static bool _isGsonInt64(dynamic v) =>
      v == null || _gsonInt64Value(v) != null;

  static int? _gsonInt64Value(dynamic v) {
    if (v is int) return v;
    if (v is double) return _gsonDoubleToInt64(v);
    if (v is String) {
      final t = v.trim();
      if (_gsonIntText.hasMatch(t)) {
        final n = int.tryParse(t);
        if (n != null) return n;
        // 超出 Int64 的十进制文本：Gson 退化为 double，越界饱和。
        final d = double.tryParse(t);
        return d == null ? null : _gsonDoubleToInt64(d);
      }
      return _gsonDoubleToInt64(_parseGsonNumberText(t));
    }
    return null;
  }

  static final RegExp _gsonIntText = RegExp(r'^[+-]?[0-9]+$');
  static final RegExp _gsonNumberText = RegExp(
      r'^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$');

  /// 指数/小数形态文本 → double；不符合数字文法（`0x10`、`1_0`、`NaN`、
  /// `Infinity`、空串）返回 NaN（随后按非有限值拒绝）。
  static double _parseGsonNumberText(String t) {
    if (!_gsonNumberText.hasMatch(t)) return double.nan;
    return double.tryParse(t) ?? double.nan;
  }

  /// Java `(int) d` 转换语义 + Gson「结果与 double 相等」校验：NaN/Inf 失败，
  /// 非整值失败，越界仅当恰为饱和值本身（`2147483647.0`）才通过。
  static int? _gsonDoubleToInt32(double d) {
    if (!d.isFinite) return null;
    final int r;
    if (d >= 2147483647.0) {
      r = 2147483647;
    } else if (d <= -2147483648.0) {
      r = -2147483648;
    } else {
      r = d.truncate();
    }
    return r.toDouble() == d ? r : null;
  }

  /// Java `(long) d` 转换语义 + Gson「结果与 double 相等」校验：Long 越界
  /// 饱和（`9223372036854775808.0` → Long.MAX），更大的 double（`1e20`）或
  /// 非整值失败。
  static int? _gsonDoubleToInt64(double d) {
    if (!d.isFinite) return null;
    const double twoPow63 = 9223372036854775808.0;
    final int r;
    if (d >= twoPow63) {
      r = _int64Max;
    } else if (d <= -twoPow63) {
      r = _int64Min;
    } else {
      r = d.truncate();
    }
    return r.toDouble() == d ? r : null;
  }

  static const int _int64Max = 9223372036854775807;
  static const int _int64Min = -9223372036854775807 - 1;

  /// 模拟 Gson 默认数值反序列化：JSON 数字经 `Map<String,Any>` 后都是
  /// Double，`toString()`/`toJson()` 会保留 `.0`（如 `1` → `1.0`）。
  static dynamic _gsonNumbers(dynamic v) {
    if (v is num) return v.toDouble();
    if (v is List) return v.map(_gsonNumbers).toList();
    if (v is Map) {
      return <String, dynamic>{
        for (final e in v.entries) e.key.toString(): _gsonNumbers(e.value),
      };
    }
    return v;
  }

  /// Java `AbstractMap.toString()` / `AbstractCollection.toString()` 的文本
  /// 形态：Gson `toString()` 对嵌套 Map/List 输出 `{k=v, k2=v2}` /
  /// `[a, b]`（§190 R69-02），而非 Dart 的 `{k: v}` / `[a, b]`。
  static String _javaToString(dynamic v) {
    if (v == null) return 'null';
    if (v is Map) {
      final parts = <String>[
        for (final e in v.entries)
          '${e.key == v ? '(this Map)' : _javaToString(e.key)}='
              '${e.value == v ? '(this Map)' : _javaToString(e.value)}',
      ];
      return '{${parts.join(', ')}}';
    }
    if (v is List) {
      final parts = <String>[
        for (final e in v) e == v ? '(this Collection)' : _javaToString(e),
      ];
      return '[${parts.join(', ')}]';
    }
    return v.toString();
  }

  /// `Map<String,Any>` 头值经 Gson `toString()` 的文本形态（数字带 `.0`，
  /// 嵌套 Map/List 按 Java `toString()` 输出 `{k=v}` / `[a, b]`）。
  static String _gsonHeaderValue(dynamic v) {
    final g = _gsonNumbers(v);
    return _javaToString(g);
  }

  static bool _hasReplayPlaceholder(String v) =>
      v.contains('__AJAX_') || v.contains('__WEBVIEW_');

  /// `data:…;base64,<载荷>` 载荷解码（legado `getByteArrayIfDataUri` 等效）：
  /// 对齐 Android `Base64.DEFAULT` 的容错——忽略空白、补齐缺失的 `=` 填充；
  /// 非 base64 形式或载荷非法时返回 null。
  static Uint8List? _decodeDataUri(String dataUrl) {
    const marker = ';base64,';
    final idx = dataUrl.indexOf(marker);
    if (idx < 0) return null;
    var payload = dataUrl.substring(idx + marker.length);
    payload = payload.replaceAll(RegExp(r'\s'), '');
    final rem = payload.length % 4;
    if (rem == 1) return null;
    if (rem != 0) payload = payload.padRight(payload.length + (4 - rem), '=');
    try {
      return base64.decode(payload);
    } catch (_) {
      return null;
    }
  }

  /// 原始字节转小写 hex（对齐 legado `ByteArray.toHexString`）。
  static String _toHex(Uint8List bytes) {
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  /// JSON 宽松解析（对齐 legado Gson lenient）：社区源把 URL 选项/header
  /// 写成单引号、裸键、尾逗号或带注释的形式，严格 json.decode 会整段
  /// 失败 → method/body/headers 全部丢失。先严格解析，失败再修复重试。
  static Map<String, dynamic>? parseJsonLenient(String raw) {
    final v = decodeJsonLenient(raw);
    return v is Map ? Map<String, dynamic>.from(v) : null;
  }

  /// 宽松 JSON 解码（legado 侧等价 GSON 宽松模式：单引号、裸键、裸字符串
  /// 值、尾逗号、`//` 与 `/* */` 注释）。严格解码失败后按修复文本重试。
  static Object? decodeJsonLenient(String raw) {
    try {
      return json.decode(raw);
    } catch (_) {}
    try {
      return json.decode(_repairJson(raw));
    } catch (_) {
      return null;
    }
  }

  /// 宽松 JSON 文本修复（单引号→双引号、裸键/裸字符串值补引号、尾逗号与
  /// 注释剔除）；供其它内嵌 JSON（如发现页 kinds）在严格解码失败后复用。
  static String repairJsonLenient(String raw) => _repairJson(raw);

  /// 宽松 JSON 修复：单引号→双引号、裸键/裸字符串值补引号、尾逗号与
  /// `//`/`/* */` 注释剔除；字符串内部内容保持不变。
  static String _repairJson(String s) {
    final out = StringBuffer();
    final stack = <String>[];
    var i = 0;
    var inStr = false;
    var quote = '';
    var prev = '';
    while (i < s.length) {
      final c = s[i];
      if (inStr) {
        if (c == '\\' && i + 1 < s.length) {
          final next = s[i + 1];
          // GSON 宽松模式对单/双引号字符串都接受 `\'` 转义（社区源把嵌套
          // JSON 写成 `{\'headers\':\'{\"UA\":\"...\"}\'}`）。JSON 里单引号
          // 无需转义，必须丢掉反斜杠，否则严格 jsonDecode 报
          // "Unrecognized string escape" 导致整页发现页不可用。
          if (next == "'") {
            out.write("'");
          } else {
            out.write(c);
            out.write(next);
          }
          i += 2;
          continue;
        }
        if (c == quote) {
          inStr = false;
          out.write('"');
          i++;
          continue;
        }
        if (c == '"' && quote == "'") {
          out.write(r'\"');
        } else {
          out.write(c);
        }
        i++;
        continue;
      }
      if (c == '"' || c == "'") {
        inStr = true;
        quote = c;
        out.write('"');
        i++;
        continue;
      }
      if (c == '/' && i + 1 < s.length) {
        if (s[i + 1] == '/') {
          final nl = s.indexOf('\n', i);
          i = nl < 0 ? s.length : nl;
          continue;
        }
        if (s[i + 1] == '*') {
          final end = s.indexOf('*/', i + 2);
          i = end < 0 ? s.length : end + 2;
          continue;
        }
      }
      if (c == '{' || c == '[') {
        stack.add(c);
        out.write(c);
        prev = c;
        i++;
        continue;
      }
      if (c == '}' || c == ']') {
        if (stack.isNotEmpty) stack.removeLast();
        out.write(c);
        prev = c;
        i++;
        continue;
      }
      if (c == ',') {
        var j = i + 1;
        while (j < s.length && ' \t\r\n'.contains(s[j])) {
          j++;
        }
        if (j < s.length && (s[j] == '}' || s[j] == ']')) {
          i++;
          continue;
        }
        out.write(c);
        prev = c;
        i++;
        continue;
      }
      if (c == ':') {
        out.write(c);
        prev = ':';
        i++;
        continue;
      }
      if (' \t\r\n'.contains(c)) {
        out.write(c);
        i++;
        continue;
      }
      final topIsObj = stack.isNotEmpty && stack.last == '{';
      if (topIsObj && (prev == '{' || prev == ',')) {
        var j = i;
        while (j < s.length && RegExp(r'[A-Za-z0-9_$-]').hasMatch(s[j])) {
          j++;
        }
        var k = j;
        while (k < s.length && ' \t\r\n'.contains(s[k])) {
          k++;
        }
        if (j > i && k < s.length && s[k] == ':') {
          out.write('"${s.substring(i, j)}"');
          i = j;
          continue;
        }
      }
      if (prev == ':') {
        var j = i;
        while (j < s.length && !',}] \t\r\n'.contains(s[j])) {
          j++;
        }
        var token = s.substring(i, j);
        // 残缺 JSON 常见「值缺开引号但保留闭引号」（如 `"title": 文本"`）：
        // 去掉悬空尾引号再整体补引号，否则会补出 `"文本""`。
        if (token.endsWith('"')) {
          token = token.substring(0, token.length - 1);
        }
        if (token == 'true' || token == 'false' || token == 'null' ||
            num.tryParse(token) != null) {
          out.write(token);
        } else {
          out.write('"$token"');
        }
        i = j;
        prev = 'v';
        continue;
      }
      out.write(c);
      prev = c;
      i++;
    }
    return out.toString();
  }

  Map<String, String> _parseHeader(String headerStr) {
    var text = headerStr.trim();
    // 源 header 本身是规则表达式（legado BaseSource.getHeaderMap 语义）：
    // `@js:` / `<js>...</js>` 整串求值出 JSON。优++ 源普遍用它设移动端 UA
    // 与 Referer；直接把 `@js:` 字面量按行解析会得到 `@js` 伪头 + 带引号的
    // 假键值，真实 UA 丢失 → 站点按桌面模板返回（幻梦轻说列表为 0 条）。
    final lower = text.toLowerCase();
    if (lower.startsWith('@js:')) {
      text = _evalSourceHeaderJs(text.substring(4));
    } else if (lower.startsWith('<js>') && lower.contains('</js>')) {
      text = _evalSourceHeaderJs(text.substring(4, lower.lastIndexOf('</js>')));
    }

    final headers = <String, String>{};
    final decoded = parseJsonLenient(text);
    if (decoded != null) {
      for (final entry in decoded.entries) {
        final value = entry.value;
        // legado `Map<String,String>` + StringJsonDeserializer：对象/数组值
        // 走 `JsonElement.toString()` 输出紧凑 JSON（§203 R82-02），非 Dart
        // `Map.toString()` 的 `{a: 1}` 形态。
        headers[entry.key.toString()] =
            (value is Map || value is List) ? jsonEncode(value) : '$value';
      }
      return headers;
    }

    for (final line in text.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final colonIndex = trimmed.indexOf(': ');
      if (colonIndex > 0) {
        final key = trimmed.substring(0, colonIndex).trim();
        final value = trimmed.substring(colonIndex + 1).trim();
        headers[key] = value;
      }
    }
    return headers;
  }

  /// 源 header 的脚本求值：绑定 `baseUrl`（源根地址，legado `getKey()` 等效），
  /// 脚本完成值作为 JSON 文本返回。求值失败返回空串（调用方退回默认头）。
  String _evalSourceHeaderJs(String code) {
    final ctx = ShuyuanSourceContext.current;
    final engine = JsEngine.forSource(ctx?.sourceId);
    final seed = JsEngine.baseSourceVarSeed(ctx);
    try {
      final base = (source?.bookSourceUrl.isNotEmpty ?? false)
          ? source!.bookSourceUrl
          : (baseUrl ?? '');
      final out = engine.eval(code,
          bindings: {'baseUrl': base, '__javaVars': seed});
      return out.trim();
    } catch (_) {
      return '';
    } finally {
      // 基准 BaseSource.evalJS 的 java.put/get 落源变量（v_ 命名空间）；
      // 求值结束（含异常前已执行部分）都要排空回写（审计 §127.3.1）。
      engine.drainBaseSourceVars(ctx, seed);
      if (ctx == null) engine.dispose();
    }
  }

  /// 字符集解码优先级：
  /// 1. URL 选项中的 charset
  /// 2. HTTP Content-Type 中的 charset
  /// 3. HTML `<meta charset="...">` / `<meta http-equiv="Content-Type" ... charset=...>`
  /// 声明（许多 GBK 系站点只写 meta，Content-Type 不带 charset，缺此探测会
  /// 全部按 UTF-8 容错解码 → 中文乱码）
  /// 4. UTF-8 容错解码
  String _decodeBody(Uint8List bytes, String? optionCharset, String? contentType) =>
      _decodeBodyDetailed(bytes, optionCharset, contentType).text;

  /// 解码响应体并返回**实际采用的字符集**（日志/排查需要；旧实现另行
  /// 推断标签，探测失败时日志与真实解码口径不一致）。
  ///
  /// 优先级对齐 legado `OkHttpUtils` 的 `ResponseBody.text`：
  /// 1. UTF-8 BOM 剥离
  /// 2. 选项 `charset`
  /// 3. 响应头 `Content-Type` 的 charset
  /// 4. HTML `<meta charset>` 声明（GBK 系站点常见）
  /// 5. 无声明时按字节统计探测 GBK / Big5（legado `EncodingDetect`），
  ///    兜底 UTF-8 容错
  ({String text, String charset}) _decodeBodyDetailed(
      Uint8List bytes, String? optionCharset, String? contentType) {
    // legado `Utf8BomUtils.removeUTF8BOM`：解码前统一剥 UTF-8 BOM。
    // Dart 的 UTF-8 解码器会自行忽略 BOM，但 GBK 等显式字符集路径会把
    // `EF BB BF` 当正文解出乱码前缀，故必须在选择字符集前剥离。
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      bytes = Uint8List.sublistView(bytes, 3);
    }
    final charset = _normalizeCharset(optionCharset) ??
        _extractCharsetFromContentType(contentType) ??
        _extractCharsetFromMeta(bytes) ??
        ShuyuanCharset.detectEncoding(bytes);

    final lower = charset.toLowerCase();
    if (lower == 'gbk' ||
        lower == 'gb2312' ||
        lower == 'gb18030' ||
        lower == 'cp936') {
      // GB18030 有四字节区，不能折叠进 fast_gbk 双字节解码器（四字节字会
      // 变成两个 U+FFFD）；走字符集注册表的 GB18030 实现（§157 R41-04）。
      if (lower == 'gb18030') {
        try {
          return (
            text: ShuyuanCharset.decodeLenient(bytes, 'gb18030'),
            charset: charset,
          );
        } catch (_) {
          // 注册表异常时退回下方容错解码，不阻断响应。
        }
      }
      // 容错解码：坏字节按 U+FFFD 处理（Java `new String(bytes, cs)` 同），
      // 不让一个坏序列把整页请求打断。
      return (
        text: gbk.decode(bytes, allowMalformed: true),
        charset: charset,
      );
    }
    if (lower.startsWith('big5')) {
      return (
        text: const Big5Codec(allowInvalid: true).decode(bytes),
        charset: charset,
      );
    }
    // 其余声明字符集（ISO-8859-x / windows-125x / KOI8 / UTF-16 等）走与
    // 请求编码同一注册表（审计 UN10）：此前一律回落 UTF-8，声明 charset
    // 被忽略，非 UTF-8 站点整页乱码。未知标签仍按 UTF-8 容错兜底，避免
    // 一个错标（如 `charset=x-user-defined`）让整页请求失败。
    final normalized = ShuyuanCharset.normalize(charset);
    if (normalized != null && normalized != 'utf-8') {
      try {
        return (
          text: ShuyuanCharset.decode(bytes, normalized),
          charset: charset,
        );
      } on ShuyuanUnsupportedCharsetException {
        // 未注册的标签（如 `x-user-defined`）：保持原有 UTF-8 容错路径。
      }
    }
    return (
      text: utf8.decode(bytes, allowMalformed: true),
      charset: charset,
    );
  }

  /// meta 声明扫描窗口：charset 声明总在 `<head>` 开头，但部分站点先插入
  /// 大段脚本/样式，4KB 窗口会漏判，这里放宽到 64KB（逐字节扫描成本极低）。
  static const int _charsetScanLimit = 64 * 1024;

  /// `<meta …>` 标签内的 `charset=xxx`（含 `content="text/html; charset=gbk"`
  /// 形态）；属性名大小写不敏感。
  static final RegExp _metaCharsetPattern = RegExp(
    r'''charset\s*=\s*["']?\s*([a-zA-Z0-9_:.\-]+)''',
    caseSensitive: false,
  );

  static final RegExp _tagNamePattern =
      RegExp(r'^/?\s*([a-zA-Z][a-zA-Z0-9]*)');

  /// 标签结尾 `>`（跳过引号内的 `>`，如 `<meta property="a>b">`）。
  static int _findTagEnd(String s, int from) {
    var quote = 0;
    for (var i = from; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (quote != 0) {
        if (c == quote) quote = 0;
        continue;
      }
      if (c == 0x22 || c == 0x27) {
        quote = c;
        continue;
      }
      if (c == 0x3E) return i;
    }
    return -1;
  }

  /// 从 HTML 头部探测 `<meta charset>` / `http-equiv="Content-Type"` 声明的字符集。
  ///
  /// 按文档顺序逐个 `<meta>` 标签取声明，空值继续找下一个（与 jsoup 解析
  /// `<meta>` 的行为一致）。旧实现用 `charset\s*=` 正则在原始前 4KB 里取
  /// **第一个**匹配，脚本字面量、HTML 注释或 URL 参数里的 `charset=` 会早于
  /// 真实声明命中，整页按错编码解码。这里跳过注释与 script/style 原文，
  /// 只在标签内部匹配，因此不会误采页面正文中的同名字样。
  ///
  /// 字节以 latin1 逐字节映射（0x00-0xFF → U+0000-U+00FF），偏移与原始字节
  /// 一致，未解码前不引入编码依赖。
  static String? _extractCharsetFromMeta(Uint8List bytes) {
    final limit =
        bytes.length < _charsetScanLimit ? bytes.length : _charsetScanLimit;
    final head = latin1.decode(Uint8List.sublistView(bytes, 0, limit));
    final lower = head.toLowerCase();
    var i = 0;
    while (i < head.length) {
      final lt = head.indexOf('<', i);
      if (lt < 0) break;
      if (head.startsWith('<!--', lt)) {
        final end = head.indexOf('-->', lt + 4);
        i = end < 0 ? head.length : end + 3;
        continue;
      }
      final gt = _findTagEnd(head, lt + 1);
      if (gt < 0) break;
      final tag = head.substring(lt + 1, gt);
      i = gt + 1;
      final nameMatch = _tagNamePattern.firstMatch(tag);
      if (nameMatch == null) continue;
      final name = nameMatch.group(1)!.toLowerCase();
      if (name == 'script' || name == 'style') {
        // 跳过原文块，避免脚本里的 `charset=` 字面量被当成声明。
        final close = lower.indexOf('</$name', i);
        if (close < 0) break;
        final closeEnd = head.indexOf('>', close);
        i = closeEnd < 0 ? head.length : closeEnd + 1;
        continue;
      }
      if (name != 'meta') continue;
      final declared =
          _metaCharsetPattern.firstMatch(tag)?.group(1)?.trim().toLowerCase();
      if (declared != null && declared.isNotEmpty) return declared;
    }
    return null;
  }

  String? _normalizeCharset(String? charset) {
    if (charset == null || charset.trim().isEmpty) {
      return null;
    }
    return charset.trim().toLowerCase();
  }

  /// 从 Content-Type 提取 charset，如 `text/html; charset=gbk` -> `gbk`。
  ///
  /// media type 参数允许带引号（`charset="gbk"`），legado/OkHttp 会去掉
  /// 配对引号；这里必须在字符集标签里排除引号，否则会拿 `"gbk` 去匹配
  /// 字符集失败并回落 UTF-8。
  String? _extractCharsetFromContentType(String? contentType) {
    if (contentType == null || contentType.isEmpty) {
      return null;
    }
    final match =
        RegExp(r'''charset\s*=\s*["']?([^"';\s]+)["']?''', caseSensitive: false)
            .firstMatch(contentType);
    return match?.group(1)?.trim().toLowerCase();
  }

  String? _extractHeaderValue(List<String>? values) {
    if (values == null || values.isEmpty) {
      return null;
    }
    return values.first;
  }

  /// 识别「验证 / 反爬挑战页」（仅挑战页有、正常内容页绝不会出现的特征）。
  ///
  /// 覆盖两类场景：
  /// 1) Cloudflare 挑战页：用精确主动特征（零误杀），正常小说页不可能包含；
  /// 2) 非 Cloudflare 的站点自带验证系统（如 PTCMS 的「系统安全验证」）：
  /// 用「标题/短体验证信号」综合判定，并对弱信号加长度闸门，避免把正常
  /// 大内容页（含 footer「账号安全验证」链接等）误判为验证页。
  ///
  /// 命中即抛 [VerificationRequiredException]，交由既有 WebView 验证回灌流程过验证，
  /// 而非静默返回空结果或抛普通异常被上层吞掉。
  static bool _looksLikeVerificationChallenge(String body) {
    if (body.isEmpty) return false;
    final lower = body.toLowerCase();

    // 1) 精确 Cloudflare 主动特征（零误杀，正常内容页绝不含）。
    const cfMarkers = <String>[
      'just a moment',
      'enable javascript and cookies to continue',
      'cf-mitigated',
      '__cf_chl',
      'attention required! | cloudflare',
    ];
    if (cfMarkers.any(lower.contains)) return true;

    // 2) 通用验证/反爬挑战页识别。
    final title = _extractTitle(lower);
    final titleHasVerify = title.contains('验证') ||
        title.contains('verify') ||
        title.contains('安全验证');

    // 强特征：基本只出现在验证/反爬挑战页（如 PTCMS「系统安全验证」、geetest 滑块）。
    // 这类特征在正常小说列表页极不可能出现，命中即判，不依赖长度闸门。
    const strongBody = <String>[
      '系统安全验证',
      '请完成安全验证',
      '请滑动完成验证',
      '请拖动滑块',
      '人机验证',
      '滑动验证',
      '滑块验证',
      'verify you are human',
      'confirm you are human',
      'secapi',
      'geetest',
      // PTCMS 系「_guard」滑块反爬：真实返回体只有一行
      // `<script src="/_guard/html.js?js=slider_html"></script>`（HTTP 200，
      // 无标题、无「验证」字样）。裸正文不含任何上述特征，故需单独识别其脚本路径。
      // 用 `_guard/` 而非裸 `_guard`，避免误匹配正常页内 `_guardMode` 之类变量。
      '_guard/',
      'slider_html',
    ];
    if (strongBody.any(lower.contains)) return true;

    // 弱特征：可能出现在正常页 footer（如「账号安全验证」链接），仅在页面较小
    // 且标题也带验证词时才判，避免误伤正常大内容页。
    const weakBody = <String>[
      '安全验证',
      '安全校验',
      '验证系统',
      '请验证',
      '滑块',
    ];
    final weakHits = weakBody.where(lower.contains).length;
    final isSmall = body.length <= 65536; // 64KB 长度闸门
    if (isSmall && titleHasVerify && weakHits >= 1) return true;

    return false;
  }

  /// 从 HTML 中提取 <title> 文本（小写），用于验证页标题特征判定。
  static String _extractTitle(String lowerBody) {
    final start = lowerBody.indexOf('<title');
    if (start < 0) return '';
    final gt = lowerBody.indexOf('>', start);
    if (gt < 0) return '';
    final end = lowerBody.indexOf('</title>', gt);
    if (end < 0) return '';
    return lowerBody.substring(gt + 1, end).trim();
  }

  /// loginCheckJs 求值：`result` 按 legado 的 StrResponse 鸭子类型构造。
  /// 源脚本普遍写 `result.body()` / `result.url()` / `result.code()`（方法
  /// 调用），旧包装把 `body` 设成字符串属性导致 `result.body()` 抛
  /// TypeError 整条脚本中断。这里：
  /// - `body()` 返回正文；`body` 本身也可当字符串用（绑定了
  ///   `match/includes/trim` 等 String.prototype 方法与 toString）；
  /// - `url()/code()/message()/headers()` 齐备；
  /// - 赋值 `result.code = 500`（覆盖函数属性）或直接 `return 500` /
  ///   `return '500'` / `result = '500'` 仍可声明登录失效。
  ///
  /// 对齐 legado 把 `java` 绑定为 AnalyzeUrl 的求值环境：脚本可经
  /// `java.getStrResponse()` 重取当前地址（`java.initUrl()` 在**调用点**
  /// 重解析模板），返回值替换 `result`；重取的响应体同样回传宿主替换原响应。
  /// 重取走沙箱确定性重放（首轮记 op，宿主抓取后重放命中缓存），因此
  /// 检查被改写为多轮循环——每轮都以**上一轮的新响应**为输入，仅当本轮
  /// 没有新增请求（或抓取无进展）才收敛。
  ///
  /// 异常不吞（legado `evalJS` 直接向上抛）：检查脚本失效时必须可见，
  /// 不能用原响应掩盖（旧实现整段 catch 后返回首响应当登录检查未发生）。
  Future<_LoginCheckOutcome> _runLoginCheck(
    String js,
    int statusCode,
    String body, {
    String? responseUrl,
    Map<String, List<String>>? responseHeaders,
    String? responseMessage,
    int? callTimeMs,
    DateTime? externalDeadline,
  }) async {
    // 复用 per-source 引擎：loginCheckJs 每次请求都会求值，不能每次新建
    // QuickJS 运行时。上下文种子由 JsEngine.eval 统一注入。
    final activeCtx = ShuyuanSourceContext.current;
    // loginCheckJs 里 `java.getLoginInfoMap()/getLoginInfo()` 读到的应是
    // loginUi 默认值自举后的结果（legado BaseSource.getLoginInfoMap，
    // §153 R38-05）：脚本形态 loginUi 在解析入口已异步求值，这里兜底。
    if (activeCtx != null) {
      await activeCtx.ensureLoginInfoBootstrapped();
    }
    final engine = JsEngine.forSource(activeCtx?.sourceId);
    final base = (source?.bookSourceUrl ?? '').isNotEmpty
        ? source!.bookSourceUrl
        : (baseUrl?.isNotEmpty ?? false)
            ? baseUrl!
            : url;
    // 安全阀：显式预算与调用方阶段截止取更早者（审计 U29-18：不再独立于
    // 阶段预算，也不静默截断）。
    final budgetDeadline = DateTime.now().add(loginCheckBudget);
    final deadline = externalDeadline != null &&
            externalDeadline.isBefore(budgetDeadline)
        ? externalDeadline
        : budgetDeadline;
    var budgetHit = false;

    // 当前响应状态：每轮推进（legado 每次 evalJS 拿到的都是最新 res）。
    var code = statusCode;
    var curBody = body;
    var curUrl = responseUrl ?? url;
    var curHeaders = responseHeaders;
    var curMessage = responseMessage ?? '';
    var curCallTime = callTimeMs ?? 0;
    _LoginCheckOutcome outcome = _LoginCheckOutcome(code, null);
    // `java.initUrl()` 的副作用按 op 去重：重放轮次里再次执行只跳过，不再
    // 二次重解析（否则模板里的时间戳/nonce 会一轮一个新值）。
    var initUrlApplied = false;

    for (var pass = 0; pass < 4; pass++) {
      // 每轮重建种子：java.ruleUrl/java.url 读当前快照，重取的 URL 选项
      // （proxy/dnsIp/retry/webView/webJs/bodyJs/type/charset…）随快照透传，
      // 不再用「url+headers+method+body」五个字段近似重建。
      final seed = jsonEncode(<String, dynamic>{
        'ruleUrl': ruleUrl,
        'url': url,
        'headers': resolveRequestHeaders(),
        'method': method?.toUpperCase() ?? '',
        'body': this.body ?? '',
        'options': _loginCheckOptionSnapshot(),
        // legado AnalyzeUrl.get 的两个特例恒返回实体字段（不走变量表）：
        // `bookName` = ruleData.name、`title` = chapter.title；脚本在本轮用
        // java.put 写了同名变量也不覆盖（审计 §129.5②）。has* 区分
        // 「实体存在但字段为空」与「实体不存在（落到变量表）」。
        'hasBook': ruleData != null,
        'bookName': ruleData?.name ?? '',
        'hasChapter': chapter != null,
        'title': chapter?.title ?? '',
      });
      // legado 里检查脚本拿到的是 StrResponse：url() 为重定向后的最终地址，
      // headers() 为真实响应头（okhttp `Headers.toMap()` 同名多值取**最后
      // 一条**，`get` 同口径）。
      final lcHeaders = <String, String>{};
      curHeaders?.forEach((k, v) {
        if (v.isNotEmpty) lcHeaders[k] = v.last;
      });
      final before = activeCtx == null
          ? const <String>{}
          : <String>{
              ...activeCtx.ajaxPending,
              ...activeCtx.ajaxBytesPending,
            };
      final wrapped = 'var __lcBody = ${jsonEncode(curBody)};\n'
          'var __lcUrl = ${jsonEncode(curUrl)};\n'
          'var __lcMsg = ${jsonEncode(curMessage)};\n'
          'var __lcCt = $curCallTime;\n'
          'var result = new String(__lcBody);\n'
          'result.__code = $code;\n'
            'result.body = (function () {\n'
            '  var f = function () { return __lcBody; };\n'
            '  f.toString = f.valueOf = function () { return __lcBody; };\n'
            '  var names = Object.getOwnPropertyNames(String.prototype);\n'
            '  for (var i = 0; i < names.length; i++) {\n'
            '    var k = names[i];\n'
            '    if (k === "constructor") continue;\n'
            '    try {\n'
            '      var d = Object.getOwnPropertyDescriptor(String.prototype, k);\n'
            '      if (d && typeof d.value === "function") f[k] = d.value.bind(__lcBody);\n'
            '    } catch (e) {}\n'
            '  }\n'
            '  try { Object.defineProperty(f, "length", { value: __lcBody.length }); } catch (e) {}\n'
            '  return f;\n'
            '})();\n'
            'result.code = function () { return result.__code; };\n'
            'result.url = function () { return __lcUrl; };\n'
            'result.message = function () { return __lcMsg; };\n'
            'result.isSuccessful = function () {\n'
            '  return result.__code >= 200 && result.__code < 300;\n'
            '};\n'
            'result.callTime = function () { return __lcCt; };\n'
            'result.headers = function () {\n'
            '  var m = ${jsonEncode(lcHeaders)};\n'
            '  Object.defineProperty(m, "get", { value: function (n) {\n'
            '    var l = String(n).toLowerCase();\n'
            '    for (var k in m) if (k.toLowerCase() === l) return m[k];\n'
            '    return null;\n'
            '  }, enumerable: false });\n'
            '  return m;\n'
            '};\n'
            // `errorBody()`：okhttp 语义——仅非 2xx 时给出响应体文本。
            'result.errorBody = function () {\n'
            '  return result.isSuccessful() ? null : result.body;\n'
            '};\n'
            // `raw()`：脚本从 StrResponse 退到 okhttp Response 读同名字段时
            // 的最小可用面（code/message/headers/body）。
            'result.raw = function () {\n'
            '  return {\n'
            '    code: function () { return result.__code; },\n'
            '    message: function () { return __lcMsg; },\n'
            '    headers: function () { return result.headers(); },\n'
            '    body: function () { return result.body; },\n'
            '    isSuccessful: function () { return result.isSuccessful(); }\n'
            '  };\n'
            '};\n'
            'globalThis.__syLoginBegin(${jsonEncode(seed)});\n'
            'var __lcCode = null;\n'
            'var __lcBodyOut = null;\n'
            'var __lcUrlOut = null;\n'
            'var __lcHeadersOut = null;\n'
            // 新响应的 message/callTime 默认沿用本轮输入，脚本返回新的
            // StrResponse 时一起替换（审计 U29-17）。
            'var __lcMsgOut = __lcMsg;\n'
            'var __lcCtOut = __lcCt;\n'
            'var __lcOut;\n'
            'var __lcSrc = ${jsonEncode(js.trim())};\n'
            'try {\n'
            // legado 取脚本完成值（Rhino eval）：尾表达式为 `result` 时即鸭子
            // 响应，尾语句为 `java.getStrResponse()` 时其返回值直接替换响应。
            '  try {\n'
            '    __lcOut = eval(__lcSrc);\n'
            '  } catch (__lcE) {\n'
            // 顶层 `return` 在 eval 中是语法错误（Rhino 脚本常写）：改按函数
            // 体编译，绑定 result 参数后取其返回值。语法错误发生在编译期，
            // 此处重试不会重复执行已产生副作用的语句。
            '    if (__lcE && __lcE.name === "SyntaxError") {\n'
            '      __lcOut = new Function("result", __lcSrc)(result);\n'
            '    } else { throw __lcE; }\n'
            '  }\n'
            '  if (__lcOut !== null && typeof __lcOut === "object") {\n'
            '    try {\n'
            '      __lcCode = (typeof __lcOut.code === "function")\n'
            '        ? __lcOut.code() : __lcOut.code;\n'
            '    } catch (e) {}\n'
            '    if (typeof __lcOut.body === "function") {\n'
            '      try { __lcBodyOut = String(__lcOut.body()); } catch (e) {}\n'
            '    } else if (typeof __lcOut.body === "string") {\n'
            '      __lcBodyOut = __lcOut.body;\n'
            '    }\n'
            // legado 的 StrResponse 替换是整体替换：url()/headers() 与 body
            // 必须一起回传，否则新正文仍按首取基址解析。
            '    if (typeof __lcOut.url === "function") {\n'
            '      try { __lcUrlOut = String(__lcOut.url()); } catch (e) {}\n'
            '    } else if (typeof __lcOut.url === "string") {\n'
            '      __lcUrlOut = __lcOut.url;\n'
            '    }\n'
            '    var __lcH = null;\n'
            '    if (typeof __lcOut.headers === "function") {\n'
            '      try { __lcH = __lcOut.headers(); } catch (e) {}\n'
            '    } else if (__lcOut.headers && typeof __lcOut.headers === "object") {\n'
            '      __lcH = __lcOut.headers;\n'
            '    }\n'
            '    if (typeof __lcOut.message === "function") {\n'
            '      try { __lcMsgOut = String(__lcOut.message()); } catch (e) {}\n'
            '    } else if (typeof __lcOut.message === "string") {\n'
            '      __lcMsgOut = __lcOut.message;\n'
            '    }\n'
            '    if (typeof __lcOut.callTime === "function") {\n'
            '      try { __lcCtOut = Number(__lcOut.callTime()); } catch (e) {}\n'
            '    }\n'
            '    if (__lcH && typeof __lcH === "object") {\n'
            '      var __lcHm = {};\n'
            '      for (var __lcK in __lcH) {\n'
            '        var __lcV = __lcH[__lcK];\n'
            '        if (__lcV === null || __lcV === undefined) continue;\n'
            '        __lcHm[__lcK] = (typeof __lcV === "string")\n'
            '          ? __lcV : String(__lcV);\n'
            '      }\n'
            '      __lcHeadersOut = __lcHm;\n'
            '    }\n'
            '  } else if (__lcOut !== undefined) {\n'
            '    __lcCode = __lcOut;\n'
            '  }\n'
            '} finally {\n'
            '  globalThis.__syLoginEnd();\n'
            '}\n'
            'JSON.stringify({o: __lcCode, b: __lcBodyOut, u: __lcUrlOut,'
            ' h: __lcHeadersOut, m: __lcMsgOut, c: __lcCtOut})';
        final javaSeed = _loginCheckJavaSeed();
        final r = engine.eval(wrapped,
            bindings: {
              'baseUrl': base,
              'key': key ?? '',
              'page': page,
              // legado 的 AnalyzeUrl.evalJS 同样绑定 `book`
              //（`bindings["book"] = ruleData as? Book`）：有书上下文时保持
              // 可见，无书时由引擎发布 null（审计 N29-07）。
              '__syBookPresent': ruleData != null,
              // legado loginCheckJs 的 `java` 是 AnalyzeUrl 自身，java.put/get
              // 读写 chapter/ruleData 变量（审计 §127.3.1）。
              '__javaVars': javaSeed,
            });
        _drainLoginCheckJavaVars(engine, javaSeed);
        final parsed = _parseLoginCheckResult(r, code);
        code = parsed.code;
        // 重取的响应元数据只在正文可用时一起采用：占位符正文还没被 settle
        // 抓回来，配它的 url/headers 也是上一轮的。
        if (parsed.body != null && !_hasReplayPlaceholder(parsed.body!)) {
          curBody = parsed.body!;
          if (parsed.url != null && parsed.url!.isNotEmpty) {
            curUrl = parsed.url!;
          }
          if (parsed.headers != null) {
            curHeaders = <String, List<String>>{
              for (final e in parsed.headers!.entries)
                if (e.value.isNotEmpty) e.key: <String>[e.value],
            };
          }
          outcome = _LoginCheckOutcome(
            code,
            curBody,
            url: curUrl,
            headers: parsed.headers,
            message: parsed.message,
            callTimeMs: parsed.callTimeMs,
          );
        } else {
          outcome = _LoginCheckOutcome(
            code,
            outcome.body,
            url: outcome.url,
            headers: outcome.headers,
            message: parsed.message ?? outcome.message,
            callTimeMs: parsed.callTimeMs ?? outcome.callTimeMs,
          );
        }
        if (activeCtx == null) break;
        // java.initUrl()：脚本执行到调用点才重解析（legado 在调用点同步执行，
        // 而不是求值前按文本预扫描——注释/未执行分支里的调用不再误触发）。
        if (activeCtx.initUrlRequested) {
          activeCtx.initUrlRequested = false;
          if (initUrlApplied) {
            // 重放轮：initUrl 已生效，跳过（副作用按 op 去重）。
            activeCtx.ajaxAfterInitUrl.clear();
          } else {
            initUrlApplied = true;
            // initUrl 调用点**之后**发出的请求是按旧模板 URL 排队的（同步
            // 沙箱无法在调用点重解析模板）：丢弃这些旧键，让重放轮按新
            // 模板重新发起。
            activeCtx.dropAjaxAfterInitUrl();
            // 基准里 `java.ajax` 是同步的：initUrl 调用点**之前**发出的请求
            // 已经真的发出去了，不能因为「模板要换」就丢弃（旧实现在这里按
            // 快照差集删掉它们，登录脚本带前置请求时少发一次）。
            // 这里先把本轮的待结算请求抓完，再用新模板重跑脚本。
            reinitUrl();
            if (!DateTime.now().isBefore(deadline)) {
              budgetHit = true;
              break;
            }
            if (activeCtx.ajaxPending.isNotEmpty ||
                activeCtx.ajaxBytesPending.isNotEmpty) {
              await ShuyuanSourceContext.settleAjax(
                activeCtx,
                source!,
                deadline: deadline,
              );
            }
            continue;
          }
        }
        final after = <String>{
          ...activeCtx.ajaxPending,
          ...activeCtx.ajaxBytesPending,
        };
        final hasNewRequests = after.difference(before).isNotEmpty;
        if (!hasNewRequests) break;
        if (!DateTime.now().isBefore(deadline)) {
          // 还有待结算请求但预算已耗尽：记录原因，不把「截断」当成
          // 「检查收敛」（旧实现这里静默 break）。
          budgetHit = true;
          break;
        }
        final fetched = await ShuyuanSourceContext.settleAjax(
          activeCtx,
          source!,
          deadline: deadline,
        );
        if (fetched == 0) break;
      }
    if (budgetHit) {
      AppLog.instance.w('[书源登录检查] 预算耗尽提前结束重放：'
          '预算=${loginCheckBudget.inMilliseconds}ms '
          '外部截止=${externalDeadline?.toIso8601String() ?? '无'} '
          '检查仍可能有未结算请求（源=${source?.bookSourceName ?? url}）');
    }
    return outcome;
  }

  /// loginCheckJs 的 `java.put/get` 变量种子：legado `AnalyzeUrl.put/get`
  /// 读 chapter → ruleData（非空优先），特例 `bookName`=ruleData.name、
  /// `title`=chapter.title（审计 §127.3.1）。
  Map<String, String> _loginCheckJavaSeed() {
    final out = <String, String>{};
    final r = ruleData;
    if (r != null) {
      r.variableMap.forEach((k, v) {
        if (v.isNotEmpty) out[k] = v;
      });
    }
    final ch = chapter;
    if (ch != null) {
      ch.variableMap.forEach((k, v) {
        if (v.isNotEmpty) out[k] = v;
      });
    }
    if (r != null) out['bookName'] = r.name;
    if (ch != null) out['title'] = ch.title;
    return out;
  }

  /// 排空 loginCheckJs 的 java.put 写入并回写 `chapter ?? ruleData`。
  void _drainLoginCheckJavaVars(JsEngine engine, Map<String, String> seed) {
    final vars = engine.takeJavaVars();
    final deleted = engine.takeJavaDeletedVars();
    // 同样消费章节快照通道，避免残留到下一轮（loginCheck 不绑定 chapter）。
    engine.takeJavaChapterVars();
    engine.takeJavaChapterDeleted();
    engine.takeJavaChapterBigVars();
    final ch = chapter;
    final r = ruleData;
    if (ch == null && r == null) return;
    void write(String k, String? v) {
      if (ch != null) {
        ch.putVariable(k, v);
      } else {
        r!.putVariable(k, v);
      }
    }

    vars.forEach((k, v) {
      if (seed[k] != v) write(k, v);
    });
    for (final k in deleted) {
      write(k, null);
    }
  }

  /// loginCheckJs 重取的 URL 选项快照（legado 在同一 AnalyzeUrl 实例上重取，
  /// 私有字段全部保留）。只带**声明型**选项，`headers` 由脚本当前 headerMap
  /// 提供（脚本 put 的头部必须优先于构造期选项头）。
  Map<String, dynamic> _loginCheckOptionSnapshot() {
    final opts = <String, dynamic>{};
    if (method != null && method!.isNotEmpty) opts['method'] = method;
    if (body != null) opts['body'] = body;
    if (charset != null && charset!.isNotEmpty) opts['charset'] = charset;
    if (retry > 0) opts['retry'] = retry;
    if (useWebView) opts['webView'] = true;
    if (webJs != null && webJs!.isNotEmpty) opts['webJs'] = webJs;
    if (bodyJs != null && bodyJs!.isNotEmpty) opts['bodyJs'] = bodyJs;
    if (dnsIp != null && dnsIp!.isNotEmpty) opts['dnsIp'] = dnsIp;
    if (proxy != null && proxy!.isNotEmpty) opts['proxy'] = proxy;
    if (requestType != null && requestType!.isNotEmpty) {
      opts['type'] = requestType;
    }
    if (serverID != null) opts['serverID'] = serverID;
    if (webViewDelayTime > 0) opts['webViewDelayTime'] = webViewDelayTime;
    if (followRedirects != null) opts['followRedirects'] = followRedirects;
    if (_syRawBody) opts['_syRawBody'] = true;
    if (_headerMapReplaced) opts['_syHeaderMode'] = 'replace';
    return opts;
  }

  /// 解析检查脚本的 JSON 结果；非法状态码维持原状态码（避免把正文里
  /// 出现的数字误判成登录状态）。
  static _LoginCheckOutcome _parseLoginCheckResult(
      String r, int statusCode) {
    if (r.isEmpty) return _LoginCheckOutcome(statusCode, null);
    final decoded = jsonDecode(r);
    if (decoded is! Map) return _LoginCheckOutcome(statusCode, null);
    final raw = decoded['o'];
    int? code;
    if (raw is int) {
      code = raw;
    } else if (raw is num) {
      code = raw.toInt();
    } else if (raw is String) {
      code = int.tryParse(raw.trim());
    }
    if (code == null || code < 100 || code > 599) {
      return _LoginCheckOutcome(statusCode, null);
    }
    final rawBody = decoded['b'];
    final rawUrl = decoded['u'];
    final rawHeaders = decoded['h'];
    final rawMsg = decoded['m'];
    final rawCt = decoded['c'];
    return _LoginCheckOutcome(
      code,
      rawBody is String ? rawBody : null,
      message: rawMsg is String && rawMsg.isNotEmpty ? rawMsg : null,
      callTimeMs: rawCt is num ? rawCt.toInt() : null,
      url: rawUrl is String && rawUrl.isNotEmpty ? rawUrl : null,
      headers: rawHeaders is Map
          ? <String, String>{
              for (final e in rawHeaders.entries)
                if (e.value != null && '${e.value}'.isNotEmpty)
                  '${e.key}': '${e.value}',
            }
          : null,
    );
  }
}

/// loginCheckJs 求值结果：状态码 + 可选的改写响应体与响应元数据
/// （legado 中检查脚本返回的 StrResponse 会替换原响应继续参与解析）。
/// 代理串（legado `getProxyClient` 的 `(http|socks4|socks5)://host:port` 口径）。
///
/// 兼容四种写法：带 scheme、裸 `host:port`、标准 `user:pass@host:port`、
/// 以及 legado 源里出现的 `host:port@user@pass` 后缀形态。
class _ProxySpec {
  const _ProxySpec(this.type, this.host, this.port, this.user, this.pass);

  final String type;
  final String host;
  final int port;
  final String user;
  final String pass;

  bool get isSocks => type.startsWith('socks');

  String get authority => '$host:$port';
}

/// 解析代理串；无法识别返回 null（调用方按直连处理并留日志）。
_ProxySpec? _parseProxy(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return null;
  var type = 'http';
  final scheme =
      RegExp(r'^(https?|socks4|socks5)://', caseSensitive: false).firstMatch(s);
  if (scheme != null) {
    type = scheme.group(1)!.toLowerCase();
    s = s.substring(scheme.end);
  }
  // 只取 host:port 段（去掉可能的路径/查询）。
  s = s.split('/').first;
  var user = '';
  var pass = '';
  final at = s.split('@');
  if (at.length >= 3) {
    // legado：host:port@user@pass
    user = at[1];
    pass = at.sublist(2).join('@');
    s = at[0];
  } else if (at.length == 2) {
    // 标准：user:pass@host:port
    final cred = at[0];
    final idx = cred.indexOf(':');
    if (idx <= 0) return null;
    user = cred.substring(0, idx);
    pass = cred.substring(idx + 1);
    s = at[1];
  }
  final colon = s.lastIndexOf(':');
  if (colon <= 0) return null;
  final host = s.substring(0, colon).trim();
  final port = int.tryParse(s.substring(colon + 1).trim());
  if (host.isEmpty || port == null || port <= 0 || port > 65535) return null;
  return _ProxySpec(type, host, port, user, pass);
}

class _LoginCheckOutcome {
  const _LoginCheckOutcome(this.code, this.body,
      {this.url, this.headers, this.message, this.callTimeMs});

  final int code;
  final String? body;

  /// 新响应的最终地址（`res.url`）；null = 沿用首取地址。
  final String? url;

  /// 新响应的响应头（`res.headers`，单值口径）；null = 沿用首取响应头。
  final Map<String, String>? headers;

  /// 新响应的 reason phrase（`res.message()`）；null = 沿用首取值。
  final String? message;

  /// 新响应的耗时（`res.callTime()`，毫秒）；null = 沿用首取值。
  final int? callTimeMs;
}

/// loginCheckJs 判定未登录（legado 语义：code==500）。上层据此引导用户
/// 前往源管理完成登录。
class ShuyuanLoginRequiredException implements Exception {
  ShuyuanLoginRequiredException({required this.url, required this.sourceName});

  final String url;
  final String sourceName;

  @override
  String toString() =>
      '书源「$sourceName」需要登录（loginCheckJs 判定未登录）：$url';
}
