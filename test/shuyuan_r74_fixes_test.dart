/// §195 R74-01~04 回归（正文解析对齐 legado）：
/// - R74-01 `_formatToBlocks` 先整串抽跨行 `<img>`，不再按行切后再匹配；
/// - R74-02 `WebBook.getContent` 卷章（isVolume）空正文不报错；
/// - R74-03 选项串前导空白（`url , {…}`）一并剥离，回退解析 URL 不带尾空格；
/// - R74-04 `imageStyle` 重建与 `_blocksToCompatText` 保留原样 `rawParam`。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/core/models/novel_block.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/model/rule_content.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book_chapter.dart';
import 'package:nexhub/features/shuyuan/web_book/book_content.dart';
import 'package:nexhub/features/shuyuan/web_book/web_book.dart';

XiaoshuoBookSource _source({Map<String, dynamic>? content}) =>
    XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://src.test',
      'bookSourceName': 'r74',
      if (content != null) 'ruleContent': content,
    });

XiaoshuoBook _book() =>
    XiaoshuoBook(bookUrl: 'https://src.test/book/1.html', name: '书');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('R74-01 跨行 <img> 标签', () {
    test('属性跨行的插图仍抽出为图块，正文不残留标签字面文本', () {
      final blocks = BookContent.extractAppendedBlocks(
        content: '第一段\n'
            '<img\n  src="https://img.test/a.jpg"\n  alt="x">\n'
            '第二段',
        baseUrl: 'https://src.test/c/1.html',
        redirectUrl: 'https://src.test/c/1.html',
      );
      final images = blocks.whereType<NovelImageBlock>().toList();
      expect(images, hasLength(1));
      expect(images.single.url, 'https://img.test/a.jpg');
      final texts = <String>[
        for (final b in blocks)
          if (b is NovelTextBlock) b.text,
      ];
      expect(texts, <String>['第一段', '第二段']);
      expect(texts.any((t) => t.contains('<img') || t.contains('src=')),
          isFalse);
    });
  });

  group('R74-02 卷章空正文', () {
    test('isVolume 章节解析为空时返回空 blocks 且不报错', () async {
      final source = _source(content: <String, dynamic>{'content': '#c@html'});
      final book = _book()..tocHtml = '<div id="c"></div>';
      final volume = XiaoshuoBookChapter(
        bookUrl: book.bookUrl,
        url: book.bookUrl,
        title: '第一卷',
        isVolume: true,
      );
      final result = await WebBook().getContent(
        source: source,
        chapterUrl: book.bookUrl,
        originalBook: book,
        bookChapter: volume,
      );
      expect(result.error, isNull);
      expect(result.blocks, isEmpty);
    });

    test('非卷章同样输入仍报「解析失败」', () async {
      final source = _source(content: <String, dynamic>{'content': '#c@html'});
      final book = _book()..tocHtml = '<div id="c"></div>';
      final result = await WebBook().getContent(
        source: source,
        chapterUrl: book.bookUrl,
        originalBook: book,
      );
      expect(result.error, '解析失败');
    });
  });

  group('R74-03 选项串前导空白', () {
    test('回退解析 `url , {…}` 时 URL 不带尾空格且选项保留', () {
      final blocks = BookContent.finalizeChapter(
        blocks: <NovelBlock>[
          const NovelTextBlock('前言'),
          const NovelTextBlock(
              '<img src="https://img.test/a.jpg ,'
              '{"click":"java.showBrowser(\'u\',\'\')"}">'),
        ],
        contentRule: ContentRule(),
        analyzeRule: AnalyzeRule(),
        mediaSource: false,
      );
      final image = blocks.whereType<NovelImageBlock>().single;
      expect(image.url, 'https://img.test/a.jpg');
      expect(image.clickScript, "java.showBrowser('u','')");
      expect(image.rawParam, ',{"click":"java.showBrowser(\'u\',\'\')"}');
    });
  });

  group('R74-04 rawParam 保留', () {
    test('imageStyle 重建图片块保留 rawParam，兼容文本投影带原样选项',
        () async {
      final source = _source(content: <String, dynamic>{
        'content': '#c@html',
        'imageStyle': 'max-width:100%',
      });
      final book = _book()
        ..tocHtml = '<div id="c"><p>正文</p>'
            '<img src="https://img.test/a.jpg , '
            '{&#34;headers&#34;:{&#34;Referer&#34;:&#34;https://x&#34;}}">'
            '</div>';
      final result = await WebBook().getContent(
        source: source,
        chapterUrl: book.bookUrl,
        originalBook: book,
      );
      expect(result.error, isNull);
      final image = result.blocks.whereType<NovelImageBlock>().single;
      expect(image.url, 'https://img.test/a.jpg');
      expect(image.style, 'max-width:100%');
      expect(image.rawParam, isNotNull);
      expect(image.rawParam, contains('"headers"'));
      expect(result.content, contains('"headers"'));
    });
  });
}
