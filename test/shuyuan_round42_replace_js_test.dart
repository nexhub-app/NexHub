/// §165 R51-01：replaceRegex 的多行 `@js:` / `<js>` 整段按一条 JS 规则执行，
/// 不再被按行拆碎导致整段净化静默失效。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/novel_block.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/model/rule_content.dart';
import 'package:nexhub/features/shuyuan/web_book/book_content.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('多行 @js: 净化脚本整段执行', () {
    final out = BookContent.finalizeChapter(
      blocks: const <NovelBlock>[NovelTextBlock('正文广告水印')],
      contentRule: ContentRule(
        replaceRegex: '@js:\n'
            "result = result.replace(/广告/g, '')\n"
            "result = result.replace(/水印/g, '')\n"
            'result',
      ),
      analyzeRule: AnalyzeRule(),
      mediaSource: false,
    );
    expect((out.single as NovelTextBlock).text, '正文');
  });

  test('多行 <js>…</js> 净化脚本整段执行', () {
    final out = BookContent.finalizeChapter(
      blocks: const <NovelBlock>[NovelTextBlock('正文广告水印')],
      contentRule: ContentRule(
        replaceRegex: '<js>\n'
            "result = result.replace(/广告/g, '');\n"
            "result = result.replace(/水印/g, '');\n"
            'result\n'
            '</js>',
      ),
      analyzeRule: AnalyzeRule(),
      mediaSource: false,
    );
    expect((out.single as NovelTextBlock).text, '正文');
  });

  test('单行 @js: 与多行 ## 形态保持原语义', () {
    final single = BookContent.finalizeChapter(
      blocks: const <NovelBlock>[NovelTextBlock('正文广告')],
      contentRule: ContentRule(replaceRegex: "@js:result.replace(/广告/g, '')"),
      analyzeRule: AnalyzeRule(),
      mediaSource: false,
    );
    expect((single.single as NovelTextBlock).text, '正文');

    final multi = BookContent.finalizeChapter(
      blocks: const <NovelBlock>[NovelTextBlock('甲广告\n乙水印')],
      contentRule: ContentRule(replaceRegex: '广告##\n水印##'),
      analyzeRule: AnalyzeRule(),
      mediaSource: false,
    );
    expect(
      multi.whereType<NovelTextBlock>().map((b) => b.text.trim()).toList(),
      <String>['甲', '乙'],
    );
  });
}
