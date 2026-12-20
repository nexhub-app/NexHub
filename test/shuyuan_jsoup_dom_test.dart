/// org.jsoup.Jsoup.parse 与最小 DOM/CSS 选择器互操作测试。
///
/// 书源脚本（发现页/列表/目录/正文的 @js: 规则）大量使用 Rhino 直调
/// jsoup：`Jsoup.parse(html).select(...).get(i).text()/attr()`。QuickJS
/// 沙箱需提供同形 API。全部断言基于合成 HTML，不访问网络。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/web_book/web_book_types.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _html = '''
<html><body>
<div id="main" class="box list">
  <ul class="items">
    <li class="item" data-id="1"><a href="/a"> 标题 <b>一</b> </a></li>
    <li class="item hot" data-id="2"><a href="/b">标题二</a></li>
  </ul>
  <p>段落 <span>文本</span></p>
</div>
</body></html>
''';

String _doc() => 'var doc = org.jsoup.Jsoup.parse(${jsonEncode(_html)});\n';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  setUp(ShuyuanSourceContext.resetForTest);

  test('Jsoup.parse + select/get/first/size/text/attr', () {
    final e = JsEngine();
    final d = _doc();
    expect(e.eval("${d}doc.select('li.item a').size()"), '2');
    expect(e.eval("${d}doc.select('li.item a').get(0).text()"), '标题 一');
    expect(e.eval("${d}doc.select('a').first().attr('href')"), '/a');
    expect(e.eval("${d}doc.select('a').get(1).attr('href')"), '/b');
    expect(e.eval("${d}doc.select('a').get(0).attr('missing')"), '');
    expect(e.eval("${d}doc.select('li').get(1).text()"), '标题二');
    expect(e.eval("${d}doc.select('p').text()"), '段落 文本');
    expect(e.eval("${d}doc.select('li.item').eachText().join('|')"),
        '标题 一|标题二');
  });

  test('CSS：id/class/属性/组合器/伪类', () {
    final e = JsEngine();
    final d = _doc();
    expect(e.eval("${d}doc.select('#main .item.hot').attr('data-id')"), '2');
    expect(e.eval("${d}doc.select('ul > li:nth-child(2)').size()"), '1');
    expect(e.eval("${d}doc.select('li:first-child').attr('data-id')"), '1');
    expect(e.eval("${d}doc.select('li:last-child').attr('data-id')"), '2');
    expect(
        e.eval("${d}doc.select('li[data-id=2] a').text()"), '标题二');
    expect(e.eval("${d}doc.select('li[data-id^=1]').size()"), '1');
    expect(e.eval("${d}doc.select('a[href*=b]').size()"), '1');
    expect(e.eval("${d}doc.select('a[href\$=/b]').size()"), '1');
    expect(e.eval("${d}doc.select('li:not(.hot)').size()"), '1');
    expect(e.eval("${d}doc.select('li:contains(标题二)').size()"), '1');
    expect(e.eval("${d}doc.select('li:eq(1)').attr('data-id')"), '2');
    expect(
        e.eval("${d}doc.select('li:first-child + li').attr('data-id')"),
        '2');
    expect(
        e.eval("${d}doc.select('ul li, p span').size()"), '3');
  });

  test('Element/Elements：html/outerHtml/parent/hasClass/forEach', () {
    final e = JsEngine();
    final d = _doc();
    expect(e.eval("${d}doc.select('a').first().html().indexOf('<b>一</b>') >= 0"),
        'true');
    expect(
        e.eval(
            "${d}doc.select('a').first().outerHtml().indexOf('href=\"/a\"') >= 0"),
        'true');
    expect(e.eval("${d}doc.select('a').first().parent().tagName()"), 'li');
    expect(e.eval("${d}doc.select('li').get(1).hasClass('hot')"), 'true');
    expect(
        e.eval('${d}var n=0; doc.select("li.item").forEach('
            'function(el){ n += el.select("a").size(); }); n'),
        '2');
    expect(e.eval("${d}doc.select('li.item a').get(0).ownText()"), '标题');
  });

  test('Element.remove 后文档中不再命中', () {
    final e = JsEngine();
    final d = _doc();
    expect(
        e.eval('${d}doc.select("li").get(1).remove();'
            'doc.select("li").size()'),
        '1');
  });

  test('parseBodyFragment 与 Packages.org.jsoup.Jsoup.parse', () {
    final e = JsEngine();
    expect(
        e.eval(
            'org.jsoup.Jsoup.parseBodyFragment("<span class=\\"x\\">片段</span>")'
            '.select("span.x").text()'),
        '片段');
    expect(
        e.eval(
            'Packages.org.jsoup.Jsoup.parse("<div><i>A</i></div>")'
            '.select("i").text()'),
        'A');
    // 片段语义：外壳仍在，但 title/meta 等一律留在 body，不提到 head。
    expect(
        e.eval('org.jsoup.Jsoup.parseBodyFragment('
            '"<title>T</title><p>A</p>").select("body > title").size()'),
        '1');
    expect(
        e.eval('org.jsoup.Jsoup.parseBodyFragment('
            '"<title>T</title><p>A</p>").select("head > title").size()'),
        '0');
    expect(
        e.eval('org.jsoup.Jsoup.parse('
            '"<title>T</title><p>A</p>").select("head > title").size()'),
        '1');
  });

  test('connect().get() 与 java.get().parse() 返回可查询 Document', () {
    final ctx = ShuyuanSourceContext('src_jsoup_doc')
      ..ajaxCache['https://x.com/page'] = _html
      // Jsoup connect / java.get(url) 走替换头语义：不叠加源头，且不跟随
      // 重定向（选项串随键保留）。
      ..ajaxCache['https://x.com/page,{"_syHeaderMode":"replace"}'] = _html
      ..ajaxCache['https://x.com/page,'
              '{"followRedirects":false,"_syHeaderMode":"replace"}'] = _html;
    ShuyuanSourceContext.run(ctx, () {
      final e = JsEngine.forSource(ctx.sourceId);
      expect(
          e.eval('org.jsoup.Jsoup.connect("https://x.com/page")'
              '.get().select("li.item").size()'),
          '2');
      expect(
          // legado JsExtensions.get 只有 (url, headers[, timeout]) 重载；
          // 单参 java.get 是 AnalyzeRule.get 的变量查询，不发请求。
          e.eval('java.get("https://x.com/page", {}).parse()'
              '.select("a").first().text()'),
          '标题 一');
      e.dispose();
    });
  });

  test('发现脚本：java.ajax 响应经 Jsoup.parse 生成分类', () {
    final ctx = ShuyuanSourceContext('src_jsoup_explore')
      ..ajaxCache['https://x.com/list'] = '''
<html><body><div class="nav">
<a class="cat" href="/c/1">玄幻</a><a class="cat" href="/c/2">都市</a>
</div></body></html>''';
    ShuyuanSourceContext.run(ctx, () {
      const js = '''
var doc = org.jsoup.Jsoup.parse(java.ajax("https://x.com/list"));
var out = [];
doc.select("a.cat").forEach(function (a) {
  out.push({title: a.text(), url: a.attr("href")});
});
JSON.stringify(out);
''';
      final kinds = parseExploreKinds('@js:$js');
      expect(kinds.map((k) => k.title).toList(), <String>['玄幻', '都市']);
      expect(kinds[1].url, '/c/2');
    });
  });

  test('abs: 对 ?query / #frag 保留 base 路径（jsoup 1.16.2 同口径，审计 §113）',
      () {
    final e = JsEngine();
    String abs(String base, String href) => e.eval(
        'org.jsoup.Jsoup.parse(${jsonEncode('<a href="$href">x</a>')}, '
        '${jsonEncode(base)}).selectFirst("a").attr("abs:href")');
    expect(abs('http://site/dir/page?old=1', '?new=2'),
        'http://site/dir/page?new=2');
    expect(abs('http://site/dir/page?old=1', '#new'),
        'http://site/dir/page?old=1#new');
    expect(abs('http://site/dir/page?old=1#oldf', '#new'),
        'http://site/dir/page?old=1#new');
    expect(abs('http://site/dir/page?old=1#oldf', '?new=2#f'),
        'http://site/dir/page?new=2#f');
    expect(abs('http://site', '?x=1'), 'http://site/?x=1');
    expect(abs('http://site/dir/page?old=1', '../../x'), 'http://site/x');
  });

  group('选择器逐段位置伪类 / :has 相对写法 / HTML4 实体', () {
    const html = '''
<html><body>
<section><h3>h</h3><div class="x"><span>s1</span></div>
<div class="x"><span>s2</span></div></section>
<section><div class="x"><span>s3</span></div></section>
<div id="n"><p><span>deep</span></p></div>
<p class="ent">&euro;&Alpha;&nbsp;&apos;</p>
</body></html>
''';

    test(':has(> sel) 只认直接子元素，+ / ~ 认相邻与后续兄弟', () {
      final e = JsEngine();
      final d = 'var doc = org.jsoup.Jsoup.parse(${jsonEncode(html)});\n';
      expect(e.eval("${d}doc.select('div:has(> span)').size()"), '3');
      expect(e.eval("${d}doc.select('div:has(span)').size()"), '4');
      expect(
          e.eval("${d}doc.select('section:has(+ section)').size()"), '1');
      expect(e.eval("${d}doc.select('h3:has(+ div)').size()"), '1');
    });

    test(':eq/:gt/:lt 在非末段也生效（同级 0 起索引）', () {
      final e = JsEngine();
      final d = 'var doc = org.jsoup.Jsoup.parse(${jsonEncode(html)});\n';
      expect(e.eval("${d}doc.select('div.x:eq(0)').text()"), 's3');
      expect(e.eval("${d}doc.select('div.x:eq(1)').text()"), 's1');
      expect(e.eval("${d}doc.select('div.x:eq(0) span').text()"), 's3');
      expect(e.eval("${d}doc.select('div.x:gt(0) span').size()"), '2');
      expect(e.eval("${d}doc.select('div.x:lt(1) span').size()"), '1');
      expect(e.eval("${d}doc.select('div.x:first').text()"), 's3');
    });

    test('命名实体按 HTML4 全集还原（区分大小写）', () {
      final e = JsEngine();
      final d = 'var doc = org.jsoup.Jsoup.parse(${jsonEncode(html)});\n';
      // text() 把 &nbsp; 折成空格；大小写不同的 &Alpha;/&alpha; 是两个实体。
      expect(e.eval("${d}doc.select('p.ent').text()"), "€Α '");
      expect(
          e.eval("${d}doc.select('p.ent').text().indexOf('&euro;')"), '-1');
    });
  });

  group('属性选择器大小写/trim 与 Java 正则方言（§136.5① 对齐 §135.3.2/§135.3.3）',
      () {
    const html = '''
<html><body>
<div id="r">
<span data-x=" abc ">i1</span>
<span data-x="ABC">i2</span>
<span data-x="ABC def">i3</span>
<span data-x="">i5</span>
</div>
<div id="m">
<p>Second</p><p>second</p><p>SECOND</p><p>a.b</p><p>m4</p><p>m6</p>
</div>
<div id="l"><span lang="EN">en</span><span lang="en-US">us</span></div>
</body></html>
''';

    test('属性 =/!=/^=/\$=/*=/|= 默认忽略大小写，= 两侧 trim，s 强制区分', () {
      final e = JsEngine();
      final d = 'var doc = org.jsoup.Jsoup.parse(${jsonEncode(html)});\n';
      String n(String css) =>
          e.eval("${d}doc.select(${jsonEncode(css)}).size()");
      expect(n('#r span[data-x=ABC]'), '2');
      expect(n('#r span[data-x="ABC"]'), '2');
      expect(n('#r span[data-x=ABC s]'), '1');
      expect(n('#r span[data-x^=ABC]'), '2');
      expect(n('#r span[data-x\$=def]'), '1');
      expect(n('#r span[data-x*=ABC]'), '3');
      expect(n('#r span[data-x!=ABC]'), '3');
      expect(n('#r span[data-x!=abc s]'), '4');
      expect(n('#l span[lang|=en]'), '2');
      expect(n('#l span[lang|=EN s]'), '1');
      expect(n('#r span[data-x]'), '4');
      expect(n('#r span[data-x=""]'), '1');
    });

    test(r'[attr~=…] 与 :matches* 走 Java 正则方言（内联标志/\Q…\E/占有量词/\p{…}）',
        () {
      final e = JsEngine();
      final d = 'var doc = org.jsoup.Jsoup.parse(${jsonEncode(html)});\n';
      String n(String css) =>
          e.eval("${d}doc.select(${jsonEncode(css)}).size()");
      expect(n(r'#r span[data-x~=(?i)^abc$]'), '1');
      expect(n(r'#r span[data-x~=(?i)abc]'), '3');
      expect(n(r'#r span[data-x~=^ABC$]'), '1');
      expect(n(r'#m p:matches((?i)^second$)'), '3');
      expect(n(r'#m p:matches((?s).)'), '6');
      expect(n(r'#m p:matches(\Qa.b\E)'), '1');
      expect(n(r'#m p:matches(\p{L}+)'), '6');
      expect(n(r'#m p:matches(\d++)'), '2');
      expect(n(r'#m p:matches([)'), '0');
      expect(n(r'#m p:matchesOwn((?i)^second$)'), '3');
    });
  });
}
