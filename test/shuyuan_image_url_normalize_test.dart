/// 图源正文图片地址归一（JSON 正文 + `book.setUseReplaceRule` 回归）：
/// - `book.setUseReplaceRule(false)` 可调用（legado Book 属性），正文规则不再整段抛错；
/// - JSON 里转义斜杠 `\/` 与 scheme 后多余斜杠（`https:////`）还原成可请求地址。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/core/models/novel_block.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book_chapter.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_novel_resolver.dart';
import 'package:nexhub/features/shuyuan/web_book/book_content.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ShuyuanSourceContext.resetForTest();
    JsEngine.resetPoolForTest();
  });

  group('图片地址归一', () {
    test('JSON 转义斜杠 \\/ 还原为正常地址', () {
      expect(
        AnalyzeRule.absoluteUrl(
            'http://abbr.example.com/api/info',
            r'https:\/\/file.example.com\/2026\/1219\/a.jpg'),
        'https://file.example.com/2026/1219/a.jpg',
      );
    });

    test('scheme 后多余斜杠折叠（不碰路径内 //）', () {
      expect(
        AnalyzeRule.absoluteUrl('http://abbr.example.com/api/info',
            'https:////file.example.com/2026/1219/a.jpg'),
        'https://file.example.com/2026/1219/a.jpg',
      );
    });

    test('纯 URL 文本里的 JSON 转义地址产出可请求 URL', () {
      final urls = ShuyuanNovelResolver.imageUrlsFromBlocks(
        const <NovelBlock>[
          NovelTextBlock(
              r'{"imgArr":["https:\/\/file.example.com\/2026\/1219\/a.jpg",'
              r'"https:\/\/file.example.com\/2026\/1219\/b.jpg"]}'),
        ],
        baseUrl: 'http://abbr.example.com/api/info',
      );
      expect(urls, <String>[
        'https://file.example.com/2026/1219/a.jpg',
        'https://file.example.com/2026/1219/b.jpg',
      ]);
    });
  });

  group('图源正文规则（JSON 体 + book.setUseReplaceRule）', () {
    test('规则脚本不再抛 TypeError，图块地址为正常 https 地址', () {
      final source = XiaoshuoBookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': 'http://abbr.example.com',
        'bookSourceName': 'json-image-source',
        'bookSourceType': 2,
        'ruleContent': <String, dynamic>{
          'content': '<js>\n'
              'book.setUseReplaceRule(false);\n'
              'var tus = java.getString("\$.data.imgArr[*]").split("\\n");\n'
              'var imgs = [];\n'
              'for (var i = 0; i < tus.length; i++) {\n'
              '  if (tus[i] != "") '
              'imgs.push(\'<img src="\' + tus[i] + \'" />\');\n'
              '}\n'
              'imgs.join("\\n");\n'
              '</js>',
        },
      });
      const body = '{"code":200,"data":{"description":"",'
          '"imgArr":["https:\\/\\/file.example.com\\/2026\\/1219\\/a.jpg",'
          '"https:\\/\\/file.example.com\\/2026\\/1219\\/b.jpg"]}}';
      final ctx = ShuyuanSourceContext('json-image')..bindSource(source);
      final blocks = ShuyuanSourceContext.run(
        ctx,
        () => BookContent.analyzeContent(
          bookSource: source,
          book: XiaoshuoBook(
              bookUrl: 'http://abbr.example.com/book/1', name: '图集'),
          bookChapter: XiaoshuoBookChapter(
            bookUrl: 'http://abbr.example.com/book/1',
            url: 'http://abbr.example.com/api/info',
            title: '第1话',
          ),
          baseUrl: 'http://abbr.example.com/api/info',
          redirectUrl: 'http://abbr.example.com/api/info',
          body: body,
        ),
      );
      final images = <String>[
        for (final b in blocks)
          if (b is NovelImageBlock) b.url,
      ];
      expect(images, <String>[
        'https://file.example.com/2026/1219/a.jpg',
        'https://file.example.com/2026/1219/b.jpg',
      ]);
    });
  });
}
