/// XPath 规则解析器：基于 xpath_selector 的 XPath 1.0 引擎。
///
/// 覆盖 legado 书源常用写法：`//`、`/` 路径、`[n]`/`[last()]`/`[contains()]`/
/// `[starts-with()]`/`[position()]` 谓词、`@attr`、`text()`、`|` 并集、
/// `normalize-space()`/`string()` 顶层函数包装，以及 `&&`/`||`/`%%` 复合规则。
///
/// 旧实现只认 `/tag`、`//tag`、`/@attr`、`/text()` 四种形态，且输出
/// package:xml 节点（与 JSoup 分支的 package:html DOM 不互通，链式规则
/// 会解析为空）。xpath_selector 直接运行在 package:html DOM 上，
/// 输出的 Element 可继续被 AnalyzeByJsoup / 内嵌表达式消费。
library;

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';

import 'rule_analyzer.dart';
import 'string_utils.dart';
import 'xml_dom.dart';

class AnalyzeByXPath {
  dynamic content;

  AnalyzeByXPath(this.content);

  late final Node _root = _parse(content);

  static Node _parse(dynamic doc) {
    if (doc is Document) return doc;
    if (doc is Node) return doc;
    if (doc is List) {
      // 元素列表（如上一级 XPath/CSS 结果）：拼成虚拟根，保证 `//` 语义
      // 等价于 legado 的 `JXDocument.create(Elements)`。
      final buf = StringBuffer('<div>');
      for (final item in doc) {
        if (item is Element) {
          buf.write(item.outerHtml);
        } else if (item is Node) {
          buf.write(item.toString());
        } else {
          buf.write(item);
        }
      }
      buf.write('</div>');
      return html_parser.parse(buf.toString());
    }
    var html = doc?.toString() ?? '';
    // 与 legado strToJXDocument 一致：残缺表格片段补全外壳，避免解析器
    // 丢弃 <td>/<tr> 节点导致 `//td` 规则落空。
    if (html.endsWith('</td>')) html = '<tr>$html</tr>';
    if (html.endsWith('</tr>') || html.endsWith('</tbody>')) {
      html = '<table>$html</table>';
    }
    // legado：trim 后以 `<?xml` 开头走 xmlParser（审计 R26）；解析失败
    // 回落 HTML parser。
    final xmlDoc = tryParseXmlDocument(html, trimLeading: true);
    if (xmlDoc != null) return xmlDoc;
    return html_parser.parse(html);
  }

  /// 对齐 legado `AnalyzeByXPath.getString`：`&&`/`||` 多段按**字符串**结果
  /// 判空（不是列表非空）——一段只命中空文本节点时 `||` 继续回落下一分支、
  /// `&&` 跳过该空段。旧实现委托列表版 `_getStringList`，`[""]` 列表非空被
  /// 当成命中，`||` 提前收口且 `&&` 多出空行（审计 §102.3.1）。
  String getString(String rule) {
    if (rule.isEmpty) return '';
    final analyzer = RuleAnalyzer(rule);
    final rules = analyzer.splitRule(const ['&&', '||']);
    if (rules.length <= 1) {
      return _valuesOf(rules.isEmpty ? rule : rules.first).join('\n');
    }
    final parts = <String>[];
    for (final sub in rules) {
      final temp = getString(sub);
      if (temp.isNotEmpty) {
        parts.add(temp);
        if (analyzer.elementsType == '||') break;
      }
    }
    return parts.join('\n');
  }

  List<String> getStringList(String rule) {
    if (rule.isEmpty) return [];
    return _getStringList(rule);
  }

  List<dynamic> getElements(String rule) {
    if (rule.isEmpty) return [];
    return _getNodes(rule);
  }

  List<String> _getStringList(String rule, {bool percent = true}) {
    final split = percent ? ['&&', '||', '%%'] : ['&&', '||'];
    final analyzer = RuleAnalyzer(rule);
    final rules = analyzer.splitRule(split);
    if (rules.length <= 1) {
      return _valuesOf(rules.isEmpty ? rule : rules.first);
    }

    final results = <List<String>>[];
    for (final sub in rules) {
      final temp = _getStringList(sub, percent: percent);
      if (temp.isNotEmpty) {
        results.add(temp);
        if (analyzer.elementsType == '||') break;
      }
    }
    if (results.isEmpty) return [];

    final merged = <String>[];
    if (analyzer.elementsType == '%%') {
      for (var i = 0; i < results.first.length; i++) {
        for (final temp in results) {
          if (i < temp.length) merged.add(temp[i]);
        }
      }
    } else {
      for (final temp in results) {
        merged.addAll(temp);
      }
    }
    return merged;
  }

  List<dynamic> _getNodes(String rule) {
    final analyzer = RuleAnalyzer(rule);
    final rules = analyzer.splitRule(['&&', '||', '%%']);
    if (rules.length <= 1) {
      return _queryNodes(rules.isEmpty ? rule : rules.first);
    }

    final results = <List<dynamic>>[];
    for (final sub in rules) {
      final temp = _getNodes(sub);
      if (temp.isNotEmpty) {
        results.add(temp);
        if (analyzer.elementsType == '||') break;
      }
    }
    if (results.isEmpty) return [];

    final merged = <dynamic>[];
    if (analyzer.elementsType == '%%') {
      for (var i = 0; i < results.first.length; i++) {
        for (final temp in results) {
          if (i < temp.length) merged.add(temp[i]);
        }
      }
    } else {
      for (final temp in results) {
        merged.addAll(temp);
      }
    }
    return merged;
  }

  List<String> _valuesOf(String xpath) {
    var expr = xpath.trim();
    String? wrapper;
    final w = _matchFunctionWrapper(expr);
    if (w != null) {
      wrapper = w.$1;
      expr = w.$2.trim();
    }
    final values = <String>[];
    for (final branch in _splitUnion(expr)) {
      final b = _normalizeExpr(branch.trim());
      if (b.isEmpty) continue;
      final textTail = _parseTextTail(b);
      if (textTail != null) {
        // Legado（JsoupXpath 2.5.5）把 `/text()` 求值为「每个直接文本节点一项」，
        // JXNode 再按 ownText 折叠空白并 trim。xpath_selector 的 text() 步返回
        // 的是整元素 text（含后代），这里改为选元素后逐直接文本节点输出。
        // 例：`<div>a<b>b</b>c</div>` 的 `//div/text()` → `['a', 'c']`。
        final base = textTail.base;
        final descendant = textTail.descendant;
        final nodes = <Node>[];
        if (textTail.rootOnly) {
          nodes.addAll(_root.nodes.whereType<Text>());
        } else if (base.isEmpty) {
          // `//text()`：文档内所有文本节点，按文档顺序。
          nodes.addAll(_allTextNodes(_root));
        } else {
          final result = _query(base);
          if (result == null) continue;
          for (final n in result.nodes) {
            if (n is! Element) continue;
            if (descendant) {
              nodes.addAll(_allTextNodes(n));
            } else {
              nodes.addAll(n.nodes.whereType<Text>());
            }
          }
        }
        var selected = nodes;
        if (textTail.preds.isNotEmpty) {
          // `text()[N]` / `[last()]` / `[position()=N]`：位置谓词以「每个父节点
          // 下的直接文本节点集合」为计数单位（XPath 1.0），不能把所有元素的
          // 文本节点拼成一个扁平列表再取第 N 个（§163 R49-10）。
          final kept = Set<Node>.identity();
          final groups = <Object, List<Node>>{};
          final grouped = Set<Node>.identity();
          for (final node in nodes) {
            if (!grouped.add(node)) continue;
            final key = node.parent ?? _root;
            groups.putIfAbsent(key, () => <Node>[]).add(node);
          }
          for (final group in groups.values) {
            var idxs = List<int>.generate(group.length, (i) => i);
            for (final p in textTail.preds) {
              idxs = _filterStepIdxs(group, idxs, p);
            }
            for (final i in idxs) {
              kept.add(group[i]);
            }
          }
          selected = [
            for (final n in nodes)
              if (kept.contains(n)) n,
          ];
        }
        for (final node in selected) {
          if (node is! Text) continue;
          // 空文本节点也保留占位（基准每个 JXNode 都 asString 后 join）。
          values.add(_finishValue(node.data, wrapper: wrapper));
          if (wrapper == 'string') break;
        }
        if (wrapper == 'string' && values.isNotEmpty) break;
        continue;
      }
      final attrOnly = _isAttrOnly(b);
      final result = _query(b);
      if (result == null) continue;
      final valueOnly = _isValueOnly(b);
      for (var i = 0; i < result.nodes.length; i++) {
        final attr = i < result.attrs.length ? result.attrs[i] : null;
        final node = result.nodes[i];
        // 属性取值但该节点没有这个属性：NexHub 既有口径是跳过（不回落取文本）。
        if (attr == null && valueOnly) continue;
        String value;
        var html = false;
        if (attr != null) {
          value = attr;
        } else if (valueOnly) {
          value = '';
        } else if (node is Element) {
          // Legado：元素节点（非 @attr / text() 取值）按 outerHtml 字符串化。
          value = node.outerHtml;
          html = true;
        } else {
          value = node.text ?? '';
        }
        // 空值保留占位：基准（AnalyzeByXPath）对每个 JXNode 无条件
        // `asString()` 后 `join("\n")`，`["A","","B"]` → `A\n\nB`。旧实现
        // 直接跳过空值，后续 `%%` 按索引交错、`$N` 按位取分组整体错位。
        values.add(_finishValue(value,
            wrapper: wrapper, attrOnly: attrOnly, html: html));
        if (wrapper == 'string') break;
      }
      if (wrapper == 'string' && values.isNotEmpty) break;
    }
    return values;
  }

  /// 识别以 `text()`（可带位置谓词）结尾的取值步：
  /// `//p/text()[2]` → base=`//p`、preds=[`2`]；`//p//text()` → descendant。
  /// 非位置类谓词（contains/字符串比较等）返回 null，维持原引擎路径。
  static ({String base, bool descendant, bool rootOnly, List<String> preds})?
      _parseTextTail(String expr) {
    final e = expr.trimRight();
    var search = 0;
    while (true) {
      final at = e.indexOf('text()', search);
      if (at < 0) return null;
      search = at + 1;
      final after = e.substring(at + 6);
      final preds = _trailingPredicates(after);
      if (preds == null || !preds.every(_isTextPositionPred)) continue;
      final rawBase = e.substring(0, at).trimRight();
      final slash = rawBase.lastIndexOf('/');
      // `text()` 前必须是路径边界（开头或 `/`），否则是 `mytext()` 这类函数名。
      if (slash >= 0 && slash != rawBase.length - 1) continue;
      if (slash < 0) {
        return (base: '', descendant: false, rootOnly: true, preds: preds);
      }
      final head = rawBase.substring(0, slash).trimRight();
      final descendant = head.endsWith('/');
      final base = descendant ? head.replaceFirst(RegExp(r'/+$'), '') : head;
      return (
        base: base,
        descendant: descendant,
        rootOnly: false,
        preds: preds,
      );
    }
  }

  /// 把 `text()` 之后的尾部解析为 `[...]` 谓词列表；含其它内容返回 null。
  static List<String>? _trailingPredicates(String s) {
    final preds = <String>[];
    var i = 0;
    while (i < s.length) {
      if (s[i].trim().isEmpty) {
        i++;
        continue;
      }
      if (s[i] != '[') return null;
      final end = _predicateEnd(s, i);
      if (end < 0) return null;
      preds.add(s.substring(i + 1, end).trim());
      i = end + 1;
    }
    return preds;
  }

  /// `text()` 步只接管位置类谓词（`[N]`、`[last()]`、`[position()=N]` 及其
  /// 算术比较），其余谓词不在文本节点上误用元素谓词求值。
  static bool _isTextPositionPred(String p) {
    final t = p.trim();
    if (RegExp(r'^\d+$').hasMatch(t)) return true;
    if (t == 'last()') return true;
    if (RegExp(r'^last\(\)\s*[+-]\s*\d+$').hasMatch(t)) return true;
    return RegExp(
            r'^(?:position\(\)|last\(\))(?:\s*[+-]\s*\d+)?\s*'
            r'(?:=|!=|>=|<=|>|<)\s*'
            r'(?:position\(\)|last\(\)|\d+)(?:\s*[+-]\s*\d+)?$')
        .hasMatch(t);
  }

  /// 子树内所有文本节点，按文档顺序（`//text()` 与 `//a//text()` 用）。
  static Iterable<Text> _allTextNodes(Node node) sync* {
    for (final child in node.nodes) {
      if (child is Text) {
        yield child;
      } else if (child is Element) {
        yield* _allTextNodes(child);
      }
    }
  }

  /// 取值收尾：normalize-space / 文本 / 元素 outerHtml 的空白策略。
  /// - 属性值原样，仅去首尾 ASCII 空白；
  /// - 文本（含 text() 直接文本节点）按 jsoup ownText 语义折叠 ASCII 空白；
  /// - 元素 outerHtml 保留标记内空白（属性值、pre 等不能被破坏）。
  static String _finishValue(String value,
      {String? wrapper, bool attrOnly = false, bool html = false}) {
    if (wrapper == 'normalize-space') {
      value = value.replaceAll(RegExp(r'[ \t\n\x0B\f\r]+'), ' ');
    } else if (attrOnly || html) {
      // 原样保留。
    } else {
      // Java `\s`/XML normalize-space 都只含 ASCII 空白，不含 U+3000。
      value = value.replaceAll(RegExp(r'[ \t\n\x0B\f\r]+'), ' ');
    }
    return StringUtils.trimAscii(value);
  }

  List<dynamic> _queryNodes(String xpath) {
    var expr = xpath.trim();
    final w = _matchFunctionWrapper(expr);
    if (w != null) expr = w.$2.trim();
    final branches = _splitUnion(expr);
    if (branches.length <= 1) {
      final result = _query(_normalizeExpr(expr));
      return result?.nodes ?? const <Node>[];
    }
    // XPath `|` 并集由基准 `JXDocument.selN` 原生求值：每个分支独立应用
    // 自身谓词，结果按节点集合并（去重、文档序）。旧实现不拆分支，整串
    // 交给 `_translatePredicates`，任一分支含降级谓词会连带过滤/丢弃其它
    // 分支（§156 R40-04）。
    final out = <Node>[];
    final seen = <Node>{};
    for (final branch in branches) {
      final b = _normalizeExpr(branch.trim());
      if (b.isEmpty) continue;
      final result = _query(b);
      if (result == null) continue;
      for (final node in result.nodes) {
        if (seen.add(node)) out.add(node);
      }
    }
    if (out.isEmpty) return const <Node>[];
    final order = _docOrderIndex();
    final indexed = out.asMap().entries.toList();
    indexed.sort((x, y) {
      final ix = order[x.value];
      final iy = order[y.value];
      if (ix == null || iy == null) {
        if (ix != null) return -1;
        if (iy != null) return 1;
        return x.key.compareTo(y.key);
      }
      if (ix != iy) return ix.compareTo(iy);
      return x.key.compareTo(y.key);
    });
    return <dynamic>[for (final e in indexed) e.value];
  }

  /// 根节点文档序遍历序号（并集结果按 jsoup `Elements` 文档序输出/去重）。
  Map<Node, int> _docOrderIndex() {
    final order = <Node, int>{};
    var seq = 0;
    void walk(Node n) {
      order[n] = seq++;
      for (final c in n.children) {
        walk(c);
      }
    }

    walk(_root);
    return order;
  }

  /// 查询执行：xpath_selector 对部分谓词（`[@attr]`、`[not(@attr)]`、
  /// `[tag]`、`and @attr` 组合）直接抛 UnsupportedError；另一些谓词（如
  /// `@attr>n` 数值比较）引擎会按错误语义静默求值。这里先看翻译表：含引擎
  /// 不支持 / 不可信的谓词时直接把该步谓词撤下，再对结果节点做等价后置过滤：
  /// - 末级步骤的谓词按原顺序逐节点求值（[finalPreds]），位置谓词在过滤后的
  ///   候选集上计序；
  /// - 中间步骤的谓词按「存在匹配该步 + 谓词的祖先」求值
  ///   （[ancestorFilters]），不再静默丢弃。
  ({List<Node> nodes, List<dynamic> attrs})? _query(String expr) {
    final translated = _translatePredicates(expr);
    if (translated == null) {
      try {
        final r = HtmlXPath.node(_root).query(expr);
        return (
          nodes: r.nodes.map((n) => n.node).toList(),
          attrs: r.attrs,
        );
      } catch (_) {
        return null;
      }
    }
    try {
      final r = HtmlXPath.node(_root).query(translated.expr);
      var nodes = r.nodes.map((n) => n.node).toList();
      var attrs = r.attrs;
      final total = nodes.length;
      if (translated.finalPreds.isNotEmpty) {
        // XPath 1.0 位置谓词以「每个父节点下的当前候选集」为计数单位：
        // 先按父节点分组（保持组内/组间文档序），再在各组内按谓词顺序
        // 求值；扁平全局取位会让多父节点规则 `//ul/li[position()>1]`
        // 少取/多取（审计 §153 R38-01）。
        final kept = <int>{};
        final groups = <Object, List<int>>{};
        for (var i = 0; i < total; i++) {
          final key = nodes[i].parent ?? nodes[i];
          groups.putIfAbsent(key, () => <int>[]).add(i);
        }
        for (final group in groups.values) {
          final groupNodes = <Node>[for (final i in group) nodes[i]];
          var localIdxs = List<int>.generate(groupNodes.length, (i) => i);
          for (final p in translated.finalPreds) {
            localIdxs = _filterStepIdxs(groupNodes, localIdxs, p);
          }
          for (final li in localIdxs) {
            kept.add(group[li]);
          }
        }
        final idxs = <int>[
          for (var i = 0; i < total; i++)
            if (kept.contains(i)) i,
        ];
        if (attrs.length == nodes.length) {
          attrs = [for (final i in idxs) attrs[i]];
        }
        nodes = [for (final i in idxs) nodes[i]];
      }
      if (translated.ancestorFilters.isNotEmpty) {
        final keep = <int>[];
        for (var i = 0; i < nodes.length; i++) {
          if (translated.ancestorFilters.every((af) => af.matches(nodes[i]))) {
            keep.add(i);
          }
        }
        // 用当前 nodes 长度（finalPreds 之后已缩短），不能再用初始 total：
        // 两者同时裁剪时旧判断为 false 会让 attrs 整列不重排 → 属性错位
        //（§156 R40-01）。
        if (attrs.length == nodes.length) {
          attrs = [for (final i in keep) attrs[i]];
        }
        nodes = [for (final i in keep) nodes[i]];
      }
      return (nodes: nodes, attrs: attrs);
    } catch (_) {
      // 兜底：**不**去谓词重查。去掉谓词等于把「带条件的路径」退化成全量命中，
      // 调用方拿到一堆不该出现的节点且无从察觉（旧实现这么做，`ends-with(...)`
      // 一类引擎不支持的谓词会静默全量进宫）。无法等价求值时按失败返回空结果，
      // 让问题在规则层暴露（审计 §76.3.1）。
      return null;
    }
  }

  /// 对同一步骤的候选节点按谓词**顺序**求值（XPath 1.0：`li[@class][1]`
  /// 先按 @class 过滤，再在过滤后的集合里取第 1 个；位置谓词不能先于
  /// 过滤谓词交给引擎）。[idxs] 是该步当前候选在原节点列表中的下标。
  static List<int> _filterStepIdxs(
      List<Node> nodes, List<int> idxs, String rawPred) {
    final p = rawPred.trim();
    if (p.isEmpty) return idxs;
    final n = int.tryParse(p);
    if (n != null) {
      if (n < 1 || n > idxs.length) return const <int>[];
      return [idxs[n - 1]];
    }
    if (p == 'last()') {
      return idxs.isEmpty ? const <int>[] : [idxs.last];
    }
    // `[last()-N]` / `[last()+N]` 数值位置谓词（§153 R38-02）。
    final lastNum =
        RegExp(r'^last\(\)\s*(?:([+-])\s*(\d+))?$').firstMatch(p);
    if (lastNum != null) {
      var target = idxs.length;
      final sign = lastNum.group(1);
      if (sign != null) {
        final n = int.parse(lastNum.group(2)!);
        target = sign == '+' ? target + n : target - n;
      }
      if (target < 1 || target > idxs.length) return const <int>[];
      return [idxs[target - 1]];
    }
    final posCmp =
        RegExp(r'^position\(\)\s*(=|!=|>=|<=|>|<)\s*(\d+)$').firstMatch(p);
    if (posCmp != null) {
      final op = posCmp.group(1)!;
      final num = int.parse(posCmp.group(2)!);
      return [
        for (var k = 0; k < idxs.length; k++)
          if (_cmpInt(k + 1, op, num)) idxs[k],
      ];
    }
    // `position()=last()-1` / `last()>N` 等位置算术比较（§153 R38-02）。
    final posExpr = RegExp(
            r'^(position\(\)|last\(\))(?:\s*([+-])\s*(\d+))?\s*'
            r'(=|!=|>=|<=|>|<)\s*(position\(\)|last\(\)|\d+)'
            r'(?:\s*([+-])\s*(\d+))?$')
        .firstMatch(p);
    if (posExpr != null) {
      final size = idxs.length;
      return [
        for (var k = 0; k < size; k++)
          if (_comparePosExpr(posExpr, k + 1, size)) idxs[k],
      ];
    }
    return [
      for (var k = 0; k < idxs.length; k++)
        if (_predMatches(nodes[idxs[k]], p, position: k + 1)) idxs[k],
    ];
  }

  static int? _posOperand(
      String token, String? sign, String? digits, int pos, int size) {
    int base;
    if (token.startsWith('position')) {
      base = pos;
    } else if (token.startsWith('last')) {
      base = size;
    } else {
      final n = int.tryParse(token);
      if (n == null) return null;
      base = n;
    }
    if (sign != null) {
      final n = int.tryParse(digits ?? '');
      if (n == null) return null;
      base = sign == '+' ? base + n : base - n;
    }
    return base;
  }

  static bool _comparePosExpr(RegExpMatch m, int pos, int size) {
    final lhs = _posOperand(m.group(1)!, m.group(2), m.group(3), pos, size);
    final rhs = _posOperand(m.group(5)!, m.group(6), m.group(7), pos, size);
    if (lhs == null || rhs == null) return false;
    return _cmpInt(lhs, m.group(4)!, rhs);
  }

  static bool _cmpInt(int pos, String op, int n) {
    return switch (op) {
      '=' => pos == n,
      '!=' => pos != n,
      '>=' => pos >= n,
      '<=' => pos <= n,
      '>' => pos > n,
      _ => pos < n,
    };
  }

  /// 把路径表达式拆成步骤（前导分隔符 + 基点 + 谓词列表）；谓词内的 `/`、
  /// 括号与引号由 `_predicateEnd` 跳过。
  static List<_XPathStep>? _splitSteps(String expr) {
    final steps = <_XPathStep>[];
    var i = 0;
    var sep = '';
    while (i < expr.length) {
      if (expr[i] == '/') {
        sep = expr.startsWith('//', i) ? '//' : '/';
        i += sep.length;
        continue;
      }
      final baseStart = i;
      while (i < expr.length && expr[i] != '/' && expr[i] != '[') {
        i++;
      }
      final base = expr.substring(baseStart, i);
      final preds = <String>[];
      while (i < expr.length && expr[i] == '[') {
        final end = _predicateEnd(expr, i);
        if (end < 0) return null;
        preds.add(expr.substring(i + 1, end));
        i = end + 1;
      }
      steps.add(_XPathStep(sep, base, preds));
      sep = '';
    }
    return steps;
  }

  /// 取值尾步（`/text()`、`/@attr`）不算新的过滤步骤。
  static bool _isValueTail(String base) {
    final b = base.trim();
    return b == 'text()' || RegExp(r'^@[\w-]+$').hasMatch(b);
  }

  /// 谓词右边界（方括号平衡、忽略引号内括号）。
  static int _predicateEnd(String s, int open) {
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
      if (c == "'" || c == '"') {
        quote = c;
      } else if (c == '[') {
        depth++;
      } else if (c == ']') {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  /// 谓词翻译：保留 xpath_selector 支持的谓词，移除不支持的谓词；含不支持
  /// 谓词的步骤**整步**谓词撤下（含位置谓词），按原顺序在 [_filterStepIdxs]
  /// 中对该步候选集求值——否则 `li[@class][1]` 会先取位置再过滤而错位。
  /// 末级步骤（忽略尾部 `/text()`、`/@attr`）生成后置过滤，中间步骤生成
  /// 「祖先满足」过滤器（谓词作用于该步元素，不能只对叶子节点求值）。
  ({
    String expr,
    List<String> finalPreds,
    List<_AncestorPredFilter> ancestorFilters,
  })? _translatePredicates(String expr) {
    final steps = _splitSteps(expr);
    if (steps == null) return null;
    var changed = false;
    for (final s in steps) {
      if (s.preds.any((p) => !_predicateSupported(p))) changed = true;
    }
    if (!changed) return null;
    var lastPredStep = steps.length - 1;
    while (lastPredStep > 0 && _isValueTail(steps[lastPredStep].base)) {
      lastPredStep--;
    }
    final out = StringBuffer();
    final finalPreds = <String>[];
    final ancestorFilters = <_AncestorPredFilter>[];
    for (var k = 0; k < steps.length; k++) {
      final s = steps[k];
      out.write(s.sep);
      out.write(s.base);
      final unsupported = s.preds.any((p) => !_predicateSupported(p));
      if (!unsupported) {
        for (final p in s.preds) {
          out.write('[$p]');
        }
      } else if (k == lastPredStep) {
        finalPreds.addAll(s.preds);
      } else {
        final tag =
            RegExp(r'^([\w*-]+)').firstMatch(s.base.trim())?.group(1) ?? '';
        ancestorFilters
            .add(_AncestorPredFilter(tag: tag, preds: List.of(s.preds)));
      }
    }
    return (
      expr: out.toString(),
      finalPreds: finalPreds,
      ancestorFilters: ancestorFilters,
    );
  }

  /// xpath_selector 已验证支持的谓词形态（临时探针
  /// test/_tmp_xpath_probe_test.dart，2026-11-15）：
  /// `[n]`、`[last()]`、`[@a="v"]`、`[contains(...)]`、`[starts-with(...)]`、
  /// 多谓词串联、`and`/`or` 连接的受支持子表达式、`not(...)`。
  ///
  /// `ends-with(...)` **不在**此列：引擎的 `_functionMatch` 只实现
  /// `contains` / `starts-with`，其余函数直接抛 UnsupportedError。旧实现把
  /// 它当「引擎支持」，查询抛错后又走「去谓词兜底」，结果是谓词被静默丢弃、
  /// 节点全量命中（审计 §76.3.1）。现在交给 [_predMatches] 后置过滤。
  static bool _predicateSupported(String pred) {
    var p = pred.trim();
    if (p.isEmpty) return true;
    // 引擎用 `\[(?<predicate>.+?)\]` 非贪婪切谓词（reg.dart:22），字符串字面量
    // 里出现 `[`/`]`（如 contains(@title, 'see [position()=1]')）会被切坏、
    // 静默不命中；这类谓词交后置过滤（`_splitSteps` 自己按引号跳过括号）。
    if (p.contains('[') || p.contains(']')) return false;
    if (RegExp(r'^\d+$').hasMatch(p)) return true;
    if (p == 'last()') return true;
    // 顶层 and/or 拆分：全部子句支持才算支持。
    final orParts = _splitTopLevel(p, ' or ');
    if (orParts.length > 1) {
      return orParts.every(_predicateSupported);
    }
    final andParts = _splitTopLevel(p, ' and ');
    if (andParts.length > 1) {
      return andParts.every(_predicateSupported);
    }
    if (p.startsWith('!(') && p.endsWith(')')) {
      return _predicateSupported(p.substring(2, p.length - 1));
    }
    if (RegExp(r'^not\(').hasMatch(p) && p.endsWith(')')) {
      return _predicateSupported(p.substring(4, p.length - 1));
    }
    if (RegExp(r'^(contains|starts-with|text)\(').hasMatch(p)) {
      return true;
    }
    // `@a="v"` / `@a!="v"`：字符串字面量比较（引擎可正确处理）。
    // `@a>n` 一类数值比较**不**交给引擎：xpath_selector 的 predicateChild
    // 忽略 `@`，按同名子元素整数文本比较且不抛错，回退不会触发（§134.3.7）。
    if (RegExp(r'''^@[\w-]+\s*(=|!=)\s*("[^"]*"|'[^']*')$''').hasMatch(p)) {
      return true;
    }
    return false;
  }

  static List<String> _splitTopLevel(String s, String sep) {
    final parts = <String>[];
    var depth = 0;
    var quote = '';
    var start = 0;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (quote.isNotEmpty) {
        if (c == '\\') {
          i++;
        } else if (c == quote) {
          quote = '';
        }
        continue;
      }
      if (c == "'" || c == '"') {
        quote = c;
      } else if (c == '(' || c == '[') {
        depth++;
      } else if (c == ')' || c == ']') {
        depth--;
      } else if (depth == 0 && s.startsWith(sep, i)) {
        parts.add(s.substring(start, i).trim());
        i += sep.length - 1;
        start = i + 1;
      }
    }
    if (start == 0) return [s.trim()];
    parts.add(s.substring(start).trim());
    return parts;
  }

  /// 后置过滤：对节点求值 XPath 1.0 常用谓词子集。
  ///
  /// [position] 是该节点在当前步骤候选集（已过滤前序谓词后的 `idxs`）中的
  /// 1 起序号：复合谓词里的 `position()` 必须按候选集计序，不能按同父同标签
  /// 兄弟（通配步 `*` 上两者不同，§156 R40-03）；未提供时退回兄弟序。
  static bool _predMatches(Node node, String pred, {int? position}) {
    var p = pred.trim();
    if (p.isEmpty) return true;
    final orParts = _splitTopLevel(p, ' or ');
    if (orParts.length > 1) {
      return orParts.any((e) => _predMatches(node, e, position: position));
    }
    final andParts = _splitTopLevel(p, ' and ');
    if (andParts.length > 1) {
      return andParts.every((e) => _predMatches(node, e, position: position));
    }
    if (RegExp(r'^not\([\s\S]*\)$').hasMatch(p)) {
      return !_predMatches(node, p.substring(4, p.length - 1),
          position: position);
    }
    // 方括号内的相对路径存在性谓词（`[.//img]` / `[./a[@x]]`，§153 R38-02）。
    if (p.startsWith('./') || p.startsWith('.//')) {
      return _matchRelativePath(node, p);
    }
    final attrOnly = RegExp(r'^@([\w-]+)$').firstMatch(p);
    if (attrOnly != null && node is Element) {
      return node.attributes.containsKey(attrOnly.group(1));
    }
    if (node is! Element) return false;
    // `position()` 比较（`[position()>1]`）：position 是该步节点在「同父同标签」
    // 兄弟中的 1 起序号（XPath 1.0 语义）。基准由 JXDocument 真实求值，
    // 旧实现把它当未知谓词直接判不匹配。
    final posCmp =
        RegExp(r'^position\(\)\s*(=|!=|>=|<=|>|<)\s*(\d+)$').firstMatch(p);
    if (posCmp != null) {
      final pos = position ?? _siblingPosition(node);
      if (pos == null) return false;
      final n = int.parse(posCmp.group(2)!);
      return _cmpInt(pos, posCmp.group(1)!, n);
    }
    final eq = RegExp(
            r'''^@([\w-]+)\s*(=|!=)\s*("[^"]*"|'[^']*')$''')
        .firstMatch(p);
    if (eq != null) {
      final v = node.attributes[eq.group(1)!] ?? '';
      final lit = eq.group(3)!.substring(1, eq.group(3)!.length - 1);
      return eq.group(2) == '=' ? v == lit : v != lit;
    }
    // XPath 1.0 数值比较：`number(@attr)`，非数值为 NaN（NaN 与任何数相等/大小
    // 比较为 false，`!=` 为 true）。
    final numCmp = RegExp(
            r'^@([\w-]+)\s*(=|!=|>=|<=|>|<)\s*(-?\d+(?:\.\d+)?)$')
        .firstMatch(p);
    if (numCmp != null) {
      final raw = node.attributes[numCmp.group(1)!];
      final v = raw == null
          ? double.nan
          : (double.tryParse(raw.trim()) ?? double.nan);
      final lit = double.parse(numCmp.group(3)!);
      return switch (numCmp.group(2)!) {
        '=' => v == lit,
        '!=' => v != lit,
        '>=' => v >= lit,
        '<=' => v <= lit,
        '>' => v > lit,
        _ => v < lit,
      };
    }
    final fn = RegExp(
            r'''^(contains|starts-with|ends-with)\(\s*@([\w-]+)\s*,\s*("[^"]*"|'[^']*')\s*\)$''')
        .firstMatch(p);
    if (fn != null) {
      final v = node.attributes[fn.group(2)!];
      if (v == null) return false;
      final lit = fn.group(3)!.substring(1, fn.group(3)!.length - 1);
      return switch (fn.group(1)) {
        'contains' => v.contains(lit),
        'starts-with' => v.startsWith(lit),
        _ => v.endsWith(lit),
      };
    }
    final tag = RegExp(r'^([\w-]+)$').firstMatch(p);
    if (tag != null) {
      return node.children.any((e) => e.localName == tag.group(1));
    }
    // 无法求值的谓词形态**不放行**：旧实现 return true 会把
    // `[matches(...)]`、`[position()>1]` 一类未支持谓词当成恒真，节点全量
    // 进宫（多取且无法察觉）。基准（JXDocument/XPath 1.0）会真的按该谓词
    // 过滤，这里既没有等价求值能力，就按“不匹配”处理并由调用方看到空结果。
    return false;
  }

  /// 相对路径谓词求值（只看是否存在命中）：`./child`、`.//descendant`，
  /// 每步可带标签/`*` 与谓词（位置/属性/嵌套相对路径递归复用）。
  static bool _matchRelativePath(Node node, String expr) {
    final steps = _splitSteps(expr);
    if (steps == null || steps.isEmpty || steps.first.base.trim() != '.') {
      return false;
    }
    var current = <Node>[node];
    for (var si = 1; si < steps.length; si++) {
      final step = steps[si];
      final base = step.base.trim();
      if (base.isEmpty) return false;
      final next = <Node>[];
      final seen = <Node>{};
      // 每步按「每个父节点的候选子集」应用谓词（位置谓词在该子集内计序），
      // 而不是把所有上下文父节点的后代拼成一个扁平候选集（§156 R40-02）。
      void collectCandidates(List<Node> cand) {
        if (cand.isEmpty) return;
        var idxs = List<int>.generate(cand.length, (i) => i);
        for (final pr in step.preds) {
          idxs = _filterStepIdxs(cand, idxs, pr);
        }
        for (final i in idxs) {
          if (seen.add(cand[i])) next.add(cand[i]);
        }
      }

      for (final cur in current) {
        if (step.sep == '//') {
          // `.//base` = descendant-or-self::node()/child::base。
          void visit(Node p) {
            final cand = <Node>[];
            for (final ch in p.children) {
              if (base == '*' || ch.localName == base) cand.add(ch);
            }
            collectCandidates(cand);
            for (final ch in p.children) {
              visit(ch);
            }
          }
          visit(cur);
        } else {
          final cand = <Node>[];
          for (final ch in cur.children) {
            if (base == '*' || ch.localName == base) cand.add(ch);
          }
          collectCandidates(cand);
        }
      }
      current = next;
      if (current.isEmpty) return false;
    }
    return current.isNotEmpty;
  }

  /// 元素在同父同标签兄弟中的 1 起序号（XPath `position()`）。
  static int? _siblingPosition(Element el) {
    final parent = el.parent;
    if (parent == null) return null;
    final peers =
        parent.children.where((e) => e.localName == el.localName).toList();
    final idx = peers.indexOf(el);
    return idx < 0 ? null : idx + 1;
  }

  /// 语法糖归一：`[position()=N]` → `[N]`（xpath_selector 不支持等值
  /// position 比较，但支持 `[N]`/`[last()]` 与 `>`/`<` 比较）。
  /// 只改写引号外（或谓词外）的语法糖：字符串字面量里的
  /// `'see [position()=1]'` 必须原样保留（§134.3.11）。
  static String _normalizeExpr(String expr) {
    final out = StringBuffer();
    var i = 0;
    while (i < expr.length) {
      final c = expr[i];
      if (c == "'" || c == '"') {
        final start = i;
        i++;
        while (i < expr.length) {
          if (expr[i] == c) {
            i++;
            break;
          }
          i++;
        }
        out.write(expr.substring(start, i));
        continue;
      }
      if (c == '[') {
        final m = RegExp(r'^\[\s*position\(\)\s*=\s*(\d+|last\(\))\s*\]')
            .firstMatch(expr.substring(i));
        if (m != null) {
          out.write('[${m.group(1)}]');
          i += m.end;
          continue;
        }
      }
      out.write(c);
      i++;
    }
    return out.toString();
  }

  /// 表达式是否为纯属性取值（`@attr` 结尾），用于区分属性值/文本值的
  /// 空白处理策略。
  static bool _isAttrOnly(String expr) {
    final branches = _splitUnion(expr);
    if (branches.isEmpty) return false;
    for (final branch in branches) {
      final b = branch.trim().replaceAll(RegExp(r'/+$'), '');
      final slash = b.lastIndexOf('/');
      final step = slash >= 0 ? b.substring(slash + 1) : b;
      if (!step.startsWith('@')) return false;
    }
    return true;
  }

  /// 顶层 `normalize-space(...)` / `string(...)` 包装识别：
  /// 返回 (函数名, 内层表达式)，要求括号平衡且恰好包裹整串。
  static (String, String)? _matchFunctionWrapper(String expr) {
    final m = RegExp(r'^\s*(normalize-space|string)\s*\(').firstMatch(expr);
    if (m == null) return null;
    final open = m.end - 1;
    var depth = 0;
    var inSingle = false;
    var inDouble = false;
    for (var i = open; i < expr.length; i++) {
      final c = expr[i];
      if (c == "'" && !inDouble) {
        inSingle = !inSingle;
      } else if (c == '"' && !inSingle) {
        inDouble = !inDouble;
      } else if (!inSingle && !inDouble) {
        if (c == '(') {
          depth++;
        } else if (c == ')') {
          depth--;
          if (depth == 0) {
            if (expr.substring(i + 1).trim().isNotEmpty) return null;
            return (m.group(1)!, expr.substring(open + 1, i));
          }
        }
      }
    }
    return null;
  }

  /// 表达式是否以取值步结尾（`@attr` 或函数如 `text()`）。
  /// 并集表达式要求每个分支都是取值步，否则按元素选择处理。
  static bool _isValueOnly(String expr) {
    final branches = _splitUnion(expr);
    for (final branch in branches) {
      final b = branch.trim().replaceAll(RegExp(r'/+$'), '');
      if (b.isEmpty) return false;
      final slash = b.lastIndexOf('/');
      final step = slash >= 0 ? b.substring(slash + 1) : b;
      if (!step.startsWith('@') && !step.endsWith('()')) return false;
    }
    return branches.isNotEmpty;
  }

  static List<String> _splitUnion(String expr) {
    final parts = <String>[];
    var depth = 0;
    var inSingle = false;
    var inDouble = false;
    var start = 0;
    for (var i = 0; i < expr.length; i++) {
      final c = expr[i];
      if (c == "'" && !inDouble) {
        inSingle = !inSingle;
      } else if (c == '"' && !inSingle) {
        inDouble = !inDouble;
      } else if (!inSingle && !inDouble) {
        if (c == '[' || c == '(') depth++;
        if (c == ']' || c == ')') depth--;
        if (c == '|' && depth == 0) {
          parts.add(expr.substring(start, i));
          start = i + 1;
        }
      }
    }
    parts.add(expr.substring(start));
    return parts;
  }
}

/// 中间步骤（非末级）被移除的谓词：按「祖先链中存在满足该步标签+谓词
/// 的元素」求值，避免只照顾末级而静默放宽路径。
class _AncestorPredFilter {
  const _AncestorPredFilter({required this.tag, required this.preds});

  final String tag;
  final List<String> preds;

  bool matches(Node node) {
    Node? cur = node.parent;
    while (cur != null) {
      if (cur is Element) {
        final tagOk =
            tag.isEmpty || tag == '*' || cur.localName == tag.toLowerCase();
        if (tagOk && _matchesAsStep(cur)) return true;
      }
      cur = cur.parent;
    }
    return false;
  }

  /// 该祖先作为其步骤候选集（同父同标签兄弟）的一员，按谓词顺序求值后是否
  /// 仍保留（位置谓词因此只在该步的候选集内计序）。
  bool _matchesAsStep(Element el) {
    final parent = el.parent;
    final List<Element> candidates;
    if (parent == null) {
      candidates = [el];
    } else if (tag.isEmpty || tag == '*') {
      candidates = parent.children;
    } else {
      candidates =
          parent.children.where((e) => e.localName == el.localName).toList();
    }
    final self = candidates.indexOf(el);
    if (self < 0) return false;
    var idxs = List<int>.generate(candidates.length, (i) => i);
    for (final raw in preds) {
      idxs = AnalyzeByXPath._filterStepIdxs(candidates, idxs, raw);
    }
    return idxs.contains(self);
  }
}

class _XPathStep {
  const _XPathStep(this.sep, this.base, this.preds);

  final String sep;
  final String base;
  final List<String> preds;
}
