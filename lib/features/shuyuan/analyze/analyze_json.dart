/// JSON 规则解析器：支持 `$.a.b`、`$["key"]`、`$[index]`、`$.a[*].b`（通配后
/// 接字段）、`$..x`（深度扫描）等 JSONPath 风格取值（对齐 jayway JsonPath 在
/// 书源中的常用子集）。
library;

import 'dart:convert';

import 'rule_analyzer.dart';

class AnalyzeByJson {
  dynamic content;

  AnalyzeByJson(this.content) {
    _cachedSource = content;
    _cachedData = _decode(content);
  }

  /// 解析结果缓存（对齐 legado `AnalyzeByJSonPath` 构造期 `JsonPath.parse`
  /// 一次、后续 `ctx.read` 复用）。旧实现每次取值都 `json.decode` 整页，
  /// 列表页逐条取 8 个字段时等于 N×8 次整页解码。
  dynamic _cachedSource;
  dynamic _cachedData;

  /// 内容被外部直接改写（`content = ...`）时按引用变化重新解析。
  dynamic get _jsonData {
    if (!identical(content, _cachedSource)) {
      _cachedSource = content;
      _cachedData = _decode(content);
    }
    return _cachedData;
  }

  static dynamic _decode(dynamic value) {
    if (value is String) {
      try {
        return json.decode(value);
      } catch (_) {
        return null;
      }
    }
    return value;
  }

  String getString(String rule) {
    if (rule.isEmpty) return '';
    // legado AnalyzeByJSonPath：先用平衡切分处理 `&&`/`||`（`||` 短路、
    // `&&` 换行合并），再对单段做 `{$.rule}` 内嵌替换或 JsonPath 取值。
    final ra = RuleAnalyzer(rule, code: true);
    final rules = ra.splitRule(const <String>['&&', '||']);
    if (rules.length > 1) {
      final parts = <String>[];
      for (final rl in rules) {
        final temp = getString(rl);
        if (temp.isNotEmpty) {
          parts.add(temp);
          if (ra.elementsType == '||') break;
        }
      }
      return parts.join('\n');
    }
    final single = rules.isEmpty ? rule : rules[0];
    // legado AnalyzeByJSonPath 的 `{$.` innerRule：URL/字段模板里的单花
    // 括号占位符（`{$.book_id}`）按当前 JSON 求值，替换后整串即结果。
    final inner = _replaceInnerRules(single);
    if (inner != null && inner.isNotEmpty) return inner;
    final result = _resolvePath(single);
    // 路径缺失与「显式 JSON null」不是一回事（审计 N29-05）：前者空结果，
    // 后者按 Java `toString()` 文本化为 "null"。
    if (identical(result, _pathMissing)) return '';
    if (result == null) return 'null';
    if (result is List) {
      // 元素里的显式 null 同样文本化；对象/数组元素按 JsonSmart 紧凑 JSON。
      return result.map(_jsonValueText).join('\n');
    }
    return _jsonValueText(result);
  }

  /// 同 [getString]，但「路径缺失」与「显式 null」返回 `null` 而不是 `''` /
  /// `'null'`。供规则层 Map 内容默认模式字段直读使用：legado NativeObject /
  /// LinkedTreeMap 分支是 `result[rule]?.toString()`，缺键或值为 null 时
  /// 结果为 null，调用方据此跳过 `##` 替换并最终回落空串（审计 R37-01）。
  /// 无值前的路径解析、占位符展开与嵌套值文本化（紧凑 JSON）与 [getString]
  /// 完全一致，属有意保留的增强口径。
  String? getStringOrNull(String rule) {
    if (rule.isEmpty) return null;
    final ra = RuleAnalyzer(rule, code: true);
    final rules = ra.splitRule(const <String>['&&', '||']);
    if (rules.length > 1) {
      final parts = <String>[];
      for (final rl in rules) {
        final temp = getStringOrNull(rl);
        if (temp != null && temp.isNotEmpty) {
          parts.add(temp);
          if (ra.elementsType == '||') break;
        }
      }
      return parts.isEmpty ? null : parts.join('\n');
    }
    final single = rules.isEmpty ? rule : rules[0];
    final inner = _replaceInnerRules(single);
    if (inner != null && inner.isNotEmpty) return inner;
    final result = _resolvePath(single);
    if (identical(result, _pathMissing)) return null;
    if (result == null) return null;
    if (result is List) {
      return result.map(_jsonValueText).join('\n');
    }
    return _jsonValueText(result);
  }

  /// Map 内容默认模式字段直读的列表语境（§105.5 残余）：
  /// legado `getStringList` 的 NativeObject 分支 Default 走 `result[rule]`
  /// 字段直读，字段值是 JS 数组时保持为列表（外层 `##` 替换逐项执行、
  /// 不再按换行二次拆分）；字符串/标量/嵌套对象沿用 [getStringOrNull] 的
  /// 单值口径（外层随后 split('\n')）。缺键与显式 null 返回 null（外层按
  /// 空列表处理，与 R37-01 一致）。
  dynamic getStringListFieldValue(String rule) {
    if (rule.isEmpty) return null;
    final ra = RuleAnalyzer(rule, code: true);
    final rules = ra.splitRule(const <String>['&&', '||']);
    if (rules.length > 1) return getStringOrNull(rule);
    final single = rules.isEmpty ? rule : rules[0];
    final inner = _replaceInnerRules(single);
    if (inner != null && inner.isNotEmpty) return inner;
    final result = _resolvePath(single);
    if (identical(result, _pathMissing)) return null;
    if (result == null) return null;
    if (result is List) {
      return result.map(_jsonValueText).toList();
    }
    return _jsonValueText(result);
  }

  /// 基准 JsonSmart `toString()`：对象/数组输出紧凑 JSON（`{"a":1}` /
  /// `[1,"x"]`），标量按 Java 文本化。Dart `Map/List.toString()` 是
  /// `{a: 1}` / `[a, b]`，`@json:$.meta` 后续 `jsonDecode` 或 `##` 正则
  /// 匹配都会失败（审计 §106.3.6）。
  static String _jsonValueText(dynamic v) {
    if (v == null) return 'null';
    if (v is Map || v is List) {
      try {
        return jsonEncode(v);
      } catch (_) {}
    }
    return '$v';
  }

  List<String> getStringList(String rule) {
    if (rule.isEmpty) return [];
    final ra = RuleAnalyzer(rule, code: true);
    final rules = ra.splitRule(const <String>['&&', '||', '%%']);
    if (rules.length > 1) {
      final results = <List<String>>[];
      for (final rl in rules) {
        final temp = getStringList(rl);
        if (temp.isNotEmpty) {
          results.add(temp);
          if (ra.elementsType == '||') break;
        }
      }
      final result = <String>[];
      if (results.isNotEmpty) {
        if (ra.elementsType == '%%') {
          for (var i = 0; i < results[0].length; i++) {
            for (final temp in results) {
              if (i < temp.length) result.add(temp[i]);
            }
          }
        } else {
          for (final temp in results) {
            result.addAll(temp);
          }
        }
      }
      return result;
    }
    final single = rules.isEmpty ? rule : rules[0];
    final inner = _replaceInnerRules(single);
    if (inner != null && inner.isNotEmpty) return [inner];
    final result = _resolvePath(single);
    if (identical(result, _pathMissing)) return [];
    if (result == null) return ['null'];
    if (result is List) {
      return result.map(_jsonValueText).toList();
    }
    return [_jsonValueText(result)];
  }

  /// 单花括号占位符（`{$.field}`）替换；无占位符时返回 null。
  /// `{{$.field}}` 由规则层内嵌表达式先行处理，这里跳过前置 `{` 的形态。
  ///
  /// 用平衡扫描而不是单层正则：内层规则本身可以带 `{...}`（如
  /// `{$.outer{...}}`），正则的 `[^{}]` 匹配不到会原样透传给 JSONPath。
  String? _replaceInnerRules(String rule) {
    if (!rule.contains(r'{$.')) return null;
    final out = StringBuffer();
    var replaced = false;
    var i = 0;
    while (i < rule.length) {
      final open = rule.indexOf(r'{$', i);
      if (open < 0) {
        out.write(rule.substring(i));
        break;
      }
      // `{{$.x}}` 属于规则层内嵌表达式：前面是 `{` 时整体跳过两个字符。
      if (open > 0 && rule.codeUnitAt(open - 1) == 0x7B) {
        out.write(rule.substring(i, open + 2));
        i = open + 2;
        continue;
      }
      final end = _findInnerRuleEnd(rule, open);
      if (end < 0) {
        out.write(rule.substring(i));
        break;
      }
      out.write(rule.substring(i, open));
      // legado `RuleAnalyzer(rule, true).innerRule("{$.") { getString(it) }`：
      // 内层文本的回调是**完整 `getString`**（可继续展开嵌套 `{$.…}`），
      // 旧实现直接按单条路径 `_resolvePath` 求值，内层再写占位符时整串当
      // 键名查找（§100.3.2；单花括号顶层的 `||`/`&&` 仍会被外层 splitRule
      // 切开，与基准一致）。
      final text = getString(rule.substring(open + 1, end - 1));
      // legado innerRule（RuleAnalyzer.kt:308-337）：内层求值成功（非空）
      // 才替换；失败时占位符按字面量保留——不得静默替换成空串（审计 R34）。
      // 空结果时 startX 不更新，且 pos 在配对 `}` 之后再前进 inner.length
      // （`"{$."` 长度 3，RuleAnalyzer.kt:326），因此紧跟前一个占位符
      // （`}` 后 0~2 字符内起始）的下一个 `{$.` 会被跳过（R73-01）。
      if (text.isEmpty) {
        final skipTo = end + 3 < rule.length ? end + 3 : rule.length;
        out.write(rule.substring(open, skipTo));
        i = skipTo;
        continue;
      }
      out.write(text);
      replaced = true;
      i = end;
    }
    return replaced ? out.toString() : null;
  }

  /// 从 [open]（指向 `{`）起找配对的 `}`，返回 `}` 之后的下标；未闭合返回 -1。
  /// 跳过引号内文本与 `\` 转义，保证 `{$.a["}"]}` 不会被提前截断。
  static int _findInnerRuleEnd(String src, int open) {
    var depth = 0;
    var i = open;
    var quote = 0;
    var escaped = false;
    while (i < src.length) {
      final c = src.codeUnitAt(i);
      if (escaped) {
        escaped = false;
        i++;
        continue;
      }
      if (quote != 0) {
        if (c == 0x5C) {
          escaped = true;
        } else if (c == quote) {
          quote = 0;
        }
        i++;
        continue;
      }
      if (c == 0x22 || c == 0x27) {
        quote = c;
      } else if (c == 0x7B) {
        depth++;
      } else if (c == 0x7D) {
        depth--;
        if (depth == 0) return i + 1;
      }
      i++;
    }
    return -1;
  }

  List<dynamic> getList(String rule) {
    if (rule.isEmpty) return [];
    final ra = RuleAnalyzer(rule, code: true);
    final rules = ra.splitRule(const <String>['&&', '||', '%%']);
    if (rules.length > 1) {
      final results = <List<dynamic>>[];
      for (final rl in rules) {
        final temp = getList(rl);
        if (temp.isNotEmpty) {
          results.add(temp);
          if (ra.elementsType == '||') break;
        }
      }
      final result = <dynamic>[];
      if (results.isNotEmpty) {
        if (ra.elementsType == '%%') {
          for (var i = 0; i < results[0].length; i++) {
            for (final temp in results) {
              if (i < temp.length) {
                // legado `temp[i]?.let { result.add(it) }`：null 项跳过，
                // 不能把 null 塞进列表（后续按索引取值会错位）。
                final item = temp[i];
                if (item != null) result.add(item);
              }
            }
          }
        } else {
          for (final temp in results) {
            result.addAll(temp);
          }
        }
      }
      return result;
    }
    final result = _resolvePath(rules.isEmpty ? rule : rules[0]);
    if (result == null || identical(result, _pathMissing)) return [];
    // legado：单段强制 `read<ArrayList<Any>>`——定路标量/Map 映射失败被
    // catch 后落空列表，**不包装成单项**（审计 R34）。多段合并路径在
    // 上方已按 List 逐段处理。
    if (result is List) return result;
    return [];
  }

  dynamic getObject(String rule) {
    if (rule.isEmpty) return null;
    final result = _resolvePath(rule);
    return identical(result, _pathMissing) ? null : result;
  }

  dynamic _resolvePath(String path) {
    final data = _jsonData;
    if (data == null) return null;

    final tokens = _tokenize(path);
    if (tokens == null) return null;
    if (tokens.isEmpty) return data;
    return _navigate(data, tokens);
  }

  /// 路径分词：`.field`、`['key']`、`["key"]`、`[index]`、`[*]`、`[a,b]`
  /// （并集）、`..`（深扫）。
  ///
  /// 返回 null 表示遇到无法识别的语法（顶层 `@`/`,`、括号不闭合等）：
  /// legado 走 jayway 会直接抛异常 → 调用方 catch 后得空结果；这里同样
  /// 不得按已知前缀静默部分求值（审计 R34：部分解析产出的是错误数据，
  /// 与「空结果」可被规则层区分）。
  static List<_JsonPathToken>? _tokenize(String path) {
    final tokens = <_JsonPathToken>[];
    var i = 0;
    final s = path;

    while (i < s.length) {
      final c = s[i];
      if (c == r'$') {
        i += 1;
      } else if (c == '.') {
        if (i + 1 < s.length && s[i + 1] == '.') {
          tokens.add(const _JsonPathToken(_JsonTokenType.deepScan, ''));
          i += 2;
        } else {
          i += 1;
        }
      } else if (c == '[') {
        final end = _findBracketEnd(s, i);
        if (end < 0) return null;
        var inner = s.substring(i + 1, end).trim();
        // 过滤器 [?(@.a==1)]：剥掉 ?( ) 外壳，保留表达式（求值期对当前
        // 列表逐项判定）。
        if (inner.startsWith('?')) {
          inner = inner.substring(1).trim();
          // 只有整段被一对括号包住才剥壳：`?(@.a==1) && (@.b==2)` 的
          // 首尾括号不是一对，剥掉会留下失衡括号（审计 §98）。
          if (_wrappedInParens(inner)) {
            inner = inner.substring(1, inner.length - 1).trim();
          }
          tokens.add(_JsonPathToken(_JsonTokenType.filter, inner));
        } else if (inner.endsWith('()') &&
            _jsonPathFunctions.contains(inner.substring(0, inner.length - 2))) {
          tokens.add(_JsonPathToken(
              _JsonTokenType.function,
              inner.substring(0, inner.length - 2)));
        } else if (inner.contains(':') &&
            RegExp(r'^-?\d*\s*:\s*-?\d*(\s*:\s*-?\d+)?$').hasMatch(inner)) {
          // 切片 [start:end:step]，支持负数与省略。
          tokens.add(_JsonPathToken(_JsonTokenType.slice, inner));
        } else if (inner == '*' || inner.isEmpty) {
          tokens.add(const _JsonPathToken(_JsonTokenType.wildcard, ''));
        } else {
          // 并集 [0,2] / ['a','b'] / [0,'b']（jayway union，保序）。
          // 注意在「带引号键」判定之前：`['a','b']` 整体也满足首尾引号，
          // 但顶层逗号表明它是并集（引号内逗号不会误切）。
          final union = _parseUnion(inner);
          if (union != null) {
            tokens.add(_JsonPathToken(_JsonTokenType.union, inner, union));
          } else if ((inner.startsWith("'") && inner.endsWith("'")) ||
              (inner.startsWith('"') && inner.endsWith('"'))) {
            tokens.add(_JsonPathToken(_JsonTokenType.key,
                _unescapeQuoted(inner.substring(1, inner.length - 1))));
          } else {
            final idx = int.tryParse(inner);
            if (idx != null) {
              tokens.add(_JsonPathToken(_JsonTokenType.arrayIndex, inner));
            } else {
              tokens.add(_JsonPathToken(_JsonTokenType.key, inner));
            }
          }
        }
        i = end + 1;
      } else if (c == '@' || c == ',') {
        // 顶层 `@`/`,`：jayway 不支持（`@` 只存在于过滤器内）→ 抛异常得
        // 空结果。这里同样终止并视为不支持，不按前缀部分求值。
        return null;
      } else {
        var j = i;
        while (j < s.length && s[j] != '.' && s[j] != '[') {
          j += 1;
        }
        var name = s.substring(i, j);
        // 点号通配 `$.items.*` / `$..items.*`：jayway 里 `.*` 是通配符，
        // 此前被当成字面 key "*" → 恒无命中（API 型源目录规则高频写法）。
        if (name == '*') {
          tokens.add(const _JsonPathToken(_JsonTokenType.wildcard, ''));
          i = j;
          continue;
        }
        // 点号函数形态 `$.a.length()` / `$.n.max()`：识别为函数 token
        //（jayway 点号/括号两种写法等价，社区源两种都在用）。
        if (name.endsWith('()') &&
            _jsonPathFunctions
                .contains(name.substring(0, name.length - 2))) {
          tokens.add(_JsonPathToken(_JsonTokenType.function,
              name.substring(0, name.length - 2)));
        } else {
          tokens.add(_JsonPathToken(_JsonTokenType.key, name));
        }
        i = j;
      }
    }
    return tokens;
  }

  /// 并集解析：逗号分隔的整数下标与引号键（`0, 2` / `'a', "b"`）。
  /// 不是合法并集形态时返回 null（调用方退回单值判定）。
  static List<(bool, String)>? _parseUnion(String inner) {
    final parts = _splitUnionParts(inner);
    if (parts.length < 2) return null;
    final entries = <(bool, String)>[];
    for (final raw in parts) {
      final t = raw.trim();
      if (t.isEmpty) return null;
      if ((t.startsWith("'") && t.endsWith("'") && t.length >= 2) ||
          (t.startsWith('"') && t.endsWith('"') && t.length >= 2)) {
        entries.add(
            (true, _unescapeQuoted(t.substring(1, t.length - 1))));
        continue;
      }
      if (int.tryParse(t) != null) {
        entries.add((false, t));
        continue;
      }
      return null;
    }
    return entries;
  }

  /// 顶层逗号切分（跳过引号内文本）。
  static List<String> _splitUnionParts(String s) {
    final parts = <String>[];
    final buf = StringBuffer();
    var quote = 0;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (quote != 0) {
        buf.writeCharCode(c);
        if (c == 0x5C && i + 1 < s.length) {
          i++;
          buf.writeCharCode(s.codeUnitAt(i));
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
      if (c == 0x2C) {
        parts.add(buf.toString());
        buf.clear();
        continue;
      }
      buf.writeCharCode(c);
    }
    parts.add(buf.toString());
    return parts;
  }

  /// 括号闭合位置（跳过引号内与正则字面量内的 `]`；引号内的转义引号不结束；
  /// 过滤器里的 `in [...]` / `@['k']` 嵌套方括号按深度配对，审计 §98）。
  static int _findBracketEnd(String s, int start) {
    var quote = 0;
    var inRegex = false;
    var depth = 0;
    for (var i = start + 1; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (quote != 0) {
        if (c == 0x5C) {
          i++;
        } else if (c == quote) {
          quote = 0;
        }
        continue;
      }
      if (inRegex) {
        if (c == 0x5C) {
          i++;
        } else if (c == 0x2F) {
          inRegex = false;
        }
        continue;
      }
      if (c == 0x22 || c == 0x27) {
        quote = c;
        continue;
      }
      if (c == 0x2F) {
        var k = i - 1;
        while (k > start && s.codeUnitAt(k) == 0x20) {
          k--;
        }
        if (k > start && s.codeUnitAt(k) == 0x7E) {
          inRegex = true;
          continue;
        }
      }
      if (c == 0x5B) {
        depth++;
      } else if (c == 0x5D) {
        if (depth == 0) return i;
        depth--;
      }
    }
    return -1;
  }

  /// 逐 token 导航：通配符把当前节点集合展开为全部子元素，后续 token 逐个
  /// 作用于每个元素（`$.rows[*].name` → 所有 rows 元素的 name 列表）。
  ///
  /// jayway 语义：路径一旦含有不定段（`[*]`/`[..]`/`[?]`/并集/切片），
  /// 整条路径按 collect 求值——**结果恒为列表**（单元素也不折叠成标量）；
  /// 纯定路径才是标量语义。定/不定的区分决定 `getList` 的 `read<ArrayList>`
  /// 映射成败（审计 R34）。
  dynamic _navigate(dynamic root, List<_JsonPathToken> tokens) {
    var current = <dynamic>[root];
    var hasIndefinite = false;
    for (final token in tokens) {
      switch (token.type) {
        case _JsonTokenType.wildcard:
        case _JsonTokenType.deepScan:
        case _JsonTokenType.slice:
        case _JsonTokenType.filter:
        case _JsonTokenType.union:
          hasIndefinite = true;
          break;
        default:
          break;
      }
      final next = <dynamic>[];
      for (final node in current) {
        switch (token.type) {
          case _JsonTokenType.key:
            _applyKey(node, token.name, next);
          case _JsonTokenType.arrayIndex:
            if (node is List) {
              final raw = int.tryParse(token.name);
              if (raw != null) {
                // jayway 负索引从尾部取（`[-1]` = 最后一项）。
                final idx = raw < 0 ? node.length + raw : raw;
                if (idx >= 0 && idx < node.length) next.add(node[idx]);
              }
            }
          case _JsonTokenType.wildcard:
            if (node is List) {
              next.addAll(node);
            } else if (node is Map) {
              next.addAll(node.values);
            }
          case _JsonTokenType.deepScan:
            _collectAll(node, next);
          case _JsonTokenType.slice:
            if (node is List) _applySlice(node, token.name, next);
          case _JsonTokenType.filter:
            if (node is List) {
              for (final item in node) {
                if (_matchesFilter(item, token.name)) next.add(item);
              }
            } else if (node is Map) {
              for (final item in node.values) {
                if (_matchesFilter(item, token.name)) next.add(item);
              }
            }
          case _JsonTokenType.function:
            _applyFunction(node, token.name, next);
          case _JsonTokenType.union:
            // jayway 并集：按成员顺序逐个取值（保序，允许命中失败）。
            for (final (isKey, value)
                in token.entries ?? const <(bool, String)>[]) {
              if (isKey) {
                _applyKey(node, value, next);
              } else if (node is List) {
                final raw = int.tryParse(value);
                if (raw != null) {
                  final idx = raw < 0 ? node.length + raw : raw;
                  if (idx >= 0 && idx < node.length) next.add(node[idx]);
                }
              }
            }
        }
      }
      current = next;
    }
    // 缺失与显式 null 必须可区分（审计 N29-05）：前者返回哨兵，后者原样
    // 保留 null，调用方再决定文本化还是空结果。
    if (current.isEmpty) return _pathMissing;
    if (!hasIndefinite && current.length == 1) return current.first;
    return current;
  }

  static void _applyKey(dynamic node, String name, List<dynamic> out) {
    if (node is Map) {
      // 不含该键时不追加 null（深度扫描 `$..field` 会遍历大量无关 Map，
      // 追加 null 会把结果污染成 [null, 值, null, ...]）。
      if (node.containsKey(name)) {
        out.add(node[name]);
      }
    } else if (node is List) {
      // 纯数字键作用在数组上等于下标（`$.items.0`）。
      final idx = int.tryParse(name);
      if (idx != null && idx >= 0 && idx < node.length) {
        out.add(node[idx]);
      } else if (name == 'length' || name == 'size') {
        // `$.data.length` 作用在数组上 → 数组长度（社区源高频写法）。
        out.add(node.length);
      }
    }
  }

  /// 切片：`[start:end:step]`，负数从尾部计，省略走默认（start=0、
  /// end=长度、step=1）；step 为负时反向遍历。
  static void _applySlice(List node, String spec, List<dynamic> out) {
    final parts = spec.split(':');
    int? parse(String s) {
      final t = s.trim();
      return t.isEmpty ? null : int.tryParse(t);
    }

    final n = node.length;
    final rawStart = parse(parts[0]);
    final rawEnd = parts.length > 1 ? parse(parts[1]) : null;
    final rawStep = parts.length > 2 ? parse(parts[2]) : null;
    final step = (rawStep ?? 1) == 0 ? 1 : (rawStep ?? 1);
    int norm(int v) => v < 0 ? n + v : v;
    // 反向切片的默认端点不能沿用正向的 `0 / n`：`[::-1]` 的 end 必须是
    // 「0 之前」（-1），否则 start=end=n-1 直接空结果（审计 §91）。
    final start = rawStart == null
        ? (step > 0 ? 0 : n - 1)
        : norm(rawStart).clamp(0, n);
    final end = rawEnd == null
        ? (step > 0 ? n : -1)
        : norm(rawEnd).clamp(-1, n);
    if (step > 0) {
      for (var i = start; i < end; i += step) {
        out.add(node[i]);
      }
    } else {
      for (var i = start; i > end; i += step) {
        if (i >= 0 && i < n) out.add(node[i]);
      }
    }
  }

  /// 过滤表达式求值：`@.a==1` / `@.a!='x'` / `@.a` / `@.a==@.b` /
  /// `@.tag in ['x','y']` / `@.name =~ /^ab/i` 等。
  /// 支持 `&&`/`||` 组合（jayway 过滤器布尔语义）、前置 `!` 取反与括号分组。
  bool _matchesFilter(dynamic item, String expr) {
    final orGroups = _splitFilterExpr(expr, '||');
    for (final group in orGroups) {
      final conj = _splitFilterExpr(group, '&&');
      var all = true;
      for (final term in conj) {
        if (!_matchesFilterSingle(item, term)) {
          all = false;
          break;
        }
      }
      if (all) return true;
    }
    return false;
  }

  /// 按顶层分隔符切分过滤器表达式（引号/括号/正则字面量内不切）。
  static List<String> _splitFilterExpr(String expr, String sep) {
    final parts = <String>[];
    var depth = 0;
    var quote = 0;
    var inRegex = false;
    var start = 0;
    for (var i = 0; i < expr.length; i++) {
      final c = expr.codeUnitAt(i);
      if (quote != 0) {
        if (c == 0x5C) {
          i++;
        } else if (c == quote) {
          quote = 0;
        }
        continue;
      }
      if (inRegex) {
        if (c == 0x5C) {
          i++;
        } else if (c == 0x2F) {
          inRegex = false;
        }
        continue;
      }
      if (c == 0x22 || c == 0x27) {
        quote = c;
        continue;
      }
      // `=~ /pat/` 里的 `&&`/`||` 不是逻辑组合符。
      if (c == 0x2F) {
        var k = i - 1;
        while (k >= 0 && expr.codeUnitAt(k) == 0x20) {
          k--;
        }
        if (k >= 0 && expr.codeUnitAt(k) == 0x7E) {
          inRegex = true;
          continue;
        }
      }
      if (c == 0x28 || c == 0x5B) {
        depth++;
      } else if (c == 0x29 || c == 0x5D) {
        depth--;
      } else if (depth == 0 && expr.startsWith(sep, i)) {
        parts.add(expr.substring(start, i).trim());
        i += sep.length - 1;
        start = i + 1;
      }
    }
    if (start == 0) return [expr.trim()];
    parts.add(expr.substring(start).trim());
    return parts;
  }

  /// 整段是否被一对括号包住：`(a)` true、`(a) && (b)` false。
  static bool _wrappedInParens(String s) {
    if (s.length < 2 || s.codeUnitAt(0) != 0x28 ||
        s.codeUnitAt(s.length - 1) != 0x29) {
      return false;
    }
    var depth = 0;
    var quote = 0;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (quote != 0) {
        if (c == 0x5C) {
          i++;
        } else if (c == quote) {
          quote = 0;
        }
        continue;
      }
      if (c == 0x22 || c == 0x27) {
        quote = c;
        continue;
      }
      if (c == 0x28) {
        depth++;
      } else if (c == 0x29) {
        depth--;
        if (depth == 0) return i == s.length - 1;
      }
    }
    return false;
  }

  static bool _identCharCode(int c) =>
      (c >= 0x30 && c <= 0x39) ||
      (c >= 0x41 && c <= 0x5A) ||
      (c >= 0x61 && c <= 0x7A) ||
      c == 0x5F ||
      c == 0x24;

  /// 单词操作符 `in` / `nin` 的左侧边界：必须是空白或收括号/引号，排除
  /// `@.in`、`@.index` 这类字段名里的 `in`。
  static bool _opWordStartOk(String e, int i) {
    if (i <= 0) return false;
    final p = e.codeUnitAt(i - 1);
    return p == 0x20 ||
        p == 0x09 ||
        p == 0x0A ||
        p == 0x0D ||
        p == 0x29 ||
        p == 0x5D ||
        p == 0x27 ||
        p == 0x22;
  }

  static bool _opWordEndOk(String e, int i) =>
      i >= e.length || !_identCharCode(e.codeUnitAt(i));

  bool _matchesFilterSingle(dynamic item, String expr) {
    var e = expr.trim();
    if (e.isEmpty) return false;
    // 括号分组：`((@.a==1))`、`(@.a==1 || @.b==2) && @.c`。旧实现不剥分组
    // 括号，操作符扫描因 depth != 0 全被跳过，整组恒不命中（审计 §98）。
    if (_wrappedInParens(e)) {
      while (_wrappedInParens(e)) {
        e = e.substring(1, e.length - 1).trim();
      }
      return _matchesFilter(item, e);
    }
    // 前置取反：`!(@.a==1)` / `!(@.a || @.b)` / `!@.done`。
    if (e.startsWith('!') && !e.startsWith('!=') && !e.startsWith('!~')) {
      e = e.substring(1).trim();
      if (_wrappedInParens(e)) {
        e = e.substring(1, e.length - 1).trim();
      }
      return !_matchesFilter(item, e);
    }
    // 操作符识别：只在引号/括号/正则字面量**外**找。旧实现直接 `indexOf`，
    // 字面量里先出现的 `--`/`>`（如 `@.tag!='a==b'`）会被当成操作符，左侧
    // 路径被截成半截，过滤器恒不命中（审计 §91）；再补 jayway 的 `=~` /
    // `!~`（正则整串匹配）与 `in` / `nin`（集合成员，审计 §98）。
    const symOps = ['==', '!=', '>=', '<=', '=~', '!~', '>', '<'];
    var quote = 0;
    var inRegex = false;
    var depth = 0;
    var opFound = '';
    var opIdx = -1;
    for (var i = 0; i < e.length; i++) {
      final c = e.codeUnitAt(i);
      if (quote != 0) {
        if (c == 0x5C) {
          i++;
        } else if (c == quote) {
          quote = 0;
        }
        continue;
      }
      if (inRegex) {
        if (c == 0x5C) {
          i++;
        } else if (c == 0x2F) {
          inRegex = false;
        }
        continue;
      }
      if (c == 0x22 || c == 0x27) {
        quote = c;
        continue;
      }
      if (c == 0x28 || c == 0x5B) {
        depth++;
        continue;
      }
      if (c == 0x29 || c == 0x5D) {
        depth--;
        continue;
      }
      if (depth != 0) continue;
      // `/pat/flags` 紧跟在 `=~` / `!~` 之后：内部字符不参与操作符扫描
      // （`@.name =~ /a>b/` 不能把 `>` 当成比较符）。
      if (c == 0x2F) {
        var k = i - 1;
        while (k >= 0 &&
            (e.codeUnitAt(k) == 0x20 || e.codeUnitAt(k) == 0x09)) {
          k--;
        }
        if (k >= 0 && e.codeUnitAt(k) == 0x7E) {
          inRegex = true;
          continue;
        }
      }
      for (final op in symOps) {
        if (e.startsWith(op, i)) {
          opFound = op;
          opIdx = i;
          break;
        }
      }
      if (opIdx >= 0) break;
      if (c == 0x69 || c == 0x6E) {
        for (final w in const ['nin', 'in']) {
          if (e.startsWith(w, i) &&
              _opWordStartOk(e, i) &&
              _opWordEndOk(e, i + w.length)) {
            opFound = w;
            opIdx = i;
            break;
          }
        }
        if (opIdx >= 0) break;
      }
    }
    if (opIdx > 0) {
      final leftPath = e.substring(0, opIdx).trim();
      final rightRaw = e.substring(opIdx + opFound.length).trim();
      final leftRaw = _resolveInnerRaw(item, leftPath);
      final left = identical(leftRaw, _pathMissing) ? null : leftRaw;
      if (opFound == '=~' || opFound == '!~') {
        final hit = _regexFullMatch(left, rightRaw);
        return opFound == '=~' ? hit : !hit;
      }
      if (opFound == 'in' || opFound == 'nin') {
        final hit = _valueIn(item, left, rightRaw);
        return opFound == 'in' ? hit : !hit;
      }
      // 比较运算保留缺失哨兵：缺字段与显式 null 是两种状态，缺字段在
      // 任何比较下都不匹配（§163 R49-01，修旧实现把哨兵折成 null 后
      // `@.missing == null` 误放行）。
      return _compare(leftRaw, opFound, rightRaw,
          resolveRight: (p) => _resolveInnerRaw(item, p));
    }
    // 无操作符：路径存在即真（`[?(@.cover)]`）。jayway 实测（2.9.0）：
    // 空串、0、显式 null 都算存在，只有缺键（UNDEFINED）不命中；旧实现要求
    // 文本化后非空且在 `_resolveInner` 就把缺失并成 null，空串被误过滤
    // （审计 §100.3.3）。
    final v = _resolveInnerRaw(item, e);
    return !identical(v, _pathMissing);
  }

  /// 过滤路径求值：`@.a.b` / `@['a']` / `@.length` → 以 item 为根导航。
  /// 内层路径同样不支持部分求值：无法识别的形态按无命中处理（同 [_resolveInner]）。
  /// 保留「缺失」哨兵，供存在性判定区分缺失与显式 null。
  dynamic _resolveInnerRaw(dynamic item, String path) {
    var p = path.trim();
    if (p.startsWith('@')) p = p.substring(1);
    if (p.isEmpty) return item;
    final tokens = _tokenize(p);
    if (tokens == null) return _pathMissing;
    return _navigate(item, tokens);
  }

  /// 过滤路径求值：把「缺失」哨兵折成 null（比较操作数口径）。
  dynamic _resolveInner(dynamic item, String path) {
    final v = _resolveInnerRaw(item, path);
    return identical(v, _pathMissing) ? null : v;
  }

  /// 操作数比较。右侧是 `@...` 时按当前项的另一路径取值（jayway 支持
  /// `@.a == @.b`；旧实现把 `@.b` 当字面量字符串，恒不相等，审计 §98）。
  static bool _compare(dynamic left, String op, String rightRaw,
      {dynamic Function(String)? resolveRight}) {
    if (identical(left, _pathMissing)) return false;
    if (resolveRight != null && rightRaw.startsWith('@')) {
      final right = resolveRight(rightRaw);
      if (identical(right, _pathMissing)) return false;
      return _compareValues(left, op, right);
    }
    final rightIsNull = rightRaw.trim() == 'null';
    // jayway：null 只与 null 相等（`== null` / `!= null`）。旧实现把两侧
    // 都 `toString()` 成 `"null"` 与空串比较，`== null` 恒 false、
    // `!= null` 恒 true，按空值过滤的源拿不到/多拿整组（审计 §91）。
    if (left == null || rightIsNull) {
      final eq = left == null && rightIsNull;
      return switch (op) {
        '==' => eq,
        '!=' => !eq,
        _ => false,
      };
    }
    return _compareValues(left, op, _parseLiteral(rightRaw));
  }

  /// 两值比较：两侧都能解析成数字时按数值比（保留宽松数值口径，超集不向
  /// 基准收窄），否则按文本比大小。
  static bool _compareValues(dynamic left, String op, dynamic right) {
    if (identical(left, _pathMissing) || identical(right, _pathMissing)) {
      return false;
    }
    if (left == null || right == null) {
      final eq = left == null && right == null;
      return switch (op) {
        '==' => eq,
        '!=' => !eq,
        _ => false,
      };
    }
    final ln = num.tryParse('$left');
    final rn = num.tryParse('$right');
    if (ln != null && rn != null) {
      return switch (op) {
        '==' => ln == rn,
        '!=' => ln != rn,
        '>' => ln > rn,
        '<' => ln < rn,
        '>=' => ln >= rn,
        '<=' => ln <= rn,
        _ => false,
      };
    }
    final ls = '$left';
    final rs = '$right';
    return switch (op) {
      '==' => ls == rs,
      '!=' => ls != rs,
      '>' => ls.compareTo(rs) > 0,
      '<' => ls.compareTo(rs) < 0,
      '>=' => ls.compareTo(rs) >= 0,
      '<=' => ls.compareTo(rs) <= 0,
      _ => false,
    };
  }

  /// jayway `=~` / `!~`：右侧 `/pattern/flags`，按 `Pattern.matcher(x).matches()`
  /// 整串匹配；flags 支持 i/m/s（扩展模式 x 无对应开关，按原文匹配）。
  static bool _regexFullMatch(dynamic left, String rightRaw) {
    if (left == null) return false;
    final t = rightRaw.trim();
    if (t.length < 2 || !t.startsWith('/')) return false;
    var end = -1;
    for (var i = 1; i < t.length; i++) {
      final c = t.codeUnitAt(i);
      if (c == 0x5C) {
        i++;
      } else if (c == 0x2F) {
        end = i;
        break;
      }
    }
    if (end <= 0) return false;
    final pattern = t.substring(1, end);
    var caseSensitive = true;
    var multiLine = false;
    var dotAll = false;
    for (var i = end + 1; i < t.length; i++) {
      final f = t[i].toLowerCase();
      if (f == 'i') {
        caseSensitive = false;
      } else if (f == 'm') {
        multiLine = true;
      } else if (f == 's') {
        dotAll = true;
      } else if (f != 'x') {
        return false;
      }
    }
    try {
      final re = RegExp(pattern,
          caseSensitive: caseSensitive,
          multiLine: multiLine,
          dotAll: dotAll);
      final s = '$left';
      final m = re.matchAsPrefix(s);
      return m != null && m.end == s.length;
    } catch (_) {
      return false;
    }
  }

  /// jayway `in` / `nin`：右侧是 `[...]` 字面量列表，或解析为数组的 `@` 路径。
  bool _valueIn(dynamic item, dynamic left, String rightRaw) {
    final t = rightRaw.trim();
    List<dynamic> pool;
    if (t.length >= 2 && t.startsWith('[') && t.endsWith(']')) {
      final inner = t.substring(1, t.length - 1).trim();
      pool = inner.isEmpty
          ? const <dynamic>[]
          : _splitUnionParts(inner)
              .map((x) => _parseLiteral(x))
              .toList(growable: false);
    } else if (t.startsWith('@')) {
      final v = _resolveInner(item, t);
      pool = v is List
          ? v
          : (v == null ? const <dynamic>[] : <dynamic>[v]);
    } else {
      return false;
    }
    for (final x in pool) {
      if (x == null || left == null) {
        if (x == null && left == null) return true;
        continue;
      }
      final ln = num.tryParse('$left');
      final rn = num.tryParse('$x');
      if (ln != null && rn != null) {
        if (ln == rn) return true;
        continue;
      }
      if ('$x' == '$left') return true;
    }
    return false;
  }

  /// 字面量解析：引号字符串（含转义）/ 数字 / true / false / null。
  static dynamic _parseLiteral(String raw) {
    final t = raw.trim();
    if (t.length >= 2 &&
        ((t.startsWith("'") && t.endsWith("'")) ||
            (t.startsWith('"') && t.endsWith('"')))) {
      return _unescapeQuoted(t.substring(1, t.length - 1));
    }
    if (t == 'true') return true;
    if (t == 'false') return false;
    if (t == 'null') return null;
    return num.tryParse(t) ?? t;
  }

  /// 引号内转义：`\\ \' \" \/ \b \f \n \r \t \uXXXX`，未知序列原样保留。
  static String _unescapeQuoted(String s) {
    if (!s.contains('\\')) return s;
    final out = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (c != '\\' || i + 1 >= s.length) {
        out.write(c);
        continue;
      }
      final n = s[++i];
      if (n == 'n') {
        out.write('\n');
      } else if (n == 'r') {
        out.write('\r');
      } else if (n == 't') {
        out.write('\t');
      } else if (n == 'b') {
        out.write('\b');
      } else if (n == 'f') {
        out.write('\f');
      } else if (n == '\\' || n == "'" || n == '"' || n == '/') {
        out.write(n);
      } else if (n == 'u' && i + 4 < s.length) {
        final code = int.tryParse(s.substring(i + 1, i + 5), radix: 16);
        if (code != null) {
          out.write(String.fromCharCode(code));
          i += 4;
        } else {
          out.write('\\u');
        }
      } else {
        out.write('\\');
        out.write(n);
      }
    }
    return out.toString();
  }

  /// 内建函数：length/size（长度）、min/max/sum/avg（数值聚合）。
  static void _applyFunction(dynamic node, String name, List<dynamic> out) {
    if (node is List) {
      switch (name) {
        case 'length':
        case 'size':
          out.add(node.length);
        case 'min':
        case 'max':
        case 'sum':
        case 'avg':
          final nums = node
              .map((e) => num.tryParse('$e'))
              .whereType<num>()
              .toList();
          if (nums.isEmpty) return;
          switch (name) {
            case 'min':
              out.add(nums.reduce((a, b) => a < b ? a : b));
            case 'max':
              out.add(nums.reduce((a, b) => a > b ? a : b));
            case 'sum':
              out.add(nums.fold<num>(0, (a, b) => a + b));
            case 'avg':
              out.add(nums.fold<num>(0, (a, b) => a + b) / nums.length);
          }
      }
    } else if (node is Map) {
      if (name == 'length' || name == 'size') out.add(node.length);
    } else if (node is String) {
      if (name == 'length') out.add(node.length);
    }
  }

  /// 深度扫描：收集自身与全部后代节点（`$..field` 语义：任意层级的 field）。
  static void _collectAll(dynamic node, List<dynamic> out) {
    out.add(node);
    if (node is Map) {
      for (final v in node.values) {
        _collectAll(v, out);
      }
    } else if (node is List) {
      for (final v in node) {
        _collectAll(v, out);
      }
    }
  }
}

enum _JsonTokenType {
  key,
  arrayIndex,
  wildcard,
  deepScan,
  slice,
  filter,
  function,
  union,
}

/// jayway 风格内建函数名（`$.a.length()` 等）。
const _jsonPathFunctions = {'length', 'size', 'min', 'max', 'sum', 'avg'};

class _JsonPathToken {
  final _JsonTokenType type;
  final String name;

  /// 并集成员（[union] 专用）：(是否键名, 键名或下标文本)。
  final List<(bool, String)>? entries;

  const _JsonPathToken(this.type, this.name, [this.entries]);
}

/// 「路径不存在」哨兵：与显式 JSON `null` 区分（审计 N29-05）。
///
/// legado 的 `JsonPath.read` 对缺失路径返回 null、对显式 null 返回可
/// `toString()` 成 "null" 的值；NexHub 旧实现把两者都折成 null，单值规则
/// 于是拿到空串，无法与「字段存在但为 null」区分。
class _JsonPathMissing {
  const _JsonPathMissing();
}

const Object _pathMissing = _JsonPathMissing();
