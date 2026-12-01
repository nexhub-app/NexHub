/// 章节身份兜底（审计 T29-06）：目录缓存未命中（进程重启、深链直达）时，
/// 正文阶段的裸 `BookChapter` 用调用方传入的进度位作为 `index`，
/// 正文规则里的 `chapter.index` 不再是恒定 0。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/core/models/novel_block.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_novel_resolver.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';
import 'package:nexhub/features/shuyuan/web_book/web_book.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  late HttpServer server;
  late String base;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ShuyuanSourceContext.resetForTest();
    JsEngine.resetPoolForTest();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://${server.address.host}:${server.port}';
    server.listen((req) {
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType.html
        ..write('<div id="c">章正文</div>');
      req.response.close();
    });
  });

  tearDown(() => server.close(force: true));

  Map<String, dynamic> sourceJson() => <String, dynamic>{
        'bookSourceUrl': base,
        'bookSourceName': 'chapter-identity',
        'bookSourceType': 0,
        'ruleBookInfo': <String, dynamic>{'name': 'h1@text'},
        'ruleToc': <String, dynamic>{
          'chapterList': '#list li',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': <String, dynamic>{
          // 直接暴露 chapter.index，验证裸章节的身份来源。
          'content': '<js>String(chapter.index)</js>',
        },
      };

  test('WebBook.getContent：目录对象缺失时 index 取传入的章节号', () async {
    final source = XiaoshuoBookSource.fromJson(sourceJson());
    final ctx = ShuyuanSourceContext('chapter-idx')..bindSource(source);
    final result = await ShuyuanSourceContext.run(
      ctx,
      () => WebBook().getContent(
        source: source,
        chapterUrl: '$base/ch/1',
        originalBook: XiaoshuoBook(bookUrl: '$base/book/1', name: '书'),
        chapterIndex: 7,
      ),
    );
    final text = result.blocks.whereType<NovelTextBlock>().map((b) => b.text);
    expect(text, contains('7'));
  });

  test('resolver：durChapterIndex 透传为裸章节 index', () async {
    final cfg = ShuyuanAdapter.toPluginConfig(
        ShuyuanSource.fromJson(sourceJson()));
    final out = await ShuyuanNovelResolver().resolve(cfg, 'content',
        vars: <String, String>{
          'id': '$base/book/1',
          'url': '$base/ch/3',
          'chapterTitle': '第三章',
          'durChapterIndex': '5',
        });
    final blocks = (out as NovelContentResult).blocks;
    final text = blocks.whereType<NovelTextBlock>().map((b) => b.text);
    expect(text, contains('5'));
  });
}
