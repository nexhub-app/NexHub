/// 章节正文解析：依据书源 `ruleContent` 解析章节正文，支持规则替换、
/// fallback 选择器探测、广告清理与 HTML 标签剥离。
library;

import 'dart:convert';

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

/// 原始 HTML 里一张插图的地址与 URL 选项（按**出现顺序**保存，同 URL
/// 多次出现时各自保留独立选项身份，§159 R43-02）。
class _ImageUrlOptions {
  _ImageUrlOptions({
    required this.url,
    this.click,
    this.inline = false,
    this.rawParam = '',
  });

  final String url;
  final String? click;
  final bool inline;

  /// 规范化选项串 `,{...}`（无选项为空串）。
  final String rawParam;
  bool used = false;
}

/// 原始 HTML 插图选项表：按 URL 分组的有序队列 + 受限前缀回退。
class _RawOptionsTable {
  _RawOptionsTable(List<_ImageUrlOptions> entries)
      : entries = entries,
        byUrl = <String, List<_ImageUrlOptions>>{} {
    for (final e in entries) {
      (byUrl[e.url] ??= <_ImageUrlOptions>[]).add(e);
    }
  }

  static final _RawOptionsTable empty = _RawOptionsTable(const []);

  final List<_ImageUrlOptions> entries;
  final Map<String, List<_ImageUrlOptions>> byUrl;

  /// 按 URL 取该出现序号的选项（同 URL 多次出现依次取用）。
  _ImageUrlOptions? takeExact(String url) {
    final list = byUrl[url];
    if (list == null) return null;
    for (final e in list) {
      if (!e.used) {
        e.used = true;
        return e;
      }
    }
    return null;
  }

  /// DOM 往返把选项 JSON 拆坏后的前缀回退：只在本图地址残留 `{` 或尾随
  /// `,`（选项残片）时启用；普通子资源 URL（`i.png?w=2` 对 `i.png`）不得
  /// 继承其它图的选项（§159 R43-03）。
  _ImageUrlOptions? takePrefixFallback(String mangled) {
    if (mangled.isEmpty) return null;
    if (!mangled.contains('{') && !mangled.endsWith(',')) return null;
    _ImageUrlOptions? best;
    for (final e in entries) {
      if (e.used) continue;
      var hit = false;
      if (mangled.startsWith(e.url) && mangled.length > e.url.length) {
        final next = mangled.codeUnitAt(e.url.length);
        if (next == 0x2C /* , */ || mangled.contains('{')) hit = true;
      }
      if (!hit && e.url.startsWith(mangled) && mangled.endsWith(',')) {
        hit = true;
      }
      if (hit && (best == null || e.url.length > best.url.length)) best = e;
    }
    best?.used = true;
    return best;
  }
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
    final _RawOptionsTable rawImageOptions =
        _collectRawOptions(body, baseUrl, redirectUrl ?? baseUrl);
    var blocks = _formatToBlocks(
      content,
      baseUrl,
      redirectUrl ?? baseUrl,
      rawOptions: rawImageOptions,
    );

    if (!deferChapterPostProcess) {
      // 单页入口（渲染回灌等）：先分块再整章后处理（替换 → 广告行过滤），
      // 与 web_book 的整章入口同一实现（段首缩进由阅读器设置应用）。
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
              // §195 R74-04：原样选项串同样要带回，否则整章序列化与
              // 兼容文本投影会按 click/inline 重建，丢掉 headers 等原始选项。
              rawParam: b.rawParam,
            )
          : b).toList();
    }

    return blocks;
  }

  // 基准 AppPattern.kt 无 `^` 锚：`find(title)` 可从任意位置起匹配，多行标题
  //（如 `第一行\nhttp://…jpg`）也能把图片尾巴切出来。带 `^` 时 `(.*)` 不跨行，
  // 换行后的 URL 接不上，整串被当标题、reviewImg 丢失。
  static final RegExp _chapterImgRegex =
      RegExp(r'(.*)((?:data|https?):[\s\S]+)$');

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
      // legado `if (!title.isNullOrBlank())`：空白（空格/换行）结果不覆盖
      // 章节名也不清 titleMD5（旧实现只判空串，审计 §106.3.7）。
      if (title.trim().isEmpty) return null;
      final match = _chapterImgRegex.firstMatch(title);
      if (match != null) {
        final beforeImg = match.group(1) ?? '';
        title = beforeImg.isNotEmpty ? beforeImg : bookChapter.title;
        // legado BookContent：图片尾巴写入章节 reviewImg，
        // 供后续展示段评图标。
        final img = match.group(2) ?? '';
        if (img.isNotEmpty) bookChapter.reviewImg = img;
      }
      if (title.trim().isEmpty) return null;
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
  /// replaceRegex/去广告——与正文页一起交给 [finalizeChapter] 整章后处理
  ///（广告行须在整章替换之后过滤）。
  static List<NovelBlock> extractAppendedBlocks({
    required String content,
    required String baseUrl,
    required String redirectUrl,
  }) {
    return _formatToBlocks(content, baseUrl, redirectUrl);
  }

  /// 整章后处理（对齐 legado BookContent 外层：全部页拼接后只跑一次
  /// replaceRegex）。段首缩进不在解析层处理——由阅读器按「首行缩进」设置
  /// 统一应用，本地导入的书与在线书源共用同一开关。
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
    final replaceRule = contentRule.replaceRegex;
    final hasReplace = replaceRule != null && replaceRule.isNotEmpty;
    final wasEmpty = blocks.isEmpty;
    // 空正文块 + 替换规则：基准 BookContent 对空串照样求值 replaceRegex（JS
    // 规则可直接产出公告/占位正文）。只有无替换规则时才早退。
    if (wasEmpty && !hasReplace) return blocks;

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

    // 基准 `HtmlFormatter.formatKeepImg` 输出每张图各自带原样 `,{...}` 选项
    // 的 `<img src="绝对URL,param">`，外层 `replaceRegex` 直接在保留选项的
    // 字符串上执行（§159 R43-01）。这里按出现顺序序列化并保留每张图自身
    // 的选项；还原时按**出现顺序**匹配原块（同 URL 多图各保各的身份，
    // §159 R43-02），规则改写/去掉选项则按新串重新解析。
    final imageOrder = <NovelImageBlock>[];
    final lines = <String>[];
    for (final block in blocks) {
      if (block is NovelTextBlock) {
        lines.add(block.text);
      } else if (block is NovelImageBlock) {
        imageOrder.add(block);
        lines.add('<img src="${block.url}${imageParamOf(block)}">');
      }
    }
    var text = lines.join('\n');
    if (hasReplace) {
      text = text.split('\n').map((line) => line.trim()).join('\n');
      text = applyReplaceRules(text, replaceRule, analyzeRule: analyzeRule);
    }
    // 空块章节：替换产出为空则仍为空章节（保持 JS 空结果保留原文的既有超集），
    // 产出非空则继续走下面的清洗/缩进/图块还原（替换只跑这一次）。
    if (wasEmpty && text.trim().isEmpty) return const <NovelBlock>[];

    var imageCursor = 0;
    NovelImageBlock restoreImage(String src) {
      final rawSrc = AnalyzeRule.unescapeHtml(src);
      for (var i = imageCursor; i < imageOrder.length; i++) {
        final b = imageOrder[i];
        if (rawSrc == '${b.url}${imageParamOf(b)}') {
          imageCursor = i + 1;
          return b;
        }
      }
      // 替换规则改写了该标签（去掉/修改选项或地址）：按新串解析，并推进
      // 同 URL 队列游标保持后续出现顺序对齐。
      final parsed = _parseSerializedImageSrc(rawSrc);
      for (var i = imageCursor; i < imageOrder.length; i++) {
        if (imageOrder[i].url == parsed.url) {
          imageCursor = i + 1;
          break;
        }
      }
      return NovelImageBlock(
        parsed.url,
        clickScript: parsed.click,
        inline: parsed.inline,
        rawParam: parsed.rawParam,
      );
    }

    final out = <NovelBlock>[];
    for (final line in text.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        // 空行占位：整章替换后源里的空行保留一个空白块，避免场景分隔
        // 被吞掉。段首缩进由渲染层按阅读设置统一处理，这里不再拼全角空格。
        if (hasReplace) out.add(NovelTextBlock('　　$line'));
        continue;
      }
      if (!trimmed.contains('<img')) {
        if (_isAdLine(trimmed)) {
          // 广告行在整章替换之后过滤：替换规则改写后的行按新文本判定
          //（对齐 legado 顺序：拼接 → 逐行 trim → 替换 → 清洗 → 缩进）。
          continue;
        }
        out.add(NovelTextBlock(line));
        continue;
      }
      // 行内含图片：按**出现位置**拆成文本/图片段，不再要求 `<img>` 独占
      // 整行（legado 对字符串后处理的图块恢复不依赖整行形态，行内图标
      // 夹在文字中时不能退化成字面标签文本）。
      var cursor = 0;
      for (final tag in _findImgTags(trimmed)) {
        final before = trimmed.substring(cursor, tag.start);
        if (before.trim().isNotEmpty) {
          out.add(NovelTextBlock(before));
        }
        out.add(restoreImage(tag.src));
        cursor = tag.end;
      }
      final tail = trimmed.substring(cursor);
      if (tail.trim().isNotEmpty) {
        out.add(NovelTextBlock(tail));
      }
    }
    if (out.isEmpty) return const <NovelBlock>[];
    // 段首缩进交给渲染层（阅读设置里的「首行缩进」），解析层只出纯文本。
    return out;
  }

  /// 图片块序列化时的选项尾巴：优先原始 HTML 的原样 `,{...}`，其次按
  /// clickScript/inline 重建等价的 JSON 选项（§159 R43-01）。
  ///
  /// 公开给整章门面（`web_book.dart` 的 `_blocksToCompatText`）复用，避免
  /// 文本投影另起一套重建口径丢掉 `rawParam`（§195 R74-04）。
  static String imageParamOf(NovelImageBlock block) {
    final raw = block.rawParam;
    if (raw != null && raw.isNotEmpty) return raw;
    final click = block.clickScript?.trim();
    if ((click == null || click.isEmpty) && !block.inline) return '';
    final opt = <String, dynamic>{};
    if (click != null && click.isNotEmpty) opt['click'] = click;
    if (block.inline) opt['style'] = 'text';
    return ',${jsonEncode(opt)}';
  }

  /// 解析字符串形态的 `<img src>`（可能是 `url,{"click":...}`）为块字段。
  static ({String url, String? click, bool inline, String? rawParam})
      _parseSerializedImageSrc(String src) {
    var s = AnalyzeRule.unescapeHtml(src);
    String? click;
    var inline = false;
    String? rawParam;
    final om = _urlOptionPattern.firstMatch(s);
    if (om != null) {
      final optionJson = s.substring(om.end - 1);
      final option = AnalyzeUrl.parseJsonLenient(optionJson);
      if (option != null) {
        s = s.substring(0, om.start);
        rawParam = ',$optionJson';
        final c = option['click'];
        if (c != null && c.toString().trim().isNotEmpty) {
          click = c.toString().trim();
        }
        final style = (option['style'] ?? '').toString().trim().toLowerCase();
        inline = style == 'text' || style == 'inline';
      }
    }
    // legado `AnalyzeUrl.absoluteUrl` 会对 URL 做 trim；回退分支直接产块，
    // 这里补齐同样的空白归一（§195 R74-03）。
    return (url: s.trim(), click: click, inline: inline, rawParam: rawParam);
  }

  /// 扫描一行内所有 `<img ...>` 标签（src 属性可能含 JSON 选项的引号/花括号，
  /// 不能按第一个引号或 `>` 简单截断）。
  static List<({int start, int end, String src})> _findImgTags(String line) {
    final out = <({int start, int end, String src})>[];
    final lower = line.toLowerCase();
    var i = 0;
    while (true) {
      final start = lower.indexOf('<img', i);
      if (start < 0) break;
      // 扫描标签结束位置：花括号内按 JSON 字符串处理，属性引号内忽略 `>`。
      var j = start + 4;
      var attrQuote = '';
      var brace = 0;
      var jsonStr = false;
      while (j < line.length) {
        final c = line[j];
        if (brace > 0) {
          if (jsonStr) {
            if (c == '\\' && j + 1 < line.length) {
              j += 2;
              continue;
            }
            if (c == '"') jsonStr = false;
          } else if (c == '"') {
            jsonStr = true;
          } else if (c == '{') {
            brace++;
          } else if (c == '}') {
            brace--;
          }
          j++;
          continue;
        }
        if (attrQuote.isNotEmpty) {
          if (c == '\\' && j + 1 < line.length) {
            j += 2;
            continue;
          }
          if (c == attrQuote) {
            attrQuote = '';
          } else if (c == '{') {
            brace = 1;
          }
          j++;
          continue;
        }
        if (c == '"' || c == "'") {
          attrQuote = c;
          j++;
          continue;
        }
        if (c == '>') break;
        j++;
      }
      if (j >= line.length) break;
      final tag = line.substring(start, j + 1);
      final src = _extractImgSrcAttr(tag);
      out.add((start: start, end: j + 1, src: src ?? ''));
      i = j + 1;
    }
    return out;
  }

  /// 从 `<img ...>` 标签串提取 `src` 属性值：属性引号内的 JSON 选项带自己的
  /// 引号，按花括号深度/字符串状态判断真正的结束引号。
  static String? _extractImgSrcAttr(String tag) {
    final m = RegExp(r'''\ssrc\s*=\s*(?:"|')''', caseSensitive: false)
        .firstMatch(tag);
    if (m == null) return null;
    final quote = tag[m.end - 1];
    var i = m.end;
    final start = i;
    var brace = 0;
    var inStr = false;
    while (i < tag.length) {
      final c = tag[i];
      if (inStr) {
        if (c == '\\' && i + 1 < tag.length) {
          i += 2;
          continue;
        }
        if (c == quote) inStr = false;
        i++;
        continue;
      }
      if (c == '{') {
        brace++;
      } else if (c == '}') {
        if (brace > 0) brace--;
      } else if (c == quote) {
        if (brace == 0) return tag.substring(start, i);
        inStr = true;
      }
      i++;
    }
    return null;
  }

  /// 整章装配（legado `BookContent.getContentAwait` 外层，逐页解析**之后**
  /// 只跑一次）：subContent 附加正文/歌词 → `ruleContent.title` →
  /// 整章 replaceRegex。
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
    _RawOptionsTable? rawOptions,
  }) {
    if (content.isEmpty) return const [];

    // 块级标签边界规整成换行（legado HtmlFormatter 的段落切分口径）。
    content = content.replaceAll(_wrapHtmlRegex, '\n');

    // legado `HtmlFormatter.formatKeepImg` 用 `formatImagePattern.findAll`
    // 在**整串**上匹配：`<img ...>` 的属性可以跨行（`[^>]*` 含换行）。
    // 先按行切再匹配会漏掉跨行标签，标签残片（`<img` / `src="..."` / `>`）
    // 落进正文变成字面文本（§195 R74-01）。这里先在整串上按**出现位置
    // 顺序**抽出全部插图，再把插图之间的文本按行做文本化（每行一段），
    // 图文顺序仍与 legado 的字符串原位保留语义一致。
    final blocks = <NovelBlock>[];
    void appendTextLines(String raw) {
      for (final line in raw.split('\n')) {
        _appendTextBlock(blocks, line);
      }
    }

    var cursor = 0;
    for (final match in _formatImagePattern.allMatches(content)) {
      if (match.start > cursor) {
        appendTextLines(content.substring(cursor, match.start));
      }
      final img = _imageBlockFromMatch(match, baseUrl, redirectUrl,
          rawOptions: rawOptions);
      if (img != null) blocks.add(img);
      cursor = match.end;
    }
    if (cursor < content.length) {
      appendTextLines(content.substring(cursor));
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
    _RawOptionsTable? rawOptions,
  }) {
    final src = m.group(1) ?? m.group(2) ?? m.group(3) ?? '';
    if (src.isEmpty) return null;
    // legado formatKeepImg 之后整段执行 unescapeHtml4，图片地址中的
    // `&amp;` 等实体会还原；图块提前抽取，这里补同一次解码。
    var rawSrc = AnalyzeRule.unescapeHtml(src);
    String? click;
    var inline = false;
    String? rawParam;
    final optMatch = _urlOptionPattern.firstMatch(rawSrc);
    if (optMatch != null) {
      final optionJson = rawSrc.substring(optMatch.end - 1);
      final option = AnalyzeUrl.parseJsonLenient(optionJson);
      if (option != null) {
        rawSrc = rawSrc.substring(0, optMatch.start);
        rawParam = ',$optionJson';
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
    // 原始响应里的选项按**出现顺序**回填（同 URL 多图各自取自己的条目，
    // 不再用单值 Map 覆盖，§159 R43-02）；前缀回退只在本图残留选项
    // 语法（`{`/尾随逗号）时启用，普通子资源 URL 不继承他人选项
    //（§159 R43-03）。
    if (abs.isNotEmpty && rawOptions != null) {
      var entry = rawOptions.takeExact(abs);
      entry ??= rawOptions.takePrefixFallback(abs);
      if (entry == null && rawSrc != abs) {
        entry = rawOptions.takePrefixFallback(rawSrc);
      }
      if (entry != null) {
        if (entry.rawParam.isNotEmpty) {
          // 原始 HTML 的解析结果优先：DOM 往返后的选项是被拆坏的版本
          //（小写 + 插空格），只能用作兜底。
          abs = entry.url;
          click = entry.click;
          inline = entry.inline;
          rawParam = entry.rawParam;
        } else if (abs.contains('{')) {
          abs = entry.url;
        }
      }
    }
    if (!_looksLikeImage(abs)) return null;
    // 联调日志（少量）：确认「源内嵌图标」是否被识别为行内可点击图标。
    if (click != null || abs.startsWith('data:image/svg')) {
      AppLog.instance.i('[正文图] 图标 inline=$inline click=${click != null} '
          'url=${abs.length > 40 ? '${abs.substring(0, 40)}…' : abs}');
    }
    return NovelImageBlock(abs,
        clickScript: click, inline: inline, rawParam: rawParam);
  }

  /// 原始 HTML 里的插图 URL 选项（按**出现顺序**建表，`_ImageUrlOptions`
  /// 按 URL 分组队列）。
  ///
  /// 必须在 DOM 往返之前扫：`@html` 规则会把 `src` 里的 JSON 选项拆坏。
  /// 键要先用与图块同一套 base/redirect 绝对化——原始 body 里的相对
  /// `src`（`/img/a.png`）与图块的绝对地址不匹配时，选项会整份丢失。
  static _RawOptionsTable _collectRawOptions(
    String html,
    String baseUrl,
    String redirectUrl,
  ) {
    if (html.isEmpty || !_urlOptionPattern.hasMatch(html)) {
      return _RawOptionsTable.empty;
    }
    final list = <_ImageUrlOptions>[];
    for (final m in _formatImagePattern.allMatches(html)) {
      final src = m.group(1) ?? m.group(2) ?? m.group(3) ?? '';
      if (src.isEmpty) continue;
      var raw = AnalyzeRule.unescapeHtml(src);
      String? click;
      var inline = false;
      var rawParam = '';
      final optMatch = _urlOptionPattern.firstMatch(raw);
      if (optMatch != null) {
        final optionJson = raw.substring(optMatch.end - 1);
        final option = AnalyzeUrl.parseJsonLenient(optionJson);
        if (option == null) continue;
        raw = raw.substring(0, optMatch.start);
        rawParam = ',$optionJson';
        final c = option['click'];
        if (c != null && c.toString().trim().isNotEmpty) {
          click = c.toString().trim();
        }
        final style = (option['style'] ?? '').toString().trim().toLowerCase();
        inline = style == 'text' || style == 'inline';
      }
      if (raw.isEmpty) continue;
      final url = _toAbsoluteUrl(raw, baseUrl, redirectUrl);
      if (url.isEmpty) continue;
      list.add(_ImageUrlOptions(
        url: url,
        click: click,
        inline: inline,
        rawParam: rawParam,
      ));
    }
    return _RawOptionsTable(list);
  }

  /// 插图地址尾部选项串起点（legado `AnalyzeUrl.paramPattern`
  /// `\s*,\s*(?=\{)` 同款语义）：逗号前的空白也属选项串，必须一并剥离，
  /// 否则回退解析分支会产出带尾空格的 URL（§195 R74-03）。
  /// 正则自身消费 `{`，调用方统一用 `match.end - 1` 取 `{` 的下标。
  static final RegExp _urlOptionPattern = RegExp(r'\s*,\s*\{');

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
    // 整串 JS 净化脚本（多行 `@js:` / `<js>…</js>`）按 Legado 一条规则执行：
    // `@js:` 之后直到串尾（跨行）是一个脚本，不能在 `split('\n')` 处拆碎；
    // 只有脚本空结果时保留原文（C13 既有口径，§165 R51-01）。
    final lead = rr.trimLeft();
    final leadLower = lead.toLowerCase();
    if (leadLower.startsWith('@js:') || leadLower.startsWith('<js>')) {
      final ar = analyzeRule ?? (AnalyzeRule()..setContent(content));
      final res = ar.getString(lead, mContent: content);
      return res.isEmpty ? content : res;
    }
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
    // 把调用方确定的 MULTILINE 语义交给翻译器：否则 translate 会按默认
    // 非 MULTILINE 把 `$` 改写成「仅整串末尾」，Dart 侧的 multiLine:true
    // 也救不回来（`^广告.*$` 裸正则删不掉中间行）。
    final compat = RegexCompat.translate(pattern, multiLine: multiLine);
    return RegExp(
      compat.pattern,
      multiLine: multiLine,
      caseSensitive: compat.caseSensitive,
      dotAll: compat.dotAll,
      unicode: compat.unicode,
    );
  }
}
