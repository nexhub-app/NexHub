/// WebBook 公共类型：发现分类、发现结果、正文结果、URL 条目，以及筛选 URL 模板展开。
library;

import 'dart:convert';

import '../../../core/models/explore_kind.dart';
import '../../../core/models/novel_block.dart';
import '../../../core/utils/app_log.dart';
import '../analyze/analyze_url.dart';
import '../analyze/js_engine.dart';
import '../analyze/source_context.dart';
import '../model/xiaoshuo_book.dart';

/// 发现分类。
class ExploreCategory {
  final String name;
  final String url;

  ExploreCategory({required this.name, required this.url});
}

/// 发现结果（书籍列表 + 子分类）。
class ExploreResult {
  final List<XiaoshuoBook> books;
  final List<ExploreCategory> subCategories;

  ExploreResult({required this.books, required this.subCategories});
}

/// 章节正文结果。
class BookContentResult {
  /// 兼容字段：纯文本拼接（旧消费方可能仍读取）。新链路使用 [blocks]。
  final String content;

  /// 图文块列表：文本段与插图按原顺序共存，供阅读器图文混排。
  final List<NovelBlock> blocks;

  /// `ruleContent.title` 命中后的章节名（含 legado imgRegex 剥离）。
  /// null 表示未声明标题规则 / 未命中，调用方沿用目录章节名。
  final String? title;

  /// 音频源 `ruleContent.subContent` 产出的歌词（章节变量 `lyric`）。
  final String? lyric;

  final String? error;

  BookContentResult({
    this.content = '',
    this.blocks = const [],
    this.title,
    this.lyric,
    this.error,
  });
}

/// URL 条目（名称 + URL）。
class UrlEntry {
  final String name;
  final String url;

  UrlEntry({required this.name, required this.url});
}

/// 按筛选值展开「筛选驱动的分类页 URL 模板」。
///
/// 模板由源自行声明（如 `https://host/book/category/list/{list}/tags/{tags}`）：
/// - `{参数名}` 用 [vars] 里的同名值替换；
/// - 某个占位符取值为空（未选/选「全部」）时只省略**该占位符及其边界**：
///   路径段整段只有占位符（如 `/tags/{tags}`）时整段去掉，段内还有固定文本
///   （如 `list-{tag}`）时保留固定部分；query 只去掉该参数对，同段其它固定
///   参数（`&sort=new`）照常保留；
/// - 无占位符的段落原样保留（协议里的 `//` 由空段自然还原）。
///
/// 引擎不假设任何站点路径结构，站点差异全部下沉到源的 `filters.urlTemplate`。
/// 旧实现「任一段有占位符为空就整段丢弃」，会把段内的固定排序/分页/令牌参数
/// 一并丢掉（审计 N29-19）。
String applyFilterTemplate(String template, Map<String, String> vars) {
  final t = template.trim();
  if (t.isEmpty) return '';
  final hashIdx = t.indexOf('#');
  final fragment = hashIdx >= 0 ? t.substring(hashIdx) : '';
  final main = hashIdx >= 0 ? t.substring(0, hashIdx) : t;
  final qIdx = main.indexOf('?');
  final pathPart = qIdx >= 0 ? main.substring(0, qIdx) : main;
  final queryPart = qIdx >= 0 ? main.substring(qIdx + 1) : '';

  final path = _expandFilterPath(pathPart, vars);
  final query = _expandFilterQuery(queryPart, vars);
  final buf = StringBuffer(path);
  if (query.isNotEmpty) {
    buf
      ..write('?')
      ..write(query);
  }
  buf.write(fragment);
  return buf.toString();
}

final RegExp _filterPlaceholder = RegExp(r'\{(\w+)\}');

/// 路径段展开：空占位符连同相邻的 `-_.` 分隔符一起去掉，段空了才丢整段。
String _expandFilterPath(String path, Map<String, String> vars) {
  final out = <String>[];
  for (final seg in path.split('/')) {
    if (!seg.contains('{')) {
      out.add(seg);
      continue;
    }
    // 先处理带相邻分隔符的形态（`list-{tag}` / `{tag}.html`）。
    var filled = seg.replaceAllMapped(
        RegExp(r'([-_ .]?)\{(\w+)\}([-_ .]?)'), (m) {
      final value = vars[m.group(2)!] ?? '';
      if (value.isEmpty) return '';
      return '${m.group(1)}$value${m.group(3)}';
    });
    filled = filled.replaceAllMapped(_filterPlaceholder, (m) {
      return vars[m.group(1)!] ?? '';
    });
    if (filled.isEmpty) continue;
    out.add(filled);
  }
  return out.join('/');
}

/// query 展开：只去掉取值为空的那个参数对，固定参数与非空参数照常保留。
String _expandFilterQuery(String query, Map<String, String> vars) {
  if (query.isEmpty) return '';
  final out = <String>[];
  for (final pair in query.split('&')) {
    if (pair.isEmpty) continue;
    if (!pair.contains('{')) {
      out.add(pair);
      continue;
    }
    var keep = true;
    final filled = pair.replaceAllMapped(_filterPlaceholder, (m) {
      final value = vars[m.group(1)!] ?? '';
      if (value.isEmpty) keep = false;
      return value;
    });
    if (keep) out.add(filled);
  }
  return out.join('&');
}

/// 发现页 `infoMap` 的 Java `MutableMap` 兼容面（legado `InfoMap`）。
///
/// 脚本会调 `get/put/remove/containsKey/save`，也会用 `isEmpty/size/clear/
/// putAll/keySet/values/containsValue`。纯对象只有下标访问，缺方法会
/// TypeError 中断整个发现页脚本（分类全空）。方法以非枚举属性挂上，
/// `JSON.stringify(infoMap)` 仍只输出数据键（审计 L29-06）。
const String infoMapCompatJs =
    '  if (typeof infoMap !== "undefined" && infoMap && typeof infoMap === "object") {\n'
    '    var __def = function (n, f) {\n'
    '      try { Object.defineProperty(infoMap, n, {value: f,'
    ' enumerable: false, configurable: true, writable: true}); } catch (e) {}\n'
    '    };\n'
    // R70-02：legado 的 InfoMap 是 Kotlin MutableMap<String, String>，put/set/
    // putAll 的参数是非空 Java String。Rhino 1.8.1 调 `put(k, null/undefined)`
    // 时在重载解析阶段就抛 EvaluatorException（无法匹配 (string,null) 到
    // put(String,String)），Kotlin 字节码对 Java 传入的 null 也会做非空断言，
    // 绝不会把它写成 ""。这里同样抛 TypeError（脚本 try/catch 可捕获）。
    '    var __badArg = function (n, v) {\n'
    '      if (v === null || v === undefined) {\n'
    '        throw new TypeError("infoMap." + n + ": null/undefined is not allowed'
    ' (non-null Java String required)");\n'
    '      }\n'
    '    };\n'
    '    if (typeof infoMap.get !== "function") __def("get", function (k) {'
    ' var v = infoMap[String(k)]; return v == null ? null : v; });\n'
    '    if (typeof infoMap.put !== "function") __def("put", function (k, v) {'
    ' __badArg("put", k); __badArg("put", v);'
    ' var key = String(k); var prev = infoMap[key];'
    ' infoMap[key] = String(v);'
    ' return prev == null ? null : prev; });\n'
    '    if (typeof infoMap.set !== "function") __def("set", function (k, v) {'
    ' if (k && typeof k === "object") {'
    ' for (var kk0 in k) { __badArg("set", k[kk0]); }'
    ' var ks = Object.keys(infoMap);'
    ' for (var i = 0; i < ks.length; i++) { delete infoMap[ks[i]]; }'
    ' for (var kk in k) { infoMap[kk] = String(k[kk]); }'
    ' return null; }'
    ' return infoMap.put(k, v); });\n'
    '    if (typeof infoMap.remove !== "function") __def("remove", function (k) {'
    ' var key = String(k); var prev = infoMap[key]; delete infoMap[key];'
    ' return prev == null ? null : prev; });\n'
    '    if (typeof infoMap.containsKey !== "function")'
    ' __def("containsKey", function (k) {'
    ' return Object.prototype.hasOwnProperty.call(infoMap, String(k)); });\n'
    '    if (typeof infoMap.containsValue !== "function")'
    ' __def("containsValue", function (v) {'
    ' if (v === null || v === undefined) return false;'
    ' var t = String(v);'
    ' for (var k in infoMap) { if (String(infoMap[k]) === t) return true; }'
    ' return false; });\n'
    '    if (typeof infoMap.isEmpty !== "function") __def("isEmpty", function () {'
    ' return Object.keys(infoMap).length === 0; });\n'
    '    if (typeof infoMap.size !== "function") __def("size", function () {'
    ' return Object.keys(infoMap).length; });\n'
    '    if (typeof infoMap.clear !== "function") __def("clear", function () {'
    ' var ks = Object.keys(infoMap);'
    ' for (var i = 0; i < ks.length; i++) { delete infoMap[ks[i]]; } });\n'
    '    if (typeof infoMap.putAll !== "function") __def("putAll", function (m) {'
    ' if (m && typeof m === "object") {'
    ' for (var k in m) { __badArg("putAll", m[k]); }'
    ' for (var k in m) { infoMap[k] = String(m[k]); } } });\n'
    '    if (typeof infoMap.keySet !== "function") __def("keySet", function () {'
    ' return Object.keys(infoMap); });\n'
    '    if (typeof infoMap.values !== "function") __def("values", function () {'
    ' var out = []; for (var k in infoMap) { out.push(infoMap[k]); }'
    ' return out; });\n'
    '    if (typeof infoMap.save !== "function")'
    ' __def("save", function () { return null; });\n'
    '    if (typeof infoMap.saveNow !== "function")'
    ' __def("saveNow", function () { return null; });\n'
    // 下标写 `infoMap[k] = v` 在 legado 走 Map.put 桥（Rhino NativeJavaObject
    // 的 put 属性钩子），同样受 Kotlin 非空参数断言约束，null/undefined 会抛。
    // 普通对象静默存成 null 会被宿主快照成空串，这里用 Proxy 拦住。
    '    if (typeof Proxy === "function" && !infoMap.__syNullGuard) {\n'
    '      var __p = new Proxy(infoMap, { set: function (t, p, v) {\n'
    '        if (typeof p !== "symbol" && (v === null || v === undefined)) {\n'
    '          throw new TypeError("infoMap[" + String(p) + "]: null/undefined is not'
    ' allowed (non-null Java String required)");\n'
    '        }\n'
    '        t[p] = v; return true; } });\n'
    '      try { Object.defineProperty(__p, "__syNullGuard", {value: true,'
    ' enumerable: false, configurable: true, writable: false}); } catch (e) {}\n'
    '      infoMap = __p;\n'
    '    }\n'
    '  }\n';

/// 执行 exploreUrl 的 JS 片段，返回脚本原始结果（JSON 数组原样保留）。
///
/// 与 legado `evalJS(jsStr).toString()` 对齐：先取脚本自身的完成值
/// （末尾表达式的值），无值再退回 `result` 变量。脚本以字符串返回时
/// 原样使用（常见写法 `JSON.stringify(list)`），否则序列化为 JSON。
///
/// [baseUrl] 对应 legado `BaseSource.evalJS` 的 `baseUrl = getKey()` 绑定
/// （即书源 URL）。视频源的动态分类普遍写成
/// `baseUrl + '/api.php/provide/vod/?ac=list'`，缺失时整个脚本
/// ReferenceError、发现页零分类。
///
/// 返回脚本结果与错误（[value] 为空、[error] 非空表示脚本失败）——
/// 发现页据此把失败呈现为错误态，而不是静默的「无发现页」。
({String value, String? error}) _evalExploreJsRaw(
  String jsCode, {
  Map<String, String>? infoMap,
  String? baseUrl,
}) {
  final ctx = ShuyuanSourceContext.current;
  final jsEngine = JsEngine.forSource(ctx?.sourceId);
  try {
    // infoMap 的 Java MutableMap 方法由 [infoMapCompatJs] 统一挂载；脚本
    // 结束后快照回传宿主，让 save/put/下标写入像 legado 一样持久化。
    final wrapped = '(function () {\n'
        // legado 的发现页 eval 不绑定 result（BaseSource.evalJS 独立作用域）；
        // NexHub 的规则绑定是全局 var，会把上一次 URL/规则求值的 result
        // 泄露进来。局部声明遮蔽它：脚本读到 undefined，与 legado 一致，
        // 依赖 `hexDecode(result)` 抛错进入 catch 初始化的脚本才不会走偏。
        '  var result;\n'
        '  globalThis.__shuyuanInfoOut = "";\n'
        '$infoMapCompatJs'
        // R70-05：legado 的 evalJS 每次新建临时顶层作用域，未声明赋值
        // （`cnt = 0` 这类漏 var 的写法）随调用丢弃；池化 runtime 里它们会落
        // 到 globalThis 并泄漏给同源后续规则。eval 前快照全局自有属性，结束后
        // 清理本次新增项（`__`/`$` 前缀是引擎桥内部槽位，不能动）。direct
        // eval 里的 var/function 声明只进本 IIFE 函数作用域，不会进快照。
        '  var __g = globalThis;\n'
        '  var __before = Object.getOwnPropertyNames(__g);\n'
        '  var __v;\n'
        '  try {\n'
        '    __v = eval(${jsonEncode(_applyRhinoSyntaxCompat(jsCode))});\n'
        '  } finally {\n'
        '    var __after = Object.getOwnPropertyNames(__g);\n'
        '    for (var __i = 0; __i < __after.length; __i++) {\n'
        '      var __n = __after[__i];\n'
        '      if (__before.indexOf(__n) < 0 && __n.indexOf("__") !== 0'
        ' && __n.charAt(0) !== String.fromCharCode(36)) {\n'
        '        try { delete __g[__n]; } catch (e) {}\n'
        '      }\n'
        '    }\n'
        '  }\n'
        '  if (__v === undefined || __v === null) {\n'
        '    __v = (typeof result !== "undefined") ? result : "";\n'
        '  }\n'
        '  var __out = typeof __v === "string" ? __v : JSON.stringify(__v);\n'
        '  try { if (typeof infoMap !== "undefined" && infoMap)'
        ' globalThis.__shuyuanInfoOut = JSON.stringify(infoMap); } catch (e) {}\n'
        '  return __out;\n'
        '})()';
    final javaSeed = JsEngine.baseSourceVarSeed(ctx);
    final bindings = <String, dynamic>{
      // legado 的 baseUrl 恒有定义（书源 getKey()），未提供时绑定空串，
      // 让 `if (baseUrl)` 之类的脚本分支不因 ReferenceError 中断。
      'baseUrl': baseUrl ?? '',
      if (infoMap != null) 'infoMap': Map<String, String>.from(infoMap),
      // legado BaseSource.evalJS：java 绑为 BaseSource，java.put/get 落源变量
      //（v_ 命名空间，本实现 `__v:`）；审计 §127.3.1。
      '__javaVars': javaSeed,
    };
    // 求值前先记一条可定位的轨迹：发现页「什么都没有、日志也空」时，这条
    // 至少能说明脚本有没有跑到、以及引擎里 `source` / `java` 到底在不在。
    AppLog.instance.i('[书源发现] 分类脚本求值 长度=${jsCode.length} '
        '源=${ctx?.bookSourceUrl ?? ctx?.sourceId ?? '-'} '
        '引擎全局(source/java)=${_engineGlobalsProbe(jsEngine)}');
    // 求值前先把预置全局摆正：发现分类脚本多数第一句就是
    // `fqDiscovery(source, java, …)`，运行时里缺预置时会直接
    // ReferenceError: source is not defined（且上层只看到一行文本）。
    jsEngine.ensureGlobals();
    final outcome = jsEngine.evalChecked(wrapped, bindings: bindings);
    // 发现脚本里的 java.put/delete 等价 BaseSource.put/get（源变量持久层），
    // 求值后按变化回写 `__v:` 命名空间并持久化（审计 §127.3.1）。
    jsEngine.drainBaseSourceVars(ctx, javaSeed);
    final out = outcome.value.trim();
    AppLog.instance.i('[书源发现] 分类脚本结果 长度=${out.length} '
        '错误=${outcome.error ?? '无'} '
        '前缀=${out.length > 60 ? '${out.substring(0, 60).replaceAll(RegExp(r'\s+'), ' ')}…' : out.replaceAll(RegExp(r'\s+'), ' ')}');
    // 失败必须留下可定位的日志：发现页只显示一行 error，运行日志里再没有
    // 内容就完全没法排查（用户反馈「日志没有内容」）。这里记错误原文 + 脚本
    // 片段 + 引擎里 `source`/`java` 是否存在——后者能直接区分「脚本写错」
    // 与「预置脚本没注入」。
    var error = outcome.error;
    if (error != null) {
      final String env = _engineGlobalsProbe(jsEngine);
      final String head = jsCode.replaceAll(RegExp(r'\s+'), ' ').trim();
      AppLog.instance.e('[书源发现] 分类脚本失败: $error '
          '源=${ctx?.bookSourceUrl ?? ctx?.sourceId ?? '?'} '
          '引擎全局(source/java)=$env '
          '脚本=${head.length > 120 ? '${head.substring(0, 120)}…' : head}');
      // 同时把诊断塞进**界面可见的错误文案**：运行日志在某些环境里看不到
      // （用户反馈始终“没有内容”），错误面板上直接带上引擎状态与脚本片段，
      // 截图即可定位。
      error = '$error｜引擎 source/java=$env'
          '｜脚本=${head.length > 60 ? '${head.substring(0, 60)}…' : head}';
    }
    // 脚本失败时不回写 infoMap：半途中断的脚本没有完整的 toggle/select
    // 状态（legado 同样只在脚本正常结束后保存 InfoMap）。
    if (infoMap != null && outcome.error == null) {
      final snapshot = jsEngine.eval('globalThis.__shuyuanInfoOut || ""');
      if (snapshot.isNotEmpty) {
        try {
          final decoded = jsonDecode(snapshot);
          if (decoded is Map) {
            infoMap
              ..clear()
              ..addAll(<String, String>{
                for (final e in decoded.entries)
                  e.key.toString(): e.value?.toString() ?? '',
              });
          }
        } catch (_) {}
      }
    }
    return (value: out, error: error);
  } catch (e) {
    return (value: '', error: '$e');
  } finally {
    // 池化引擎按源复用（保留 __ajaxCache / 预置脚本）；无上下文时独立实例。
    if (ctx == null) jsEngine.dispose();
  }
}

/// 引擎全局探针（日志用）：返回 `source/java` 两个全局的 typeof 结果。
///
/// 发现页「没有内容且日志为空」时，这一条能直接区分「脚本自身报错」与
/// 「预置脚本没注入（source/java 缺失）」。
String _engineGlobalsProbe(JsEngine engine) {
  try {
    final v = engine.eval('typeof source + "/" + typeof java');
    return v.isEmpty ? '?' : v;
  } catch (_) {
    return '?';
  }
}

/// 兼容 legado Rhino 引擎接受、但标准 JS（QuickJS）拒绝的两种写法：
/// 1. 不带括号的箭头参数解构：`.map([a,b] => ...)` → `.map(([a,b]) => ...)`；
/// 2. 无分号 ASI：函数表达式 / 箭头赋值块 `}` 后换行接 `[`（数组字面量语
///    句）时按 Rhino 语义断句补 `;`——否则标准 JS 会把 `[` 解析成函数对象
///    的下标访问，得到 `undefined.map(...)`。
///
/// 字符串 / 模板文本 / 注释 / 正则字面量内的内容原样保留。
String _applyRhinoSyntaxCompat(String src) {
  if (!src.contains('[')) return src;
  final ranges = _protectedJsRanges(src);
  final bracePairs = _jsBracePairs(src, ranges);
  final out = StringBuffer();
  var i = 0;
  var r = 0;
  while (i < src.length) {
    while (r < ranges.length && ranges[r].$2 <= i) {
      r++;
    }
    if (r < ranges.length && i == ranges[r].$1) {
      out.write(src.substring(ranges[r].$1, ranges[r].$2));
      i = ranges[r].$2;
      continue;
    }
    if (src[i] == '[') {
      final end = _skipBalancedJs(src, i);
      if (end > i) {
        var j = end;
        while (j < src.length && _isJsSpace(src[j])) {
          j++;
        }
        if (j + 1 < src.length && src[j] == '=' && src[j + 1] == '>') {
          out.write('(');
          out.write(src.substring(i, end));
          out.write(')');
          i = end;
          continue;
        }
      }
    } else if (src[i] == '}') {
      final open = bracePairs[i];
      if (open != null && _isFunctionBodyBrace(src, open)) {
        var j = i + 1;
        var sawNewline = false;
        while (j < src.length && _isJsSpace(src[j])) {
          if (src[j] == '\n') sawNewline = true;
          j++;
        }
        if (sawNewline && j < src.length && src[j] == '[') {
          out.write('};');
          i++;
          continue;
        }
      }
    }
    out.write(src[i]);
    i++;
  }
  return out.toString();
}

/// 整段 `<useweb>HTML</useweb>` 发现页 → 单一 webview 分类项。
///
/// 源可把整个发现页声明成 HTML（此源「书城导航」布局返回 75KB），旧实现
/// 把 HTML 当 `名称::URL` 文本解析成一条巨型分类项，界面只显示 1 项且无错。
ExploreKind? _usewebKind(String raw) {
  final s = raw.trim();
  if (!s.toLowerCase().startsWith('<useweb>')) return null;
  return ExploreKind(title: '书城导航', type: 'useweb', url: s);
}

/// 代码区（跳过字符串/注释/正则）内的花括号配对：`}` 下标 → `{` 下标。
Map<int, int> _jsBracePairs(String src, List<(int, int)> ranges) {
  final pairs = <int, int>{};
  final stack = <int>[];
  var i = 0;
  var r = 0;
  while (i < src.length) {
    while (r < ranges.length && ranges[r].$2 <= i) {
      r++;
    }
    if (r < ranges.length && i == ranges[r].$1) {
      i = ranges[r].$2;
      continue;
    }
    if (src[i] == '{') {
      stack.add(i);
    } else if (src[i] == '}' && stack.isNotEmpty) {
      pairs[i] = stack.removeLast();
    }
    i++;
  }
  return pairs;
}

/// `{` 是否为函数体（箭头函数体或 `function(...) {`），用于 ASI 断句判断。
bool _isFunctionBodyBrace(String src, int openPos) {
  final from = openPos > 300 ? openPos - 300 : 0;
  final prefix = src.substring(from, openPos);
  if (RegExp(r'=>\s*$').hasMatch(prefix)) return true;
  return RegExp(r'function\b[^(){}]*\([^(){}]*\)\s*$').hasMatch(prefix);
}

bool _isJsSpace(String c) => c == ' ' || c == '\t' || c == '\r' || c == '\n';

/// 字符串 / 模板 / 注释 / 正则字面量的区间（左闭右开），供改写器跳过。
List<(int, int)> _protectedJsRanges(String src) {
  final ranges = <(int, int)>[];
  var i = 0;
  while (i < src.length) {
    final c = src[i];
    int? end;
    if (c == "'" || c == '"') {
      end = _skipQuotedJs(src, i);
    } else if (c == '`') {
      end = _skipTemplateJs(src, i);
    } else if (c == '/' && i + 1 < src.length && src[i + 1] == '/') {
      final nl = src.indexOf('\n', i);
      end = nl < 0 ? src.length : nl;
    } else if (c == '/' && i + 1 < src.length && src[i + 1] == '*') {
      final close = src.indexOf('*/', i + 2);
      end = close < 0 ? src.length : close + 2;
    } else if (c == '/' && _jsRegexAllowedAt(src, i)) {
      end = _skipRegexJs(src, i);
    }
    if (end != null && end > i) {
      ranges.add((i, end));
      i = end;
    } else {
      i++;
    }
  }
  return ranges;
}

int _skipQuotedJs(String src, int start) {
  final quote = src[start];
  var i = start + 1;
  while (i < src.length) {
    final c = src[i];
    if (c == '\\') {
      i += 2;
    } else if (c == quote) {
      return i + 1;
    } else {
      i++;
    }
  }
  return src.length;
}

int _skipTemplateJs(String src, int start) {
  var i = start + 1;
  while (i < src.length) {
    final c = src[i];
    if (c == '\\') {
      i += 2;
    } else if (c == '`') {
      return i + 1;
    } else if (c == r'$' && i + 1 < src.length && src[i + 1] == '{') {
      final end = _skipBalancedJs(src, i + 1);
      i = end > i ? end : i + 2;
    } else {
      i++;
    }
  }
  return src.length;
}

/// 跳过配对括号，返回闭括号后的下标（未闭合或参数非法时返回 -1）。
int _skipBalancedJs(String src, int openIndex) {
  const pairs = {'[': ']', '(': ')', '{': '}'};
  final open = src[openIndex];
  final close = pairs[open];
  if (close == null) return -1;
  var depth = 1;
  var i = openIndex + 1;
  while (i < src.length) {
    final c = src[i];
    if (c == "'" || c == '"') {
      i = _skipQuotedJs(src, i);
    } else if (c == '`') {
      i = _skipTemplateJs(src, i);
    } else if (c == '/' && i + 1 < src.length && src[i + 1] == '/') {
      final nl = src.indexOf('\n', i);
      i = nl < 0 ? src.length : nl;
    } else if (c == '/' && i + 1 < src.length && src[i + 1] == '*') {
      final end = src.indexOf('*/', i + 2);
      i = end < 0 ? src.length : end + 2;
    } else if (c == open) {
      depth++;
      i++;
    } else if (c == close) {
      depth--;
      i++;
      if (depth == 0) return i;
    } else {
      i++;
    }
  }
  return -1;
}

bool _jsRegexAllowedAt(String src, int slashIndex) {
  var k = slashIndex - 1;
  while (k >= 0 && _isJsSpace(src[k])) {
    k--;
  }
  if (k < 0) return true;
  final c = src[k];
  if ('=(:,;[!&|?{}+-*%<>~^'.contains(c)) return true;
  final isIdentChar = RegExp(r'[A-Za-z0-9_$]').hasMatch(c);
  if (!isIdentChar) return false;
  var w = k;
  while (w >= 0 && RegExp(r'[A-Za-z0-9_$]').hasMatch(src[w])) {
    w--;
  }
  const keywords = {
    'return', 'typeof', 'instanceof', 'in', 'of', 'new', 'delete', //
    'void', 'case', 'do', 'else', 'yield', 'await',
  };
  return keywords.contains(src.substring(w + 1, k + 1));
}

int _skipRegexJs(String src, int start) {
  var i = start + 1;
  var inClass = false;
  while (i < src.length) {
    final c = src[i];
    if (c == '\\') {
      i += 2;
    } else if (c == '[') {
      inClass = true;
      i++;
    } else if (c == ']') {
      inClass = false;
      i++;
    } else if (c == '/' && !inClass) {
      i++;
      while (i < src.length && RegExp(r'[a-zA-Z]').hasMatch(src[i])) {
        i++;
      }
      return i;
    } else if (c == '\n') {
      return i;
    } else {
      i++;
    }
  }
  return src.length;
}

/// 提取整串 exploreUrl 的 JS 体（`@js:` 前缀 / `<js>...</js>` 包裹）。
///
/// 前缀与标签按 legado 口径忽略大小写（`startsWith("@js:", true)` /
/// `startsWith("<js>", true)`），`@JS:` 同样按脚本执行。
String? _extractWholeJsBody(String s) {
  final lower = s.toLowerCase();
  if (lower.startsWith('@js:')) return s.substring(4);
  if (lower.startsWith('<js>')) {
    final end = lower.lastIndexOf('</js>');
    if (end > 4) return s.substring(4, end);
  }
  return null;
}

/// 解析 exploreUrl 为完整选项列表（legado BookSource.exploreKinds 等效）。
///
/// 支持形态：
/// - 整串 `@js:` / `<js>`：脚本返回 JSON 数组或 `名称::URL` 多行文本；
/// - JSON 数组：保留 type/action/chars/default/viewName/style 全部字段；
/// - 文本：`名称::URL` 以 `&&` / 换行分隔（可混入分段 JS）。
///
/// JS 求值时以 [infoMap] 作为全局绑定（toggle/select 当前值可参与 URL
/// 拼装），[baseUrl] 对齐 legado `BaseSource.evalJS` 的 `baseUrl` 绑定。
/// 脚本异常时经 [onScriptError] 上报首个错误（调用方在无分类时呈现为
/// 错误项，对齐 legado `exploreKinds()` 的可见 ERROR 项）。
/// JSON 声明非法时抛出 [FormatException]，由调用方展示为错误项。
List<ExploreKind> parseExploreKinds(
  String exploreUrl, {
  Map<String, String>? infoMap,
  String? baseUrl,
  void Function(String error)? onScriptError,
}) {
  var ruleStr = exploreUrl.trim();
  if (ruleStr.isEmpty) return const <ExploreKind>[];
  // 整段 HTML 直接传入（或由下方 <js> 求值得到）：识别为单一 webview 项。
  ExploreKind? webviewKind = _usewebKind(ruleStr);
  if (webviewKind != null) return <ExploreKind>[webviewKind];
  final jsBody = _extractWholeJsBody(ruleStr);
  if (jsBody != null) {
    final outcome =
        _evalExploreJsRaw(jsBody, infoMap: infoMap, baseUrl: baseUrl);
    if (outcome.error != null) {
      onScriptError?.call(outcome.error!);
      return const <ExploreKind>[];
    }
    final raw = outcome.value;
    if (raw.isEmpty || raw == '[]') return const <ExploreKind>[];
    ruleStr = raw.trim();
    webviewKind = _usewebKind(ruleStr);
    if (webviewKind != null) return <ExploreKind>[webviewKind];
  }
  // 对齐 legado `String?.isJsonArray()`：trim 后必须同时以 `[` 开头、以 `]`
  // 结尾才按 JSON 数组解析。只判开头会把 `[玄幻]::/xh` 这类文本发现声明
  // 送进 JSON 解码并整源报 ERROR（文本路径本可正常拆成分类，审计 R53-03）。
  if (ruleStr.startsWith('[') && ruleStr.endsWith(']')) {
    return _parseKindsJson(ruleStr);
  }
  final textKinds = _parseKindsText(ruleStr,
      infoMap: infoMap, baseUrl: baseUrl, onScriptError: onScriptError);
  // 安全网：只有 1 条且标题看着像一整段 HTML（源把发现页当 HTML 返回，
  // 但没有 `<useweb>` 前缀，或被按 `&&`/换行拆剩一段）——按页面渲染，
  // 别让用户看到一条几百字的「分类」。
  if (textKinds.length == 1) {
    final String t = textKinds.first.title;
    final String tl = t.toLowerCase();
    if (t.length > 200 &&
        (tl.contains('<html') || tl.contains('<!doctype') || tl.contains('<body'))) {
      return <ExploreKind>[
        ExploreKind(title: '书城导航', type: 'useweb', url: ruleStr),
      ];
    }
  }
  return textKinds;
}

List<ExploreKind> _parseKindsJson(String raw) {
  Object? decoded;
  try {
    decoded = jsonDecode(_repairJsonRawNewlines(raw));
  } catch (_) {
    // legado 用 GSON（宽松模式）解析 kinds JSON：单引号、裸键、尾逗号、
    // 注释均接受。语料中约 9% 的 JSON 发现页（含起点/晋江/刺猬猫）依赖
    // 该宽松度，严格解码会把整页分类变成错误项。
    try {
      decoded =
          jsonDecode(_repairJsonRawNewlines(AnalyzeUrl.repairJsonLenient(raw)));
    } catch (e) {
      throw FormatException('exploreUrl JSON 解析失败: $e');
    }
  }
  if (decoded is! List) {
    throw const FormatException('exploreUrl JSON 不是数组');
  }
  final kinds = <ExploreKind>[];
  for (final e in decoded) {
    if (e is! Map) {
      // R70-04：legado 用 GSON 反射解析 List<ExploreKind>——非对象元素（含 null）
      // 抛 JsonSyntaxException，整条被 exploreKinds 的 runCatching 捕获成 ERROR
      // 项；静默跳过会让「少了几条分类」看起来像正常结果。
      throw FormatException('exploreUrl JSON 元素不是对象: $e');
    }
    kinds.add(ExploreKind.fromJson(Map<String, dynamic>.from(e)));
  }
  return kinds;
}

List<ExploreKind> _parseKindsText(
  String raw, {
  Map<String, String>? infoMap,
  String? baseUrl,
  void Function(String error)? onScriptError,
}) {
  final kinds = <ExploreKind>[];
  for (final segment in raw.split(RegExp(r'&&|\n'))) {
    var trimmed = segment.trim();
    if (trimmed.isEmpty) continue;
    if ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
        (trimmed.startsWith("'") && trimmed.endsWith("'"))) {
      trimmed = trimmed.substring(1, trimmed.length - 1).trim();
    }
    if (trimmed.isEmpty) continue;

    final segJs = _extractWholeJsBody(trimmed);
    if (segJs != null) {
      final outcome =
          _evalExploreJsRaw(segJs, infoMap: infoMap, baseUrl: baseUrl);
      if (outcome.error != null) onScriptError?.call(outcome.error!);
      final segResult = outcome.value;
      if (segResult.isNotEmpty) {
        kinds.addAll(parseExploreKinds(segResult,
            infoMap: infoMap, baseUrl: baseUrl, onScriptError: onScriptError));
      }
      continue;
    }

    // R70-01：legado 文本分支 `kindCfg = kindStr.split("::")`，无 `::` 时
    // kindCfg 只有一段 → ExploreKind(title=整段文本, url=null)，落成无跳转的
    // 标题项；旧实现把整段同时当 title 与 url，会在点击时去打开一个不存在的
    // 地址。有 `::` 才拆出 url 并做后续去装饰清理。
    String name = trimmed;
    String? url;
    final colonColon = trimmed.indexOf('::');
    if (colonColon >= 0) {
      name = trimmed.substring(0, colonColon).trim();
      url = trimmed.substring(colonColon + 2).trim();
      final backtickMatch = RegExp(r'`([^`]+)`').firstMatch(url);
      if (backtickMatch != null) url = backtickMatch.group(1)!.trim();

      final quoteMatch = RegExp(r'''["']([^"']+)["']''').firstMatch(url);
      if (quoteMatch != null) {
        final extracted = quoteMatch.group(1)!.trim();
        if (extracted.startsWith('http') ||
            extracted.startsWith('/') ||
            extracted.contains('.')) {
          url = extracted;
        }
      }
      url = url.replaceAll(RegExp(r'[,;]+$'), '').trim();
    }
    final String? cleanUrl = (url == null || url.isEmpty) ? null : url;
    if (cleanUrl == null && name.isEmpty) continue;
    kinds.add(ExploreKind(
      title: name.isEmpty ? cleanUrl! : name,
      url: cleanUrl,
    ));
  }
  return kinds;
}

/// 修复 JSON 字符串里的裸换行（书源 JSON 常见：字符串值直接断行）。
String _repairJsonRawNewlines(String s) {
  final out = StringBuffer();
  var inString = false;
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (c == '"') {
      // 统计前缀反斜杠数：偶数为真实字符串边界，奇数为转义引号。
      var bs = 0;
      var j = i - 1;
      while (j >= 0 && s[j] == '\\') {
        bs++;
        j--;
      }
      if (bs.isEven) inString = !inString;
      out.write(c);
    } else if (inString && (c == '\n' || c == '\r')) {
      out.write(c == '\n' ? r'\n' : r'\r');
    } else {
      out.write(c);
    }
  }
  return out.toString();
}
