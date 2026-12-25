// 孤立 UTF-16 代理项净化自测。
//
// 书源数据（JS 字符串截断 emoji、JSON `\ud83d` 转义、HTML 实体）可能带
// 非法 UTF-16，进入 Flutter Text 会在鸿蒙引擎抛
// `Invalid argument(s): string is not well-formed UTF-16`。
import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/episode.dart';
import 'package:nexhub/core/utils/utf16_sanitizer.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book_chapter.dart';

/// 按 code unit 构造字符串（直接写字面量不可读且易被编辑器归一）。
String units(List<int> codeUnits) => String.fromCharCodes(codeUnits);

void main() {
  group('Utf16Sanitizer.sanitize', () {
    test('合法字符串原样返回（同一对象，不产生拷贝）', () {
      const text = '斗破苍穹 emoji 😀 完整';
      expect(Utf16Sanitizer.sanitize(text), text);
      expect(identical(Utf16Sanitizer.sanitize(text), text), isTrue);
    });

    test('null / 空串归一为空串', () {
      expect(Utf16Sanitizer.sanitize(null), '');
      expect(Utf16Sanitizer.sanitize(''), '');
    });

    test('合法代理对（非 BMP 字符）原样保留', () {
      final emoji = units(const <int>[0x1F600]); // 内部即 D83D DE00
      expect(emoji.length, 2);
      expect(Utf16Sanitizer.sanitize('a${emoji}b'), 'a${emoji}b');
      expect(Utf16Sanitizer.hasUnpairedSurrogate('a${emoji}b'), isFalse);
    });

    test('孤立高代理（中间/开头/结尾）替换为 U+FFFD', () {
      expect(
        Utf16Sanitizer.sanitize(units(const <int>[0x61, 0xD83D, 0x62])),
        units(const <int>[0x61, 0xFFFD, 0x62]),
      );
      expect(
        Utf16Sanitizer.sanitize(units(const <int>[0xD83D, 0x62])),
        units(const <int>[0xFFFD, 0x62]),
      );
      expect(
        Utf16Sanitizer.sanitize(units(const <int>[0x61, 0xD83D])),
        units(const <int>[0x61, 0xFFFD]),
      );
    });

    test('孤立低代理替换为 U+FFFD', () {
      final bad = units(const <int>[0x61, 0xDE00, 0x62]);
      expect(Utf16Sanitizer.hasUnpairedSurrogate(bad), isTrue);
      expect(Utf16Sanitizer.sanitize(bad),
          units(const <int>[0x61, 0xFFFD, 0x62]));
    });

    test('连续孤立代理逐个替换，后面的合法代理对保留', () {
      final bad = units(const <int>[0xD83D, 0xD83D, 0xDE00]);
      expect(
        Utf16Sanitizer.sanitize(bad),
        units(const <int>[0xFFFD, 0xD83D, 0xDE00]),
      );
    });

    test('高代理后跟高代理不成对', () {
      final bad = units(const <int>[0xD83D, 0xD83D, 0x61]);
      expect(
        Utf16Sanitizer.sanitize(bad),
        units(const <int>[0xFFFD, 0xFFFD, 0x61]),
      );
    });
  });

  group('Utf16Sanitizer 列表 / 结构', () {
    test('sanitizeList 逐项净化', () {
      final bad = units(const <int>[0x61, 0xD83D]);
      expect(Utf16Sanitizer.sanitizeList(<String>[bad, 'ok']),
          <String>['a\uFFFD', 'ok']);
    });

    test('sanitizeDeep 递归 List/Map，无变化时返回原对象', () {
      final clean = <String, dynamic>{
        'a': 'ok',
        'b': <dynamic>[1, 2],
      };
      expect(identical(Utf16Sanitizer.sanitizeDeep(clean), clean), isTrue);

      final bad = units(const <int>[0x61, 0xD83D, 0x62]);
      final dirty = <String, dynamic>{
        'title': bad,
        'nested': <dynamic>[bad, 1],
      };
      final cleaned = Utf16Sanitizer.sanitizeDeep(dirty) as Map<String, dynamic>;
      expect(cleaned['title'], 'a\uFFFDb');
      expect((cleaned['nested'] as List<dynamic>).first, 'a\uFFFDb');
      expect((cleaned['nested'] as List<dynamic>)[1], 1);
    });
  });

  group('旧存档反序列化净化', () {
    final bad = units(const <int>[0x61, 0xD83D, 0x62]);

    test('Episode.fromJson 净化 title / lineName', () {
      final ep = Episode.fromJson(<String, dynamic>{
        'id': '1',
        'title': bad,
        'url': 'https://example.com/1',
        'lineName': bad,
      });
      expect(ep.title, 'a\uFFFDb');
      expect(ep.lineName, 'a\uFFFDb');
    });

    test('Episode.fromJson lineName 缺省保持 null', () {
      final ep = Episode.fromJson(<String, dynamic>{
        'id': '1',
        'title': '正文',
        'url': 'https://example.com/1',
      });
      expect(ep.lineName, isNull);
    });

    test('XiaoshuoBook.fromJson 净化显示字段', () {
      final book = XiaoshuoBook.fromJson(<String, dynamic>{
        'bookUrl': 'https://example.com/book',
        'name': bad,
        'author': bad,
        'intro': bad,
        'lastChapter': bad,
        'latestChapterTitle': bad,
        'durChapterTitle': bad,
        'customIntro': bad,
        'recommendations': <dynamic>[bad],
      });
      expect(book.name, 'a\uFFFDb');
      expect(book.author, 'a\uFFFDb');
      expect(book.intro, 'a\uFFFDb');
      expect(book.lastChapter, 'a\uFFFDb');
      expect(book.latestChapterTitle, 'a\uFFFDb');
      expect(book.durChapterTitle, 'a\uFFFDb');
      expect(book.customIntro, 'a\uFFFDb');
      expect(book.recommendations, <String>['a\uFFFDb']);
    });

    test('XiaoshuoBookChapter.fromJson 净化 title', () {
      final chapter = XiaoshuoBookChapter.fromJson(<String, dynamic>{
        'bookUrl': 'https://example.com/book',
        'url': 'https://example.com/1',
        'title': bad,
      });
      expect(chapter.title, 'a\uFFFDb');
    });
  });
}
