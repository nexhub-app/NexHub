/// 章节正文解析：依据书源 `ruleContent` 解析章节正文，支持规则替换、
/// fallback 选择器探测、广告清理与 HTML 标签剥离。
library;

import 'package:html/parser.dart' as html_parser;

import 'package:meta/meta.dart';

import '../../../core/models/novel_block.dart';
import '../../../core/utils/app_log.dart';
import '../analyze/analyze_rule.dart';
import '../analyze/analyze_url.dart';
import '../analyze/regex_compat.dart';
import '../model/book_source.dart';
import '../model/rule_content.dart';
import '../model/xiaoshuo_book.dart';
import '../model/xiaoshuo_book_chapter.dart';

/// 整章装配结果（legado `BookContent.getContentAwait` 的外层产物）。
class ChapterAssembly {
  const ChapterAssembly({required this.blocks, this.title, this.lyric});

  final List<NovelBlock> blocks;

  /// `ruleContent.title` 生效后的章节名（未声明/未命中为 null）。
  final String? title;

  /// 音频源 `subContent` 写入的歌词（无则 null）。
  final String? lyric;
}

/// 原始 HTML 里一张插图的地址与 URL 选项。
class _ImageUrlOptions {
  const _ImageUrlOptions({
    required this.url,
    this.click,
    this.inline = false,
  });

  final String url;
  final String? click;
  final bool inline;
}

class BookContent {
  // 预编译正则
  // legado HtmlFormatter.wrapHtmlRegex：这些块级标签一律视为段落边界。
  static final _wrapHtmlRegex =
      RegExp(r'</?(?:div|p|br|hr|h\d|article|dd|dl)[^>]*>',
          caseSensitive: false);
  static final _htmlTagRegex = RegExp(r'<[^>]*>');
  // CSS flex `order` 乱序反爬检测：匹配带 style="...order:N..." 的 <p> 段落。
  static final _cssOrderPRegex = RegExp(
    r'<p[^>]*\bstyle="[^"]*\border:\s*(\d+)[^"]*"[^>]*>([\s\S]*?)</p>',
    caseSensitive: false,
  );
  static final _crlfRegex = RegExp(r'\r\n');
  static final _crRegex = RegExp(r'\r');

  // 内容选择器列表（静态常量）
  static const _contentSelectors = [
    '#content', '.chapter-content', '.read-content', '#chaptercontent',
    '.novel-content', '.content', '#BookText', '#booktext',
    '.text-content', '#content-body', '.book-content', '.article-content',
    '#chapter-content', '.chapter_text', '#txt', '.readtext',
    '.bookreadercontent', '#BookContent', '.BookContent',
    '.content-body', '#readcontent', '.nr_nr', '#nr1',
    '.readcontent', '#content_1', '#content_2', '#content1',
    '.chaptercontent', '.novelcontent', '#novelcontent',
    '.read_content', '#read_content', '.book_content',
    '#book_content', '.article-content', '#article-content',
    '.article_content', '.chapter_content', '#chapter_content',
    '.chaptertext', '#txtcontent', '.txt-content', '#txt-content',
    '.read-content', '#read-content', '.readcontent',
    '#readcontent', '.text-content', '#text-content',
    '.booktext', '#booktext', '.book-text', '#book-text',
    '.bookreader-content', '#bookreader-content',
    '.article', '#article', '.post-content', '#post-content',
    '.entry-content', '#entry-content', '.story-content',
    '#story-content', '.novel-content', '#novel-content',
    '.chapterbody', '#chapterbody', '.text-body', '#text-body',
    'div[id*="content"]', 'div[class*="content"]',
    'div[id*="Content"]', 'div[class*="Content"]',
    'div[id*="chapter"]', 'div[class*="chapter"]',
    'div[id*="Chapter"]', 'div[class*="Chapter"]',
    'div[id*="text"]', 'div[class*="text"]',
    'div[id*="Text"]', 'div[class*="Text"]',
    'div[id*="read"]', 'div[class*="read"]',
    'div[id*="Read"]', 'div[class*="Read"]',
    'div[id*="novel"]', 'div[class*="novel"]',
    'div[id*="book"]', 'div[class*="book"]',
    'main', 'article', 'section',
    '.main-content', '#main-content',
    '.page-content', '#page-content',
    '.post', '.entry', '.single-post',
  ];

  // 广告清理选择器
  static const _adSelectors = [
    'script', 'style', 'ins', 'iframe',
    '.ad', '.ads', '.adv', '.advert',
    '[id*="ad"]', '[class*="ad"]',
  ];

  // 合并后的广告选择器（预编译，单次 DOM 遍历使用）
  static final _adSelectorCombined = _adSelectors.join(',');

  // 跳过模式（预编译）
  static final _skipPatterns = [
    RegExp(r'^(首页|主页|书库|书架|排行|榜单|分类|搜索|登录|注册)'),
    RegExp(r'^(返回|回到顶部|返回顶部)'),
    RegExp(r'^(广告|推广|点击|注册|下载|APP|微信|QQ)'),
    RegExp(r'^(Copyright|ICP|备案)'),
    RegExp(r'^\d+$'),
    RegExp(r'^(>>|<<|>|<|下一页|上一页|更多)$'),
  ];

  // 广告关键词
  static const _adKeywords = [
    '广告', '推广', '点击', '注册', '登录', '充值',
    '微信', 'QQ', '群', '公众号', '小程序',
    '兴趣部', '全本小说', '免费阅读', '最新章节',
  ];

  // 整行广告关键词（仅用于"短行"匹配，避免误删正文中含常见词如"点击/微信"的段落）。
  static const int _adLineMaxLength = 40;
  static const List<String> _adLineKeywords = <String>[
    '广告', '推广', '充值', '兴趣部', '全本小说',
    '免费阅读', '最新章节', '请收藏', '手机阅读', '下载APP',
    '全文阅读', '笔趣阁', 'app下载', '安卓版',
  ];

  // 内容 fallback 选择器：当书源规则未命中或结果为空时尝试
  static const _fallbackSelectors = [
    '#content',
    '.chapter-content',
    '.read-content',
    '#chaptercontent',
    '.novel-content',
    '.content',
    '#BookText',
    '#booktext',
    '.text-content',
    '#content-body',
    '.book-content',
    '.article-content',
    '#chapter-content',
    '#readcontent',
    '.readcontent',
    '#txt',
    '.txt-content',
    '#txt-content',
    '.post-content',
    '#post-content',
    '.entry-content',
    '#entry-content',
    'article',
    'main',
  ];

  static List<NovelBlock> analyzeContent({
    required XiaoshuoBookSource bookSource,
    required XiaoshuoBook book,
    required XiaoshuoBookChapter bookChapter,
    required String baseUrl,
    required String? redirectUrl,
    required String body,
    String? nextChapterUrl,
    bool mediaSource = false,
    bool processTitle = true,
    bool deferChapterPostProcess = false,
    List<String>? nextUrlsOut,
  }) {
    // legado WebBook.getContent：一级目录（卷章，URL 为标题占位）不解析正文
    // 规则，直接返回 `tag ?: ""`；阅读器调用方已过滤卷章，此处兜底避免误抓取。
    if (bookChapter.isVolume && bookChapter.url.startsWith(bookChapter.title)) {
      final tag = bookChapter.tag ?? '';
      return tag.isEmpty
          ? const <NovelBlock>[]
          : <NovelBlock>[NovelTextBlock(tag)];
    }

    final contentRule = bookSource.getContentRule();
    final analyzeRule = AnalyzeRule(book: book, chapter: bookChapter)
      ..setContent(body, baseUrl)
      ..setBaseUrl(baseUrl)
      ..setRedirectUrl(redirectUrl ?? baseUrl)
      ..setNextChapterUrl(nextChapterUrl);

    String content = '';

    final watch = Stopwatch()..start();
    if (contentRule.content != null && contentRule.content!.isNotEmpty) {
      content = _getContent(analyzeRule, contentRule.content!);
    }
    AppLog.instance.i('[书源正文] 规则求值 源=${bookSource.bookSourceName} '
        '输入=${body.length} 输出=${content.length} '
        '耗时=${watch.elapsedMilliseconds}ms');

    // 正文规则提取结果日志：空结果 → 规则未命中 / JS 失败（真机排查关键）。
    if (content.trim().isEmpty) {
      AppLog.instance.w('[书源正文] 规则提取为空: 源=${bookSource.bookSourceName} '
          'url=$redirectUrl content规则=${contentRule.content ?? '(空)'}');
    } else {
      AppLog.instance.d('[书源正文] 规则命中: 源=${bookSource.bookSourceName} '
          '${content.length}字符 url=$redirectUrl');
    }

    // legado `analyzeContent`：下一页链接在**同一个页级 AnalyzeRule** 上、
    // 正文求值之后取（脚本共享同一份顶层状态与 @put 变量）；异常原样传播，
    // 由调用方把本章判失败，而不是当作「没有下一页」静默截断。
    // 旧实现在外层另建 AnalyzeRule 求值并吞掉异常，脚本共享状态与失败
    // 可见性都与基准不同。
    if (nextUrlsOut != null) {
      final nextRule = contentRule.nextContentUrl ?? '';
      if (nextRule.isNotEmpty) {
        nextUrlsOut.addAll(analyzeRule.getStringList(nextRule, isUrl: true));
      }
    }

    if (processTitle) applyChapterTitle(analyzeRule, contentRule, bookChapter);

    // 音/视频源（legado bookSourceType=1/4，BookContent.analyzeContent 同款
    // 分支）：正文即媒体直链或 DASH/MPD 清单文本，不做 fallback 选择器、
    // HTML 剥离与分块（MPD 的 XML 会被当标签删光 → 播放器拿不到地址）。
    if (mediaSource) {
      if (!deferChapterPostProcess &&
          contentRule.replaceRegex != null &&
          contentRule.replaceRegex!.isNotEmpty) {
        content = content.split('\n').map((line) => line.trim()).join('\n');
        content = applyReplaceRules(content, contentRule.replaceRegex!,
            analyzeRule: analyzeRule);
      }
      final mediaText = content.trim();
      return mediaText.isEmpty
          ? const <NovelBlock>[]
          : <NovelBlock>[NovelTextBlock(mediaText)];
    }

    // 如果 primary selector 未命中或结果为空，尝试 fallback selector 列表
    if (content.trim().isEmpty) {
      content = _tryFallbackSelectors(analyzeRule);
    }

    if (content.trim().isEmpty) {
      content = _extractGenericContent(body);
    }

    // 通用反爬：还原 CSS flex `order` 乱序段落（详见 _reorderCssOrderParagraphs）。
    // 必须在 HTML 剥离(_formatContent)之前，此时 content 仍含 <p style="order:N"> 标签。
    content = _reorderCssOrderParagraphs(content);

    // legado HtmlFormatter.wrapHtmlRegex：块级标签先规整成换行，使 line-anchored
    // 的 replaceRegex 能按行匹配导航/广告文本，表现与 @textNodes 抽取后的
    // 纯文本一致（笔趣阁多页一致性修复）。
    // 必须在 _reorderCssOrderParagraphs 之后，避免破坏 order 乱序还原所需的 <p> 标签。
    if (content.contains('<')) {
      content = content.replaceAll(_wrapHtmlRegex, '\n');
    }

    // legado 的 replaceRegex 在整章（全部页拼接）之后只跑一次，输入是
    // `HtmlFormatter.formatKeepImg` 的输出（标签已剥、实体已解、`<img>`
    // 已绝对化），**不是**原始 HTML。旧实现单页入口直接把原始 HTML 喂给
    // 替换规则，两条入口的替换命中面不同；现在统一走 [finalizeChapter]。
    final Map<String, _ImageUrlOptions> rawImageOptions =
        _collectRawOptions(body, baseUrl, redirectUrl ?? baseUrl);
    var blocks = _formatToBlocks(
      content,
      baseUrl,
      redirectUrl ?? baseUrl,
      rawOptions: rawImageOptions,
    );

    if (!deferChapterPostProcess) {
      // 单页入口（渲染回灌等）：先分块再整章后处理（替换 → 广告行过滤 →
      // 缩进），与 web_book 的整章入口同一实现。
      watch.reset();
      blocks = finalizeChapter(
        blocks: blocks,
        contentRule: contentRule,
        analyzeRule: analyzeRule,
        mediaSource: false,
      );
      if (watch.elapsedMilliseconds >= 500) {
        final int replacedChars = blocks
            .whereType<NovelTextBlock>()
            .fold<int>(0, (sum, b) => sum + b.text.length);
        AppLog.instance.i('[书源正文] 替换规则 源=${bookSource.bookSourceName} '
            '长度=$replacedChars 耗时=${watch.elapsedMilliseconds}ms');
      }
    }

    // legado ruleContent.imageDecode 是「图片 bytes 二次解密 js」（见
    // ImageUtils.decode 非封面分支），在图片下载层执行（ShuyuanImageDecoder），
    // 解析阶段不得把它当 URL 改写器使用。
    // legado ruleContent.imageStyle：把图片 CSS 样式（如 max-width:100%）绑到
    // 插图块，供渲染层按样式约束显示。仅源声明时生效，缺省不影响任何源。
    if (contentRule.imageStyle != null && contentRule.imageStyle!.isNotEmpty) {
      final style = contentRule.imageStyle!;
      blocks = blocks.map((b) => b is NovelImageBlock
          ? NovelImageBlock(
              b.url,
              source: b.source,
              style: style,
              // 审计 TC17：按 URL 重建块时必须带回原块元数据，否则源声明的
              // imageStyle 一开，内嵌可点击图标（clickScript）与行内标记
              // （inline）就被抹掉，退化成普通插图。
              clickScript: b.clickScript,
              inline: b.inline,
            )
          : b).toList();
    }

    return blocks;
  }

  static final RegExp _chapterImgRegex =
      RegExp(r'^(.*)((?:data|https?):[\s\S]+)$');

  /// legado BookContent 外层标题规则：在页拼接后求值一次；命中
  /// `图片地址` 尾巴时剥离为章节名（图片部分存入章节
  /// [XiaoshuoBookChapter.reviewImg]，对齐 legado 字段名）。
  ///
  /// 返回实际生效的章节名（未声明规则 / 未命中 / 结果为空返回 null），
  /// 供 `BookContentResult.title` 透传到阅读器。
  static String? applyChapterTitle(
    AnalyzeRule analyzeRule,
    ContentRule contentRule,
    XiaoshuoBookChapter bookChapter,
  ) {
    final titleRule = contentRule.title;
    if (titleRule == null || titleRule.isEmpty) return null;
    try {
      var title = analyzeRule.getString(titleRule);
      if (title.isEmpty) return null;
      final match = _chapterImgRegex.firstMatch(title);
      if (match != null) {
        final beforeImg = match.group(1) ?? '';
        title = beforeImg.isNotEmpty ? beforeImg : bookChapter.title;
        // legado BookContent：图片尾巴写入章节 reviewImg，
        // 供后续展示段评图标。
        final img = match.group(2) ?? '';
        if (img.isNotEmpty) bookChapter.reviewImg = img;
      }
      if (title.isEmpty) return null;
      bookChapter.title = title;
      // legado BookContent：改名同时清 titleMD5，否则旧哈希继续用于章节
      // 文件名/段评寻址，正文标题与缓存键错位。
      bookChapter.titleMD5 = null;
      return title;
    } catch (_) {
      return null;
    }
  }

  /// 附加正文（subContent）提取：只做 HTML 分块，不做
  /// replaceRegex/去广告/缩进——与正文页一起交给 [finalizeChapter] 整章后处理
  ///（广告行须在整章替换之后过滤）。
  static List<NovelBlock> extractAppendedBlocks({
    required String content,
    required String baseUrl,
    required String redirectUrl,
  }) {
    return _formatToBlocks(content, baseUrl, redirectUrl);
  }

  static final RegExp _inlineImgTagRegex = RegExp(
    r'''<img[^>]*\ssrc\s*=\s*["']([^"']+)["'][^>]*>''',
    caseSensitive: false,
  );

  /// 整章后处理（对齐 legado BookContent 外层：全部页拼接后只跑一次
  /// replaceRegex，再统一缩进）。
  ///
  /// 非媒体源：图片块以内联 `<img src>` 参与整章串联，替换后的行若独占
  /// 一个图片标记则还原为图片块；其余内容保持字面文本（replaceRegex 注入
  /// 的标签不再二次剥除，与 legado 对字符串后处理的语义一致）。
  /// 媒体源：正文即直链/清单，合并文本后只跑一次替换。
  static List<NovelBlock> finalizeChapter({
    required List<NovelBlock> blocks,
    required ContentRule contentRule,
    required AnalyzeRule analyzeRule,
    required bool mediaSource,
  }) {
    if (blocks.isEmpty) return blocks;
    final replaceRule = contentRule.replaceRegex;
    final hasReplace = replaceRule != null && replaceRule.isNotEmpty;

    if (mediaSource) {
      var text =
          blocks.whereType<NovelTextBlock>().map((b) => b.text).join('\n');
      if (hasReplace) {
        text = text.split('\n').map((line) => line.trim()).join('\n');
        text = applyReplaceRules(text, replaceRule, analyzeRule: analyzeRule);
      }
      text = text.trim();
      return text.isEmpty
          ? const <NovelBlock>[]
          : <NovelBlock>[NovelTextBlock(text)];
    }

    // 同 URL 的多张图（漫画重复页、同图标多次出现）必须按**出现顺序**各自
    // 保留自己的选项身份，不能用 Map 压成一份。
    final imageQueues = <String, List<NovelImageBlock>>{};
    final lines = <String>[];
    for (final block in blocks) {
      if (block is NovelTextBlock) {
        lines.add(block.text);
      } else if (block is NovelImageBlock) {
        (imageQueues[block.url] ??= <NovelImageBlock>[]).add(block);
        lines.add('<img src="${block.url}">');
      }
    }
    var text = lines.join('\n');
    if (hasReplace) {
      text = text.split('\n').map((line) => line.trim()).join('\n');
      text = applyReplaceRules(text, replaceRule, analyzeRule: analyzeRule);
    }

    // 还原时按 URL 依次取用队列里的下一份（顺序即原文出现顺序）。
    final imageCursor = <String, int>{};
    NovelImageBlock nextImage(String url) {
      final queue = imageQueues[url];
      if (queue == null || queue.isEmpty) return NovelImageBlock(url);
      final slot = imageCursor[url] ?? 0;
      imageCursor[url] = slot + 1;
      return queue[slot < queue.length ? slot : queue.length - 1];
    }

    final out = <NovelBlock>[];
    for (final line in text.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        // legado 外层替换后按行统一 `"　　$it"`，空行也保留缩进占位
        // （行内残留空白原样保留在缩进之后）。
        if (hasReplace) out.add(NovelTextBlock('　　$line'));
        continue;
      }
      if (!trimmed.contains('<img')) {
        if (_isAdLine(trimmed)) {
          // 广告行在整章替换之后过滤：替换规则改写后的行按新文本判定
          //（对齐 legado 顺序：拼接 → 逐行 trim → 替换 → 清洗 → 缩进）。
          continue;
        }
        out.add(NovelTextBlock(hasReplace ? '　　$line' : line));
        continue;
      }
      // 行内含图片：按**出现位置**拆成文本/图片段，不再要求 `<img>` 独占
      // 整行（legado 对字符串后处理的图块恢复不依赖整行形态，行内图标
      // 夹在文字中时不能退化成字面标签文本）。
      var cursor = 0;
      var firstSegment = true;
      for (final m in _inlineImgTagRegex.allMatches(trimmed)) {
        final before = trimmed.substring(cursor, m.start);
        if (before.trim().isNotEmpty) {
          out.add(NovelTextBlock(
              hasReplace && firstSegment ? '　　$before' : before));
          firstSegment = false;
        }
        out.add(nextImage(m.group(1)!));
        cursor = m.end;
      }
      final tail = trimmed.substring(cursor);
      if (tail.trim().isNotEmpty) {
        out.add(NovelTextBlock(hasReplace && firstSegment ? '　　$tail' : tail));
      }
    }
    if (out.isEmpty) return const <NovelBlock>[];
    return hasReplace ? out : _applyIndentBlocks(out);
  }

  /// 整章装配（legado `BookContent.getContentAwait` 外层，逐页解析**之后**
  /// 只跑一次）：subContent 附加正文/歌词 → `ruleContent.title` →
  /// 整章 replaceRegex + 缩进。
  ///
  /// 直连链路（[WebBook.getContent]）与 WebView 渲染回灌链路
  /// （`ShuyuanNovelResolver.resolveRenderedHtml` 的 content/video 分支）共用
  /// 同一实现：旧实现只在直连链路执行 subContent，回灌链路拿到的正文缺
  /// 「展开全文/分页正文」追加段，两条入口行为不一致。
  static Future<ChapterAssembly> assembleChapter({
    required XiaoshuoBookSource bookSource,
    required XiaoshuoBook book,
    required XiaoshuoBookChapter bookChapter,
    required String firstBody,
    required String baseUrl,
    required String redirectUrl,
    required List<NovelBlock> blocks,
    required bool mediaSource,
    String? nextChapterUrl,
  }) async {
    final contentRule = bookSource.getContentRule();
    // legado BookContent 外层：subContent/title 都以首页响应为求值内容。
    final postRule = AnalyzeRule(book: book, chapter: bookChapter)
      ..setContent(firstBody, baseUrl)
      ..setBaseUrl(baseUrl)
      ..setRedirectUrl(redirectUrl)
      ..setNextChapterUrl(nextChapterUrl);
    final subRule = contentRule.subContent;
    if (subRule != null && subRule.isNotEmpty) {
      // legado 无 try/catch：subContent 规则异常直接令整章失败。
      var subContent = postRule.getString(subRule, unescape: false).trim();
      if (subContent.toLowerCase().startsWith('http')) {
        final subAnalyze = AnalyzeUrl(
          url: subContent,
          baseUrl: redirectUrl,
          source: bookSource,
          ruleData: book,
          chapter: bookChapter,
        );
        subContent = await subAnalyze.getStrResponse();
      }
      if (subContent.isNotEmpty) {
        // 判据走 BookType 位语义（兼容本应用 0..4 编号），组合类型（text|audio）
        // 两边都要执行；只有书对象类型未定（type 0）时才用书源类型兜底。
        if (book.isOnLineTxtBook ||
            (book.type == 0 &&
                bookSource.bookSourceType == 0 &&
                !book.isLocalBook)) {
          blocks.addAll(extractAppendedBlocks(
            content: subContent,
            baseUrl: baseUrl,
            redirectUrl: redirectUrl,
          ));
        }
        if (book.isAudioBook ||
            (book.type == 0 && bookSource.bookSourceType == 1)) {
          bookChapter.putVariable('lyric', subContent);
        }
      }
    }
    final appliedTitle = applyChapterTitle(postRule, contentRule, bookChapter);
    final finalized = finalizeChapter(
      blocks: blocks,
      contentRule: contentRule,
      analyzeRule: postRule,
      mediaSource: mediaSource,
    );
    final lyric = bookChapter.getVariable('lyric').trim();
    return ChapterAssembly(
      blocks: finalized,
      title: appliedTitle,
      lyric: lyric.isEmpty ? null : lyric,
    );
  }

  static String _getContent(AnalyzeRule analyzeRule, String contentRule) {
    try {
      return analyzeRule.getString(contentRule, unescape: false);
    } catch (_) {
      return '';
    }
  }

  /// fallback selector 探测
  static String _tryFallbackSelectors(AnalyzeRule analyzeRule) {
    for (final selector in _fallbackSelectors) {
      try {
        final value = analyzeRule.getString(selector, unescape: false);
        if (value.trim().isNotEmpty) {
          return value;
        }
      } catch (_) {}
    }
    return '';
  }

  /// 单行广告判定：跳过导航/版权等整行模式，短行再匹配广告关键词。
  /// 供块级清洗与整章替换后的逐行过滤共用（两处判定必须一致）。
  static bool _isAdLine(String trimmed) {
    for (final pattern in _skipPatterns) {
      if (pattern.hasMatch(trimmed)) return true;
    }
    // 仅对"短行"做广告关键词匹配，避免正文中出现"点击/微信"等常见词被整段误删。
    if (trimmed.length <= _adLineMaxLength) {
      for (final keyword in _adLineKeywords) {
        if (trimmed.contains(keyword)) return true;
      }
    }
    return false;
  }

  /// 段落缩进（幂等）：仅作用于文本块，插图块原样保留。
  ///
  /// 先去掉行首已有的全角/半角缩进，再统一加一个全角空格，避免源 HTML
  /// 已带首行缩进时与引擎缩进叠加（笔趣阁 #nr1@html 多页一致性修复）。
  static List<NovelBlock> _applyIndentBlocks(List<NovelBlock> blocks) {
    return [
      for (final b in blocks)
        if (b is NovelImageBlock)
          b
        else if (b is NovelTextBlock)
          NovelTextBlock(_indentParagraph(b.text))
        else
          b,
    ];
  }

  /// 幂等加首行缩进：去掉行首已有缩进后统一加一个全角空格。
  static String _indentParagraph(String text) {
    final stripped = text.replaceFirst(RegExp(r'^[　\s\t]+'), '');
    return '　　$stripped';
  }

  /// 还原 CSS flex `order` 乱序反爬。
  ///
  /// 部分站点（如 PTCMS 系）把正文 `<p>` 在 HTML 源码中打乱顺序，再给每个
  /// 段落设 `style="order:N"`，容器用 `display:flex;flex-direction:column`，
  /// 让浏览器在**视觉上**按 order 升序重排。直接抽取文本会得到乱序正文。
  ///
  /// 本方法是**通用能力**：仅当检测到 3 个以上带 `order:N` 的 `<p>` 段落时
  /// 才触发，按 order 升序重排后重新拼成 `<p>...</p>`，交给 [_formatContent]
  /// 继续剥离标签。对不含该模式的普通站点零副作用（直接原样返回）。
  /// 不依赖任何具体站点/域名，符合"源即插件、引擎只做通用处理"的架构。
  static String _reorderCssOrderParagraphs(String htmlContent) {
    if (htmlContent.isEmpty || !htmlContent.contains('order:')) {
      return htmlContent;
    }
    final matches = _cssOrderPRegex.allMatches(htmlContent).toList();
    if (matches.length < 3) return htmlContent; // 未命中乱序模式，原样返回
    final items = <MapEntry<int, String>>[];
    for (final m in matches) {
      final order = int.tryParse(m.group(1) ?? '');
      if (order == null) continue;
      items.add(MapEntry(order, m.group(2) ?? ''));
    }
    if (items.length < 3) return htmlContent;
    items.sort((a, b) => a.key.compareTo(b.key));
    return items.map((e) => '<p>${e.value}</p>').join('\n');
  }

  /// HTML → 图文块：剥离标签得到文本段，同时把 `<img>` 提取为插图块。
  ///
  /// 逐块（按 <br>/<p> 边界切分）处理：每块先提取内部插图（src / data-src /
  /// data-original 懒加载，拼 baseUrl 绝对化），再文本化（剥离标签 + 解码实体
  /// + 规整空白）。插图块追加在所属文本段之后，保留图文混排位置。
  /// 此前 _formatContent 用 [_htmlTagRegex] 把 <img> 连同所有标签一起删除，插图
  /// 永远丢失 —— 这是"小说阅读器看不到插图"的根因。
  static List<NovelBlock> _formatToBlocks(
    String content,
    String baseUrl,
    String redirectUrl, {
    Map<String, _ImageUrlOptions> rawOptions = const <String, _ImageUrlOptions>{},
  }) {
    if (content.isEmpty) return const [];

    // 块级标签边界规整成换行（legado HtmlFormatter 的段落切分口径）。
    content = content.replaceAll(_wrapHtmlRegex, '\n');

    final rawLines = content.split('\n');
    final blocks = <NovelBlock>[];
    for (final rawLine in rawLines) {
      // 按 `<img>` 在行内的出现位置**顺序**产出文本段与插图块：
      // legado 以字符串保留 `<img>` 的原位置，这里若先追加整行文本再统一
      // 追加图片，`<img>文字` 会变成「文字→图片」，图文顺序被改。
      var cursor = 0;
      for (final match in _formatImagePattern.allMatches(rawLine)) {
        if (match.start > cursor) {
          _appendTextBlock(blocks, rawLine.substring(cursor, match.start));
        }
        final img = _imageBlockFromMatch(match, baseUrl, redirectUrl,
            rawOptions: rawOptions);
        if (img != null) blocks.add(img);
        cursor = match.end;
      }
      if (cursor < rawLine.length) {
        _appendTextBlock(blocks, rawLine.substring(cursor));
      }
    }
    return blocks;
  }

  /// 文本段入块：剥离标签 + 解码实体，行内空白保持原样（legado 只折叠
  /// 换行两侧的空白，不压缩行内连续空格）。
  static void _appendTextBlock(List<NovelBlock> blocks, String raw) {
    var text = raw.replaceAll(_htmlTagRegex, '');
    text = _decodeEntities(text);
    text = text
        .replaceAll(_crlfRegex, '\n')
        .replaceAll(_crRegex, '\n')
        .trim();
    if (text.isNotEmpty) {
      blocks.add(NovelTextBlock(text));
    }
  }

  /// legado `HtmlFormatter.formatImagePattern` 的逐字移植，三档按序：
  /// 1. `src` 含 `{...}`（URL 选项 JSON 内部带引号，普通属性正则会被截断）；
  /// 2. `data-src|src`（懒加载约定，贪婪前缀使后出现的属性优先）；
  /// 3. 任意 `data-*`。
  /// 用最终页 URL（redirectUrl）解析相对路径，避免拼到错误域名。
  static final RegExp _formatImagePattern = RegExp(
    '<img[^>]*\\ssrc\\s*=\\s*[\'"]([^\'"{}>]*\\{(?:[^{}]|\\{[^}>]+\\})+\\})[\'"][^>]*>'
    '|<img[^>]*\\s(?:data-src|src)\\s*=\\s*[\'"]([^\'">]+)[\'"][^>]*>'
    '|<img[^>]*\\sdata-[^=>]*=\\s*[\'"]([^\'">]*)[\'"][^>]*>',
    caseSensitive: false,
  );

  /// 插图抽取结果：纯地址 + URL 尾部选项（legado `<img src="url,{...}">`）。
  ///
  /// 选项串必须**剥离**：带 `,{"style":...}` 的地址直接当图片下载会 404 /
  /// 解码失败（源里常见的段评气泡图标就是这种形态，表现为正文裂图）。
  /// 单个 `<img>` 命中 → 插图块（选项串剥离、相对地址绝对化、占位图过滤）。
  static NovelImageBlock? _imageBlockFromMatch(
    RegExpMatch m,
    String baseUrl,
    String redirectUrl, {
    Map<String, _ImageUrlOptions> rawOptions = const <String, _ImageUrlOptions>{},
  }) {
    final src = m.group(1) ?? m.group(2) ?? m.group(3) ?? '';
    if (src.isEmpty) return null;
    // legado formatKeepImg 之后整段执行 unescapeHtml4，图片地址中的
    // `&amp;` 等实体会还原；图块提前抽取，这里补同一次解码。
    var rawSrc = AnalyzeRule.unescapeHtml(src);
    String? click;
    var inline = false;
    final optMatch = _urlOptionPattern.firstMatch(rawSrc);
    if (optMatch != null) {
      final option =
          AnalyzeUrl.parseJsonLenient(rawSrc.substring(optMatch.start + 1));
      if (option != null) {
        rawSrc = rawSrc.substring(0, optMatch.start);
        final c = option['click'];
        if (c != null && c.toString().trim().isNotEmpty) {
          click = c.toString().trim();
        }
        final style = (option['style'] ?? '').toString().trim().toLowerCase();
        inline = style == 'text' || style == 'inline';
      }
    }
    var abs = _toAbsoluteUrl(rawSrc, baseUrl, redirectUrl);
    // DOM 往返（`@html` 规则）会把 `src` 里的选项 JSON 拆成多个属性：
    // `src="data:...,{"style":"TEXT",...}"` 经解析/再序列化后变成
    // `src="data:...,{" style":"text"...`（小写、插空格、丢引号）。
    // 因此选项统一从**原始响应**里扫出来按 URL 前缀回填。
    if (abs.isNotEmpty && rawOptions.isNotEmpty) {
      final match = _matchRawOptions(abs, rawOptions);
      if (match != null) {
        // 原始 HTML 的解析结果优先：DOM 往返后的选项是被拆坏的版本
        //（小写 + 插空格），只能用作兜底。
        abs = match.url;
        click = match.click ?? click;
        inline = match.inline;
      }
    }
    if (!_looksLikeImage(abs)) return null;
    // 联调日志（少量）：确认「源内嵌图标」是否被识别为行内可点击图标。
    if (click != null || abs.startsWith('data:image/svg')) {
      AppLog.instance.i('[正文图] 图标 inline=$inline click=${click != null} '
          'url=${abs.length > 40 ? '${abs.substring(0, 40)}…' : abs}');
    }
    return NovelImageBlock(abs, clickScript: click, inline: inline);
  }

  /// 原始 HTML 里的插图 URL 选项（按**绝对地址**建索引）。
  ///
  /// 必须在 DOM 往返之前扫：`@html` 规则会把 `src` 里的 JSON 选项拆坏。
  /// 键要先用与图块同一套 base/redirect 绝对化——原始 body 里的相对
  /// `src`（`/img/a.png`）与图块的绝对地址不匹配时，选项会整份丢失。
  static Map<String, _ImageUrlOptions> _collectRawOptions(
    String html,
    String baseUrl,
    String redirectUrl,
  ) {
    if (html.isEmpty || !html.contains(',{')) {
      return const <String, _ImageUrlOptions>{};
    }
    final out = <String, _ImageUrlOptions>{};
    for (final m in _formatImagePattern.allMatches(html)) {
      final src = m.group(1) ?? m.group(2) ?? m.group(3) ?? '';
      if (src.isEmpty) continue;
      final optMatch = _urlOptionPattern.firstMatch(src);
      if (optMatch == null) continue;
      final option =
          AnalyzeUrl.parseJsonLenient(src.substring(optMatch.start + 1));
      if (option == null) continue;
      final raw = AnalyzeRule.unescapeHtml(src.substring(0, optMatch.start));
      if (raw.isEmpty) continue;
      final url = _toAbsoluteUrl(raw, baseUrl, redirectUrl);
      if (url.isEmpty) continue;
      final c = option['click'];
      final style = (option['style'] ?? '').toString().trim().toLowerCase();
      out[url] = _ImageUrlOptions(
        url: url,
        click: (c != null && c.toString().trim().isNotEmpty)
            ? c.toString().trim()
            : null,
        inline: style == 'text' || style == 'inline',
      );
    }
    return out;
  }

  /// 用 DOM 里可能被拆坏的地址，去原始表里找最长前缀匹配。
  static _ImageUrlOptions? _matchRawOptions(
    String mangled,
    Map<String, _ImageUrlOptions> rawOptions,
  ) {
    _ImageUrlOptions? best;
    for (final e in rawOptions.entries) {
      if (mangled.startsWith(e.key) || e.key.startsWith(mangled)) {
        if (best == null || e.key.length > best.url.length) best = e.value;
      }
    }
    return best;
  }

  /// 插图地址尾部选项串起点（legado `AnalyzeUrl.paramPattern` 同款）。
  static final RegExp _urlOptionPattern = RegExp(r',\s*\{');

  /// 相对路径转绝对 URL：优先用最终页地址（redirectUrl），回退 baseUrl。
  /// 复用 [AnalyzeRule.absoluteUrl] 的 legado 语义（data:/javascript: 特判、
  /// URL 选项 `,{...}` 原样保留）。
  static String _toAbsoluteUrl(String src, String baseUrl, String redirectUrl) {
    final base = redirectUrl.isNotEmpty ? redirectUrl : baseUrl;
    return AnalyzeRule.absoluteUrl(base, src);
  }

  /// 过滤明显非插图的占位图（1px 透明图、loading 动画、spacer 等）。
  ///
  /// 与通用书源规范一致：保留所有非占位符的 URL（包括无扩展名 CDN 图床），
  /// 仅过滤明显是占位图/loading 图的 URL。此前要求扩展名（.jpg/.png 等），
  /// 导致无扩展名图床 URL 被误过滤，插图永远无法显示。
  static bool _looksLikeImage(String url) {
    if (url.startsWith('data:image')) return true;
    final lower = url.toLowerCase();
    if (lower.contains('1x1') ||
        lower.contains('loading') ||
        lower.contains('placeholder') ||
        lower.contains('spacer') ||
        lower.contains('pixel') ||
        lower.contains('blank')) {
      return false;
    }
    // 只要不是明显占位图就可以通过。不再要求 URL 含图片扩展名，
    // 兼容 CDN 图床的无扩展名 URL（如 https://cdn.example.com/image?id=123）。
    return true;
  }

  /// 解码 HTML 实体并对齐 legado `HtmlFormatter` 的空白归一：
  /// `(&nbsp;)+` → 单空格，`&ensp;/&emsp;` → 空格，
  /// `&thinsp;/&zwnj;/&zwj;` 与其 Unicode 形态删除；随后完整 HTML4
  /// 反转义（legado 正文在格式化后执行 `StringEscapeUtils.unescapeHtml4`）。
  static String _decodeEntities(String text) {
    if (!text.contains('&') &&
        !text.contains('\u00A0') &&
        !text.contains('\u2002') &&
        !text.contains('\u2003') &&
        !text.contains('\u2009') &&
        !text.contains('\u200C') &&
        !text.contains('\u200D')) {
      return text;
    }
    var out = text;
    if (out.contains('&')) {
      out = out
          .replaceAll(RegExp(r'(&nbsp;)+'), ' ')
          .replaceAll(RegExp(r'&ensp;|&emsp;'), ' ')
          .replaceAll(RegExp(r'&thinsp;|&zwnj;|&zwj;'), '');
    }
    return AnalyzeRule.unescapeHtml(out)
        .replaceAll('\u00A0', ' ')
        .replaceAll('\u2002', ' ')
        .replaceAll('\u2003', ' ')
        .replaceAll(RegExp('[\u2009\u200C\u200D]'), '');
  }

  static String _extractGenericContent(String body) {
    final document = html_parser.parse(body);

    // 一次性移除所有广告元素，避免重复操作
    _removeAdsFromDocument(document);

    String bestContent = '';
    double bestScore = 0.0;

    // 优先使用高质量选择器（前 20 个覆盖 90% 的场景）
    final prioritySelectors = _contentSelectors.take(20);

    for (final selector in prioritySelectors) {
      try {
        final el = document.querySelector(selector);
        if (el != null) {
          var text = el.text.trim();
          if (text.isNotEmpty) {
            final score = _calculateContentScoreFast(text);
            if (score > bestScore) {
              bestScore = score;
              bestContent = text;
              // 高质量内容立即返回，不继续遍历剩余 CSS 选择器
              if (bestScore >= 0.7) return bestContent;
            }
          }
        }
      } catch (_) {}
    }

    // 如果最佳内容质量不达标，尝试从 body 直接提取
    if (bestContent.isEmpty || bestScore < 0.2) {
      final bodyEl = document.querySelector('body');
      if (bodyEl != null) {
        var bodyText = _cleanBodyContent(bodyEl.text.trim());
        if (bodyText.length > bestContent.length) {
          bestContent = bodyText;
        }
      }
    }

    return bestContent;
  }

  /// DOM 广告移除
  static void _removeAdsFromDocument(dynamic document) {
    try {
      final ads = document.querySelectorAll(_adSelectorCombined);
      for (final ad in ads) {
        ad.remove();
      }
    } catch (_) {}
  }

  /// 内容评分：综合长度、中文密度、广告关键词命中
  static double _calculateContentScoreFast(String text) {
    if (text.isEmpty) return 0.0;

    final length = text.length;

    // 长度评分（权重更高）
    double lengthScore = 0.0;
    if (length >= 500) {
      lengthScore = 1.0;
    } else if (length >= 300) {
      lengthScore = 0.8;
    } else if (length >= 150) {
      lengthScore = 0.6;
    } else if (length >= 80) {
      lengthScore = 0.4;
    } else {
      lengthScore = 0.1;
    }

    // 简单的文本密度检查（使用字符串操作替代正则）
    int chineseCount = 0;
    for (int i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (code >= 0x4e00 && code <= 0x9fa5) {
        chineseCount++;
      }
    }
    final density = chineseCount / length;
    double densityScore = 0.0;
    if (density >= 0.4) {
      densityScore = 1.0;
    } else if (density >= 0.25) {
      densityScore = 0.7;
    } else if (density >= 0.15) {
      densityScore = 0.4;
    } else {
      densityScore = 0.2;
    }

    // 简化的广告检测（只查前 100 个字符）
    final preview = text.length > 100 ? text.substring(0, 100) : text;
    int adCount = 0;
    for (final keyword in _adKeywords) {
      if (preview.contains(keyword)) {
        adCount++;
      }
    }
    double adScore = 1.0;
    if (adCount > 3) {
      adScore = 0.3;
    } else if (adCount > 1) {
      adScore = 0.7;
    }

    // 综合评分（简化算法）
    return (lengthScore * 0.5 + densityScore * 0.3 + adScore * 0.2).clamp(0.0, 1.0);
  }

  /// body 文本清洗
  static String _cleanBodyContent(String text) {
    final lines = text.split('\n');
    final cleanedLines = <String>[];

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      // 仅按跳过模式过滤；保留短行（如对话"啊。""……"），避免正文残缺。
      bool shouldSkip = false;
      for (final pattern in _skipPatterns) {
        if (pattern.hasMatch(trimmed)) {
          shouldSkip = true;
          break;
        }
      }
      if (!shouldSkip) {
        cleanedLines.add(trimmed);
      }
    }
    return cleanedLines.join('\n');
  }

  /// 替换规则应用（legado replaceRegex 语义）：
  /// - `@js:`/`<js>` 净化脚本 → 规则引擎求值（result=正文）；
  /// - legado `SourceRule` 形态 `##pattern##replacement[##]`（选择器为空 →
  ///   正文原样进入替换；第 4 段存在时只替换首个命中）：**交给规则引擎**
  ///   执行，`$1..$N`/`${name}` 分组展开、`##` 只切一次等语义与
  ///   `ruleToc/ruleContent` 一致（legado `analyzeRule.getString(
  ///   replaceRegex, contentStr)` 同一路径）；
  /// - NexHub 扩展形态：裸正则（无 `##` 前缀，如 `^广告$`）按「删除命中」
  ///   处理；`pattern##replacement` 按「pattern → replacement」整章替换
  ///   （内置源在用，不能被当作选择器规则）；
  /// - 多行规则逐行应用（NexHub 扩展；legado 把整串当一条规则）。
  ///
  /// 替换在整章字符串上执行（legado 在全部页拼接后只跑一次）。
  ///
  /// [analyzeRule] 为正文页规则实例时，JS 分支复用其 book/chapter/baseUrl
  /// 绑定（legado 的 replaceRegex 在正文 AnalyzeRule 上求值）。
  @visibleForTesting
  static String applyReplaceRules(
    String content,
    String replaceRegex, {
    AnalyzeRule? analyzeRule,
  }) {
    final rr = replaceRegex.trim();
    if (rr.isEmpty) return content;
    var out = content;
    var needUnescape = true;
    for (final raw in rr.split('\n')) {
      final rule = raw.trim();
      if (rule.isEmpty) continue;
      final lower = rule.toLowerCase();
      final isJs = lower.startsWith('@js:') || lower.contains('<js>');
      if (rule.startsWith('##') || isJs) {
        final ar = analyzeRule ?? (AnalyzeRule()..setContent(out));
        final res = ar.getString(rule, mContent: out);
        // JS 净化脚本产出空串时保留原文（脚本异常不能把整章清空）。
        out = isJs && res.isEmpty ? out : res;
        // 引擎已在 getString 末尾按 legado 口径反转义过一次。
        needUnescape = false;
        continue;
      }
      // NexHub 扩展形态：裸正则/`pattern##replacement`
      final parts = rule.split('##');
      final pattern = parts[0];
      if (pattern.isEmpty) continue;
      final replacement = parts.length >= 2 ? parts.sublist(1).join('##') : '';
      try {
        // 整章替换按 Java 默认正则语义（无 MULTILINE/DOTALL），
        // `^`/`$` 只锚定整章首尾；带替换文本时保持逐行锚点语义。
        final re = _compileCompatRegex(pattern,
            multiLine: parts.length >= 2 ? false : true);
        out = out.replaceAll(re, replacement);
      } catch (_) {}
    }
    return needUnescape ? AnalyzeRule.unescapeHtml(out) : out;
  }

  /// Java→Dart 正则兼容（(?i) 等内联标志原先会直接抛错被吞掉）。
  static RegExp _compileCompatRegex(String pattern, {bool multiLine = true}) {
    final compat = RegexCompat.translate(pattern);
    return RegExp(
      compat.pattern,
      multiLine: multiLine,
      caseSensitive: compat.caseSensitive,
      dotAll: compat.dotAll,
      unicode: compat.unicode,
    );
  }
}
