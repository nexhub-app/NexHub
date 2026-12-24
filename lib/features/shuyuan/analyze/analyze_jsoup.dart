/// CSS / Jsoup 风格规则解析器：支持 `@` 链式选择器、`@text/@html/@owntext` 取值方法、
/// 索引过滤（`.0`、`.0:5`、`[-1,0:2]`）、`tag./class./id.` 前缀及 `&&/||/%%` 复合规则。
library;

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'regex_compat.dart';
import 'rule_analyzer.dart';
import 'source_rule.dart';
import 'string_utils.dart';
import 'xml_dom.dart';

class AnalyzeByJsoup {
  dynamic content;
  final Element _element;

  /// 文档基址，供 `@abs:属性` 解析相对地址（jsoup `Element.attr("abs:x")`）。
  /// 由 [AnalyzeRule] 在每次取分析器时写入当前阶段的请求地址；为空时
  /// `@abs:` 退回原始属性值，不伪造绝对地址。
  String? baseUrl;

  /// `Document` / HTML 字符串解析后的 `<body>`。
  ///
  /// jsoup 的 `Document.text()` 只取 `<body>`；旧实现把 `Document` 解成
  /// `documentElement`（`<html>`）后遍历，无选择器规则（`content: "text"`、
  /// `intro: "text"`）会把 `<head><title>` 的文本一起带出。
  final Element? _body;

  AnalyzeByJsoup._(this.content, this._element, this._body);

  factory AnalyzeByJsoup(dynamic content) {
    if (content is Element) {
      return AnalyzeByJsoup._(content, content, content);
    }
    if (content is Document) {
      final root = content.documentElement!;
      return AnalyzeByJsoup._(content, root, content.body ?? root);
    }
    if (content is String) {
      // legado AnalyzeByJSoup.parse（审计 R26）：`<?xml` 开头（原文判定，
      // 不 trim）走 xmlParser——标签/属性大小写保留、CDATA/自闭合/命名
      // 空间前缀按 XML 语义；xmlParser 解析失败回落 HTML（runCatching）。
      final xmlDoc = tryParseXmlDocument(content);
      if (xmlDoc != null) {
        final root = xmlDocumentRootElement(xmlDoc)!;
        return AnalyzeByJsoup._(content, root, xmlDoc.body ?? root);
      }
      final document = html_parser.parse(content);
      final root = document.documentElement!;
      return AnalyzeByJsoup._(content, root, document.body ?? root);
    }
    final document = html_parser.parse('');
    final root = document.documentElement!;
    return AnalyzeByJsoup._(content, root, document.body ?? root);
  }

  /// 文本取值的目标元素：根 `<html>` 换成 `<body>`（其余元素原样）。
  Element _textTarget(Element el) {
    final body = _body;
    if (body != null && identical(el, _element) && !identical(body, _element)) {
      return body;
    }
    return el;
  }

  // ---- jsoup 取值语义（legado AnalyzeByJSoup 依赖） ----
  //
  // legado 用 jsoup 的 `Element.text()/ownText()/attr()/getElementsByClass()`
  // 取值，package:html 的同名能力语义不同，这里按 jsoup 实测行为逐项对齐：
  //  - `text()`：ASCII 空白（含 &nbsp;）折叠为单空格；块级元素与 `<br>`
  //    在进入时补一个空格，块级元素后紧跟文本节点时在离开时也补一个；
  //    script/style 内容不参与；pre/plaintext/title/textarea 保留原始空白；
  //    U+3000 原样保留，末尾按 ASCII 修剪。
  //  - `ownText()`：只取直接文本节点（同样折叠），`<br>` 补空格，子元素忽略。
  //  - `attr()`：属性名大小写不敏感。
  //  - `class.X`：类名大小写不敏感、含自身；`tag.X`：标签名大小写不敏感、含自身。
  static const Set<String> _jsoupBlockTags = {
    'address', 'applet', 'article', 'aside', 'audio', 'blockquote', 'body',
    'canvas', 'caption', 'center', 'col', 'colgroup', 'dd', 'del', 'details',
    'dir', 'div', 'dl', 'dt', 'fieldset', 'figcaption', 'figure', 'footer',
    'form', 'frame', 'frameset', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'head',
    'header', 'hgroup', 'hr', 'html', 'ins', 'li', 'link', 'listing', 'main',
    'marquee', 'math', 'menu', 'meta', 'nav', 'noframes', 'noscript', 'ol',
    'p', 'plaintext', 'pre', 'script', 'section', 'style', 'svg', 'table',
    'tbody', 'td', 'template', 'tfoot', 'th', 'thead', 'title', 'tr', 'ul',
    'video',
  };

  static const Set<String> _jsoupPreserveTags = {
    'pre',
    'plaintext',
    'title',
    'textarea',
  };

  /// jsoup 1.16.2 `Tag.formatAsBlock()==false` 的已注册标签（`Tag` 静态表
  /// 140 项里非块级/可内联的 80 项）。不在该表里的标签——无论是块级还是
  /// 未注册的自定义标签——`formatAsBlock()` 都是 true（jsoup 对未知标签
  /// 默认 `formatAsBlock = true`）。
  static const Set<String> _jsoupFormatAsBlockFalse = {
    'a', 'abbr', 'acronym', 'address', 'area', 'b', 'base', 'basefont', 'bdi',
    'bdo', 'bgsound', 'big', 'br', 'button', 'cite', 'code', 'command', 'data',
    'datalist', 'del', 'device', 'dfn', 'em', 'embed', 'font', 'h1', 'h2', 'h3',
    'h4', 'h5', 'h6', 'i', 'iframe', 'img', 'input', 'ins', 'kbd', 'keygen',
    'label', 'legend', 'li', 'map', 'mark', 'menuitem', 'meter', 'mi', 'mn',
    'mo', 'msup', 'mtext', 'nobr', 'object', 'optgroup', 'option', 'output',
    'p', 'param', 'pre', 'progress', 'q', 'rb', 'rp', 'rt', 'rtc', 'ruby', 's',
    'samp', 'script', 'select', 'small', 'source', 'span', 'strike', 'strong',
    'style', 'sub', 'summary', 'sup', 'td', 'text', 'textarea', 'th', 'time',
    'title', 'track', 'tt', 'u', 'var', 'wbr',
  };

  static bool _formatAsBlock(String name) =>
      !_jsoupFormatAsBlockFalse.contains(name);

  static bool _isJsoupActualWhitespace(int c) =>
      c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D || c == 0xA0;

  /// jsoup `StringUtil.isInvisibleChar`：零宽空格与软连字符，`text()` 里丢弃。
  static bool _isJsoupInvisibleChar(int c) => c == 0x200B || c == 0xAD;

  // Java `Character.isWhitespace` 的近似（class 属性分词用）。
  static bool _isJavaWhitespace(int c) =>
      c == 0x20 || (c >= 0x09 && c <= 0x0D) || c == 0x1C || c == 0x1D ||
      c == 0x1E || c == 0x1F;

  /// jsoup `StringUtil.normaliseWhitespace`：空白连段折叠为单空格，不修剪。
  static String _normaliseJsoupWhitespace(String text) {
    final buf = StringBuffer();
    var lastWasWs = false;
    for (final c in text.codeUnits) {
      if (_isJsoupActualWhitespace(c)) {
        if (lastWasWs) continue;
        buf.write(' ');
        lastWasWs = true;
      } else if (_isJsoupInvisibleChar(c)) {
        // jsoup `appendNormalisedWhitespace` 直接丢弃零宽空格 / 软连字符
        // （`isInvisibleChar`），既不占位也不打断空白折叠判定。
        continue;
      } else {
        buf.writeCharCode(c);
        lastWasWs = false;
      }
    }
    return buf.toString();
  }

  /// jsoup `Element.text()`（legado `getResultLast("text")`）。
  static String _jsoupText(Element root) {
    final out = _JsoupTextBuf();
    void walk(Element el) {
      final name = (el.localName ?? '').toLowerCase();
      final isBlock = _jsoupBlockTags.contains(name);
      if (!out.isEmpty && out.last != 0x20 && (isBlock || name == 'br')) {
        out.write(' ');
      }
      if (name != 'script' && name != 'style') {
        final preserve = _jsoupPreserveTags.contains(name);
        for (final node in el.nodes) {
          if (node is Text) {
            preserve ? out.write(node.text) : out.writeNormalised(node.text);
          } else if (node is Element) {
            walk(node);
          }
        }
      }
      if (isBlock &&
          !out.isEmpty &&
          out.last != 0x20 &&
          _nextSiblingIsTextOrInline(el)) {
        out.write(' ');
      }
    }

    walk(root);
    return StringUtils.trimAscii(out.toString());
  }

  /// jsoup `Element$TextAccumulator.tail`：块元素之后紧跟文本节点，或紧跟
  /// `formatAsBlock()==false` 的行内元素（`<span>`/`<a>`/`<p>` 等）时补一个
  /// 空格；注释、`<script>`/`<style>`、未知标签等不补。
  static bool _nextSiblingIsTextOrInline(Element el) {
    final parent = el.parentNode;
    if (parent == null) return false;
    final nodes = parent.nodes;
    final index = nodes.indexOf(el);
    if (index < 0 || index + 1 >= nodes.length) return false;
    final next = nodes[index + 1];
    if (next is Text) return true;
    if (next is Element) {
      return !_formatAsBlock((next.localName ?? '').toLowerCase());
    }
    return false;
  }

  /// jsoup `Element.ownText()`（legado `getResultLast("ownText")`）。
  static String _jsoupOwnText(Element el) {
    final name = (el.localName ?? '').toLowerCase();
    // jsoup 的 script/style 内容解析为 DataNode（不是 TextNode），ownText 跳过
    if (name == 'script' || name == 'style') return '';
    final out = _JsoupTextBuf();
    final preserve = _jsoupPreserveTags.contains(name);
    for (final node in el.nodes) {
      if (node is Text) {
        preserve ? out.write(node.text) : out.writeNormalised(node.text);
      } else if (node is Element &&
          (node.localName ?? '').toLowerCase() == 'br' &&
          !out.isEmpty &&
          out.last != 0x20) {
        out.write(' ');
      }
    }
    return StringUtils.trimAscii(out.toString());
  }

  /// jsoup `Element.wholeText()`：保留原始空白与换行（不折叠、不 trim），
  /// 供 `:containsWholeText` / `:matchText` 使用。`<br>` 在 wholeText 里是换行
  /// （jsoup `appendNewlineIfBr`），与 `text()` 里记作空格不同。
  static String _jsoupWholeText(Element root) {
    final buf = StringBuffer();
    void walk(Element el) {
      final name = (el.localName ?? '').toLowerCase();
      if (name == 'script' || name == 'style') return;
      if (name == 'br') {
        buf.write('\n');
        return;
      }
      for (final node in el.nodes) {
        if (node is Text) {
          buf.write(node.text);
        } else if (node is Element) {
          walk(node);
        }
      }
    }

    walk(root);
    return buf.toString();
  }

  /// jsoup `Element.wholeOwnText()`：只取直接文本节点，不折叠、不 trim；
  /// 直接子级 `<br>` 记作换行（`appendWholeText` 对 `br` 走 `appendNewlineIfBr`）。
  static String _jsoupWholeOwnText(Element el) {
    final name = (el.localName ?? '').toLowerCase();
    if (name == 'script' || name == 'style') return '';
    final buf = StringBuffer();
    for (final node in el.nodes) {
      if (node is Text) {
        buf.write(node.text);
      } else if (node is Element &&
          (node.localName ?? '').toLowerCase() == 'br') {
        buf.write('\n');
      }
    }
    return buf.toString();
  }

  /// jsoup `Element.data()`：拼接 script/style 的数据节点内容。
  static String _jsoupData(Element root) {
    final buf = StringBuffer();
    // root 自身是 `<script>`/`<style>` 时，其内容就是自己节点下的数据
    // （jsoup `element.data()` 遍历 childNodes 时直接遇到 DataNode）。
    final selfName = (root.localName ?? '').toLowerCase();
    if (selfName == 'script' || selfName == 'style') {
      buf.write(root.text);
    }
    void walk(Element el) {
      for (final node in el.nodes) {
        // jsoup `Element.data()` 同时拼接 `DataNode`（script/style 内容）与
        // `Comment` 节点的数据；普通文本节点不参与。
        if (node is Comment) {
          buf.write(node.data);
          continue;
        }
        if (node is! Element) continue;
        final name = (node.localName ?? '').toLowerCase();
        if (name == 'script' || name == 'style') {
          buf.write(node.text);
        } else {
          walk(node);
        }
      }
    }

    walk(root);
    return buf.toString();
  }

  /// jsoup `TextNode.isBlank()`：整串只由 ASCII 空白 `\t \n \f \r 空格` 组成
  /// （不含 VT、NBSP、全角空格等其它 Unicode 空白）；空串视为空白。
  static bool _isJsoupBlank(String text) {
    for (final c in text.codeUnits) {
      if (c != 0x20 && c != 0x09 && c != 0x0A && c != 0x0C && c != 0x0D) {
        return false;
      }
    }
    return true;
  }

  /// jsoup 1.16.2 `Evaluator.IsEmpty`：注释 / XML 声明 / doctype 不计内容；
  /// 遇到第一个 TextNode 就返回它是否空白（不再看后面的兄弟节点——这是
  /// jsoup 的原样行为：`<div> <span></span></div>` 也命中 `:empty`）；
  /// 其它节点（元素、script/style 的 DataNode）直接判非空。
  static bool _isJsoupEmpty(Element el) {
    final name = (el.localName ?? '').toLowerCase();
    if (name == 'script' || name == 'style') {
      // script/style 的文本在 jsoup 里是 DataNode（extends LeafNode，不是
      // TextNode）：有内容即非空；package:html 把它落成 Text 节点，这里
      // 单独区分。空元素（没有任何子节点）才算 empty。
      return el.nodes.isEmpty;
    }
    for (final node in el.nodes) {
      if (node is Text) return _isJsoupBlank(node.text);
      if (node is Comment || node is DocumentType) continue;
      return false;
    }
    return true;
  }

  /// jsoup `Element.attr()`：属性名大小写不敏感，缺失返回空串。
  static String _attrJsoup(Element el, String name) {
    final direct = el.attributes[name];
    if (direct != null) return direct;
    if (name.isEmpty) return '';
    final lower = name.toLowerCase();
    for (final entry in el.attributes.entries) {
      if (entry.key.toString().toLowerCase() == lower) return entry.value;
    }
    return '';
  }

  /// jsoup `Element.hasAttr()`：属性名大小写不敏感。
  static bool _hasAttrJsoup(Element el, String name) {
    if (name.isEmpty) return false;
    if (el.attributes.containsKey(name)) return true;
    final lower = name.toLowerCase();
    return el.attributes.keys.any((k) => k.toString().toLowerCase() == lower);
  }

  /// jsoup `[^attrPrefix]`：任一属性名以 [prefix] 开头（属性名已小写归一）。
  static bool _hasAttrPrefix(Element el, String prefix) {
    if (prefix.isEmpty) return false;
    final lower = prefix.toLowerCase();
    for (final key in el.attributes.keys) {
      if (key.toString().toLowerCase().startsWith(lower)) return true;
    }
    return false;
  }

  /// `[attr~=v]` 的正则缓存：按「大小写标志 + 原文」缓存编译结果，
  /// 翻译/编译失败缓存 null，由调用方回落到分词比较。
  static final Map<String, RegExp?> _attrValueRegexCache = <String, RegExp?>{};

  /// jsoup `:matches*` / `[attr~=v]` 编译后的 Java 正则缓存（key 带大小写策略）。
  static final Map<String, RegExp?> _jsoupRegexCache = <String, RegExp?>{};

  static RegExp? _attrValueRegex(String value, bool caseInsensitive) {
    final key = '${caseInsensitive ? 'i' : 's'}:$value';
    if (_attrValueRegexCache.containsKey(key)) return _attrValueRegexCache[key];
    final re = _compileJavaRegex(value, forceCaseInsensitive: caseInsensitive);
    // 源站属性值种类有限，超过上限直接整体失效，避免长会话里无限增长。
    if (_attrValueRegexCache.length > 512) _attrValueRegexCache.clear();
    _attrValueRegexCache[key] = re;
    return re;
  }

  /// 把规则原文里的 Java 方言正则翻译并编译成 Dart `RegExp`。
  ///
  /// 内联标志 `(?i)`/`(?s)`/`\Q..\E`/占有量词/`\p{…}` 等经 [RegexCompat]
  /// 就地翻译；无法忠实翻译（如反向引用、不支持的属性类）或编译失败时
  /// 返回 null——调用方按「不匹配」处理（legado 里同样被 catch 吞成空）。
  /// [forceCaseInsensitive] 为 true 时强制不区分大小写（NexHub 的 `i` 标志），
  /// 为 null 时沿用翻译结果的标志位（Java 正则默认区分大小写）。
  static RegExp? _compileJavaRegex(String source, {bool? forceCaseInsensitive}) {
    final key = '${forceCaseInsensitive == true ? 'I' : forceCaseInsensitive == false ? 'S' : 'D'}:$source';
    if (_jsoupRegexCache.containsKey(key)) return _jsoupRegexCache[key];
    RegExp? re;
    try {
      final compat = RegexCompat.translate(source);
      re = RegExp(
        compat.pattern,
        caseSensitive: forceCaseInsensitive == true ? false : compat.caseSensitive,
        dotAll: compat.dotAll,
        multiLine: compat.multiLine,
        unicode: compat.unicode,
      );
    } catch (_) {
      re = null;
    }
    if (_jsoupRegexCache.length > 512) _jsoupRegexCache.clear();
    _jsoupRegexCache[key] = re;
    return re;
  }

  /// jsoup `Element.hasClass()`：大小写不敏感；类名整体等于 class 属性
  /// 或等于其中单个分词均命中。
  static bool _hasClassJsoup(Element el, String className) {
    if (className.isEmpty) return false;
    final attr = _attrJsoup(el, 'class');
    if (attr.isEmpty || attr.length < className.length) return false;
    final want = className.toLowerCase();
    if (attr.length == className.length) return attr.toLowerCase() == want;
    var inClass = false;
    var start = 0;
    for (var i = 0; i < attr.length; i++) {
      if (_isJavaWhitespace(attr.codeUnitAt(i))) {
        if (inClass) {
          if (i - start == className.length &&
              attr.substring(start, i).toLowerCase() == want) {
            return true;
          }
          inClass = false;
        }
      } else if (!inClass) {
        inClass = true;
        start = i;
      }
    }
    return inClass &&
        attr.length - start == className.length &&
        attr.substring(start).toLowerCase() == want;
  }

  /// jsoup `Element.getElementsByClass()`：文档序遍历、含自身。
  static List<Element> _collectByClass(Element root, String className) {
    final result = <Element>[];
    void walk(Element el) {
      if (_hasClassJsoup(el, className)) result.add(el);
      for (final child in el.children) {
        walk(child);
      }
    }

    walk(root);
    return result;
  }

  /// jsoup `Element.getElementsByTag()`：标签名大小写不敏感、含自身。
  static List<Element> _collectByTag(Element root, String tag) {
    final name = tag.trim().toLowerCase();
    final result = <Element>[];
    void walk(Element el) {
      if ((el.localName ?? '').toLowerCase() == name) result.add(el);
      for (final child in el.children) {
        walk(child);
      }
    }

    walk(root);
    return result;
  }

  /// jsoup 伪选择器 `:contains(text)` 匹配（`package:html` 的 querySelectorAll
  /// 不支持该伪类，遇到会抛异常）。这里做通用降级：剥离所有 `:contains(...)`
  /// 片段拿到基础 CSS 选择器，先 querySelectorAll，再按元素文本包含过滤。
  /// 这是主流书源格式里最常用的伪选择器（如 `p:contains(作者)`、
  /// `a:contains(下一页)`），支持它可让大量社区书源开箱即用（源即插件）。
  static final RegExp _containsRegex = RegExp(r':contains\(([^)]*)\)');

  /// `:contains(...)` 是否出现在非末段复合选择器（其后仍有后代/子/兄弟
  /// 组合器）。jsoup 的 `:contains` 是所在位置元素的谓词：`li:contains(x) a`
  /// 判断 `<li>` 文本；旧实现把整串 `:contains` 剥掉后按最终命中元素文本
  /// 过滤，恒空（审计 §106.3.5）。这种写法整体走 `_queryExtended` 按段条件
  /// 求值；末段 `:contains` 仍走 `_queryContains`。
  static bool _containsInNonLastCompound(String selector) {
    final lower = selector.toLowerCase();
    if (!lower.contains(':contains(')) return false;
    for (final group in _splitSelectorGroups(selector)) {
      final segs = _splitCombinators(group.trim());
      for (var i = 0; i < segs.length - 1; i++) {
        if (segs[i].$2.toLowerCase().contains(':contains(')) return true;
      }
    }
    return false;
  }

  /// 安全查询：透明支持 `:has(...)` / `:contains(...)`，其余走标准
  /// querySelectorAll。任何异常（不支持的伪类 / 非法选择器 / 无引号数字
  /// 属性值）都降级处理，避免整条规则失效。
  ///
  /// `:has(...)` 的降级见 [_queryHas]（剥离片段先查宿主、按子元素过滤、
  /// 支持 `+`/`>`/`~`/空格组合器，括号平衡解析在 [_splitHas]）。
  static List<Element> _safeQuery(Element root, String selector) {
    final s = selector.trim();
    if (s.isEmpty) return const [];
    if (s.contains(':has(')) {
      return _queryHas(root, s);
    }
    if (_needsExtended(s) || _containsInNonLastCompound(s)) {
      return _queryExtended(root, s);
    }
    if (s.contains(':contains(')) {
      return _queryContains(root, s);
    }
    try {
      return root.querySelectorAll(s);
    } catch (_) {
      // 属性值无引号且以数字开头（如 `[color*=008800]`）时，package:html 的
      // CSS 解析器把值当数字 token 抛 FormatException（jsoup 原生
      // 支持）。通用降级：给无引号属性值补引号后重试，仍失败才返回空。
      final repaired = _repairAttrQuotes(s);
      if (repaired != null && repaired != s) {
        try {
          return root.querySelectorAll(repaired);
        } catch (_) {
          return const [];
        }
      }
      return const [];
    }
  }

  /// 元素自身是否命中 CSS 选择器（jsoup `Element.select` 含自身，
  /// package:html `querySelectorAll` 不含）。借父节点查询后按身份比对；
  /// 解析根（父节点是 Document，`Node.parent` 只认元素父节点故为 null）
  /// 时借**文档级**查询比对——legado 的 select 从 jsoup Document 发起，
  /// 根元素自身可命中（HTML 的 `<html>` 根、XML 的业务根均适用）。
  static bool _matchesSelf(Element el, String selector) {
    final s = selector.trim();
    if (s.isEmpty) return false;
    if (_needsExtended(s) ||
        s.contains(':has(') ||
        _containsInNonLastCompound(s)) {
      return _matchesSelector(el, s);
    }
    final parent = el.parent;
    if (parent != null) {
      try {
        return parent.querySelectorAll(s).any((e) => identical(e, el));
      } catch (_) {
        return false;
      }
    }
    final doc = _ownerDocument(el);
    if (doc == null) return false;
    try {
      return doc.querySelectorAll(s).any((e) => identical(e, el));
    } catch (_) {
      return false;
    }
  }

  /// 向上取元素所属 Document（游离节点返回 null）。
  static Document? _ownerDocument(Element el) {
    Node? cur = el.parentNode;
    while (cur != null && cur is! Document) {
      cur = cur.parentNode;
    }
    return cur is Document ? cur : null;
  }

  /// 给选择器中「无引号属性值」补引号：
  /// `[color*=008800]` → `[color*="008800"]`、`[type=text]` → `[type="text"]`。
  /// 已带引号的值（`[href*="soft"]`）不匹配、原样保留；选择器不含属性段时
  /// 返回 null（表示无需修复）。
  static String? _repairAttrQuotes(String selector) {
    if (!selector.contains('[')) return null;
    var changed = false;
    // 只匹配无引号属性值（值不含引号，用「非 ] 非空白」字符类表达），
    // 已带引号的值（如 [href*="soft"]）不会被误伤。
    final repaired = selector.replaceAllMapped(
      RegExp(r'\[([\w-]+)\s*(\*=|^=|\$=|~=|\|=|=)\s*([^\]\s]+)\]'),
      (m) {
        changed = true;
        return '[${m.group(1)}${m.group(2)}"${m.group(3)}"]';
      },
    );
    return changed ? repaired : null;
  }

  /// 提取选择器中第一个**顶层** `:has(...)` 的三段（宿主 / inner / 后续原文）。
  ///
  /// inner 可能嵌套 `:contains(...)` 等带括号的选择器（如
  /// `p:has(strong font:contains(小说简介)) + p`），须按括号平衡扫描
  /// 而非正则 `[^)]*`（后者会在 inner 内层的 `)` 处提前截断）。
  ///
  /// 只认括号外（depth==0）的 `:has(`：嵌在 `:not(...)` 里的 `:has` 是
  /// 排除条件，不能当作拆分点把选择器截成 `div:not(`。
  /// 尾段保留原始空白：`div:has(a).x` 与 `div:has(a) .x` 语义不同，
  /// 由 [_applyAfterCombinator] 区分同元素条件与后代组合器。
  static (String, String, String)? _splitHas(String selector) {
    var depth = 0;
    var bracket = 0;
    var quote = '';
    var start = -1;
    for (var i = 0; i < selector.length; i++) {
      final c = selector[i];
      if (quote.isNotEmpty) {
        if (c == quote) quote = '';
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
        continue;
      }
      if (c == '[') {
        bracket++;
        continue;
      }
      if (c == ']') {
        if (bracket > 0) bracket--;
        continue;
      }
      if (c == '(') {
        depth++;
        continue;
      }
      if (c == ')') {
        if (depth > 0) depth--;
        continue;
      }
      if (depth == 0 &&
          bracket == 0 &&
          selector.startsWith(':has(', i)) {
        start = i;
        break;
      }
    }
    if (start < 0) return null;
    var innerDepth = 0;
    var inQuote = false;
    for (var i = start + 5; i < selector.length; i++) {
      final c = selector[i];
      if (c == "'" || c == '"') {
        inQuote = !inQuote;
        continue;
      }
      if (inQuote) continue;
      if (c == '(') {
        innerDepth++;
      } else if (c == ')') {
        if (innerDepth == 0) {
          return (
            selector.substring(0, start).trim(),
            selector.substring(start + 5, i).trim(),
            selector.substring(i + 1),
          );
        }
        innerDepth--;
      }
    }
    return null;
  }

  /// 处理含 `:has(...)` 的选择器（支持逗号分组、`:contains` 嵌套与
  /// `+` / `>` / `~` / 空格组合器）。
  ///
  /// 语义（与 jsoup 一致）：`:has(inner)` 修饰其宿主元素，先按
  /// 宿主选择器查出候选，过滤出「包含匹配 inner 的子元素」的宿主；若
  /// `:has(...)` 后还有组合器（如 `p:has(strong) + p`），再对每个宿主
  /// 应用组合器得到目标元素。
  static List<Element> _queryHas(Element root, String selector) {
    final result = <Element>[];
    for (final group in _splitTopLevel(selector, ',')) {
      var g = group.trim();
      if (g.isEmpty) continue;
      final parts = _splitHas(g);
      if (parts == null) {
        // 没有顶层 `:has`：只可能是 `:not(:has(...))` 这类嵌套写法，交给
        // 扩展伪类路径（`:has`/`:not` 作为条件求值）。不能回到 _safeQuery，
        // 否则会重新进本函数形成死循环。
        result.addAll(_queryExtended(root, g));
        continue;
      }
      final (before, inner, after) = parts;

      // 宿主元素：before 为空时（`:has` 位于开头）以全部元素为候选。
      List<Element> hosts;
      if (before.isEmpty) {
        hosts = root.querySelectorAll('*');
      } else {
        hosts = _safeQuery(root, before);
      }
      // 过滤出包含匹配 inner 的子元素的宿主（inner 可含 :contains 等，
      // 递归走 _safeQuery 透明处理）。
      if (inner.isNotEmpty) {
        hosts = hosts.where((el) => _hasMatch(el, inner)).toList();
      }
      result.addAll(_applyAfterCombinator(hosts, after));
    }
    return _sortDocOrderDedup(root, result);
  }

  /// 按 jsoup `Element.select` 口径整理逗号分组结果：去重（identity）并按
  /// 文档序遍历顺序排序（§153 R38-03/R38-04）。`groups` 结果为空/单元素
  /// 时直接返回，避免单组查询的额外遍历。
  static List<Element> _sortDocOrderDedup(
      Element root, Iterable<Element> groups) {
    final unique = <Element>[];
    final seen = Set<Element>.identity();
    for (final el in groups) {
      if (seen.add(el)) unique.add(el);
    }
    if (unique.length <= 1) return unique;
    final order = <Element, int>{};
    var seq = 0;
    void walk(Node n) {
      if (n is Element) order[n] = seq++;
      for (final ch in n.children) {
        walk(ch);
      }
    }

    walk(root);
    final indexed = unique.asMap().entries.toList();
    indexed.sort((a, b) {
      final ai = order[a.value] ?? (1 << 30) + a.key;
      final bi = order[b.value] ?? (1 << 30) + b.key;
      if (ai != bi) return ai.compareTo(bi);
      return a.key.compareTo(b.key);
    });
    return <Element>[for (final e in indexed) e.value];
  }

  /// 对 `:has(...)` 宿主应用其后的组合器（` + p` / ` > p` / ` ~ p` / ` p`），
  /// 无组合器（after 为空）时原样返回宿主。
  ///
  /// 紧贴的复合条件（`div:has(a).active`、`div:has(a):not(.x)`）没有组合符，
  /// 是**同元素**条件而不是后代选择器：先按该条件过滤宿主，剩余组合器再展开
  /// 。[after] 保留原始空白与 [_splitHas] 的切分点对齐。
  static List<Element> _applyAfterCombinator(
      List<Element> hosts, String after) {
    if (after.isEmpty) return hosts;
    final leftTrimmed = after.trimLeft();
    if (leftTrimmed.isEmpty) return hosts;
    final hasLeadingSpace = leftTrimmed.length != after.length;
    final head = leftTrimmed[0];
    final explicitComb = head == '>' || head == '+' || head == '~';
    if (!hasLeadingSpace && !explicitComb) {
      final segs = _splitCombinators(leftTrimmed);
      if (segs.isEmpty) return hosts;
      final headSel = segs.first.$2.trim();
      final filtered = headSel.isEmpty
          ? hosts
          : hosts.where((h) => _matchesSelector(h, headSel)).toList();
      if (segs.length <= 1) return filtered;
      return _advance(filtered, segs, 1);
    }
    final m = RegExp(r'^([\s]*)([>+~]?)([\s]*)(.+)$').firstMatch(after);
    if (m == null) return hosts;
    final comb = m.group(2) ?? '';
    final target = m.group(4)!.trim();
    final out = <Element>[];
    for (final host in hosts) {
      List<Element> candidates;
      switch (comb) {
        case '+':
          final ns = host.nextElementSibling;
          candidates = ns != null ? [ns] : const [];
          break;
        case '>':
          candidates = host.children;
          break;
        case '~':
          // 一般兄弟组合器：父元素 children 中位于 host 之后的全部元素。
          final parent = host.parent;
          if (parent != null) {
            final siblings = parent.children;
            final idx = siblings.indexOf(host);
            candidates = idx >= 0 && idx < siblings.length - 1
                ? siblings.sublist(idx + 1)
                : const <Element>[];
          } else {
            candidates = const <Element>[];
          }
          break;
        default: // 空格：后代元素
          try {
            candidates = host.querySelectorAll('*');
          } catch (_) {
            candidates = const [];
          }
      }
      // after 可能仍是多段选择器（`> li:nth-child(1) > a`）：第一段在
      // candidates（已应用首个组合器）上过滤，后续段继续按组合器展开。
      final segs = _splitCombinators(target);
      if (segs.length <= 1) {
        for (final c in candidates) {
          if (_matchesSelector(c, target)) out.add(c);
        }
      } else {
        final (b0, c0) = _parseCompound(segs.first.$2.trim());
        final filtered = <Element>[];
        for (final c in candidates) {
          if (b0.isNotEmpty && !_matchesBase(c, b0)) continue;
          if (c0.isNotEmpty && !_matchConds(c, c0)) continue;
          filtered.add(c);
        }
        out.addAll(_advance(filtered, segs, 1));
      }
    }
    return out;
  }

  /// 判断元素是否匹配选择器。`package:html` 的 Element 无 matches()，
  /// 用「父元素 querySelectorAll 的结果包含该元素」等价判定；选择器含
  /// `:contains(...)` 时降级为「基础选择器命中 + 文本包含」。
  static bool _matchesSelector(Element el, String selector) {
    final s = selector.trim();
    if (s.isEmpty) return false;
    final parent = el.parent;
    if (parent == null) return false;
    if (s.contains(':has(')) {
      return _queryHas(parent, s).any((e) => identical(e, el));
    }
    if (_needsExtended(s) || _containsInNonLastCompound(s)) {
      return _queryExtended(parent, s).any((e) => identical(e, el));
    }
    if (s.contains(':contains(')) {
      final texts = <String>[];
      final base = selector.replaceAllMapped(_containsRegex, (mm) {
        final t = (mm.group(1) ?? '').trim();
        if (t.isNotEmpty) texts.add(t);
        return '';
      }).trim();
      try {
        final els =
            base.isEmpty ? parent.querySelectorAll('*') : parent.querySelectorAll(base);
        if (!els.contains(el)) return false;
        final text = _jsoupText(el).toLowerCase();
        return texts.every((t) => text.contains(_containsPattern(t)));
      } catch (_) {
        return false;
      }
    }
    try {
      return parent.querySelectorAll(selector).contains(el);
    } catch (_) {
      return false;
    }
  }

  /// 处理含 `:contains(...)` 的选择器（支持逗号分组与多个 :contains 叠加）。
  static List<Element> _queryContains(Element root, String selector) {
    final result = <Element>[];
    for (final group in _splitSelectorGroups(selector)) {
      var g = group.trim();
      if (g.isEmpty) continue;
      final texts = <String>[];
      g = g.replaceAllMapped(_containsRegex, (m) {
        final t = (m.group(1) ?? '').trim();
        if (t.isNotEmpty) texts.add(t);
        return '';
      }).trim();

      List<Element> base;
      if (g.isEmpty) {
        base = root.querySelectorAll('*');
      } else {
        try {
          base = root.querySelectorAll(g);
        } catch (_) {
          base = const [];
        }
      }
      for (final el in base) {
        final text = _jsoupText(el).toLowerCase();
        // jsoup 的 `:contains` 是大小写不敏感；扩展路径（_matchConds）已是
        // 小写比较，这里必须同口径，否则 `p:contains(作者)` 与
        // `p:contains(作者):eq(0)` 结果会随分支漂移。
        if (texts.every((t) => text.contains(_containsPattern(t))) &&
            !result.contains(el)) {
          result.add(el);
        }
      }
    }
    // 基准 Element.select 逗号分组结果按文档序（§153 R38-03）。
    return _sortDocOrderDedup(root, result);
  }

  /// 选择器逗号分组切分：只在顶层逗号处切，跳过引号、`[...]` 与 `(...)`
  /// 内部（`[title="a,b"]`、`:has(a,b)`、`:not(.x,.y)` 不能被拆坏）。
  static List<String> _splitSelectorGroups(String selector) {
    final out = <String>[];
    final buf = StringBuffer();
    var quote = 0;
    var depth = 0;
    var escaped = false;
    for (var i = 0; i < selector.length; i++) {
      final c = selector.codeUnitAt(i);
      if (escaped) {
        buf.writeCharCode(c);
        escaped = false;
        continue;
      }
      if (quote != 0) {
        buf.writeCharCode(c);
        if (c == 0x5C) {
          escaped = true;
        } else if (c == quote) {
          quote = 0;
        }
        continue;
      }
      if (c == 0x22 || c == 0x27) {
        quote = c;
        buf.writeCharCode(c);
        continue;
      }
      if (c == 0x28 || c == 0x5B) {
        depth++;
        buf.writeCharCode(c);
        continue;
      }
      if (c == 0x29 || c == 0x5D) {
        if (depth > 0) depth--;
        buf.writeCharCode(c);
        continue;
      }
      if (c == 0x2C && depth == 0) {
        out.add(buf.toString());
        buf.clear();
        continue;
      }
      buf.writeCharCode(c);
    }
    out.add(buf.toString());
    return out;
  }

  // ── jsoup 扩展伪选择器兼容层 ──────────────────────────────────────────
  // package:html 的 querySelectorAll 不支持 jsoup Selector 的扩展伪类：
  // :nth-child / :nth-last-child / :nth-of-type / :nth-last-of-type 返回空，
  // :nth-child(an+b) 直接抛 UnimplementedError，:eq/:gt/:lt/:containsOwn/
  // :matches/:matchesOwn/:empty 同理；旧实现被 _safeQuery 的 catch 吞掉，
  // 表现为规则「命中 0 元素」（目录/搜索列表为空）。这里按 jsoup 语义用
  // 「基础 CSS 查询 + 条件过滤」实现等价能力。

  static final RegExp _aliasPseudoRegex = RegExp(r':(?:first|last)(?![\w-])');
  static final RegExp _ofTypePseudoRegex =
      RegExp(r':(?:first|last|only)-of-type(?![\w-])');
  static final RegExp _rootPseudoRegex = RegExp(r':root(?![\w-])');
  // `:header`（h1~h6）是 JS shim 早就支持的扩展，Dart 路径此前没有，
  // 同一条规则在 `@js` 与 CSS 路径结果不同。这里补上，两路径同口径。
  static final RegExp _headerPseudoRegex = RegExp(r':header(?![\w-])');
  static final RegExp _headerTagRegex = RegExp(r'^h[1-6]$');

  static bool _needsExtended(String selector) {
    final lower = selector.toLowerCase();
    return lower.contains(':nth-child(') ||
        lower.contains(':nth-last-child(') ||
        lower.contains(':nth-of-type(') ||
        lower.contains(':nth-last-of-type(') ||
        lower.contains(':eq(') ||
        lower.contains(':gt(') ||
        lower.contains(':lt(') ||
        lower.contains(':matches(') ||
        lower.contains(':matchesown(') ||
        lower.contains(':containsown(') ||
        lower.contains(':containswholetext(') ||
        lower.contains(':containswholeowntext(') ||
        lower.contains(':containsdata(') ||
        lower.contains(':matcheswholetext(') ||
        lower.contains(':matcheswholeowntext(') ||
        lower.contains(':matchtext(') ||
        lower.contains(':is(') ||
        lower.contains(':hastext') ||
        lower.contains(':empty') ||
        // package:html 没有这三个 of-type 伪类（`:first-of-type` 等直接返回空）
        _ofTypePseudoRegex.hasMatch(lower) ||
        // `:root` 同理：jsoup 命中 select 的根元素，原生实现返回空
        _rootPseudoRegex.hasMatch(lower) ||
        // `:header` 是 NexHub 扩展（jsoup 1.16 无），两路径都要走扩展求值
        _headerPseudoRegex.hasMatch(lower) ||
        // `:not(<复合选择器>)`：原生 `:not` 只吃简单选择器，参数带伪类/组合器
        // /逗号时它会抛错被吞成空结果
        _hasComplexNot(lower) ||
        // jsoup 扩展属性运算符 `!=` 与大小写标志 ` i` / ` s`
        _hasExtendedAttr(selector) ||
        // 类选择器：jsoup 的 hasClass 大小写不敏感，package:html 区分大小写
        _hasClassSelector(selector) ||
        _aliasPseudoRegex.hasMatch(lower);
  }

  /// `:not(...)` 中存在「原生不可求值」的参数时返回 true。
  static bool _hasComplexNot(String lower) {
    var i = 0;
    while (true) {
      final at = lower.indexOf(':not(', i);
      if (at < 0) return false;
      final close = _findClose(lower, at + 4, '(', ')');
      final end = close < 0 ? lower.length : close;
      if (!_isNativeSimple(lower.substring(at + 5, end))) return true;
      i = end + 1;
    }
  }

  /// 参数是否属于「package:html 的 :not 能吃」的简单选择器（无伪类、
  /// 无组合器、无逗号、无扩展属性段）。
  static bool _isNativeSimple(String sel) {
    final s = sel.trim();
    if (s.isEmpty) return true;
    if (s.contains(',') || s.contains(':')) return false;
    if (RegExp(r'[\s>+~]').hasMatch(s)) return false;
    return !_hasExtendedAttr(s) && !_hasClassSelector(s);
  }

  /// 选择器中是否含 `.class` 类选择器（跳过属性段 `[...]` 与引号内容）。
  static bool _hasClassSelector(String selector) {
    final n = selector.length;
    var i = 0;
    var quote = '';
    while (i < n) {
      final ch = selector[i];
      if (quote.isNotEmpty) {
        if (ch == '\\') {
          i += 2;
          continue;
        }
        if (ch == quote) quote = '';
        i++;
        continue;
      }
      if (ch == '"' || ch == "'") {
        quote = ch;
        i++;
        continue;
      }
      if (ch == '[') {
        final close = _findClose(selector, i, '[', ']');
        if (close < 0) return false;
        i = close + 1;
        continue;
      }
      if (ch == '\\') {
        i += 2;
        continue;
      }
      if (ch == '.' && i + 1 < n && !_isClassTerminator(selector[i + 1])) {
        return true;
      }
      i++;
    }
    return false;
  }

  static bool _isClassTerminator(String ch) {
    if (ch.trim().isEmpty) return true;
    return '. # [ ] , > + ~ : ( ) * = |'.contains(ch);
  }

  static bool _hasExtendedAttr(String selector) {
    var i = 0;
    while (i < selector.length) {
      if (selector[i] != '[') {
        i++;
        continue;
      }
      final close = _findClose(selector, i, '[', ']');
      if (close < 0) return false;
      if (_attrCondInner(selector.substring(i + 1, close)) != null) return true;
      i = close + 1;
    }
    return false;
  }

  /// 引号/转义感知地找配对闭括号（[open] 为开括号下标），找不到返回 -1。
  static int _findClose(String s, int open, String oc, String cc) {
    var depth = 0;
    var quote = '';
    for (var i = open; i < s.length; i++) {
      final c = s[i];
      if (quote.isNotEmpty) {
        if (c == '\\') {
          i++;
        } else if (c == quote) {
          quote = '';
        }
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
      } else if (c == oc) {
        depth++;
      } else if (c == cc) {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  /// 解析 jsoup 扩展属性段（`[attr!=v]`、`[attr=v i]`、`[^attrPrefix]`、
  /// `[attr~=正则]`）。
  /// 返回 (属性名, 运算符, 值, 大小写标志)；原生 CSS 能处理时返回 null。
  static (String, String, String, String)? _attrCondInner(String inner) {
    final t = inner.trim();
    if (t.isEmpty) return null;
    // jsoup `[^attrPrefix]`：存在以该前缀开头的属性（`Evaluator.AttributeStarting`）。
    // package:html 的 CSS 解析器不认识这个写法，会抛错被吞成空结果。
    if (t.startsWith('^') && !t.contains('=')) {
      final name = t.substring(1).trim();
      if (name.isEmpty) return null;
      return (name, '^', '', '');
    }
    final eq = t.indexOf('=');
    if (eq <= 0) return null;
    var name = t.substring(0, eq).trim();
    var op = '=';
    if (eq >= 2 && r'!^$*~|'.contains(t[eq - 1])) {
      op = t.substring(eq - 1, eq + 1);
      name = t.substring(0, eq - 1).trim();
    }
    if (name.isEmpty) return null;
    var value = t.substring(eq + 1).trim();
    var flag = '';
    if (!value.startsWith('"') && !value.startsWith("'")) {
      final m = RegExp(r'^(.*?)\s+([is])$').firstMatch(value);
      if (m != null) {
        value = m.group(1)!.trim();
        flag = m.group(2)!;
      }
    }
    // jsoup 的 `=`/`!=`/`^=`/`$=`/`*=` 值大小写口径与 CSS 标准不同（jsoup
    // 一律按属性名/值小写比较），`~=` 把值当 Java 正则；统一自己求值。
    // `|=` 等其余写法在无标志时仍交给原生 CSS。
    if (op != '!=' &&
        op != '~=' &&
        op != '=' &&
        op != '^=' &&
        op != r'$=' &&
        op != '*=' &&
        flag.isEmpty) {
      return null;
    }
    // 引号内是字面值（`[a!="v"]`、`[a~="a b"]`）：去掉引号再比较，否则
    // 会把引号本身算进值里。
    return (name, op, _unquote(value), flag);
  }

  /// 查询含扩展伪类的选择器（支持逗号分组与 ` ` / `>` / `+` / `~` 组合器）。
  ///
  /// 每段复合选择器拆成「基础 CSS + 伪类条件」：基础部分尽量交给
  /// package:html 原生查询（保留其性能与标准 CSS 能力），条件部分逐元素
  /// 按 jsoup 语义过滤（:eq 为同级 0 起索引，:nth-child 为 1 起序号）。
  static List<Element> _queryExtended(Element root, String selector) {
    final result = <Element>[];
    for (final rawGroup in _splitTopLevel(selector, ',')) {
      final group = rawGroup.trim();
      if (group.isEmpty) continue;
      final segs = _splitCombinators(group);
      if (segs.isEmpty) continue;
      final (headComb, headRaw) = segs.first;
      if (headComb.isNotEmpty) continue; // 相对选择器由 :has 路径处理
      final head = headRaw.trim();
      if (head.isEmpty) continue;
      final (base, conds) = _parseCompound(head);
      var current = _queryDescendants(root, base);
      // `:root` 命中 select 的根元素本身（jsoup `Evaluator.Root`），而
      // querySelectorAll('*') 不含自身，先把根补进候选再走条件过滤。
      if (base.isEmpty &&
          conds.any((c) => c.name == 'root') &&
          !current.any((e) => identical(e, root))) {
        current = <Element>[root, ...current];
      }
      if (conds.isNotEmpty) {
        current = current.where((e) => _matchConds(e, conds)).toList();
      }
      current = _advance(current, segs, 1);
      for (final el in current) {
        if (!result.any((e) => identical(e, el))) result.add(el);
      }
    }
    // 基准逗号分组结果按文档序（§153 R38-03）。
    return _sortDocOrderDedup(root, result);
  }

  /// 从第 [from] 段开始继续按组合器展开并应用伪类条件。
  static List<Element> _advance(
      List<Element> start, List<(String, String)> segs, int from) {
    var current = start;
    for (var i = from; i < segs.length; i++) {
      if (current.isEmpty) return current;
      final (comb, raw) = segs[i];
      final compound = raw.trim();
      if (compound.isEmpty) return const [];
      final (base, conds) = _parseCompound(compound);
      var candidates = _expandFrom(current, comb.isEmpty ? ' ' : comb, base);
      if (conds.isNotEmpty) {
        candidates = candidates.where((e) => _matchConds(e, conds)).toList();
      }
      current = candidates;
    }
    return current;
  }

  /// 基础 CSS 查询（空基础 = 全部后代），异常时降级补属性引号后重试。
  static List<Element> _queryDescendants(Element root, String base) {
    if (base.isEmpty) return root.querySelectorAll('*');
    try {
      return root.querySelectorAll(base);
    } catch (_) {
      final repaired = _repairAttrQuotes(base);
      if (repaired != null && repaired != base) {
        try {
          return root.querySelectorAll(repaired);
        } catch (_) {}
      }
      return const [];
    }
  }

  /// 从当前元素集合按组合器展开候选（基础 CSS 命中判断）。
  static List<Element> _expandFrom(
      List<Element> current, String comb, String base) {
    final out = <Element>[];
    void take(List<Element> els) {
      if (base.isEmpty) {
        out.addAll(els);
        return;
      }
      for (final e in els) {
        if (_matchesBase(e, base)) out.add(e);
      }
    }

    for (final host in current) {
      switch (comb) {
        case '>':
          take(host.children);
          break;
        case '+':
          final ns = host.nextElementSibling;
          if (ns != null) take([ns]);
          break;
        case '~':
          final parent = host.parent;
          if (parent != null) {
            final siblings = parent.children;
            final idx = siblings.indexOf(host);
            if (idx >= 0 && idx < siblings.length - 1) {
              take(siblings.sublist(idx + 1));
            }
          }
          break;
        default:
          take(_queryDescendants(host, base));
      }
    }
    return out;
  }

  static bool _matchesBase(Element el, String base) {
    if (base.isEmpty) return true;
    final parent = el.parent;
    if (parent == null) return false;
    try {
      return parent.querySelectorAll(base).any((e) => identical(e, el));
    } catch (_) {
      return false;
    }
  }

  /// 应用伪类条件列表（全部满足才算命中）。
  static bool _matchConds(Element el, List<_PseudoCond> conds) {
    for (final cond in conds) {
      final arg = cond.arg.trim();
      switch (cond.name) {
        case 'nth-child':
          final p = _position(el);
          if (p == null || !_nthMatch(p.$1 + 1, arg)) return false;
          break;
        case 'nth-last-child':
          final p = _position(el);
          if (p == null || !_nthMatch(p.$2 - p.$1, arg)) return false;
          break;
        case 'nth-of-type':
          final p = _typedPosition(el);
          if (p == null || !_nthMatch(p.$1 + 1, arg)) return false;
          break;
        case 'nth-last-of-type':
          final p = _typedPosition(el);
          if (p == null || !_nthMatch(p.$2 - p.$1, arg)) return false;
          break;
        case 'eq':
        case 'gt':
        case 'lt':
          final p = _position(el);
          final idx = _resolveIndex(int.tryParse(arg), p?.$2 ?? 0);
          if (p == null || idx == null) return false;
          if (cond.name == 'eq' && p.$1 != idx) return false;
          if (cond.name == 'gt' && p.$1 <= idx) return false;
          if (cond.name == 'lt' && p.$1 >= idx) return false;
          break;
        case 'contains':
          // jsoup `ContainsText`：搜索文本同样要归一空白并 trim
          // （`normaliseWhitespace(searchText)`），否则 `:contains(第一章  开端)`
          // 这种多打一个空格的写法永远不命中。
          if (!_jsoupText(el).toLowerCase().contains(
              _containsPattern(arg))) {
            return false;
          }
          break;
        case 'containsown':
          if (!_jsoupOwnText(el).toLowerCase().contains(
              _containsPattern(arg))) {
            return false;
          }
          break;
        // jsoup 1.14+ 文本伪类：`:hasText`（归一文本非空）、`:containsWholeText`
        // （不折叠空白）、`:matchText`（整段文本按正则匹配）。
        case 'hastext':
          if (_jsoupText(el).isEmpty) return false;
          break;
        case 'containswholetext':
          if (!_jsoupWholeText(el)
              .toLowerCase()
              .contains(_unquote(arg).toLowerCase())) {
            return false;
          }
          break;
        // jsoup 1.16 的整段文本族：`wholeOwnText` 只取直接文本节点（直接子级
        // `<br>` 记作换行），`:containsData` 只看 script/style 等数据节点。
        // 大小写口径与 `:containsWholeText` 保持一致（不区分大小写）。
        case 'containswholeowntext':
          if (!_jsoupWholeOwnText(el)
              .toLowerCase()
              .contains(_unquote(arg).toLowerCase())) {
            return false;
          }
          break;
        case 'containsdata':
          if (!_jsoupData(el)
              .toLowerCase()
              .contains(_unquote(arg).toLowerCase())) {
            return false;
          }
          break;
        case 'matcheswholetext':
          if (!_regexMatch(arg, _jsoupWholeText(el))) return false;
          break;
        case 'matcheswholeowntext':
          if (!_regexMatch(arg, _jsoupWholeOwnText(el))) return false;
          break;
        case 'matchtext':
          if (!_regexMatch(arg, _jsoupWholeText(el))) return false;
          break;
        case 'matches':
          if (!_regexMatch(arg, _jsoupText(el))) return false;
          break;
        case 'matchesown':
          if (!_regexMatch(arg, _jsoupOwnText(el))) return false;
          break;
        case 'empty':
          if (!_isJsoupEmpty(el)) return false;
          break;
        // `:first-of-type` / `:last-of-type` / `:only-of-type` / `:root`：
        // package:html 没有这几个伪类（`querySelectorAll` 遇到时抛错被吞掉，
        // 整条规则静默返回空），这里按 jsoup 语义自行判定。
        case 'first-of-type':
          final p = _typedPosition(el);
          if (p == null || p.$1 != 0) return false;
          break;
        case 'last-of-type':
          final p = _typedPosition(el);
          if (p == null || p.$2 - p.$1 != 1) return false;
          break;
        case 'only-of-type':
          final p = _typedPosition(el);
          if (p == null || p.$2 != 1) return false;
          break;
        case 'root':
          if (el.parentNode is! Document) return false;
          break;
        case 'header':
          if (!_headerTagRegex.hasMatch((el.localName ?? '').toLowerCase())) {
            return false;
          }
          break;
        // jsoup `Selector:is(选择器列表)`：任一选择器命中即算命中。
        case 'is':
          if (!_splitTopLevel(arg, ',').any(
              (part) => _matchesSelector(el, part) ||
                  _matchesInDocument(el, part))) {
            return false;
          }
          break;
        // jsoup 扩展属性运算符 `!=` 与大小写标志 ` i` / ` s`。
        case 'attr':
          if (!_matchAttrCond(el, arg)) return false;
          break;
        // `.class`：jsoup `hasClass` 大小写不敏感，类名按 Java 空白分词
        case 'class':
          if (!_hasClassJsoup(el, arg)) return false;
          break;
        case 'not':
          if (_querySingleMatch(el, arg)) return false;
          break;
        case 'has':
          if (!_hasMatch(el, arg)) return false;
          break;
        default:
          break;
      }
    }
    return true;
  }

  /// jsoup 扩展属性条件求值（`=`/`!=`/`^=`/`$=`/`*=`/`~=`/`|=`/`^`）。
  ///
  /// 对齐 jsoup 1.16.2（真实 jar 探针）：
  /// - `=`：值 trim + 小写后与「属性值 trim + 小写」相等；
  /// - `!=`：属性值（不 trim，缺属性按 ""）与值（trim + 小写）不等——缺属性
  ///   只有值非空才命中（`[a!='']` 不命中缺属性元素）；
  /// - `^=` / `$=`：值只小写不 trim；`*=`：值 trim + 小写；
  /// - `~=`：值当 Java 正则 find（默认区分大小写，仅 ` i` 标志忽略大小写），
  ///   经 `regex_compat` 翻译。
  /// NexHub 既有的 ` i` / ` s` 标志（jsoup 本身不支持）保留：`s` 强制区分
  /// 大小写，`i` 与缺省均不区分大小写。
  static bool _matchAttrCond(Element el, String inner) {
    final parsed = _attrCondInner(inner);
    if (parsed == null) return false;
    final (name, op, rawValue, flag) = parsed;
    final ci = flag != 's';
    final exists = _hasAttrJsoup(el, name);
    final actual = _attrJsoup(el, name);
    final have = ci ? actual.toLowerCase() : actual;
    switch (op) {
      case '=':
        final want = ci ? rawValue.trim().toLowerCase() : rawValue;
        if (!exists) return false;
        // jsoup `Evaluator.AttributeWithValue.matches`：
        // `value.equalsIgnoreCase(el.attr(key).trim())`——属性值一侧会 trim，
        // 查询值在解析时已 trim。
        final haveTrimmed = ci ? actual.trim().toLowerCase() : actual.trim();
        return haveTrimmed == want;
      case '!=':
        final want = ci ? rawValue.trim().toLowerCase() : rawValue;
        // jsoup：属性缺失时 attr() 返回 ""，按空串参与比较。
        return have != want;
      case '^=':
        final want = ci ? rawValue.toLowerCase() : rawValue;
        return exists && have.startsWith(want);
      case r'$=':
        final want = ci ? rawValue.toLowerCase() : rawValue;
        return exists && have.endsWith(want);
      case '*=':
        final want = ci ? rawValue.trim().toLowerCase() : rawValue;
        return exists && have.contains(want);
      case '~=':
        if (!exists) return false;
        // jsoup `Evaluator.AttributeWithValueMatching`：值当正则 find（不锚定）。
        // 与其它运算符不同：jsoup 的 `~=` 默认区分大小写（只有正则内嵌
        // `(?i)` 才忽略）；NexHub 既有的 ` i` 标志仍作大小写不敏感超集。
        final regexCi = flag == 'i';
        final re = _attrValueRegex(rawValue, regexCi);
        if (re != null) return re.hasMatch(actual);
        if (rawValue.isEmpty) return false;
        // 正则编译失败时回落到 CSS 分词比较（既有超集行为，保持不动）。
        final want = regexCi ? rawValue.toLowerCase() : rawValue;
        final haveWord = regexCi ? actual.toLowerCase() : actual;
        return haveWord
            .split(RegExp(r'[ \t\n\r\f]+'))
            .any((w) => w.isNotEmpty && w == want);
      case '|=':
        final want = ci ? rawValue.toLowerCase() : rawValue;
        return exists && (have == want || have.startsWith('$want-'));
      case '^':
        // jsoup `[^attrPrefix]`：任一属性名以该前缀开头（jsoup 属性名小写归一）。
        return _hasAttrPrefix(el, name);
      default:
        return false;
    }
  }

  /// `:has(inner)`：inner 可为后代选择器，也支持 `>` / `+` / `~` 相对写法。
  static bool _hasMatch(Element el, String inner) {
    final t = inner.trim();
    if (t.isEmpty) return false;
    // `:has(> a, > b)`：顶层逗号分组各自求值（任一组命中即可）。
    final groups = _splitTopLevel(t, ',');
    if (groups.length > 1) {
      return groups.any((g) => _hasMatch(el, g));
    }
    final head = t[0];
    if (head == '>' || head == '+' || head == '~') {
      // 纯组合器（`:has(>)` / `:has(+)` / `:has(~)`，无后续复合选择器）。
      if (t.length == 1) {
        if (head == '>') return el.children.isNotEmpty;
        if (head == '+') return el.nextElementSibling != null;
        final parent = el.parent;
        if (parent == null) return false;
        final idx = parent.children.indexOf(el);
        return idx >= 0 && idx < parent.children.length - 1;
      }
      // 相对链（`> div > i`、`+ div > i`、`~ div i`）按组合器逐段展开。
      // 不能把 rest 整段交给 `_matchesSelector(child, rest)`：那是
      // `parent.querySelectorAll(rest).contains(child)`，`package:html`
      // 允许 scope 宿主充当 rest 的祖先前缀，会返回错位元素（内层而非宿主）
      // 或漏配。与 `_applyAfterCombinator` 一样走 `_splitCombinators` +
      // `_advance`（首段组合器即相对锚点）。
      final segs = _splitCombinators(t);
      if (segs.isEmpty) return false;
      return _advance([el], segs, 0).isNotEmpty;
    }
    return _safeQuery(el, t).isNotEmpty;
  }

  /// 元素在同级中的位置（0 起索引, 同级总数）。
  static (int, int)? _position(Element el) {
    final parent = el.parent;
    if (parent == null) return null;
    final idx = parent.children.indexOf(el);
    if (idx < 0) return null;
    return (idx, parent.children.length);
  }

  /// 元素在同标签同级中的位置（nth-of-type 语义）。
  static (int, int)? _typedPosition(Element el) {
    final parent = el.parent;
    if (parent == null) return null;
    final peers =
        parent.children.where((e) => e.localName == el.localName).toList();
    final idx = peers.indexOf(el);
    if (idx < 0) return null;
    return (idx, peers.length);
  }

  static int? _resolveIndex(int? n, int count) {
    if (n == null) return null;
    return n < 0 ? count + n : n;
  }

  /// CSS `an+b` 语义（1 起序号）：支持数字 / odd / even / `2n+1` / `-n+2`。
  static bool _nthMatch(int pos, String raw) {
    final arg = raw.replaceAll(RegExp(r'\s+'), '').toLowerCase();
    if (arg.isEmpty) return false;
    if (arg == 'odd') return pos.isOdd;
    if (arg == 'even') return pos.isEven;
    final anb = RegExp(r'^([+-]?\d*)n([+-]\d+)?$').firstMatch(arg);
    if (anb != null) {
      final aStr = anb.group(1) ?? '';
      final a = aStr.isEmpty || aStr == '+'
          ? 1
          : (aStr == '-' ? -1 : int.parse(aStr));
      final b = int.tryParse(anb.group(2) ?? '0') ?? 0;
      if (a == 0) return pos == b;
      final diff = pos - b;
      return diff % a == 0 && diff ~/ a >= 0;
    }
    final n = int.tryParse(arg);
    return n != null && pos == n;
  }

  /// `:contains` / `:containsOwn` 的搜索文本：去引号、归一 ASCII 空白并 trim，
  /// 与 jsoup `ContainsText` 构造函数同口径（小写由调用方统一处理）。
  static String _containsPattern(String arg) =>
      StringUtils.trimAscii(_normaliseJsoupWhitespace(_unquote(arg)))
          .toLowerCase();

  static String _unquote(String s) {
    if (s.length >= 2 &&
        ((s.startsWith('"') && s.endsWith('"')) ||
            (s.startsWith("'") && s.endsWith("'")))) {
      return s.substring(1, s.length - 1);
    }
    return s;
  }

  /// jsoup `:matches*` 的正则匹配：去掉外层引号后按 Java 正则 find（不锚定、
  /// 区分大小写）。规则原文里的 Java 方言经 [RegexCompat] 翻译；翻译或
  /// 编译失败返回 false（不再按字面回落）。
  static bool _regexMatch(String pattern, String text) {
    final re = _compileJavaRegex(_unquote(pattern));
    return re != null && re.hasMatch(text);
  }

  /// 单元素是否命中选择器（`:_cond` 的 `:not` / `:is` 用）。统一委托
  /// [_matchesSelector]，避免 `:not(:contains(...))` 这类参数走原生查询后
  /// 抛错变成「恒命中」；参数带祖先组合器时（`:not(#list > li.a)`）父元素
  /// 作用域查不到，再退回文档级求值。
  static bool _querySingleMatch(Element el, String selector) {
    if (_matchesSelector(el, selector)) return true;
    return _matchesInDocument(el, selector);
  }

  /// 以文档根为作用域判断元素是否命中完整选择器（可含祖先组合器）。
  static bool _matchesInDocument(Element el, String selector) {
    final root = _rootElementOf(el);
    if (root == null) return false;
    return _queryExtended(root, selector).any((e) => identical(e, el));
  }

  /// 向上爬到所属文档（或脱离文档的子树的根元素）。
  static Element? _rootElementOf(Element el) {
    Node node = el;
    var parent = node.parentNode;
    while (parent != null) {
      node = parent;
      parent = node.parentNode;
    }
    if (node is Document) return node.documentElement;
    return node is Element ? node : null;
  }

  /// 括号/引号/属性段感知的顶层分割（用于逗号分组）。
  static List<String> _splitTopLevel(String s, String separators) {
    final out = <String>[];
    final buf = StringBuffer();
    var depth = 0;
    var bracket = 0;
    var quote = '';
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (quote.isNotEmpty) {
        buf.write(c);
        if (c == quote) quote = '';
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
        buf.write(c);
        continue;
      }
      if (c == '(') depth++;
      if (c == ')') depth--;
      if (c == '[') bracket++;
      if (c == ']') bracket--;
      if (depth == 0 && bracket == 0 && separators.contains(c)) {
        out.add(buf.toString());
        buf.clear();
        continue;
      }
      buf.write(c);
    }
    out.add(buf.toString());
    return out;
  }

  /// 按顶层 ` ` / `>` / `+` / `~` 拆分为 (组合器, 复合选择器) 序列。
  /// 首段的组合器为空串，其余段缺省为后代组合器（` `）。
  static List<(String, String)> _splitCombinators(String group) {
    final out = <(String, String)>[];
    final buf = StringBuffer();
    var depth = 0;
    var bracket = 0;
    var quote = '';
    var comb = '';

    void flush() {
      final c = comb.isNotEmpty ? comb : (out.isEmpty ? '' : ' ');
      out.add((c, buf.toString()));
      buf.clear();
      comb = '';
    }

    for (var i = 0; i < group.length; i++) {
      final c = group[i];
      if (quote.isNotEmpty) {
        buf.write(c);
        if (c == quote) quote = '';
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
        buf.write(c);
        continue;
      }
      if (c == '(') depth++;
      if (c == ')') depth--;
      if (c == '[') bracket++;
      if (c == ']') bracket--;
      if (depth == 0 && bracket == 0) {
        if (c == '>' || c == '+' || c == '~') {
          if (buf.isNotEmpty) flush();
          comb = c;
          continue;
        }
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
          if (buf.isNotEmpty) flush();
          continue;
        }
      }
      buf.write(c);
    }
    if (buf.isNotEmpty) flush();
    return out;
  }

  /// 拆分复合选择器：剥离扩展伪类为条件，其余部分保留给原生 CSS。
  static (String, List<_PseudoCond>) _parseCompound(String compound) {
    final base = StringBuffer();
    final conds = <_PseudoCond>[];
    var i = 0;
    final nameChar = RegExp(r'[\w-]');
    while (i < compound.length) {
      final c = compound[i];
      if (c == '[') {
        final start = i;
        var depth = 0;
        var quote = '';
        while (i < compound.length) {
          final ch = compound[i];
          if (quote.isNotEmpty) {
            if (ch == quote) quote = '';
          } else if (ch == '"' || ch == "'") {
            quote = ch;
          } else if (ch == '[') {
            depth++;
          } else if (ch == ']') {
            depth--;
            if (depth == 0) {
              i++;
              break;
            }
          }
          i++;
        }
        final closed = i > start && compound[i - 1] == ']';
        final inner =
            closed ? compound.substring(start + 1, i - 1) : '';
        // jsoup 扩展属性运算符 `!=` 与大小写标志 ` i`，原生 CSS 没有
        if (closed && _attrCondInner(inner) != null) {
          conds.add(_PseudoCond('attr', inner));
        } else {
          base.write(compound.substring(start, i));
        }
        continue;
      }
      // `.class`：package:html 的类选择器区分大小写，jsoup 不区分；抽出类名
      // 作为条件用 _hasClassJsoup 判定（含转义的类名原样留给原生路径）。
      if (c == '.' && i + 1 < compound.length) {
        var j = i + 1;
        while (j < compound.length && !_isClassTerminator(compound[j])) {
          j++;
        }
        final cls = compound.substring(i + 1, j);
        if (cls.isNotEmpty && !cls.contains('\\')) {
          conds.add(_PseudoCond('class', cls));
          i = j;
          continue;
        }
      }
      if (c != ':') {
        base.write(c);
        i++;
        continue;
      }
      if (i + 1 < compound.length && compound[i + 1] == ':') {
        final start = i;
        i += 2;
        while (i < compound.length && nameChar.hasMatch(compound[i])) {
          i++;
        }
        base.write(compound.substring(start, i));
        continue;
      }
      final nameStart = i + 1;
      var j = nameStart;
      while (j < compound.length && nameChar.hasMatch(compound[j])) {
        j++;
      }
      if (j == nameStart) {
        base.write(c);
        i++;
        continue;
      }
      final name = compound.substring(nameStart, j).toLowerCase();
      if (j < compound.length && compound[j] == '(') {
        var depth = 0;
        var quote = '';
        var k = j;
        for (; k < compound.length; k++) {
          final ch = compound[k];
          if (quote.isNotEmpty) {
            if (ch == quote) quote = '';
            continue;
          }
          if (ch == '"' || ch == "'") {
            quote = ch;
            continue;
          }
          if (ch == '(') depth++;
          if (ch == ')') {
            depth--;
            if (depth == 0) break;
          }
        }
        final closed = k < compound.length;
        final arg = closed ? compound.substring(j + 1, k) : '';
        final end = closed ? k + 1 : compound.length;
        switch (name) {
          case 'nth-child':
          case 'nth-last-child':
          case 'nth-of-type':
          case 'nth-last-of-type':
          case 'eq':
          case 'gt':
          case 'lt':
          case 'matches':
          case 'matchesown':
          case 'contains':
          case 'containsown':
          case 'containswholetext':
          case 'containswholeowntext':
          case 'containsdata':
          case 'matcheswholetext':
          case 'matcheswholeowntext':
          case 'matchtext':
          case 'is':
          case 'has':
            conds.add(_PseudoCond(name, arg));
            i = end;
            break;
          case 'not':
            // `:not(<复合选择器 / 伪类 / contains>)` 必须作为条件求值：原生
            // `:not` 只吃简单选择器，参数不合法时它抛错被 _safeQuery 吞掉，
            // 整条规则静默返回空。`:has` 不在 _needsExtended 名单里，同样要拦。
            if (!_isNativeSimple(arg)) {
              conds.add(_PseudoCond('not', arg));
              i = end;
            } else {
              base.write(compound.substring(i, end));
              i = end;
            }
            break;
          default:
            base.write(compound.substring(i, end));
            i = end;
        }
        continue;
      }
      switch (name) {
        case 'empty':
          conds.add(const _PseudoCond('empty', ''));
          i = j;
          break;
        case 'hastext':
          conds.add(const _PseudoCond('hastext', ''));
          i = j;
          break;
        case 'first':
          conds.add(const _PseudoCond('eq', '0'));
          i = j;
          break;
        case 'last':
          conds.add(const _PseudoCond('eq', '-1'));
          i = j;
          break;
        case 'first-of-type':
          conds.add(const _PseudoCond('first-of-type', ''));
          i = j;
          break;
        case 'last-of-type':
          conds.add(const _PseudoCond('last-of-type', ''));
          i = j;
          break;
        case 'only-of-type':
          conds.add(const _PseudoCond('only-of-type', ''));
          i = j;
          break;
        case 'root':
          conds.add(const _PseudoCond('root', ''));
          i = j;
          break;
        case 'header':
          conds.add(const _PseudoCond('header', ''));
          i = j;
          break;
        default:
          base.write(compound.substring(i, j));
          i = j;
      }
    }
    return (base.toString(), conds);
  }

  /// 主入口：获取字符串列表，支持 @ 链式选择器。
  /// [dedupe] 为 false 时属性提取保留重复值。
  ///
  /// 默认去重对齐 legado（`getResultLast` 的 `!result.contains(attr)`），
  /// 但「按序号与另一条规则对齐取值」的场景（段号、赞数这类与条目一一对应
  /// 的字段）必须保留重复：6 条段评的 `data-p` 是 0,0,2,2,4,4，去重后只剩
  /// 3 个值，后续按序号对齐就全乱了。
  List<String> getStringList(String ruleStr, {bool dedupe = true}) {
    if (ruleStr.isEmpty) return [];

    final sourceRule = SourceRule(ruleStr);
    final elementsRule = sourceRule.elementsRule;

    if (elementsRule.isEmpty) {
      // legado：空规则返回 `element.data()`（script/style 数据节点内容）。
      return [_jsoupData(_element)];
    }

    final ruleAnalyzer = RuleAnalyzer(elementsRule);
    final ruleStrs = ruleAnalyzer.splitRule(['&&', '||', '%%']);
    final results = <List<String>>[];

    for (final ruleStrX in ruleStrs) {
      final temp = sourceRule.isCss
          ? _getResultLastCss(_element, ruleStrX, dedupe: dedupe)
          : _getResultList(ruleStrX, dedupe: dedupe);

      if (temp.isNotEmpty) {
        results.add(temp);
        if (ruleAnalyzer.elementsType == '||') break;
      }
    }

    if (results.isEmpty) return [];

    final textS = <String>[];
    if (ruleAnalyzer.elementsType == '%%') {
      for (int i = 0; i < results[0].length; i++) {
        for (final temp in results) {
          if (i < temp.length) {
            textS.add(temp[i]);
          }
        }
      }
    } else {
      for (final temp in results) {
        textS.addAll(temp);
      }
    }

    return textS;
  }

  List<String> _getResultList(String ruleStr, {bool dedupe = true}) {
    if (ruleStr.isEmpty) return [];

    var elements = <Element>[_element];
    final rule = RuleAnalyzer(ruleStr);
    rule.trim();
    final rules = rule.splitRule(['@']);
    final last = rules.length - 1;

    // 无 `@` 的末段规则：legado 语义是「对当前元素取该属性名」
    // （getResultLast 默认 element.attr(lastRule)），`chapterUrl: "href"`、
    // `coverUrl: "src"`、`content` 等社区源常见写法全靠这条生效。
    // 当前元素没有该属性时才回退为纯选择器取 text（兼容 `.bookname` 这类
    // 无 `@text` 的旧式规则）。
    if (last == 0) {
      final r = rules[0].trim();
      final lowerR = r.toLowerCase();
      if (lowerR == 'text' ||
          lowerR == 'textnodes' ||
          lowerR == 'owntext' ||
          lowerR == 'html' ||
          lowerR == 'all') {
        return _getResultLast([_element], r);
      }
      final attr = _attrJsoup(_element, r);
      if (attr.isNotEmpty) return [attr];
      final selected = _getElementsSingle(_element, r);
      return _getResultLast(selected, 'text');
    }

    for (int i = 0; i < last; i++) {
      final r = rules[i].trim();
      final indexMatch = RegExp(r'^(-?\d+)$').firstMatch(r);
      if (indexMatch != null) {
        final index = int.parse(r);
        final len = elements.length;
        if (index >= 0 && index < len) {
          elements = [elements[index]];
        } else if (index < 0 && len >= -index) {
          elements = [elements[len + index]];
        } else {
          elements = [];
        }
      } else {
        final es = <Element>[];
        for (final elt in elements) {
          es.addAll(_getElementsSingle(elt, r));
        }
        elements = es;
      }
    }

    if (elements.isEmpty) return [];
    return _getResultLast(elements, rules[last], dedupe: dedupe);
  }

  /// `@abs:属性` 的相对地址补全：已是绝对地址原样返回，无基址时也原样返回
  /// （不伪造绝对地址，与 shim 的 `abs:` 同口径）。
  String _absUrl(Element el, String raw) {
    if (raw.isEmpty) return raw;
    // package:html 的 Document 不保存基址，基址只能由调用方（AnalyzeRule）
    // 按当前阶段写入；没有基址时原样返回，不猜。
    final base = baseUrl ?? '';
    if (base.isEmpty) return raw;
    final resolved = Uri.tryParse(base)?.resolve(raw);
    return resolved == null ? raw : resolved.toString();
  }

  /// 按单步规则获取元素：对齐 legado `ElementsSingle`（下标 + 前缀 + CSS 回退）。
  List<Element> _getElementsSingle(Element temp, String rule) {
    return _ElementsSingle(rule).select(temp);
  }

  /// 按最后一步方法获取结果（text/html/owntext/属性名 等）。
  List<String> _getResultLast(List<Element> elements, String method,
      {bool dedupe = true}) {
    final result = <String>[];
    final lowerMethod = method.toLowerCase();

    switch (lowerMethod) {
      case 'text':
        for (final el in elements) {
          final text = _jsoupText(_textTarget(el));
          if (text.isNotEmpty) result.add(text);
        }
        break;
      case 'textnodes':
        // legado getResultLast("textNodes")：同一元素的文本节点用 "\n"
        // 合并为一条结果；空节点跳过，元素整体为空则不产出。
        // jsoup TextNode.text() 会折叠空白，再按 ASCII 修剪。
        for (final el in elements) {
          final name = (el.localName ?? '').toLowerCase();
          if (name == 'script' || name == 'style') continue;
          final tn = <String>[];
          for (final node in el.nodes.whereType<Text>()) {
            final text =
                StringUtils.trimAscii(_normaliseJsoupWhitespace(node.text));
            if (text.isNotEmpty) tn.add(text);
          }
          if (tn.isNotEmpty) result.add(tn.join('\n'));
        }
        break;
      case 'owntext':
        for (final el in elements) {
          final text = _jsoupOwnText(el);
          if (text.isNotEmpty) result.add(text);
        }
        break;
      case 'html':
        // legado：移除 script/style 后取 Elements.outerHtml()（所有命中
        // 元素的外层 HTML 拼成一条结果，含元素自身标签）。克隆后再改，
        // 避免污染后续规则复用同一 DOM。
        {
          final buf = StringBuffer();
          for (final el in elements) {
            final clone = el.clone(true);
            clone.querySelectorAll('script').forEach((e) => e.remove());
            clone.querySelectorAll('style').forEach((e) => e.remove());
            buf.write(clone.outerHtml);
          }
          final html = buf.toString();
          if (html.isNotEmpty) result.add(html);
        }
        break;
      case 'all':
        {
          final buf = StringBuffer();
          for (final el in elements) {
            buf.write(el.outerHtml);
          }
          final html = buf.toString();
          if (html.isNotEmpty) result.add(html);
        }
        break;
      default:
        // 属性提取：空值与重复值跳过（legado getResultLast else 分支）。
        // jsoup `attr()` 属性名大小写不敏感；`abs:` 前缀按基址补全相对地址
        // （jsoup `Element.attr("abs:href")`，源里写 `@abs:href`）。
        final asAbs = lowerMethod.startsWith('abs:');
        final attrName = asAbs ? method.substring(4) : method;
        for (final el in elements) {
          final raw = _attrJsoup(el, attrName);
          final attr = asAbs ? _absUrl(el, raw) : raw;
          if (attr.trim().isEmpty) continue;
          if (dedupe && result.contains(attr)) continue;
          result.add(attr);
        }
        break;
    }
    return result;
  }

  /// CSS 规则带结尾 @ 取值方法。
  List<String> _getResultLastCss(Element element, String ruleStr,
      {bool dedupe = true}) {
    final lastAt = ruleStr.lastIndexOf('@');
    if (lastAt < 0) {
      final elements = _safeQuery(element, ruleStr);
      return elements
          .map(_jsoupText)
          .where((s) => s.isNotEmpty)
          .toList();
    }
    final selector = ruleStr.substring(0, lastAt).trim();
    final extractMethod = ruleStr.substring(lastAt + 1).trim();
    final elements = _safeQuery(element, selector);
    return _getResultLast(elements, extractMethod, dedupe: dedupe);
  }

  /// 获取单个字符串（多结果以换行拼接）。
  String getString(String ruleStr) {
    final list = getStringList(ruleStr);
    if (list.isEmpty) return '';
    if (list.length == 1) return list.first;
    return list.join('\n');
  }

  /// 仅取首个字符串（用于 URL 提取）。
  String getString0(String ruleStr) {
    final list = getStringList(ruleStr);
    return list.isEmpty ? '' : list.first;
  }

  /// 获取元素列表（非字符串）。
  List<dynamic> getElements(String ruleStr) {
    if (ruleStr.isEmpty) return [];

    final sourceRule = SourceRule(ruleStr);
    final elementsRule = sourceRule.elementsRule;

    if (elementsRule.isEmpty) return [_element];

    final ruleAnalyzer = RuleAnalyzer(elementsRule);
    final ruleStrs = ruleAnalyzer.splitRule(['&&', '||', '%%']);
    final elementsList = <List<Element>>[];

    for (final ruleStrX in ruleStrs) {
      final elements = sourceRule.isCss
          ? _getElementsCss(_element, ruleStrX)
          : _getElementsNonCss(ruleStrX);

      if (elements.isNotEmpty) {
        elementsList.add(elements);
        if (ruleAnalyzer.elementsType == '||') break;
      }
    }

    if (elementsList.isEmpty) return [];

    final result = <Element>[];
    if (ruleAnalyzer.elementsType == '%%') {
      for (int i = 0; i < elementsList[0].length; i++) {
        for (final elements in elementsList) {
          if (i < elements.length) {
            result.add(elements[i]);
          }
        }
      }
    } else {
      for (final elements in elementsList) {
        result.addAll(elements);
      }
    }

    return result;
  }

  List<Element> _getElementsCss(Element element, String ruleStr) {
    // 基准 `getElements` 的 CSS 分支把整段 ruleStr 交给 `select`，不以 `@`
    // 截断：属性值/`:contains(@)` 里的 `@` 不是取值方法分隔符。取值方法的
    // 最后一个 `@` 只在 `getStringList` 的 `_getResultLastCss` 里拆。
    return _safeQuery(element, ruleStr);
  }

  List<Element> _getElementsNonCss(String ruleStr) {
    if (ruleStr.isEmpty) return [];

    var elements = <Element>[_element];
    final rule = RuleAnalyzer(ruleStr);
    rule.trim();
    final rules = rule.splitRule(['@']);

    for (final r in rules) {
      final es = <Element>[];
      for (final elt in elements) {
        es.addAll(_getElementsSingle(elt, r));
      }
      elements = es;
    }

    return elements;
  }

  dynamic getObject(String rule) {
    if (rule.isEmpty) return null;

    final list = getStringList(rule);
    if (list.isEmpty) return null;
    if (list.length == 1) return list.first;

    try {
      final elements = getElements(rule);
      if (elements.isEmpty) return null;
      final el = elements.first;
      if (el is Element) {
        return {
          'text': _jsoupText(_textTarget(el)),
          'html': el.innerHtml,
          ...el.attributes,
        };
      }
      return el;
    } catch (_) {
      return list.first;
    }
  }
}

/// 扩展伪类条件（名称统一小写，参数为括号原文）。
class _PseudoCond {
  final String name;
  final String arg;
  const _PseudoCond(this.name, this.arg);
}

/// legado `AnalyzeByJSoup.ElementsSingle` 的 Dart 移植：
/// - 旧式索引：`a.0` / `tag.li!0` / `tag.div.-1:10:2`（`:` 分隔多个索引）
/// - 新式索引：`tag.div[-1, 3:-2:-10, 2]`、`[8:]`、`[!0]`、`[-1:0]`（反向）
/// - 前缀：`children` / `class.X` / `tag.X` / `id.X` / `text.X`，其余按 CSS
/// 解析顺序、负索引、区间 interval/step、排除 `!` 均按 legado 原语义。
class _ElementsSingle {
  /// 对齐 legado：默认 `.`（选择），无索引的普通规则由 [_findIndexSet]
  /// 末尾显式改写为 `' '`（返回全部元素）。
  String split = '.';
  String beforeRule = '';
  final List<int> indexDefault = <int>[];
  final List<Object> indexes = <Object>[];

  _ElementsSingle(String rule) {
    _findIndexSet(rule);
  }

  List<Element> select(Element temp) {
    List<Element> elements;
    if (beforeRule.isEmpty) {
      elements = temp.children;
    } else {
      final rules = beforeRule.split('.');
      switch (rules[0]) {
        case 'children':
          elements = temp.children;
          break;
        // legado 用 jsoup Collector 取 class/tag，**包含元素自身**且类名/
        // 标签名大小写不敏感：`class.onefourbox@tag.a` 选中 <a> 后，书源
        // 再写 `tag.a@href` 即取该 <a> 自身的 href。
        case 'class':
          elements = rules.length > 1
              ? AnalyzeByJsoup._collectByClass(temp, rules[1])
              : const <Element>[];
          break;
        case 'tag':
          elements = rules.length > 1
              ? AnalyzeByJsoup._collectByTag(temp, rules[1])
              : const <Element>[];
          break;
        case 'id':
          elements = _collectById(temp, rules.length > 1 ? rules[1] : '');
          break;
        case 'text':
          elements = _collectContainingOwnText(
              temp, rules.length > 1 ? rules[1] : '');
          break;
        default:
          elements = AnalyzeByJsoup._safeQuery(temp, beforeRule);
          if (AnalyzeByJsoup._matchesSelf(temp, beforeRule)) {
            elements = <Element>[temp, ...elements];
          }
      }
    }

    final len = elements.length;
    final lastIndexes = indexDefault.isNotEmpty
        ? indexDefault.length - 1
        : indexes.length - 1;
    final indexSet = <int>{};

    if (indexes.isEmpty) {
      for (var ix = lastIndexes; ix >= 0; ix--) {
        final it = indexDefault[ix];
        if (it >= 0 && it < len) {
          indexSet.add(it);
        } else if (it < 0 && len >= -it) {
          indexSet.add(it + len);
        }
      }
    } else {
      for (var ix = lastIndexes; ix >= 0; ix--) {
        final item = indexes[ix];
        if (item is _IndexRange) {
          var start = item.start ?? 0;
          if (start < 0) start += len;
          var end = item.end ?? (len - 1);
          if (end < 0) end += len;
          if ((start < 0 && end < 0) || (start >= len && end >= len)) {
            continue;
          }
          if (start >= len) {
            start = len - 1;
          } else if (start < 0) {
            start = 0;
          }
          if (end >= len) {
            end = len - 1;
          } else if (end < 0) {
            end = 0;
          }
          if (start == end || item.step >= len) {
            indexSet.add(start);
            continue;
          }
          final step = item.step > 0
              ? item.step
              : (-item.step < len ? item.step + len : 1);
          if (end > start) {
            for (var i = start; i <= end; i += step) {
              indexSet.add(i);
            }
          } else {
            for (var i = start; i >= end; i -= step) {
              indexSet.add(i);
            }
          }
        } else {
          final it = item as int;
          if (it >= 0 && it < len) {
            indexSet.add(it);
          } else if (it < 0 && len >= -it) {
            indexSet.add(it + len);
          }
        }
      }
    }

    if (split == '!') {
      final result = <Element>[];
      for (var i = 0; i < len; i++) {
        if (!indexSet.contains(i)) result.add(elements[i]);
      }
      return result;
    }
    if (split == '.') {
      final result = <Element>[];
      for (final i in indexSet) {
        if (i >= 0 && i < len) result.add(elements[i]);
      }
      return result;
    }
    return elements;
  }

  static List<Element> _collectById(Element root, String id) {
    final result = <Element>[];
    void walk(Element el) {
      if (el.attributes['id'] == id) result.add(el);
      for (final child in el.children) {
        walk(child);
      }
    }

    walk(root);
    return result;
  }

  static List<Element> _collectContainingOwnText(Element root, String text) {
    final needle = text.toLowerCase();
    final result = <Element>[];
    void walk(Element el) {
      if (AnalyzeByJsoup._jsoupOwnText(el).toLowerCase().contains(needle)) {
        result.add(el);
      }
      for (final child in el.children) {
        walk(child);
      }
    }

    walk(root);
    return result;
  }

  /// 解析规则尾部的索引写法，结果写入 [split]/[beforeRule]/[indexDefault]/
  /// [indexes]。逐字符逆向扫描（与 legado 完全一致），遇到非索引用法时
  /// 视为整条 CSS 规则。
  void _findIndexSet(String rule) {
    final rus = rule.trim();
    if (rus.isEmpty) return;

    var len = rus.length;
    int? curInt;
    var curMinus = false;
    final curList = <int?>[];
    var l = '';
    final head = rus[len - 1] == ']';

    if (head) {
      len--;
      while (len-- >= 0) {
        final rl = rus[len];
        if (rl == ' ') continue;
        if (_isDigit(rl)) {
          l = rl + l;
        } else if (rl == '-') {
          curMinus = true;
        } else {
          curInt = l.isEmpty ? null : (curMinus ? -int.parse(l) : int.parse(l));
          if (rl == ':') {
            curList.add(curInt);
          } else {
            if (curList.isEmpty) {
              if (curInt == null) break;
              indexes.add(curInt);
            } else {
              indexes.add(_IndexRange(
                curInt,
                curList.last,
                curList.length == 2 ? (curList.first ?? 1) : 1,
              ));
              curList.clear();
            }
            var sep = rl;
            if (sep == '!') {
              split = '!';
              do {
                sep = rus[--len];
              } while (len > 0 && sep == ' ');
            }
            if (sep == '[') {
              beforeRule = rus.substring(0, len);
              return;
            }
            if (sep != ',') break;
          }
          l = '';
          curMinus = false;
        }
      }
    } else {
      while (len-- >= 0) {
        final rl = rus[len];
        if (rl == ' ') continue;
        if (_isDigit(rl)) {
          l = rl + l;
        } else if (rl == '-') {
          curMinus = true;
        } else {
          if (rl == '!' || rl == '.' || rl == ':') {
            if (l.isNotEmpty) {
              indexDefault.add(curMinus ? -int.parse(l) : int.parse(l));
            }
            if (rl != ':') {
              split = rl;
              beforeRule = rus.substring(0, len);
              return;
            }
          } else {
            break;
          }
          l = '';
          curMinus = false;
        }
      }
    }

    // 无有效索引或解析中断：整条规则按 CSS/前缀规则处理。
    split = ' ';
    beforeRule = rus;
  }

  static bool _isDigit(String c) {
    final code = c.codeUnitAt(0);
    return code >= 48 && code <= 57;
  }
}

class _IndexRange {
  const _IndexRange(this.start, this.end, this.step);

  final int? start;
  final int? end;
  final int step;
}

/// 逐字符累积的文本缓冲，记录末字符以复用 jsoup 的「末位空格」判定。
class _JsoupTextBuf {
  final StringBuffer _buf = StringBuffer();
  int last = -1;

  bool get isEmpty => last == -1;

  void write(String s) {
    if (s.isEmpty) return;
    _buf.write(s);
    last = s.codeUnitAt(s.length - 1);
  }

  void writeNormalised(String s) {
    var i = 0;
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (AnalyzeByJsoup._isJsoupActualWhitespace(c)) {
        if (last != 0x20 && last != -1) write(' ');
        i++;
      } else if (AnalyzeByJsoup._isJsoupInvisibleChar(c)) {
        i++;
      } else {
        var j = i + 1;
        while (j < s.length &&
            !AnalyzeByJsoup._isJsoupActualWhitespace(s.codeUnitAt(j)) &&
            !AnalyzeByJsoup._isJsoupInvisibleChar(s.codeUnitAt(j))) {
          j++;
        }
        write(s.substring(i, j));
        i = j;
      }
    }
  }

  @override
  String toString() => _buf.toString();
}
