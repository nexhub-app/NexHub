/// 书源解析器：实现 [SourceResolver]，桥接 PluginConfig →
/// XiaoshuoBookSource → WebBook，让书源能被 MediaApiService
/// 统一调度。
///
/// 触发条件：当 PluginConfig.selectors['xiaoshuo'] 为 Map 时（由
/// [ShuyuanAdapter] 写入），ResolverRegistry.find() 返回本解析器。
///
/// API 映射：
/// - `search`：WebBook.searchBook(key=vars['keyword'])
/// - `explore`/`latest`：WebBook.exploreBook / exploreCategory
/// - `detail`：WebBook.getBookInfo(bookUrl=vars['id'])
/// - `toc`/`chapters`：WebBook.getChapterList(book=by id)
/// - `content`：WebBook.getContent(chapterUrl=vars['url'])
library;

import 'dart:async';
import 'dart:convert';
import '../../../core/settings/general_settings.dart';
import 'dart:typed_data';

import '../../../core/models/category_entry.dart';
import '../../../core/models/episode.dart';
import '../../../core/models/explore_kind.dart';
import '../../../core/models/media_item.dart';
import '../../../core/models/related_group.dart';
import '../../../core/models/web_file_item.dart';
import '../../../core/models/novel_block.dart'
    show
        NovelBlock,
        NovelContentResult,
        NovelImageBlock,
        NovelMediaBlock,
        NovelTextBlock;
import 'package:meta/meta.dart';

import '../../../core/models/plugin_config.dart';
import '../../../core/models/source_review.dart';
import '../../../core/novel/novel_pay_result.dart';
import '../../../core/resolver/source_resolver.dart';
import '../../../core/resolver/resolver_registry.dart';
import '../../../core/resolver/webview_resolver.dart';
import '../../../core/scraper/verification_detector.dart';
import '../../../core/utils/app_log.dart';
import '../web_book/book_chapter_list.dart';
import '../web_book/book_content.dart';
import '../web_book/book_info.dart';
import '../web_book/book_list.dart';
import '../web_book/book_review.dart';
import '../model/book_source.dart';
import '../model/search_book.dart';
import '../model/source_callback_result.dart';
import '../model/xiaoshuo_book.dart';
import '../model/xiaoshuo_book_chapter.dart';
import '../analyze/js_engine.dart';
import '../analyze/analyze_rule.dart';
import '../analyze/analyze_url.dart';
import '../analyze/image_decoder.dart';
import '../analyze/source_context.dart';
import '../analyze/source_callback_budget.dart';
import '../analyze/string_utils.dart';
import '../analyze/web_file_naming.dart';
import '../shuyuan_adapter.dart';
import '../shuyuan_explore_info_store.dart';
import '../shuyuan_explore_kinds_store.dart';
import '../web_book/related_books.dart';
import '../analyze/load_cancel.dart';
import '../web_book/web_book.dart';
import 'shuyuan_interactive.dart';
import 'shuyuan_callback_host.dart';

class ShuyuanNovelResolver
    implements
        SourceResolver,
        RenderedHtmlCapable,
        ExploreCategoriesCapable,
        ExploreKindsCapable,
        SourceScriptEvalCapable {
  ShuyuanNovelResolver();

  final WebBook _webBook = WebBook();

  /// 每源运行时上下文（cookie 覆盖层/源变量/登录信息/缓存），注入对象
  /// （cookie/source/book/cache）的宿主侧。按源 id 缓存。
  final Map<String, ShuyuanSourceContext> _contexts = {};

  /// 同源串行队列：详情/目录/正文/搜索等阶段共享同一 per-source
  /// [ShuyuanSourceContext] 与池化 [JsEngine]（QuickJS 全局状态、规则桥
  /// 重放缓存、阶段缓存都是单实例）。两个 resolve 并发时会互相
  /// `clearStageCaches` / `resetRuleReplay` / 覆盖 `__syStructRaw` 等全局，
  /// 实测造成详情页解析链在 JS 求值后突然中断（真机闪退）。
  /// 同源所有 resolve 排队执行，保证任一时刻只有一个阶段操作引擎。
  static final Map<String, Future<void>> _sourceQueues = {};

  /// 在 [sourceId] 的串行队列内执行 [body]；不同源互不阻塞。
  Future<T> _serialized<T>(String sourceId, Future<T> Function() body) async {
    final prev = _sourceQueues[sourceId] ?? Future<void>.value();
    final gate = Completer<void>();
    _sourceQueues[sourceId] = gate.future;
    await prev;
    try {
      return await body();
    } finally {
      gate.complete();
      if (identical(_sourceQueues[sourceId], gate.future)) {
        _sourceQueues.remove(sourceId);
      }
    }
  }

  /// 详情阶段解析出的书籍对象（含 ruleBookInfo.tocUrl），供随后打开的目录
  /// 阶段复用——legado 的书对象在详情/加入书架时就已持有 tocUrl，目录请求
  /// 从不回落到详情页 URL。NexHub 各阶段独立调用且只回传 id，若不缓存，
  /// API 型源（宜搜/百度等，目录是独立接口）会把详情接口当目录接口请求，
  /// 章节恒为空。数量很小（只在用户浏览过的书之间滚动）。
  final Map<String, XiaoshuoBook> _bookInfoCache = {};
  static const int _bookInfoCacheLimit = 32;

  /// 缓存键 = 来源身份 + 书籍地址。
  ///
  /// 审计 N29-08：三个跨阶段缓存的旧键只有 `bookUrl`（章节只有 bookId+url），
  /// 解析器实例跨源共享——两个源产出同一书籍地址时，后写入的详情/tocUrl/
  /// 变量会被另一个源的目录/正文复用，换源读到错书。
  String _cacheKey(String origin, String url) => '${origin.trim()}\u0000$url';

  /// 书籍对象的来源身份：优先 `origin`（legado Book.origin），空则退回书源地址。
  static String _originOfBook(XiaoshuoBook book) => (book.origin ?? '').trim();

  void _rememberBookInfo(XiaoshuoBook book, [String? origin]) {
    if (book.bookUrl.isEmpty) return;
    final known = _originOfBook(book);
    final keyOrigin = known.isNotEmpty ? known : (origin ?? '').trim();
    // 没有来源身份的条目一律不缓存：跨源共享的键只会读到错书。
    if (keyOrigin.isEmpty) return;
    // 回填来源（legado Book.origin 就是书源地址），后续阶段与缓存读取同键。
    if (known.isEmpty) book.origin = keyOrigin;
    final key = _cacheKey(keyOrigin, book.bookUrl);
    _bookInfoCache.remove(key);
    _bookInfoCache[key] = book;
    if (_bookInfoCache.length > _bookInfoCacheLimit) {
      _bookInfoCache.remove(_bookInfoCache.keys.first);
    }
  }

  /// 按「书籍地址 + 来源身份」取详情缓存；来源为空时不读（宁可重抓）。
  XiaoshuoBook? _bookInfoFor(String bookUrl, String origin) {
    if (bookUrl.isEmpty || origin.trim().isEmpty) return null;
    return _bookInfoCache[_cacheKey(origin, bookUrl)];
  }

  /// 详情单飞（§169 R42-03）：同一「源 + 书籍地址」的详情抓取在飞行中时，
  /// 后来的调用复用同一个 Future，不再各自发一次详情请求。详情页冷启动会
  /// 同时发起目录与详情：目录入口的 tocUrl 补抓与随后的 detail 调用共享这次
  /// 网络请求。条目在 Future 结束（成功或失败）后立即移除，不做结果缓存
  /// （结果缓存仍以 [_bookInfoCache] 为准）。
  final Map<String, Future<XiaoshuoBook>> _bookInfoInFlight = {};

  Future<XiaoshuoBook> _fetchBookInfoSingleFlight(
    String sourceId,
    XiaoshuoBookSource bookSource,
    String bookUrl, {
    XiaoshuoBook? seedBook,
  }) {
    final key = _cacheKey(sourceId, bookUrl);
    final existing = _bookInfoInFlight[key];
    if (existing != null) return existing;
    final origin = bookSource.bookSourceUrl;
    late final Future<XiaoshuoBook> future;
    future = _webBook
        .getBookInfo(
      source: bookSource,
      bookUrl: bookUrl,
      seedBook: seedBook ?? _seedFor(bookUrl, origin),
    )
        .then((book) {
      _rememberBookInfo(book, origin);
      return book;
    }).whenComplete(() {
      if (identical(_bookInfoInFlight[key], future)) {
        _bookInfoInFlight.remove(key);
      }
    });
    _bookInfoInFlight[key] = future;
    return future;
  }

  /// 搜索/发现阶段解析出的书条目，按 bookUrl 暂存，作为详情阶段的解析
  /// 种子：legado 的 Book 对象在搜索→详情链路中持续携带书名字段，详情
  /// 规则解析为空时不会清掉已有值。NexHub 各阶段只回传 id，不暂存时
  /// 详情页会丢失搜索阶段已有的书名/作者/封面（如宜搜 API：搜索有封面，
  /// 详情封面规则缺省 → 详情页无封面）。
  final Map<String, XiaoshuoBook> _searchSeedCache = {};
  static const int _searchSeedCacheLimit = 64;

  void _rememberSearchSeed(XiaoshuoBook book) {
    if (book.bookUrl.isEmpty) return;
    final key = _cacheKey(_originOfBook(book), book.bookUrl);
    _searchSeedCache.remove(key);
    _searchSeedCache[key] = book;
    if (_searchSeedCache.length > _searchSeedCacheLimit) {
      _searchSeedCache.remove(_searchSeedCache.keys.first);
    }
  }

  /// 按「书籍地址 + 来源身份」取搜索种子；来源为空时不读。
  XiaoshuoBook? _seedFor(String bookUrl, String origin) {
    if (bookUrl.isEmpty || origin.trim().isEmpty) return null;
    return _searchSeedCache[_cacheKey(origin, bookUrl)];
  }

  /// 按书源对象取种子（调用点统一入口）。
  XiaoshuoBook? _seedForSource(String bookUrl, XiaoshuoBookSource source) =>
      _seedFor(bookUrl, source.bookSourceUrl);

  /// 目录阶段解析出的章节对象（含 index / 目录期 @put 的 variableMap），
  /// 供随后的正文请求复用——legado 的 BookChapter 实体跨阶段携带这些字段，
  /// NexHub 各阶段只回传 URL，不暂存则正文的 `chapter.index/variableMap`
  /// 恒为空壳。按「书 id + 章节 URL」索引，只在最近浏览的书章间滚动。
  final Map<String, XiaoshuoBookChapter> _chapterCache = {};
  static const int _chapterCacheLimit = 4096;

  String _chapterKey(String origin, String bookId, String url) =>
      _cacheKey(origin, '$bookId\u0000$url');

  void _rememberChapters(
      String bookId, Iterable<XiaoshuoBookChapter> chapters, String origin) {
    if (bookId.isEmpty || origin.trim().isEmpty) return;
    for (final chapter in chapters) {
      if (chapter.url.isEmpty) continue;
      final key = _chapterKey(origin, bookId, chapter.url);
      _chapterCache.remove(key);
      _chapterCache[key] = chapter;
      if (_chapterCache.length > _chapterCacheLimit) {
        _chapterCache.remove(_chapterCache.keys.first);
      }
    }
  }

  XiaoshuoBookChapter? _chapterFor(String bookId, String url, String origin) {
    if (bookId.isEmpty || url.isEmpty || origin.trim().isEmpty) return null;
    return _chapterCache[_chapterKey(origin, bookId, url)];
  }

  Iterable<XiaoshuoBookChapter> _cachedChaptersFor(
      String bookId, String origin) {
    if (origin.trim().isEmpty) return const <XiaoshuoBookChapter>[];
    final prefix = _cacheKey(origin, '$bookId\u0000');
    return _chapterCache.entries
        .where((e) => e.key.startsWith(prefix))
        .map((e) => e.value);
  }

  /// legado BookContent 外层：调用方未传 nextChapterUrl 时，按目录序号取
  /// 下一章（index+1），末章回落到首章（index 0），与 md3 的
  /// `getChapter(index+1) ?: getChapter(0)` 一致。
  @visibleForTesting
  static String nextChapterUrlFallback(
    Iterable<XiaoshuoBookChapter> chapters,
    int index,
  ) {
    String? next;
    String? first;
    for (final c in chapters) {
      if (c.url.isEmpty) continue;
      if (c.index == index + 1) next = c.url;
      if (c.index == 0) first ??= c.url;
    }
    return next ?? first ?? '';
  }

  /// 正文阶段的实际 nextChapterUrl：优先调用方传入，其次按缓存目录兜底。
  String _resolveNextChapterUrl(
    String provided,
    String bookId,
    XiaoshuoBookChapter? current,
    String origin,
  ) {
    if (provided.isNotEmpty) return provided;
    final index = current?.index;
    if (bookId.isEmpty || index == null) return '';
    return nextChapterUrlFallback(_cachedChaptersFor(bookId, origin), index);
  }

  XiaoshuoBook _seedFromSearchBook(SearchBook sb) {
    return XiaoshuoBook(
      bookUrl: sb.bookUrl,
      name: sb.name,
      author: sb.author,
      coverUrl: sb.coverUrl,
      intro: sb.intro,
      kind: sb.kind,
      lastChapter: sb.lastChapter,
      latestChapterTitle: sb.latestChapterTitle,
      tocUrl: sb.tocUrl,
      wordCount: sb.wordCount,
      // legado BookList：搜索/发现响应体在 baseUrl 即书籍地址时存入
      // infoHtml，详情阶段据此免抓取复用（见 WebBook.getBookInfo）。
      bookInfoHtml: sb.infoHtml,
      // legado SearchBook.toBook：目录响应体（整页即书时）随书携带，
      // 目录阶段免二次请求。
      tocHtml: sb.tocHtml,
      type: sb.type,
      // legado Book 的来源元数据：列表阶段写入后跨阶段保留（排序/展示）。
      origin: sb.origin ?? sb.bookSourceUrl,
      originName: sb.originName ?? sb.bookSourceName,
      originOrder: sb.originOrder,
      // legado：列表阶段写入的变量随书进入详情/目录（@get/java.get 续命）。
    )..variableMap.addAll(sb.variableMap);
  }

  /// 发现/搜索列表 → MediaItem，同时暂存解析种子供详情阶段复用。
  List<MediaItem> _mapAndSeedSearchBooks(
      List<SearchBook> books, PluginConfig source) {
    for (final sb in books) {
      _rememberSearchSeed(_seedFromSearchBook(sb));
    }
    return books.map((sb) => _searchBookToMediaItem(sb, source)).toList();
  }

  List<MediaItem> _mapAndSeedBooks(
      List<XiaoshuoBook> books, PluginConfig source) {
    for (final b in books) {
      _rememberSearchSeed(b);
    }
    return books.map((b) => _xiaoshuoBookToMediaItem(b, source)).toList();
  }

  Future<ShuyuanSourceContext> _contextFor(PluginConfig source) async {
    final ctx = _contexts[source.id] ??= await ShuyuanSourceContext.forSource(
      source.id,
    );
    // 登录窗/交互浏览器可能由另一个 ctx 实例写入并落盘。
    await ctx.refreshCookiesFromStore();
    await ctx.refreshLoginFromStore();
    return ctx;
  }

  /// legado Book.durChapterIndex / durChapterTitle：规则上下文暴露的阅读
  /// 进度字段（脚本里 `book.durChapterIndex` 可读）。调用方经 vars 传入；
  /// 缺省的阶段保持已有值（legado 的 Book 对象跨阶段持久，进度不会因
  /// 一次目录/搜索请求被清零）。
  void _seedReaderProgress(ShuyuanSourceContext ctx, Map<String, String> vars) {
    // 每次调用先重置：上一阶段传过进度、本阶段没传时不能继续沿用标记。
    ctx.readerProgressKeys.clear();
    final index = vars['durChapterIndex'];
    if (index != null) {
      ctx.bookInfo['durChapterIndex'] = '${int.tryParse(index) ?? 0}';
      ctx.readerProgressKeys.add('durChapterIndex');
    }
    final title = vars['durChapterTitle'];
    if (title != null) {
      ctx.bookInfo['durChapterTitle'] = title;
      ctx.readerProgressKeys.add('durChapterTitle');
    }
  }

  /// 重放轮次上限（安全阀）：正常多跳脚本 3–6 轮即收敛。
  static const int _maxReplayPasses = 16;

  /// 单阶段重放总时长预算。
  static const Duration _replayBudget = Duration(seconds: 120);

  /// 发现分类重放预算：进分类页前的等待，超过则先用已解析结果出 Tab。
  /// 与 [_replayBudget] 对齐：单请求超时就有 45s，预算若同为 45s，一个慢
  /// 请求就会把多跳发现脚本（jsLib→importScript→ajax→…）直接掐死。
  static const Duration _exploreCategoryBudget = Duration(seconds: 120);

  /// 无 category 的发现入口最多尝试的分类数（首个失效/为空时顺延，
  /// 避免全量串行抓取导致首页长时间加载）。
  static const int _exploreHomeFallbackLimit = 3;

  /// 是否还允许继续下一轮重放。
  bool _replayAllowed(int pass, DateTime deadline) =>
      pass + 1 < _maxReplayPasses && DateTime.now().isBefore(deadline);

  /// 本轮是否已被调用方取消（退出详情页 / 换搜索词 / 切换分类）。
  ///
  /// 取消探针挂在按源复用的上下文上，由 [AnalyzeUrl] 在等待响应期间轮询；
  /// 这里在重放轮次边界再查一次，避免「请求被取消 → 脚本换下一页」的循环
  /// 在退页后继续跑（只靠请求层取消时，脚本循环还会一轮轮重试）。
  static bool _cancelled(ShuyuanSourceContext ctx) =>
      ctx.cancelProbe?.call() == true;

  @override
  Future<dynamic> resolve(
    PluginConfig source,
    String apiName, {
    Map<String, String> vars = const {},
    void Function(List<dynamic>)? onProgress,
    void Function(bool truncated)? onTruncated,
  }) {
    // 详情单飞（§169 R42-03）：目录入口正在补抓同一本书的详情时，详情页并发的
    // detail 调用直接复用该 in-flight Future，不排进源串行队列等它结束后重抓。
    if (apiName == 'detail') {
      final id = vars['id'] ?? vars['detailUrl'] ?? '';
      final inFlight = _bookInfoInFlight[_cacheKey(source.id, id)];
      if (inFlight != null) {
        return inFlight.then((book) => _xiaoshuoBookToMediaItem(book, source));
      }
    }
    return _serialized(
      source.id,
      () => _resolveNow(source, apiName,
          vars: vars, onProgress: onProgress, onTruncated: onTruncated),
    );
  }

  Future<dynamic> _resolveNow(
    PluginConfig source,
    String apiName, {
    Map<String, String> vars = const {},
    void Function(List<dynamic>)? onProgress,
    void Function(bool truncated)? onTruncated,
  }) async {
    final shuyuanSource = ShuyuanAdapter.fromPluginConfig(source);
    if (shuyuanSource == null) {
      throw StateError(
        'ShuyuanNovelResolver received a non-shuyuan source: ${source.id}',
      );
    }
    final bookSource = shuyuanSource.toBookSource();
    final ctx = await _contextFor(source);
    // 源 URL / jsLib（引擎首次 eval 前预执行）/ `source.<field>` 快照。
    ctx.bindSource(bookSource);
    // 无已保存登录信息时按 loginUi 默认值自举（§153 R38-05）。
    await ctx.ensureLoginInfoBootstrapped();
    _seedReaderProgress(ctx, vars);
    // 协作取消（审计 U32）：调用方在 vars 里带 `__cancelToken` 时，说明这次
    // 调用属于一次「可取消的批量」（如跨源搜索）。置一个探针，由 AnalyzeUrl
    // 在等待响应时轮询——换关键词或退出页面就不再继续打源站。
    // 编码格式为 `<会话>|<代际号>`：搜索与目录各用独立会话，互不误伤。
    final String cancelRaw = vars['__cancelToken'] ?? '';
    final int sep = cancelRaw.indexOf('|');
    final String cancelScope =
        sep > 0 ? cancelRaw.substring(0, sep) : 'search_session';
    final int cancelToken =
        int.tryParse(sep > 0 ? cancelRaw.substring(sep + 1) : cancelRaw) ?? 0;
    if (cancelToken > 0) {
      ctx.cancelProbe =
          () => ShuyuanLoadCancel.isCancelled(cancelScope, cancelToken);
    } else {
      // 没有取消令牌的调用（后台下载、正文抓取等）必须把探针清掉：ctx 按源
      // 复用，上一轮详情页退出后留下的探针会一直判定「已取消」，把后续所有
      // 请求都打断（表现为「目录/正文永远抓不到」）。
      ctx.cancelProbe = null;
    }

    return ShuyuanSourceContext.run(ctx, () async {
      final replayWatch = Stopwatch()..start();
      try {
        // 「确定性重放」：脚本内 java.ajax / java.webView 首轮返回占位符并
        // 记录请求；占位符随结果传播，本循环抓取未满足请求写入缓存后重放。
        //
        // 轮次不设死 4 轮：多跳脚本（ajax→webview→ajax）需要与跳数同量级的
        // 轮次。三个安全阀：最多 [_maxReplayPasses] 轮、总时长 [_replayBudget]、
        // 以及「本轮没有任何新抓取就停」（防止 URL 带随机数的脚本无限重放）。
        //
        // 每个阶段重新开始重放：清空上一阶段/上一本书残留的瞬态缓存
        // （页面响应 / ajax / webview / 待抓取队列 + JS 全局）。只在这里清一次
        // ——循环内每一轮都依赖页面缓存，否则重放会把同一页真实重复抓多次。
        ctx.clearStageCaches();
        JsEngine.resetReplayCachesFor(source.id);
        // 事件回调（callback）允许 startBrowser 真开浏览器；其余阶段不弹。
        final isCallback = apiName == 'callback';
        var deadline = DateTime.now().add(_replayBudget);
        ctx.phaseDeadline = deadline;
        // 面包屑日志（信息级常驻）：定位「一直加载」时，最后一条日志即卡点
        // ——停在派发前说明 JS/正则同步执行卡死；停在 settle 说明网络等待。
        AppLog.instance.i('[书源重放] 开始 api=$apiName '
            '源=${bookSource.bookSourceName}');
        dynamic out;
        for (var pass = 0; pass < _maxReplayPasses; pass++) {
          // 调用方已取消（退出详情页/换搜索词）：立刻收口，不再开新一轮。
          // 只在请求层取消是不够的——脚本里的分页循环会继续发下一轮请求，
          // 每轮都失败退出，日志里看起来「退出后仍在抓」。
          if (_cancelled(ctx)) {
            AppLog.instance.i('[书源重放] 本轮已取消，停止重放 api=$apiName '
                '轮次=$pass 已用时=${replayWatch.elapsedMilliseconds}ms');
            throw StateError('本轮加载已取消');
          }
          ctx.ajaxPending.clear();
          ctx.webviewPending.clear();
          // 顺序表与本轮待办同生命周期：上一轮的键在 settle 后已清空，
          // 这里再清一次防异常路径残留（RJ02）。
          ctx.replayOrder.clear();
          // 审计 R78-02：上一轮未消费的 sleep 等待登记不跨轮残留。
          ctx.clearScriptDelays();
          ctx.deferFeedback = true;
          ctx.deferredToasts.clear();
          AppLog.instance.i('[书源重放] 轮次=$pass 派发前 '
              '已用时=${replayWatch.elapsedMilliseconds}ms');
          final dispatchWatch = Stopwatch()..start();
          try {
            out = await _dispatch(source, bookSource, apiName, vars,
                onProgress: onProgress, onTruncated: onTruncated);
          } on Object {
            if (_hasPendingReplay(ctx, openBrowsers: isCallback) &&
                _replayAllowed(pass, deadline)) {
              final settled = await _settleReplay(ctx, bookSource, source,
                  deadline: deadline, openBrowsers: isCallback);
              deadline = deadline.add(settled.waited);
              if (settled.fetched > 0) continue;
            }
            rethrow;
          }
          // 派发（同步规则求值 + 网络解析）返回即打印，与「派发完成」区分：
          // 卡在 dispatch 内时最后一条日志即为「轮次=N 派发前」，据此判断
          // 是同步 JS/正则卡死还是 dispatch 内的 await 网络等待。
          AppLog.instance.i('[书源重放] 轮次=$pass dispatch 返回 '
              '耗时=${dispatchWatch.elapsedMilliseconds}ms');
          if (!_hasPendingReplay(ctx, openBrowsers: isCallback)) return out;
          AppLog.instance.i('[书源重放] 轮次=$pass 派发完成 '
              '耗时=${dispatchWatch.elapsedMilliseconds}ms '
              '待办 ajax=${ctx.ajaxPending.length} '
              'webview=${ctx.webviewPending.length}');
          if (!_replayAllowed(pass, deadline)) break;
          final settleWatch = Stopwatch()..start();
          final settled = await _settleReplay(ctx, bookSource, source,
              deadline: deadline, openBrowsers: isCallback);
          deadline = deadline.add(settled.waited);
          AppLog.instance.i('[书源重放] 轮次=$pass settle 完成 '
              '抓取=${settled.fetched} 耗时=${settleWatch.elapsedMilliseconds}ms');
          if (settled.fetched == 0) break;
        }
        // 轮次/预算耗尽仍未收敛时，结果里会残留 `__AJAX_n__` /
        // `__WEBVIEW_n__` 占位符（表现是空正文或畸形链接）。这里只记
        // 可定位的根因，不改变返回值——把「没抓到」升级成显式失败属于
        // 语义变更，需单独拍板。
        _reportUnresolvedReplay(out, apiName, bookSource.bookSourceName);
        return out;
      } on VerificationRequiredException catch (e) {
        // 反爬拦截（Cloudflare / 滑块 / 临时挑战）。声明 useWebview 的书源（如
        // 笔趣阁）被站点的 TLS/指纹校验拦截——Dart HTTP 的客户端指纹被拒，手动
        // Cookie 验证无效。改为抛 [WebViewHtmlRequest]，交由 UI 打开真浏览器
        // 取回渲染后 HTML 再回灌源选择器解析；未声明 useWebview 的书源维持原
        // 验证流程（仅影响已显式开启的书源，不影响其它书源）。
        // 源级 useWebview 声明或本次请求 URL 选项 webView:true 均走
        // WebView 渲染回灌（legado useWebView 语义）。
        if (source.useWebview || e.preferWebView) {
          throw WebViewHtmlRequest(
            sourceId: source.id,
            apiName: apiName,
            url: e.url,
            js: e.webJs,
            // URL 阶段变量随异常回传：回灌后的列表规则要能 `@get`（基准共用
            // 同一个 RuleData，回灌是另一次请求，只能显式携带）。
            ruleData: e.urlVariables,
          );
        }
        rethrow;
      } finally {
        // 中间轮的提示已在下一轮开始前清掉；此处放行最终轮的真实反馈。
        AppLog.instance.i('[书源重放] 退出 api=$apiName '
            '耗时=${replayWatch.elapsedMilliseconds}ms');
        ctx.flushDeferredToasts();
      }
    });
  }

  /// 源作用域 JS 求值（源内嵌页面桥接：`window.qmRun` / `window.fqRun`）。
  ///
  /// 与规则求值共用同一 [ShuyuanSourceContext] 与 [JsEngine]（jsLib 已执行、
  /// `java`/`source` 已绑定），因此页面里的
  /// `qmCommentPageData.call(this,{...})` 这类片段能直接命中源内定义的函数。
  ///
  /// `java.ajax` 首轮只登记占位符：复用与 [resolve] 相同的确定性重放
  /// （抓取未满足请求 → 重跑脚本），直到无待办或预算耗尽。返回值按字符串
  /// 交给页面——多数源站的桥接函数都以 `JSON.stringify(...)` 收尾。
  ///
  /// 页面里的 `java.open("explore", url, title)`（筛选面板「查看书籍列表」）
  /// / `java.searchBook` / `java.open("login")` 没有回调调用方替它排空：
  /// 求值结束后在此交给回调宿主执行，否则页面点了没有任何反应。
  @override
  Future<String> evalSourceScript(PluginConfig source, String jsCode) =>
      // 不共享 resolve 的串行锁：浏览器页/回调可能在 resolve 等待
      // 交互式结果期间调用本方法，若排队等锁会和 resolve 互相等待
      // 形成死锁。
      _evalSourceScriptNow(source, jsCode);

  Future<String> _evalSourceScriptNow(
      PluginConfig source, String jsCode) async {
    if (jsCode.trim().isEmpty) return '';
    final shuyuanSource = ShuyuanAdapter.fromPluginConfig(source);
    if (shuyuanSource == null) return '';
    final bookSource = shuyuanSource.toBookSource();
    final ctx = await _contextFor(source);
    ctx.bindSource(bookSource);
    await ctx.ensureLoginInfoBootstrapped();
    final evaluated = await ShuyuanSourceContext.run(ctx, () async {
      // 刻意**不**清阶段缓存：页面桥接是高频重复调用（滚动分页、表情、回复），
      // 清缓存会让远端 jsLib 每次重新下载、同 URL 反复抓取。legado 的
      // `WebJsExtensions.run` 同样复用 AnalyzeRule 的缓存语义。
      // 时间锚点仍要登记：单次桥接内部也可能多轮重放（token → 列表）。
      ctx.beginReplayAnchor();
      var deadline = DateTime.now().add(_replayBudget);
      ctx.phaseDeadline = deadline;
      var out = '';
      try {
        for (var pass = 0; pass < _maxReplayPasses; pass++) {
          ctx.ajaxPending.clear();
          ctx.webviewPending.clear();
          ctx.replayOrder.clear();
          ctx.clearScriptDelays();
          // 界面跳转请求只保留最终轮的（中间轮重放会重新登记）。
          ctx.openRequests.clear();
          ctx.searchRequests.clear();
          ctx.deferFeedback = true;
          ctx.deferredToasts.clear();
          try {
            // 与 legado `WebJsExtensions.bookAndChapter` 对齐：页面脚本的
            // `book` 是当前书实体（完整字段 + 变量方法），`chapter` 是当前
            // 章节实体（含 getVariable 等辅助方法）。旧实现只绑上一轮解析
            // 的浅快照、不绑 chapter（审计 §178 R60-03）。
            final seeded = _seedBridgeBookChapter(ctx, source, bookSource);
            out = JsEngine.forSource(source.id).eval(
              jsCode,
              bindings: <String, dynamic>{
                // 书由引擎按该标记发布 `__syBookProxy`（读 ctx.bookInfo）。
                '__syBookPresent': seeded.hasBook,
                'chapter': seeded.chapter,
              },
            );
          } on Object {
            if (_hasPendingReplay(ctx) && _replayAllowed(pass, deadline)) {
              final settled = await _settleReplay(ctx, bookSource, source,
                  deadline: deadline);
              deadline = deadline.add(settled.waited);
              if (settled.fetched > 0) continue;
            }
            rethrow;
          }
          if (!_hasPendingReplay(ctx)) return out;
          if (!_replayAllowed(pass, deadline)) break;
          final settled =
              await _settleReplay(ctx, bookSource, source, deadline: deadline);
          deadline = deadline.add(settled.waited);
          if (settled.fetched == 0) break;
        }
        _reportUnresolvedReplay(out, 'evalScript', bookSource.bookSourceName);
        return out;
      } finally {
        ctx.flushDeferredToasts();
      }
    });
    await _runOpenRequests(source, takeSourceOpenRequests(ctx));
    return evaluated;
  }

  /// 页面桥 / 内嵌脚本动作共用的书、章绑定种子（审计 §178 R60-01/R60-03）。
  ///
  /// 把「当前书」实体写入 [ShuyuanSourceContext.bookInfo] / bookVars（`book`
  /// 由引擎发布为读取这些字段的 `__syBookProxy`，含 getVariable/putVariable
  /// 等完整方法面），并返回 chapter 快照 Map（引擎据此安装章节辅助方法）。
  /// 书/章来源优先级：显式 hint → 图片解码登记的当前书 → ctx.bookInfo 里的
  /// 书；都没有时 [hasBook] 为 false（脚本里 `book`/`chapter` 为 null，
  /// 与 legado 无阅读态时一致）。
  ({bool hasBook, Map<String, dynamic>? chapter}) _seedBridgeBookChapter(
    ShuyuanSourceContext ctx,
    PluginConfig source,
    XiaoshuoBookSource bookSource, {
    String? bookUrlHint,
    String? chapterUrlHint,
    String? chapterTitleHint,
    int? chapterIndexHint,
  }) {
    final active = ShuyuanImageDecoder.activeBookFor(source);
    final ctxBookUrl = ctx.bookInfo['bookUrl'] ?? '';
    final String bookUrl;
    if (bookUrlHint != null && bookUrlHint.isNotEmpty) {
      bookUrl = bookUrlHint;
    } else if (active != null && active.bookUrl.isNotEmpty) {
      bookUrl = active.bookUrl;
    } else if (ctxBookUrl.isNotEmpty) {
      bookUrl = ctxBookUrl;
    } else {
      return (hasBook: false, chapter: null);
    }
    final book = _bookInfoFor(bookUrl, bookSource.bookSourceUrl) ??
        _seedFor(bookUrl, bookSource.bookSourceUrl) ??
        ((active != null && active.bookUrl == bookUrl) ? active : null) ??
        ((ctxBookUrl == bookUrl && (ctx.bookInfo['name'] ?? '').isNotEmpty)
            ? _bookFromInfo(ctx.bookInfo, bookUrl)
            : null);
    if (book == null) {
      // 没有可用的书实体：清掉上一轮残留，按无书处理。
      ctx.bookVars.clear();
      ctx.bookBigVars.clear();
      ctx.bookBigVarsDeleted.clear();
      return (hasBook: false, chapter: null);
    }
    // 书变量层与实体同步（与 AnalyzeRule._evalJs 同口径）。
    ctx.bookVars
      ..clear()
      ..addAll(book.variableMap);
    ctx.bookBigVars
      ..clear()
      ..addAll(book.bigVariableMap);
    ctx.bookBigVarsDeleted.clear();
    ctx.seedBookInfo(book);
    // 进度提示优先于实体存储值（与阅读器 vars 同口径）。
    if (chapterTitleHint != null) {
      ctx.bookInfo['durChapterTitle'] = chapterTitleHint;
    }
    if (chapterIndexHint != null) {
      ctx.bookInfo['durChapterIndex'] = '$chapterIndexHint';
    }
    final String chapterUrl;
    if (chapterUrlHint != null && chapterUrlHint.isNotEmpty) {
      chapterUrl = chapterUrlHint;
    } else {
      chapterUrl = ShuyuanImageDecoder.activeChapterUrlFor(source) ?? '';
    }
    XiaoshuoBookChapter? chapter;
    if (chapterUrl.isNotEmpty) {
      chapter =
          _chapterFor(book.bookUrl, chapterUrl, bookSource.bookSourceUrl) ??
              XiaoshuoBookChapter(
                bookUrl: book.bookUrl,
                url: chapterUrl,
                title:
                    chapterTitleHint ?? ctx.bookInfo['durChapterTitle'] ?? '',
                index: chapterIndexHint ??
                    int.tryParse(ctx.bookInfo['durChapterIndex'] ?? '') ??
                    0,
              );
    }
    return (
      hasBook: true,
      chapter: chapter == null ? null : _chapterBindingMap(chapter),
    );
  }

  /// 从 ctx.bookInfo 快照还原一个最小书实体（实体缓存未命中时的兜底）。
  XiaoshuoBook _bookFromInfo(Map<String, String> m, String bookUrl) {
    return XiaoshuoBook(
      bookUrl: bookUrl,
      name: m['name'] ?? '',
      author: m['author'] ?? '',
      coverUrl: m['coverUrl'],
      intro: m['intro'],
      kind: m['kind'],
      type: int.tryParse(m['type'] ?? '') ?? 0,
      tocUrl: m['tocUrl'],
      wordCount: m['wordCount'],
      lastChapter: m['lastChapter'],
      origin: m['origin'],
      originName: m['originName'],
      originOrder: int.tryParse(m['originOrder'] ?? '') ?? 0,
      fixedType: int.tryParse(m['fixedType'] ?? '') ?? 0,
      totalChapterNum: int.tryParse(m['totalChapterNum'] ?? '') ?? 0,
      latestChapterTitle: m['latestChapterTitle'],
      latestChapterTime: int.tryParse(m['latestChapterTime'] ?? '') ?? 0,
      durChapterIndex: int.tryParse(m['durChapterIndex'] ?? '') ?? 0,
      durChapterTitle: m['durChapterTitle'] ?? '',
      durChapterPos: int.tryParse(m['durChapterPos'] ?? '') ?? 0,
      reverseToc: m['reverseToc'] == 'true',
      canUpdate: (m['canUpdate'] ?? 'true') == 'true',
    );
  }

  /// chapter 绑定快照：字段面与 AnalyzeRule._chapterSeed 一致。
  Map<String, dynamic> _chapterBindingMap(XiaoshuoBookChapter ch) {
    final chBaseUrl = ch.baseUrl;
    return <String, dynamic>{
      'title': ch.title,
      'url': ch.url,
      'bookUrl': ch.bookUrl,
      'baseUrl':
          (chBaseUrl != null && chBaseUrl.isNotEmpty) ? chBaseUrl : ch.url,
      'index': ch.index,
      'tag': ch.tag ?? '',
      'isVolume': ch.isVolume,
      'isVip': ch.isVip,
      'isPay': ch.isPay,
      'wordCount': ch.wordCount ?? '',
      'reviewImg': ch.reviewImg ?? '',
      'resourceUrl': ch.resourceUrl ?? '',
      'tocLevel': ch.tocLevel,
      'start': ch.start,
      'end': ch.end,
      'startFragmentId': ch.startFragmentId ?? '',
      'endFragmentId': ch.endFragmentId ?? '',
      'titleMD5': ch.titleMD5 ?? ch.effectiveTitleMD5(),
      'variable': ch.variable ?? '',
      'variableMap': Map<String, String>.from(ch.variableMap),
      '__syBigVariables': Map<String, String>.from(ch.bigVariableMap),
    };
  }

  /// 分发到各阶段处理（settle 循环体）。
  Future<dynamic> _dispatch(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    String apiName,
    Map<String, String> vars, {
    void Function(List<dynamic>)? onProgress,
    void Function(bool truncated)? onTruncated,
  }) async {
    switch (apiName) {
      case 'search':
        return await _handleSearch(source, bookSource, vars);
      case 'explore':
        return await _handleExplore(source, bookSource, vars);
      case 'category':
        // 动态筛选 Sheet 可能发 __route='category'（被 MediaApiService 剔除后
        // 不影响源 URL）；本源 routes 不含 'category'，通常已被忽略并沿用原
        // apiName。此处兜底，避免极端情况下抛 UnsupportedError。
        return await _handleExplore(source, bookSource, vars);
      case 'latest':
        return await _handleLatest(source, bookSource, vars);
      case 'detail':
        return await _handleDetail(source, bookSource, vars);
      case 'related':
        return await _handleRelated(source, bookSource, vars);
      case 'relatedModules':
        // 关联推荐的**分组**形态（模块标题 / key 保留），由详情页按模块分块
        // 展示；同为重放/验证链路内的派发，java.ajax 等脚本语义与 related 一致。
        return await _relatedGroups(source, bookSource, vars);
      case 'toc':
      case 'chapters':
      case 'episodes':
        return await _handleChapterList(source, bookSource, vars,
            onProgress: onProgress, onTruncated: onTruncated);
      case 'content':
        return await _handleContent(source, bookSource, vars);
      case 'video':
        return await _handleVideo(source, bookSource, vars);
      case 'images':
        // 漫画模块的正文路由：书源正文（img 标签/URL 列表）→ 图片 URL 列表。
        return await _handleComicImages(source, bookSource, vars);
      case 'pay':
        return await _handlePayAction(source, bookSource, vars);
      case 'reviews':
        return await _handleReviews(bookSource, vars);
      case 'reviewQuotes':
        return await _handleReviewQuotes(bookSource, vars);
      case 'reviewAction':
        return await _handleReviewAction(bookSource, vars);
      case 'scriptAction':
        return await _handleScriptAction(source, bookSource, vars);
      case 'webFiles':
        return await _handleWebFiles(source, bookSource, vars);
      case 'webFileDownload':
        return await _handleWebFileDownload(source, bookSource, vars);
      case 'callback':
        return await _handleSourceCallback(source, bookSource, vars);
      default:
        throw UnsupportedError(
          'ShuyuanNovelResolver does not support apiName: $apiName',
        );
    }
  }

  /// 本轮是否还有等待宿主处理的请求（ajax 走 HTTP，webview 走无头渲染，
  /// 交互式 await/验证码走冻结缓存）。发现阶段不弹 startBrowser；
  /// [openBrowsers] 为 true（事件回调）时 startBrowser 也计入待办。
  bool _hasPendingReplay(ShuyuanSourceContext ctx,
          {bool openBrowsers = false}) =>
      ctx.ajaxPending.isNotEmpty ||
      ctx.fileOpPending.isNotEmpty ||
      ctx.webviewPending.isNotEmpty ||
      hasPendingInteractive(ctx, includeOpenBrowsers: openBrowsers);

  /// 一次性补齐重放请求（ajax / webview / 交互式浏览器与验证码）；
  /// 返回本轮新抓取的条目数（0 = 无进展）与等待时长（供调用方延长预算）。
  ///
  /// [deadline] 透传给 settle：预算耗尽后剩余请求按失败缓存立即消解，
  /// 单个 settle 的等待也有上界（最多一个在途请求的 45s 超时）。
  Future<ShuyuanInteractiveSettleResult> _settleReplay(
    ShuyuanSourceContext ctx,
    XiaoshuoBookSource bookSource,
    PluginConfig source, {
    DateTime? deadline,
    bool openBrowsers = false,
  }) async {
    // 按脚本调用顺序**分段**结算（ajax / webview / 交互式互序）。基准里
    // `java.ajax` / `java.webView` / `startBrowserAwait` 都是同步桥，脚本
    // 先 webView 后 ajax 时请求也按这个顺序发出；旧实现固定「先 ajax 全量、
    // 再 webview 全量、最后交互」，跨类别重排会打乱会话/风控握手。
    // 段内仍是原有批量语义，纯 ajax 源只有一段，行为与改造前完全一致。
    // 交互式等待（浏览器/验证码）的耗时通过 waited 反补给调用方，不按
    // deadline 掐断——用户操作时长不可控。
    return settleShuyuanReplay(
      ctx,
      bookSource,
      pluginSource: source,
      openBrowsers: openBrowsers,
      deadline: deadline,
    );
  }

  /// 重放占位符的形态（与 `java_extensions.dart` 的 `java.ajax` /
  /// `java.webView` 生成口径一致）。
  static final RegExp _replayPlaceholderRe =
      RegExp(r'__(?:AJAX|WEBVIEW)(?:_SRC|_OVR)?_\d+__');

  /// 轮次/预算耗尽后，结果里仍残留未回填占位符时记一条可定位的告警。
  ///
  /// 只记日志、不改返回值：把「没抓到」升级成显式失败会改变现有源的失败
  /// 表现，属于语义变更，需单独拍板。
  void _reportUnresolvedReplay(
    dynamic out,
    String apiName,
    String sourceName,
  ) {
    final hit = _findReplayPlaceholder(out);
    if (hit == null) return;
    AppLog.instance.w('[书源重放] 结果含未回填占位符 $hit：'
        'api=$apiName 源=$sourceName 已到轮次/预算上限，脚本未收敛');
  }

  /// 深度受限地在结果（字符串/列表/映射）里找重放占位符。
  String? _findReplayPlaceholder(Object? v, [int depth = 0]) {
    if (v == null || depth > 4) return null;
    if (v is String) return _replayPlaceholderRe.firstMatch(v)?.group(0);
    if (v is Iterable) {
      for (final e in v) {
        final r = _findReplayPlaceholder(e, depth + 1);
        if (r != null) return r;
      }
      return null;
    }
    if (v is Map) {
      for (final e in v.entries) {
        final r = _findReplayPlaceholder(e.value, depth + 1);
        if (r != null) return r;
      }
    }
    return null;
  }

  /// 渲染回灌页面自身的最终地址（legado `StrResponse.url` / `res.url`）。
  ///
  /// 宿主在验证/跳转后经 `__renderedUrl` 透传；没有就是空串，调用方退回
  /// 请求前的地址。旧通道会拿路由模板兜底，而书源路由的 url 是空串，兜底
  /// 出来的是源根地址——不是页面地址，这里按源根识别并丢弃，避免把相对
  /// 链接拼到站点根上。
  String _renderedPageUrl(Map<String, String> vars, XiaoshuoBookSource source) {
    final raw = (vars['__renderedUrl'] ?? '').trim();
    if (raw.isEmpty) return '';
    // 只接受真实页面地址：`about:blank`（NavigateToString）与 data: 页面
    // 不能作为相对链接的基准。
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) return '';
    String strip(String s) => s.replaceAll(RegExp(r'/+$'), '');
    final base = source.bookSourceUrl.trim();
    if (base.isNotEmpty && strip(raw) == strip(base)) return '';
    return raw;
  }

  /// 宿主回传的 URL 阶段变量快照（验证回灌路径）。
  ///
  /// 直连时 `BookList` 与 `AnalyzeUrl` 共用同一份变量；回灌是另一次请求，
  /// 只能由验证异常把快照带出来，列表规则里的 `@get` 才不会读空。
  Map<String, String> _ruleDataFromVars(Map<String, String> vars) {
    final raw = vars['__ruleData'];
    if (raw == null || raw.isEmpty) return const <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return <String, String>{
          for (final e in decoded.entries) '${e.key}': '${e.value ?? ''}',
        };
      }
    } catch (_) {}
    return const <String, String>{};
  }

  /// 渲染后 HTML 回灌：WebView 过验证后拿回的整页 HTML 直接走 WebBook 规则解析，
  /// 不再重新发起直连请求（否则会再次撞 Cloudflare）。覆盖 search/explore/latest
  /// （列表类，用 [BookList] 解析）；detail/chapters/content 同样直接解析渲染
  /// HTML，不再回退直连 [resolve]（否则回灌后会再次撞墙，形成「验证→重抓→再验证」
  /// 死循环，正文/目录/详情永远为空）。
  @override
  Future<dynamic> resolveRenderedHtml(
    PluginConfig source,
    String apiName,
    String html, {
    Map<String, String> vars = const {},
  }) async {
    final shuyuanSource = ShuyuanAdapter.fromPluginConfig(source);
    if (shuyuanSource == null) {
      throw StateError(
        'ShuyuanNovelResolver received a non-shuyuan source: ${source.id}',
      );
    }
    final bookSource = shuyuanSource.toBookSource();
    // 与 resolve 同源：走 _contextFor 装载持久化 cookie / 源变量。
    // 旧实现 `?? ShuyuanSourceContext(...)` 直接新建空上下文，
    // WebView 回灌路径永远没有登录态。
    final ctx = await _contextFor(source);
    ctx.bindSource(bookSource);
    await ctx.ensureLoginInfoBootstrapped();
    _seedReaderProgress(ctx, vars);
    // 渲染回灌同样从干净的重放缓存开始，避免命中上一阶段的旧响应。
    ctx.clearStageCaches();
    JsEngine.resetReplayCachesFor(source.id);
    return ShuyuanSourceContext.run(ctx, () async {
      // 确定性重放（审计 §178 R60-02）：与 `_resolveNow` 同形。渲染回灌后
      // 规则里的 `java.ajax` / `java.webView` / 交互等待首轮只登记占位符，
      // 必须等 settle 回填缓存后重跑整段解析，否则返回的就是 `__AJAX_n__`。
      final replayWatch = Stopwatch()..start();
      // 只有收敛轮才写详情/目录/搜索种子缓存：中间轮的结果可能还带占位符，
      // 写进去会污染后续阶段。解析体里用 runCommit 登记提交动作。
      var commit = false;
      final pendingCommits = <void Function()>[];
      void runCommit(void Function() fn) {
        if (commit) {
          fn();
        } else {
          pendingCommits.add(fn);
        }
      }

      Future<dynamic> parseOnce() async {
        switch (apiName) {
          case 'search':
          case 'explore':
          case 'category':
          case 'latest':
            final isSearch = apiName == 'search';
            // 列表基址用「渲染页的实际地址」（legado `res.url`）：分类/发现页
            // 常在子路径（`/book/`、`/list/2.html`）下，按源根拼接会把相对
            // 详情链接拼错。宿主回灌时经 `__renderedUrl` 透传，未提供才退回源根。
            final renderPageUrl = _renderedPageUrl(vars, bookSource);
            final renderBaseUrl = renderPageUrl.isNotEmpty
                ? renderPageUrl
                : bookSource.bookSourceUrl;
            final books = BookList.analyzeBookList(
              bookSource: bookSource,
              baseUrl: renderBaseUrl,
              body: html,
              isSearch: isSearch,
              // 与直连 `_handleSearch` 同口径：keyword → key → title（审计 §178 R60-05）。
              searchKey: isSearch
                  ? (vars['keyword'] ?? vars['key'] ?? vars['title'] ?? '')
                  : null,
              // legado `BookList.getInfoItem`：整页回退的 bookUrl 按响应地址
              //（重定向即最终地址，否则就是规则地址；回灌拿到的地址两者都成立）。
              detailBookUrl: renderPageUrl.isNotEmpty ? renderPageUrl : null,
              // URL 阶段 `@put` 快照：列表规则 `@get` 能读到。
              ruleData: _ruleDataFromVars(vars),
            );
            // 种子暂存延后到收敛轮（见 runCommit 注释）。
            final mapped =
                books.map((sb) => _searchBookToMediaItem(sb, source)).toList();
            runCommit(() {
              for (final sb in books) {
                _rememberSearchSeed(_seedFromSearchBook(sb));
              }
            });
            return mapped;
          case 'detail':
            // 详情页：用 [BookInfo] 解析渲染后 HTML（与 [WebBook.getBookInfo] 同口径）。
            // 与直连同口径：详情缓存优先，缺失才退回搜索/发现阶段的种子书
            //（详情规则为空时保留已有字段）。
            final id = vars['id'] ?? vars['detailUrl'] ?? '';
            final pageUrl = _renderedPageUrl(vars, bookSource);
            final book = _bookInfoFor(id, bookSource.bookSourceUrl) ??
                _seedFor(id, bookSource.bookSourceUrl) ??
                XiaoshuoBook(bookUrl: id, name: '');
            BookInfo.analyzeBookInfo(
              bookSource: bookSource,
              book: book,
              // 与直连同口径：baseUrl 是请求前的书籍地址，redirectUrl 是响应
              // 最终地址（封面 / tocUrl 等相对链接按它解析）。
              baseUrl: id,
              redirectUrl: pageUrl.isNotEmpty ? pageUrl : id,
              body: html,
            );
            // 回灌解析出的 tocUrl / 书籍字段要进入跨阶段详情缓存（直连
            // `_handleDetail` 由 `_fetchBookInfoSingleFlight` 写入）。否则后续
            // 目录/正文阶段 `_bookInfoFor` 取不到这本书，目录会退回搜索种子
            // 或把详情地址当目录地址（审计 R53-01）。仅收敛轮写入。
            runCommit(() => _rememberBookInfo(book, bookSource.bookSourceUrl));
            return _xiaoshuoBookToMediaItem(book, source);
          case 'toc':
          case 'chapters':
          case 'episodes':
            // 目录：用 [BookChapterList] 解析渲染后 HTML，随后走与直连
            // [WebBook.getChapterList] **同一合并层**（审计 M13：去重 →
            // reverseToc 终序 → 全局重编号 → formatJs 单次执行；此前回灌只做
            // 单页 formatJs，卷章占位与「最新章节预览」重复项会混进目录）。
            // 分页跟随/preUpdateJs 属网络获取阶段，回灌（已取得渲染体）不适用。
            final id = vars['id'] ?? vars['detailUrl'] ?? '';
            // 与直连目录同口径：详情缓存优先（详情阶段写入的 variableMap/tocUrl
            // 不能被搜索种子压过），缺失才退回搜索种子。
            final seed = _seedFor(id, bookSource.bookSourceUrl);
            final book = _bookInfoFor(id, bookSource.bookSourceUrl) ??
                seed ??
                XiaoshuoBook(bookUrl: id, name: '');
            final pageUrl = _renderedPageUrl(vars, bookSource);
            // 目录请求地址：书对象已持有 tocUrl 时按它解析（legado
            // `AnalyzeUrl(mUrl = book.tocUrl, baseUrl = book.bookUrl)`），否则退回书籍地址；
            // 详情书缺 tocUrl 而搜索种子有时用种子的（legado 同一 Book 实体两种来源
            // 会自然合并，NexHub 两个缓存需显式取并集）。
            final bookTocUrl = (book.tocUrl ?? '').trim();
            final tocUrl = bookTocUrl.isNotEmpty
                ? bookTocUrl
                : (seed?.tocUrl ?? '').trim();
            final tocBaseUrl = tocUrl.isNotEmpty ? tocUrl : id;
            final pageChapters = await BookChapterList.analyzeChapterList(
              bookSource: bookSource,
              book: book,
              baseUrl: tocBaseUrl,
              // 章节相对链接按渲染页最终地址解析（legado `res.url`）。
              redirectUrl: pageUrl.isNotEmpty ? pageUrl : tocBaseUrl,
              body: html,
              // `-` 前缀只作用于合并后的整列（legado BookChapterList 在
              // `!reverse` 时才反转，`-` 前缀由合并层统一翻转）。解析层若先
              // 反转一次，合并层再按前缀翻一次会抵销，整页目录倒序。
              applyReverse: false,
            );
            if (pageChapters.isEmpty) throw TocEmptyException();
            final listReversed =
                (bookSource.getTocRule().chapterList ?? '').startsWith('-');
            final chapters = _webBook.mergeChapterList(
                bookSource, book, pageChapters,
                listReversed: listReversed);
            runCommit(() =>
                _rememberChapters(id, chapters, bookSource.bookSourceUrl));
            // 卷章占位过滤与直连同一层（volume 条目不进 Episodes，全卷目录
            // 返回空列表，与直连语义一致）。
            final visible = chapters.where((c) => !c.isVolume).toList();
            // 漫画阅读器以 chapterId=Episode.id 回传图片请求，id 须为章节 URL。
            return episodesFromChapters(
              visible,
              isComic: source.type == SourceType.mangaSource,
            );
          case 'images':
            // 漫画图片：渲染后 HTML 直接按正文规则取图（含 WebView 过验证后
            // 的回灌），不再回落 resolve 触发重抓/重复验证。
            final imageChapterUrl = vars['chapterId'] ??
                vars['url'] ??
                vars['chapter'] ??
                vars['cid'] ??
                '';
            if (imageChapterUrl.isEmpty) return <String>[];
            // legado 的 Book/BookChapter 跨阶段存在：渲染回灌同样要带真实实体，
            // 否则 `book.*`、`chapter.variableMap/baseUrl/title` 在图片规则里
            // 退化成空壳（同一源直连漫画正常、过验证后取图失败）。
            final imageBookId = vars['id'] ?? '';
            final imageBookReal = imageBookId.isEmpty
                ? null
                : (_bookInfoFor(imageBookId, bookSource.bookSourceUrl) ??
                    _seedFor(imageBookId, bookSource.bookSourceUrl));
            // 与 `_handleContent` 同口径：找不到书也登记（null 清空），避免
            // 回灌 `images` 分支残留上一本书的身份（审计 §178 R60-04）。
            ShuyuanImageDecoder.rememberActiveBook(source.id, imageBookReal,
                chapterUrl: imageChapterUrl);
            final imageBook =
                imageBookReal ?? XiaoshuoBook(bookUrl: '', name: '');
            final imageChapter = _chapterFor(
                    imageBookId, imageChapterUrl, bookSource.bookSourceUrl) ??
                XiaoshuoBookChapter(
                  bookUrl: imageBook.bookUrl,
                  url: imageChapterUrl,
                  title: vars['chapterTitle'] ?? '',
                  // 目录缓存未命中时按阅读进度位带 index（审计 §177 R59-03）。
                  index: int.tryParse(vars['durChapterIndex'] ?? '') ?? 0,
                );
            // 渲染页最终地址：图片相对地址按它解析（legado `res.url`）。
            final imagePageUrl = _renderedPageUrl(vars, bookSource);
            final imageBase =
                imagePageUrl.isNotEmpty ? imagePageUrl : imageChapterUrl;
            final imageBlocks = BookContent.analyzeContent(
              bookSource: bookSource,
              book: imageBook,
              bookChapter: imageChapter,
              baseUrl: imageChapterUrl,
              redirectUrl: imageBase,
              body: html,
              processTitle: false,
            );
            return imageUrlsFromBlocks(imageBlocks, baseUrl: imageBase);
          case 'content':
            // 正文：用 [BookContent] 解析渲染后 HTML（与 [WebBook.getContent] 同口径，
            // 声明式 ruleContent 而非脚本 override——书源渲染路径一致）。正文分页跟随
            // 在渲染路径下不做（WebView 取回的已是单页渲染结果），绝大多数章节单页。
            final chapterUrl = vars['url'] ?? vars['chapter'] ?? '';
            final contentBookId = vars['id'] ?? '';
            final cachedBook = contentBookId.isEmpty
                ? null
                : (_bookInfoFor(contentBookId, bookSource.bookSourceUrl) ??
                    _seedFor(contentBookId, bookSource.bookSourceUrl));
            final book = cachedBook ?? XiaoshuoBook(bookUrl: '', name: '');
            // 缓存未命中时传 null 清空（空壳不得登记，审计 §178 R60-04）。
            ShuyuanImageDecoder.rememberActiveBook(source.id, cachedBook,
                chapterUrl: chapterUrl);
            final chapter = _chapterFor(
                    contentBookId, chapterUrl, bookSource.bookSourceUrl) ??
                XiaoshuoBookChapter(
                  bookUrl: book.bookUrl,
                  url: chapterUrl,
                  title: vars['chapterTitle'] ?? '',
                  index: int.tryParse(vars['durChapterIndex'] ?? '') ?? 0,
                );
            // 渲染回灌与直连链路同口径：正文规则里的 `chapter.nextChapterUrl`
            // / 停止点判定都要拿到下一章地址（旧实现只传 baseUrl，脚本读空）。
            final renderedNextChapterUrl = _resolveNextChapterUrl(
              vars['nextChapterUrl'] ?? '',
              contentBookId,
              chapter,
              bookSource.bookSourceUrl,
            );
            final isMediaSource = bookSource.bookSourceType == 1 ||
                bookSource.bookSourceType == 4;
            // 渲染页最终地址（legado `res.url`）：正文里的相对链接/插图按它解析。
            final contentPageUrl = _renderedPageUrl(vars, bookSource);
            final contentBase =
                contentPageUrl.isNotEmpty ? contentPageUrl : chapterUrl;
            final blocks = BookContent.analyzeContent(
              bookSource: bookSource,
              book: book,
              bookChapter: chapter,
              baseUrl: chapterUrl,
              redirectUrl: contentBase,
              body: html,
              mediaSource: isMediaSource,
              nextChapterUrl: renderedNextChapterUrl.isEmpty
                  ? null
                  : renderedNextChapterUrl,
              // 整章后处理（subContent / title / replaceRegex / 缩进）统一交给
              // assembleChapter：与直连链路同一实现，渲染回灌不再丢附加正文。
              processTitle: false,
              deferChapterPostProcess: true,
            );
            final assembly = await BookContent.assembleChapter(
              bookSource: bookSource,
              book: book,
              bookChapter: chapter,
              firstBody: html,
              baseUrl: chapterUrl,
              redirectUrl: contentBase,
              blocks: blocks,
              mediaSource: isMediaSource,
              nextChapterUrl: renderedNextChapterUrl.isEmpty
                  ? null
                  : renderedNextChapterUrl,
            );
            if (assembly.blocks.isEmpty) {
              throw SourceResolveException(
                sourceId: source.id,
                apiName: 'content',
                message: '正文渲染后解析为空',
              );
            }
            return NovelContentResult(
              assembly.blocks,
              title: chapter.title.isEmpty ? null : chapter.title,
            );
          case 'video':
            // 视频/音频源播放直链：渲染后 HTML 取正文规则里的媒体 URL。
            final videoChapterUrl = vars['url'] ?? vars['chapter'] ?? '';
            final videoBookId = vars['id'] ?? '';
            final videoBook = (videoBookId.isEmpty
                    ? null
                    : (_bookInfoFor(videoBookId, bookSource.bookSourceUrl) ??
                        _seedFor(videoBookId, bookSource.bookSourceUrl))) ??
                XiaoshuoBook(bookUrl: '', name: '');
            final videoChapter = _chapterFor(
                    videoBookId, videoChapterUrl, bookSource.bookSourceUrl) ??
                XiaoshuoBookChapter(
                  bookUrl: videoBook.bookUrl,
                  url: videoChapterUrl,
                  title: vars['chapterTitle'] ?? '',
                  index: int.tryParse(vars['durChapterIndex'] ?? '') ?? 0,
                );
            final videoNextChapterUrl = _resolveNextChapterUrl(
              vars['nextChapterUrl'] ?? '',
              videoBookId,
              videoChapter,
              bookSource.bookSourceUrl,
            );
            final videoPageUrl = _renderedPageUrl(vars, bookSource);
            final videoBase =
                videoPageUrl.isNotEmpty ? videoPageUrl : videoChapterUrl;
            // 整章后处理与直连/回灌正文同口径（legado `BookContent` 外层）：
            // subContent 先于 title、同一 AnalyzeRule 实例求值、异常向上传播
            // （审计 §177 R59-05：旧实现先 analyzeContent 默认跑 title，再另起
            // 实例求 subContent 且吞异常，导致音频歌词/附加正文次序与基准相反）。
            final videoBlocks = BookContent.analyzeContent(
              bookSource: bookSource,
              book: videoBook,
              bookChapter: videoChapter,
              baseUrl: videoChapterUrl,
              // 渲染页最终地址：媒体相对地址按它解析（legado `res.url`）。
              redirectUrl: videoBase,
              body: html,
              mediaSource: true,
              nextChapterUrl:
                  videoNextChapterUrl.isEmpty ? null : videoNextChapterUrl,
              processTitle: false,
              deferChapterPostProcess: true,
            );
            final videoAssembly = await BookContent.assembleChapter(
              bookSource: bookSource,
              book: videoBook,
              bookChapter: videoChapter,
              firstBody: html,
              baseUrl: videoChapterUrl,
              redirectUrl: videoBase,
              blocks: videoBlocks,
              mediaSource: true,
              nextChapterUrl:
                  videoNextChapterUrl.isEmpty ? null : videoNextChapterUrl,
            );
            final renderedUrl = _normalizeMediaUrl(
              _firstMediaLine(videoAssembly.blocks
                      .whereType<NovelTextBlock>()
                      .map((b) => b.text)
                      .join('\n')) ??
                  _extractMediaUrl(videoAssembly.blocks),
              videoChapterUrl,
            );
            if (renderedUrl == null || renderedUrl.isEmpty) {
              throw SourceResolveException(
                sourceId: source.id,
                apiName: 'video',
                message: '渲染后正文未解析到媒体直链',
              );
            }
            final renderedAnalyze = AnalyzeUrl(
              url: renderedUrl,
              baseUrl: bookSource.bookSourceUrl,
              source: bookSource,
            );
            // 音频源（bookSourceType=1）歌词由 assembleChapter 的 subContent
            // 写入章节变量 `lyric`；视频源保持不产出歌词。
            final String? lyric =
                bookSource.bookSourceType == 1 ? videoAssembly.lyric : null;
            return VideoResult(
              url: renderedAnalyze.url,
              headers: renderedAnalyze.resolveRequestHeaders(),
              lyric: lyric,
            );
          case 'webFiles':
            // 文件类书源：用渲染后 HTML 解析详情与下载地址列表（WebView 验证后
            // 回灌，不再回落 resolve 重抓）。
            final webFileId = vars['id'] ?? vars['detailUrl'] ?? '';
            if (webFileId.isEmpty) return const <WebFileItem>[];
            final webFileBook = _seedFor(webFileId, bookSource.bookSourceUrl) ??
                XiaoshuoBook(bookUrl: webFileId, name: '');
            final webFilePageUrl = _renderedPageUrl(vars, bookSource);
            BookInfo.analyzeBookInfo(
              bookSource: bookSource,
              book: webFileBook,
              baseUrl: webFileId,
              redirectUrl:
                  webFilePageUrl.isNotEmpty ? webFilePageUrl : webFileId,
              body: html,
            );
            runCommit(
                () => _rememberBookInfo(webFileBook, bookSource.bookSourceUrl));
            return _webFilesFromBook(source, bookSource, webFileBook);
          default:
            return resolve(source, apiName, vars: vars);
        }
      }

      var deadline = DateTime.now().add(_replayBudget);
      ctx.phaseDeadline = deadline;
      AppLog.instance.i('[书源重放] 回灌开始 api=$apiName '
          '源=${bookSource.bookSourceName}');
      dynamic out;
      try {
        for (var pass = 0; pass < _maxReplayPasses; pass++) {
          ctx.ajaxPending.clear();
          ctx.webviewPending.clear();
          ctx.replayOrder.clear();
          ctx.clearScriptDelays();
          ctx.deferFeedback = true;
          ctx.deferredToasts.clear();
          pendingCommits.clear();
          commit = false;
          try {
            out = await parseOnce();
          } on Object {
            // 中间轮规则求值抛错（例如把 `__AJAX_n__` 当 URL 解析失败）时，
            // 先看是否有待办可回填；没有进展则按原错误向上抛。
            if (_hasPendingReplay(ctx) && _replayAllowed(pass, deadline)) {
              final settled = await _settleReplay(ctx, bookSource, source,
                  deadline: deadline);
              deadline = deadline.add(settled.waited);
              ctx.phaseDeadline = deadline;
              if (settled.fetched > 0) continue;
            }
            rethrow;
          }
          if (!_hasPendingReplay(ctx)) {
            // 收敛轮：把本轮登记的缓存提交动作落下去，C1/C2 见 runCommit。
            commit = true;
            for (final fn in pendingCommits) {
              fn();
            }
            return out;
          }
          if (!_replayAllowed(pass, deadline)) break;
          final settled =
              await _settleReplay(ctx, bookSource, source, deadline: deadline);
          deadline = deadline.add(settled.waited);
          ctx.phaseDeadline = deadline;
          if (settled.fetched == 0) break;
        }
        // 与 `_resolveNow` 同口径：耗尽仍不收敛时只记可定位告警，结果里的
        // 占位符不升级成显式失败（语义变更需单独拍板）。
        _reportUnresolvedReplay(out, apiName, bookSource.bookSourceName);
        return out;
      } finally {
        AppLog.instance.i('[书源重放] 回灌退出 api=$apiName '
            '耗时=${replayWatch.elapsedMilliseconds}ms');
        ctx.flushDeferredToasts();
      }
    });
  }

  // ── 发现分类解析 ──
  /// 解析书源 exploreUrl 为分类列表（支持 `名称::URL` 多行 / JSON 数组 /
  /// `<js>` 动态生成），供在线浏览页生成分类 Tab。此前静态正则解析会跳过
  /// 含 `<js>` 的 exploreUrl，这类源一个分类 Tab 都没有。
  ///
  /// 动态分类脚本在 legado 里可直接 `java.ajax`（阻塞拿真实响应）。本实现
  /// 的同步沙箱做不到，走「占位符 + 宿主抓取 + 重放」：与搜索/目录同款
  /// [ShuyuanSourceContext.settleAjax]，脚本重跑时 `java.ajax` 命中缓存
  /// 直出真数据。未 resolve 的占位符分类（断网/请求失败）直接丢弃，避免
  /// 把 `__AJAX_1__` 当 URL 生成假 Tab。
  @override
  Future<List<CategoryEntry>> resolveExploreCategories(
    PluginConfig source,
  ) async {
    final shuyuanSource = ShuyuanAdapter.fromPluginConfig(source);
    if (shuyuanSource == null) return const <CategoryEntry>[];
    final bookSource = shuyuanSource.toBookSource();
    final exploreUrl = bookSource.exploreUrl;
    if (exploreUrl == null || exploreUrl.trim().isEmpty) {
      return const <CategoryEntry>[];
    }
    final infoKey = _exploreInfoKey(source, bookSource);
    final infoMap = await ShuyuanExploreInfoStore.load(infoKey);
    final beforeInfo = Map<String, String>.from(infoMap);
    AppLog.instance.i('[书源发现] 分类列表解析开始 '
        '源=${bookSource.bookSourceName} 需要JS=${_exploreNeedsJs(exploreUrl)} '
        'exploreUrl=${exploreUrl.length > 80 ? '${exploreUrl.substring(0, 80)}…' : exploreUrl}');
    // 静态声明（文本 / JSON）不需要 JS 运行时，直接同步解析。
    if (!_exploreNeedsJs(exploreUrl)) {
      try {
        return _exploreCategories(bookSource, infoMap);
      } finally {
        // legado InfoMap：分类脚本对 text/toggle/select 的写入随源持久化。
        // 首页 fallback 与完整选项栏必须共用同一份落盘策略，否则脚本改了
        // 状态下一轮又读到旧值。
        await _saveInfoIfChanged(infoKey, beforeInfo, infoMap);
      }
    }
    final ctx = await _contextFor(source);
    ctx.bindSource(bookSource);
    await ctx.ensureLoginInfoBootstrapped();
    // 与完整选项栏共用同一份 kinds 缓存（legado `exploreKinds()` 的
    // exploreKindsMap/ACache：两条读取路径同一个 key）。动态 exploreUrl
    // 只在首次/刷新时跑脚本与网络，之后分类 Tab 直接回放；脚本里调用
    // `source.refreshExplore()` 在 applyOps 当场清缓存（审计 R59-02），
    // 本轮产出仍照常写回，入口不再二次清理。
    ctx.kindRefreshRequested = false;
    final cached = await ShuyuanExploreKindsStore.load(
      infoKey,
      exploreUrl: exploreUrl,
    );
    if (cached != null) {
      return _browsableCategories(cached, bookSource);
    }
    return ShuyuanSourceContext.run(ctx, () async {
      ctx.clearStageCaches();
      JsEngine.resetReplayCachesFor(source.id);
      var deadline = DateTime.now().add(_exploreCategoryBudget);
      ctx.phaseDeadline = deadline;
      ctx.deferredToasts.clear();
      ctx.deferFeedback = true;
      try {
        var cacheable = false;
        ({List<ExploreKind> kinds, String? error})? last;
        var entries = const <CategoryEntry>[];
        for (var pass = 0; pass < _maxReplayPasses; pass++) {
          last = _exploreKindsRaw(bookSource, infoMap);
          entries = _browsableCategories(last.kinds, bookSource);
          if (!_hasPendingReplay(ctx)) {
            cacheable = true;
            break;
          }
          if (!_replayAllowed(pass, deadline)) break;
          final settled =
              await _settleReplay(ctx, bookSource, source, deadline: deadline);
          deadline = deadline.add(settled.waited);
          if (settled.fetched == 0) break;
        }
        // 成功（有 kinds，且不是「脚本报错 + 只有 ERROR 项」）才写缓存；
        // 失败/无进展不写，下次打开仍会重试（与 resolveExploreKinds 同口径，
        // 部分成功带错误项的结果照常缓存）。
        if (cacheable &&
            last != null &&
            last.kinds.isNotEmpty &&
            !(last.error != null &&
                last.kinds.every(
                    (k) => k.title.toLowerCase().startsWith('error:')))) {
          await ShuyuanExploreKindsStore.save(infoKey, exploreUrl, last.kinds);
        }
        return entries
            .where((e) =>
                !e.id.contains('__AJAX_') && !e.id.contains('__WEBVIEW_'))
            .toList(growable: false);
      } finally {
        ctx.flushDeferredToasts();
        await _saveInfoIfChanged(infoKey, beforeInfo, infoMap);
      }
    });
  }

  /// 发现分类解析 + 空结果诊断。
  ///
  /// 分类为 0 时页面只剩「暂无内容」，用户无法判断是源没写 exploreUrl、
  /// 脚本报错，还是脚本产出的全是 `text/button/select`（没有 url）——
  /// 部分源站的发现页就属于最后一种：脚本跑通但列表接口被拒，产出 0 个可浏览项。
  List<CategoryEntry> _exploreCategories(
    XiaoshuoBookSource bookSource,
    Map<String, String> infoMap,
  ) =>
      _browsableCategories(
          _exploreKindsRaw(bookSource, infoMap).kinds, bookSource);

  /// 原始 kinds + 脚本错误（缓存落盘判定与分类过滤共用）。
  ({List<ExploreKind> kinds, String? error}) _exploreKindsRaw(
    XiaoshuoBookSource bookSource,
    Map<String, String> infoMap,
  ) {
    String? scriptError;
    final kinds = _webBook.getExploreKinds(
      bookSource,
      infoMap: infoMap,
      onScriptError: (error) {
        scriptError = error;
        AppLog.instance.w('[书源发现] 分类脚本异常：$error @${bookSource.bookSourceUrl}');
      },
    );
    return (kinds: kinds, error: scriptError);
  }

  /// 可浏览分类（url 非空）+ (title, url) 去重 + 空结果诊断。
  List<CategoryEntry> _browsableCategories(
    List<ExploreKind> kinds,
    XiaoshuoBookSource bookSource,
  ) {
    final seen = <(String, String)>{};
    final categories = <ExploreCategory>[
      for (final k in kinds)
        if (k.isBrowsable && seen.add((k.title, k.url!)))
          ExploreCategory(
            name: k.title.isNotEmpty ? k.title : k.url!,
            url: k.url!,
          ),
    ];
    if (categories.isEmpty) {
      final types = <String, int>{};
      for (final k in kinds) {
        types[k.type] = (types[k.type] ?? 0) + 1;
      }
      AppLog.instance.w('[书源发现] 无可浏览分类 kinds=${kinds.length} '
          '类型=$types 示例=${kinds.take(6).map((k) => k.title).join('|')} '
          '@${bookSource.bookSourceUrl}');
    }
    return _toCategoryEntries(categories);
  }

  /// infoMap 有净变化时才落盘（legado `InfoMap.save` 只标脏，写盘发生在
  /// 显式 `saveNow()` 或流程成功结束）；无变化重复写会放大 IO。
  Future<void> _saveInfoIfChanged(
    String infoKey,
    Map<String, String> before,
    Map<String, String> after,
  ) async {
    if (before.length == after.length) {
      var same = true;
      for (final e in after.entries) {
        if (before[e.key] != e.value) {
          same = false;
          break;
        }
      }
      if (same) return;
    }
    await ShuyuanExploreInfoStore.save(infoKey, after);
  }

  /// 解析发现页完整选项栏（legado ExploreKind）：url/text/button/toggle/
  /// select 全部保留，toggle/select 的值从持久化 infoMap 恢复（缺省时写入
  /// kind.default 或 chars 首项），viewName 逐项求值。
  ///
  /// 动态 exploreUrl / viewName 可发 `java.ajax`，沿用与发现分类相同的
  /// 占位符重放：每轮抓取未满足请求后重跑，直到无新请求或预算耗尽。
  /// 成功结果按源持久缓存（legado ACache 等效）；[refresh] 强制重抓。
  ///
  /// 单飞：同一源并发调用只跑一次（legado 按 bookSourceUrl 加 Mutex、锁内
  /// 二次读缓存）；[refresh] 先等在飞请求结束再强制重抓，避免旧结果覆盖新值。
  static final Map<String, Future<ExploreKindsResult>> _exploreKindsInflight =
      <String, Future<ExploreKindsResult>>{};

  @override
  Future<ExploreKindsResult> resolveExploreKinds(
    PluginConfig source, {
    bool refresh = false,
  }) async {
    final key = source.id;
    final running = _exploreKindsInflight[key];
    if (!refresh && running != null) return running;
    // 普通构建与 refresh 构建共用同一串行身份：refresh 也要登记自己，否则
    // 多个 refresh（或 refresh 与普通调用）会并发跑脚本并竞争写 kinds 缓存
    //（审计 N29-12）。登记发生在等待旧请求**之前**，靠身份检查避免旧 future
    // 清掉新条目。
    final future = _resolveAfterInflight(
      source,
      refresh: refresh,
      previous: refresh ? running : null,
    );
    _exploreKindsInflight[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_exploreKindsInflight[key], future)) {
        _exploreKindsInflight.remove(key);
      }
    }
  }

  /// 先等上一轮在飞请求结束（refresh 语义：先收敛旧请求再强制重抓），
  /// 再执行本轮的 kinds 构建。
  Future<ExploreKindsResult> _resolveAfterInflight(
    PluginConfig source, {
    required bool refresh,
    required Future<ExploreKindsResult>? previous,
  }) async {
    if (previous != null) {
      try {
        await previous;
      } catch (_) {}
    }
    return _resolveExploreKindsImpl(source, refresh: refresh);
  }

  Future<ExploreKindsResult> _resolveExploreKindsImpl(
    PluginConfig source, {
    required bool refresh,
  }) async {
    final shuyuanSource = ShuyuanAdapter.fromPluginConfig(source);
    if (shuyuanSource == null) return const ExploreKindsResult();
    final bookSource = shuyuanSource.toBookSource();
    final exploreUrl = bookSource.exploreUrl;
    if (exploreUrl == null || exploreUrl.trim().isEmpty) {
      return const ExploreKindsResult();
    }
    final infoKey = _exploreInfoKey(source, bookSource);
    final infoMap = await ShuyuanExploreInfoStore.load(infoKey);
    final beforeInfo = Map<String, String>.from(infoMap);
    // infoMap 的落盘时机对齐 legado `InfoMap`：只有流程成功且确有净变化时
    // 才写；失败/部分写入不落盘（旧实现在 finally 无条件 save，失败请求
    // 也会污染持久状态）。
    var infoCommitted = false;
    // 脚本调用 `source.refreshExplore()` 时已在 applyOps 当场清 kinds 缓存
    // （legado `BaseSource.refreshExplore` 清 ACache + 内存；审计 R59-02）；
    // 入口只处理显式 refresh 参数，不再消费上一轮的标记。
    final ctx = await _contextFor(source);
    ctx.bindSource(bookSource);
    await ctx.ensureLoginInfoBootstrapped();
    ctx.kindRefreshRequested = false;
    if (refresh) await ShuyuanExploreKindsStore.clear(infoKey);
    final cached = await ShuyuanExploreKindsStore.load(
      infoKey,
      exploreUrl: exploreUrl,
    );
    try {
      return await ShuyuanSourceContext.run(ctx, () async {
        ctx.clearStageCaches();
        if (cached != null) {
          final items =
              await _materializeKinds(source, bookSource, cached, infoMap);
          infoCommitted = true;
          // 缓存命中不跑脚本：此前这条路径没有任何日志，真机表现为「条目=1
          // 错误=无、且 [书源发现] 一条不出」，完全看不出走了缓存。
          final String firstTitle =
              items.isEmpty ? '-' : items.first.kind.title;
          AppLog.instance.i('[书源发现] 选项栏命中缓存 源=${source.name} '
              '条目=${items.length} '
              '首项=${firstTitle.length > 40 ? '${firstTitle.substring(0, 40)}…(${firstTitle.length}字)' : firstTitle}');
          return ExploreKindsResult(items: items, infoMap: infoMap);
        }
        JsEngine.resetReplayCachesFor(source.id);
        var deadline = DateTime.now().add(_exploreCategoryBudget);
        ctx.phaseDeadline = deadline;
        ({ExploreKindsResult result, List<ExploreKind> kinds})? built;
        try {
          for (var pass = 0; pass < _maxReplayPasses; pass++) {
            ctx.ajaxPending.clear();
            ctx.webviewPending.clear();
            ctx.clearScriptDelays();
            ctx.deferFeedback = true;
            ctx.deferredToasts.clear();
            built = await _buildExploreKinds(source, bookSource, infoMap);
            // 脚本报错可能只是占位符（java.ajax 首轮）引起的暂时失败：
            // 仍有待抓取请求时继续重放，settle 后再判定真实错误。
            if (!_hasPendingReplay(ctx)) {
              if (built.result.error == null) {
                await ShuyuanExploreKindsStore.save(
                    infoKey, exploreUrl, built.kinds);
                infoCommitted = true;
              }
              return built.result;
            }
            if (!_replayAllowed(pass, deadline)) return built.result;
            final settled = await _settleReplay(ctx, bookSource, source,
                deadline: deadline);
            deadline = deadline.add(settled.waited);
            // 抓取失败/无进展：保留错误态，不写缓存（下次打开仍会重试）。
            if (settled.fetched == 0) return built.result;
          }
          return built?.result ?? ExploreKindsResult(infoMap: infoMap);
        } finally {
          ctx.flushDeferredToasts();
        }
      });
    } on Object catch (e) {
      AppLog.instance.e('[书源发现] 选项栏构建异常 源=${source.name}(${source.id}): '
          '$e');
      return ExploreKindsResult(infoMap: infoMap, error: '$e');
    } finally {
      // toggle/select 默认值与 viewName/action 的 infoMap 变化落盘。
      if (infoCommitted) {
        await _saveInfoIfChanged(infoKey, beforeInfo, infoMap);
      }
    }
  }

  Future<({ExploreKindsResult result, List<ExploreKind> kinds})>
      _buildExploreKinds(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> infoMap,
  ) async {
    List<ExploreKind> kinds;
    String? scriptError;
    try {
      kinds = _webBook.getExploreKinds(
        bookSource,
        infoMap: infoMap,
        onScriptError: (e) => scriptError ??= e,
      );
    } on Object catch (e) {
      return (
        result: ExploreKindsResult(infoMap: infoMap, error: '$e'),
        kinds: const <ExploreKind>[],
      );
    }
    if (kinds.isEmpty && scriptError != null) {
      // 对齐 legado `exploreKinds()`：脚本异常生成可见错误项，而不是
      // 伪装成「该源没有发现页」。同时在运行日志留下完整错误与源标识。
      AppLog.instance.e('[书源发现] 分类脚本异常 源=${source.name}(${source.id}): '
          '$scriptError');
      return (
        result: ExploreKindsResult(infoMap: infoMap, error: scriptError),
        kinds: const <ExploreKind>[],
      );
    }
    // `getExploreKinds` 在「脚本失败且无其它分类」时会造一条 `ERROR:<msg>`
    // 项返回：kinds 非空、result.error 却为空，上层只看到「条目=1 错误=无」，
    // 真正的错误被埋在条目标题里、诊断后缀进不了日志。提升为真实错误态。
    if (scriptError != null &&
        kinds.isNotEmpty &&
        kinds.every(
            (ExploreKind k) => k.title.toLowerCase().startsWith('error:'))) {
      AppLog.instance.e('[书源发现] 分类脚本异常（唯一错误项） '
          '源=${source.name}(${source.id}): $scriptError');
      return (
        result: ExploreKindsResult(infoMap: infoMap, error: scriptError),
        kinds: const <ExploreKind>[],
      );
    }
    if (scriptError != null) {
      // 部分分类成功时错误项会被 UI 省略：至少留一条日志。
      AppLog.instance.w('[书源发现] 分类脚本异常（部分成功） '
          '源=${source.name}(${source.id}): $scriptError');
    }
    final items = await _materializeKinds(source, bookSource, kinds, infoMap);
    // 条目数与首项明细：发现页「只有 1 项」时，必须能一眼看出那条是什么
    // （整段 HTML 被当成一项？只返回一个分类？错误项被过滤？）。
    if (items.isNotEmpty) {
      final ExploreKind first = items.first.kind;
      final String t = first.title;
      AppLog.instance.i('[书源发现] 分类条目 共=${items.length} '
          '首项=${t.length > 40 ? '${t.substring(0, 40)}…(${t.length}字)' : t} '
          '类型=${first.type} url=${first.url == null ? '无' : '${first.url!.length}字'}');
    }
    return (
      result: ExploreKindsResult(items: items, infoMap: infoMap),
      kinds: kinds,
    );
  }

  /// 把解析出的 kinds 变成可渲染条目：补齐 toggle/select 默认值并求值
  /// viewName（缓存命中与网络解析共用）。
  Future<List<ExploreKindItem>> _materializeKinds(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    List<ExploreKind> kinds,
    Map<String, String> infoMap,
  ) async {
    final items = <ExploreKindItem>[];
    // 先把所有条目的旧 trim 键值迁到原始 title 键：viewName/action 脚本
    // 可能在任意条目上直接读另一条目的原文键（审计 §178 R60-06）。
    for (final kind in kinds) {
      _migrateLegacyTrimmedTitleInfo(kind, infoMap);
    }
    for (final kind in kinds) {
      final value = _buildKindValue(kind, infoMap);
      var displayName = kind.title;
      final viewName = kind.viewName?.trim() ?? '';
      if (viewName.isNotEmpty) {
        // legado：viewName 非空即覆盖显示名（逻辑求值空结果 → "null"、脚本
        // 抛错 → "err"；不再回落到 kind.title），空标题/不可浏览 kind 也不
        // 丢弃（基准保留并渲染，审计 §196 R75-02）。
        displayName = await _resolveKindViewName(source, viewName, infoMap,
            baseUrl: bookSource.bookSourceUrl);
      }
      if (displayName.isEmpty) displayName = kind.url ?? '';
      items.add(ExploreKindItem(
        kind: kind,
        displayName: displayName,
        value: value,
      ));
    }
    return items;
  }

  /// text 取 infoMap 已有值；toggle/select 缺省时写入并返回默认值。
  String _buildKindValue(ExploreKind kind, Map<String, String> infoMap) {
    switch (kind.recognizedType) {
      case ExploreKindType.text:
        return infoMap[kind.title] ?? '';
      case ExploreKindType.toggle:
      case ExploreKindType.select:
        final existing = infoMap[kind.title];
        if (existing != null && existing.isNotEmpty) return existing;
        final options = _kindOptions(kind);
        // legado `kind.default ?: chars.first()`：显式默认值（含空串/空白）原样
        // 采用，不再 trim 后回落（审计 §178 R60-06）。
        final value = kind.defaultValue ?? options.first;
        infoMap[kind.title] = value;
        return value;
      default:
        return '';
    }
  }

  /// R60-06：`ExploreKind.title` 现按基准原样保留（不 trim）。旧版本把 trim
  /// 后的 title 当作 infoMap 键落盘；这里在读取前把旧键值迁到原始 title 键，
  /// 避免升级后历史选项值读不到。原文键已有值时以原文键为准（同一份
  /// infoMap 里原文键与 trim 键并存时由原文键获胜）。
  static void _migrateLegacyTrimmedTitleInfo(
    ExploreKind kind,
    Map<String, String> infoMap,
  ) {
    final raw = kind.title;
    final trimmed = raw.trim();
    if (trimmed == raw || infoMap.containsKey(raw)) return;
    final legacy = infoMap[trimmed];
    if (legacy != null) infoMap[raw] = legacy;
  }

  /// toggle/select 的可选值（legado：chars 缺失时用占位文案，不让 UI 崩）。
  static List<String> _kindOptions(ExploreKind kind) {
    if (kind.chars.isNotEmpty) return kind.chars;
    return const <String>['chars', 'is null'];
  }

  /// infoMap 的 Java Map 兼容面（legado 的 infoMap 是 InfoMap/MutableMap）：
  /// viewName/action 脚本会调 get/put/remove/containsKey/save。方法以
  /// 非枚举属性挂载，`JSON.stringify(infoMap)` 仍只输出数据键。
  /// 与发现页 `exploreUrl` 求值共用同一套 InfoMap 兼容面。
  static const String _infoMapCompatJs = infoMapCompatJs;

  /// viewName：`'字面量'`（长度 3–19）直接取内容，其余按 JS 求值
  /// （legado ExploreKindUiUseCase.ResolveDisplayName → BaseSource.evalJS，
  /// 脚本可读 `infoMap` 与 `baseUrl`=书源 URL；求值为空 → `"null"`，抛错 →
  /// `"err"`，审计 §196 R75-01）。
  Future<String> _resolveKindViewName(
    PluginConfig source,
    String viewName,
    Map<String, String> infoMap, {
    required String baseUrl,
  }) async {
    final literal = _literalViewName(viewName);
    if (literal != null) return literal;
    if (viewName.trim().toLowerCase().startsWith('<useweb>')) {
      return '书城导航';
    }
    final engine = JsEngine.forSource(source.id);
    // 选项栏脚本同样直接 eval（不经规则求值管线）：求值前先确保
    // `source` / `java` 已就绪，避免整块选项栏因一行 ReferenceError 全灭。
    engine.ensureGlobals();
    final ctx = ShuyuanSourceContext.current;
    final javaSeed =
        ctx == null ? const <String, String>{} : JsEngine.baseSourceVarSeed(ctx);
    // legado 的 viewName 与 action 共用同一个 live InfoMap；NexHub 旧实现把
    // 副本传进脚本，脚本里的 `infoMap.put(...)` 副作用直接丢失。快照放
    // `finally` 内（与 action 同口径）：脚本中途抛错前写入/删除的键同样
    // 保留，且宿主整体替换 map——`remove`/`clear` 的删除不只是增改。
    // legado：`takeUnless { it.isNullOrEmpty() } ?: "null"` 外层 `getOrElse
    // { "err" }`——表达式抛错（含语法错、ReferenceError）记 __e，finally
    // 仍写回已发生的 infoMap 副作用（审计 §196 R75-01）。
    final wrapped = '(function () {\n$_infoMapCompatJs'
        '  var __e = false;\n'
        '  var __r;\n'
        '  try {\n'
        '    __r = eval(${jsonEncode(viewName)});\n'
        '  } catch (__err) {\n'
        '    __e = true;\n'
        '  } finally {\n'
        '    globalThis.__syKindViewInfo = JSON.stringify({\n'
        '      r: __r == null ? "" : String(__r),\n'
        '      e: __e,\n'
        '      m: infoMap\n'
        '    });\n'
        '  }\n'
        '})()';
    var engineFailed = false;
    try {
      engine.eval(
        wrapped,
        bindings: <String, dynamic>{
          'infoMap': Map<String, String>.from(infoMap),
          'baseUrl': baseUrl,
        },
      );
    } catch (_) {
      engineFailed = true;
    }
    // `java.put/delete` 的源变量回写：viewName 是 BaseSource.evalJS 直求值，
    // 脚本里的 java.put 与 action 一样属于已提交副作用，不能 take 后丢弃。
    if (ctx != null) {
      engine.drainBaseSourceVars(ctx, javaSeed);
    } else {
      engine.takeJavaVars();
      engine.takeJavaDeletedVars();
    }
    if (engineFailed) return 'err';
    var failed = false;
    var hasSnapshot = false;
    String? outcome;
    try {
      // 快照在 finally 内写好，用只读取值（不重置绑定、不覆盖 java 变量）。
      final snap = engine.evalGlobalExpr(
        'typeof globalThis.__syKindViewInfo === "string" ? '
        'globalThis.__syKindViewInfo : ""',
      );
      if (snap != null && snap.isNotEmpty) {
        final snapshot = jsonDecode(snap);
        if (snapshot is Map) {
          hasSnapshot = true;
          failed = snapshot['e'] == true;
          final raw = snapshot['r'];
          if (!failed && raw != null) outcome = '$raw';
          if (snapshot['m'] is Map) {
            final m = snapshot['m'] as Map;
            // 整体替换而非合并：脚本 `remove`/`clear` 掉的键必须从宿主消失。
            final next = <String, String>{
              for (final e in m.entries)
                if (e.value != null) e.key.toString(): e.value.toString(),
            };
            infoMap
              ..clear()
              ..addAll(next);
          }
        }
      }
    } catch (_) {}
    if (!hasSnapshot || failed) return 'err';
    final text = outcome ?? '';
    return text.isEmpty ? 'null' : text;
  }

  static String? _literalViewName(String viewName) {
    if (viewName.length < 3 || viewName.length > 19) return null;
    if (viewName.startsWith("'") && viewName.endsWith("'")) {
      return viewName.substring(1, viewName.length - 1);
    }
    return null;
  }

  /// 持久化单个选项值（text 输入 / toggle、select 选择）。
  @override
  Future<void> setExploreKindValue(
    PluginConfig source,
    String title,
    String value,
  ) async {
    final shuyuanSource = ShuyuanAdapter.fromPluginConfig(source);
    if (shuyuanSource == null) return;
    final bookSource = shuyuanSource.toBookSource();
    final infoKey = _exploreInfoKey(source, bookSource);
    final infoMap = await ShuyuanExploreInfoStore.load(infoKey);
    infoMap[title] = value;
    await ShuyuanExploreInfoStore.save(infoKey, infoMap);
  }

  /// 执行选项 action 脚本。
  ///
  /// 与登录脚本同款 mini-settle：`java.ajax`/`java.webView` 先记占位符，
  /// 宿主抓取后重放；脚本里的 `java.startBrowser/openUrl/refreshExplore/
  /// copyText` 经 syOp 排空回传给 UI 执行。action 对 infoMap 的修改
  /// （`infoMap.put(...)` / 下标赋值）在执行后落盘。
  @override
  Future<ExploreKindActionResult> executeExploreKindAction(
    PluginConfig source,
    ExploreKind kind,
  ) async {
    final action = kind.action?.trim() ?? '';
    if (action.isEmpty) return const ExploreKindActionResult();
    final shuyuanSource = ShuyuanAdapter.fromPluginConfig(source);
    if (shuyuanSource == null) return const ExploreKindActionResult();
    final bookSource = shuyuanSource.toBookSource();
    final infoKey = _exploreInfoKey(source, bookSource);
    final infoMap = await ShuyuanExploreInfoStore.load(infoKey);
    final ctx = await _contextFor(source);
    ctx.bindSource(bookSource);
    await ctx.ensureLoginInfoBootstrapped();
    final engine = JsEngine.forSource(source.id);
    // action 脚本（如 fqClassicSelect(source, java, infoMap, "group")）直接
    // eval，求值前先确保预置全局就绪。
    engine.ensureGlobals();
    try {
      return await ShuyuanSourceContext.run(ctx, () async {
        ctx.clearStageCaches();
        engine.resetReplayCaches();
        var deadline = DateTime.now().add(_exploreCategoryBudget);
        ctx.phaseDeadline = deadline;
        try {
          for (var pass = 0; pass < _maxReplayPasses; pass++) {
            ctx.ajaxPending.clear();
            ctx.webviewPending.clear();
            ctx.clearScriptDelays();
            ctx.kindBrowserOpens.clear();
            // 界面跳转请求与选项栏待办同生命周期：中间轮重放会重新登记，
            // 只保留最终轮的，避免同一动作重复打开页面。
            ctx.openRequests.clear();
            ctx.searchRequests.clear();
            ctx.kindRefreshRequested = false;
            ctx.copiedTexts.clear();
            ctx.deferFeedback = true;
            ctx.deferredToasts.clear();
            _runKindAction(engine, action, infoMap, bookSource.bookSourceUrl);
            _syncInfoMapFromJs(engine, infoMap);
            if (!_hasPendingReplay(ctx)) break;
            if (!_replayAllowed(pass, deadline)) break;
            final settled = await _settleReplay(ctx, bookSource, source,
                deadline: deadline);
            deadline = deadline.add(settled.waited);
            if (settled.fetched == 0) break;
          }
          // `java.open` / `java.searchBook`（登录、搜索、发现跳转）：选项栏
          // 界面没有对应分支，交给回调宿主执行。先于源页面浏览器落地——浏览器
          // 打开期间页面桥会复用同一上下文求值，不能让本轮请求留到那之后。
          await _runOpenRequests(source, takeSourceOpenRequests(ctx));
          // `java.showBrowser(url, html, js)`（源自带的筛选/段评页）必须连同
          // HTML 进源页面浏览器，页面里的 `java.open(...)` 才有桥可走。旧实现
          // 只把 url 交给界面开内置浏览器，等于打开站点根地址——交互式发现页
          // （分类全是按钮、点了先弹筛选面板）因此整排白屏。纯 URL 的
          // startBrowser/openUrl 行为不变，仍交给界面开内置浏览器。
          final urlOnly = <Map<String, String>>[];
          ctx.kindBrowserOpens.removeWhere((open) {
            if ((open['html'] ?? '').trim().isEmpty) {
              urlOnly.add(open);
              return true;
            }
            return false;
          });
          if (ctx.kindBrowserOpens.isNotEmpty) {
            try {
              await settleShuyuanInteractive(
                ctx,
                bookSource,
                pluginSource: source,
                openBrowsers: true,
              );
            } on Object catch (e) {
              AppLog.instance.w('[发现页] 源页面浏览器打开失败: $e');
            }
          }
          return ExploreKindActionResult(
            openRequests: <ExploreKindOpenRequest>[
              for (final open in urlOnly)
                if ((open['url'] ?? '').isNotEmpty)
                  ExploreKindOpenRequest(
                    url: open['url']!,
                    title: open['title'] ?? '',
                  ),
            ],
            refreshKinds: ctx.kindRefreshRequested,
            copiedTexts: List<String>.from(ctx.copiedTexts),
          );
        } finally {
          ctx.flushDeferredToasts();
        }
      });
    } finally {
      engine.takeJavaVars();
      await ShuyuanExploreInfoStore.save(infoKey, infoMap);
    }
  }

  /// 执行脚本登记的界面跳转请求。请求已从上下文取走，执行失败只记日志——
  /// 不能让跳转异常盖掉脚本的其余结果。
  Future<void> _runOpenRequests(
    PluginConfig source,
    List<Map<String, String>> openRequests,
  ) async {
    if (openRequests.isEmpty) return;
    try {
      await shuyuanOpenRequestsHandler(source, openRequests);
    } on Object catch (e) {
      AppLog.instance.w('[书源回调] open 请求执行失败: $e');
    }
  }

  /// 执行 action：先给 infoMap 补 Map.put/get/remove/containsKey 兼容方法
  /// （legado 的 infoMap 是 HashMap，脚本常用 `.put`），再 eval 脚本体。
  /// `baseUrl` 与 legado `BaseSource.evalJS` 一致绑定为书源 URL。
  ///
  /// 脚本对 infoMap 的副作用必须在**同一次**求值内快照：引擎按 legado 口径
  /// 每次求值重置未传入的绑定（审计 R29-13），若在求值结束后另起一次
  /// `JSON.stringify(infoMap)` 读到的是 undefined，`infoMap.put` 全部丢失
  /// （审计 R53-04）。快照放 finally：脚本中途抛错前写入的改动同样保留
  /// （legado 绑定的是同一个可变 InfoMap 对象）。
  void _runKindAction(
    JsEngine engine,
    String action,
    Map<String, String> infoMap,
    String baseUrl,
  ) {
    final wrapped = '(function () {\n$_infoMapCompatJs'
        '  try {\n'
        '    return eval(${jsonEncode(action)});\n'
        '  } finally {\n'
        '    globalThis.__syKindActionInfo = JSON.stringify(infoMap);\n'
        '  }\n'
        '})()';
    engine.eval(wrapped, bindings: <String, dynamic>{
      'infoMap': Map<String, String>.from(infoMap),
      'baseUrl': baseUrl,
    });
  }

  void _syncInfoMapFromJs(
    JsEngine engine,
    Map<String, String> infoMap,
  ) {
    try {
      final raw =
          engine.eval('typeof globalThis.__syKindActionInfo === "string" ? '
              'globalThis.__syKindActionInfo : ""');
      try {
        engine.eval('globalThis.__syKindActionInfo = undefined');
      } catch (_) {}
      engine.takeJavaVars();
      if (raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      infoMap
        ..clear()
        ..addAll(<String, String>{
          for (final e in decoded.entries)
            e.key.toString(): e.value?.toString() ?? '',
        });
    } catch (_) {}
  }

  /// infoMap 的持久化键：优先书源 URL（与 legado `infoMap_<key>` 对齐），
  /// 未声明 URL 时退回内部源 id。
  static String _exploreInfoKey(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
  ) {
    final url = bookSource.bookSourceUrl.trim();
    return url.isNotEmpty ? url : source.id;
  }

  /// exploreUrl 是否含需要 JS 求值的片段（整串或分段 `@js:`/`<js>`）。
  /// 前缀忽略大小写（legado `startsWith(..., true)`）。
  static bool _exploreNeedsJs(String exploreUrl) {
    final trimmed = exploreUrl.trim();
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('@js:') || lower.startsWith('<js>')) return true;
    for (final line in trimmed.split(RegExp(r'&&|\n'))) {
      final t = line.trim().toLowerCase();
      if (t.startsWith('@js:') || t.startsWith('<js>')) return true;
    }
    return false;
  }

  List<CategoryEntry> _toCategoryEntries(List<ExploreCategory> entries) {
    return entries
        .map((e) => CategoryEntry(
              id: e.url,
              title: e.name.isNotEmpty ? e.name : e.url,
            ))
        .toList();
  }

  // ── 搜索 ──
  Future<List<MediaItem>> _handleSearch(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final keyword = vars['keyword'] ?? vars['key'] ?? vars['title'] ?? '';
    if (keyword.isEmpty) return <MediaItem>[];

    final page = int.tryParse(vars['page'] ?? '1') ?? 1;
    final results = await _webBook.searchBook(
      source: bookSource,
      key: keyword,
      page: page,
    );
    return _mapAndSeedSearchBooks(results, source);
  }

  // ── 发现：按分类 URL 抓取 ──
  Future<List<MediaItem>> _handleExplore(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    // legado ExploreBooksUseCase（审计 M18）：首页模块 args 以
    // setTemporaryVariable 进入发现请求——`source.getVariable()` 优先读到
    // args，请求结束后丢弃、不写持久源变量。NexHub 的首页板块 params
    // （除 page/__route/category 等路由保留键外）桥接为同一层临时变量。
    const reserved = {'page', '__route', 'category'};
    final moduleArgs = <String, String>{
      for (final e in vars.entries)
        if (!reserved.contains(e.key) && e.value.isNotEmpty) e.key: e.value,
    };
    final ctx = ShuyuanSourceContext.current;
    if (ctx != null && moduleArgs.isNotEmpty) {
      // 整串槽位（RJ01）：基准里无参 `source.getVariable()` 读的是整段 args，
      // 键值 Map 替代不了它。NexHub 的模块参数本身就以 Map 声明（源 JSON 的
      // `params`），其 JSON 形态就是可原样回读的整串——脚本
      // `JSON.parse(source.getVariable())` 能拿回同一份键值，写回仍走持久源变量，
      // 临时层只活到本次请求结束。
      ctx.beginTemporaryVars(<String, String>{
        ...moduleArgs,
        '__variable': jsonEncode(moduleArgs),
      });
    }
    try {
      return await _handleExploreInner(source, bookSource, vars);
    } finally {
      if (ctx != null && moduleArgs.isNotEmpty) {
        ctx.endTemporaryVars();
      }
    }
  }

  Future<List<MediaItem>> _handleExploreInner(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final page = int.tryParse(vars['page'] ?? '1') ?? 1;

    // 筛选驱动的分类页：URL 结构由源声明（`filters.urlTemplate`），引擎只做
    // 「占位符替换 + 空值省段」，不假设任何站点的路径形状。
    //
    // 关键：绝不能给未选维度塞默认值（否则会强制「连载 / 30万字以上 / 最新更新」
    // 等，把用户想看的「全部」也限死）。未选维度由 [applyFilterTemplate] 直接
    // 省略对应路径段；用户显式选「全部」(`all`/空) 也等同省略。
    final filterTemplate = source.filters?.urlTemplate.trim() ?? '';
    if (filterTemplate.isNotEmpty) {
      final filterVars = <String, String>{
        for (final entry in vars.entries)
          entry.key: entry.value.trim() == 'all' ? '' : entry.value,
      };
      final filterKeys = _filterParamKeys(source.filters);
      final hasSelection =
          filterKeys.any((k) => (filterVars[k] ?? '').isNotEmpty);
      if (hasSelection) {
        final filterUrl = applyFilterTemplate(filterTemplate, filterVars);
        if (filterUrl.isNotEmpty) {
          final books = await _webBook.exploreCategory(
            source: bookSource,
            categoryUrl: filterUrl,
            page: page,
            // 筛选地址是运行期拼出的，没有书源 kind.url 的页码规则语义：
            // 地址自身不带页码规则时允许补 page 参数翻页。
            usePageParamFallback: true,
          );
          return _mapAndSeedBooks(books, source);
        }
      }
    }

    final categoryUrl = vars['category'];

    if (categoryUrl != null && categoryUrl.isNotEmpty) {
      final books = await _webBook.exploreCategory(
        source: bookSource,
        categoryUrl: categoryUrl,
        page: page,
      );
      return _mapAndSeedBooks(books, source);
    }

    // 没指定分类时，走全量发现页。书源未配置 exploreUrl（纯搜索源，无发现页）
    // 时优雅返回空列表，避免把「书源未配置 exploreUrl」当作错误刷红屏/
    // 空态误导用户（真实网络错误仍会正常抛出由上层重试）。
    if (bookSource.exploreUrl == null || bookSource.exploreUrl!.isEmpty) {
      return <MediaItem>[];
    }

    // 首页 latest 板块（未指定分类）：legado 的发现页一次只加载一个分类，
    // NexHub 无分类入口时取首个可浏览分类。首个分类失效（断链/拦截）或为空时
    // 继续尝试后续分类，避免首页直接呈现空列表；尝试数有上限，不做全量串行
    // 抓取（同 host 限流下可达数十秒）。拿到首个非空结果即停。
    //
    // 分类列表走 [resolveExploreCategories]（而不是直接调引擎）：动态
    // exploreUrl 需要持久化 infoMap，并在脚本改动后回写——旧实现在这里传
    // 空 Map 且不保存，分类脚本写入的 text/toggle 状态直接丢失。
    // 分类脚本（exploreUrl）不在发现请求的临时变量作用域里执行：基准
    // `exploreKinds()` 的源对象不带模块 args，`source.getVariable()` 读持久
    // 源变量（审计 §177 R59-01）。临时层只包住真正的发现请求 URL 展开。
    final exploreCtx = ShuyuanSourceContext.current;
    final categories = exploreCtx == null
        ? await resolveExploreCategories(source)
        : await exploreCtx
            .runWithoutTemporaryVars(() => resolveExploreCategories(source));
    if (categories.isEmpty) return <MediaItem>[];
    Object? firstError;
    for (final category in categories.take(_exploreHomeFallbackLimit)) {
      try {
        final books = await _webBook.exploreCategory(
          source: bookSource,
          categoryUrl: category.id,
          page: page,
        );
        if (books.isNotEmpty) return _mapAndSeedBooks(books, source);
      } on Object catch (e) {
        firstError ??= e;
      }
    }
    // 全部尝试都失败时保留首个错误（验证流程/网络诊断依赖原始异常类型）。
    if (firstError != null) throw firstError;
    return <MediaItem>[];
  }

  /// 源声明的筛选参数名（`filters.groups[].param` 去重）。
  ///
  /// 用于判断「用户是否真的选了某个筛选维度」：只看声明过的参数，
  /// 避免 `page`/`category` 这类内部变量把模板误判为有筛选。
  static Set<String> _filterParamKeys(SourceFilterConfig? filters) {
    if (filters == null) return const <String>{};
    final keys = <String>{};
    for (final g in filters.groups) {
      if (g.param.isNotEmpty) keys.add(g.param);
    }
    for (final list in filters.byCategory.values) {
      for (final g in list) {
        if (g.param.isNotEmpty) keys.add(g.param);
      }
    }
    return keys;
  }

  // ── latest：等同 explore（发现页） ──
  Future<List<MediaItem>> _handleLatest(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    return _handleExplore(source, bookSource, vars);
  }

  // ── 详情 ──
  Future<MediaItem> _handleDetail(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final id = vars['id'] ?? vars['detailUrl'] ?? '';
    if (id.isEmpty) {
      throw ArgumentError('detail requires vars["id"]');
    }
    AppLog.instance.i('[书源详情] _handleDetail 开始 id=$id');
    // §169 R42-03：冷启动时详情页先起目录、后发详情，目录入口的 tocUrl 补抓
    // 可能已解析出同一本书；缓存命中直接复用，未命中走单飞抓取（与目录补抓
    // 共享同一个 in-flight Future）。
    final book = _bookInfoFor(id, bookSource.bookSourceUrl) ??
        await _fetchBookInfoSingleFlight(source.id, bookSource, id);
    AppLog.instance.i('[书源详情] getBookInfo 返回 书名=${book.name}');
    AppLog.instance.i('[书源详情] _handleDetail 完成 书名=${book.name}');
    return _xiaoshuoBookToMediaItem(book, source);
  }

  /// 关联书籍（legado RelatedBooks）：按 `ruleBookInfo.relatedBooks` 声明的
  /// 模块并行探索并过滤当前书，扁平化为单列表返回（旧调用方 / 带排序的
  /// 通用列表口径）。
  ///
  /// 需要按模块分块展示时走 [_relatedGroups]（`relatedModules` 伪路由）。
  Future<List<MediaItem>> _handleRelated(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final groups = await _relatedGroups(source, bookSource, vars);
    return <MediaItem>[
      for (final group in groups) ...group.items,
    ];
  }

  Future<List<RelatedGroup>> _relatedGroups(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final id = vars['id'] ?? vars['detailUrl'] ?? '';
    if (id.isEmpty) {
      throw ArgumentError('related requires vars["id"]');
    }
    final book = _bookInfoFor(id, bookSource.bookSourceUrl) ??
        _seedForSource(id, bookSource) ??
        XiaoshuoBook(bookUrl: id, name: '');
    var modules = await RelatedBooks.load(book: book, source: bookSource);
    // 兜底（基准 BookInfoViewModel.loadAuthorOtherWorks 的「作者其它作品」）：
    // 模块结果为空时按作者再搜一次，避免「猜你喜欢」整块消失。
    //
    // 触发条件保持 NexHub 现状（模块为空即兜底），不改成基准的「relatedBooks
    // 未配置才兜底」：NexHub 的 related 路由只在源声明了 relatedBooks 时注册
    //（见 ShuyuanAdapter），按基准收窄会让这条兜底永远不可达。触发条件的取舍
    // 待产品确认，本批只对齐结果过滤。
    if (modules.isEmpty) {
      // 归一化作者（去「作者：」前缀 / 「著」后缀，基准 normalizeAuthorName）。
      final author = StringUtils.formatBookAuthor(book.author).trim();
      final canSearch = (bookSource.searchUrl ?? '').trim().isNotEmpty;
      if (author.isNotEmpty &&
          canSearch &&
          GeneralSettingsStore.instance.settings.relatedBooksAuthorFallback) {
        try {
          final currentName = book.name.trim();
          // 按归一化作者精确过滤（搜索页常混入同名不同作者，或作者串带前缀）。
          final found = await _webBook.searchBook(
            source: bookSource,
            key: author,
            filter: (name, itemAuthor, kind) =>
                StringUtils.formatBookAuthor(itemAuthor).trim() == author,
          );
          final books = <XiaoshuoBook>[];
          final seen = <String>{};
          for (final sb in found) {
            if (sb.bookUrl.isEmpty || sb.bookUrl == book.bookUrl) continue;
            // 同名（多半是当前这本的另一个来源）也排除。
            if (sb.name.trim() == currentName) continue;
            final key = sb.bookUrl.isNotEmpty
                ? sb.bookUrl
                : '${sb.name}-${sb.author}-${sb.origin ?? ''}';
            if (!seen.add(key)) continue;
            books.add(sb.toBook());
          }
          if (books.isNotEmpty) {
            modules = <RelatedBookModule>[
              RelatedBookModule(
                key: 'authorOtherWorks',
                title: author,
                url: '',
                resolvedUrl: '',
                books: books,
              ),
            ];
          }
        } on Object catch (e) {
          // 兜底失败不影响主流程（详情页只是少一块推荐）。
          AppLog.instance.d('[书源推荐] 作者兜底搜索失败：$e');
        }
      }
    }
    return <RelatedGroup>[
      for (final module in modules)
        RelatedGroup(
          // 模块标题为空时退回 key（源只声明 key 也还能区分板块）。
          title: module.title.trim().isNotEmpty
              ? module.title.trim()
              : module.key.trim(),
          key: module.key,
          items: _mapAndSeedBooks(module.books, source),
        ),
    ];
  }

  // ── 章节列表 ──
  Future<List<Episode>> _handleChapterList(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars, {
    void Function(List<dynamic>)? onProgress,
    void Function(bool truncated)? onTruncated,
  }) async {
    final id = vars['id'] ?? vars['detailUrl'] ?? '';
    if (id.isEmpty) {
      throw ArgumentError('chapters requires vars["id"]');
    }
    AppLog.instance.i('[书源目录] _handleChapterList 开始 id=$id');
    // getChapterList 依赖 XiaoshuoBook.tocUrl 定位目录（legado 书对象在详情/
    // 加入书架时即已持有）。详情阶段缓存命中则直接用；未命中且源声明了
    // ruleBookInfo.tocUrl（目录是独立接口，如宜搜/百度）时先解析一次详情，
    // 否则目录请求会落到详情页 URL，章节恒为空。tocUrl 为空/详情失败时退回
    // 仅 bookUrl（getChapterList 内部按 bookUrl 解析目录，历史行为）。
    var book = _bookInfoFor(id, bookSource.bookSourceUrl);
    // 对照 legado WebBook.getChapterListAwait：legado 的书对象在详情/加入
    // 书架时已持有解析好的 tocUrl，目录阶段直接用。这里若缓存命中但 tocUrl
    // 仍为空（详情阶段 init 占位符失败、变量随书传递但地址未解析），需要先
    // 补抓一次详情把 tocUrl 解析出来——否则会走 getChapterList 内部的
    // 「把详情页当目录请求」兜底，浪费一轮网络且必然 0 章节。
    final bookTocUrl = book?.tocUrl ?? '';
    final needsTocUrlRefetch = book == null || bookTocUrl.isEmpty;
    if (needsTocUrlRefetch &&
        (bookSource.ruleBookInfo?.tocUrl ?? '').trim().isNotEmpty) {
      try {
        final refetched = await _fetchBookInfoSingleFlight(
          source.id,
          bookSource,
          id,
          // 用已缓存的 book 作 seed，保留详情阶段 @put 的变量。
          seedBook: book ?? _seedForSource(id, bookSource),
        );
        book = refetched;
        AppLog.instance.i('[书源目录] 补抓详情解析 tocUrl 完成：'
            '${refetched.tocUrl ?? '（空）'}');
      } on Object catch (e) {
        // 补抓失败保留已缓存的 book（详情期字段/变量不能因网络失败丢失，
        // 审计 §177 R59-04）；只有原本为 null 时才由下一行回退 seed。
        AppLog.instance.w('[书源目录] 补抓详情解析 tocUrl 失败，保留已有书对象/回退 seed：$e');
      }
    }
    book ??=
        _seedForSource(id, bookSource) ?? XiaoshuoBook(bookUrl: id, name: '');
    final chapters = await _webBook.getChapterList(
      source: bookSource,
      book: book,
      // 协作取消键：详情页退出时 cancel 同一个键，分页立刻停。
      cancelKey: ShuyuanLoadCancel.keyFor(source.id, id),
      // 目录入口等价 legado TocViewModel/ReadBookLoadDelegate：更新目录前
      // 执行一次 preUpdateJs。
      runPerJs: true,
      // 渐进批次：逐页把章节转为 Episode 后回传上层（首屏快显 + 后台续抓）。
      // 卷条目（isVolume）没有可读 URL（仅占位符），列表层无卷分隔形态，
      // 作为 Episode 会变成点不开的「章节」并挤占首章，故整体跳过。
      onBatch: (batch) {
        final playable = batch.where((c) => !c.isVolume);
        onProgress?.call(episodesFromChapters(
          playable.toList(),
          isComic: source.type == SourceType.mangaSource,
        ));
      },
    );
    // 正文阶段按章节 URL 复用目录对象（index / variableMap 跨阶段贯通）。
    _rememberChapters(id, chapters, bookSource.bookSourceUrl);
    AppLog.instance.i('[书源目录] _handleChapterList 完成 章节数=${chapters.length}');
    if (_webBook.lastTocTruncated) {
      // 截断不是「读完了」：既留日志，也通知上层出提示条，避免用户以为
      // 后面本来就没有章节。
      AppLog.instance.w('[书源目录] 结果被安全上限截断（部分目录）：${source.name} / $id');
    }
    onTruncated?.call(_webBook.lastTocTruncated);
    return episodesFromChapters(
      chapters.where((c) => !c.isVolume).toList(),
      isComic: source.type == SourceType.mangaSource,
    );
  }

  /// 章节 → Episode 映射。漫画模块：阅读器以 chapterId=Episode.id 回传
  /// fetchImages，id 须存章节 URL（小说模块 id 为序号、URL 走 url 字段）。
  @visibleForTesting
  static List<Episode> episodesFromChapters(
    List<XiaoshuoBookChapter> chapters, {
    required bool isComic,
  }) {
    return [
      for (final c in chapters)
        Episode(
          id: isComic ? c.url : '${c.index}',
          // 展示形态：标题里的换行不带进目录/阅读器（模型保留原始 title）。
          title: c.getDisplayTitle(),
          url: c.url,
          isVip: c.isVip,
          isPay: c.isPay,
        ),
    ];
  }

  /// 漫画 'images' 适配：复用小说正文管线（img 内容 → 插图块），收集
  /// 图片 URL；纯 URL 文本行兜底（URL 列表形态的漫画源）。
  Future<List<String>> _handleComicImages(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final chapterUrl = vars['chapterId'] ??
        vars['url'] ??
        vars['chapter'] ??
        vars['cid'] ??
        '';
    if (chapterUrl.isEmpty) return <String>[];
    final bookId = vars['id'] ?? '';
    final cachedChapter =
        _chapterFor(bookId, chapterUrl, bookSource.bookSourceUrl);
    final nextChapterUrl = _resolveNextChapterUrl(
      vars['nextChapterUrl'] ?? '',
      bookId,
      cachedChapter,
      bookSource.bookSourceUrl,
    );
    final host = Uri.tryParse(chapterUrl)?.host ?? '';
    final watch = Stopwatch()..start();
    AppLog.instance.i('[漫画取图] 开始 源=${bookSource.bookSourceName} '
        '主机=$host');
    try {
      final comicBook = bookId.isEmpty
          ? null
          : (_bookInfoFor(bookId, bookSource.bookSourceUrl) ??
              _seedFor(bookId, bookSource.bookSourceUrl));
      // 图片解码脚本的 `book` 绑定取「该源最近一次解析的书」：漫画取图入口
      // 也要登记，否则展示期 `imageDecode` 读到的是上一次读小说的书
      //（审计 F29-04）。书未命中时传 null 清空——宁可没有身份，也不能让
      // 上一本书的身份继续生效（审计 §178 R60-04）。
      ShuyuanImageDecoder.rememberActiveBook(source.id, comicBook,
          chapterUrl: chapterUrl);
      final result = await _webBook.getContent(
        source: bookSource,
        chapterUrl: chapterUrl,
        originalBook: comicBook,
        bookChapter: cachedChapter,
        nextChapterUrl: nextChapterUrl.isEmpty ? null : nextChapterUrl,
        chapterIndex: int.tryParse(vars['durChapterIndex'] ?? ''),
      );
      final urls = imageUrlsFromBlocks(result.blocks, baseUrl: chapterUrl);
      AppLog.instance.i('[漫画取图] 完成 源=${bookSource.bookSourceName} '
          '块=${result.blocks.length} 图=${urls.length} '
          '耗时=${watch.elapsedMilliseconds}ms');
      return urls;
    } on Object catch (e) {
      AppLog.instance.w('[漫画取图] 失败 源=${bookSource.bookSourceName} '
          '耗时=${watch.elapsedMilliseconds}ms: $e');
      rethrow;
    }
  }

  /// 从图文块收集图片 URL：按块顺序扫描插图块与文本块里的 `<img>`，
  /// 保留重复页（审计 PE107：去重会让漫画的重复 URL 页消失）；没有任何
  /// 插图时兜底解析纯 URL 文本行（URL 列表形态的漫画源）。
  @visibleForTesting
  static List<String> imageUrlsFromBlocks(
    List<NovelBlock> blocks, {
    String? baseUrl,
  }) {
    final urls = <String>[];
    void add(String url) {
      final trimmed = url.trim();
      if (trimmed.isNotEmpty) urls.add(trimmed);
    }

    final hasBase = baseUrl != null && baseUrl.trim().isNotEmpty;
    // legado BookHelp.flowImages：全文每次 `<img>` 都产出一页，顺序与重复
    // 均不改写。文本块里的行内图片（替换后残留、段评图标等）同样要收集。
    final imgTagPattern = RegExp(
      r'''<img[^>]*\s(?:data-src|src)\s*=\s*["']([^"']+)["']''',
      caseSensitive: false,
    );
    for (final b in blocks) {
      if (b is NovelImageBlock) {
        add(b.url);
        continue;
      }
      if (b is! NovelTextBlock) continue;
      for (final m in imgTagPattern.allMatches(b.text)) {
        var raw = AnalyzeRule.unescapeHtml(m.group(1) ?? '').trim();
        if (raw.isEmpty) continue;
        // `<img src="url,{...}">`：选项串是元数据，不是地址的一部分。
        final optIdx = raw.indexOf(',{');
        if (optIdx > 0) raw = raw.substring(0, optIdx);
        if (raw.startsWith('data:image')) {
          add(raw);
        } else if (raw.startsWith('http://') || raw.startsWith('https://')) {
          add(raw);
        } else if (hasBase &&
            !raw.startsWith('javascript:') &&
            !raw.startsWith('about:')) {
          add(AnalyzeRule.absoluteUrl(baseUrl, raw));
        }
      }
    }
    if (urls.isNotEmpty) return urls;

    final dataUriPattern =
        RegExp(r'data:image/[a-zA-Z0-9.+_-]+(?:;[a-zA-Z0-9=+_-]+)*,'
            r'[A-Za-z0-9+/=%]+');
    final relativeImagePattern = RegExp(
      r'\.(?:jpe?g|png|webp|gif|bmp|avif|svg)(?:[?#].*)?$',
      caseSensitive: false,
    );

    for (final b in blocks) {
      if (b is! NovelTextBlock) continue;
      var text = AnalyzeRule.unescapeHtml(b.text);
      // data:image 的 payload 可能含逗号/分号，先抽出占位，防被分隔符切碎。
      final dataUris = <String>[];
      text = text.replaceAllMapped(dataUriPattern, (m) {
        dataUris.add(m.group(0)!);
        return '__DATA_URI_${dataUris.length - 1}__';
      });
      text = text.replaceAll('&&', '\n');
      for (final rawToken in text.split(
        RegExp('[\\s,;，；"\'\u201c\u201d\\[\\](){}<>]+'),
      )) {
        var token = rawToken.trim();
        if (token.isEmpty) continue;
        final dataRef = RegExp(r'^__DATA_URI_(\d+)__$').firstMatch(token);
        if (dataRef != null) {
          add(dataUris[int.parse(dataRef.group(1)!)]);
          continue;
        }
        if (token.startsWith('data:image')) {
          add(token);
        } else if (token.startsWith('http://') ||
            token.startsWith('https://')) {
          add(token);
        } else if (token.startsWith('//') ||
            token.startsWith('/') ||
            relativeImagePattern.hasMatch(token)) {
          if (!hasBase) continue;
          if (token.startsWith('javascript:') || token.startsWith('about:')) {
            continue;
          }
          add(AnalyzeRule.absoluteUrl(baseUrl, token));
        }
      }
    }
    return urls;
  }

  // ── 正文 ──
  Future<NovelContentResult> _handleContent(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final chapterUrl = vars['url'] ?? vars['chapter'] ?? '';
    if (chapterUrl.isEmpty) {
      throw ArgumentError('content requires vars["url"]');
    }
    // 目录章节名：标题规则的图片尾巴剥离为空时回落到它（legado 用书对象里
    // 的 BookChapter.title，NexHub 由调用方经 vars 传入）。
    final chapterTitle = vars['chapterTitle'] ?? '';
    // legado 的 Book/BookChapter 实体跨阶段存在：正文规则里的 book.* 与
    // chapter.index/variableMap 应延续目录/详情阶段的值。这里按 id 取回
    // 缓存的书籍与章节对象；未命中（如进程重启后的本地目录）退回裸壳。
    final bookId = vars['id'] ?? '';
    final cachedBook = bookId.isEmpty
        ? null
        : (_bookInfoFor(bookId, bookSource.bookSourceUrl) ??
            _seedFor(bookId, bookSource.bookSourceUrl));
    final cachedChapter =
        _chapterFor(bookId, chapterUrl, bookSource.bookSourceUrl);
    // 记下本章书目与章节：展示期图片解码（ruleContent.imageDecode）的
    // `book` 绑定取这份快照，图片缓存键也按它隔离（审计 F29-04）。没有书目
    // 时传 null 清空身份，避免上一本书继续生效。
    ShuyuanImageDecoder.rememberActiveBook(source.id, cachedBook,
        chapterUrl: chapterUrl);
    final nextChapterUrl = _resolveNextChapterUrl(
      vars['nextChapterUrl'] ?? '',
      bookId,
      cachedChapter,
      bookSource.bookSourceUrl,
    );
    final result = await _webBook.getContent(
      source: bookSource,
      chapterUrl: chapterUrl,
      originalBook: cachedBook,
      bookChapter: cachedChapter,
      nextChapterUrl: nextChapterUrl.isEmpty ? null : nextChapterUrl,
      chapterTitle: chapterTitle.isEmpty ? null : chapterTitle,
      // 目录对象缺失时的兜底身份：阅读进度位即当前章序号（legado 的
      // BookChapter.index），让正文规则的 `chapter.index` 有稳定取值。
      chapterIndex: int.tryParse(vars['durChapterIndex'] ?? ''),
    );
    if (result.error != null && result.blocks.isEmpty) {
      throw SourceResolveException(
        sourceId: source.id,
        apiName: 'content',
        message: result.error ?? 'resolve error',
      );
    }
    // 音频/视频源（legado bookSourceType=1/4）：正文规则提取的媒体直链
    // 包装为媒体块（阅读器渲染播放卡片拉起播放器）；legado 对音/视频
    // 不做 htmlFormat，直链即正文。
    final srcTypeRaw = (source.selectors?['xiaoshuo']
        as Map<String, dynamic>?)?['bookSourceType'];
    final srcType =
        srcTypeRaw is int ? srcTypeRaw : int.tryParse('$srcTypeRaw') ?? 0;
    if (srcType == 1 || srcType == 4) {
      final kind = srcType == 1 ? 'audio' : 'video';
      final mediaUrl = _normalizeMediaUrl(
        _firstMediaLine(result.content.trim()) ??
            _extractMediaUrl(result.blocks),
        chapterUrl,
      );
      return NovelContentResult(
        <NovelBlock>[NovelMediaBlock(mediaUrl ?? '', kind: kind)],
        title: result.title,
      );
    }
    // 图文块列表（文本段 + 插图），保留解析层给出的原始顺序，
    // 供阅读器图文混排显示。
    return NovelContentResult(result.blocks, title: result.title);
  }

  // ── 通用脚本动作 ──

  /// 执行源内嵌脚本（正文里 `<img src="url,{click:...}">` 的点击动作）。
  ///
  /// vars：`script`（JS 源码）、`result`（绑定给脚本的图片地址）。
  /// 脚本里的宿主动作（`java.showBrowser` / `startBrowser` / `open`）由
  /// [settleShuyuanInteractive] 落地——与发现页/登录脚本同一条通道。
  Future<bool> _handleScriptAction(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final script = (vars['script'] ?? '').trim();
    if (script.isEmpty) return false;
    final ctx = ShuyuanSourceContext.current;
    final engine = JsEngine.forSource(source.id);
    engine.ensureGlobals();
    // 阅读器透传的当前书/章（缺省时按「最近解析/阅读态」回退）。
    final bookUrlHint = vars['bookUrl'] ?? vars['id'];
    final chapterUrlHint = vars['chapterUrl'] ?? vars['chapter'] ?? vars['url'];
    final chapterTitleHint = vars['chapterTitle'] ?? vars['durChapterTitle'];
    final chapterIndexHint =
        int.tryParse((vars['chapterIndex'] ?? vars['durChapterIndex']) ?? '');
    try {
      var deadline = DateTime.now().add(_replayBudget);
      if (ctx != null) ctx.phaseDeadline = deadline;
      for (var pass = 0; pass < _maxReplayPasses; pass++) {
        if (ctx != null) {
          ctx.ajaxPending.clear();
          ctx.webviewPending.clear();
          ctx.replayOrder.clear();
          ctx.clearScriptDelays();
          ctx.openRequests.clear();
          ctx.searchRequests.clear();
          ctx.deferFeedback = true;
          ctx.deferredToasts.clear();
        }
        // legado `ReadBookController` 点击内嵌图标：绑定 book/chapter/result。
        // 基准里 java.ajax 在调用点同步拿真结果；NexHub 是占位符 + 重放，
        // 所以必须「结算后重跑脚本」，只结算一次会让依赖结果的后续分支
        // 拿到占位串（审计 §178 R60-01）。
        final seeded = ctx == null
            ? (hasBook: false, chapter: null)
            : _seedBridgeBookChapter(
                ctx,
                source,
                bookSource,
                bookUrlHint: bookUrlHint,
                chapterUrlHint: chapterUrlHint,
                chapterTitleHint: chapterTitleHint,
                chapterIndexHint: chapterIndexHint,
              );
        final res = engine.evalChecked(
          script,
          bindings: <String, dynamic>{
            'result': vars['result'] ?? '',
            '__syBookPresent': seeded.hasBook,
            'chapter': seeded.chapter,
          },
        );
        if (res.error != null) {
          // 基准异常只记日志、默认动作不执行；旧实现 eval 吞错恒返回 true。
          AppLog.instance.w('[书源动作] 内嵌脚本执行失败: ${res.error}');
          return false;
        }
        if (ctx == null) return true;
        if (!_hasPendingReplay(ctx, openBrowsers: true)) {
          ctx.flushDeferredToasts();
          return true;
        }
        if (!_replayAllowed(pass, deadline)) break;
        final settled = await _settleReplay(
          ctx,
          bookSource,
          source,
          deadline: deadline,
          openBrowsers: true,
        );
        deadline = deadline.add(settled.waited);
        ctx.phaseDeadline = deadline;
        if (settled.fetched == 0) break;
      }
      // 轮次/预算耗尽仍有待办：按失败收口（结果里可能残留占位符）。
      ctx?.flushDeferredToasts();
      AppLog.instance.w('[书源动作] 脚本重放未收敛，按失败处理');
      return false;
    } catch (e) {
      AppLog.instance.w('[书源动作] 内嵌脚本执行失败: $e');
      ctx?.flushDeferredToasts();
      return false;
    }
  }

  // ── 段评 ──

  /// 段评列表（`ruleReview.reviewUrl`）。
  ///
  /// vars：`id`（书 URL）、`url`/`chapter`（章节 URL）、`chapterTitle`、
  /// `page`（段评分页，缺省 1）。书籍/章节对象沿用详情/目录阶段的缓存，
  /// 规则里的 `book.*`、`chapter.*` 与正文同一口径。
  Future<List<SourceReview>> _handleReviews(
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final chapterUrl = vars['url'] ?? vars['chapter'] ?? '';
    final bookId = vars['id'] ?? '';
    final book = (bookId.isEmpty
            ? null
            : (_bookInfoFor(bookId, bookSource.bookSourceUrl) ??
                _seedFor(bookId, bookSource.bookSourceUrl))) ??
        XiaoshuoBook(bookUrl: bookId, name: '');
    final chapter = _chapterFor(bookId, chapterUrl, bookSource.bookSourceUrl) ??
        (chapterUrl.isEmpty
            ? null
            : XiaoshuoBookChapter(
                bookUrl: book.bookUrl,
                url: chapterUrl,
                title: vars['chapterTitle'] ?? '',
              ));
    final page = int.tryParse(vars['page'] ?? '') ?? 1;
    return BookReview.fetchReviews(
      bookSource: bookSource,
      book: book,
      chapter: chapter,
      baseUrl: chapterUrl.isEmpty ? book.tocUrl ?? book.bookUrl : chapterUrl,
      page: page,
      // 段落锚点：面板从某一段打开时把段号绑给 `{{paragraph}}`。
      paragraph: int.tryParse(vars['paragraph'] ?? ''),
    );
  }

  /// 某条段评的回复列表（`ruleReview.reviewQuoteUrl`）。
  /// vars 额外携带 `review`（正文）与 `reviewContext`（条目上下文 JSON）。
  Future<List<SourceReview>> _handleReviewQuotes(
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final chapterUrl = vars['url'] ?? vars['chapter'] ?? '';
    final bookId = vars['id'] ?? '';
    final book = (bookId.isEmpty
            ? null
            : (_bookInfoFor(bookId, bookSource.bookSourceUrl) ??
                _seedFor(bookId, bookSource.bookSourceUrl))) ??
        XiaoshuoBook(bookUrl: bookId, name: '');
    return BookReview.fetchQuotes(
      bookSource: bookSource,
      target: _reviewFromVars(vars),
      book: book,
      chapter: _chapterFor(bookId, chapterUrl, bookSource.bookSourceUrl),
      baseUrl: chapterUrl.isEmpty ? book.tocUrl ?? book.bookUrl : chapterUrl,
    );
  }

  /// 段评动作：`action` ∈ post/quote/voteUp/voteDown/delete。
  /// vars：`text`（用户输入）、`review`/`reviewContext`（目标条目）。
  Future<bool> _handleReviewAction(
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final chapterUrl = vars['url'] ?? vars['chapter'] ?? '';
    final bookId = vars['id'] ?? '';
    final book = (bookId.isEmpty
            ? null
            : (_bookInfoFor(bookId, bookSource.bookSourceUrl) ??
                _seedFor(bookId, bookSource.bookSourceUrl))) ??
        XiaoshuoBook(bookUrl: bookId, name: '');
    final chapter = _chapterFor(bookId, chapterUrl, bookSource.bookSourceUrl);
    final baseUrl =
        chapterUrl.isEmpty ? book.tocUrl ?? book.bookUrl : chapterUrl;
    final text = vars['text'] ?? '';
    final paragraph = int.tryParse(vars['paragraph'] ?? '');
    switch (vars['action'] ?? '') {
      case 'post':
        return BookReview.postReview(
          bookSource: bookSource,
          text: text,
          book: book,
          chapter: chapter,
          baseUrl: baseUrl,
          paragraph: paragraph,
        );
      case 'quote':
        return BookReview.postQuote(
          bookSource: bookSource,
          target: _reviewFromVars(vars),
          text: text,
          book: book,
          chapter: chapter,
          baseUrl: baseUrl,
          paragraph: paragraph,
        );
      case 'voteUp':
        return BookReview.vote(
          bookSource: bookSource,
          target: _reviewFromVars(vars),
          up: true,
          book: book,
          chapter: chapter,
          baseUrl: baseUrl,
        );
      case 'voteDown':
        return BookReview.vote(
          bookSource: bookSource,
          target: _reviewFromVars(vars),
          up: false,
          book: book,
          chapter: chapter,
          baseUrl: baseUrl,
        );
      case 'delete':
        return BookReview.deleteReview(
          bookSource: bookSource,
          target: _reviewFromVars(vars),
          book: book,
          chapter: chapter,
          baseUrl: baseUrl,
        );
      default:
        return false;
    }
  }

  /// 从 vars 还原段评条目（跨 isolate/路由只传字符串）。
  SourceReview _reviewFromVars(Map<String, String> vars) {
    final rawContext = vars['reviewContext'] ?? '';
    Map<String, dynamic> context = <String, dynamic>{};
    if (rawContext.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawContext);
        if (decoded is Map) {
          context = <String, dynamic>{
            for (final e in decoded.entries) e.key.toString(): e.value,
          };
        }
      } catch (_) {}
    }
    return SourceReview(
      content: vars['review'] ?? context['content']?.toString() ?? '',
      avatar: context['avatar']?.toString() ?? '',
      postTime: context['postTime']?.toString() ?? '',
      context: context.isEmpty ? null : context,
    );
  }

  // ── 付费动作 ──

  /// 执行书源购买动作（legado `ruleContent.payAction`）。
  ///
  /// 对齐 md3 `ReadBookViewModel.confirmPayAction` /
  /// `MangaReaderActionRepository.payCurrentChapter`：
  /// - 以本章上下文（book/chapter/baseUrl）直接编译执行 payAction；
  /// - 返回绝对 URL → 交给 UI 打开支付页；
  /// - 返回真值 → 视为已购买，UI 清正文缓存后重载；
  /// - 其余（空/false）→ 报错。
  Future<NovelPayResult> _handlePayAction(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final payAction = (bookSource.ruleContent?.payAction ?? '').trim();
    if (payAction.isEmpty) {
      throw SourceResolveException(
        sourceId: source.id,
        apiName: 'pay',
        message: 'ruleContent.payAction 未声明',
      );
    }
    final chapterUrl = vars['url'] ?? vars['chapter'] ?? '';
    if (chapterUrl.isEmpty) {
      throw ArgumentError('pay requires vars["url"]');
    }
    final bookUrl = vars['bookUrl'] ?? vars['id'] ?? '';
    // 复用详情/搜索阶段暂存的书对象：payAction 里 `java.get`/`book.*`
    // 读到的变量与 API 型源的签名参数一致（legado 持有同一 Book 对象）。
    final book = _bookInfoFor(bookUrl, bookSource.bookSourceUrl) ??
        _seedFor(bookUrl, bookSource.bookSourceUrl) ??
        XiaoshuoBook(bookUrl: bookUrl, name: vars['bookName'] ?? '');
    // 目录阶段缓存的章节实体（带 index 与 `@put` 变量）。legado 付费路径
    // 取 `currentChapter()` 原对象，脚本里的 `chapter.index`、目录期签名
    // 变量、大变量都能读到；新建裸章会让 API 型源的支付地址算错。
    final chapter =
        _chapterFor(bookUrl, chapterUrl, bookSource.bookSourceUrl) ??
            XiaoshuoBookChapter(
              bookUrl: bookUrl,
              url: chapterUrl,
              title: vars['chapterTitle'] ?? '',
              index: int.tryParse(vars['chapterIndex'] ?? '') ?? 0,
              isVip: true,
            );
    final rule = AnalyzeRule(book: book, chapter: chapter)
      ..setBaseUrl(chapterUrl);
    final result = rule.evalJs(payAction, null).trim();
    if (result.startsWith('http://') || result.startsWith('https://')) {
      return NovelPayResult.openUrl(result);
    }
    if (_isLegadoTrue(result)) return NovelPayResult.refreshed();
    throw SourceResolveException(
      sourceId: source.id,
      apiName: 'pay',
      message: 'payAction 返回 $result',
    );
  }

  // ── 事件回调 ──

  /// 执行书源事件回调（legado `SourceCallBack`）。
  ///
  /// 对齐 md3：绑定 `event`/`result`/`book`/`chapter`，`java` 为 BaseSource
  /// （含登录/搜索/发现 UI 面）；返回假值 → 调用方执行默认动作，真值 →
  /// 保持脚本结果，异常 → 仅记录、默认动作也不执行。
  ///
  /// 脚本包在 `eval` 里执行：语法错误/运行期异常在 JS 侧捕获并回传
  /// `{e:...}`，与引擎级失败（空串）一起映射为「异常」。
  Future<SourceCallbackResult> _handleSourceCallback(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    if (!bookSource.eventListener) {
      // legado SourceCallBack.callBackBtn/callBackBook：未开启事件监听时
      // 不执行 callBackJs，直接走默认动作。
      return const SourceCallbackResult(runDefault: true);
    }
    final jsStr = (bookSource.ruleContent?.callBackJs ?? '').trim();
    if (jsStr.isEmpty) {
      // 无回调脚本：等同未开启事件监听，默认动作照常执行。
      return const SourceCallbackResult(runDefault: true);
    }
    final ctx = ShuyuanSourceContext.current;
    ctx?.openRequests.clear();
    ctx?.searchRequests.clear();
    ctx?.copiedTexts.clear();

    // 书身份（审计 X18/X20）：**bookUrl 才是身份键**（源身份由当前 source
    // 提供）。带 bookUrl 的事件按缓存/seed 还原书对象（缺失则造最小壳，
    // 与旧行为一致）；没有 bookUrl 的源级回调绑定 null——legado `callBackSource`
    // 同样拿不到书，发一个 name 为空的「恒真 book」会让脚本的 `if (book)`
    // 分支走错。当前入口都带 bookUrl，因此对现有源零影响。
    final bookUrl = vars['bookUrl'] ?? vars['id'] ?? '';
    final XiaoshuoBook? book = bookUrl.isEmpty
        ? null
        : (_bookInfoFor(bookUrl, bookSource.bookSourceUrl) ??
            _seedFor(bookUrl, bookSource.bookSourceUrl) ??
            XiaoshuoBook(bookUrl: bookUrl, name: ''));
    if (book != null) {
      if (book.name.isEmpty) book.name = vars['bookName'] ?? '';
      if (book.author.isEmpty) book.author = vars['author'] ?? '';
    }
    final chapterUrl = vars['chapterUrl'] ?? '';
    XiaoshuoBookChapter? chapter;
    if (book != null && chapterUrl.isNotEmpty) {
      // 与付费同口径：优先复用目录期章节实体（index/变量/大变量齐全），
      // 只有未命中缓存时才按调用方参数造一个（legado SourceCallBack 把
      // 调用方传入的 chapter 原样绑定）。
      chapter = _chapterFor(bookUrl, chapterUrl, bookSource.bookSourceUrl) ??
          XiaoshuoBookChapter(
            bookUrl: bookUrl,
            url: chapterUrl,
            title: vars['chapterTitle'] ?? '',
            index: int.tryParse(vars['chapterIndex'] ?? '') ?? 0,
            isVip: vars['chapterVip'] == '1',
            isPay: vars['chapterPay'] == '1',
          );
    }
    final rule = AnalyzeRule(book: book, chapter: chapter)
      ..setBaseUrl(bookSource.bookSourceUrl);
    const wrapper = '(function () {\n'
        '  try {\n'
        '    var __v = eval(__src);\n'
        "    var __t = __v === undefined || __v === null ? '' : String(__v);\n"
        '    return JSON.stringify({v: __t});\n'
        '  } catch (__e) {\n'
        "    return JSON.stringify({e: String(__e && __e.message ? __e.message : __e)});\n"
        '  }\n'
        '})()';
    // md3 CopyTocUrl 的 result 变量就是 book.tocUrl（详情阶段解析并回填）；
    // 界面调用方拿不到书对象，这里按事件补齐。
    final String event = vars['event'] ?? '';
    final String? resultText =
        vars['result'] ?? (event == 'clickCopyTocUrl' ? book?.tocUrl : null);
    // 事件时限分档（基准 SourceCallBack 的三个入口各有时限）：书籍/进度
    // 事件整次回调 60 秒、源级事件 30 秒，按钮事件沿用引擎按次预算。
    // 求值同步执行，设置与恢复之间不会有别的求值插入。
    final DateTime? prevDeadline = JsEngine.deadlineOverride;
    JsEngine.deadlineOverride = shuyuanCallbackDeadline(event);
    String raw;
    try {
      raw = rule.evalJs(
        wrapper,
        resultText,
        extraBindings: <String, dynamic>{
          'event': event,
          '__src': jsStr,
        },
      );
    } finally {
      JsEngine.deadlineOverride = prevDeadline;
    }
    String value = '';
    String? error;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final e = decoded['e'];
        if (e != null) error = e.toString();
        value = decoded['v']?.toString() ?? '';
      } else {
        value = raw;
      }
    } catch (_) {
      // 引擎级失败（AnalyzeRule 吞异常返回空串）：按异常处理——md3 异常
      // 只记日志，默认动作不执行。
      error = raw.trim().isEmpty ? 'callback eval failed' : null;
      if (error == null) value = raw;
    }
    final openRequests = ctx == null
        ? const <Map<String, String>>[]
        : takeSourceOpenRequests(ctx);
    final copiedTexts =
        ctx == null ? const <String>[] : List.of(ctx.copiedTexts);
    ctx?.copiedTexts.clear();
    return SourceCallbackResult(
      runDefault: error == null && !_isLegadoTrue(value),
      value: value,
      error: error,
      openRequests: openRequests,
      copiedTexts: copiedTexts,
      tocUrl: book?.tocUrl ?? '',
    );
  }

  /// legado `String?.isTrue`：空 / "null" 为假；忽略大小写的
  /// `false|no|not|0|0.0` 为假；其余非空值为真。
  /// payAction 与 callBackJs 共用同一口径（md3 两处都调 `isTrue`）。
  static bool _isLegadoTrue(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty || text == 'null') return false;
    return !RegExp(r'^(?:false|no|not|0|0\.0)$', caseSensitive: false)
        .hasMatch(text);
  }

  /// 从正文块（音/视频源的正文规则输出）提取媒体直链。
  ///
  /// legado 对 bookSourceType=1/4 不做 htmlFormat，正文即直链（可能多行），
  /// 这里取第一条 http(s) 行。
  String? _extractMediaUrl(List<NovelBlock> blocks) {
    const nl = '\n';
    for (final b in blocks) {
      if (b is! NovelTextBlock) continue;
      for (final line in b.text.split(nl)) {
        final t = line.trim();
        if (t.startsWith('http://') || t.startsWith('https://')) {
          return t;
        }
      }
    }
    return null;
  }

  /// 正文中的第一条非空行（legado 视频链路把整段正文 trim 后当媒体地址）。
  static String? _firstMediaLine(String text) {
    for (final line in text.split('\n')) {
      final t = line.trim();
      if (t.isNotEmpty) return t;
    }
    return null;
  }

  /// 媒体地址归一：`//host/path` 补章节页协议；相对路径按章节页绝对化
  /// （对齐 legado VideoContentRepository → AnalyzeUrl 之前的处理）。
  static String? _normalizeMediaUrl(String? raw, String chapterUrl) {
    final t = raw?.trim() ?? '';
    if (t.isEmpty) return null;
    if (t.startsWith('http://') || t.startsWith('https://')) return t;
    if (t.startsWith('//')) {
      final scheme = Uri.tryParse(chapterUrl)?.scheme ?? 'https';
      return '$scheme:$t';
    }
    final abs = AnalyzeRule.absoluteUrl(chapterUrl, t);
    return abs.isEmpty ? null : abs;
  }

  /// 视频/音频源（legado bookSourceType=1/4）的播放直链解析。
  ///
  /// 媒体管线（VideoPlayerScreen → MediaApiService.fetchVideoUrl）按 `video`
  /// 路由调用：抓章节页 → 正文规则 → 直链（[VideoResult]）。书源播放页常挂
  /// Cloudflare，验证拦截由上层 verificationHandler 走 WebView 后回灌渲染
  /// HTML（见 [resolveRenderedHtml] 的同名分支）。
  ///
  /// 对照 legado VideoContentRepository.loadMedia：正文 trim 后整段即媒体
  /// 地址（不做 HTML 格式化），再经 AnalyzeUrl 解析 URL 选项（headers/
  /// method 等），把声明型请求头一并带回播放器——拉 m3u8/分片必须带同一
  /// 套 Referer/UA/Cookie，否则 CDN 403 全程黑屏。
  Future<VideoResult> _handleVideo(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final chapterUrl = vars['url'] ?? vars['chapter'] ?? '';
    if (chapterUrl.isEmpty) {
      throw ArgumentError('video requires vars["url"]');
    }
    final bookId = vars['id'] ?? '';
    // 实体跨阶段：正文规则里的 `book.*` / `chapter.index|variableMap` 要沿用
    // 详情/目录阶段的值（直连正文与渲染回灌同口径）。
    final cachedBook = bookId.isEmpty
        ? null
        : (_bookInfoFor(bookId, bookSource.bookSourceUrl) ??
            _seedFor(bookId, bookSource.bookSourceUrl));
    final cachedChapter =
        _chapterFor(bookId, chapterUrl, bookSource.bookSourceUrl);
    final chapterTitle = vars['chapterTitle'] ?? '';
    // 正文分页停止保护对所有内容类型一致：调用方未传时按缓存目录取下一章。
    final nextChapterUrl = _resolveNextChapterUrl(
      vars['nextChapterUrl'] ?? '',
      bookId,
      cachedChapter,
      bookSource.bookSourceUrl,
    );
    final result = await _webBook.getContent(
      source: bookSource,
      chapterUrl: chapterUrl,
      originalBook: cachedBook,
      bookChapter: cachedChapter,
      nextChapterUrl: nextChapterUrl.isEmpty ? null : nextChapterUrl,
      chapterTitle: chapterTitle.isEmpty ? null : chapterTitle,
      chapterIndex: int.tryParse(vars['durChapterIndex'] ?? ''),
    );
    final rawText = result.content.trim();
    if (rawText.startsWith('<')) {
      throw SourceResolveException(
        sourceId: source.id,
        apiName: 'video',
        message: '正文为 DASH/MPD 清单文本，当前播放器不支持该形态',
      );
    }
    final mediaUrl = _normalizeMediaUrl(
      _firstMediaLine(rawText) ?? _extractMediaUrl(result.blocks),
      chapterUrl,
    );
    if (mediaUrl == null || mediaUrl.isEmpty) {
      throw SourceResolveException(
        sourceId: source.id,
        apiName: 'video',
        message: result.error ?? '正文未解析到媒体直链',
      );
    }
    final analyzeUrl = AnalyzeUrl(
      url: mediaUrl,
      baseUrl: bookSource.bookSourceUrl,
      source: bookSource,
    );
    return VideoResult(
      url: analyzeUrl.url,
      headers: analyzeUrl.resolveRequestHeaders(),
      // 歌词只属于音频源（bookSourceType=1）：视频源结果保持原样。
      lyric: bookSource.bookSourceType == 1 ? result.lyric : null,
    );
  }

  // ── 文件类书源（legado bookSourceType=3）──

  /// 下载地址列表（legado BookInfoViewModel.loadWebFile）。
  ///
  /// 详情阶段已把 `ruleBookInfo.downloadUrls` 解析进书对象；缓存未命中时
  /// 拉一次详情页。名字从 URL 路径或 HEAD 响应头解析，失败按
  /// 「书名 作者：作者.后缀」兜底。
  Future<List<WebFileItem>> _handleWebFiles(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final id = vars['id'] ?? vars['detailUrl'] ?? '';
    if (id.isEmpty) {
      throw ArgumentError('webFiles requires vars["id"]');
    }
    XiaoshuoBook? book = _bookInfoFor(id, bookSource.bookSourceUrl);
    if (book == null || (book.downloadUrls?.isEmpty ?? true)) {
      book = await _webBook.getBookInfo(
        source: bookSource,
        bookUrl: id,
        seedBook: _seedFor(id, bookSource.bookSourceUrl),
      );
      _rememberBookInfo(book, bookSource.bookSourceUrl);
    }
    return _webFilesFromBook(source, bookSource, book);
  }

  Future<List<WebFileItem>> _webFilesFromBook(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    XiaoshuoBook book,
  ) async {
    final urls = book.downloadUrls ?? const <String>[];
    if (urls.isEmpty) {
      throw SourceResolveException(
        sourceId: source.id,
        apiName: 'webFiles',
        message: '下载链接为空',
      );
    }
    final String fallbackBase = book.author.trim().isEmpty
        ? book.name
        : '${book.name} 作者：${book.author}';
    final out = <WebFileItem>[];
    for (final String raw in urls) {
      final AnalyzeUrl analyzeUrl = AnalyzeUrl(
        url: raw,
        baseUrl: book.bookUrl,
        source: bookSource,
      );
      final String? resolvedName = await resolveWebFileName(analyzeUrl);
      final String requestType = (analyzeUrl.requestType ?? '').trim();
      final String suffix = requestType.isNotEmpty ? requestType : 'txt';
      out.add(WebFileItem(
        url: raw,
        name: resolvedName ?? '$fallbackBase.$suffix',
      ));
    }
    return out;
  }

  /// 下载选中的文件（字节返回给宿主落盘导入）。
  ///
  /// 原始 URL 在下载时重新求值（legado 对 BookInfoWebFile.url 的处理），
  /// 一次性签名/时间戳参数不会失效；[AnalyzeUrl] 负责源 header、UA、
  /// Cookie 覆盖层与 data: URL。
  Future<dynamic> _handleWebFileDownload(
    PluginConfig source,
    XiaoshuoBookSource bookSource,
    Map<String, String> vars,
  ) async {
    final rawUrl = vars['url'] ?? '';
    if (rawUrl.isEmpty) {
      throw ArgumentError('webFileDownload requires vars["url"]');
    }
    final String savePath = (vars['savePath'] ?? '').trim();
    final AnalyzeUrl analyzeUrl = AnalyzeUrl(
      url: rawUrl,
      baseUrl: bookSource.bookSourceUrl,
      source: bookSource,
    );
    // 流式落盘（PE202）：响应体由 Dio 直接写文件，大文件不再整块驻留内存。
    // 与取字节路径共用请求头构造与网络档案（源 header / 登录头 / Cookie /
    // proxy / dnsIp / 同 host 节流）。
    if (savePath.isNotEmpty) {
      try {
        await analyzeUrl.downloadToFile(savePath);
      } on SourceResolveException {
        rethrow;
      } catch (e) {
        throw SourceResolveException(
          sourceId: source.id,
          apiName: 'webFileDownload',
          message: '文件下载失败：$e',
        );
      }
      return true;
    }
    try {
      await analyzeUrl.getStrResponse();
    } on SourceResolveException {
      rethrow;
    } catch (e) {
      throw SourceResolveException(
        sourceId: source.id,
        apiName: 'webFileDownload',
        message: '文件下载失败：$e',
      );
    }
    final Uint8List? bytes = analyzeUrl.lastResponseBytes;
    if (bytes == null || bytes.isEmpty) {
      throw SourceResolveException(
        sourceId: source.id,
        apiName: 'webFileDownload',
        message: '文件下载内容为空',
      );
    }
    return bytes;
  }

  // ── 模型转换 ──

  /// 目录地址随条目透传（`extra.tocUrl`）：CopyTocUrl 的默认动作在源未
  /// 开启事件回调时仍要复制书对象的 tocUrl（md3 `book.tocUrl`）。
  Map<String, dynamic>? _tocExtra(String? tocUrl) =>
      (tocUrl == null || tocUrl.isEmpty)
          ? null
          : <String, dynamic>{'tocUrl': tocUrl};

  MediaItem _searchBookToMediaItem(SearchBook sb, PluginConfig source) {
    return MediaItem(
      id: sb.bookUrl,
      title: sb.name,
      coverUrl: sb.coverUrl,
      detailUrl: sb.bookUrl,
      sourceId: source.id,
      sourceType: source.type,
      author: sb.author.isNotEmpty ? sb.author : null,
      description: sb.intro,
      tags: sb.kind
          ?.split(RegExp(r'[,\s]+'))
          .where((s) => s.trim().isNotEmpty)
          .map((s) => s.trim())
          .toList(),
      wordCount: sb.wordCount,
      extra: _tocExtra(sb.tocUrl),
    );
  }

  MediaItem _xiaoshuoBookToMediaItem(XiaoshuoBook book, PluginConfig source) {
    // 将引擎解析的 updateTime 字符串转为 DateTime。
    DateTime? parsedUpdatedAt;
    if (book.updateTime != null && book.updateTime!.isNotEmpty) {
      parsedUpdatedAt = _parseDateTime(book.updateTime!);
    }

    return MediaItem(
      id: book.bookUrl,
      title: book.name,
      coverUrl: book.coverUrl,
      detailUrl: book.bookUrl,
      sourceId: source.id,
      sourceType: source.type,
      author: book.author.isNotEmpty ? book.author : null,
      description: book.intro,
      status: book.bookStatus,
      tags: book.kind
          ?.split(RegExp(r'[,\s]+'))
          .where((s) => s.trim().isNotEmpty)
          .map((s) => s.trim())
          .toList(),
      updatedAt: parsedUpdatedAt,
      wordCount: book.wordCount,
      extra: _tocExtra(book.tocUrl),
    );
  }

  /// 尝试将日期时间字符串解析为 [DateTime]。
  ///
  /// 支持常见中文小说站格式：
  /// - `2022-11-25 16:27:00`
  /// - `2022-11-25 16:27`
  /// - `2022-11-25`
  /// - `2022/11/25 16:27:00`
  static DateTime? _parseDateTime(String value) {
    final trimmed = value.trim();
    // 尝试标准 ISO 格式
    try {
      return DateTime.parse(trimmed);
    } catch (_) {}

    // 尝试常见中文格式：YYYY-MM-DD HH:mm:ss / YYYY/MM/DD HH:mm:ss
    // 注意：不锚定开头/结尾，以容忍 "时间：2026-05-05 16:22" 这类带前缀的文本。
    final isoLike = RegExp(
        r'(\d{4})[-/](\d{1,2})[-/](\d{1,2})(?:\s+(\d{1,2}):(\d{2})(?::(\d{2}))?)?');
    final m = isoLike.firstMatch(trimmed);
    if (m != null) {
      try {
        return DateTime(
          int.parse(m.group(1)!),
          int.parse(m.group(2)!),
          int.parse(m.group(3)!),
          m.group(4) != null ? int.parse(m.group(4)!) : 0,
          m.group(5) != null ? int.parse(m.group(5)!) : 0,
          m.group(6) != null ? int.parse(m.group(6)!) : 0,
        );
      } catch (_) {}
    }
    return null;
  }
}
