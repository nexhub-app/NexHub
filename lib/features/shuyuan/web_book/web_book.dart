/// WebBook 门面：对外暴露搜索/发现/详情/目录/正文五类 API，
/// 内部组合 [AnalyzeUrl]（URL 模板与抓取）+ 静态分析器（BookList/BookInfo/
/// BookChapterList/BookContent）执行规则解析。
///
/// 与旧版相比，移除了 NovelResolverRegistry/BuiltinNovelResolver 间接层，
/// 直接基于 XiaoshuoHttp/AnalyzeUrl + 静态分析方法实现，便于在新项目架构下复用。
library;

import 'package:meta/meta.dart';

import '../../../core/download/download_settings.dart';
import '../../../core/models/explore_kind.dart';
import '../../../core/models/novel_block.dart';
import '../../../core/novel/novel_chinese_converter.dart';
import '../../../core/scraper/verification_detector.dart';
import '../../../core/utils/app_log.dart';
import '../analyze/analyze_rule.dart';
import '../analyze/load_cancel.dart';
import '../analyze/analyze_url.dart';
import '../model/book_source.dart';
import '../model/search_book.dart';
import '../model/xiaoshuo_book.dart';
import '../model/xiaoshuo_book_chapter.dart';
import 'book_chapter_list.dart';
import 'book_content.dart';
import 'book_info.dart';
import 'book_list.dart';
import '../analyze/source_context.dart';
import 'web_book_types.dart';

export 'web_book_types.dart';

class WebBook {
  /// 搜索书籍：按 `source.searchUrl` 模板抓取并通过 `ruleSearch` 解析。
  ///
  /// 简繁转换：用户输入简体却搜繁体源（或反之）时，自动以另一字形补搜一次并
  /// 合并去重，避免「同书异形」漏检。原文与转换结果相同（纯 ASCII / 已统一）
  /// 时只搜一次，不额外加压。
  Future<List<SearchBook>> searchBook({
    required XiaoshuoBookSource source,
    required String key,
    int page = 1,
    BookListFilter? filter,
    bool Function(int size)? shouldBreak,
  }) async {
    final searchUrl = source.searchUrl;
    if (searchUrl == null || searchUrl.isEmpty) {
      throw Exception('书源未配置 searchUrl');
    }

    // 收集与原文不同的字形变体（通常至多 1 个：简→繁 或 繁→简）。
    final variants = <String>{
      convertChinese(key, ChineseConvertMode.simplifiedToTraditional),
      convertChinese(key, ChineseConvertMode.traditionalToSimplified),
    }.where((k) => k != key && k.isNotEmpty).toList();

    final merged = <SearchBook>[
      ...await _searchOnce(source, searchUrl, key, page,
          filter: filter, shouldBreak: shouldBreak),
    ];
    for (final k in variants) {
      try {
        merged.addAll(await _searchOnce(source, searchUrl, k, page,
            filter: filter, shouldBreak: shouldBreak));
      } on Object {
        // 单个变体失败不影响主结果。
      }
    }

    // 按 bookUrl 去重（保留首次出现）。
    final seen = <String>{};
    final result = <SearchBook>[];
    for (final b in merged) {
      if (seen.contains(b.bookUrl)) continue;
      seen.add(b.bookUrl);
      result.add(b);
    }
    return result;
  }

  /// 以单个关键字执行一次单源搜索（[searchBook] 的原子单元）。
  Future<List<SearchBook>> _searchOnce(
    XiaoshuoBookSource source,
    String searchUrl,
    String key,
    int page, {
    BookListFilter? filter,
    bool Function(int size)? shouldBreak,
  }) async {
    final analyzeUrl = AnalyzeUrl(
      url: searchUrl,
      baseUrl: source.bookSourceUrl,
      source: source,
      key: key,
      page: page,
    );

    var body = await _strResponseCarryingVars(analyzeUrl);
    body = await _loginCheckCarryingVars(analyzeUrl, body);
    // 对齐 legado `BookList`：body 为 null 时抛错，空串则照常进入规则层
    // （是否为空结果由规则求值决定，不在入口提前判空——JS/模板规则可以对
    // 空内容产出结果，提前返回会把这类源判成空列表）。取源层不会返回
    // null（null 在解码前已按失败处理），这里只需保留空串直通。
    return BookList.analyzeBookList(
      bookSource: source,
      // legado searchBookAwait 以 `res.url`（跟随重定向后的最终地址）作为
      // 列表基址：相对链接解析与 bookUrlPattern 匹配都按最终地址进行。
      baseUrl: analyzeUrl.lastFinalUrl ?? analyzeUrl.url,
      body: body,
      isSearch: true,
      searchKey: key,
      // legado：URL 阶段与列表解析共用同一个 RuleData——searchUrl 里
      // `<js>`/`{{}}` 的 `java.put` 变量，列表规则 `@get` 要能读到。
      ruleData: analyzeUrl.urlVariables,
      detailBookUrl: _detailBookUrl(analyzeUrl),
      filter: filter,
      shouldBreak: shouldBreak,
    );
  }

  /// legado `BookList.getInfoItem` 的书籍地址：重定向响应用最终地址，
  /// 否则用 `getAbsoluteURL(analyzeUrl.url, analyzeUrl.ruleUrl)`（规则 URL）。
  static String _detailBookUrl(AnalyzeUrl analyzeUrl) {
    if (analyzeUrl.isRedirect) {
      return analyzeUrl.lastFinalUrl ?? analyzeUrl.url;
    }
    return AnalyzeRule.absoluteUrl(analyzeUrl.url, analyzeUrl.ruleUrl);
  }

  /// 解析书源的发现选项列表（含分类 / 输入框 / 按钮 / 开关 / 下拉）。
  ///
  /// [infoMap] 是发现页选项栏的持久化状态，动态 exploreUrl 脚本以全局
  /// `infoMap` 绑定读取；`baseUrl` 绑定为书源 URL（legado
  /// `BaseSource.evalJS` 语义）。静态声明不需要运行时；JS 动态分类须在
  /// [ShuyuanSourceContext] 作用域内调用，ajax/webview 走重放协议。
  /// 脚本异常经 [onScriptError] 上报，供调用方在分类为空时呈现错误项。
  List<ExploreKind> getExploreKinds(
    XiaoshuoBookSource source, {
    Map<String, String>? infoMap,
    void Function(String error)? onScriptError,
  }) {
    final exploreUrl = source.exploreUrl;
    if (exploreUrl == null || exploreUrl.trim().isEmpty) {
      return const <ExploreKind>[];
    }
    String? scriptError;
    final List<ExploreKind> kinds;
    try {
      kinds = parseExploreKinds(exploreUrl,
          infoMap: infoMap,
          baseUrl: source.bookSourceUrl,
          onScriptError: (error) {
            scriptError = error;
            onScriptError?.call(error);
          });
    } on Object catch (e) {
      // 对齐 legado `BookSourceExtensions.exploreKinds` 的整段 runCatching：
      // exploreUrl 声明非法（JSON 语法错、不是数组等）同样生成可诊断的
      // `ERROR:` 项，而不是让异常冒到上层、分类页只剩一片空白。
      AppLog.instance
          .w('[书源发现] 分类声明解析失败: $e @${source.bookSourceUrl}');
      onScriptError?.call('$e');
      return <ExploreKind>[
        ExploreKind(title: 'ERROR:$e @${source.bookSourceUrl}'),
      ];
    }
    if (scriptError != null && kinds.isEmpty) {
      // 对照 legado `BookSourceExtensions`：发现分类脚本异常生成
      // `ERROR:<message>` 条目（不可浏览，UI 显示具体原因）。旧实现只回调
      // 错误并返回空列表，用户看到的是「分类一片空白」。
      // 诊断信息带上源地址：同一本书的多个源都报错时，只给 message 无法
      // 定位是哪个源的脚本炸了（legado 直接塞 stackTraceToString()）。
      return <ExploreKind>[
        ExploreKind(title: 'ERROR:$scriptError @${source.bookSourceUrl}'),
      ];
    }
    if (scriptError != null) {
      // 部分分类成功时错误项会被 UI 省略：至少留一条日志，避免脚本异常
      // 完全无声（分类数量比源声明少时无迹可查）。
      AppLog.instance.w(
          '[书源发现] 分类脚本异常（部分成功）：$scriptError @${source.bookSourceUrl}');
    }
    return kinds;
  }

  /// 解析书源的发现分类列表（基于 `exploreUrl` 多级 URL 字符串）。
  ///
  /// 对齐 legado `loadableExploreMainKinds`：只保留可浏览项，并按
  /// (title, url) 去重——同一分类重复声明只生成一个分类 Tab（完整选项栏
  /// 仍由 [getExploreKinds] 提供）。
  List<ExploreCategory> getExploreCategories(
    XiaoshuoBookSource source, {
    Map<String, String>? infoMap,
    void Function(String error)? onScriptError,
  }) {
    final seen = <(String, String)>{};
    return <ExploreCategory>[
      for (final k in getExploreKinds(source,
          infoMap: infoMap, onScriptError: onScriptError))
        if (k.isBrowsable && seen.add((k.title, k.url!)))
          ExploreCategory(
            name: k.title.isNotEmpty ? k.title : k.url!,
            url: k.url!,
          ),
    ];
  }

  /// 当前源上下文中 bookUrl 对应的搜索条目（{{\$.field}} 模板求值根）。
  Object? _bookItemContext(String bookUrl) =>
      ShuyuanSourceContext.current?.bookItemContext[bookUrl];

  /// legado `String.withPageParam(page, param)`：运行期地址的参数兜底翻页。
  ///
  /// 只在地址**不带**页码规则时生效（对齐 legado `supportsParamPagination`：
  /// 含 `{{`/`}}`、`<`、内嵌 JS、URL 选项 `,{` 的一律不改写——那些地址自己
  /// 负责页码）。第一页按原地址请求，保证书源直入的首次请求不变。
  @visibleForTesting
  static String withPageParam(
      XiaoshuoBookSource source, String url, int page) {
    if (page <= 1 || url.trim().isEmpty) return url;
    if (url.contains('{{') ||
        url.contains('}}') ||
        url.contains('<') ||
        _jsPattern.hasMatch(url) ||
        RegExp(r'\s*,\s*(?=\{)').hasMatch(url)) {
      return url;
    }
    final param = (source.getExploreRule().pageParam ?? '').trim();
    final name = param.isEmpty ? 'page' : param;
    final hashIndex = url.indexOf('#');
    final base = hashIndex >= 0 ? url.substring(0, hashIndex) : url;
    final fragment = hashIndex >= 0 ? url.substring(hashIndex) : '';
    final pattern = RegExp('([?&])${RegExp.escape(name)}=\\d+');
    final withPage = pattern.hasMatch(base)
        ? base.replaceAllMapped(pattern, (m) => '${m.group(1)}$name=$page')
        : '$base${base.contains('?') ? '&' : '?'}$name=$page';
    return '$withPage$fragment';
  }

  /// legado `AppPattern.JS_PATTERN`：`<js>…</js>` 与 `@js:…` 均忽略大小写
  /// （与 `analyze_url.dart` 的 URL 求值正则同形）。判定与消费必须一致：
  /// 旧实现对 `@js:` 区分大小写，大写 `@JS:` 被求值当 JS 消费却被判为无
  /// JS 而追加 `&page=N`，追加内容落进脚本源码。
  static final RegExp _jsPattern =
      RegExp(r'<js>([\w\W]*?)</js>|@js:([\w\W]*)', caseSensitive: false);

  /// 抓取发现页（按分类 URL 列表逐个请求并合并结果）。
  Future<List<XiaoshuoBook>> exploreBook({
    required XiaoshuoBookSource source,
    int page = 1,
  }) async {
    final exploreUrl = source.exploreUrl;
    if (exploreUrl == null || exploreUrl.isEmpty) {
      throw Exception('书源未配置 exploreUrl');
    }

    // 先解析 exploreUrl（JSON 数组 / @js: / 多行文本），失败回退整串单条目。
    var urlEntries = <UrlEntry>[
      for (final kind in getExploreKinds(source))
        if (kind.isBrowsable) UrlEntry(name: kind.title, url: kind.url!),
    ];
    if (urlEntries.isEmpty) {
      final trimmed = exploreUrl.trim();
      if (trimmed.isNotEmpty) {
        urlEntries = [UrlEntry(name: '', url: trimmed)];
      }
    }
    if (urlEntries.isEmpty) {
      throw Exception('无法解析书源分类，请检查书源配置');
    }

    final allBooks = <XiaoshuoBook>[];
    for (final entry in urlEntries) {
      try {
        final books = await exploreCategory(
          source: source,
          categoryUrl: entry.url,
          page: page,
        );
        for (final book in books) {
          // 发现页分类名附加到 intro 以便展示来源分类；列表规则已解析出
          // 真实简介时保留简介（legado 不注入分类名，简介优先）。
          if (entry.name.isNotEmpty &&
              (book.intro == null || book.intro!.isEmpty)) {
            book.intro = entry.name;
          }
          allBooks.add(book);
        }
      } catch (_) {
        continue;
      }
    }
    return allBooks;
  }

  /// 抓取指定分类 URL 的书籍列表。
  ///
  /// [usePageParamFallback] 只对「运行时拼出的地址」启用（如筛选模板）：
  /// 书源 kind.url 这类静态分类地址的页码由规则语法自己处理，不能替它
  /// 追加 `page=` 参数（否则第二页起可能重复首页或命中错误接口）。
  Future<List<XiaoshuoBook>> exploreCategory({
    required XiaoshuoBookSource source,
    required String categoryUrl,
    int page = 1,
    bool usePageParamFallback = false,
  }) async {
    final requestUrl = usePageParamFallback
        ? withPageParam(source, categoryUrl, page)
        : categoryUrl;
    final analyzeUrl = AnalyzeUrl(
      url: requestUrl,
      baseUrl: source.bookSourceUrl,
      source: source,
      page: page,
    );

    final (responseBody, authFailure) =
        await _exploreBodyCarryingVars(analyzeUrl, source);
    var body = await _loginCheckCarryingVars(analyzeUrl, responseBody);
    // 同搜索：空 body 不提前判空，交给列表规则求值（legado
    // `BookList.analyzeBookList` 只对 null body 抛错）。
    final searchBooks = BookList.analyzeBookList(
      bookSource: source,
      // 同搜索：legado exploreBookAwait 的列表基址是 `res.url`（最终地址）。
      baseUrl: analyzeUrl.lastFinalUrl ?? analyzeUrl.url,
      body: body,
      isSearch: false,
      // legado：发现 URL 阶段与列表解析共用同一 RuleData。
      ruleData: analyzeUrl.urlVariables,
      detailBookUrl: _detailBookUrl(analyzeUrl),
    );
    if (searchBooks.isEmpty && authFailure != null) throw authFailure;

    return searchBooks.map(_fromSearchBook).toList();
  }

  /// 取响应并把 URL 阶段变量快照附到验证异常上。
  ///
  /// 基准把同一个 RuleData 交给 AnalyzeUrl 与 BookList：搜索 URL 里
  /// `java.put` 的签名参数，列表规则要能 `@get`。直连路径共用 `AnalyzeUrl`
  /// 实例天然成立；验证回灌是另一次请求，只能靠异常把快照带出去。
  static Future<String> _strResponseCarryingVars(AnalyzeUrl analyzeUrl) async {
    try {
      return await analyzeUrl.getStrResponse();
    } on VerificationRequiredException catch (e) {
      throw e.withUrlVariables(analyzeUrl.urlVariables);
    }
  }

  static Future<String> _loginCheckCarryingVars(
      AnalyzeUrl analyzeUrl, String body) async {
    try {
      return await analyzeUrl.applyLoginCheck(body);
    } on VerificationRequiredException catch (e) {
      throw e.withUrlVariables(analyzeUrl.urlVariables);
    }
  }

  /// [exploreCategory] / [exploreBookWithResolvedUrl] 共用：把 URL 阶段变量
  /// 附到直连抛出的验证异常上（回灌重试的列表规则要读）。
  Future<(String, VerificationRequiredException?)> _exploreBodyCarryingVars(
      AnalyzeUrl analyzeUrl, XiaoshuoBookSource source) async {
    try {
      return await _exploreBody(analyzeUrl, source);
    } on VerificationRequiredException catch (e) {
      throw e.withUrlVariables(analyzeUrl.urlVariables);
    }
  }

  /// 发现列表阶段的响应正文，以及被暂时压下的鉴权失败。
  ///
  /// legado `OkHttpUtils` 不按状态码抛错：401/403 的响应体照样交给列表
  /// 规则。本实现的 HTTP 层把 401/403 升级为 [VerificationRequiredException]
  /// （登录墙 / 反爬要走验证流程）。签名 API 源是例外：发现筛选页拼出的
  /// 分类地址只是给规则拼参数用的相对路径，直连不带签名必 401，而它的
  /// 列表规则是 JS 且自带取数，页面正文没有解析价值。这类源按空正文交给
  /// 规则；规则仍解析不出书时由调用方抛回原异常，验证流程不变。
  Future<(String, VerificationRequiredException?)> _exploreBody(
    AnalyzeUrl analyzeUrl,
    XiaoshuoBookSource source,
  ) async {
    try {
      return (await analyzeUrl.getStrResponse(), null);
    } on VerificationRequiredException catch (e) {
      final status = e.statusCode;
      if ((status != 401 && status != 403) || !_listRuleFetchesItself(source)) {
        rethrow;
      }
      return ('', e);
    }
  }

  /// 发现列表规则是否为 JS 且自带取数（`<js>` / `@js:` 开头）。
  static bool _listRuleFetchesItself(XiaoshuoBookSource source) {
    final rule = source.getExploreRule().bookList?.trim() ?? '';
    final lower = rule.toLowerCase();
    return lower.startsWith('<js>') || lower.startsWith('@js:');
  }

  /// 抓取任意发现页 URL，返回「最终响应地址 + 书籍列表」。
  ///
  /// 对齐 legado `WebBook.exploreBookWithResolvedUrl`：isSearch=false，
  /// 列表规则按最终响应地址解析；[ruleData] 只参与 URL/登录脚本求值
  ///（legado 在列表解析阶段对 Book 规则数据换用空 RuleData，不泄漏进
  /// `{{book.*}}` 列表模板）。
  Future<(String, List<XiaoshuoBook>)> exploreBookWithResolvedUrl({
    required XiaoshuoBookSource source,
    required String url,
    int page = 1,
    XiaoshuoBook? ruleData,
  }) async {
    final analyzeUrl = AnalyzeUrl(
      url: url,
      baseUrl: source.bookSourceUrl,
      source: source,
      page: page,
      ruleData: ruleData,
    );
    final (responseBody, authFailure) =
        await _exploreBodyCarryingVars(analyzeUrl, source);
    var body = await _loginCheckCarryingVars(analyzeUrl, responseBody);
    final resolvedUrl = analyzeUrl.lastFinalUrl ?? analyzeUrl.url;
    final searchBooks = BookList.analyzeBookList(
      bookSource: source,
      baseUrl: resolvedUrl,
      body: body,
      isSearch: false,
      // legado：`ruleData is Book -> RuleData()`——列表解析换成空规则数据，
      // Book 的 variableMap（以及 URL 阶段写进 Book 的变量）不泄漏进
      // `{{$.field}}`/`@get` 列表模板。旧实现把 urlVariables 整份传下去。
      ruleData: const <String, String>{},
      detailBookUrl: _detailBookUrl(analyzeUrl),
    );
    if (searchBooks.isEmpty && authFailure != null) throw authFailure;
    return (resolvedUrl, searchBooks.map(_fromSearchBook).toList());
  }

  static XiaoshuoBook _fromSearchBook(SearchBook sb) => XiaoshuoBook(
        bookUrl: sb.bookUrl,
        name: sb.name,
        author: sb.author,
        coverUrl: sb.coverUrl,
        intro: sb.intro,
        kind: sb.kind,
        lastChapter: sb.lastChapter,
        latestChapterTitle: sb.latestChapterTitle ?? sb.lastChapter,
        tocUrl: sb.tocUrl,
        wordCount: sb.wordCount,
        bookInfoHtml: sb.infoHtml,
        tocHtml: sb.tocHtml,
        type: sb.type,
        origin: sb.origin ?? sb.bookSourceUrl,
        originName: sb.originName ?? sb.bookSourceName,
        originOrder: sb.originOrder,
      )..variableMap.addAll(sb.variableMap);

  /// 获取书籍详情：抓取 `bookUrl` 并通过 `ruleBookInfo` 解析。
  ///
  /// [seedBook] 为搜索/发现阶段解析出的同书条目：legado 的 Book 对象跨
  /// 阶段持续存在，详情规则只覆盖非空字段；本实现各阶段只回传 id，传入
  /// 种子可避免详情页丢失搜索阶段已有的书名/作者/封面（详情规则缺省时）。
  Future<XiaoshuoBook> getBookInfo({
    required XiaoshuoBookSource source,
    required String bookUrl,
    XiaoshuoBook? seedBook,
    bool canReName = true,
  }) async {
    final seed = (seedBook != null && seedBook.bookUrl == bookUrl)
        ? seedBook
        : null;
    // legado `WebBook.getBookInfoAwait`：非 fixedType 时按书源类型重置书籍
    // 类型位掩码，且必须在 infoHtml 复用与字段解析之前完成——否则文件/目录
    // 分支按旧 type 走错（downloadUrls 与 tocUrl 判定依赖它）。
    //
    // 审计 MO01：只创建一次 Book。无种子时旧实现用默认 type=0 的临时对象
    // 请求（URL 模板变量只写进临时对象），登录后才另建最终 Book；现在请求、
    // 登录检查与详情解析共用同一对象。
    final book = seed ?? XiaoshuoBook(bookUrl: bookUrl, name: '');
    if (book.fixedType == 0) {
      // 只替换媒体位：本地/压缩包/更新失败/临时阅读等状态位不能被清掉。
      book.applySourceTypeMask(source.bookTypeMask);
    }
    // 变量贯通：搜索/发现阶段暂存的本书变量要在详情 URL / loginCheck 求值
    // **之前**进入书对象（legado 全程同一 book 实体，URL 模板新写入的值随后
    // 覆盖它）；已有键不覆盖，避免陈旧暂存压过书对象更新值（审计 §120.3.1）。
    final stageVars = ShuyuanSourceContext.current?.bookItemVars[book.bookUrl];
    if (stageVars != null && stageVars.isNotEmpty) {
      stageVars.forEach((k, v) => book.variableMap.putIfAbsent(k, () => v));
    }
    // legado WebBook.getBookInfoAwait：搜索/发现阶段已把列表响应体存进
    // book.infoHtml 时直接解析，不再请求同一页面（redirectUrl 取 bookUrl）。
    if ((book.bookInfoHtml ?? '').isNotEmpty) {
      BookInfo.analyzeBookInfo(
        bookSource: source,
        book: book,
        baseUrl: bookUrl,
        redirectUrl: bookUrl,
        body: book.bookInfoHtml!,
        canReName: canReName,
      );
      return book;
    }

    final analyzeUrl = AnalyzeUrl(
      url: bookUrl,
      baseUrl: source.bookSourceUrl,
      source: source,
      // legado WebBook.getBookInfoAwait：`ruleData = book`——详情 URL 模板
      // 里的 `{{book.name}}`、`book.getVariable()`、`java.get()` 读的是同一
      // 本书的变量表（旧实现只带 itemContext，书变量在这里断链）。
      ruleData: book,
      // ruleData 贯通：API 返回的 URL 字段含 {{\$.field}} 模板时，
      // 以搜索阶段暂存的条目为求值根。
      itemContext: _bookItemContext(bookUrl),
    );

    AppLog.instance.i('[书源详情] 网络请求开始 url=$bookUrl');
    var body = await analyzeUrl.getStrResponse();
    body = await analyzeUrl.applyLoginCheck(body);
    AppLog.instance.i('[书源详情] 网络请求完成 状态=${analyzeUrl.lastStatusCode} '
        '长度=${body.length}');

    BookInfo.analyzeBookInfo(
      bookSource: source,
      book: book,
      // legado WebBook.getBookInfoAwait：baseUrl 是请求前的书籍 URL，
      // redirectUrl 才是响应最终 URL（tocUrl 兜底/tocHtml 判定依赖前者）。
      baseUrl: bookUrl,
      redirectUrl: analyzeUrl.lastFinalUrl ?? analyzeUrl.url,
      body: body,
      canReName: canReName,
    );
    return book;
  }

  /// 获取章节目录：根据书籍的 `tocUrl`（缺省时回退到 `bookUrl`）抓取并解析。
  ///
  /// **目录分页跟随**：部分站点（如笔趣阁移动站）将章节目录拆成多页
  /// （`/book_N/`、`/book_N/index_2.html`…）。若书源声明了
  /// `ruleToc.nextTocUrl`，本方法会沿"下一页"链接继续抓取后续目录页，
  /// 合并全部章节。带访问去重与最大页数上限（默认 200 页），杜绝死循环。
  ///
  /// **渐进式分批回调 [onBatch]**：超长书（如诡秘之主 1416 章）目录可达 70+ 页，
  /// 串行抓完需多次网络请求。为避免调用方整页被阻塞，本方法在解析完**首页**
  /// 后立即通过 [onBatch] 回传首批章节，之后每抓完一页目录再回传该页增量；
  /// 最终仍返回合并后的完整列表（供调用方做最终校正）。上层据此可实现
  /// "首屏快显前若干章 + 底部加载中 + 后台续抓"的体验。每个批次的章节
  /// [XiaoshuoBookChapter.index] 已被重编号为**全局连续序号**（0 起），便于
  /// 上层按 id 去重合并。
  /// 上一次 [getChapterList] 是否因安全上限被截断（部分结果）。
  ///
  /// legado 只靠 visited 终止、没有页数上限；NexHub 保留 2000 页上限作
  /// 兜底，但调用方必须能区分「完整目录」与「截断目录」——只在日志里写
  /// 一行会让超长目录被当成读完了。
  bool lastTocTruncated = false;

  /// 当前阶段预算是否已耗尽（resolver 登记在 ctx 上；无 ctx/无截止视为未耗尽）。
  static bool _phaseBudgetExhausted() {
    final deadline = ShuyuanSourceContext.current?.phaseDeadline;
    return deadline != null && !DateTime.now().isBefore(deadline);
  }

  Future<List<XiaoshuoBookChapter>> getChapterList({
    required XiaoshuoBookSource source,
    required XiaoshuoBook book,
    void Function(List<XiaoshuoBookChapter>)? onBatch,
    bool runPerJs = false,
    /// 协作取消键（审计 U32）：调用方用 `ShuyuanLoadCancel.keyFor` 生成，
    /// 页面退出时 cancel 同一个键，分页循环在下一页前就会停下。
    String? cancelKey,
  }) async {
    lastTocTruncated = false;
    final int cancelAt =
        cancelKey == null ? 0 : ShuyuanLoadCancel.begin(cancelKey);
    bool stopRequested() =>
        _phaseBudgetExhausted() ||
        (ShuyuanSourceContext.current?.cancelProbe?.call() ?? false) ||
        (cancelKey != null && ShuyuanLoadCancel.isCancelled(cancelKey, cancelAt));
    AppLog.instance.i('[书源目录] getChapterList 开始 bookUrl=${book.bookUrl}');
    // 变量贯通：注入搜索/发现阶段暂存的本书变量（书可能来自详情缓存或
    // 上层裸建，统一按 bookUrl 兜底补齐，供 @get/java.get 求值）。
    final stagedVars = ShuyuanSourceContext.current?.bookItemVars[book.bookUrl];
    if (stagedVars != null && stagedVars.isNotEmpty) {
      stagedVars.forEach((k, v) => book.variableMap.putIfAbsent(k, () => v));
    }
    // legado `getChapterListAwait` 入口同样按书源类型同步 type（非 fixedType），
    // 目录规则里的文件/在线文本分支依赖它；同样只换媒体位。
    if (book.fixedType == 0) {
      book.applySourceTypeMask(source.bookTypeMask);
    }
    final tocRule = source.getTocRule();
    // legado WebBook.getChapterListAwait(runPerJs=false)：目录抓取本身不执行
    // preUpdateJs，由调用方决定先跑一次（TocViewModel/ReadBookLoadDelegate
    // 传 true；RefreshTocUseCase 先自跑再传 false）。NexHub 的目录入口
    // （resolver/阅读器刷新）等价于前者，传 runPerJs=true。
    final preUpdateJs = tocRule.preUpdateJs;
    if (runPerJs && preUpdateJs != null && preUpdateJs.isNotEmpty) {
      AppLog.instance.i('[书源目录] preUpdateJs 开始');
      final ctx = ShuyuanSourceContext.current;
      ctx?.bookInfoRefreshRequested = false;
      // legado WebBook.getChapterListAwait：`runPerJs` 失败经 getOrThrow()
      // 向上传播，目录中止。旧实现 catch 后继续用旧 tocUrl，脚本配置错误
      // 会被伪装成「旧目录仍可用」，用户看到的是过期章节。
      // legado `AnalyzeRule(book, source, preUpdateJs)` 第三参是 preUpdateJs
      // 标记，`isFromBookInfo` 保持默认 false（全局无任何调用把它置 true）。
      // 此前把第三参误读成 fromBookInfo 传了 true，导致 preUpdateJs 里
      // `if (!fromBookInfo)` 分支全部走错（审计 §127.3.2）。
      final preRule = AnalyzeRule(book: book, preUpdateJs: true);
      preRule.evalJs(preUpdateJs, null);
      preRule.variables.forEach(book.putVariable);
      // legado AnalyzeRule.refreshTocUrl：preUpdateJs 内调用时重新解析详情页，
      // 更新 book.tocUrl（「目录地址定期更新」的源靠它在抓目录前换新地址）。
      // 仅刷新失败降级（保留原 tocUrl 继续），脚本本身异常已在上面抛出。
      if (ctx != null && ctx.bookInfoRefreshRequested) {
        ctx.bookInfoRefreshRequested = false;
        try {
          await getBookInfo(
            source: source,
            bookUrl: book.bookUrl,
            seedBook: book,
            canReName: false,
          );
        } catch (e) {
          AppLog.instance.w('[书源目录] refreshTocUrl 详情刷新失败，沿用原目录地址：'
              '${source.bookSourceName} / $e');
        }
      }
      // legado AnalyzeRule.reGetBook（审计 T3）：按书名/作者精确搜索，命中
      // 即改写 bookUrl 并把搜索结果的变量并入书，再重取详情。搜索/详情失败
      // 随 preUpdateJs 一并失败（legado getOrThrow 传播），不再静默沿用旧址。
      if (ctx != null && ctx.reGetBookRequested) {
        ctx.reGetBookRequested = false;
        final args = ctx.reGetBookArgs;
        final name = args?['name']?.toString() ?? book.name;
        final author = args?['author']?.toString() ?? book.author;
        final results = await searchBook(source: source, key: name);
        SearchBook? hit;
        for (final sb in results) {
          // 基准 `preciseSearchAwait` 过滤谓词 `fName == name && fAuthor ==
          // author`：严格双向相等（空作者只匹配空作者候选），不再放宽
          // 「任一为空即接受」（§156 R40-06）。
          if (sb.name == name && sb.author == author) {
            hit = sb;
            break;
          }
        }
        if (hit == null) {
          throw Exception(
              'reGetBook 未搜索到同书（name=$name author=$author）');
        }
        book.bookUrl = hit.bookUrl;
        hit.variableMap.forEach(book.putVariable);
        await getBookInfo(
          source: source,
          bookUrl: book.bookUrl,
          seedBook: book,
          canReName: false,
        );
      }
      AppLog.instance.i('[书源目录] preUpdateJs 完成');
    }
    // legado：`-` 前缀表示 `reverse` 标记，控制"去重前是否反转"与
    // "去重后是否再反转"，由本方法在合并后统一处理，分页解析本身不再翻转。
    final listReversed = (tocRule.chapterList ?? '').startsWith('-');
    var tocUrl = (book.tocUrl != null && book.tocUrl!.isNotEmpty)
        ? book.tocUrl!
        : book.bookUrl;

    // 兜底：上层直接请求目录而未先解析详情（book.tocUrl 为空）时，先用
    // 详情页解析出 tocUrl 再抓目录。否则会把详情页 URL 当目录页请求——
    // HTML 源详情页不含目录元素、API 源详情接口不含 rows，目录必然为空
    // （「无法解析到章节目录」的主因之一：detail 已解析出 tocUrl 但未随
    // MediaItem 传给目录请求，book 是新建的，tocUrl 丢失）。
    if (book.tocUrl == null || book.tocUrl!.isEmpty) {
      AppLog.instance.i('[书源目录] 详情兜底 开始');
      try {
        final detailBook = await getBookInfo(
          source: source,
          bookUrl: book.bookUrl,
          seedBook: book,
        );
        if (detailBook.tocUrl != null && detailBook.tocUrl!.isNotEmpty) {
          tocUrl = detailBook.tocUrl!;
          // 回填书对象：后续目录阶段复用 tocHtml / strict 条件依赖 tocUrl。
          if (book.tocUrl == null || book.tocUrl!.isEmpty) {
            book.tocUrl = detailBook.tocUrl;
          }
        }
        if (detailBook.tocHtml != null && detailBook.tocHtml!.isNotEmpty) {
          book.tocHtml ??= detailBook.tocHtml;
        }
        // 顺带回填详情字段（书名/作者/简介/封面），阅读器顶部信息更完整。
        if (book.name.isEmpty) book.name = detailBook.name;
        if (book.author.isEmpty) book.author = detailBook.author;
        if (book.intro == null || book.intro!.isEmpty) {
          book.intro = detailBook.intro;
        }
        if (book.coverUrl == null || book.coverUrl!.isEmpty) {
          book.coverUrl = detailBook.coverUrl;
        }
        // 详情阶段 @put/java.put 的变量随书回填（@get 跨阶段依赖）。
        // 用 putIfAbsent：补抓发生在目录入口，不能覆盖目录书已有的同名键
        //（legado 正常流程里详情先于目录，详情变量本就已在书对象上）。
        if (detailBook.variableMap.isNotEmpty) {
          detailBook.variableMap
              .forEach((k, v) => book.variableMap.putIfAbsent(k, () => v));
        }
      } catch (_) {
        // 详情页解析失败时维持原行为（用 bookUrl 当 tocUrl），
        // 不因兜底失败阻断目录请求。
      }
      AppLog.instance.i('[书源目录] 详情兜底 完成');
    }

    // 对照 legado WebBook.getChapterListAwait：详情阶段目录地址回落到
    // 详情页自身时，详情响应体已缓存进 tocHtml，直接解析，不再重发请求。
    final String tocBaseUrl;
    final String body;
    // legado 条件：仅当详情页本身就是目录页（bookUrl == tocUrl）时复用详情
    // 响应体，避免把详情 HTML 当目录解析（规则必然 0 命中）。
    final cachedTocHtml = book.tocHtml;
    if (cachedTocHtml != null &&
        cachedTocHtml.isNotEmpty &&
        book.bookUrl == book.tocUrl) {
      tocBaseUrl = tocUrl;
      body = cachedTocHtml;
    } else {
      final analyzeUrl = AnalyzeUrl(
        url: tocUrl,
        // legado `AnalyzeUrl(mUrl = book.tocUrl, baseUrl = book.bookUrl)`：
        // 相对目录地址按书籍详情页解析，而非书源首页（否则相对路径拼到
        // 站点根目录 → 404/错误页 → 目录恒空）。
        baseUrl: book.bookUrl,
        source: source,
        ruleData: book,
        itemContext: _bookItemContext(book.bookUrl),
      );
      AppLog.instance.i('[书源目录] 网络请求开始 url=$tocUrl');
      body = await analyzeUrl.applyLoginCheck(
          await analyzeUrl.getStrResponse());
      AppLog.instance.i('[书源目录] 网络请求完成 长度=${body.length}');
      tocBaseUrl = analyzeUrl.lastFinalUrl ?? analyzeUrl.url;
    }
    // legado getChapterListAwait：只有 null body 视为抓取失败；空串仍先
    // 求 nextTocUrl（JS/常量可生成下一页入口），最终仍无章节才抛空目录。
    // 早退会把「空首页 + 脚本分页」的合成目录直接判空。

    // 对齐 legado WebBook.getChapterListAwait：整页解析的 baseUrl 是请求
    // 时的 tocUrl（未跟随重定向），redirectUrl 才是最终 URL。
    final firstNextUrls = <String>[];
    AppLog.instance.i('[书源目录] 章节解析 开始');
    final allChapters = await BookChapterList.analyzeChapterList(
      bookSource: source,
      book: book,
      baseUrl: tocUrl,
      redirectUrl: tocBaseUrl,
      body: body,
      nextUrlsOut: firstNextUrls,
      applyReverse: false,
    );
    AppLog.instance.i('[书源目录] 章节解析 完成 章节数=${allChapters.length}');

    void appendBatch(List<XiaoshuoBookChapter> pageChapters) {
      if (pageChapters.isEmpty) return;
      // 增量批次以全局连续序号重编号，避免与已回传批次的 index
      // （Episode.id）冲突导致上层合并时覆盖。
      final startIdx = allChapters.length;
      for (var i = 0; i < pageChapters.length; i++) {
        pageChapters[i].index = startIdx + i;
      }
      allChapters.addAll(pageChapters);
      onBatch?.call(List<XiaoshuoBookChapter>.from(pageChapters));
    }

    // 首页批次：先回传已解析的首页章节，让上层即时渲染（无需等后续分页）。
    if (allChapters.isNotEmpty) {
      for (var i = 0; i < allChapters.length; i++) {
        allChapters[i].index = i;
      }
      onBatch?.call(List<XiaoshuoBookChapter>.from(allChapters));
    }

    // 目录分页跟随（legado 语义：首页 nextTocUrl 命中 1 条 → 串行跟随，
    // 每条后续页继续提取下一条；命中多条 → 并发抓取所有页，不再继续提取）。
    // 首页章节为空时同样跟随——部分源的首页只有分页导航。
    // legado 只靠 visited 防循环，没有页数上限；这里保留一个远高于真实目录
    // 的安全阈值（超长书目录实测 70+ 页），命中时显式告警而不是静默截断。
    const maxTocPages = 2000;
    var tocPageLimitHit = false;
    // 首页不计入分页预算；串行与并发分支共享同一计数与上限（审计 N29-10：
    // 旧实现只在串行分支检查，多链接并发可以无限扩展且无法表达截断）。
    var tocPagesFetched = 0;
    if (firstNextUrls.length == 1) {
      final visited = <String>{tocBaseUrl};
      var nextUrl = firstNextUrls.first;
      while (nextUrl.isNotEmpty && !visited.contains(nextUrl)) {
        if (tocPagesFetched >= maxTocPages) {
          tocPageLimitHit = true;
          break;
        }
        visited.add(nextUrl);
        tocPagesFetched++;

        // legado BookChapterList：串行分页的任一页请求失败直接抛出（
        // `getStrResponseAwait` 不捕获），目录整体失败而不是静默返回前缀页。
        // 空 body 不算失败：仍进入页解析（nextTocUrl 可由 JS/常量生成），
        // 只有本页既无章节又无下一页时才结束。
        if (stopRequested()) {
          // 阶段预算用完 / 页面已退出：把已拿到的页当「截断目录」收口，
          // 而不是让某一页抛出去把整份目录判失败（审计 U32）。
          tocPageLimitHit = true;
          AppLog.instance.w('[书源目录] 分页被停止（预算耗尽或已取消）：'
              '${source.bookSourceName} / 已抓 $tocPagesFetched 页');
          break;
        }
        final pageAnalyze = AnalyzeUrl(
          url: nextUrl,
          baseUrl: source.bookSourceUrl,
          source: source,
          ruleData: book,
        );
        final String pageBody;
        try {
          pageBody = await pageAnalyze.getStrResponse();
        } on ShuyuanDeadlineExceededException {
          // 中途到点：同截断语义，保住已解析的页。
          tocPageLimitHit = true;
          AppLog.instance.w('[书源目录] 分页请求超出总截止，已停止：'
              '${source.bookSourceName} / 已抓 $tocPagesFetched 页');
          break;
        }

        final pageNextUrls = <String>[];
        final pageChapters = await BookChapterList.analyzeChapterList(
          bookSource: source,
          book: book,
          baseUrl: nextUrl,
          // legado `BookChapterList`：串行分页的 baseUrl 与 redirectUrl 都是
          // nextUrl（请求页），不是响应最终地址——相对章节地址按请求页拼接。
          redirectUrl: nextUrl,
          body: pageBody,
          nextUrlsOut: pageNextUrls,
          applyReverse: false,
        );
        if (pageChapters.isEmpty && pageNextUrls.isEmpty) break;
        appendBatch(pageChapters);
        nextUrl = pageNextUrls.isNotEmpty ? pageNextUrls.first : '';
      }
    } else if (firstNextUrls.length > 1) {
      final visited = <String>{tocBaseUrl};
      final urls = <String>[];
      for (final u in firstNextUrls) {
        if (visited.add(u)) urls.add(u);
      }
      // 并发分支同样受总页数约束：超出剩余预算的链接直接丢弃并记录截断，
      // 不让「首页给 N 条 nextTocUrl」绕过上限。
      final remaining = maxTocPages - tocPagesFetched;
      if (urls.length > remaining) {
        urls.removeRange(remaining < 0 ? 0 : remaining, urls.length);
        tocPageLimitHit = true;
      }
      tocPagesFetched += urls.length;
      final pageLists = await mapOrderedPool<List<XiaoshuoBookChapter>>(
        urls,
        await _downloadThreadCount(),
        (url) async {
          if (stopRequested()) return const <XiaoshuoBookChapter>[];
          final pageAnalyze = AnalyzeUrl(
            url: url,
            baseUrl: source.bookSourceUrl,
            source: source,
            ruleData: book,
          );
          final String pageBody;
          try {
            pageBody = await pageAnalyze.getStrResponse();
          } on ShuyuanDeadlineExceededException {
            // 并发分支里到点：该页按「跳过」处理并把整体标记为截断，
            // 不因为预算耗尽把整份目录判失败。
            tocPageLimitHit = true;
            return const <XiaoshuoBookChapter>[];
          }
          // 审计 TC04：空响应体与串行分页同口径——仍进入规则层，由规则
          // 命中情况与最终空目录判定决定失败形态，不在并发分支提前丢弃页面。
          return BookChapterList.analyzeChapterList(
            bookSource: source,
            book: book,
            baseUrl: url,
            // legado 并发目录分页：redirectUrl 取响应最终地址（res.url）。
            redirectUrl: pageAnalyze.lastFinalUrl ?? pageAnalyze.url,
            body: pageBody,
            getNextUrl: false,
            applyReverse: false,
          );
        },
        // 按输入顺序逐页释放已完成页（mapOrderedPool 的 onResult 会在该页
        // 之前的页都已完成后才回调，等价基准 mapAsync 的按序发出）：既保留
        // 渐进批次，又不会让慢页导致后续页越过它先追加/回调（审计 §128.3.1）。
        onResult: (_, pageChapters) => appendBatch(pageChapters),
        // legado mapAsync：任一分页失败令整个目录失败，不静默丢页。
        propagateErrors: true,
      );
      // 兜底：若 onResult 未实现按序释放（保持接口兼容），按返回值补一次
      // 追加会被重复，故这里只做断言性消费：结果已由 onResult 全部追加。
      assert(pageLists.length == urls.length);
    }

    if (tocPageLimitHit) {
      lastTocTruncated = true;
      AppLog.instance.w('[书源目录] 分页达到安全上限 $maxTocPages 页，已停止：'
          '${source.bookSourceName} / ${source.bookSourceUrl}');
    }

    if (allChapters.isNotEmpty) {
      return mergeChapterList(source, book, allChapters,
          listReversed: listReversed);
    }

    // legado BookChapterList：合并所有分页后仍为空 → TocEmptyException，
    // 上层据此提示/回退缓存，而不是当作正常空目录。
    throw TocEmptyException();
  }

  /// 目录合并层（审计 M13）：去重前按 `-` 前缀决定工作顺序（无前缀则整列
  /// 反转）→ 去重（按 URL，保留工作序首现）→ `book.reverseToc` 终序 →
  /// 全局重编号 → formatJs 单次执行（gInt 整轮初始化一次）。直连目录与
  /// WebView 渲染回灌共用同一层，仅网络获取方式不同。
  List<XiaoshuoBookChapter> mergeChapterList(
    XiaoshuoBookSource source,
    XiaoshuoBook book,
    List<XiaoshuoBookChapter> allChapters, {
    required bool listReversed,
  }) {
    final working = listReversed ? allChapters : allChapters.reversed;
    final seen = <String>{};
    final deduped = <XiaoshuoBookChapter>[];
    for (final chapter in working) {
      // legado BookChapter equals/hashCode 仅以 url 判等。
      if (seen.add(chapter.url)) {
        deduped.add(chapter);
      }
    }
    final ordered = book.reverseToc ? deduped : deduped.reversed.toList();
    for (var i = 0; i < ordered.length; i++) {
      ordered[i].index = i;
    }
    // legado：formatJs 在整份目录合并/去重/倒序/重编号后单次执行，
    // gInt 整轮初始化一次（不随章节重置）。
    BookChapterList.applyFormatJs(ordered, source.getTocRule().formatJs);
    return ordered;
  }

  /// 获取章节正文：抓取 `chapterUrl` 并通过 `ruleContent` 解析。
  ///
  /// **正文分页跟随**（legado BookContent 语义）：若书源声明了
  /// `ruleContent.nextContentUrl`：
  /// - **串行模式**：首页只命中一个"下一页"链接时逐页跟随并拼接，直到没有
  ///   下一页、URL 已访问过，或与目录下一章地址相同（页内容为空也照常拼接
  ///   并继续提取下页）；
  /// - **并发模式**：首页命中多个链接时按声明顺序 ≤4 并发抓取并保序拼接，
  ///   各页独立取回，不做"连续前缀"截断。
  ///
  /// 去重只依赖已访问 URL 集合与 nextChapterUrl 停止点，不设页数上限——
  /// 与 legado 一致。
  Future<BookContentResult> getContent({
    required XiaoshuoBookSource source,
    required String chapterUrl,
    XiaoshuoBook? originalBook,
    XiaoshuoBookChapter? bookChapter,
    String? nextChapterUrl,
    String? chapterTitle,
    int? chapterIndex,
  }) async {
    final contentRule = source.getContentRule();
    final book = originalBook ?? XiaoshuoBook(bookUrl: '', name: '');
    // 本章对象贯穿 URL 求值与正文规则：JS 里可读 `chapter.*`（legado
    // AnalyzeUrl/AnalyzeRule 都绑定同一 BookChapter）。目录阶段解析出的
    // 章节对象（含 index/variableMap）由上层透传；缺失时才用裸壳，避免
    // 正文阶段看不到目录期 @put 的变量。
    final chapter = (bookChapter != null && bookChapter.url == chapterUrl)
        ? bookChapter
        : XiaoshuoBookChapter(
            bookUrl: book.bookUrl,
            url: chapterUrl,
            title: chapterTitle ?? '',
            // 目录缓存未命中（进程重启后的本地目录、深链直达）时，调用方按
            // 阅读进度位传入 index：正文规则里的 `chapter.index` 不再恒为 0，
            // 与 legado 的 BookChapter.index 一致（审计 T29-06）。
            index: chapterIndex ?? 0,
          );

    // 对照 legado WebBook.getContentAwait：正文规则为空时直接以章节链接
    // 作为正文（音频/视频源播放页章节即靠此返回直链；旧实现直接报
    // 「正文为空」，视频源整条链路在第一步就断掉）。
    // 判空对齐 Kotlin `isNullOrEmpty()`：只含空白的规则在 Legado 仍会
    // 进入请求与解析，不能按 trim 结果当作空规则。
    if (contentRule.content == null || contentRule.content!.isEmpty) {
      return BookContentResult(
        content: chapterUrl,
        blocks: <NovelBlock>[NovelTextBlock(chapterUrl)],
      );
    }

    // legado WebBook.getContentAwait：一级目录（卷章，URL 为标题占位）在
    // 抓取前短路，直接返回卷说明（tag），不执行正文规则、不发请求。
    // BookContent.analyzeContent 内保留同样守卫作兜底。
    if (chapter.isVolume && chapter.url.startsWith(chapter.title)) {
      final tag = chapter.tag ?? '';
      return BookContentResult(
        content: tag,
        blocks:
            tag.isEmpty ? const <NovelBlock>[] : <NovelBlock>[NovelTextBlock(tag)],
      );
    }

    // 对照 legado WebBook.getContentAwait：章节地址与书籍详情页相同时
    // （整本一页/详情即正文源），详情响应体已缓存进 tocHtml，直接解析。
    final cachedTocHtml = book.tocHtml;
    // legado WebBook：请求与页解析都用 `bookChapter.getAbsoluteURL()`
    // （含 `,{...}` URL 选项段处理），直接 API 传相对地址时也能拼对。
    final absoluteChapterUrl = chapter.getAbsoluteURL();
    final String firstBody;
    final String firstBaseUrl;
    if (chapterUrl == book.bookUrl &&
        cachedTocHtml != null &&
        cachedTocHtml.isNotEmpty) {
      firstBody = cachedTocHtml;
      // 基准 WebBook.kt:414 缓存复用分支 redirectUrl 也取 getAbsoluteURL()。
      firstBaseUrl = absoluteChapterUrl;
    } else {
      final tocBase = (book.tocUrl != null && book.tocUrl!.isNotEmpty)
          ? book.tocUrl!
          : source.bookSourceUrl;
      final analyzeUrl = AnalyzeUrl(
        url: absoluteChapterUrl,
        baseUrl: tocBase,
        source: source,
        ruleData: book,
        chapter: chapter,
      );
      // legado getStrResponseAwait(jsStr = ruleContent.webJs, sourceRegex = …)：
      // webJs 在 WebView 路径作为页内取值脚本（Java 直连分支不消费）。
      final fetchWatch = Stopwatch()..start();
      final fetchedBody = await analyzeUrl.getStrResponse(
        jsStr: contentRule.webJs,
        sourceRegex: contentRule.sourceRegex,
      );
      firstBody = await analyzeUrl.applyLoginCheck(fetchedBody);
      AppLog.instance.i('[书源正文] 首页抓取完成 源=${source.bookSourceName} '
          '长度=${firstBody.length} 耗时=${fetchWatch.elapsedMilliseconds}ms');
      firstBaseUrl = analyzeUrl.lastFinalUrl ?? analyzeUrl.url;
    }
    return getContentFromFirstPage(
      source: source,
      book: book,
      chapter: chapter,
      baseUrl: absoluteChapterUrl,
      firstBody: firstBody,
      firstBaseUrl: firstBaseUrl,
      nextChapterUrl: nextChapterUrl,
    );
  }

  /// 从已抓取（或外部渲染）的首页响应出发，执行整章正文解析：首页规则、
  /// 后续页抓取（多页并发 / 串行跟随）、整章 subContent/title/replaceRegex
  /// 与空正文判定（legado `BookContent.analyzeContent` 全流程）。
  ///
  /// 供 [getContent] 与浏览器渲染路径（`resolveRenderedHtml` 的 content 规则）
  /// 共用同一实现，使「渲染后正文」与直连正文在 nextContentUrl / subContent /
  /// replaceRegex 上按同一顺序执行（§203 R82-03）。`baseUrl` 为章节原始地址，
  /// `firstBaseUrl` 为首页响应最终地址（redirectUrl）。
  Future<BookContentResult> getContentFromFirstPage({
    required XiaoshuoBookSource source,
    required XiaoshuoBook book,
    required XiaoshuoBookChapter chapter,
    required String baseUrl,
    required String firstBody,
    required String firstBaseUrl,
    String? nextChapterUrl,
  }) async {
    final contentRule = source.getContentRule();
    // legado BookContent：空串 body 照样进页解析——subContent 可以靠 JS 或
    // 常量给出在线正文，早退会把整章直接判空。最终仍为空才在上层报错。
    // 音频/视频源正文即媒体直链，跳过 HTML 格式化（legado 同款）。
    // 判据以同步后的 book 类型位为准（legado BookContent 只看 book.isAudio/
    // isVideo）；书对象类型未定（type 0，历史编号）时才用书源类型兜底。
    final mediaSource = book.isAudioBook ||
        book.isVideoBook ||
        (book.type == 0 &&
            (source.bookSourceType == 1 || source.bookSourceType == 4));

    final List<NovelBlock> blocks = <NovelBlock>[];
    final analyzeWatch = Stopwatch()..start();
    // legado：下一页链接由页级 AnalyzeRule 在正文求值后取（同一实例、
    // 同一份脚本状态）；首页这一份同时决定「串行跟随」还是「多页并发」。
    final firstNextRaw = <String>[];
    final firstContent = BookContent.analyzeContent(
      bookSource: source,
      book: book,
      bookChapter: chapter,
      // legado：baseUrl=章节原始地址，redirectUrl=响应最终地址。
      baseUrl: baseUrl,
      redirectUrl: firstBaseUrl,
      body: firstBody,
      nextChapterUrl: nextChapterUrl,
      mediaSource: mediaSource,
      // 标题规则在全部页拼接后执行一次（见下方 postRule）；
      // replaceRegex 同样延后到整章 finalizeChapter（缩进由阅读器设置处理）。
      processTitle: false,
      deferChapterPostProcess: true,
      nextUrlsOut: firstNextRaw,
    );
    AppLog.instance.i('[书源正文] 内容规则解析完成 源=${source.bookSourceName} '
        '块=${firstContent.length} 耗时=${analyzeWatch.elapsedMilliseconds}ms');
    blocks.addAll(firstContent);

    final nextRule = contentRule.nextContentUrl;
    if (nextRule != null && nextRule.isNotEmpty) {
      // legado：已访问集合以首页的响应最终地址为种子（不是请求时的
      // chapterUrl），之后只按原始提取串比对。
      final visited = <String>{firstBaseUrl};

      // 多页并发模式：规则一次命中多个"下一页"链接（如分页条全量
      // 选择器返回整组页码链接）时，按声明顺序并发抓取（≤4 并发）并保序
      // 拼接；各页独立取回解析，不因中间页为空/失败而截断后续页。
      final batchUrls = _filterNextContentUrls(firstNextRaw, baseUrl);
      if (batchUrls.length > 1) {
        // legado BookContent 并发正文：threadCount.coerceIn(1, 4)。
        final contentThreads = (await _downloadThreadCount()).clamp(1, 4);
        // 并发 worker 内「取回即解析」，让同步 HTML 解析与同批其他页的
        // 网络请求重叠，缩短整章就绪的墙钟时间。
        final pages = await mapOrderedPool<List<NovelBlock>>(
          batchUrls,
          contentThreads,
          (url) async {
            final analyze = AnalyzeUrl(
              url: url,
              baseUrl: source.bookSourceUrl,
              source: source,
              ruleData: book,
              // legado 并发正文分页：`AnalyzeUrl(mUrl, source, ruleData)`——
              // **不传 chapter**，与首页请求的基线语义不同（脚本读 chapter
              // 时得到空值，基准如此）。
            );
            final body = await analyze.getStrResponse();
            // 审计 TC04：空响应体与串行正文分页同口径——仍进入正文规则，
            // 由规则结果与最终空正文判定决定失败形态，不再提前返回空块。
            return BookContent.analyzeContent(
              bookSource: source,
              book: book,
              bookChapter: chapter,
              baseUrl: url,
              // legado 并发正文分页：redirectUrl 取响应最终地址（res.url）。
              redirectUrl: analyze.lastFinalUrl ?? analyze.url,
              body: body,
              nextChapterUrl: nextChapterUrl,
              mediaSource: mediaSource,
              processTitle: false,
              deferChapterPostProcess: true,
            );
          },
          // legado mapAsync：任一分页失败令整章失败，不静默丢页。
          propagateErrors: true,
        );
        for (final pageContent in pages) {
          if (pageContent == null) continue;
          blocks.addAll(pageContent);
        }
      } else {
        // 串行跟随模式：逐页提取单个"下一页"并抓取，直到没有下一页 /
        // URL 已访问 / 命中下一章地址。legado 无页数上限，空页也照常
        // 拼接并继续提取下页。下一页链接由每页的 analyzeContent 在正文
        // 求值后给出（页级 AnalyzeRule 同实例），这里只做过滤与去重。
        var nextUrl = batchUrls.isNotEmpty ? batchUrls.first : '';
        while (nextUrl.isNotEmpty && !visited.contains(nextUrl)) {
          // legado：下一页与目录中的"下一章"同一地址时停止（最后页的
          // "下一页"元素常指向下一章），基址固定为首页响应地址。
          if (nextChapterUrl != null && nextChapterUrl.isNotEmpty) {
            final absNext = AnalyzeRule.absoluteUrl(firstBaseUrl, nextUrl);
            final absChapter =
                AnalyzeRule.absoluteUrl(firstBaseUrl, nextChapterUrl);
            if (absNext == absChapter) break;
          }
          visited.add(nextUrl);

          final pageAnalyze = AnalyzeUrl(
            url: nextUrl,
            baseUrl: source.bookSourceUrl,
            source: source,
            ruleData: book,
            // 同并发分支：legado 后续正文页不带 chapter。
          );
          final pageBody = await pageAnalyze.getStrResponse();
          // legado `BookContent`：`res.body?.let { … }`——只有 **null** 视为
          // 响应缺失；空串照常进入页解析并继续提取下一页（旧实现对空页直接
          // break，正文被静默截断，与基准相反）。
          final pageNextRaw = <String>[];
          final pageContent = BookContent.analyzeContent(
            bookSource: source,
            book: book,
            bookChapter: chapter,
            baseUrl: nextUrl,
            // legado 串行正文分页：redirectUrl 取响应最终地址（res.url）。
            redirectUrl: pageAnalyze.lastFinalUrl ?? pageAnalyze.url,
            body: pageBody,
            nextChapterUrl: nextChapterUrl,
            mediaSource: mediaSource,
            processTitle: false,
            deferChapterPostProcess: true,
            nextUrlsOut: pageNextRaw,
          );
          blocks.addAll(pageContent);
          final pageNext = _filterNextContentUrls(pageNextRaw, nextUrl);
          nextUrl = pageNext.isNotEmpty ? pageNext.first : '';
        }
      }
    }

    // legado BookContent 外层：全部页拼接后执行 subContent（附加正文/音频
    // 歌词）、title 规则与整章 replaceRegex（一次）。
    final assembly = await BookContent.assembleChapter(
      bookSource: source,
      book: book,
      bookChapter: chapter,
      firstBody: firstBody,
      baseUrl: baseUrl,
      redirectUrl: firstBaseUrl,
      blocks: blocks,
      mediaSource: mediaSource,
      nextChapterUrl: nextChapterUrl,
    );
    final finalized = assembly.blocks;
    // legado BookContent：`if (!bookChapter.isVolume && contentStr.isBlank())`
    // 才抛 ContentEmptyException——卷章（isVolume）允许正文为空，不返回错误
    //（§195 R74-02）。卷章 tag 为空的短路分支在 getContent 开头已处理。
    if (!chapter.isVolume && finalized.isEmpty) {
      return BookContentResult(
        content: '',
        title: assembly.title,
        error: firstBody.isEmpty ? '正文为空' : '解析失败',
      );
    }

    return BookContentResult(
      content: _blocksToCompatText(finalized),
      blocks: finalized,
      title: assembly.title,
      lyric: assembly.lyric,
    );
  }

  /// 兼容字段 `BookContentResult.content` 的纯文本拼接：按块顺序把文本段与
  /// 媒体直链以换行连接（legado 门面返回最终 content 字符串；NexHub 新链路
  /// 以 blocks 为主，但直接 API 消费方仍可能读 content）。
  static String _blocksToCompatText(List<NovelBlock> blocks) {
    final buf = StringBuffer();
    void add(String text) {
      if (text.isEmpty) return;
      if (buf.isNotEmpty) buf.write('\n');
      buf.write(text);
    }

    for (final block in blocks) {
      if (block is NovelTextBlock) {
        add(block.text);
      } else if (block is NovelImageBlock) {
        // 图片块按 legado 的 `<img src="url[,{...}]">` 形态还原：纯文本投影
        // 直接丢掉插图，会让只读 content 的消费方（导出/脚本回读）拿不到图。
        // 选项串与整章序列化同源（BookContent.imageParamOf）：优先 rawParam，
        // 其次按 clickScript/inline 重建，不丢失原样选项（§195 R74-04）。
        final src = block.url.replaceAll('"', '%22');
        add('<img src="$src${BookContent.imageParamOf(block)}">');
      } else if (block is NovelMediaBlock) {
        add(block.url);
      }
    }
    return buf.toString();
  }

  /// 过滤页级 `nextContentUrl` 的原始命中：空串、回退 baseUrl、非 http(s)
  /// 占位链接（javascript:void(0)/`#` 等）与重复项剔除，保持声明顺序。
  /// 规则求值本身在 [BookContent.analyzeContent] 的页级 AnalyzeRule 上完成。
  static List<String> _filterNextContentUrls(List<String> raw, String baseUrl) {
    final out = <String>[];
    for (final u in raw) {
      final t = u.trim();
      if (t.isEmpty || t == baseUrl) continue;
      final lower = t.toLowerCase();
      if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
        continue;
      }
      if (!out.contains(t)) out.add(t);
    }
    return out;
  }

  /// 有界并发池：对 [urls] 并发执行 [task]，结果**按输入顺序**返回；
  /// 单项抛错对应位为 null，不影响其他项（[propagateErrors] 为 true 时
  /// 改为对齐 legado mapAsync：**首个失败后停止派发**新任务，已发出的
  /// 请求等其自然结束（Dart 侧没有可取消的请求句柄），最后按输入顺序
  /// 重抛首个异常）。[limit] 为最大并发数。
  ///
  /// 静态纯调度逻辑（网络经 [task] 注入），便于单测保序性与并发上限。
  static Future<List<T?>> mapOrderedPool<T>(
    List<String> urls,
    int limit,
    Future<T> Function(String url) task, {
    bool propagateErrors = false,
    void Function(int index, T value)? onResult,
  }) async {
    final results = List<T?>.filled(urls.length, null);
    if (urls.isEmpty) return results;
    final errors = List<Object?>.filled(urls.length, null);
    final done = List<bool>.filled(urls.length, false);
    var cursor = 0;
    var failed = false;
    var nextDeliver = 0;
    // 按输入顺序释放已完成结果：i 完成后，只有它之前的都完成才能交付。
    // 这样调用方的 onResult 副作用（并发目录 appendBatch/onBatch）顺序
    // 等于声明顺序，不会因慢页被后面的快页插队（审计 §128.3.1）。
    void flushOrdered() {
      while (nextDeliver < urls.length && done[nextDeliver]) {
        final idx = nextDeliver;
        final value = results[idx] as T;
        nextDeliver++;
        onResult?.call(idx, value);
      }
    }

    Future<void> worker() async {
      while (cursor < urls.length) {
        // legado mapAsync：任一页抛错会取消整条 flow（未开始的任务不再
        // 派发）。旧实现照常把剩余页全部发出去，失败时多打一批请求。
        if (propagateErrors && failed) return;
        final i = cursor++;
        try {
          results[i] = await task(urls[i]);
          done[i] = true;
          flushOrdered();
        } on Object catch (e) {
          errors[i] = e;
          failed = true;
        }
      }
    }

    final workerCount =
        limit < 1 ? 1 : (limit > urls.length ? urls.length : limit);
    await Future.wait(
      <Future<void>>[for (var w = 0; w < workerCount; w++) worker()],
    );
    if (propagateErrors) {
      for (final e in errors) {
        if (e != null) throw e;
      }
    }
    return results;
  }

  /// 并发分页线程数（legado DownloadCacheSettings.threadCount）。
  /// 设置读取失败（未初始化存储）时回退默认值。
  Future<int> _downloadThreadCount() async {
    try {
      final settings = await DownloadSettingsStore().load();
      return settings.threadCount;
    } on Object {
      return const DownloadSettings().threadCount;
    }
  }


  /// 兼容旧调用：从详情页取封面 URL。
  Future<String?> fetchCoverFromDetail({
    required XiaoshuoBookSource source,
    required String bookUrl,
  }) async {
    if (bookUrl.isEmpty || !bookUrl.startsWith('http')) return null;
    try {
      final book = await getBookInfo(source: source, bookUrl: bookUrl);
      final coverUrl = book.coverUrl;
      if (coverUrl != null && coverUrl.isNotEmpty) {
        return coverUrl;
      }
    } catch (_) {}
    return null;
  }
}
