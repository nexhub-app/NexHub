/// jsoup 伪选择器兼容层回归：`:nth-child / :nth-of-type / :eq / :gt / :lt /
/// :not / :is / *-of-type / :root / :containsOwn / :matches / :empty` 以及
/// jsoup 扩展属性段 `[attr!=v]`、`[attr=v i]`。package:html 的
/// querySelectorAll 不支持这些伪类（部分直接抛 UnimplementedError 被静默
/// 吞掉），导致 legado 书源目录/列表规则大面积「命中 0 元素」。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_jsoup.dart';

String _html() {
  return '''
<html><body>
<div id="list">
  <ul class="toc">
    <li><a href="/1">第一章 开端</a></li>
    <li><a href="/2">第二章 转折</a></li>
    <li><a href="/3">第三章 终局</a></li>
  </ul>
  <ul class="toc">
    <li><a href="/4">第四章 重逢</a></li>
    <li><a href="/5">第五章 尾声</a></li>
  </ul>
  <div id="mixed">
    <a href="/a1">甲</a><span>说明</span><a href="/a2">乙</a><p></p>
  </div>
  <p class="own">作者：李四<span>注</span></p>
</div>
</body></html>
''';
}

String _html2() {
  return '''
<html><body>
<div id="box">
  <p class="t">甲</p>
  <p>乙</p>
  <p class="t">丙</p>
  <span>说明</span>
  <a href="/x1" data-k="One">一</a>
  <a href="/x2">二</a>
  <a href="/x3" data-k="two">三</a>
  <section><p>四</p></section>
</div>
</body></html>
''';
}

String _html3() {
  return '''
<html><body>
<div id="d1"><script>var t = "alpha42";</script><p id="dp1">A</p></div>
<div id="w1">前<span>中</span>后<br>尾</div>
<div id="pv"><pre id="pre1">a
  b</pre><p id="pp">x</p></div>
<a href="/x/1" data-k="One">1</a><a href="/ChApTer/2" data-k="two">2</a>
<span data-x="a b">3</span>
</body></html>
''';
}

AnalyzeByJsoup _a() => AnalyzeByJsoup(_html());
void main() {
  test(':nth-child(n) 子元素序号（1 起）', () {
    expect(_a().getStringList('ul:nth-child(2) > li > a@href'), ['/4', '/5']);
    expect(_a().getStringList('#list > ul:nth-child(1) > li > a@href'),
        ['/1', '/2', '/3']);
    expect(_a().getStringList('li:nth-child(2) > a@text'),
        ['第二章 转折', '第五章 尾声']);
  });

  test(':nth-child(an+b) / odd / even', () {
    expect(_a().getStringList('li:nth-child(2n+1) > a@href'),
        ['/1', '/3', '/4']);
    expect(_a().getStringList('li:nth-child(odd) > a@href'), ['/1', '/3', '/4']);
    expect(_a().getStringList('li:nth-child(even) > a@href'), ['/2', '/5']);
    expect(_a().getStringList('li:nth-child(-n+2) > a@href'),
        ['/1', '/2', '/4', '/5']);
  });

  test(':nth-of-type / :nth-last-child', () {
    expect(_a().getStringList('#mixed > a:nth-of-type(2)@href'), ['/a2']);
    expect(_a().getStringList('#mixed > a:nth-child(2)@href'), isEmpty);
    expect(_a().getStringList('li:nth-last-child(1) > a@href'), ['/3', '/5']);
  });

  test(':eq / :gt / :lt 同级索引（0 起，支持负数）', () {
    expect(_a().getStringList('li:eq(1) > a@href'), ['/2', '/5']);
    expect(_a().getStringList('li:eq(-1) > a@href'), ['/3', '/5']);
    expect(_a().getStringList('li:gt(1) > a@href'), ['/3']);
    expect(_a().getStringList('li:lt(1) > a@href'), ['/1', '/4']);
    expect(_a().getStringList('li:gt(-2) > a@href'), ['/3', '/5']);
  });

  test(':containsOwn 仅匹配自身文本', () {
    expect(_a().getStringList('p:containsOwn(作者)@text'), ['作者：李四注']);
    expect(_a().getStringList('p:containsOwn(注)@text'), isEmpty);
  });

  test(':matches / :matchesOwn 正则', () {
    expect(_a().getStringList('a:matchesOwn(第[一三]章)@href'), ['/1', '/3']);
    expect(_a().getStringList('p:matches(作者)@class'), ['own']);
  });

  test(':empty', () {
    expect(_a().getStringList('#mixed > p:empty@html'), ['<p></p>']);
    expect(_a().getStringList('#mixed > span:empty@html'), isEmpty);
  });

  test('与 :contains / 组合器 / :not 叠加', () {
    expect(_a().getStringList('ul:nth-child(2) li:contains(四) > a@href'),
        ['/4']);
    expect(_a().getStringList('#list > ul:nth-child(1) > li:last-child > a@href'),
        ['/3']);
    expect(_a().getStringList('li:not(:nth-child(2)) > a@href'),
        ['/1', '/3', '/4']);
  });

  test(':has 内嵌 nth 伪类', () {
    expect(_a().getStringList('ul:has(li:nth-child(3)) > li:nth-child(1) > a@href'),
        ['/1']);
  });

  test(':is(选择器列表) 任一命中', () {
    final a = AnalyzeByJsoup(_html2());
    expect(a.getStringList('p:is(.t, :contains(四))@text'), ['甲', '丙', '四']);
    // 参数带祖先组合器时按文档级求值（父元素作用域查不到祖先）
    expect(a.getStringList('p:is(#box > section p)@text'), ['四']);
    expect(a.getStringList('div:is(:has(span))@id'), ['box']);
    expect(a.getStringList('a:is([href=/x1], [href=/x3])@href'),
        ['/x1', '/x3']);
  });

  test(':first-of-type / :last-of-type / :only-of-type', () {
    final a = AnalyzeByJsoup(_html2());
    expect(a.getStringList('#box > a:first-of-type@href'), ['/x1']);
    expect(a.getStringList('#box > a:last-of-type@href'), ['/x3']);
    expect(a.getStringList('#box > span:only-of-type@text'), ['说明']);
    expect(a.getStringList('#box > section > p:only-of-type@text'), ['四']);
    expect(a.getStringList('#box > p:nth-of-type(2)@text'), ['乙']);
    // `:only-child` 与 of-type 不同口径：p 有多个兄弟，均不命中
    expect(a.getStringList('#box > p:only-of-type@text'), isEmpty);
  });

  test(':root 命中 select 的根元素', () {
    expect(_a().getStringList(':root > body > div@id'), ['list']);
    expect(
        _a().getStringList(
            ':root > body > div > ul:first-of-type > li > a@href'),
        ['/1', '/2', '/3']);
  });

  test('[attr!=v] 与大小写标志 i / s', () {
    final a = AnalyzeByJsoup(_html2());
    expect(a.getStringList('a[href!=/x1]@href'), ['/x2', '/x3']);
    expect(a.getStringList('a[data-k=one i]@href'), ['/x1']);
    expect(a.getStringList('a[data-k*=O i]@href'), ['/x1', '/x3']);
    expect(a.getStringList(r'a[data-k$=o]@href'), ['/x3']);
    // 属性缺失也算「不等于」，这是 jsoup 过滤广告位最常用的写法
    expect(a.getStringList('a[data-k!=One]@href'), ['/x2', '/x3']);
    expect(a.getStringList('a[data-k!=ONE i]@href'), ['/x2', '/x3']);
    // `:nth-child(an+b of S)` 是 jsoup 1.18 写法，未实现时宁可空也不能退化成
    // `nth-child(2)` 命中错误元素。
    expect(a.getStringList('li:nth-child(2 of .t)@text'), isEmpty);
  });

  test(':containsData / :containsWholeOwnText / :matchesWhole*', () {
    final a = AnalyzeByJsoup(_html3());
    // `:containsData` 只看 script/style 的数据节点，不看可见文本
    expect(a.getStringList('div:containsData(alpha42)@id'), ['d1']);
    expect(a.getStringList('p:containsData(alpha42)@id'), isEmpty);
    // wholeOwnText 只取直接文本节点：`中` 在 span 里，不算 own
    expect(a.getStringList('#w1:containsWholeOwnText(前后)@id'), ['w1']);
    expect(a.getStringList('#w1:containsWholeOwnText(中)@id'), isEmpty);
    expect(a.getStringList(r'#w1:matchesWholeText(尾$)'), ['前中后 尾']);
    expect(a.getStringList(r'#w1:matchesWholeOwnText(^前后[\s\S]*尾$)@id'),
        ['w1']);
    expect(a.getStringList(r'#w1:matchesWholeOwnText(^前中)'), isEmpty);
  });

  test('[attr^=前缀] 与 [attr~=正则]', () {
    final a = AnalyzeByJsoup(_html3());
    expect(a.getStringList('[^href]@href'), ['/x/1', '/ChApTer/2']);
    expect(a.getStringList('[^datx]@href'), isEmpty);
    // `~=` 按 jsoup 口径当正则 find（区分大小写）
    expect(a.getStringList('a[href~=ChApTer]@href'), ['/ChApTer/2']);
    expect(a.getStringList('a[href~=chapter]@href'), isEmpty);
    expect(a.getStringList('a[href~=/x/]@href'), ['/x/1']);
    expect(a.getStringList('span[data-x~=a b]@text'), ['3']);
    // 引号内是字面值：引号不参与比较
    expect(a.getStringList('a[href!="/x/1"]@href'), ['/ChApTer/2']);
    expect(a.getStringList('a[href~="/x/1"]@href'), ['/x/1']);
    // 正则编译失败时回落到 CSS 分词比较，不抛错也不整条失效
    expect(a.getStringList('span[data-x~=(]@text'), isEmpty);
  });

  test(':header 命中 h1~h6（NexHub 扩展）', () {
    final a = AnalyzeByJsoup(
        '<html><body><div id="hd"><h1>一</h1><h3>三</h3><p>正文</p>'
        '<h7>七</h7></div></body></html>');
    expect(a.getStringList(':header'), ['一', '三']);
    expect(a.getStringList('#hd > :header@text'), ['一', '三']);
    expect(a.getStringList('p:header@text'), isEmpty);
  });

  test(':contains 归一搜索文本（多空格 / 首尾空白 / &nbsp; / 零宽）', () {
    final a = AnalyzeByJsoup('<html><body><p id="x">第一章 开端</p>'
        '<p id="y">a\u00a0b</p><p id="z">a\u200bb</p></body></html>');
    // 多打一个空格、前后带空格都还能命中（jsoup `normaliseWhitespace`）
    expect(a.getStringList('p:contains(第一章  开端)@id'), ['x']);
    expect(a.getStringList('p:contains( 第一章 开端 )@id'), ['x']);
    // &nbsp; 在 text() 里折叠成空格，搜索文本里也按空白归一
    expect(a.getStringList('p:contains(a b)@id'), ['y']);
    expect(a.getStringList('p:contains(a\u00a0b)@id'), ['y']);
    // 零宽空格在 text() 里被丢弃（jsoup `isInvisibleChar`）
    expect(a.getStringList('p:contains(ab)@id'), ['z']);
  });

  test('pre / textarea 保留原始空白', () {
    final a = AnalyzeByJsoup(_html3());
    expect(a.getStringList('#pre1@text'), ['a\n  b']);
    expect(a.getStringList('#pre1@ownText'), ['a\n  b']);
    expect(a.getStringList('#pv@text'), ['a\n  b x']);
  });

  test(':contains 在非末段复合选择器按所在元素过滤（审计 §106.3.5）', () {
    final a = AnalyzeByJsoup('<div><ul>'
        '<li class="hot">最新章节<a href="/1">第一章</a></li>'
        '<li><a href="/2">第二章</a></li>'
        '</ul><p><span>正文</span></p></div>');
    // `:contains` 判定所在 `<li>` 的文本再取其内 `<a>`；旧实现剥掉伪类
    // 后按最终 `<a>` 文本过滤，`<a>` 文本不含「最新章节」→ 恒空。
    expect(a.getStringList('li:contains(最新章节) a@href'), ['/1']);
    expect(a.getStringList('li:contains(最新章节)>a@href'), ['/1']);
    expect(a.getStringList('li:contains(不存在) a@href'), isEmpty);
    // 末段 :contains 语义不变（按最终元素文本）。
    expect(a.getStringList('li a:contains(第一章)@href'), ['/1']);
    expect(a.getStringList('li a:contains(最新章节)@href'), isEmpty);
  });
}
