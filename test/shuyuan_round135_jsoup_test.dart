/// §135 对齐回归（jsoup 1.16.2 真实 jar 探针 + Java Matcher 口径）：
/// 块尾补空格认行内兄弟、属性选择器大小写/trim、`:matches*` 与 `[attr~=]`
/// 走 Java 正则翻译、`script:containsData` 根自身、`:empty` 首节点判空、
/// `##regex##replacement` 的反斜杠消费。
///
/// 期望值均来自 `_tmp/jsoup_probe/ProbeRound135.java` 在 jsoup 1.16.2 上
/// 对同一份合成 HTML 的实测输出。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_jsoup.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';

AnalyzeRule _rule(String html) => AnalyzeRule()
  ..setContent(html, 'http://example.com/')
  ..setBaseUrl('http://example.com/');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('§135.3.1 @text 块尾补空格认行内元素兄弟', () {
    const html = '<html><body>'
        '<div id="p-span"><p>A</p><span>B</span></div>'
        '<div id="div-b"><div>A</div><b>B</b></div>'
        '<div id="div-unknown"><div>A</div><unknown>B</unknown></div>'
        '<div id="div-comment"><div>A</div><!--x--><span>B</span></div>'
        '<div id="div-block"><div>A</div><div>B</div></div>'
        '<div id="div-text"><div>A</div>Two<b>C</b></div>'
        '<div id="inline-inline"><span>A</span><b>B</b></div>'
        '<div id="br"><p>A</p><br><span>B</span></div>'
        '<div id="tail3"><p>A</p><span>B</span><span>C</span></div>'
        '</body></html>';

    test('块级后接 formatAsBlock=false 的行内元素补空格', () {
      final a = AnalyzeByJsoup(html);
      expect(a.getStringList('#p-span@text'), ['A B']);
      expect(a.getStringList('#div-b@text'), ['A B']);
      expect(a.getStringList('#br@text'), ['A B']);
      expect(a.getStringList('#div-block@text'), ['A B']);
    });

    test('未知标签（formatAsBlock=true）与注释不补空格；行内后不补', () {
      final a = AnalyzeByJsoup(html);
      expect(a.getStringList('#div-unknown@text'), ['AB']);
      expect(a.getStringList('#div-comment@text'), ['AB']);
      expect(a.getStringList('#inline-inline@text'), ['AB']);
      expect(a.getStringList('#div-text@text'), ['A TwoC']);
      expect(a.getStringList('#tail3@text'), ['A BC']);
    });

    test(':contains 按补空格后的 text() 匹配', () {
      final a = AnalyzeByJsoup(html);
      expect(a.getStringList('#p-span:contains(A B)@id'), ['p-span']);
      expect(a.getStringList('#p-span:contains(AB)@id'), isEmpty);
    });
  });

  group('§135.3.2 属性选择器大小写与 trim（jsoup 默认忽略大小写）', () {
    const html = '<html><body><div id="root">'
        '<span id="i1" data-x=" abc "></span>'
        '<span id="i2" data-x="ABC"></span>'
        '<span id="i3" data-x="ABC def"></span>'
        '<span id="i4" data-x=""></span>'
        '<span id="i5" data-x="xabcx"></span>'
        '<span id="i6" data-x="a1b2"></span>'
        '<span id="c1" data-k="foo" class="one two"></span>'
        '<span id="c2" data-k="FOO"></span>'
        '<span id="c3" data-k="bar"></span>'
        '</div></body></html>';
    final a = AnalyzeByJsoup(html);

    test('= 忽略大小写且实际值/查询值两侧 trim；引号不保留大小写', () {
      expect(a.getStringList('span[data-x=ABC]@id'), ['i1', 'i2']);
      expect(a.getStringList('span[data-x=abc]@id'), ['i1', 'i2']);
      expect(a.getStringList("span[data-x='ABC']@id"), ['i1', 'i2']);
      expect(a.getStringList('span[data-x=" abc "]@id'), ['i1', 'i2']);
      expect(a.getStringList('span[data-x="abc "]@id'), ['i1', 'i2']);
    });

    test(r'^= / $= 忽略大小写但查询值不 trim；*= 查询值 trim', () {
      expect(a.getStringList('span[data-x^=ab]@id'), ['i2', 'i3']);
      expect(a.getStringList('span[data-x^=" abc"]@id'), ['i1']);
      expect(a.getStringList(r'span[data-x$=bc]@id'), ['i2']);
      expect(a.getStringList(r'span[data-x$="bc "]@id'), ['i1']);
      expect(a.getStringList(r"span[data-x$='F']@id"), ['i3']);
      expect(a.getStringList('span[data-x*=B]@id'), ['i1', 'i2', 'i3', 'i5', 'i6']);
      expect(a.getStringList('span[data-x*=" B "]@id'), ['i1', 'i2', 'i3', 'i5', 'i6']);
    });

    test('!= 忽略大小写、只 trim 查询值；缺属性按空串', () {
      expect(a.getStringList('span[data-x!=ABC]@id'),
          ['i1', 'i3', 'i4', 'i5', 'i6', 'c1', 'c2', 'c3']);
      expect(a.getStringList('span[data-x!=""]@id'), ['i1', 'i2', 'i3', 'i5', 'i6']);
      expect(a.getStringList('span[data-x!=xyz]@id'),
          ['i1', 'i2', 'i3', 'i4', 'i5', 'i6', 'c1', 'c2', 'c3']);
      expect(a.getStringList('span[data-x!=" abc "]@id'),
          ['i1', 'i3', 'i4', 'i5', 'i6', 'c1', 'c2', 'c3']);
    });

    test('~= 正则默认区分大小写，内嵌 (?i) 忽略', () {
      expect(a.getStringList('span[data-x~=abc]@id'), ['i1', 'i5']);
      expect(a.getStringList('span[data-x~=(?i)abc]@id'), ['i1', 'i2', 'i3', 'i5']);
      expect(a.getStringList(r'span[data-x~=^abc$]@id'), isEmpty);
    });
  });

  group('§135.3.3 :matches* 与 [attr~=] 走 Java 正则翻译', () {
    const html = '<html><body><ul id="rx">'
        '<li id="r1">first</li><li id="r2">SECOND</li><li id="r3">a.b</li>'
        '<li id="r4">axb</li><li id="r5">abc123</li><li id="r6">中文Alpha</li>'
        '<li id="r7">Upper&lt;Case&gt;</li></ul>'
        '<div id="dot">a\nb</div>'
        '<div id="sc"><script>var x=1;</script></div>'
        '<script id="sc2">var videoUrl="x";</script>'
        '<style id="st">p{color:red}</style>'
        '</body></html>';
    final a = AnalyzeByJsoup(html);

    test('整段标志 (?i) / (?s) / 作用域标志', () {
      expect(a.getStringList('li:matches((?i)second)@id'), ['r2']);
      expect(a.getStringList('li:matches((?i)first|second)@id'), ['r1', 'r2']);
      expect(a.getStringList(r'li:matches((?s)^a.b$)@id'), ['r3', 'r4']);
      expect(a.getStringList('#dot:matches((?s)a.b)@id'), ['dot']);
      expect(a.getStringList('li:matches((?i)upper)@id'), ['r7']);
    });

    test(r'占有量词 \d++、\Q…\E、\p{Lu} 不再整条零命中', () {
      expect(a.getStringList(r'li:matches(\d++)@id'), ['r5']);
      expect(a.getStringList(r'li:matches(^\Qa.b\E$)@id'), ['r3']);
      expect(a.getStringList(r'li:matches(^\p{Lu}+$)@id'), ['r2']);
    });

    test('matchesWholeText / matchesOwn 共用同一翻译', () {
      expect(a.getStringList(r'li:matchesWholeText(^first$)@id'), ['r1']);
      expect(a.getStringList(r'li:matchesOwn(^first$)@id'), ['r1']);
    });

    test(r'[attr~=] 正则支持内联标志与锚点', () {
      const h = '<html><body>'
          '<span id="i1" data-x=" abc "></span>'
          '<span id="i2" data-x="ABC"></span>'
          '<span id="i3" data-x="ABC def"></span>'
          '<span id="i4" data-x=""></span>'
          '<span id="i5" data-x="xabcx"></span>'
          '<span id="i6" data-x="a1b2"></span>'
          '</body></html>';
      final b = AnalyzeByJsoup(h);
      expect(b.getStringList('span[data-x~=abc]@id'), ['i1', 'i5']);
      expect(b.getStringList('span[data-x~=(?i)abc]@id'), ['i1', 'i2', 'i3', 'i5']);
      expect(b.getStringList(r'span[data-x~=^abc$]@id'), isEmpty);
    });
  });

  group('§135.3.4 script/style 自身作根时 data() 非空', () {
    const html = '<html><body>'
        '<div id="sc"><script id="sc1">var x=1;</script></div>'
        '<script id="sc2">var videoUrl="x";</script>'
        '<style id="st">p{color:red}</style>'
        '</body></html>';
    final a = AnalyzeByJsoup(html);

    test(':containsData 命中 script/style 自身', () {
      expect(a.getStringList('script:containsData(var)@id'), ['sc1', 'sc2']);
      expect(a.getStringList('#sc:containsData(var)@id'), ['sc']);
      expect(a.getStringList('#sc2:containsData(videoUrl)@id'), ['sc2']);
      expect(a.getStringList('style:containsData(color)@id'), ['st']);
      expect(a.getStringList('#st:containsData(color)@id'), ['st']);
    });
  });

  group('§135.3.5 :empty 首节点判空（空白文本/注释判空，元素/DataNode 非空）', () {
    const html = '<html><body><div id="ee">'
        '<span id="e1"></span><span id="e2"> </span><span id="e3"><i></i></span>'
        '<span id="e4"><!--c--></span><span id="e5"> <b></b></span>'
        '<span id="e6"><b></b> </span><span id="e7"><b>x</b></span>'
        '<span id="e8">\u00a0</span><span id="e9"><script> </script></span>'
        '<span id="e10"><script></script></span>'
        '<span id="e11">\t\n\f\r </span><span id="e12">\u000b</span>'
        '</div></body></html>';
    final a = AnalyzeByJsoup(html);

    test('命中：空/ASCII 空白文本/注释/首节点空白文本后跟元素', () {
      expect(a.getStringList('#ee > span:empty@id'), ['e1', 'e2', 'e4', 'e5', 'e11']);
    });

    test('不命中：首节点元素/NBSP/VT/script（含空 script 的 DataNode）', () {
      for (final id in ['e3', 'e6', 'e7', 'e8', 'e9', 'e10', 'e12']) {
        expect(a.getStringList('#$id:empty@id'), isEmpty, reason: id);
      }
    });
  });

  group(r'§135.3.6 ##regex##replacement 反斜杠消费（Java Matcher）', () {
    const html = '<div id="x">x</div>';

    test(r'\n → n、\. → .、\$ → $、\\ → \', () {
      expect(_rule(html).getString(r'#x@text##x##\n'), 'n');
      expect(_rule(html).getString(r'#x@text##x##\.'), '.');
      expect(_rule(html).getString(r'#x@text##x##\$'), r'$');
      expect(_rule(html).getString(r'#x@text##x##\\'), r'\');
    });

    test(r'末尾孤立 \ 抛错回退：普通分支字面量替换、replaceFirst 返回替换原文', () {
      expect(_rule(html).getString(r'#x@text##x##a\'), r'a\');
      expect(_rule(html).getString(r'#x@text##x##a\###'), r'a\');
    });

    test(r'分组引用与反斜杠可混用：$1\n → 组1 + n', () {
      const h = '<div id="y">abc123</div>';
      expect(_rule(h).getString(r'#y@text##(\d+)##$1\n'), 'abc123n');
    });
  });
}
