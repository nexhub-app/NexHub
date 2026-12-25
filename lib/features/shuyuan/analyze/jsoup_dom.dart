/// org.jsoup.Jsoup.parse 纯 JS 互操作层：容错 HTML 解析 + CSS 选择器子集。
///
/// Rhino 源码可直接调用 jsoup：`Jsoup.parse(html).select(selector)` 后接
/// Element/Elements 的 text/attr/html/first/get/size/forEach 等。QuickJS
/// 无 Java 运行时，这里用纯 ES 实现同形对象：
/// - 容错 HTML 解析（未闭合标签、常见隐式闭合、script/style 原文）；
/// - CSS 选择器：tag/#id/.class/[attr 及运算符]/后代/`>`/`+`/`~`/`,`，
///   以及 :first-child/:nth-child()/:contains()/:not()/:has()/:eq() 等常用伪类；
/// - Element/Elements 常用方法，语义按 jsoup 习惯（text 空白折叠、
///   attr 缺省空串、Elements 支持 get/size/first/last/eachText）。
///
/// 注入顺序在 org/jsoup 连接链之后（[javaExtensionsJsPrelude] →
/// [sourceContextJsPrelude] → 本预置脚本），因此这里只补 parse 能力，
/// 不重复定义 connect。
library;

import 'dart:convert';

import 'html5_entities.dart';
import 'html4_entities.dart';

/// 命名实体表在加载期由 [html4NamedEntities] 注入（252 项 HTML4 全集），
/// 与 Dart 侧 `AnalyzeRule.unescapeHtml` 共用同一份数据，避免双份维护。
final String jsoupDomJsPrelude = _jsoupDomBody
    .replaceFirst(r'$__HTML4_ENT__$', _html4EntitiesJsLiteral())
    .replaceFirst(r'$__HTML5_ENT__$', _html5EntitiesJsLiteral());

/// HTML5 命名实体全集（2125 个带分号名字），jsoup 1.16.2 的命名实体表与之一致
/// （`&equals;`→`=`、`&lang;`→U+27E8、`&NBSP;` 不解）。以 JSON 注入 JS 侧。
String _html5EntitiesJsLiteral() {
  return jsonEncode(html5NamedEntities);
}

String _html4EntitiesJsLiteral() {
  final buf = StringBuffer('{');
  var first = true;
  html4NamedEntities.forEach((name, code) {
    if (!first) buf.write(',');
    first = false;
    buf.write(name);
    buf.write(':');
    buf.write(code);
  });
  // HTML4 表不含 `apos`（HTML5 才有），保留为脚本常见写法。
  buf.write(',apos:39}');
  return buf.toString();
}

final String _jsoupDomBody = r'''
(function (global) {
  "use strict";

  if (!global.org) global.org = {};
  if (!global.org.jsoup) global.org.jsoup = {};
  if (!global.org.jsoup.Jsoup) global.org.jsoup.Jsoup = {};
  var Jsoup = global.org.jsoup.Jsoup;
  if (typeof Jsoup.parse === "function") return;

  // ── 标签分类 ──
  var VOID = {area:1, base:1, br:1, col:1, embed:1, hr:1, img:1, input:1,
    link:1, meta:1, param:1, source:1, track:1, wbr:1};
  var BLOCK = {address:1, article:1, aside:1, blockquote:1, div:1, dl:1,
    dd:1, dt:1, fieldset:1, figcaption:1, figure:1, footer:1, form:1, h1:1,
    h2:1, h3:1, h4:1, h5:1, h6:1, header:1, hr:1, li:1, main:1, nav:1,
    ol:1, p:1, pre:1, section:1, table:1, tbody:1, td:1, tfoot:1, th:1,
    thead:1, tr:1, ul:1};
  // jsoup 1.16.2 `Tag.formatAsBlock()==false` 的已注册标签（`Tag` 静态表
  // 140 项里非块级的 80 项）。不在表里的标签——块级或未注册自定义标签——
  // `formatAsBlock()` 都是 true。仅用于 `text()` 的块尾补空格判定。
  var FMT_FALSE = {a:1, abbr:1, acronym:1, address:1, area:1, b:1, base:1,
    basefont:1, bdi:1, bdo:1, bgsound:1, big:1, br:1, button:1, cite:1,
    code:1, command:1, data:1, datalist:1, del:1, device:1, dfn:1, em:1,
    embed:1, font:1, h1:1, h2:1, h3:1, h4:1, h5:1, h6:1, i:1, iframe:1,
    img:1, input:1, ins:1, kbd:1, keygen:1, label:1, legend:1, li:1, map:1,
    mark:1, menuitem:1, meter:1, mi:1, mn:1, mo:1, msup:1, mtext:1, nobr:1,
    object:1, optgroup:1, option:1, output:1, p:1, param:1, pre:1, progress:1,
    q:1, rb:1, rp:1, rt:1, rtc:1, ruby:1, s:1, samp:1, script:1, select:1,
    small:1, source:1, span:1, strike:1, strong:1, style:1, sub:1, summary:1,
    sup:1, td:1, text:1, textarea:1, th:1, time:1, title:1, track:1, tt:1,
    u:1, var:1, wbr:1};
  // jsoup `Tag.isPreserveWhitespace`：这些元素内的文本不折叠空白。
  var PRESERVE = {pre:1, plaintext:1, title:1, textarea:1};
  var CLOSES = {
    li: {li:1}, td: {td:1, th:1}, th: {td:1, th:1}, tr: {tr:1},
    option: {option:1}, dt: {dt:1, dd:1}, dd: {dt:1, dd:1},
    thead: {tbody:1, tfoot:1}, tbody: {tbody:1, tfoot:1},
    tfoot: {tbody:1}, select: {option:1}
  };

  // HTML4 命名实体码点表（252 项全集，注入见 _html4EntitiesJsLiteral）。
  var ENT = $__HTML4_ENT__$;

  // HTML5 命名实体表（2125 个带分号名字，值与 jsoup 1.16.2 同表）。
  var ENT5 = $__HTML5_ENT__$;

  // jsoup/HTML5 对数值实体 C1 控制区（0x80–0x9F）按 windows-1252 映射：
  // `&#x80;`→€、`&#x85;`→…、`&#x9F;`→Ÿ；未列出的 0x81/0x8D/0x8F/0x90/0x9D
  // 保持原码位。
  var WIN1252 = {0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E,
    0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021, 0x88: 0x02C6, 0x89: 0x2030,
    0x8A: 0x0160, 0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018,
    0x92: 0x2019, 0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013,
    0x97: 0x2014, 0x98: 0x02DC, 0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A,
    0x9C: 0x0153, 0x9E: 0x017E, 0x9F: 0x0178};

  // 实体解码（HTML5 容错口径，与 jsoup tokenizer 一致）：
  // - 有分号：命名实体先查 HTML5 全集（`&equals;`/`&lang;` 等），数字实体都解；
  // - 无分号：数字实体仍解；命名实体只解已知名字（HTML5 遗留名如 `&amp`），
  //   且后继不能是字母数字（`&ampx` 不解）；属性值里后继为 `=` 时也不解
  //   （`&amp=1` 属性保留、文本解为 `&=1`）。
  // - 保留超集：HTML4 大小写不敏感、无分号也解（`&NBSP;`、`&equals`）兜底。
  function decodeEntityToken(e, semi, next, inAttr) {
    if (e.charAt(0) === "#") {
      var code = (e.charAt(1) === "x" || e.charAt(1) === "X")
        ? parseInt(e.substring(2), 16) : parseInt(e.substring(1), 10);
      if (isNaN(code)) return null;
      if (code >= 0x80 && code <= 0x9F) {
        if (WIN1252[code] != null) code = WIN1252[code];
      } else if (code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF)) {
        code = 0xFFFD;
      }
      try { return String.fromCodePoint(code); } catch (_) { return null; }
    }
    if (inAttr && !semi && next === "=") return null;
    var v5 = ENT5[e + (semi ? ";" : "")];
    if (v5 != null) return v5;
    // HTML4 表区分大小写（`&Alpha;` 与 `&alpha;` 是不同实体），
    // 先按原样查，未命中再按小写兜底（兼容 `&NBSP;` 之类写法）。
    var v = ENT[e];
    if (v == null) v = ENT[e.toLowerCase()];
    return v != null ? String.fromCodePoint(v) : null;
  }

  function unescapeHtml(s, inAttr) {
    var text = String(s);
    return text.replace(
      /&(#x?[0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]*)(;?)/g,
      function (m, e, semi, offset) {
        var next = text.charAt(offset + m.length);
        var out = decodeEntityToken(e, !!semi, next, !!inAttr);
        return out == null ? m : out;
      });
  }

  function escapeText(s) {
    // jsoup `Entities.escape`：`&`/`<`/`>` 转义，非断行空格输出 `&nbsp;`。
    return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;")
      .replace(/>/g, "&gt;").replace(/\u00a0/g, "&nbsp;");
  }

  function escapeAttr(s) {
    return String(s).replace(/&/g, "&amp;").replace(/"/g, "&quot;")
      .replace(/</g, "&lt;").replace(/>/g, "&gt;")
      .replace(/\u00a0/g, "&nbsp;");
  }

  // jsoup `StringUtil.normaliseWhitespace` + `trim`：只折叠 ASCII 空白与
  // `\u00a0`（&nbsp;，jsoup `isActuallyWhitespace` 明确包含 160），并丢弃
  // 零宽空格 / 软连字符（`isInvisibleChar`）。
  function normText(s) {
    return String(s).replace(/[\u200b\u00ad]/g, "")
      .replace(/[\t\n\f\r \u00a0]+/g, " ")
      .replace(/^[ \t\n\f\r\u00a0]+/, "")
      .replace(/[ \t\n\f\r\u00a0]+$/, "");
  }

  // jsoup `abs:` 属性：按文档 baseUri 解析相对地址（RFC 3986 简化实现）。
  function resolveUrl(base, url) {
    var u = String(url == null ? "" : url);
    if (!u) return "";
    if (/^[a-zA-Z][a-zA-Z0-9+.\-]*:/.test(u)) return u;
    var b = String(base == null ? "" : base);
    if (!b) return u;
    var schemeMatch = b.match(/^([a-zA-Z][a-zA-Z0-9+.\-]*:)/);
    if (!schemeMatch) return u;
    var scheme = schemeMatch[1];
    if (u.indexOf("//") === 0) return scheme + u;
    var hostStart = b.indexOf("://");
    if (hostStart < 0) return u;
    if (u.charAt(0) === "/") {
      var hostEnd = b.indexOf("/", hostStart + 3);
      return (hostEnd < 0 ? b : b.substring(0, hostEnd)) + u;
    }
    // jsoup `StringUtil.resolve(base, rel)`（1.16.2 实测）：`?query` 保留
    // base 路径、替换 query 并丢弃旧 fragment（base 仅 scheme://host 时补
    // `/`）；`#frag` 保留 base 路径与旧 query、只换 fragment。旧实现落到下方
    // 目录拼接，把 base 路径末段当文件丢掉（审计 §113.3.1）。
    if (u.charAt(0) === "?") {
      var cutQ = b.length;
      var qb = b.indexOf("?");
      var hb = b.indexOf("#");
      if (qb >= 0 && qb < cutQ) cutQ = qb;
      if (hb >= 0 && hb < cutQ) cutQ = hb;
      var bp = b.substring(0, cutQ);
      if (bp.indexOf("/", hostStart + 3) < 0) bp += "/";
      return bp + u;
    }
    if (u.charAt(0) === "#") {
      var hh = b.indexOf("#");
      return (hh >= 0 ? b.substring(0, hh) : b) + u;
    }
    var cut = b.length;
    var q = b.indexOf("?");
    var h = b.indexOf("#");
    if (q >= 0 && q < cut) cut = q;
    if (h >= 0 && h < cut) cut = h;
    var dir = b.substring(0, cut);
    // base 只有 scheme://host（没有路径）时补 `/`：否则下面 lastIndexOf("/")
    // 落在 `//` 的第二个斜杠上，相对地址会被拼成 `https://a.html`（§164 R50-01）。
    if (dir.indexOf("/", hostStart + 3) < 0) dir += "/";
    dir = dir.substring(0, dir.lastIndexOf("/") + 1);
    if (!dir) return u;
    var parts = (dir + u).split("/");
    var out = [];
    for (var i = 0; i < parts.length; i++) {
      var p = parts[i];
      if (p === ".") continue;
      // 保留 scheme 后的空段（https:// 不能被压成 https:/）；只向上消掉
      // 路径段的 ".."，不允许吃掉 scheme/host。
      if (p === "..") { if (out.length > 3) out.pop(); continue; }
      out.push(p);
    }
    return out.join("/");
  }

  // ── 节点 ──
  var orderSeq = 0;

  function SyNode(kind, tag, attrs, parent) {
    this.__kind = kind;
    this.__tag = tag || "";
    this.__attrs = attrs || {};
    this.__children = [];
    this.__parent = parent || null;
    this.__order = 0;
  }

  function textNode(text, data) {
    return {__kind: "text", __text: String(text), __data: !!data,
      __parent: null};
  }

  // 深拷贝（jsoup `Element.clone`）：属性表独立、子节点递归复制。
  function cloneNode(node, parent) {
    if (node.__kind === "text") {
      var t = textNode(node.__text, node.__data);
      t.__parent = parent || null;
      return t;
    }
    if (node.__kind === "comment" || node.__kind === "doctype") {
      return {__kind: node.__kind, __tag: "", __attrs: {}, __children: [],
        __parent: parent || null, __text: node.__text, __order: node.__order};
    }
    var el = new SyNode(node.__kind, node.__tag, {}, parent);
    for (var k in node.__attrs) {
      if (Object.prototype.hasOwnProperty.call(node.__attrs, k)) {
        el.__attrs[k] = node.__attrs[k];
      }
    }
    el.__baseUri = node.__baseUri;
    el.__order = node.__order;
    for (var i = 0; i < node.__children.length; i++) {
      el.__children.push(cloneNode(node.__children[i], el));
    }
    if (node.__kind === "el") attachProto(el);
    return el;
  }

  function parentEl(node) {
    var p = node.__parent;
    return p && p.__kind === "el" ? p : null;
  }

  function prevEl(node) {
    var p = node.__parent;
    if (!p) return null;
    var idx = p.__children.indexOf(node);
    for (var i = idx - 1; i >= 0; i--) {
      if (p.__children[i].__kind === "el") return p.__children[i];
    }
    return null;
  }

  function nextEl(node) {
    var p = node.__parent;
    if (!p) return null;
    var idx = p.__children.indexOf(node);
    for (var i = idx + 1; i < p.__children.length; i++) {
      if (p.__children[i].__kind === "el") return p.__children[i];
    }
    return null;
  }

  function childEls(el) {
    var out = [];
    for (var i = 0; i < el.__children.length; i++) {
      if (el.__children[i].__kind === "el") out.push(el.__children[i]);
    }
    return out;
  }

  // jsoup `IndexEquals/IndexLessThan/IndexGreaterThan` 语义：位置伪类按
  // 「元素在同级元素中的 0 起索引」判定，而不是对结果集切片（27.6.4）。
  function siblingPos(el) {
    var p = parentEl(el);
    if (!p) return null;
    var idx = -1;
    var count = 0;
    for (var i = 0; i < p.__children.length; i++) {
      var c = p.__children[i];
      if (c.__kind !== "el") continue;
      if (c === el) idx = count;
      count++;
    }
    return idx < 0 ? null : {idx: idx, count: count};
  }

  function matchesSel(el, sel) {
    return select(docOf(el), sel).indexOf(el) >= 0;
  }

  // `:has(sel)`：支持 jsoup 的相对写法 `> sel` / `+ sel` / `~ sel`。
  // 旧实现把参数整体交给 select，首段组合符被 parseGroup 归零，
  // `:has(> span)` 退化成「任意后代含 span」。
  function hasMatch(el, raw) {
    var inner = String(raw == null ? "" : raw).trim();
    var lead = inner.charAt(0);
    if (lead !== ">" && lead !== "+" && lead !== "~") {
      return select(el, inner).length > 0;
    }
    inner = inner.substring(1).trim();
    if (lead === ">") {
      var kids = childEls(el);
      if (!inner) return kids.length > 0;
      for (var i = 0; i < kids.length; i++) {
        if (matchesSel(kids[i], inner)) return true;
      }
      return false;
    }
    if (lead === "+") {
      var ns = nextEl(el);
      return !!ns && (!inner || matchesSel(ns, inner));
    }
    var sib = nextEl(el);
    while (sib) {
      if (!inner || matchesSel(sib, inner)) return true;
      sib = nextEl(sib);
    }
    return false;
  }

  function hasVisibleText(root) {
    var stack = [root];
    while (stack.length) {
      var n = stack.pop();
      if (n.__kind === "text") {
        // jsoup Element.hasText → TextNode.isBlank → StringUtil.isWhitespace：
        // 仅 ` \t\n\f\r`（不含 VT，更不含 NBSP/U+3000）（§174 R56-03）。
        if (!n.__data && /[^ \t\n\f\r]/.test(n.__text)) return true;
        continue;
      }
      for (var i = 0; i < n.__children.length; i++) stack.push(n.__children[i]);
    }
    return false;
  }

  function dataOf(root) {
    var out = [];
    (function walk(n) {
      if (n.__kind === "text") {
        if (n.__data) out.push(n.__text);
        return;
      }
      // jsoup `Element.data()`：注释节点的数据也收（doc.data()/div.data()）。
      if (n.__kind === "comment") {
        out.push(n.__text);
        return;
      }
      if (n.__kind !== "el" && n.__kind !== "doc") return;
      for (var i = 0; i < n.__children.length; i++) walk(n.__children[i]);
    })(root);
    return out.join("");
  }

  function allDesc(root) {
    var out = [];
    var stack = [];
    for (var i = root.__children.length - 1; i >= 0; i--) {
      if (root.__children[i].__kind === "el") stack.push(root.__children[i]);
    }
    while (stack.length) {
      var n = stack.pop();
      out.push(n);
      for (var j = n.__children.length - 1; j >= 0; j--) {
        if (n.__children[j].__kind === "el") stack.push(n.__children[j]);
      }
    }
    return out;
  }

  function docOf(node) {
    var n = node;
    while (n && n.__kind !== "doc") n = n.__parent;
    return n || node;
  }

  // ── HTML 解析（容错） ──
  function findTagEnd(s, from) {
    var quote = 0;
    for (var i = from; i < s.length; i++) {
      var c = s.charAt(i);
      if (quote) {
        if (c === quote) quote = 0;
        continue;
      }
      if (c === "\"" || c === "'") { quote = c; continue; }
      if (c === ">") return i;
    }
    return -1;
  }

  function parseAttrs(rest, attrs) {
    var re = /([^\s=\/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/g;
    var m;
    while ((m = re.exec(rest))) {
      var name = String(m[1]).toLowerCase();
      if (!name) continue;
      // jsoup/HTML5：重复属性保留首次出现的值（`<div id=a id=b>` 的 id 是 a）。
      if (Object.prototype.hasOwnProperty.call(attrs, name)) continue;
      var val = m[2] != null ? m[2] : (m[3] != null ? m[3] :
        (m[4] != null ? m[4] : ""));
      attrs[name] = unescapeHtml(val, true);
    }
  }

  function parseHtml(html, baseUri) {
    var src = String(html == null ? "" : html);
    var doc = new SyNode("doc", "#document", {});
    doc.__baseUri = String(baseUri == null ? "" : baseUri);
    var stack = [doc];

    function top() { return stack[stack.length - 1]; }

    function addText(parent, text, data) {
      if (!text) return;
      var node = textNode(data ? text : unescapeHtml(text), data);
      node.__parent = parent;
      parent.__children.push(node);
    }

    // 原文文本（script/style/iframe/xmp/noembed/noframes/plaintext）：不做
    // 实体解码，内容按字面进入文本节点；仅 script/style 记为 data 节点。
    function addRawText(parent, text, data) {
      if (!text) return;
      var node = textNode(text, data);
      node.__parent = parent;
      parent.__children.push(node);
    }

    function addComment(parent, text) {
      parent.__children.push({__kind: "comment", __tag: "", __attrs: {},
        __children: [], __parent: parent, __text: text, __order: 0});
    }

    function addDoctype(parent, name) {
      parent.__children.push({__kind: "doctype", __tag: "", __attrs: {},
        __children: [], __parent: parent, __text: name, __order: 0});
    }

    function closeForStart(tag) {
      while (stack.length > 1) {
        var t = top();
        if (t.__tag === "p" && BLOCK[tag]) { stack.pop(); continue; }
        var set = CLOSES[tag];
        if (set && set[t.__tag]) { stack.pop(); continue; }
        break;
      }
    }

    function closeTag(name) {
      for (var i = stack.length - 1; i > 0; i--) {
        if (stack[i].__tag === name) {
          stack.length = i;
          return;
        }
      }
    }

    var i = 0;
    var n = src.length;
    while (i < n) {
      var lt = src.indexOf("<", i);
      if (lt < 0) {
        addText(top(), src.substring(i), false);
        break;
      }
      if (lt > i) addText(top(), src.substring(i, lt), false);
      if (src.substring(lt, lt + 4) === "<!--") {
        var ce = src.indexOf("-->", lt + 4);
        addComment(top(), ce < 0 ? src.substring(lt + 4)
          : src.substring(lt + 4, ce));
        i = ce < 0 ? n : ce + 3;
        continue;
      }
      if (src.charAt(lt + 1) === "!") {
        var de = src.indexOf(">", lt + 2);
        var dbody = de < 0 ? src.substring(lt + 2)
          : src.substring(lt + 2, de);
        var dtm = /^doctype\b\s*([^\s>]*)/i.exec(dbody);
        if (dtm) addDoctype(top(), dtm[1].toLowerCase());
        i = de < 0 ? n : de + 1;
        continue;
      }
      if (src.charAt(lt + 1) === "?") {
        var de2 = src.indexOf(">", lt + 2);
        i = de2 < 0 ? n : de2 + 1;
        continue;
      }
      var gt = findTagEnd(src, lt + 1);
      if (gt < 0) {
        addText(top(), src.substring(lt), false);
        break;
      }
      var raw = src.substring(lt + 1, gt);
      i = gt + 1;
      if (!raw) continue;
      if (raw.charAt(0) === "/") {
        var endName = raw.substring(1).replace(/^\s+/, "").split(/\s/)[0]
          .toLowerCase();
        if (endName) closeTag(endName);
        continue;
      }
      var tm = /^\s*([^\s\/>]+)/.exec(raw);
      if (!tm) continue;
      var tag = tm[1].toLowerCase();
      var attrs = {};
      parseAttrs(raw.substring(tm[0].length), attrs);
      closeForStart(tag);
      var el = new SyNode("el", tag, attrs, top());
      el.__order = ++orderSeq;
      top().__children.push(el);
      // HTML5 / jsoup：自闭合斜杠只对 void 元素生效；非 void 元素上的尾 `/`
      // 被忽略（`<div/>z</div>` 的 z 仍在 div 内），未加引号属性值末尾的 `/`
      // 属于属性值（`<a href=x/>y</a>` 的 href 是 `x/`）（§164 R50-03）。
      if (VOID[tag]) continue;
      stack.push(el);
      if (tag === "plaintext") {
        // jsoup/HTML5：plaintext 吞掉其后全部输入（无结束标签）。
        addRawText(el, src.substring(i), false);
        i = n;
        stack.pop();
        continue;
      }
      var rawText = tag === "script" || tag === "style" ||
        tag === "iframe" || tag === "xmp" || tag === "noembed" ||
        tag === "noframes";
      var rcData = tag === "textarea" || tag === "title";
      if (rawText || rcData) {
        var lower = src.toLowerCase();
        var closeAt = lower.indexOf("</" + tag, i);
        var contentEnd = closeAt < 0 ? n : closeAt;
        if (rawText) {
          // rawtext：字面内容不解实体；iframe/xmp/noembed/noframes 是普通文本
          // 节点（data() 不收），script/style 是 data 节点。
          addRawText(el, src.substring(i, contentEnd),
            tag === "script" || tag === "style");
        } else {
          // RCDATA（textarea/title）：解实体、忽略内部标签。
          addText(el, src.substring(i, contentEnd), false);
        }
        if (closeAt >= 0) {
          var cgt = src.indexOf(">", closeAt);
          i = cgt < 0 ? n : cgt + 1;
        } else {
          i = n;
        }
        stack.pop();
      }
    }
    return doc;
  }

  // jsoup `Jsoup.parse` 的文档归一：补齐 html/head/body 外壳，并丢弃 body
  // 上下文里没有 table 祖先的表格片段标签（jsoup 在 in-body 模式按解析错误
  // 忽略 td/tr/th…，内容保留、标签丢弃）。
  // 只作用于完整解析入口；`parseFragmentNodes` 仍走原始平铺结果，写操作
  // （html/append/prepend）不会被动包上外壳。
  var TABLE_PARTS = {td: 1, th: 1, tr: 1, thead: 1, tbody: 1, tfoot: 1,
    caption: 1, col: 1, colgroup: 1};
  var HEAD_TAGS = {title: 1, meta: 1, link: 1, base: 1, style: 1};

  function hasAncestorTag(el, tag) {
    var p = el.__parent;
    while (p) {
      if (p.__tag === tag) return true;
      p = p.__parent;
    }
    return false;
  }

  function unwrapNode(el) {
    var p = el.__parent;
    if (!p) return;
    var idx = p.__children.indexOf(el);
    if (idx < 0) return;
    var kids = el.__children.slice();
    el.__children = [];
    el.__parent = null;
    // 先摘掉自身再插入子节点，否则标签本身会留在原位（旧实现漏了这步，
    // 游离 `<td>x</td>` 会变成「x + 空 td」）。
    p.__children.splice(idx, 1);
    for (var i = 0; i < kids.length; i++) {
      kids[i].__parent = p;
      p.__children.splice(idx + i, 0, kids[i]);
    }
  }

  function unwrapStray(el) {
    if (!hasAncestorTag(el, "table")) unwrapNode(el);
  }

  function dropStrayTableCells(root) {
    (function walk(n) {
      var kids = n.__children || [];
      for (var i = kids.length - 1; i >= 0; i--) {
        var c = kids[i];
        if (c.__kind !== "el") continue;
        if (TABLE_PARTS[c.__tag] && !hasAncestorTag(c, "table")) {
          unwrapNode(c);
          continue;
        }
        walk(c);
      }
    })(root);
  }

  function newEl(tag, parent) {
    var el = new SyNode("el", tag, {}, parent);
    el.__order = ++orderSeq;
    attachProto(el);
    return el;
  }

  function normalizeDoc(doc) {
    var kids = doc.__children.slice();
    var htmlEl = null;
    for (var i = 0; i < kids.length; i++) {
      if (kids[i].__kind === "el" && kids[i].__tag === "html") {
        htmlEl = kids[i];
        break;
      }
    }
    if (!htmlEl) {
      htmlEl = newEl("html", doc);
      var head = newEl("head", htmlEl);
      var body = newEl("body", htmlEl);
      htmlEl.__children = [head, body];
      // 文档级保留：位于首个内容 token 之前的注释与 doctype 留在 Document
      // 之下（`<!--pre--><!DOCTYPE html><!--b--><div>x</div><!--post-->` 的
      // pre/doctype/b 在 doc 级，post 归 body）。
      var docPre = [];
      var seenContent = false;
      var seenBody = false;
      for (var j = 0; j < kids.length; j++) {
        var n = kids[j];
        // 纯空白文本节点丢弃（与 jsoup 一样不进入 body 文本）
        if (n.__kind === "text" && !/\S/.test(n.__text)) continue;
        if (!seenContent &&
            (n.__kind === "comment" || n.__kind === "doctype")) {
          n.__parent = doc;
          docPre.push(n);
          continue;
        }
        seenContent = true;
        var isHead = !seenBody && n.__kind === "el" && HEAD_TAGS[n.__tag];
        // 无 html 外壳时，head 阶段内出现的注释归 head（jsoup in-head 模式）。
        var inHeadComment = !seenBody && n.__kind === "comment" && !isHead;
        if (!isHead && !inHeadComment) seenBody = true;
        var target = (isHead || inHeadComment) ? head : body;
        n.__parent = target;
        target.__children.push(n);
      }
      doc.__children = docPre.concat([htmlEl]);
    } else {
      var htmlHead = null;
      var htmlBody = null;
      for (var k = 0; k < htmlEl.__children.length; k++) {
        var hc = htmlEl.__children[k];
        if (hc.__kind !== "el") continue;
        if (!htmlHead && hc.__tag === "head") htmlHead = hc;
        if (!htmlBody && hc.__tag === "body") htmlBody = hc;
      }
      if (!htmlHead) {
        // 显式 <html> 缺 <head> 时也要补 head，并把 html 直属的 head 上下文
        // 元素（title/meta/link/base/style）移入其中（§164 R50-04）。
        htmlHead = newEl("head", htmlEl);
        htmlEl.__children.unshift(htmlHead);
        var headMovers = htmlEl.__children.filter(function (c) {
          return c.__kind === "el" && c.__tag !== "head" &&
              c.__tag !== "body" && HEAD_TAGS[c.__tag];
        });
        for (var hm = 0; hm < headMovers.length; hm++) {
          var hidx = htmlEl.__children.indexOf(headMovers[hm]);
          if (hidx >= 0) htmlEl.__children.splice(hidx, 1);
          headMovers[hm].__parent = htmlHead;
          htmlHead.__children.push(headMovers[hm]);
        }
      }
      if (!htmlBody) {
        var nb = newEl("body", htmlEl);
        var movers = htmlEl.__children.filter(function (c) {
          return c.__kind === "el" && c.__tag !== "head" && c.__tag !== "body";
        });
        for (var m = 0; m < movers.length; m++) {
          var idx = htmlEl.__children.indexOf(movers[m]);
          if (idx >= 0) htmlEl.__children.splice(idx, 1);
          movers[m].__parent = nb;
          nb.__children.push(movers[m]);
        }
        htmlEl.__children.push(nb);
        htmlBody = nb;
      }
      // `</html>` 之后才出现的注释/doctype 在 jsoup 中落入 body 末尾
      // （`<div>x</div></html><!--d-->` 的 d 在 body 内）。
      var htmlPos = doc.__children.indexOf(htmlEl);
      if (htmlPos >= 0) {
        var afterHtml = doc.__children.slice(htmlPos + 1);
        for (var ai = 0; ai < afterHtml.length; ai++) {
          var an = afterHtml[ai];
          if (an.__kind !== "comment" && an.__kind !== "doctype") continue;
          var apos = doc.__children.indexOf(an);
          if (apos >= 0) doc.__children.splice(apos, 1);
          an.__parent = htmlBody;
          htmlBody.__children.push(an);
        }
      }
    }
    dropStrayTableCells(doc);
    return doc;
  }

  function parseFragmentNodes(html) {
    var doc = parseHtml(html);
    var out = doc.__children.slice();
    for (var i = 0; i < out.length; i++) out[i].__parent = null;
    return out;
  }

  function detach(node) {
    var p = node.__parent;
    if (!p) return node;
    var idx = p.__children.indexOf(node);
    if (idx >= 0) p.__children.splice(idx, 1);
    node.__parent = null;
    return node;
  }

  function insertNodes(ref, nodes, after) {
    var p = ref.__parent;
    if (!p) return;
    // jsoup `before(Node)` / `after(Node)` 是「移动」：节点先从原父节点摘下，
    // 再插到 ref 旁（否则同一节点会出现两次，§164 R50-02 验证时暴露）。
    var list = [];
    for (var i = 0; i < nodes.length; i++) {
      var n = nodes[i];
      if (n === ref) continue;
      if (n.__parent) detach(n);
      list.push(n);
    }
    var idx = p.__children.indexOf(ref);
    if (idx < 0) return;
    if (after) idx += 1;
    for (var j = 0; j < list.length; j++) {
      list[j].__parent = p;
      p.__children.splice(idx + j, 0, list[j]);
    }
  }

  function isNodeArg(x) {
    return !!(x && typeof x === "object" && x.__kind);
  }
  function toInsertNodes(html) {
    return isNodeArg(html) ? [html] : parseFragmentNodes(html);
  }

  // ── 文本与序列化 ──
  function textOf(node) {
    // jsoup `Element.text()`：普通文本按 `appendNormalisedWhitespace` 折叠，
    // `pre`/`textarea`/`title`/`plaintext` 内的文本原样保留（旧实现整体
    // normText，`<pre>` 的换行被压成空格）。
    var out = [];
    var hasPreserve = false;
    (function walk(n, sibIdx, parent) {
      if (n.__kind === "text") {
        if (!n.__data) {
          var keep = !!(parent && PRESERVE[parent.__tag]);
          if (keep) hasPreserve = true;
          out.push({t: n.__text, raw: keep});
        }
        return;
      }
      if (n.__kind === "el") {
        if (n.__tag === "script" || n.__tag === "style") return;
        if (n.__tag === "br") { out.push({t: " ", raw: false}); return; }
        var block = BLOCK[n.__tag];
        if (block) out.push({t: " ", raw: false});
        for (var i = 0; i < n.__children.length; i++) {
          walk(n.__children[i], i, n);
        }
        if (block) {
          // jsoup `Element.text()` 的 tail（1.16.2 TextAccumulator）：块元素
          // 后紧跟文本节点，或紧跟 `formatAsBlock()==false` 的行内元素
          // （`<span>`/`<a>`/`<p>` 等）时补空格；注释、`<script>`/`<style>`、
          // 未知标签不补。下标由调用方带入，避免每层一次 indexOf。
          if (parent) {
            var sib = parent.__children[sibIdx + 1];
            if (sib && (sib.__kind === "text" ||
                (sib.__kind === "el" && FMT_FALSE[sib.__tag]))) {
              out.push({t: " ", raw: false});
            }
          }
        }
        return;
      }
      for (var j = 0; j < n.__children.length; j++) {
        walk(n.__children[j], j, n);
      }
    })(node, node.__parent ? node.__parent.__children.indexOf(node) : -1,
      node.__parent);
    if (!hasPreserve) {
      var flat = [];
      for (var k = 0; k < out.length; k++) flat.push(out[k].t);
      return normText(flat.join(""));
    }
    var buf = "";
    for (var m = 0; m < out.length; m++) {
      var seg = out[m];
      if (seg.raw) buf += seg.t;
      else buf = appendNormWhitespace(buf, seg.t);
    }
    return trimAscii(buf);
  }

  // 追加一段文本并按 jsoup `appendNormalisedWhitespace` 折叠：
  // 连续空白压成一个空格，`buf` 末尾已是空白时跳过前导空白。
  function appendNormWhitespace(buf, text) {
    var lastWhite = buf.length > 0 &&
      /[\t\n\f\r \u00a0]/.test(buf.charAt(buf.length - 1));
    var s = String(text);
    for (var i = 0; i < s.length; i++) {
      var c = s.charAt(i);
      if (c === "\u200b" || c === "\u00ad") continue;
      if (c === " " || c === "\t" || c === "\n" ||
          c === "\f" || c === "\r" || c === "\u00a0") {
        if (lastWhite) continue;
        buf += " ";
        lastWhite = true;
      } else {
        buf += c;
        lastWhite = false;
      }
    }
    return buf;
  }

  // jsoup `String.trim()`：去掉首尾码位 <= U+0020 的字符。
  function trimAscii(s) {
    return String(s).replace(/^[\x00-\x20]+/, "").replace(/[\x00-\x20]+$/, "");
  }

  function ownTextOf(el) {
    var out = [];
    for (var i = 0; i < el.__children.length; i++) {
      var c = el.__children[i];
      if (c.__kind === "text" && !c.__data) out.push(c.__text);
      // jsoup `ownText()`：直接子级 `<br>` 记作一个空格
      // （`appendWhitespaceIfBr`），只取文本节点会得到 "xy"。
      else if (c.__kind === "el" && c.__tag === "br") out.push(" ");
    }
    // jsoup `appendNormalisedText`：父元素属于 preserveWhitespace 时原样保留
    // （`<pre>a\n  b</pre>` 的 ownText 不再被压成 "a b"）。
    if (PRESERVE[el.__tag]) return trimAscii(out.join(""));
    return normText(out.join(""));
  }

  // jsoup `Element.wholeOwnText()`：只取直接文本节点，不折叠、不 trim，
  // 直接子级 `<br>` 记作换行。
  function wholeOwnTextOf(el) {
    var out = [];
    for (var i = 0; i < el.__children.length; i++) {
      var c = el.__children[i];
      if (c.__kind === "text" && !c.__data) out.push(c.__text);
      else if (c.__kind === "el" && c.__tag === "br") out.push("\n");
    }
    return out.join("");
  }

  // jsoup `Element.wholeText()`：保留原始空白与换行（不折叠、不 trim），
  // 供 `:containsWholeText` / `:matchText` 使用。
  function wholeTextOf(el) {
    var out = [];
    (function walk(n) {
      if (n.__kind === "text") {
        if (!n.__data) out.push(n.__text);
        return;
      }
      if (n.__kind === "el") {
        if (n.__tag === "script" || n.__tag === "style") return;
        // jsoup `wholeText()`：`<br>` 记作换行（`appendNewlineIfBr`）。
        if (n.__tag === "br") {
          out.push("\n");
          return;
        }
        for (var i = 0; i < n.__children.length; i++) walk(n.__children[i]);
        return;
      }
      for (var j = 0; j < (n.__children || []).length; j++) walk(n.__children[j]);
    })(el);
    return out.join("");
  }

  function serialize(node) {
    if (node.__kind === "text") {
      var ptag = node.__parent ? node.__parent.__tag : "";
      if (node.__data || ptag === "script" || ptag === "style") {
        return node.__text;
      }
      return escapeText(node.__text);
    }
    if (node.__kind === "comment") {
      return "<!--" + node.__text + "-->";
    }
    if (node.__kind === "doctype") {
      return "<!doctype" + (node.__text ? " " + node.__text : "") + ">";
    }
    if (node.__kind === "doc") {
      var docOut = [];
      for (var i = 0; i < node.__children.length; i++) {
        docOut.push(serialize(node.__children[i]));
      }
      return docOut.join("");
    }
    var attrs = "";
    for (var k in node.__attrs) {
      if (!Object.prototype.hasOwnProperty.call(node.__attrs, k)) continue;
      attrs += " " + k + "=\"" + escapeAttr(node.__attrs[k]) + "\"";
    }
    var inner = [];
    for (var j = 0; j < node.__children.length; j++) {
      inner.push(serialize(node.__children[j]));
    }
    // 空元素（br/img/input…）不能输出闭合标签：jsoup `outerHtml` 是
    // `<br>`，旧实现输出 `<br></br>`，回写正文/比对都会带上伪结束标签。
    if (VOID[node.__tag] && inner.length === 0) {
      return "<" + node.__tag + attrs + ">";
    }
    return "<" + node.__tag + attrs + ">" + inner.join("") + "</" +
      node.__tag + ">";
  }

  // ── CSS 选择器 ──
  function splitTop(s, sep) {
    var out = [];
    var start = 0;
    var depth = 0;
    var quote = 0;
    for (var i = 0; i < s.length; i++) {
      var c = s.charAt(i);
      if (quote) {
        if (c === quote) quote = 0;
        continue;
      }
      if (c === "\"" || c === "'") { quote = c; continue; }
      if (c === "[" || c === "(") { depth++; continue; }
      if (c === "]" || c === ")") { if (depth > 0) depth--; continue; }
      if (c === sep && depth === 0) {
        out.push(s.substring(start, i));
        start = i + 1;
      }
    }
    out.push(s.substring(start));
    return out;
  }

  function readIdent(s, i) {
    var out = "";
    while (i < s.length) {
      var c = s.charAt(i);
      if (c === "\\") {
        if (i + 1 < s.length) { out += s.charAt(i + 1); i += 2; continue; }
        break;
      }
      if (/[A-Za-z0-9_\-\u00a0-\uffff]/.test(c)) { out += c; i++; continue; }
      break;
    }
    return {name: out, next: i};
  }

  function matchBracket(s, i) {
    var depth = 0;
    var quote = 0;
    for (var j = i; j < s.length; j++) {
      var c = s.charAt(j);
      if (quote) {
        if (c === quote) quote = 0;
        continue;
      }
      if (c === "\"" || c === "'") { quote = c; continue; }
      if (c === "[") depth++;
      else if (c === "]") {
        depth--;
        if (depth === 0) return j;
      }
    }
    return -1;
  }

  function matchParen(s, i) {
    var depth = 0;
    var quote = 0;
    for (var j = i; j < s.length; j++) {
      var c = s.charAt(j);
      if (quote) {
        if (c === quote) quote = 0;
        continue;
      }
      if (c === "\"" || c === "'") { quote = c; continue; }
      if (c === "(") depth++;
      else if (c === ")") {
        depth--;
        if (depth === 0) return j;
      }
    }
    return -1;
  }

  function unquote(v) {
    var s = String(v == null ? "" : v).trim();
    if (s.length >= 2 &&
        ((s.charAt(0) === "\"" && s.charAt(s.length - 1) === "\"") ||
         (s.charAt(0) === "'" && s.charAt(s.length - 1) === "'"))) {
      return s.substring(1, s.length - 1);
    }
    return s;
  }

  function parseAttrExpr(inner) {
    // 按 jsoup `byAttribute` 的顺序解析：名字 → 运算符 → 余下全部当值（可带
    // 空格，jsoup 不要求引号）→ 尾部可选的 ` i` / ` s` 标志。
    var s = String(inner).trim();
    if (!s) return null;
    // jsoup `[^attrPrefix]`：存在以该前缀开头的属性（`Evaluator.AttributeStarting`）。
    if (s.charAt(0) === "^" && s.indexOf("=") < 0) {
      var pre = s.substring(1).trim();
      if (!pre) return null;
      return {name: pre.toLowerCase(), op: "^", value: "", flag: ""};
    }
    var mi = /^([^\s~|^$*!=\]]+)\s*/.exec(s);
    if (!mi) return {name: "", op: "never", value: "", flag: ""};
    var name = String(mi[1]).toLowerCase();
    var rest = s.substring(mi[0].length);
    if (!rest) return {name: name, op: null, value: "", flag: ""};
    var ops = ["!=", "^=", "$=", "*=", "~=", "|=", "="];
    var op = null;
    for (var i = 0; i < ops.length; i++) {
      if (rest.indexOf(ops[i]) === 0) {
        op = ops[i];
        rest = rest.substring(op.length);
        break;
      }
    }
    if (!op) return {name: "", op: "never", value: "", flag: ""};
    var raw = rest.trim();
    if (raw.charAt(0) === "\"" || raw.charAt(0) === "'") {
      var q = raw.charAt(0);
      var end = -1;
      for (var j = 1; j < raw.length; j++) {
        if (raw.charAt(j) === "\\") { j++; continue; }
        if (raw.charAt(j) === q) { end = j; break; }
      }
      if (end < 0) return {name: "", op: "never", value: "", flag: ""};
      var quoted = raw.substring(1, end).replace(/\\(.)/g, "$1");
      var tail = raw.substring(end + 1).trim().toLowerCase();
      if (tail && tail !== "i" && tail !== "s") {
        return {name: "", op: "never", value: "", flag: ""};
      }
      return {name: name, op: op, value: quoted, flag: tail};
    }
    var flag = "";
    var fm = /\s+([iIsS])$/.exec(raw);
    if (fm) {
      flag = String(fm[1]).toLowerCase();
      raw = raw.substring(0, fm.index);
    }
    return {
      name: name,
      op: op,
      value: raw.replace(/\\(.)/g, "$1"),
      flag: flag
    };
  }

  function parseCompound(s) {
    var c = {tag: "*", id: "", classes: [], attrs: [], pseudos: [],
      coll: []};
    var i = 0;
    while (i < s.length) {
      var ch = s.charAt(i);
      if (ch === "*") { i++; continue; }
      if (ch === "#") {
        var rid = readIdent(s, i + 1);
        c.id = rid.name;
        i = rid.next;
        continue;
      }
      if (ch === ".") {
        var rcls = readIdent(s, i + 1);
        if (rcls.name) c.classes.push(rcls.name);
        i = rcls.next;
        continue;
      }
      if (ch === "[") {
        var bend = matchBracket(s, i);
        if (bend < 0) break;
        var a = parseAttrExpr(s.substring(i + 1, bend));
        if (a) c.attrs.push(a);
        i = bend + 1;
        continue;
      }
      if (ch === ":") {
        i++;
        if (s.charAt(i) === ":") i++;
        var rp = readIdent(s, i);
        var name = rp.name.toLowerCase();
        i = rp.next;
        var arg = null;
        if (s.charAt(i) === "(") {
          var pend = matchParen(s, i);
          if (pend < 0) break;
          arg = s.substring(i + 1, pend);
          i = pend + 1;
        }
        // `:eq/:lt/:gt` 是 jsoup 的同级索引判定，随复合选择器逐段生效。
        // `:first/:last` 是 NexHub 扩展，按同级第一个 / 最后一个求值（等价
        // `:first-child` / `:last-child`），与 Dart 规则路径同口径；旧实现按
        // 结果集切片，同一条规则在 `@js` 与 CSS 路径会得到不同条数。
        if (name === "first") {
          c.pseudos.push({name: "eq", arg: "0"});
        } else if (name === "last") {
          c.pseudos.push({name: "eq", arg: "-1"});
        } else {
          c.pseudos.push({name: name, arg: arg});
        }
        continue;
      }
      var rt = readIdent(s, i);
      if (rt.name) {
        c.tag = rt.name.toLowerCase();
        i = rt.next;
        continue;
      }
      i++;
    }
    return c;
  }

  function parseGroup(text) {
    var s = String(text);
    var parts = [];
    var i = 0;
    var pending = "";
    var first = true;
    while (i < s.length) {
      var hadSpace = false;
      while (i < s.length && /\s/.test(s.charAt(i))) {
        hadSpace = true;
        i++;
      }
      if (i >= s.length) break;
      var ch = s.charAt(i);
      if (ch === ">" || ch === "+" || ch === "~") {
        pending = ch;
        i++;
        continue;
      }
      var start = i;
      var depth = 0;
      var quote = 0;
      while (i < s.length) {
        var c = s.charAt(i);
        if (quote) {
          if (c === quote) quote = 0;
          i++;
          continue;
        }
        if (c === "\"" || c === "'") { quote = c; i++; continue; }
        if (c === "[" || c === "(") { depth++; i++; continue; }
        if (c === "]" || c === ")") { if (depth > 0) depth--; i++; continue; }
        if (depth === 0 && (c === ">" || c === "+" || c === "~")) break;
        if (depth === 0 && /\s/.test(c)) break;
        i++;
      }
      if (i === start) { i++; continue; }
      var comb = first ? null : (pending || (hadSpace ? " " : " "));
      parts.push({c: parseCompound(s.substring(start, i)), comb: comb});
      first = false;
      pending = "";
    }
    return parts;
  }

  function nthMatch(idx, expr) {
    var e = String(expr == null ? "" : expr).replace(/\s+/g, "").toLowerCase();
    if (!e) return false;
    if (e === "odd") return idx % 2 === 1;
    if (e === "even") return idx % 2 === 0;
    var m = /^([+-]?\d*)n([+-]\d+)?$/.exec(e);
    if (m) {
      var a = m[1] === "" || m[1] === "+" ? 1 :
        (m[1] === "-" ? -1 : parseInt(m[1], 10));
      var b = m[2] ? parseInt(m[2], 10) : 0;
      if (a === 0) return idx === b;
      var k = (idx - b) / a;
      return k >= 0 && Math.floor(k) === k;
    }
    return idx === parseInt(e, 10);
  }

  function elemIndex(el, fromEnd, ofType) {
    var p = el.__parent;
    if (!p) return 0;
    var list = [];
    for (var i = 0; i < p.__children.length; i++) {
      var c = p.__children[i];
      if (c.__kind !== "el") continue;
      if (ofType && c.__tag !== el.__tag) continue;
      list.push(c);
    }
    var idx = list.indexOf(el);
    if (idx < 0) return 0;
    return fromEnd ? list.length - idx : idx + 1;
  }

  function hasClass(el, name) {
    var cls = el.__attrs["class"];
    if (cls == null) return false;
    // jsoup：大小写不敏感；只按 Java 空白（空格 \t \n \f \r）分隔，NBSP 不是
    // 分隔符（§164 R50-06）。
    var want = String(name).toLowerCase();
    var parts = String(cls).split(/[ \t\n\f\r]+/);
    for (var i = 0; i < parts.length; i++) {
      if (parts[i] && parts[i].toLowerCase() === want) return true;
    }
    return false;
  }

  // jsoup Element.classNames：只按 ASCII 空白切分，保留原大小写与顺序。
  function classNamesOf(el) {
    var cls = el.__attrs["class"];
    if (cls == null) return [];
    return String(cls).split(/[ \t\n\x0B\f\r]+/).filter(function (s) {
      return !!s;
    });
  }

  function isBlankClass(name) {
    return !name || !/[^ \t\n\x0B\f\r]/.test(name);
  }

  function hasAttrPrefix(el, prefix) {
    if (!prefix) return false;
    var want = String(prefix).toLowerCase();
    for (var k in el.__attrs) {
      if (!Object.prototype.hasOwnProperty.call(el.__attrs, k)) continue;
      if (String(k).toLowerCase().indexOf(want) === 0) return true;
    }
    return false;
  }

  // ── Java 正则方言 → JS RegExp（对齐 analyze_jsoup.dart 的 RegexCompat 路径）──
  // JS 引擎正则与 Java `Pattern` 的差异同样影响 `@js:` 规则里 `doc.select(...)`：
  // 开头的整段内联标志 `(?i)`/`(?s)`/`(?m)`、`\Q…\E` 字面量、占有量词
  // `*+`/`++`/`?+`/`{n,m}+`、`\p{…}` 属性类（QuickJS 需 `u` 标志）。
  // 无法翻译/编译时返回 null（调用方按不匹配处理，与 Dart 侧一致）。
  var javaRegexCache = {};
  var javaRegexCacheCount = 0;

  function _escapeRegexLiteral(s) {
    return String(s).replace(/[\\^$.*+?()[\]{}|]/g, "\\$&");
  }

  function _mapJavaUnicodeProp(prop) {
    var p = String(prop);
    // Java 的 `\p{Alpha}`/`\p{Lower}`/… 单字别名与 JS 的 Unicode 属性名不同。
    if (p === "Alpha") return "Alphabetic";
    if (p === "Lower") return "Lowercase";
    if (p === "Upper") return "Uppercase";
    if (p === "Digit") return "Nd";
    if (p === "Space") return "White_Space";
    if (p === "Punct") return "P";
    if (p.indexOf("Is") === 0) {
      var rest = p.substring(2);
      // Java `IsLatin`/`IsHan` 是脚本名；`IsAlphabetic` 是二元属性。
      if (/^(Alphabetic|Lowercase|Uppercase|White_Space|Digit|Space|Alpha|Lower|Upper|Punct|ASCII|Join_Control)$/.test(rest)) {
        return _mapJavaUnicodeProp(rest);
      }
      return "Script=" + rest;
    }
    return p;
  }

  function _translateJavaRegex(src) {
    var flags = "";
    var s = String(src);
    // 1) 开头的整段内联标志（Java 允许 `(?i)(?s)` 重复叠加）。
    var fm = /^\(\?([ismxuUd]+)\)/.exec(s);
    while (fm) {
      var f = fm[1];
      for (var fi = 0; fi < f.length; fi++) {
        var fc = f.charAt(fi);
        if (fc === "i" || fc === "s" || fc === "m") {
          if (flags.indexOf(fc) < 0) flags += fc;
        } else if (fc === "u" || fc === "U" || fc === "d") {
          if (flags.indexOf("u") < 0) flags += "u";
        }
      }
      s = s.substring(fm[0].length);
      fm = /^\(\?([ismxuUd]+)\)/.exec(s);
    }
    var out = "";
    var i = 0;
    var inClass = 0;
    var hadUnicodeProp = false;
    while (i < s.length) {
      var c = s.charAt(i);
      if (c === "\\") {
        var n = s.charAt(i + 1);
        if (n === "Q") {
          var end = s.indexOf("\\E", i + 2);
          var lit = end < 0 ? s.substring(i + 2) : s.substring(i + 2, end);
          out += _escapeRegexLiteral(lit);
          i = end < 0 ? s.length : end + 2;
          continue;
        }
        if (n === "E") { i += 2; continue; }
        if (n === "p" || n === "P") {
          if (s.charAt(i + 2) === "{") {
            var close = s.indexOf("}", i + 3);
            if (close > 0) {
              out += "\\" + n + "{" + _mapJavaUnicodeProp(s.substring(i + 3, close)) + "}";
              hadUnicodeProp = true;
              if (flags.indexOf("u") < 0) flags += "u";
              i = close + 1;
              continue;
            }
          }
          out += c + n; i += 2; continue;
        }
        if (n === "A") { out += "^"; i += 2; continue; }
        if (n === "z" || n === "Z") { out += "$"; i += 2; continue; }
        if (n === "R") {
          out += "(?:\\r\\n|[\\r\\n\\u0085\\u2028\\u2029])";
          i += 2; continue;
        }
        if (n === "0" && /[0-7]/.test(s.charAt(i + 2))) {
          var om = /^0([0-7]{1,3})/.exec(s.substring(i));
          if (om) {
            out += "\\x" + ("0" + parseInt(om[1], 8).toString(16)).slice(-2);
            i += om[0].length; continue;
          }
        }
        out += c + n; i += 2; continue;
      }
      if (c === "[") inClass++;
      else if (c === "]") { if (inClass > 0) inClass--; }
      // 占有量词 `*+`/`++`/`?+`/`{n,m}+`：JS 无占有语义，降级为贪婪量词
      //（匹配/查找语义等价，仅回溯性能不同）。
      if (!inClass && (c === "*" || c === "+" || c === "?") && s.charAt(i + 1) === "+") {
        out += c; i += 2; continue;
      }
      if (!inClass && c === "}" && s.charAt(i + 1) === "+") {
        out += c; i += 2; continue;
      }
      out += c; i++;
    }
    return {pattern: out, flags: flags, hadUnicodeProp: hadUnicodeProp};
  }

  function compileJavaRegex(src, forceCi) {
    var key = (forceCi === true ? "i:" : "s:") + String(src);
    if (Object.prototype.hasOwnProperty.call(javaRegexCache, key)) {
      return javaRegexCache[key];
    }
    var re = null;
    try {
      var tr = _translateJavaRegex(src);
      var flags = tr.flags;
      if (forceCi === true && flags.indexOf("i") < 0) flags += "i";
      try {
        re = new RegExp(tr.pattern, flags);
      } catch (e1) {
        if (flags.indexOf("u") >= 0 && !tr.hadUnicodeProp) {
          re = new RegExp(tr.pattern, flags.replace(/u/g, ""));
        } else {
          re = null;
        }
      }
    } catch (e2) {
      re = null;
    }
    if (javaRegexCacheCount > 512) {
      javaRegexCache = {};
      javaRegexCacheCount = 0;
    }
    javaRegexCache[key] = re;
    javaRegexCacheCount++;
    return re;
  }

  function matchAttr(el, a) {
    if (a.op === "never") return false;
    if (a.op === "^") return hasAttrPrefix(el, a.name);
    var exists = Object.prototype.hasOwnProperty.call(el.__attrs, a.name);
    var v = el.__attrs[a.name];
    if (a.op == null) return exists;
    // jsoup 1.16.2：`=`/`!=`/`^=`/`$=`/`*=`/`|=` 默认不区分大小写；` s` 强制
    // 区分（NexHub 既有超集标志），` i` 仍是忽略大小写（对 `~=` 也生效）。
    // 与 analyze_jsoup.dart `_matchAttrCond` 同口径（真实 jar 探针见 §135.3.2）。
    var ci = a.flag !== "s";
    var actual = v == null ? "" : String(v);
    var have = ci ? actual.toLowerCase() : actual;
    var raw = String(a.value == null ? "" : a.value);
    var lower = raw.toLowerCase();
    if (a.op === "=") {
      if (!exists) return false;
      var wantEq = ci ? raw.trim().toLowerCase() : raw;
      var haveTrimmed = ci ? actual.trim().toLowerCase() : actual.trim();
      return haveTrimmed === wantEq;
    }
    if (a.op === "!=") {
      var wantNe = ci ? raw.trim().toLowerCase() : raw;
      return have !== wantNe;
    }
    if (a.op === "^=") {
      var wantPre = ci ? lower : raw;
      return exists && have.indexOf(wantPre) === 0;
    }
    if (a.op === "$=") {
      var wantSuf = ci ? lower : raw;
      return exists && wantSuf.length <= have.length &&
        have.substring(have.length - wantSuf.length) === wantSuf;
    }
    if (a.op === "*=") {
      var wantSub = ci ? raw.trim().toLowerCase() : raw;
      return exists && have.indexOf(wantSub) >= 0;
    }
    if (a.op === "~=") {
      if (!exists) return false;
      // jsoup `Evaluator.AttributeWithValueMatching`：值当 Java 正则 find
      //（不锚定、默认区分大小写，仅 ` i` 或内联标志忽略大小写）。
      var regexCi = a.flag === "i";
      var re = compileJavaRegex(raw, regexCi);
      if (re != null) return re.test(actual);
      if (!raw) return false;
      var wantWord = regexCi ? lower : raw;
      var haveWord = regexCi ? actual.toLowerCase() : actual;
      var words = haveWord.split(/[ \t\n\r\f]+/);
      for (var wi = 0; wi < words.length; wi++) {
        if (words[wi] && words[wi] === wantWord) return true;
      }
      return false;
    }
    if (a.op === "|=") {
      var wantLang = ci ? lower : raw;
      return exists && (have === wantLang || have.indexOf(wantLang + "-") === 0);
    }
    return false;
  }

  function matchPseudo(el, p) {
    var name = p.name;
    var arg = p.arg == null ? "" : p.arg;
    if ((name === "nth-child" || name === "nth-last-child" ||
         name === "nth-of-type" || name === "nth-last-of-type") &&
        /(^|\s)of(\s|$)/i.test(arg)) {
      // `:nth-child(an+b of S)` 是 jsoup 1.18 的写法，这里未实现：宁可空，
      // 也不能把 `2 of .a` 当成 `2` 静默命中错误元素（与 Dart 规则路径同口径）。
      return false;
    }
    if (name === "first-child") return !prevEl(el);
    if (name === "last-child") return !nextEl(el);
    if (name === "only-child") return !prevEl(el) && !nextEl(el);
    if (name === "first-of-type") return elemIndex(el, false, true) === 1;
    if (name === "last-of-type") {
      return elemIndex(el, true, true) === 1;
    }
    if (name === "only-of-type") {
      return elemIndex(el, false, true) === 1 &&
        elemIndex(el, true, true) === 1;
    }
    if (name === "nth-child") return nthMatch(elemIndex(el, false, false), arg);
    if (name === "nth-last-child") {
      return nthMatch(elemIndex(el, true, false), arg);
    }
    if (name === "nth-of-type") return nthMatch(elemIndex(el, false, true), arg);
    if (name === "nth-last-of-type") {
      return nthMatch(elemIndex(el, true, true), arg);
    }
    if (name === "empty") {
      // jsoup 1.16.2 `Evaluator.IsEmpty`：注释/声明不计；遇到第一个文本
      // 节点直接返回它是否空白（只认 ASCII 空白 `\t\n\f\r `，空白文本即使
      // 后面还有元素也判空）；元素或 script/style 的 data 文本判非空。
      for (var i = 0; i < el.__children.length; i++) {
        var c = el.__children[i];
        if (c.__kind === "text") {
          if (c.__data) return false;
          return !/[^\t\n\f\r ]/.test(c.__text || "");
        }
        return false;
      }
      return true;
    }
    if (name === "contains") {
      // jsoup `ContainsText`：搜索文本同样归一空白并 trim，否则多打一个空格
      // 的 `:contains(第一章  开端)` 永远不命中。`normText` 同时折叠与 trim。
      return textOf(el).toLowerCase()
        .indexOf(normText(unquote(arg)).toLowerCase()) >= 0;
    }
    if (name === "containsown") {
      return ownTextOf(el).toLowerCase()
        .indexOf(normText(unquote(arg)).toLowerCase()) >= 0;
    }
    if (name === "containswholetext") {
      var whole = wholeTextOf(el);
      return whole.toLowerCase().indexOf(unquote(arg).toLowerCase()) >= 0;
    }
    if (name === "containswholenormalizedtext") {
      var norm = normText(wholeTextOf(el));
      return norm.toLowerCase().indexOf(unquote(arg).toLowerCase()) >= 0;
    }
    if (name === "containswholeowntext") {
      return wholeOwnTextOf(el).toLowerCase()
        .indexOf(unquote(arg).toLowerCase()) >= 0;
    }
    if (name === "containsdata") {
      return dataOf(el).toLowerCase()
        .indexOf(unquote(arg).toLowerCase()) >= 0;
    }
    if (name === "matcheswholetext") {
      var reW = compileJavaRegex(unquote(arg), false);
      return reW != null && reW.test(wholeTextOf(el));
    }
    if (name === "matcheswholeowntext") {
      var reWO = compileJavaRegex(unquote(arg), false);
      return reWO != null && reWO.test(wholeOwnTextOf(el));
    }
    if (name === "hastext") return normText(textOf(el)).length > 0;
    if (name === "matchtext") {
      var reT = compileJavaRegex(unquote(arg), false);
      return reT != null && reT.test(wholeTextOf(el));
    }
    if (name === "eq" || name === "lt" || name === "gt") {
      var pos = siblingPos(el);
      var n = parseInt(arg, 10);
      if (!pos || isNaN(n)) return false;
      var idx = n < 0 ? pos.count + n : n;
      if (name === "eq") return pos.idx === idx;
      if (name === "lt") return pos.idx < idx;
      return pos.idx > idx;
    }
    if (name === "has") return hasMatch(el, arg);
    if (name === "not") {
      var all = select(docOf(el), arg);
      return all.indexOf(el) < 0;
    }
    if (name === "is") {
      // jsoup `:is(选择器列表)`：任一选择器命中即可（select 自身已按逗号分组）。
      var hit = select(docOf(el), arg);
      return hit.indexOf(el) >= 0;
    }
    if (name === "matches") {
      var reM = compileJavaRegex(unquote(arg), false);
      return reM != null && reM.test(textOf(el));
    }
    if (name === "matchesown") {
      var reMO = compileJavaRegex(unquote(arg), false);
      return reMO != null && reMO.test(ownTextOf(el));
    }
    if (name === "root") return !parentEl(el) || el.__parent.__kind === "doc";
    if (name === "header") return /^h[1-6]$/.test(el.__tag);
    return false;
  }

  function matchCompound(el, c) {
    if (c.tag !== "*" && el.__tag !== c.tag) return false;
    if (c.id && String(el.__attrs["id"] || "") !== c.id) return false;
    for (var i = 0; i < c.classes.length; i++) {
      if (!hasClass(el, c.classes[i])) return false;
    }
    for (var j = 0; j < c.attrs.length; j++) {
      if (!matchAttr(el, c.attrs[j])) return false;
    }
    for (var k = 0; k < c.pseudos.length; k++) {
      if (!matchPseudo(el, c.pseudos[k])) return false;
    }
    return true;
  }

  function matchParts(el, parts) {
    var last = parts.length - 1;
    if (!matchCompound(el, parts[last].c)) return false;
    var cur = el;
    for (var i = last; i > 0; i--) {
      var comb = parts[i].comb;
      var prev = parts[i - 1].c;
      if (comb === ">") {
        cur = parentEl(cur);
        if (!cur || !matchCompound(cur, prev)) return false;
      } else if (comb === "+") {
        cur = prevEl(cur);
        if (!cur || !matchCompound(cur, prev)) return false;
      } else if (comb === "~") {
        var s = prevEl(cur);
        var found = null;
        while (s) {
          if (matchCompound(s, prev)) { found = s; break; }
          s = prevEl(s);
        }
        if (!found) return false;
        cur = found;
      } else {
        var p = parentEl(cur);
        var hit = null;
        while (p) {
          if (matchCompound(p, prev)) { hit = p; break; }
          p = parentEl(p);
        }
        if (!hit) return false;
        cur = hit;
      }
    }
    return true;
  }

  function applyColl(list, coll) {
    var out = list;
    for (var i = 0; i < coll.length; i++) {
      var p = coll[i];
      if (p.name === "first") out = out.slice(0, 1);
      else if (p.name === "last") out = out.slice(Math.max(0, out.length - 1));
    }
    return out;
  }

  // jsoup 选择结果按文档序返回；DOM 被移动/插入后解析顺序号 __order 不再可信，
  // 必须按当前树位置排序（§164 R50-02）。
  function docRoot(n) {
    while (n.__parent) n = n.__parent;
    return n;
  }
  function compareDocOrder(a, b) {
    if (a === b) return 0;
    var ra = docRoot(a);
    var rb = docRoot(b);
    if (ra !== rb) return 0;
    var list = allDesc(ra);
    return list.indexOf(a) - list.indexOf(b);
  }
  function select(root, selector) {
    var sel = String(selector == null ? "" : selector).trim();
    if (!sel) return elements([]);
    var groups = splitTop(sel, ",");
    var all = allDesc(root);
    // jsoup Collector 从根开始匹配：Element.select 包含元素自身（Document 不参与）。
    if (root.__kind === "el") all.unshift(root);
    var out = [];
    for (var i = 0; i < groups.length; i++) {
      var g = groups[i].trim();
      if (!g) continue;
      var parts = parseGroup(g);
      if (!parts.length) continue;
      var cand = [];
      for (var j = 0; j < all.length; j++) {
        if (matchParts(all[j], parts)) cand.push(all[j]);
      }
      cand = applyColl(cand, parts[parts.length - 1].c.coll);
      out = out.concat(cand);
    }
    out.sort(function (a, b) { return all.indexOf(a) - all.indexOf(b); });
    var uniq = [];
    for (var k = 0; k < out.length; k++) {
      if (uniq.indexOf(out[k]) < 0) uniq.push(out[k]);
    }
    return elements(uniq);
  }

  // ── Element / Document 方法 ──
  function firstByTag(root, tag) {
    var all = allDesc(root);
    for (var i = 0; i < all.length; i++) {
      if (all[i].__tag === tag) return all[i];
    }
    return null;
  }

  var NodeProto = {
    select: function (sel) { return select(this, sel); },
    selectFirst: function (sel) {
      var list = select(this, sel);
      return list.length ? list[0] : null;
    },
    is: function (sel) {
      var all = select(docOf(this), sel);
      return all.indexOf(this) >= 0;
    },
    text: function (value) {
      // jsoup `Element.text(String)`：写入时清空子节点只留一个文本节点。
      if (arguments.length >= 1) {
        this.__children = [];
        var t = textNode(String(value == null ? "" : value), false);
        t.__parent = this;
        this.__children.push(t);
        return this;
      }
      return textOf(this);
    },
    ownText: function () { return ownTextOf(this); },
    wholeText: function () { return wholeTextOf(this); },
    wholeOwnText: function () { return wholeOwnTextOf(this); },
    attr: function (key, value) {
      var raw = String(key == null ? "" : key);
      var abs = raw.toLowerCase().indexOf("abs:") === 0;
      var k = abs ? raw.substring(4).toLowerCase() : raw.toLowerCase();
      if (arguments.length >= 2) {
        this.__attrs[k] = String(value == null ? "" : value);
        return this;
      }
      var v = this.__attrs[k];
      if (v == null) return "";
      if (!abs) return String(v);
      var doc = docOf(this);
      return resolveUrl(doc ? doc.__baseUri : "", String(v));
    },
    hasAttr: function (key) {
      return Object.prototype.hasOwnProperty.call(
        this.__attrs, String(key).toLowerCase());
    },
    html: function (value) {
      if (arguments.length >= 1) {
        this.__children = [];
        var nodes = parseFragmentNodes(value);
        for (var i = 0; i < nodes.length; i++) {
          nodes[i].__parent = this;
          this.__children.push(nodes[i]);
        }
        return this;
      }
      var out = [];
      for (var j = 0; j < this.__children.length; j++) {
        out.push(serialize(this.__children[j]));
      }
      return out.join("");
    },
    outerHtml: function () { return serialize(this); },
    id: function () { return String(this.__attrs["id"] || ""); },
    hasClass: function (name) { return hasClass(this, String(name)); },
    classNames: function () {
      return classNamesOf(this);
    },
    getElementsByClass: function (name) {
      return select(this, "." + String(name));
    },
    getElementsByTag: function (tag) {
      return select(this, String(tag));
    },
    getElementById: function (id) {
      var list = select(this, "#" + String(id));
      return list.length ? list[0] : null;
    },
    parent: function () { return parentEl(this); },
    // jsoup Node.parentNode() 别名（书源 @js 规则常调用）
    parentNode: function () { return parentEl(this); },
    parents: function () {
      var out = [];
      var p = parentEl(this);
      while (p) {
        out.push(p);
        p = parentEl(p);
      }
      return elements(out);
    },
    children: function () {
      var out = [];
      for (var i = 0; i < this.__children.length; i++) {
        if (this.__children[i].__kind === "el") out.push(this.__children[i]);
      }
      return elements(out);
    },
    child: function (i) {
      var kids = this.children();
      var idx = i < 0 ? kids.length + i : i;
      return kids[idx] || null;
    },
    // jsoup `Node` 的子节点访问（注释/doctype 也成为文档节点后，脚本可用
    // `childNode(i)` / `childNodes()` / `textNodes()` / `dataNodes()` 检查）。
    childNode: function (i) {
      var idx = i < 0 ? this.__children.length + i : i;
      return idx >= 0 && idx < this.__children.length
        ? this.__children[idx] : null;
    },
    childNodeSize: function () { return this.__children.length; },
    childNodes: function () {
      var arr = this.__children.slice();
      Object.setPrototypeOf(arr, NodesProto);
      return arr;
    },
    textNodes: function () {
      var out = [];
      for (var i = 0; i < this.__children.length; i++) {
        var c = this.__children[i];
        if (c.__kind === "text" && !c.__data) out.push(c);
      }
      Object.setPrototypeOf(out, NodesProto);
      return out;
    },
    dataNodes: function () {
      var out = [];
      for (var i = 0; i < this.__children.length; i++) {
        var c = this.__children[i];
        if (c.__kind === "text" && c.__data) out.push(c);
      }
      Object.setPrototypeOf(out, NodesProto);
      return out;
    },
    getData: function () {
      if (this.__kind === "comment") return this.__text;
      if (this.__kind === "text" && this.__data) return this.__text;
      return "";
    },
    tagName: function (value) {
      if (arguments.length >= 1) {
        this.__tag = String(value == null ? "" : value).toLowerCase();
        return this;
      }
      return this.__tag;
    },
    nodeName: function () {
      // jsoup `Node.nodeName()`：元素是小写 tagName，其它节点是 `#document`
      // / `#text` / `#comment` / `#doctype`（旧实现把元素大写，与 jsoup 相反）。
      if (this.__kind === "doc") return "#document";
      if (this.__kind === "text") return "#text";
      if (this.__kind === "comment") return "#comment";
      if (this.__kind === "doctype") return "#doctype";
      return this.__tag;
    },
    nextElementSibling: function () { return nextEl(this); },
    previousElementSibling: function () { return prevEl(this); },
    nextElementSiblings: function () {
      var out = [];
      var n = nextEl(this);
      while (n) { out.push(n); n = nextEl(n); }
      return elements(out);
    },
    previousElementSiblings: function () {
      var out = [];
      var n = prevEl(this);
      while (n) { out.push(n); n = prevEl(n); }
      return elements(out);
    },
    firstElementSibling: function () {
      var p = parentEl(this);
      return p ? p.firstElementChild() : this;
    },
    lastElementSibling: function () {
      var p = parentEl(this);
      return p ? p.lastElementChild() : this;
    },
    firstElementChild: function () {
      for (var i = 0; i < this.__children.length; i++) {
        if (this.__children[i].__kind === "el") return this.__children[i];
      }
      return null;
    },
    lastElementChild: function () {
      for (var i = this.__children.length - 1; i >= 0; i--) {
        if (this.__children[i].__kind === "el") return this.__children[i];
      }
      return null;
    },
    // jsoup 1.16 `siblingElements()`，1.17+ 更名 `siblings()`（不含自身）。
    siblingElements: function () {
      var out = [];
      var p = this.__parent;
      if (p) {
        for (var i = 0; i < p.__children.length; i++) {
          var c = p.__children[i];
          if (c.__kind === "el" && c !== this) out.push(c);
        }
      }
      return elements(out);
    },
    siblings: function () { return this.siblingElements(); },
    // jsoup 1.16 `elementSiblingIndex()`（元素子序列下标），1.17+ `siblingIndex()`。
    elementSiblingIndex: function () {
      var p = this.__parent;
      if (!p) return 0;
      var idx = 0;
      for (var i = 0; i < p.__children.length; i++) {
        var c = p.__children[i];
        if (c.__kind !== "el") continue;
        if (c === this) return idx;
        idx++;
      }
      return 0;
    },
    siblingIndex: function () { return this.elementSiblingIndex(); },
    hasText: function () { return hasVisibleText(this); },
    data: function () { return dataOf(this); },
    className: function () { return String(this.__attrs["class"] || ""); },
    addClass: function (name) {
      var n = String(name);
      // jsoup addClass：按 classNames 原样大小写敏感判重，空白名忽略（§174 R56-04）。
      if (!isBlankClass(n) && classNamesOf(this).indexOf(n) < 0) {
        var cur = this.__attrs["class"];
        this.__attrs["class"] = cur == null || cur === "" ? n : cur + " " + n;
      }
      return this;
    },
    removeClass: function (name) {
      var n = String(name);
      if (isBlankClass(n)) return this;
      var cur = this.__attrs["class"];
      if (cur != null) {
        var kept = classNamesOf(this).filter(function (s) {
          return s !== n;
        });
        this.__attrs["class"] = kept.join(" ");
      }
      return this;
    },
    toggleClass: function (name) {
      // jsoup toggleClass：与 classNames 原样（大小写敏感）比对。
      return classNamesOf(this).indexOf(String(name)) >= 0
        ? this.removeClass(name) : this.addClass(name);
    },
    remove: function () { detach(this); return this; },
    before: function (html) {
      insertNodes(this, toInsertNodes(html), false);
      return this;
    },
    after: function (html) {
      insertNodes(this, toInsertNodes(html), true);
      return this;
    },
    appendChild: function (child) {
      if (isNodeArg(child)) {
        if (child.__parent) detach(child);
        child.__parent = this;
        this.__children.push(child);
      }
      return this;
    },
    prependChild: function (child) {
      if (isNodeArg(child)) {
        if (child.__parent) detach(child);
        child.__parent = this;
        this.__children.unshift(child);
      }
      return this;
    },
    append: function (html) {
      var nodes = parseFragmentNodes(html);
      for (var i = 0; i < nodes.length; i++) {
        nodes[i].__parent = this;
        this.__children.push(nodes[i]);
      }
      return this;
    },
    prepend: function (html) {
      var nodes = parseFragmentNodes(html);
      for (var i = nodes.length - 1; i >= 0; i--) {
        nodes[i].__parent = this;
        this.__children.unshift(nodes[i]);
      }
      return this;
    },
    val: function (value) {
      if (arguments.length >= 1) {
        this.__attrs["value"] = String(value == null ? "" : value);
        return this;
      }
      return String(this.__attrs["value"] || "");
    },
    removeAttr: function (key) {
      delete this.__attrs[String(key == null ? "" : key).toLowerCase()];
      return this;
    },
    clearAttributes: function () {
      this.__attrs = {};
      return this;
    },
    empty: function () {
      this.__children = [];
      return this;
    },
    replaceWith: function (html) {
      var p = this.__parent;
      if (!p) return this;
      var nodes = toInsertNodes(html);
      for (var d = 0; d < nodes.length; d++) {
        if (nodes[d] !== this && nodes[d].__parent) detach(nodes[d]);
      }
      var idx = p.__children.indexOf(this);
      if (idx < 0) return this;
      detach(this);
      for (var i = 0; i < nodes.length; i++) {
        nodes[i].__parent = p;
        p.__children.splice(idx + i, 0, nodes[i]);
      }
      return this;
    },
    wrap: function (html) {
      var p = this.__parent;
      if (!p) return this;
      var nodes = parseFragmentNodes(html);
      if (!nodes.length) return this;
      var wrapper = nodes[0];
      if (wrapper.__kind !== "el") return this;
      var idx = p.__children.indexOf(this);
      if (idx < 0) return this;
      detach(this);
      wrapper.__parent = p;
      p.__children.splice(idx, 0, wrapper);
      var target = wrapper;
      var inner = childEls(target);
      while (inner.length) {
        target = inner[0];
        inner = childEls(target);
      }
      this.__parent = target;
      target.__children.push(this);
      return this;
    },
    unwrap: function () {
      var p = this.__parent;
      if (!p) return this;
      var idx = p.__children.indexOf(this);
      if (idx < 0) return this;
      detach(this);
      var kids = this.__children.slice();
      this.__children = [];
      for (var i = 0; i < kids.length; i++) {
        kids[i].__parent = p;
        p.__children.splice(idx + i, 0, kids[i]);
      }
      return this;
    },
    clone: function () { return cloneNode(this, null); },
    body: function () {
      return firstByTag(this, "body") || this;
    },
    head: function () {
      return firstByTag(this, "head") || this;
    },
    title: function () {
      var t = firstByTag(this, "title");
      return t ? textOf(t) : "";
    },
    toString: function () { return serialize(this); }
  };

  // Node 列表（childNodes/textNodes/dataNodes 的返回值）：Array 子类 + jsoup
  // `List` 习惯方法（size/get/first/last/isEmpty）。
  var NodesProto = Object.create(Array.prototype);
  NodesProto.size = function () { return this.length; };
  NodesProto.get = function (i) {
    var idx = i < 0 ? this.length + i : i;
    return idx >= 0 && idx < this.length ? this[idx] : null;
  };
  NodesProto.first = function () { return this.length ? this[0] : null; };
  NodesProto.last = function () {
    return this.length ? this[this.length - 1] : null;
  };
  NodesProto.isEmpty = function () { return this.length === 0; };

  function SyElement() {}
  SyElement.prototype = NodeProto;
  // 解析出的节点对象统一挂到 NodeProto（构造器仅用于类型归属）。
  function attachProto(node) {
    Object.setPrototypeOf(node, NodeProto);
    return node;
  }

  var _parseHtmlBase = parseHtml;
  parseHtml = function (html) {
    var doc = _parseHtmlBase(html);
    (function walk(n) {
      attachProto(n);
      if (n.__children) {
        for (var i = 0; i < n.__children.length; i++) walk(n.__children[i]);
      }
    })(doc);
    return doc;
  };

  // ── Elements（Array 子类，jsoup 习惯方法） ──
  var ElementsProto = Object.create(Array.prototype);
  ElementsProto.size = function () { return this.length; };
  ElementsProto.get = function (i) {
    var idx = i < 0 ? this.length + i : i;
    return idx >= 0 && idx < this.length ? this[idx] : null;
  };
  ElementsProto.first = function () {
    return this.length ? this[0] : null;
  };
  ElementsProto.last = function () {
    return this.length ? this[this.length - 1] : null;
  };
  ElementsProto.isEmpty = function () { return this.length === 0; };
  ElementsProto.text = function () {
    var out = [];
    for (var i = 0; i < this.length; i++) {
      var t = textOf(this[i]);
      if (t) out.push(t);
    }
    return out.join(" ");
  };
  ElementsProto.eachText = function () {
    var out = [];
    for (var i = 0; i < this.length; i++) {
      if (this[i].hasText()) out.push(textOf(this[i]));
    }
    return out;
  };
  ElementsProto.eachAttr = function (name) {
    var out = [];
    for (var i = 0; i < this.length; i++) {
      if (this[i].hasAttr(name)) out.push(this[i].attr(name));
    }
    return out;
  };
  ElementsProto.attr = function (name, value) {
    if (arguments.length >= 2) {
      for (var i = 0; i < this.length; i++) this[i].attr(name, value);
      return this;
    }
    for (var j = 0; j < this.length; j++) {
      if (this[j].hasAttr(name)) return this[j].attr(name);
    }
    return "";
  };
  ElementsProto.hasAttr = function (name) {
    for (var i = 0; i < this.length; i++) {
      if (this[i].hasAttr(name)) return true;
    }
    return false;
  };
  ElementsProto.removeAttr = function (name) {
    var n = String(name).toLowerCase();
    for (var i = 0; i < this.length; i++) delete this[i].__attrs[n];
    return this;
  };
  ElementsProto.addClass = function (name) {
    for (var i = 0; i < this.length; i++) this[i].addClass(name);
    return this;
  };
  ElementsProto.removeClass = function (name) {
    for (var i = 0; i < this.length; i++) this[i].removeClass(name);
    return this;
  };
  ElementsProto.toggleClass = function (name) {
    for (var i = 0; i < this.length; i++) this[i].toggleClass(name);
    return this;
  };
  ElementsProto.hasClass = function (name) {
    for (var i = 0; i < this.length; i++) {
      if (this[i].hasClass(name)) return true;
    }
    return false;
  };
  ElementsProto.hasText = function () {
    for (var i = 0; i < this.length; i++) {
      if (this[i].hasText()) return true;
    }
    return false;
  };
  ElementsProto.val = function (value) {
    if (arguments.length >= 1) {
      for (var i = 0; i < this.length; i++) this[i].val(value);
      return this;
    }
    return this.length ? this[0].val() : "";
  };
  ElementsProto.html = function () {
    var out = [];
    for (var i = 0; i < this.length; i++) out.push(this[i].html());
    return out.join("\n");
  };
  ElementsProto.outerHtml = function () {
    var out = [];
    for (var i = 0; i < this.length; i++) out.push(this[i].outerHtml());
    return out.join("\n");
  };
  ElementsProto.select = function (sel) {
    var out = [];
    for (var i = 0; i < this.length; i++) {
      var sub = select(this[i], sel);
      for (var j = 0; j < sub.length; j++) {
        if (out.indexOf(sub[j]) < 0) out.push(sub[j]);
      }
    }
    out.sort(compareDocOrder);
    return elements(out);
  };
  ElementsProto.selectFirst = function (sel) {
    var list = this.select(sel);
    return list.length ? list[0] : null;
  };
  ElementsProto.eq = function (i) {
    var el = this.get(i);
    return elements(el ? [el] : []);
  };
  ElementsProto.not = function (sel) {
    var out = [];
    for (var i = 0; i < this.length; i++) {
      if (!this[i].is(sel)) out.push(this[i]);
    }
    return elements(out);
  };
  ElementsProto.has = function (sel) {
    var out = [];
    for (var i = 0; i < this.length; i++) {
      if (this[i].select(sel).length) out.push(this[i]);
    }
    return elements(out);
  };
  ElementsProto.is = function (sel) {
    for (var i = 0; i < this.length; i++) {
      if (this[i].is(sel)) return true;
    }
    return false;
  };
  ElementsProto.parents = function () {
    var out = [];
    for (var i = 0; i < this.length; i++) {
      var ps = this[i].parents();
      for (var j = 0; j < ps.length; j++) {
        if (out.indexOf(ps[j]) < 0) out.push(ps[j]);
      }
    }
    return elements(out);
  };
  // jsoup Elements.next/nextAll/prev/prevAll：逐个元素取元素兄弟；
  // prev 方向为逆文档序（最近者在前），带查询时只保留匹配项。
  function siblingWalk(list, next, all, query) {
    var out = [];
    var sel = query == null ? null : String(query);
    for (var i = 0; i < list.length; i++) {
      var e = list[i];
      do {
        var sib = next ? nextEl(e) : prevEl(e);
        if (!sib) break;
        if (!sel || sib.is(sel)) out.push(sib);
        e = sib;
      } while (all);
    }
    return elements(out);
  }
  ElementsProto.next = function (query) {
    return siblingWalk(this, true, false, query);
  };
  ElementsProto.nextAll = function (query) {
    return siblingWalk(this, true, true, query);
  };
  ElementsProto.prev = function (query) {
    return siblingWalk(this, false, false, query);
  };
  ElementsProto.prevAll = function (query) {
    return siblingWalk(this, false, true, query);
  };
  // java.util.List（legado 侧 Elements 即 ArrayList）常用判定。
  ElementsProto.contains = function (el) { return this.indexOf(el) >= 0; };
  ElementsProto.asList = function () { return this.slice(); };
  ElementsProto.remove = function (arg) {
    if (typeof arg === "number") {
      var idx = arg < 0 ? this.length + arg : arg;
      if (idx < 0 || idx >= this.length) return null;
      return this.splice(idx, 1)[0];
    }
    var at = this.indexOf(arg);
    if (at < 0) return false;
    this.splice(at, 1);
    return true;
  };
  ElementsProto.toString = function () { return this.outerHtml(); };

  function elements(list) {
    var arr = [];
    if (list) {
      for (var i = 0; i < list.length; i++) arr.push(list[i]);
    }
    Object.setPrototypeOf(arr, ElementsProto);
    return arr;
  }

  // ── 入口 ──
  function attachAll(node) {
    attachProto(node);
    if (node.__children) {
      for (var i = 0; i < node.__children.length; i++) attachAll(node.__children[i]);
    }
    return node;
  }

  Jsoup.parse = function (html, baseUri) {
    var doc = attachAll(parseHtml(html, baseUri));
    doc.__baseUri = String(baseUri == null ? "" : baseUri);
    return normalizeDoc(doc);
  };
  Jsoup.parseBodyFragment = function (html, baseUri) {
    // jsoup `parseBodyFragment`：仍创建 Document 外壳（#document→html→head/body），
    // 但片段按 **body 上下文**解析——title/meta/link/style 等一律留在 body，
    // 不做 head/body 分类。不能用 parse 代替：parse 会把这些标签提进 head，
    // 按片段结构写的规则（`body > title` / `head` 下取值）结果就与基准不同
    // （审计 §65.3.4）。
    var doc = new SyNode("doc", "#document", {});
    doc.__baseUri = String(baseUri == null ? "" : baseUri);
    var htmlEl = newEl("html", doc);
    var head = newEl("head", htmlEl);
    var body = newEl("body", htmlEl);
    htmlEl.__children = [head, body];
    doc.__children = [htmlEl];
    var frag = parseFragmentNodes(html);
    for (var i = 0; i < frag.length; i++) {
      var n = frag[i];
      // 片段里自带的外壳标签（html/head/body）在 body 上下文中被忽略，只保留其子节点。
      if (n.__kind === "el" &&
          (n.__tag === "html" || n.__tag === "head" || n.__tag === "body")) {
        var kids = n.__children.slice();
        for (var j = 0; j < kids.length; j++) {
          kids[j].__parent = body;
          body.__children.push(kids[j]);
        }
        continue;
      }
      n.__parent = body;
      body.__children.push(n);
    }
    doc.__baseUri = String(baseUri == null ? "" : baseUri);
    return normalizeDoc(attachAll(doc));
  };

})(globalThis);
''';
