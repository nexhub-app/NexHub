/// 分类 URL 规则的页码能力判定（纯字符串/词法判定，不执行源脚本）。
///
/// 发现页据此决定是否显示「页码直跳」入口。放在纯 Dart 文件里（不依赖
/// Flutter）便于用 `flutter test` 直接加载，不受 UI 依赖链影响。
library;

final RegExp _ruleJsPattern =
    RegExp(r'<js>([\w\W]*?)</js>|@js:([\w\W]*)', caseSensitive: false);
final RegExp _ruleExprPattern = RegExp(r'\{\{([\w\W]*?)\}\}');

const Set<String> _regexPrefixKeywords = {
  'return',
  'typeof',
  'instanceof',
  'case',
  'in',
  'of',
  'new',
  'delete',
  'void',
  'do',
  'else',
  'yield',
  'await',
};

/// 分类 URL 规则是否支持页码选择（legado `AnalyzeUrl.supportsPageSelection`
/// 的静态判定，不执行源脚本）：发现页据此决定是否显示页码直跳入口。
///
/// 识别三类语法：
/// - `<js>` / `@js:` 脚本中存在自由 `page` 名（排除 `.page` 属性访问、
///   `{page: ...}` 对象键、`var/let/const page` 本地声明、字符串与注释、
///   正则字面量里的 `page`）；
/// - `{{...}}` 表达式引用 `page`；
/// - `<a,b,c>` 备选页写法（含逗号）；另兼容本应用的 `<page>` / `《page》`。
bool supportsPageSelectionRuleUrl(String? rule) {
  final text = rule?.trim() ?? '';
  if (text.isEmpty) return false;
  var usesPage = false;
  final withoutScripts = text.replaceAllMapped(_ruleJsPattern, (m) {
    if (_jsRuleReferencesPage(m.group(2) ?? m.group(1) ?? '')) usesPage = true;
    return '';
  });
  final withoutExpressions =
      withoutScripts.replaceAllMapped(_ruleExprPattern, (m) {
    if (_jsRuleReferencesPage(m.group(1) ?? '')) usesPage = true;
    return '';
  });
  if (usesPage) return true;
  if (withoutExpressions.contains('<page>') ||
      withoutExpressions.contains('《page》')) {
    return true;
  }
  return RegExp(r'<[^<>\r\n]*,[^<>\r\n]*>').hasMatch(withoutExpressions);
}

/// 脚本是否引用宿主导入的页码变量（近似 Rhino AST 的「自由 Name」判定）。
bool _jsRuleReferencesPage(String script) {
  final code = _maskRuleJs(script);
  // 本地声明会遮蔽宿主 page 变量（Rhino 中非自由名）。
  if (RegExp(r'\b(?:var|let|const)\s+page\b').hasMatch(code)) return false;
  for (final match in RegExp(r'\bpage\b').allMatches(code)) {
    final before = _prevSignificant(code, match.start);
    if (before == '.') continue;
    final afterIndex = _nextSignificant(code, match.end);
    final after = afterIndex == null ? '' : code[afterIndex];
    // `{page: ...}` / `,page: ...` 是对象字面量的键，不是取值。
    if (after == ':' && (before == '{' || before == ',')) continue;
    return true;
  }
  return false;
}

String? _prevSignificant(String code, int index) {
  for (var i = index - 1; i >= 0; i--) {
    final ch = code[i];
    if (ch.trim().isEmpty) continue;
    return ch;
  }
  return null;
}

int? _nextSignificant(String code, int index) {
  for (var i = index; i < code.length; i++) {
    if (code[i].trim().isEmpty) continue;
    return i;
  }
  return null;
}

/// 把 JS 字符串字面量、注释与正则字面量替换为空格（保留 `${...}` 模板
/// 表达式内容），避免把字面量里的 "page" 当成变量读取。
String _maskRuleJs(String script) {
  final out = StringBuffer();
  var i = 0;
  while (i < script.length) {
    final ch = script[i];
    if (ch == '"' || ch == "'") {
      i++;
      while (i < script.length) {
        if (script[i] == r'\') {
          i += 2;
          continue;
        }
        if (script[i] == ch) {
          i++;
          break;
        }
        i++;
      }
      out.write(' ');
      continue;
    }
    if (ch == '`') {
      i++;
      while (i < script.length) {
        if (script[i] == r'\') {
          i += 2;
          continue;
        }
        if (script[i] == '`') {
          i++;
          break;
        }
        if (script[i] == r'$' &&
            i + 1 < script.length &&
            script[i + 1] == '{') {
          var depth = 1;
          i += 2;
          final start = i;
          while (i < script.length && depth > 0) {
            if (script[i] == '{') depth++;
            if (script[i] == '}') depth--;
            if (depth > 0) i++;
          }
          out.write(' ${script.substring(start, i)} ');
          if (i < script.length) i++;
          continue;
        }
        i++;
      }
      out.write(' ');
      continue;
    }
    if (ch == '/' && i + 1 < script.length && script[i + 1] == '/') {
      while (i < script.length && script[i] != '\n') {
        i++;
      }
      out.write(' ');
      continue;
    }
    if (ch == '/' && i + 1 < script.length && script[i + 1] == '*') {
      i += 2;
      while (i + 1 < script.length &&
          !(script[i] == '*' && script[i + 1] == '/')) {
        i++;
      }
      i = i + 2 <= script.length ? i + 2 : script.length;
      out.write(' ');
      continue;
    }
    // 正则字面量：`/page/`、`/\?page=\d+/` 里的 page 不是变量。只有除号
    // 位置之外的 `/` 才可能是正则（前一个有效字符不是操作数时）。
    if (ch == '/' && _regexAllowedBefore(out)) {
      var j = i + 1;
      var inClass = false;
      var closed = false;
      while (j < script.length) {
        final c = script[j];
        if (c == r'\') {
          j += 2;
          continue;
        }
        if (c == '[') {
          inClass = true;
          j++;
          continue;
        }
        if (c == ']') {
          inClass = false;
          j++;
          continue;
        }
        if (c == '\n') break;
        if (c == '/' && !inClass) {
          closed = true;
          j++;
          break;
        }
        j++;
      }
      if (closed) {
        while (j < script.length && RegExp(r'[a-zA-Z]').hasMatch(script[j])) {
          j++;
        }
        out.write(' ');
        i = j;
        continue;
      }
      // 没闭合就按除号处理，避免把 `a / b` 误当正则吞掉后面整段。
    }
    out.write(ch);
    i++;
  }
  return out.toString();
}

/// `/` 在这个位置能否开始正则字面量：前一个有效字符是操作数（标识符、
/// 右括号、字符串）时是除号；关键字（`return` / `typeof` / `case` 等）
/// 之后仍是正则。
bool _regexAllowedBefore(StringBuffer out) {
  final text = out.toString();
  var i = text.length - 1;
  while (i >= 0 && text[i].trim().isEmpty) {
    i--;
  }
  if (i < 0) return true;
  final ch = text[i];
  if (RegExp(r'[\w$]').hasMatch(ch)) {
    var start = i;
    while (start >= 0 && RegExp(r'[\w$]').hasMatch(text[start])) {
      start--;
    }
    return _regexPrefixKeywords.contains(text.substring(start + 1, i + 1));
  }
  if (ch == ')' || ch == ']' || ch == '"' || ch == "'" || ch == r'`') {
    return false;
  }
  return true;
}
