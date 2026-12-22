/// 第四十七轮（R57-01 / R57-02）：
/// - R57-01 formatJs 整轮共享顶层声明（`var`/`function` 跨章可见，整轮结束后撤掉）；
/// - R57-02 重放轮（charset/asym）前把绑定恢复成本轮初始值。
///
/// 基准 legado `WebBook.getChapterList` 的 formatJs 在同一个 ScriptBindings
/// 作用域里逐章执行，且整轮只求值一次（重放是 NexHub 的确定性收敛手段，
/// 不能把上一轮的修改当成新一轮的输入）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book_chapter.dart';
import 'package:nexhub/features/shuyuan/web_book/book_chapter_list.dart';

XiaoshuoBookChapter chapter(String title, String url) => XiaoshuoBookChapter(
    bookUrl: 'https://r57.test/book', url: url, title: title);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('R57-01 evalNullable 顶层求值', () {
    test('空串仍是有效返回值，undefined/null 才是 absent', () {
      final e = JsEngine();
      final empty = e.evalNullable("''");
      expect(empty.failed, false);
      expect(empty.value, '');
      expect(e.evalNullable('null').value, isNull);
      expect(e.evalNullable('undefined').value, isNull);
      expect(e.evalNullable('var only = 1;').value, isNull);
      expect(e.evalNullable("'null'").value, 'null');
      expect(e.evalNullable('42').value, '42');
      e.dispose();
    });

    test('作用域内顶层 var/function 跨次可见，结束后撤掉且保留预置', () {
      final e = JsEngine();
      e.beginSharedTopLevelScope();
      expect(e.evalNullable("var shared = 'S';", bindings: {'i': 1}).value,
          isNull);
      expect(e.evalNullable('shared + i', bindings: {'i': 2}).value, 'S2');
      expect(
          e
              .evalNullable("function scopedFn(t) { return shared + ':' + t; } "
                  "scopedFn('a')", bindings: {'i': 3})
              .value,
          'S:a');
      expect(e.eval('typeof scopedFn'), 'function');
      e.endSharedTopLevelScope();
      expect(e.eval('typeof shared'), 'undefined');
      expect(e.eval('typeof scopedFn'), 'undefined');
      expect(e.eval('typeof java'), 'object');
      expect(e.eval('typeof source'), 'object');
      // 作用域外再声明同名变量，不影响引擎继续工作。
      expect(e.evalNullable("var shared = 'T'; shared").value, 'T');
      e.dispose();
    });

    test('没有开启共享作用域时 evalNullable 的顶层声明仍按引擎语义保留', () {
      final e = JsEngine();
      expect(e.evalNullable("var plain = 'P'; plain").value, 'P');
      expect(e.eval('plain'), 'P');
      e.dispose();
    });
  });

  group('R57-01 formatJs 整轮共享顶层声明', () {
    test('var 与 function 声明跨章延续，整轮结束后不泄漏', () {
      final ctx = ShuyuanSourceContext('r57-shared');
      ShuyuanSourceContext.run(ctx, () {
        final chapters = [
          chapter('A', 'https://r57.test/a'),
          chapter('B', 'https://r57.test/b'),
          chapter('C', 'https://r57.test/c'),
        ];
        BookChapterList.applyFormatJs(chapters, r'''
var prefix = (typeof prefix === 'undefined' ? '' : prefix) + 'x';
function tag(t) { return prefix + ':' + t; }
chapter.title = tag(chapter.title);
''');
        expect(
            chapters.map((c) => c.title).toList(), ['x:A', 'xx:B', 'xxx:C']);
        // 整轮结束：formatJs 的临时声明不能留在池化引擎里。
        final engine = JsEngine.forSource('r57-shared');
        expect(engine.eval('typeof prefix'), 'undefined');
        expect(engine.eval('typeof tag'), 'undefined');
        expect(engine.eval('typeof java'), 'object');
        // 下一轮重新开始：prefix 回到未定义。
        final again = [chapter('D', 'https://r57.test/d')];
        BookChapterList.applyFormatJs(again, r'''
var prefix = (typeof prefix === 'undefined' ? '' : prefix) + 'y';
chapter.title = prefix + ':' + chapter.title;
''');
        expect(again.single.title, 'y:D');
        expect(engine.eval('typeof prefix'), 'undefined');
        JsEngine.resetPoolForTest();
      });
    });

    test('返回空串仍覆盖标题，null/undefined 不覆盖', () {
      final a = [chapter('A', 'https://r57.test/a')];
      BookChapterList.applyFormatJs(a, "''");
      expect(a.single.title, '');
      final b = [chapter('B', 'https://r57.test/b')];
      BookChapterList.applyFormatJs(b, 'null');
      expect(b.single.title, 'B');
      final c = [chapter('C', 'https://r57.test/c')];
      BookChapterList.applyFormatJs(c, 'undefined');
      expect(c.single.title, 'C');
    });
  });

  group('R57-02 重放轮恢复绑定初始值', () {
    test('charset 重放：脚本对 title/chapter 的修改不进入下一轮输入', () {
      final ch = chapter('T', 'https://r57.test/t');
      BookChapterList.applyFormatJs([ch], r'''
title = title + '!';
var bytes = java.strToBytes('中文', 'gbk');
chapter.title = chapter.title + '#' + (title === 'T!' ? 'y' : 'n');
''');
      expect(ch.title, 'T#y');
    });

    test('charset 重放：gInt 自增不叠加', () {
      final chapters = [
        chapter('A', 'https://r57.test/a'),
        chapter('B', 'https://r57.test/b'),
      ];
      BookChapterList.applyFormatJs(chapters, r'''
gInt = gInt + 1;
var bytes = java.strToBytes('中文', 'gbk');
chapter.title = chapter.title + '#' + gInt;
''');
      expect(chapters.map((c) => c.title).toList(), ['A#1', 'B#2']);
    });

    test('引擎层：重放轮前后 chapter 绑定回到本轮初始值', () {
      final e = JsEngine();
      final out = e.evalNullable(
          "chapter.title = chapter.title + '!';"
          "var b = java.strToBytes('中文', 'gbk');"
          "chapter.title",
          bindings: {
            'chapter': {'title': 'X', 'url': 'https://r57.test/x'},
          });
      expect(out.failed, false);
      expect(out.value, 'X!');
      e.dispose();
    });
  });
}
