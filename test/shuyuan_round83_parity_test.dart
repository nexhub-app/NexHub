/// 第八十三轮（R83-01）回归：详情简介首部空白判定对齐 legado
/// `BookInfo.kt` 的 Kotlin `intro.trimStart()`（Java `Character.isWhitespace`）。
/// 它不剥 NBSP / 变体非断行空格 / BOM，因此「NBSP + <md>/<usehtml>/<useweb>」
/// 不命中指令分支，降级为 `HtmlFormatter` 纯文本；全角空格等 Java 空白仍剥。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/string_utils.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/web_book/book_info.dart';
import 'package:shared_preferences/shared_preferences.dart';

XiaoshuoBook _analyzeIntro(String introRule) {
  final source = XiaoshuoBookSource.fromJson(<String, dynamic>{
    'bookSourceName': 'r83-test',
    'bookSourceUrl': 'https://x.test',
    'bookSourceType': 0,
    'ruleBookInfo': <String, dynamic>{
      'name': '<js>"书名"</js>',
      'intro': introRule,
    },
  });
  final book = XiaoshuoBook(bookUrl: 'https://x.test/book/1', name: '');
  BookInfo.analyzeBookInfo(
    bookSource: source,
    book: book,
    baseUrl: 'https://x.test/book/1',
    redirectUrl: 'https://x.test/book/1',
    body: '<html><body>ok</body></html>',
  );
  return book;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  group('StringUtils.trimStartJava = Kotlin trimStart', () {
    test('不剥 NBSP / 变体非断行空格 / BOM / U+0085', () {
      for (final c in ['\u00A0', '\u2007', '\u202F', '\uFEFF', '\u0085']) {
        expect(
          StringUtils.trimStartJava('$c<md>x'),
          '$c<md>x',
          reason: 'U+${c.codeUnitAt(0).toRadixString(16)}',
        );
      }
    });

    test('剥 ASCII 空白、Unicode 可断空白与 U+001C–U+001F', () {
      expect(StringUtils.trimStartJava(' \t\n\x0B\f\r<md>x'), '<md>x');
      for (final c in [
        '\u3000',
        '\u1680',
        '\u2000',
        '\u2006',
        '\u2008',
        '\u200A',
        '\u2028',
        '\u2029',
        '\u205F',
        '\u001C',
        '\u001F',
      ]) {
        expect(
          StringUtils.trimStartJava('$c<md>x'),
          '<md>x',
          reason: 'U+${c.codeUnitAt(0).toRadixString(16)}',
        );
      }
      expect(StringUtils.trimStartJava(''), '');
      expect(StringUtils.trimStartJava('\u3000'), '');
    });
  });

  group('BookInfo intro 指令前缀判定', () {
    test('NBSP / U+202F / U+2007 前缀不命中 <md>/<usehtml>：降级 HtmlFormatter 纯文本', () {
      expect(_analyzeIntro('<js>"\u00A0<md>**粗**"</js>').intro, '　　**粗**');
      expect(_analyzeIntro('<js>"\u202F<usehtml><b>x</b>"</js>').intro, '\u202Fx');
      expect(_analyzeIntro('<js>"\u2007<usehtml><b>x</b>"</js>').intro, '\u2007x');
    });

    test('全角空格前缀照常命中 <md>：原样保留指令', () {
      expect(_analyzeIntro('<js>"\u3000<md>**粗**"</js>').intro, '<md>**粗**');
    });
  });
}
