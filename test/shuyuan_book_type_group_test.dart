/// Book.type / Book.group 位掩码语义回归（对等余量 N29-11）。
///
/// - `type` 是 legado `BookType` 位掩码：书源只决定媒体位（4/8/32/64/128），
///   local(256)/archive(512)/updateError(16)/notShelf(1024) 不能被整值覆盖清掉；
/// - `group` 在 legado 是 Long 位掩码，脚本按数字读写；旧实现当字符串返回。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';

String _evalBook(XiaoshuoBook book, String js, {String ctxId = 'book-type'}) {
  final ctx = ShuyuanSourceContext(ctxId);
  final rule = AnalyzeRule(book: book)..setContent('<i>x</i>');
  final out = ShuyuanSourceContext.run(ctx, () => rule.getString('<js>$js</js>'));
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ShuyuanSourceContext.resetForTest();
    JsEngine.resetPoolForTest();
  });

  test('书源媒体类型只替换媒体位，保留本地/临时等状态位', () {
    final book = XiaoshuoBook(bookUrl: 'https://b.test/1', name: '书')
      ..type = 256 | 1024; // 本地 + 未入书架
    book.applySourceTypeMask(8);
    expect(book.type, 256 | 1024 | 8);
    expect(book.isLocalBook, isTrue);
    expect(book.isOnLineTxtBook, isFalse);
  });

  test('脚本 book.type 赋值同样保留状态位', () {
    final book = XiaoshuoBook(bookUrl: 'https://b.test/1', name: '书')
      ..type = 256;
    expect(_evalBook(book, 'book.type = 8; book.type'), '264');
    expect(book.type, 264);
    expect(book.isLocalBook, isTrue);
  });

  test('book.group 按数字返回（种子字符串在读取时转换）', () {
    final book = XiaoshuoBook(bookUrl: 'https://b.test/1', name: '书')
      ..group = '4';
    expect(_evalBook(book, "typeof book.group + ':' + (book.group + 1)"),
        'number:5');
  });

  test('book.group 写入按数字语义落到宿主', () {
    final book = XiaoshuoBook(bookUrl: 'https://b.test/1', name: '书');
    expect(_evalBook(book, 'book.group = 8; book.group'), '8');
    expect(book.group, '8');
  });

  test('旧的非数字分组串读取为 0（不抛错）', () {
    final book = XiaoshuoBook(bookUrl: 'https://b.test/1', name: '书')
      ..group = '默认分组';
    expect(_evalBook(book, 'book.group'), '0');
  });
}
