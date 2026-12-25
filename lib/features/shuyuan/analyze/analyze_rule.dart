/// 规则引擎门面：按规则模式（CSS/XPath/JSON/JS/正则）分派到对应解析器，
/// 支持 `##` 正则替换、`@put` 变量、`<js>`/`@js:` 内嵌脚本与 `&&/||/%%` 复合规则。
library;

import 'dart:convert';

import 'package:html/dom.dart';
import '../../../core/utils/app_log.dart';
import '../../../core/utils/utf16_sanitizer.dart';
import 'html4_entities.dart';
import 'source_rule.dart';
import 'analyze_jsoup.dart';
import 'analyze_xpath.dart';
import 'analyze_json.dart';
import 'analyze_regex.dart';
import 'regex_compat.dart';
import 'js_engine.dart';
import 'source_context.dart';
import '../model/xiaoshuo_book.dart';
import '../model/xiaoshuo_book_chapter.dart';

/// §186 R65-05：ctx 变量层的一次单键写入（表名 / 键 / 新值 / 写后是否存在）。
/// 用于在推测轮回滚到入口快照后重放 get op 解析产生的已提交 ctx 写入。
typedef _CtxWrite = ({
  String table,
  String key,
  String? value,
  bool existed,
});

class AnalyzeRule {
  XiaoshuoBook? book;
  XiaoshuoBookChapter? chapter;
  String? baseUrl;
  String? redirectUrl;
  String? nextChapterUrl;
  dynamic content;
  bool isJson = false;

  /// 对齐 legado AnalyzeRule.isRegex：列表规则以 `:` 开头（AllInOne 正则）
  /// 后，同一实例的后续规则默认按正则模式求值（`$N` 分组引用依赖此模式）。
  bool _isRegex = false;

  AnalyzeByJsoup? _analyzeByJsoup;
  AnalyzeByXPath? _analyzeByXPath;
  AnalyzeByJson? _analyzeByJson;
  JsEngine? _jsEngine;

  final Map<String, String> _variables = {};
  final Map<String, List<SourceRule>> _stringRuleCache = {};

  /// 元素 outerHtml 及长度缓存（按 Element 实例身份）。同一目录页几百章
  /// 共用同一个整页根与卷容器，避免逐章重复序列化百万字符整页 HTML
  /// （连续 20+ 条规则求值占满主线程曾触发系统强杀）。
  final Expando<String> _elementOuterHtml = Expando<String>();
  final Expando<int> _elementOuterHtmlLength = Expando<int>();

  String _cachedOuterHtml(Element e) => _elementOuterHtml[e] ??= e.outerHtml;

  int _cachedOuterHtmlLength(Element e) =>
      _elementOuterHtmlLength[e] ??= _cachedOuterHtml(e).length;

  /// 对齐 legado `AnalyzeRule(book, source, preUpdateJs = false, isFromBookInfo = false)`：
  /// JS 绑定里的 `fromBookInfo` 只由第四参 `isFromBookInfo` 决定；第三参
  /// `preUpdateJs` 是目录前置脚本标记（基准全仓不置 isFromBookInfo=true，
  /// 审计 §127.3.2/§128.3.3）。
  final bool fromBookInfo;

  /// 本次求值是否为目录 `preUpdateJs`（legado 第三构造参数）。
  final bool preUpdateJs;

  AnalyzeRule({
    this.book,
    this.chapter,
    this.fromBookInfo = false,
    this.preUpdateJs = false,
  }) {
    // legado 的规则变量表就是书对象的 variableMap（跨搜索/详情/目录/正文
    // 阶段共享）：以传入书为种子初始化，搜索阶段 `@put:{gid:...}` /
    // java.put 写入的变量，后续阶段 `@get:{gid}` / java.get 才读得到
    // （API 型源把 gid/nid 等签名参数写在搜索阶段，目录/正文 URL 依赖）。
    final bookVars = book?.variableMap;
    if (bookVars != null && bookVars.isNotEmpty) {
      _variables.addAll(bookVars);
    }
  }

  /// 本规则实例当前的变量表快照（`@put` / JS java.put 的写入）。
  /// 供各解析阶段结束后把变量回写暂存（跨阶段贯通）。
  ///
  /// 含书对象 `variableMap`：legado `put` 的落点是 `chapter ?: book ?:
  /// ruleData ?: source`，`@put` 默认写进书对象；回写点读此快照即可拿到
  /// 全部写入（含搜索/详情阶段的 `@put`），无需分别读取。
  Map<String, String> get variables => <String, String>{
        ..._variables,
        ...?book?.variableMap,
      };

  /// 设置待解析内容。
  ///
  /// legado `AnalyzeRule.setContent` 对 null 直接断言失败（内容为 null 的
  /// 规则链没有「空结果」语义，后续 getString 会在错误 DOM 上产出伪值）。
  /// 这里同步抛错，让缺 `init` 命中/空响应的调用方显式失败。
  AnalyzeRule setContent(dynamic newContent, [String? newBaseUrl]) {
    if (newContent == null) {
      throw ArgumentError.notNull('newContent');
    }
    content = newContent;
    if (newContent is! Node) {
      isJson = _isJsonString(newContent?.toString() ?? '');
    } else {
      isJson = false;
    }
    if (newBaseUrl != null) baseUrl = newBaseUrl;
    _analyzeByJsoup = null;
    _analyzeByXPath = null;
    _analyzeByJson = null;
    return this;
  }

  AnalyzeRule setBaseUrl(String? url) {
    if (url != null) baseUrl = url;
    return this;
  }

  /// legado `AnalyzeRule.setRedirectUrl`：`data:` 形态与非法 URL 都不覆盖
  /// 现有 redirectUrl（基准先用 `isDataUrl()` 短路，再用 `new URL(url)`
  /// 校验，失败打日志保留旧值；旧实现无条件赋值，`data:`/坏串会把上一次
  /// 有效基址冲掉，审计 §100.3.1）。
  static final RegExp _dataUriPattern =
      RegExp(r'^data:.*?;base64,', dotAll: true);

  /// `new URL(url)` 能接受的标准协议（Java 默认处理器；`data:` /
  /// `javascript:` / 自定义协议都会抛 MalformedURLException）。
  static const Set<String> _javaUrlProtocols = {
    'http', 'https', 'ftp', 'file', 'jar', 'mailto',
  };

  String? setRedirectUrl(String url) {
    if (_dataUriPattern.hasMatch(url)) return redirectUrl;
    final uri = Uri.tryParse(url);
    if (uri != null && _javaUrlProtocols.contains(uri.scheme)) {
      redirectUrl = url;
    }
    return redirectUrl;
  }

  AnalyzeRule setChapter(XiaoshuoBookChapter? ch) {
    chapter = ch;
    return this;
  }

  AnalyzeRule setNextChapterUrl(String? url) {
    nextChapterUrl = url;
    return this;
  }

  void put(String key, String? value) {
    // 对照 legado `AnalyzeRule.put`：`chapter?.putVariable ?: book?.putVariable
    // ?: ruleData?.putVariable ?: source?.put`——**没有** `title` 特殊分支。
    // 旧实现遇到 `@put:{title:...}` 会顺带改写章节标题，导致源用
    // title 作中间变量时章节名被覆盖（基准只写变量表）。
    // value 为 null 时是删除语义（legado `putVariable(key, null)` 移除键）。
    // 实例级表可能是构造期从书对象种下的副本，删除时一并清理，否则 `get`
    // 会在 chapter/book 都没命中后回落到这份陈旧种子。
    if (value == null) _variables.remove(key);
    final ch = chapter;
    if (ch != null) {
      ch.putVariable(key, value);
      return;
    }
    // 有书对象时写书（legado 搜索阶段即写 SearchBook.variableMap）：
    // 变量随条目走，不再落实例级表跨条目串扰。
    final b = book;
    if (b != null) {
      b.putVariable(key, value);
      return;
    }
    if (value == null) {
      _variables.remove(key);
    } else {
      _variables[key] = value;
    }
    // legado 链尾 `source?.put(key, value)`：没有 chapter/book 实体时
    // `@put` 落到**源级**变量表（BaseSource 的 `v_` 命名空间）。旧实现只写
    // 实例级 `_variables`，URL/列表阶段是两个 AnalyzeRule 实例，前一阶段
    // `@put` 的变量在下一阶段直接消失（API 型源的 gid/sign 断链）。
    final ctx = ShuyuanSourceContext.current;
    if (ctx != null) {
      if (value == null) {
        if (ctx.sourceVars.remove(key) != null) ctx.markSourceVarsDirty();
      } else if (ctx.sourceVars[key] != value) {
        ctx.sourceVars[key] = value;
        ctx.markSourceVarsDirty();
      }
    }
  }

  String get(String key) {
    switch (key) {
      case 'bookName':
        if (book != null) return book!.name;
        break;
      case 'title':
        if (chapter != null) return chapter!.title;
        break;
    }
    // legado AnalyzeRule.get：chapter → book → ruleData → source，空值不
    // 短路（`takeIf { it.isNotEmpty() }`），源级变量也能被 `@get` 读到。
    String nonEmpty(String? v) => (v != null && v.isNotEmpty) ? v : '';
    final fromChapter = nonEmpty(chapter?.getVariable(key));
    if (fromChapter.isNotEmpty) return fromChapter;
    final fromBook = nonEmpty(book?.getVariable(key));
    if (fromBook.isNotEmpty) return fromBook;
    final local = nonEmpty(_variables[key]);
    if (local.isNotEmpty) return local;
    final sourceVars = ShuyuanSourceContext.current?.sourceVars;
    // legado 链尾是 source.get(key)（BaseSource 的 v_ 命名空间 =
    // 本实现的 `__v:` 前缀，source.put 写入处）；无前缀的源变量是
    // NexHub 扩展通道，作为最后兜底保留。
    final fromSourcePut = nonEmpty(sourceVars?['__v:$key']);
    if (fromSourcePut.isNotEmpty) return fromSourcePut;
    return nonEmpty(sourceVars?[key]);
  }

  /// [keepDuplicate] = true 时属性提取保留重复值（段号/赞数这类按序号与
  /// 条目对齐的字段必须保留；默认 false 对齐 legado 的去重语义）。
  /// [mContent] 对齐 legado `getStringList(rule, mContent, isUrl)`：指定
  /// 本次求值的根内容，缺省用实例 content。
  List<String> getStringList(String? ruleStr,
      {bool isUrl = false, bool keepDuplicate = false, dynamic mContent}) {
    if (ruleStr == null || ruleStr.isEmpty) return [];
    final ruleList = _splitSourceRuleCache(ruleStr);
    return _getStringListFromRules(ruleList,
        isUrl: isUrl, keepDuplicate: keepDuplicate, mContent: mContent);
  }

  String getString(String? ruleStr, {bool unescape = true, bool isUrl = false, dynamic mContent}) {
    if (ruleStr == null || ruleStr.isEmpty) return '';
    final ruleList = _splitSourceRuleCache(ruleStr);
    return _getStringFromRules(ruleList, unescape: unescape, isUrl: isUrl, mContent: mContent);
  }

  String getStringFromRules(List<dynamic> ruleList, {bool unescape = true, bool isUrl = false, dynamic mContent}) {
    if (ruleList.isEmpty) return '';
    final sourceRules = ruleList.whereType<SourceRule>().toList();
    return _getStringFromRules(sourceRules, unescape: unescape, isUrl: isUrl, mContent: mContent);
  }

  List<String> getStringListFromRules(List<dynamic> ruleList,
      {bool isUrl = false, dynamic mContent}) {
    if (ruleList.isEmpty) return [];
    final sourceRules = ruleList.whereType<SourceRule>().toList();
    return _getStringListFromRules(sourceRules, isUrl: isUrl, mContent: mContent);
  }

  List<dynamic> getElements(String ruleStr) {
    if (ruleStr.isEmpty) return [];
    final ruleList = splitSourceRule(ruleStr, allInOne: true);
    return _getElementsFromRules(ruleList);
  }

  dynamic getElement(String ruleStr) {
    if (ruleStr.isEmpty) return null;
    var result = content;
    final ruleList = splitSourceRule(ruleStr, allInOne: true);
    if (result != null && ruleList.isNotEmpty) {
      for (final sourceRule in ruleList) {
        _putAll(sourceRule.putMap);
        // legado `AnalyzeRule.getElement`：put → makeUpRule → `result ?: continue`
        // → 模式分派 → replacement。makeUpRule 在 null 判断**之前**执行（参数
        // 里的 @get/JS 副作用即使前段结果为 null 也要发生）；展开为空仍进入
        // 分派；replacement 对 null 结果按 `toString()` 口径处理。
        final st = _makeUpRule(sourceRule, result);
        if (result == null) continue;
        result = _executeRuleElements(result, sourceRule,
            single: true, prepared: st);
        if (st.replaceRegex.isNotEmpty) {
          result = _replaceRegex(result?.toString() ?? 'null', st);
        }
      }
    }
    return result;
  }

  List<SourceRule> _splitSourceRuleCache(String ruleStr) {
    return _stringRuleCache.putIfAbsent(ruleStr, () => splitSourceRule(ruleStr));
  }

  List<SourceRule> splitSourceRule(String? ruleStr, {bool allInOne = false}) {
    if (ruleStr == null || ruleStr.isEmpty) return [];
    final ruleList = <SourceRule>[];
    Mode mMode = Mode.defaultMode;
    var start = 0;

    if (allInOne && ruleStr.startsWith(':')) {
      // legado：仅首字符为 `:` 时为 AllInOne 正则（`:` 与伪类选择器冲突，
      // 只用于列表规则）；一旦进入正则模式，本实例后续规则沿用。
      mMode = Mode.regex;
      _isRegex = true;
      start = 1;
    } else if (_isRegex) {
      mMode = Mode.regex;
    }

    // 不再预分割 &&，让 AnalyzeByJsoup 内部处理 &&/||/%%
    final trimmed = ruleStr.substring(start).trim();
    if (trimmed.isEmpty) return [];

    // 处理 JS 模式
    final jsPattern = RegExp(r'<js>([\w\W]*?)</js>|@js:([\w\W]*)', caseSensitive: false);
    final matches = jsPattern.allMatches(trimmed).toList();

    var segStart = 0;
    for (final match in matches) {
      if (match.start > segStart) {
        final tmp = trimmed.substring(segStart, match.start).trim();
        if (tmp.isNotEmpty) {
          ruleList.add(SourceRule(tmp, mMode, isJson));
        }
      }
      final rawJs = match.group(2) ?? match.group(1) ?? '';
      // legado（审计 R3）：`@js:代码##match##replace###` 整段是**单个**
      // Mode.Js 规则——尾部的 `@get:{}`/`{{}}` 参数在本段 makeUpRule 阶段
      // （以前段结果为上下文）展开后拼回整串，再拆 `##` 分出替换尾；JS
      // 只对 `##` 前的脚本体求值，替换正则作用于 JS 输出。这里不再提前
      // 切尾，求值阶段与结果归属由 makeUp 对齐。
      // 唯一保留的社区特例：`@js:` 紧跟 `##`（空脚本体）——legado 里空
      // JS 段整段产出 null，社区源高频写法是「对前段结果直接做正则替
      // 换」，按超集保留为一条替换尾规则。
      var jsContent = rawJs;
      var tail = '';
      if (match.group(2) != null) {
        final idx = rawJs.indexOf('##');
        if (idx >= 0) {
          tail = rawJs.substring(idx);
          jsContent = rawJs.substring(0, idx);
        }
      }
      if (jsContent.trim().isEmpty && tail.isNotEmpty) {
        ruleList.add(SourceRule(tail, mMode, isJson));
      } else {
        ruleList.add(SourceRule(rawJs, Mode.js, isJson));
      }
      segStart = match.end;
    }

    // 处理后台 WebView JS（`@webjs:`）：legado 在 JS 扫描后再扫一遍，
    // 两轮共用同一个起点，末尾残余只补一次。
    final webJsPattern = RegExp(r'@webjs:([\w\W]{5,})', caseSensitive: false);
    for (final match in webJsPattern.allMatches(trimmed)) {
      if (match.start < segStart) continue;
      if (match.start > segStart) {
        final tmp = trimmed.substring(segStart, match.start).trim();
        if (tmp.isNotEmpty) {
          ruleList.add(SourceRule(tmp, mMode, isJson));
        }
      }
      ruleList.add(SourceRule(match.group(1)!, Mode.webJs, isJson));
      segStart = match.end;
    }

    if (trimmed.length > segStart) {
      final tmp = trimmed.substring(segStart).trim();
      if (tmp.isNotEmpty) {
        ruleList.add(SourceRule(tmp, mMode, isJson));
      }
    }

    return ruleList;
  }

  String _getStringFromRules(List<SourceRule> ruleList, {bool unescape = true, bool isUrl = false, dynamic mContent}) {
    if (ruleList.isEmpty) return '';
    var result = mContent ?? content;
    if (result != null && ruleList.isNotEmpty) {
      if (result is Map) {
        // legado NativeObject 快捷路径（AnalyzeRule.getString）：内容是对象
        // （JS 列表条目/JSON 字段）时**只执行第一条规则**——`字段@js:...`
        // 写在对象上时基准不会把后续段继续作用在对象上；LinkedTreeMap 的
        // 「只按首段键取」在 Dart 侧同样由 Map 分支覆盖。
        final sourceRule = ruleList.first;
        _putAll(sourceRule.putMap);
        final st = _makeUpRule(sourceRule, result);
        dynamic nativeResult = st.templateMode
            ? st.rule
            : _executeRule(result, sourceRule.mode, st.rule, isUrl: isUrl);
        if (nativeResult != null && st.replaceRegex.isNotEmpty) {
          nativeResult = _replaceRegex(nativeResult.toString(), st);
        }
        result = nativeResult;
      } else {
        for (final sourceRule in ruleList) {
          _putAll(sourceRule.putMap);
          final st = _makeUpRule(sourceRule, result);
          if (result == null) continue;
          if (st.rule.isNotEmpty || st.replaceRegex.isEmpty) {
            if (st.templateMode) {
              // 模板模式：内嵌表达式替换后的整串即结果。
              result = st.rule;
            } else {
              result = _executeRule(result, sourceRule.mode, st.rule, isUrl: isUrl);
            }
          }
          if (result != null && st.replaceRegex.isNotEmpty) {
            result = _replaceRegex(result.toString(), st);
          }
        }
      }
    }
    result ??= '';
    var resultStr = result.toString();
    if (unescape && resultStr.contains('&')) {
      resultStr = _unescapeHtml(resultStr);
    }
    // 上游拼接（JS 截断 emoji）与 HTML 实体反转义（`&#xD83D;`）都可能留下
    // 孤立代理项，进入 Flutter Text 会抛 `string is not well-formed UTF-16`。
    resultStr = Utf16Sanitizer.sanitize(resultStr);
    if (isUrl) {
      if (resultStr.trim().isEmpty) {
        return baseUrl ?? '';
      }
      return Utf16Sanitizer.sanitize(_getAbsoluteUrl(resultStr));
    }
    return resultStr;
  }

  List<String> _getStringListFromRules(List<SourceRule> ruleList,
      {bool isUrl = false, bool keepDuplicate = false, dynamic mContent}) {
    if (ruleList.isEmpty) return [];
    // legado：`val content = mContent ?: this.content`。
    var result = mContent ?? content;
    if (result != null) {
      if (result is Map) {
        // legado NativeObject 快捷路径（AnalyzeRule.getStringList）：只执行
        // 第一条规则，按 mode 分派后立即进入列表归一。
        final sourceRule = ruleList.first;
        _putAll(sourceRule.putMap);
        final st = _makeUpRule(sourceRule, result);
        // 对照 legado `getStringList` 的 NativeObject 快捷路径：**没有**
        // `rule.isNotEmpty` 守卫（该守卫只在通用 else 分支）。空选择器头
        // （如 `##regex##`）在基准里走 `result[""]` 得 null，旧实现在这里
        // 直接跳过解析器、把整个 Map `toString()` 下去产出伪结果
        //。
        if (st.templateMode) {
          result = st.rule;
        } else if (sourceRule.mode == Mode.js && st.rule.isNotEmpty) {
          final js = _evalJs(st.rule, result, structured: true);
          if (js is List) {
            // 基准 `as? List<String>`：数组项逐项转字符串但**不过空串**
            //（空项占位可能与后续按索引对齐的字段相关）。
            result = js.map((e) => e == null ? '' : e.toString()).toList();
          } else {
            result = js ?? '';
          }
        } else if (sourceRule.mode == Mode.webJs && st.rule.isNotEmpty) {
          final raw = _evalWebJs(st.rule, result);
          result = _parseWebJsStringList(raw) ?? raw;
        } else {
          result = _executeRule(result, sourceRule.mode, st.rule,
              isUrl: isUrl, single: false, keepDuplicate: keepDuplicate);
        }
        if (result != null && st.replaceRegex.isNotEmpty) {
          if (result is List) {
            result = result.map((o) => _replaceRegex(o.toString(), st)).toList();
          } else {
            result = _replaceRegex(result.toString(), st);
          }
        }
      } else {
        for (final sourceRule in ruleList) {
          _putAll(sourceRule.putMap);
          final st = _makeUpRule(sourceRule, result);
          if (result == null) continue;
          // 同 Map 快捷路径：空规则段不执行解析器。
          if (st.rule.isNotEmpty) {
            if (st.templateMode) {
              result = st.rule;
            } else if (sourceRule.mode == Mode.js && st.rule.isNotEmpty) {
              // legado evalJS 列表语境：JS 直接返回数组时逐个条目作为列表项
              //（nextTocUrl 常见写法 `let list = [...]; list`）。空数组必须
              // 产出空列表——字符串化成 "[]" 会被绝对化成假分页地址并多抓
              // 一次 404 页面。数组项不过空串（与基准 `as? List<String>` 同）。
              final js = _evalJs(st.rule, result, structured: true);
              if (js is List) {
                result = js.map((e) => e == null ? '' : e.toString()).toList();
              } else {
                result = js ?? '';
              }
            } else if (sourceRule.mode == Mode.webJs && st.rule.isNotEmpty) {
              // legado getStringList：WebJs 结果先按 JSON 字符串数组解析，
              // 解析失败按原串（后续再按换行切分）。
              final raw = _evalWebJs(st.rule, result);
              result = _parseWebJsStringList(raw) ?? raw;
            } else {
              result = _executeRule(result, sourceRule.mode, st.rule,
                  isUrl: isUrl, single: false, keepDuplicate: keepDuplicate);
            }
          }
          if (result != null && st.replaceRegex.isNotEmpty) {
            if (result is List) {
              result = result.map((o) => _replaceRegex(o.toString(), st)).toList();
            } else {
              result = _replaceRegex(result.toString(), st);
            }
          }
        }
      }
    }
    if (result == null) return [];
    List<String> out;
    if (result is String) {
      // legado getStringList：按换行拆分但保留空串项（调用方按索引对齐时
      // 依赖占位空行；isUrl 分支另行过滤空项）。
      out = result.split('\n');
    } else if (result is List) {
      out = result.map((e) => e.toString()).toList();
    } else {
      out = [result.toString()];
    }
    // 逐项净化：任何一项带孤立代理项都会在 UI 渲染时崩溃。
    out = Utf16Sanitizer.sanitizeList(out);
    if (isUrl) {
      // legado AnalyzeRule.getStringList(isUrl)：先绝对化、再按绝对化结果
      // 过滤空项并保序去重；`javascript:` 绝对化后得到空串必须丢弃（旧实现
      // 先按原始串过滤再绝对化，把空串收进结果，下载/脚本列表里出现空地址，
      // 审计 §107.3.1）。`keepDuplicate`（段评按序号对齐的列）跳过按 URL
      // 去重，否则重复头像被压缩导致各列错位（审计 §128.3.4）。
      final seen = <String>{};
      final urls = <String>[];
      for (final u in out) {
        if (u.trim().isEmpty) continue;
        final resolvedUrl = _getAbsoluteUrl(u);
        if (resolvedUrl.isNotEmpty &&
            (keepDuplicate || seen.add(resolvedUrl))) {
          urls.add(resolvedUrl);
        }
      }
      out = urls;
    }
    return out;
  }

  List<dynamic> _getElementsFromRules(List<SourceRule> ruleList) {
    if (ruleList.isEmpty) return [];
    var result = content;

    for (final sourceRule in ruleList) {
      _putAll(sourceRule.putMap);
      // legado getElements：put → `result ?: continue` → 分派。null 之后不再
      // 调用解析器（旧顺序先分派再判 null，会对 null 内容再跑一次规则）。
      if (result == null) continue;
      // 不执行 makeUpRule：列表规则按原始文本进入各模式解析（`$N`/`{{}}`
      // 展开只在 getString/getElement 路径发生）。
      result = _executeRuleElements(result, sourceRule, makeUp: false);
    }

    if (result == null) return [];
    if (result is List) return result;
    // legado 此处 `it as List<Any>` 会抛类型异常。保留容错（不把整条源
    // 打成失效）但不再静默：记录规则与结果类型，便于定位返回非列表的脚本。
    AppLog.instance.w(
        '[书源规则] getElements 结果非列表：${result.runtimeType} '
        'rule=${ruleList.map((r) => r.rule).join(' && ')}');
    return [];
  }

  dynamic _executeRule(dynamic result, Mode mode, String rule,
      {bool isUrl = false, bool single = true, bool keepDuplicate = false}) {
    switch (mode) {
      case Mode.js:
        // 基准只在 `rule.isBlank() && replaceRegex 非空` 时跳过求值（由调用方
        // 判定）；纯空白脚本仍会求值并以 undefined 收敛空串。这里只拦真正
        // 的空串，空白段交给 JS（`' '` 求值即 undefined）。
        if (rule.isEmpty) return result;
        return _evalJs(rule, result);
      case Mode.webJs:
        if (rule.isEmpty) return result;
        return _evalWebJs(rule, result);
      case Mode.regex:
        return rule;
      case Mode.json:
        final analyzer = _getJsonAnalyzer(result);
        // 列表语境直接取解析器的 getStringList（legado AnalyzeRule：
        // `Mode.Json -> getAnalyzeByJSonPath(result).getStringList(rule)`）；
        // 旧实现走单值 getString 再被外层 split('\n')，空命中得到 ['']、
        // 单项内换行还会被拆成多项（审计 §104.3.2）。
        return single ? analyzer.getString(rule) : analyzer.getStringList(rule);
      case Mode.xpath:
        final analyzer = _getXPathAnalyzer(result);
        return single ? analyzer.getString(rule) : analyzer.getStringList(rule);
      case Mode.defaultMode:
        // legado AnalyzeRule 对 NativeObject/LinkedTreeMap 内容按「字段名
        // 直读」：JS 列表规则返回对象数组时，chapterName `text` /
        // chapterUrl `href` 等默认模式规则读的是对象字段，而非 CSS。
        // 页面体不是 JSON（HTML 上由脚本组装对象）时规则按默认模式切分，
        // 若落到 CSS 引擎会恒空 → 整页 0 章。`@` 开头的属性/方法写法在
        // 对象上无意义（legado 同样取不到），保持空串。
        if (result is Map) {
          final key = rule.trim();
          if (key.isEmpty || key.startsWith('@')) return null;
          // 基准 AnalyzeRule.stringify 的 NativeObject / LinkedTreeMap 分支：
          // `result[rule]?.toString()`。缺键与显式 null 都是 null——调用方
          // 据此跳过 `##` 替换（`replaceRegex` 只作用于非空结果）并回落空串，
          // getStringList 得到空列表（审计 R37-01）。嵌套 Map/List 仍按紧凑
          // JSON 文本化，是相对基准 Rhino/Java `toString` 的有意增强。
          // 列表语境（getStringList 的 Map 快捷路径 / 通用循环）保留数组字段
          // 的列表形态：基准 Default 分支字段直读得到 JS 数组后，`##` 替换
          // 逐项执行、结果不再按换行二次拆分（§105.5 残余）。
          if (!single) {
            return _getJsonAnalyzer(result).getStringListFieldValue(key);
          }
          return _getJsonAnalyzer(result).getStringOrNull(key);
        }
        final analyzer = _getJsoupAnalyzer(result);
        if (isUrl) {
          // legado getStringList 的 Default 分支走 getStringList（全部命中）；
          // 单值 getString 走 getString0（首个），避免多值按换行拼成假 URL。
          return single
              ? analyzer.getString0(rule)
              : analyzer.getStringList(rule, dedupe: !keepDuplicate);
        }
        if (!single) {
          // legado getStringList 的 Default 分支直接调
          // `getAnalyzeByJsoup(result).getStringList(rule)`：空命中就是空
          // 列表、单项内的换行不会被二次拆开（审计 §104.3.2）。旧实现
          // 「getString 拼回 + 外层 split('\n')」两种形态都会走样。
          return analyzer.getStringList(rule, dedupe: !keepDuplicate);
        }
        return analyzer.getString(rule);
    }
  }

  dynamic _executeRuleElements(
      dynamic result, SourceRule sourceRule,
      {bool single = false, bool makeUp = true, _RuleState? prepared}) {
    final st = prepared ??
        (makeUp
            ? _makeUpRule(sourceRule, result)
            : _RuleState(
                sourceRule.rule,
                sourceRule.replaceRegex,
                sourceRule.replacement,
                sourceRule.replaceFirst,
                sourceRule.templateMode,
              ));
    final rule = st.rule;

    switch (sourceRule.mode) {
      case Mode.js:
        // 空脚本体透传（`规则@js:` 等），非空才做结构化求值。
        if (rule.isEmpty) return result;
        // 目录/列表类 JS 规则常返回对象数组（如按卷组装 {name,url,volume}）。
        // 字符串结果无法还原对象，须走结构化求值（JSON 回传）。
        final jsResult = _evalJs(rule, result, structured: true);
        // legado getElement（single）：JS 完成值原样返回——init 规则返回
        // `JSON.stringify(...)` 文本时必须保留该文本（截断成空列表会让
        // 后续字段规则在 `[]` 上求值，整本详情解析全空）。
        if (single) return jsResult;
        // legado getElements：JS 段结果原样交给下一段规则。`<js>…</js>` 后
        // 跟 JSONPath 的组合规则（API 型目录源）依赖 JS 返回的 JSON 字符串
        // 透传；仅返回列表时直接作为元素集合。此前非 List 一律丢成空，
        // 组合规则恒 0 元素 → 目录整页为空。
        if (jsResult is List) return jsResult;
        if (jsResult is String) return jsResult;
        return [];
      case Mode.webJs:
        // legado getElement：结果按 JSON 对象解析；getElements：按 JSON
        // 对象数组解析。解析失败分别得到 null / 空列表。
        if (rule.trim().isEmpty) return result;
        final raw = _evalWebJs(rule, result);
        if (single) return _parseWebJsElement(raw);
        return _parseWebJsElements(raw) ?? const [];
      case Mode.regex:
        // legado `AnalyzeByRegex.getElement(result.toString(), ...)`：正则段
        // 前一段是 `@js:`/JSONPath 时结果可能是数字/Map/列表，基准先统一
        // 成文本再匹配。旧实现只认 String，其余直接放弃，整条字段为空。
        if (result == null) return single ? null : [];
        final regexText = result is String
            ? result
            // jsoup Element 的 Java `toString()` 是 outerHtml。
            : (result is Element ? result.outerHtml : result.toString());
        // legado AnalyzeByRegex.getElements：每次命中产出「整串+全部分组」
        // 的分组数组，供 chapterName/chapterUrl 的 `$N` 规则取值。
        if (single) return AnalyzeByRegex.getElement(regexText, rule);
        return AnalyzeByRegex.getElements(regexText, rule);
      case Mode.json:
        final analyzer = _getJsonAnalyzer(result);
        // single（getElement/init 规则）：返回对象本身；列表规则返回元素数组。
        return single ? analyzer.getObject(rule) : analyzer.getList(rule);
      case Mode.xpath:
        final analyzer = _getXPathAnalyzer(result);
        return analyzer.getElements(rule);
      case Mode.defaultMode:
        final analyzer = _getJsoupAnalyzer(result);
        return analyzer.getElements(rule);
    }
  }

  AnalyzeByJsoup _getJsoupAnalyzer(dynamic content) {
    if (_analyzeByJsoup == null || _analyzeByJsoup!.content != content) {
      _analyzeByJsoup = AnalyzeByJsoup(content);
    }
    // 每个阶段重新写一遍：同一份 content 可能在不同请求地址下复用，
    // `@abs:` 取值必须按当前阶段的基址解析。
    _analyzeByJsoup!.baseUrl = baseUrl;
    return _analyzeByJsoup!;
  }

  AnalyzeByXPath _getXPathAnalyzer(dynamic content) {
    if (_analyzeByXPath == null || _analyzeByXPath!.content != content) {
      _analyzeByXPath = AnalyzeByXPath(content);
    }
    return _analyzeByXPath!;
  }

  AnalyzeByJson _getJsonAnalyzer(dynamic content) {
    if (_analyzeByJson == null || _analyzeByJson!.content != content) {
      _analyzeByJson = AnalyzeByJson(content);
    }
    return _analyzeByJson!;
  }

  /// element/元素列表 → 沙箱里的 jsoup 风格对象绑定（legado 的 `src`/`result`
  /// 就是 jsoup Element 实体，脚本可调 `.text()/.html()/.select()/.attr()`）。
  /// 其余内容（字符串/Map/JSON 列表）返回 null，维持既有序列化口径。
  dynamic _jsElementBinding(dynamic value) {
    if (value is Element) {
      return RawJs(
          '__javaElements(${_elementsJsLiteral(<dynamic>[value])}).first()');
    }
    if (value is List &&
        value.isNotEmpty &&
        value.every((e) => e is Element)) {
      return RawJs('__javaElements(${_elementsJsLiteral(value)})');
    }
    return null;
  }

  dynamic _evalJs(String jsStr, dynamic result,
      {Map<String, dynamic>? extraBindings,
      bool structured = false,
      bool baseSourceJava = false}) {
    // 定位「规则求值」面包屑没有出现时的卡点：_evalJs 入口先落一条，
    // 若某条规则只有「准备」没有「规则求值」，卡点就在 bindings 构建/
    // 引擎获取阶段（纯 Dart）；两者都有但无「完成」，则卡在 QuickJS。
    // 过滤短脚本，控制日志量（98/58/149/213 等业务规则均 >= 40）。
    if (jsStr.length >= 40) {
      final preview = jsStr.replaceAll(RegExp(r'\s+'), ' ').trim();
      AppLog.instance.i('[书源JS] _evalJs 开始 长度=${jsStr.length} 结构化=$structured '
          '片段=${preview.length > 60 ? '${preview.substring(0, 60)}…' : preview}');
    }
    // §185 R64-02：外层 `_evalJsWithRuleBridge` 解析 java 规则 op 时可能
    // 再次进入 `_evalJs`（`java.getString('@js:…')`、`getHeaderMap` 等）。
    // 嵌套求值读外层实时状态，且不得把外层的待回写种子清掉。
    final nested = _jsReplayDepth > 0;
    try {
      // 按源复用引擎：同一书源的列表/详情/目录/正文共用一套运行时与
      // jsLib 全局，避免逐章重建 QuickJS。无活动上下文（如离线单测）
      // 时退化为独立实例。
      _jsEngine ??= JsEngine.forSource(
          ShuyuanSourceContext.current?.sourceId);
      final activeCtx = ShuyuanSourceContext.current;
      final target = book;
      // 书变量层同步：JS `book.getVariable` 读的是 ctx.bookVars 种子；
      // 与 Dart 书对象 variableMap 保持一致（覆盖换书残留）。
      // §185 R64-02：嵌套求值时 ctx 里已有外层尚未回写的写入，不能清空重播。
      if (!nested && activeCtx != null && target != null) {
        activeCtx.bookVars
          ..clear()
          ..addAll(target.variableMap);
        // 书级大变量（legado putBigVariable）单独一层：≥10000 字符的值只在
        // 这里，`book.getVariable` 读不到就退到这一层（审计 M29-01）。
        activeCtx.bookBigVars
          ..clear()
          ..addAll(target.bigVariableMap);
        activeCtx.bookBigVarsDeleted.clear();
      }
      // 种子顺序对齐 legado get 链：源变量 < 规则层变量 < 书变量 < 章节变量
      //（book 是 `@put` 的实际写入实体，新鲜值必须压过构造期快照 `_variables`；
      // 旧顺序把陈旧快照放在 book 之后，反向覆盖 URL/loginCheck 刚写入的新值，
      // 审计 §119.3.1）。
      // baseSourceJava：legado `BaseSource.evalJS` 的 bindings 把 `java`
      // 绑成源本身（不是 AnalyzeRule）。`java.put/get` 只读写源变量
      // `CacheManager` 的 `v_<sourceKey>_<key>`（本实现 `__v:` 命名空间），
      // 不能把规则层/书/章节变量灌进种子或回写（审计 §129.5①）。
      final seedJavaVars = baseSourceJava && activeCtx != null
          ? JsEngine.baseSourceVarSeed(activeCtx)
          : nested
              ? _nestedJavaVarSeed(activeCtx)
              : <String, String>{
                  ...?activeCtx?.sourceVars,
                  ..._variables,
                  ...?book?.variableMap,
                  ...?chapter?.variableMap,
                };
      final bindings = <String, dynamic>{
        // `java` 对象由 java_extensions 预置脚本提供（引擎侧跳过同名绑定）；
        // 变量表经 __javaVars 种子注入（动态 java.get 可读），脚本内 java.put
        // 的写入在 eval 后由 takeJavaVars 排空回写（对齐 legado java.put/get
        // 跨规则段共享变量的语义）。
        'result': _jsElementBinding(result) ?? result,
        'baseUrl': baseUrl ?? '',
        // 基准 `bindings["src"] = content` 原样绑定当前内容对象：Map / List
        // 内容在 JS 中可 `src.xxx` / `src['k']` / `Array.isArray(src)`，不能
        // 退化成 Dart `toString()` 文本（§158 R42-01）。
        'src': _jsElementBinding(content) ?? content,
        'title': chapter?.title ?? '',
        // 对照 legado AnalyzeRule JS bindings：脚本可直接读 chapter.* /
        // nextChapterUrl（目录规则按章求值、正文规则拼下一章地址均依赖）。
        'chapter': _chapterSeedForEval(chapter, nested),
        'nextChapterUrl': nextChapterUrl ?? '',
        // 对照 legado AnalyzeRule bindings：小说源无 RSS 文章对象（md3 为
        // rssArticle=null）；fromBookInfo 由第四构造参数决定（默认 false；
        // 目录 preUpdateJs 是第三参 preUpdateJs，不映射到这里，审计 §127.3.2）。
        'rssArticle': null,
        'fromBookInfo': fromBookInfo,
        // 每轮都重置变量快照（不能因为当前为空就跳过）：引擎已按源池化，
        // 会跨书/跨章存活；若沿用上一轮的 __javaVars，`java.get` 会读到
        // 别的书的变量。
        '__javaVars': seedJavaVars,
        // 供 java_extensions 的 java.put/get 分派 BaseSource 口径
        // （legado `BaseSource.evalJS` 里 `java` 就是源对象）。
        '__syBaseSourceJava': baseSourceJava,
        // 本轮是否有书上下文：无书时 JS `book` 必须是 null（legado
        // `bindings["book"] = book`，审计 R29-14），由引擎在注入绑定后按
        // 该标记发布 `globalThis.book`。
        '__syBookPresent': target != null,
        if (extraBindings != null) ...extraBindings,
      };
      // book 字段 → JS 种子：脚本里 `book.name/author/…` 读到的是当前书。
      // §185 R64-02：嵌套求值时 ctx.bookInfo 已含外层 JS 写入（外层排空的
      // applyOps 已落到 ctx），不能再用实体旧值 seedBookInfo 覆盖。
      if (!nested && activeCtx != null && target != null) {
        activeCtx.seedBookInfo(target);
      }
      final out = _evalJsWithRuleBridge(
        jsStr,
        bindings,
        structured: structured,
        javaSeed: baseSourceJava ? null : seedJavaVars,
      );
      if (baseSourceJava && activeCtx != null) {
        // header `@js:` 的 java.put/delete 只落当前源 `__v:` 变量并持久化
        // （对齐 `BaseSource.evalJS` → `BaseSource.put/get`）。引擎快照
        // 通道按轮消费：其余层（章节/书/规则）的残留快照一并丢弃，
        // 避免泄漏到下一次求值。
        _jsEngine!.drainBaseSourceVars(activeCtx, seedJavaVars);
        _jsEngine!.takeJavaChapterVars();
        _jsEngine!.takeJavaChapterDeleted();
        _jsEngine!.takeJavaChapterBigVars();
        if (!nested) {
          activeCtx.takeBookVarsDeleted();
          activeCtx.bookInfoTouched.clear();
          activeCtx.bookBigVarsDeleted.clear();
        }
        return out;
      }
      final javaVars = _jsEngine!.takeJavaVars();
      // 只回写 JS 实际改动的键：__javaVars 同时是种子表，整表 put 会把
      // 章节/书/源变量灌进规则层变量表（后续 get 链顺序失真、跨阶段残留）。
      javaVars.forEach((k, v) {
        if (seedJavaVars[k] != v) put(k, v);
      });
      // `java.put(k, null)`（legado `putVariable(key, null)`）的删除语义：
      // 键不进 __javaVars，需按本轮删除表显式移除。
      for (final k in _jsEngine!.takeJavaDeletedVars()) {
        put(k, null);
      }
      // JS 里直接改 `chapter.variableMap[...]`（legado 绑定的是 BookChapter
      // 实体）同样回写本章；java.put 已随 __javaVars 差量落盘，这里只补齐
      // 快照上的直改，避免脚本改完变量下一段规则读不到。
      final chapterVars = _jsEngine!.takeJavaChapterVars();
      final boundChapter = chapter;
      if (boundChapter != null) {
        // 显式删除集（chapter.putVariable(k, null)）：快照里没有旧键，
        // 只遍历快照会让宿主旧值残留。
        for (final k in _jsEngine!.takeJavaChapterDeleted()) {
          boundChapter.putVariable(k, null);
        }
        chapterVars.forEach((k, v) {
          if (boundChapter.variableMap[k] != v) {
            boundChapter.putVariable(k, v);
          }
        });
        // 章节大变量（>=10000 字符）：整表快照 + 显式删除集，落在实体上
        // 才能让下一条规则、下一页与 formatJs 读到。
        final bigVars = _jsEngine!.takeJavaChapterBigVars();
        for (final k in bigVars.deleted) {
          boundChapter.putBigVariable(k, null);
        }
        bigVars.vars.forEach((k, v) {
          if (boundChapter.bigVariableMap[k] != v) {
            boundChapter.putBigVariable(k, v);
          }
        });
      }
      // JS 里 `book.name = '…'` 等字段写入回写当前书。
      // legado 回写依据是「字段是否被 setter 触碰」，而不是值是否非空：
      // 脚本显式清空字段（`book.intro = ''`）也必须落到实体，否则调用方
      // 分不清「没写」和「写成空」。
      if (activeCtx != null && target != null) {
        final touched = activeCtx.bookInfoTouched;
        void apply(String key, void Function(String value) setter) {
          if (!touched.contains(key)) return;
          setter(activeCtx.bookInfo[key] ?? '');
        }

        apply('name', (v) => target.name = v);
        apply('author', (v) => target.author = v);
        apply('bookUrl', (v) => target.bookUrl = v);
        apply('intro', (v) => target.intro = v);
        apply('kind', (v) => target.kind = v);
        apply('coverUrl', (v) => target.coverUrl = v);
        apply('lastChapter', (v) => target.lastChapter = v);
        apply('tocUrl', (v) => target.tocUrl = v);
        apply('wordCount', (v) => target.wordCount = v);
        // 来源字段：脚本可改 `book.origin`/`originName`，旧回写漏了 origin。
        apply('origin', (v) => target.origin = v);
        // F2/E8：其余可写字段（与预置脚本的属性表对齐）。
        apply('originName', (v) => target.originName = v);
        apply('latestChapterTitle', (v) => target.latestChapterTitle = v);
        apply('durChapterTitle', (v) => target.durChapterTitle = v);
        apply('infoHtml', (v) => target.bookInfoHtml = v);
        apply('tocHtml', (v) => target.tocHtml = v);
        apply('group', (v) => target.group = v);
        apply('customTag', (v) => target.customTag = v);
        apply('customIntro', (v) => target.customIntro = v);
        apply('customCoverUrl', (v) => target.customCoverUrl = v);
        void applyInt(String key, void Function(int value) setter) {
          if (!touched.contains(key)) return;
          final v = int.tryParse(activeCtx.bookInfo[key] ?? '');
          if (v != null) setter(v);
        }

        void applyBool(String key, void Function(bool value) setter) {
          if (!touched.contains(key)) return;
          setter(activeCtx.bookInfo[key] == 'true');
        }

        // Book.type 是位掩码：脚本赋的是书源媒体类型，只替换媒体位
        // （4 视频 / 8 文本 / 32 音频 / 64 图片 / 128 文件源），保留
        // local / archive / updateError / notShelf 这些非媒体位。
        applyInt('type', (v) => target.applySourceTypeMask(v));
        applyInt('originOrder', (v) => target.originOrder = v);
        applyInt('fixedType', (v) => target.fixedType = v);
        applyInt('totalChapterNum', (v) => target.totalChapterNum = v);
        applyInt('latestChapterTime', (v) => target.latestChapterTime = v);
        applyInt('durChapterIndex', (v) => target.durChapterIndex = v);
        applyInt('durChapterPos', (v) => target.durChapterPos = v);
        applyBool('reverseToc', (v) => target.reverseToc = v);
        applyBool('canUpdate', (v) => target.canUpdate = v);
        // 本轮写入已落库：清空触碰表，避免下一次求值把旧值重复回写。
        activeCtx.bookInfoTouched.clear();
      }
      // 书变量删除先于写入（legado `Book.variable = json` 是整段替换）：
      // 删除集来自 `book.putVariable(k, null)` 与 variable setter。
      if (activeCtx != null) {
        final deletedBookVars = activeCtx.takeBookVarsDeleted();
        if (target != null) {
          for (final k in deletedBookVars) {
            target.putVariable(k, null);
            // 规则层变量表里可能残留构造期种下的书变量副本，必须同步移除，
            // 否则 get 链会从本地表读回已删除的旧值。
            _variables.remove(k);
          }
        }
      }
      // 注入对象 book 变量回写：JS 里 book.putVariable 的写入镜像到当前书
      // （variableMap），规则层 @get/{book.getVariable} 即可读到。
      if (activeCtx != null &&
          activeCtx.bookVars.isNotEmpty &&
          target != null) {
        activeCtx.bookVars.forEach((k, v) {
          if (k == '__variable') return;
          target.putVariable(k, v);
        });
      }
      // 书级大变量回写（含显式删除）：只在值变化时写，避免每轮重复搬字符。
      if (activeCtx != null && target != null) {
        activeCtx.bookBigVars.forEach((k, v) {
          if (target.bigVariableMap[k] != v) target.putBigVariable(k, v);
        });
        if (activeCtx.bookBigVarsDeleted.isNotEmpty) {
          for (final k in activeCtx.bookBigVarsDeleted) {
            target.putBigVariable(k, null);
          }
          activeCtx.bookBigVarsDeleted.clear();
        }
      }
      return out;
    } catch (e) {
      // JS 引擎调用本身抛异常（极少见）时记录到运行日志，便于真机排查
      // 「书源 JS 规则不生效」。失败返回空串维持既有行为。
      final brief = jsStr.replaceAll('\n', ' ').trim();
      AppLog.instance.w('[书源JS] 调用异常: '
          '${brief.length > 120 ? '${brief.substring(0, 120)}…' : brief} → $e');
      return '';
    }
  }

  /// `@webjs:` 规则求值：后台 WebView 加载当前内容页、注入 `window.result`
  /// 后执行脚本，取脚本结果字符串。
  ///
  /// QuickJS 沙箱无法同步等待 WebView，沿用 java.webView 的确定性重放：
  /// 首轮登记待抓取并返回空串，宿主 settleWebview 抓到结果后整段规则重跑
  /// 即可命中 [ShuyuanSourceContext.webviewCache]。
  String _evalWebJs(String jsStr, dynamic result) {
    final ctx = ShuyuanSourceContext.current;
    if (ctx == null) return '';
    final html = content?.toString() ?? '';
    final url = baseUrl ?? '';
    final resultJson = _webJsResultJson(result);
    final key = _webJsCacheKey(html, url, jsStr, resultJson);
    final cached = ctx.webviewCache[key];
    if (cached != null) return cached;
    // 参数位与 settleWebview 对齐：
    // [html, url, js, delayMs, window.result, sourceRegex, overrideUrlRegex,
    //  ruleMode, cacheFirst, headersJson]
    // 规则片标记 ruleMode=1：页面上下文注入 legado `isRule` 模式的
    // cache/source/java 别名（规则求值才需要，普通取源路径不暴露）；
    // cacheFirst=1：legado `AnalyzeRule.getWebJsResult` 固定 true。
    ctx.webviewArgs[key] = <String>[
      html,
      url,
      jsStr,
      '0',
      resultJson,
      '',
      '',
      '1',
      '1',
      jsonEncode(_webviewHeadersSnapshot(ctx, url)),
    ];
    if (!ctx.webviewPending.contains(key)) {
      ctx.webviewPending.add(key);
    }
    return '';
  }

  /// legado `BackstageWebView(headerMap = getSource()?.getHeaderMap(
  /// userAgent, true))`：规则 WebView（`@webjs:`）重放同样带源 header
  /// （含显式 UA 与登录头）。旧实现不传任何头快照，settleWebview 只补宿主
  /// UA，源声明的 Referer/UA/Cookie 在 WebView 内加载页面时全部缺失。
  /// §190 R69-01：缺省 UA 按 [targetUrl] 实时解析（legado 调用期传
  /// currentSettings.userAgent），不再沿用绑定源主页时的静态种子。
  Map<String, String> _webviewHeadersSnapshot(
      ShuyuanSourceContext ctx, String targetUrl) {
    final out = <String, String>{};
    void put(String k, String v) {
      final key = k.trim();
      if (key.isEmpty) return;
      final lower = key.toLowerCase();
      out.removeWhere((existing, _) => existing.toLowerCase() == lower);
      out[key] = v;
    }

    final raw = (ctx.sourceMeta['header'] ?? '').toString();
    if (raw.trim().isNotEmpty) {
      try {
        _resolveSourceHeaderMap(raw).forEach(put);
      } catch (_) {}
    }
    var hasUa = false;
    for (final k in out.keys) {
      if (k.toLowerCase() == 'user-agent') {
        hasUa = true;
        break;
      }
    }
    if (!hasUa) {
      var dflt = ctx.resolveDefaultUserAgent(url: targetUrl);
      if (dflt.isEmpty) {
        dflt = (ctx.sourceMeta['defaultUserAgent'] ?? '').toString();
      }
      if (dflt.isNotEmpty) put('User-Agent', dflt);
    }
    ctx.loginHeader.forEach((k, v) {
      if (k.trim().isNotEmpty && v.isNotEmpty) put(k, v);
    });
    return out;
  }

  static String _webJsCacheKey(
      String html, String url, String js, String resultJson) {
    final sig = '$html\u0001$url\u0001$js\u0001$resultJson';
    return 'webjs:${sig.hashCode}:${sig.length}';
  }

  /// 对齐 legado `GSON.toJson(result)`：JS 内 `window.result` 读取的是
  /// 上一段规则的结果，字符串保持为 JSON 字符串（带引号）。
  static String _webJsResultJson(dynamic result) {
    if (result == null) return 'null';
    try {
      return jsonEncode(result);
    } catch (_) {
      try {
        return jsonEncode(result.toString());
      } catch (_) {
        return 'null';
      }
    }
  }

  /// legado getStringList WebJs：先按 JSON 字符串数组解析，失败返回 null
  /// 表示按原串继续处理。
  static List<String>? _parseWebJsStringList(String raw) {
    final t = raw.trim();
    if (!t.startsWith('[')) return null;
    try {
      final decoded = jsonDecode(t);
      if (decoded is! List) return null;
      return decoded.map((e) => e == null ? '' : e.toString()).toList();
    } catch (_) {
      return null;
    }
  }

  /// legado getElement WebJs：JSON 对象 → Map，失败 null。
  static Map<String, dynamic>? _parseWebJsElement(String raw) {
    try {
      final decoded = jsonDecode(raw.trim());
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return null;
  }

  /// legado getElements WebJs：JSON 对象数组 → 元素列表，失败 null。
  static List<Map<String, dynamic>>? _parseWebJsElements(String raw) {
    final t = raw.trim();
    if (!t.startsWith('[')) return null;
    try {
      final decoded = jsonDecode(t);
      if (decoded is! List) return null;
      return decoded
          .whereType<Map>()
          .map(Map<String, dynamic>.from)
          .toList(growable: false);
    } catch (_) {
      return null;
    }
  }

  /// JS 内 `java.getString/getStringList/getElement(s)/setContent` 的重放求值。
  ///
  /// 对齐 legado：`java` 即 AnalyzeRule 本身，脚本可同步按规则取值。QuickJS
  /// 沙箱无法同步回宿主，故脚本先记待办（占位返回），宿主按调用顺序求值后
  /// 写回缓存重跑；依赖取值分支的脚本最多 [_jsRuleReplayRounds] 轮收敛。
  /// 每轮开始把内容恢复到脚本入口快照（脚本内 setContent 的切换只在 op
  /// 回放中生效），结束后保留最后一轮 setContent 的内容，与 legado 一致。
  dynamic _evalJsWithRuleBridge(String jsStr, Map<String, dynamic> bindings,
      {bool structured = false, Map<String, String>? javaSeed}) {
    final engine = _jsEngine!;
    final entryContent = content;
    final entryBaseUrl = baseUrl;
    final entryRedirect = redirectUrl;
    final entryJson = isJson;
    final entryRegex = _isRegex;
    // 缓存按「本次求值的内容快照」有效，跨规则求值必须清空（引擎按源池化）。
    // 嵌套求值（桥回放中某条规则又触发 @js）不能清空外层缓存与根内容版本，
    // 否则外层待办键每轮都变，永远不收敛。
    final topLevel = _jsReplayDepth == 0;
    _jsReplayDepth++;
    // §186 R65-02：规则桥求值期间，变量值层 syOp 延迟到按 op 序号回放时
    // 应用（嵌套求值只能看到调用点之前的 ctx 状态）；直接 eval 的调用方
    // 不受影响（js_engine 侧默认立即应用）。
    final prevDefer = engine.deferSyValueOps;
    engine.deferSyValueOps = javaSeed != null;
    try {
      if (topLevel) engine.resetRuleReplay();
      // 诊断：每次顶层 JS 规则求值都记录长度与片段。短 JS（<800 字符）
      // 没有 js_engine 的大脚本面包屑，卡死时无现场可查；这里补上，
      // 重放卡死时最后一条「规则求值」日志即肇事规则。
      if (topLevel) {
        final String preview =
            jsStr.length > 120 ? jsStr.substring(0, 120) : jsStr;
        AppLog.instance.i('[书源JS] 规则求值 长度=${jsStr.length} '
            '结构化=$structured 片段=$preview');
      }
    dynamic out;
      var pendingRounds = 0;
      // §186 R65-01：推测轮（非收敛）里 `put` 回写的宿主变量表与 ctx 变量层
      // 必须在本轮重跑前回滚，否则被回滚分支的写入会残留在书/章节/源变量，
      // 被后续规则读到。记录只在首次写入某键前拍快照。
      final hostUndo = <String, ({bool existed, String value})>{};
      final ctx = ShuyuanSourceContext.current;
      final ctxSnap = ctx == null ? null : _snapshotCtxVars(ctx);
      // §186 R65-05：get op 的宿主侧解析（`_resolveJavaRuleOp`，可能嵌套
      // `_evalJs`，如 `source.getHeaderMap()` 的 header 脚本经
      // `drainBaseSourceVars` 写 `__v:` 源变量）是已提交副作用，不是重放
      // 脚本的推测写入。回滚只撤推测写入，随后把这份「解析覆盖层」按发生
      // 顺序重放，否则解析结果会被下一轮开头的入口快照抹掉。
      final committedCtx = <_CtxWrite>[];
      for (var round = 0; round <= _jsRuleReplayRounds; round++) {
        if (round > 0) {
          _rollbackHostVars(hostUndo);
          _restoreCtxVars(ctx, ctxSnap);
          _applyCtxVarsOverlay(ctx, committedCtx);
          content = entryContent;
          baseUrl = entryBaseUrl;
          redirectUrl = entryRedirect;
          isJson = entryJson;
          _isRegex = entryRegex;
          _analyzeByJsoup = null;
          _analyzeByXPath = null;
          _analyzeByJson = null;
        }
        engine.beginRuleRound();
        out = structured
            ? engine.evalStructured(jsStr, bindings: bindings)
            : engine.eval(jsStr, bindings: bindings);
        final ops = engine.takeRuleOps();
        if (topLevel) {
          AppLog.instance.i('[书源JS] 规则求值完成 轮次=$round '
              '长度=${jsStr.length} ops=${ops.length}');
        }
        if (ops.isEmpty) {
          // 收敛轮：本轮延迟的变量值层 syOp 是最终结果，应用到 ctx。
          if (javaSeed != null) _flushPendingValueOps(engine);
          break;
        }
        pendingRounds = round + 1;
        _applyJavaRuleOps(ops, engine, javaSeed, hostUndo, committedCtx);
      }
      if (pendingRounds > _jsRuleReplayRounds) {
        // 未收敛：最后一轮解析出的写入同样是推测结果，不能落盘。
        _rollbackHostVars(hostUndo);
        _restoreCtxVars(ctx, ctxSnap);
        _applyCtxVarsOverlay(ctx, committedCtx);
        engine.takePendingValueOps();
        AppLog.instance.w('[书源JS] java 规则桥重放未收敛'
            '（>$_jsRuleReplayRounds 轮），结果可能不完整');
      }
      return out;
    } finally {
      engine.deferSyValueOps = prevDefer;
      _jsReplayDepth--;
    }
  }

  /// 规则桥重放嵌套深度（见 [_evalJsWithRuleBridge] 的 topLevel 说明）。
  int _jsReplayDepth = 0;

  static const int _jsRuleReplayRounds = 4;

  /// §186 R65-02：嵌套 `_evalJs` 重建 `__javaVars` 种子时，只叠加序号早于
  /// 当前 get op 的 `java.put` 日志（legado 单次顺序执行：嵌套求值只能看到
  /// 外层脚本在它之前完成的写入）。外层解析某条 get op 期间设置、解析完
  /// 恢复；null 表示当前不处于某条 op 的解析中（不设上限）。
  int? _nestedJavaSeqLimit;

  /// §185 R64-02：嵌套求值时的 `__javaVars` 种子。
  /// 外层 JS 侧 `java.put` / `book.putVariable` 已按序落到规则层与 ctx
  /// （或仍在引擎挂起快照里），种子取「源变量 + 规则层 + ctx 实时书变量 +
  /// 章节实体 + 挂起写入」，不再回退到外层未回写的实体旧 `variableMap`。
  Map<String, String> _nestedJavaVarSeed(ShuyuanSourceContext? activeCtx) {
    final seed = <String, String>{
      ...?activeCtx?.sourceVars,
      ..._variables,
      ...?activeCtx?.bookVars,
      ...?chapter?.variableMap,
    };
    final engine = _jsEngine;
    if (engine != null) {
      // 外层挂起的 java.put 完整日志按序叠加（含同键中间/最终值）。
      // §186 R65-02：只叠加 seq < 当前 op 序号的写入，避免读到外层脚本
      // 在嵌套调用之后才产生的「未来值」。
      final limit = _nestedJavaSeqLimit;
      for (final item in engine.peekJavaPutLog()) {
        final seq = item[0];
        if (limit != null && seq is num && seq >= limit) continue;
        final k = item[1] as String;
        final v = item[2] as String?;
        if (v != null) {
          seed[k] = v;
        } else {
          seed.remove(k);
        }
      }
    }
    return seed;
  }

  /// 顺序回放待办：set 切换当前内容；get 在宿主侧求值并写入 JS 缓存。
  /// get 的待办键（kind|isUrl|内容签名|规则）由预置脚本生成，原样回填。
  void _applyJavaRuleOps(List<Map<String, dynamic>> ops, JsEngine engine,
      Map<String, String>? javaSeed,
      Map<String, ({bool existed, String value})>? hostUndo,
      List<_CtxWrite>? committedCtx) {
    // §185 R64-01：`java.put` / 删除与 `java.getString('@get:{k}')` 的相对
    // 顺序。旧实现（§157 R41-02）先把整轮 `__javaVars` 终态同步进宿主再
    // 解析所有 op，导致脚本里「先 get 后 put」的读取也看见未来的新值。
    // 现在按脚本调用序号：每个 get op 之前只同步序号早于它的写入，其余在
    // 全部 op 之后落盘（基准 java 即 AnalyzeRule 本身，put 即时生效）。
    if (javaSeed != null) {
      final putLog = engine.peekJavaPutLog();
      // §186 R65-02：drain 延迟的变量值层 syOp（bookVar/bookField/
      // sourceVar…）与 java.put 共用 `__syopSeq`，一起按序号回放：
      // get op 之前只应用序号早于它的写入，之后的在全部 op 后落盘。
      final valueOps = engine.peekPendingValueOps();
      if (putLog.isNotEmpty || valueOps.isNotEmpty) {
        final events = <({
          int seq,
          String key,
          String? value,
          Map<String, dynamic>? op
        })>[];
        for (final item in putLog) {
          final n = item[0] as int;
          final key = item[1] as String;
          final value = item[2] as String?;
          events.add((seq: n, key: key, value: value, op: null));
        }
        for (final vop in valueOps) {
          final n = vop['n'];
          events.add((
            seq: n is num ? n.toInt() : 0,
            key: '',
            value: null,
            op: vop,
          ));
        }
        events.sort((a, b) => a.seq.compareTo(b.seq));
        final ctx = ShuyuanSourceContext.current;
        var ctxTouched = false;
        var ei = 0;
        void applyUntil(int limit) {
          while (ei < events.length && events[ei].seq < limit) {
            final ev = events[ei++];
            if (ev.op != null) {
              if (ctx != null) {
                ctx.applyOps([ev.op]);
                ctxTouched = true;
              }
              continue;
            }
            if (hostUndo != null && !hostUndo.containsKey(ev.key)) {
              hostUndo[ev.key] = _snapshotHostVar(ev.key);
            }
            put(ev.key, ev.value);
          }
        }

        final fills = <String, String>{};
        for (final op in ops) {
          final key = op['key']?.toString() ?? '';
          if (op['op'] == 'set') {
            // set 不读宿主变量；序号留给后续 get op 的 applyUntil 切分。
            final c = _jsRuleContentToDart(op['c']);
            if (c == null) continue;
            final b = op['b']?.toString() ?? '';
            setContent(c, b.isEmpty ? null : b);
            continue;
          }
          final q = op['q'];
          applyUntil(q is num ? q.toInt() : 1 << 62);
          if (key.isEmpty) continue;
          final kind = op['k']?.toString() ?? 's';
          final rule = op['r']?.toString() ?? '';
          final isUrl = op['u'] == 1;
          // 两参 getString(rule, unescape) 与三参 isUrl 是不同重载（审计 R29-19）。
          final unescape = op['un'] != 0;
          final mContent = _jsRuleContentToDart(op['c']);
          fills[key] = _resolveJavaRuleOpTracked(engine,
              q is num ? q.toInt() : null, kind, rule, mContent, isUrl,
              unescape: unescape, committed: committedCtx);
        }
        applyUntil(1 << 62);
        if (ctxTouched) ctx!.persistIfNeeded();
        if (fills.isNotEmpty) engine.fillRuleCache(fills);
        return;
      }
    }
    // 无序号数据（baseSourceJava，或本轮脚本没有走 java.put）：保持整轮
    // 差量同步（兼容脚本直接改 `__javaVars` 的场景）。
    _syncPendingJavaVars(engine, javaSeed, hostUndo: hostUndo);
    final fills = <String, String>{};
    for (final op in ops) {
      if (op['op'] == 'set') {
        final c = _jsRuleContentToDart(op['c']);
        if (c == null) continue;
        final b = op['b']?.toString() ?? '';
        setContent(c, b.isEmpty ? null : b);
        continue;
      }
      final key = op['key']?.toString() ?? '';
      if (key.isEmpty) continue;
      final kind = op['k']?.toString() ?? 's';
      final rule = op['r']?.toString() ?? '';
      final isUrl = op['u'] == 1;
      // 两参 getString(rule, unescape) 与三参 isUrl 是不同重载（审计 R29-19）。
      final unescape = op['un'] != 0;
      final mContent = _jsRuleContentToDart(op['c']);
      fills[key] = _resolveJavaRuleOpTracked(
          engine, null, kind, rule, mContent, isUrl,
          unescape: unescape, committed: committedCtx);
    }
    if (fills.isNotEmpty) engine.fillRuleCache(fills);
  }

  /// §186 R65-02/R65-04：解析规则 op 前后保护外层引擎排空快照与嵌套序号
  /// 上限——解析过程可能重入 `_evalJs`（嵌套求值），其 drain 会覆盖
  /// `_lastJava*` 快照并把嵌套自己的 put 当外层 put 在尾部写回宿主。
  String _resolveJavaRuleOpGuarded(JsEngine engine, int? seq, String kind,
      String rule, dynamic mContent, bool isUrl,
      {bool unescape = true}) {
    final prevLimit = _nestedJavaSeqLimit;
    _nestedJavaSeqLimit = seq;
    final snap = engine.saveJavaDrainSnapshot();
    try {
      return _resolveJavaRuleOp(kind, rule, mContent, isUrl,
          unescape: unescape);
    } finally {
      engine.restoreJavaDrainSnapshot(snap);
      _nestedJavaSeqLimit = prevLimit;
    }
  }

  /// §186 R65-05：在 [_resolveJavaRuleOpGuarded] 外再拍一次 ctx 变量层，
  /// 把这次宿主侧解析对 ctx 的提交写入记进 [committed]，供推测轮回滚后
  /// 重放（见 [_evalJsWithRuleBridge] 的 `committedCtx`）。
  String _resolveJavaRuleOpTracked(JsEngine engine, int? seq, String kind,
      String rule, dynamic mContent, bool isUrl,
      {bool unescape = true, List<_CtxWrite>? committed}) {
    final ctx = ShuyuanSourceContext.current;
    if (committed == null || ctx == null) {
      return _resolveJavaRuleOpGuarded(engine, seq, kind, rule, mContent, isUrl,
          unescape: unescape);
    }
    final before = _snapshotCtxVars(ctx);
    final value = _resolveJavaRuleOpGuarded(engine, seq, kind, rule, mContent,
        isUrl,
        unescape: unescape);
    final after = _snapshotCtxVars(ctx);
    committed.addAll(_diffCtxVars(before, after));
    return value;
  }

  /// §186 R65-02：应用引擎延迟的变量值层 syOp（收敛轮 / 尾部兜底）。
  void _flushPendingValueOps(JsEngine engine) {
    final pending = engine.takePendingValueOps();
    if (pending.isEmpty) return;
    final ctx = ShuyuanSourceContext.current;
    if (ctx == null) return;
    ctx.applyOps(pending);
    ctx.persistIfNeeded();
  }

  /// 把本轮 JS 侧 `__javaVars` 相对种子的差量写回宿主变量表
  /// （`java.put` / `java.put(k,null)`）：宿主解析同轮 `@get:{k}` 前调用。
  void _syncPendingJavaVars(
      JsEngine engine, Map<String, String>? javaSeed,
      {Map<String, ({bool existed, String value})>? hostUndo}) {
    if (javaSeed == null) return;
    final vars = engine.peekJavaVars();
    vars.forEach((k, v) {
      if (javaSeed[k] != v) {
        if (hostUndo != null && !hostUndo.containsKey(k)) {
          hostUndo[k] = _snapshotHostVar(k);
        }
        put(k, v);
      }
    });
    for (final k in engine.peekJavaDeletedVars()) {
      if (javaSeed.containsKey(k)) {
        if (hostUndo != null && !hostUndo.containsKey(k)) {
          hostUndo[k] = _snapshotHostVar(k);
        }
        put(k, null);
      }
    }
  }

  // ── §186 R65-01 推测轮回滚 ──────────────────────────────────────────────
  // `put` 会按 AnalyzeRule 的优先级落到章节 / 书 / 规则层变量表，ctx 的
  // syOp 还会改 bookVars/bookInfo/sourceVars。规则桥重放是非收敛就重跑的
  // 推测执行，写入必须能撤回到「本轮开始前」的状态。

  /// 拍下 `put(key, …)` 目标的当前值（首写前调用）。返回结构：
  /// `existed`=键是否存在于目标表，`value`=原值（不存在时为空串）。
  ({bool existed, String value}) _snapshotHostVar(String key) {
    final ch = chapter;
    if (ch != null) {
      final existed =
          ch.variableMap.containsKey(key) || ch.bigVariableMap.containsKey(key);
      return (existed: existed, value: existed ? ch.getVariable(key) : '');
    }
    final b = book;
    if (b != null) {
      final existed =
          b.variableMap.containsKey(key) || b.bigVariableMap.containsKey(key);
      return (existed: existed, value: existed ? b.getVariable(key) : '');
    }
    final existed = _variables.containsKey(key);
    return (existed: existed, value: _variables[key] ?? '');
  }

  /// 把 `put` 目标还原到 [_snapshotHostVar] 拍下的状态。
  void _restoreHostVar(String key, ({bool existed, String value}) snap) {
    final ch = chapter;
    if (ch != null) {
      ch.putVariable(key, snap.existed ? snap.value : null);
      return;
    }
    final b = book;
    if (b != null) {
      b.putVariable(key, snap.existed ? snap.value : null);
      return;
    }
    if (snap.existed) {
      _variables[key] = snap.value;
    } else {
      _variables.remove(key);
    }
  }

  /// 撤销本轮规则桥对宿主变量表的全部推测写入（按快照还原后清空）。
  void _rollbackHostVars(
      Map<String, ({bool existed, String value})> undo) {
    if (undo.isEmpty) return;
    undo.forEach((k, snap) => _restoreHostVar(k, snap));
    undo.clear();
  }

  /// 拍下 ctx 的变量层（`_applyJavaRuleOps`/`_drainJavaBridge` 的 syOp 会
  /// 直接改这些表，回滚宿主 `put` 覆盖不到）。
  Map<String, dynamic> _snapshotCtxVars(ShuyuanSourceContext ctx) =>
      <String, dynamic>{
        'sourceVars': Map<String, String>.from(ctx.sourceVars),
        'temporaryVars': Map<String, String>.from(ctx.temporaryVars),
        'bookVars': Map<String, String>.from(ctx.bookVars),
        'bookBigVars': Map<String, String>.from(ctx.bookBigVars),
        'bookVarsDeleted': Set<String>.from(ctx.bookVarsDeleted),
        'bookBigVarsDeleted': Set<String>.from(ctx.bookBigVarsDeleted),
        'bookInfo': Map<String, String>.from(ctx.bookInfo),
        'bookInfoTouched': Set<String>.from(ctx.bookInfoTouched),
      };

  /// 还原 ctx 变量层；`sourceVars` 有变化时重新标脏并触发保存。
  void _restoreCtxVars(
      ShuyuanSourceContext? ctx, Map<String, dynamic>? snap) {
    if (ctx == null || snap == null) return;
    final src = snap['sourceVars'] as Map<String, String>;
    var changed = ctx.sourceVars.length != src.length;
    if (!changed) {
      for (final e in src.entries) {
        if (ctx.sourceVars[e.key] != e.value) {
          changed = true;
          break;
        }
      }
    }
    ctx.sourceVars
      ..clear()
      ..addAll(src);
    if (changed) ctx.markSourceVarsDirty();
    ctx.temporaryVars
      ..clear()
      ..addAll(snap['temporaryVars'] as Map<String, String>);
    ctx.bookVars
      ..clear()
      ..addAll(snap['bookVars'] as Map<String, String>);
    ctx.bookBigVars
      ..clear()
      ..addAll(snap['bookBigVars'] as Map<String, String>);
    ctx.bookVarsDeleted
      ..clear()
      ..addAll(snap['bookVarsDeleted'] as Set<String>);
    ctx.bookBigVarsDeleted
      ..clear()
      ..addAll(snap['bookBigVarsDeleted'] as Set<String>);
    ctx.bookInfo
      ..clear()
      ..addAll(snap['bookInfo'] as Map<String, String>);
    ctx.bookInfoTouched
      ..clear()
      ..addAll(snap['bookInfoTouched'] as Set<String>);
  }

  /// §186 R65-05：ctx 变量层单键写入/删除（`value` 为 null 或
  /// `existed=false` 表示该键应不存在；集合表用 `existed` 表示包含与否）。
  static const List<String> _ctxMapTables = <String>[
    'sourceVars',
    'temporaryVars',
    'bookVars',
    'bookBigVars',
    'bookInfo',
  ];
  static const List<String> _ctxSetTables = <String>[
    'bookVarsDeleted',
    'bookBigVarsDeleted',
    'bookInfoTouched',
  ];

  /// 对比两份 [_snapshotCtxVars]，列出发生变化的 (表, 键, 新值)。
  List<_CtxWrite> _diffCtxVars(
      Map<String, dynamic> before, Map<String, dynamic> after) {
    final out = <_CtxWrite>[];
    for (final t in _ctxMapTables) {
      final b = before[t] as Map<String, String>;
      final a = after[t] as Map<String, String>;
      for (final k in <String>{...b.keys, ...a.keys}) {
        if (b[k] != a[k]) {
          out.add((
            table: t,
            key: k,
            value: a[k],
            existed: a.containsKey(k),
          ));
        }
      }
    }
    for (final t in _ctxSetTables) {
      final b = before[t] as Set<String>;
      final a = after[t] as Set<String>;
      for (final k in <String>{...b, ...a}) {
        final now = a.contains(k);
        if (now != b.contains(k)) {
          out.add((table: t, key: k, value: null, existed: now));
        }
      }
    }
    return out;
  }

  /// §186 R65-05：把 get op 解析产生的 ctx 写入按发生顺序重放到已回滚到
  /// 入口快照的 ctx 上（只覆盖列出的键，不触碰其他键）。
  void _applyCtxVarsOverlay(
      ShuyuanSourceContext? ctx, List<_CtxWrite> overlay) {
    if (ctx == null || overlay.isEmpty) return;
    var sourceChanged = false;
    for (final w in overlay) {
      final t = w.table;
      switch (t) {
        case 'sourceVars':
          if (w.existed && w.value != null) {
            if (ctx.sourceVars[w.key] != w.value) {
              ctx.sourceVars[w.key] = w.value!;
              sourceChanged = true;
            }
          } else if (ctx.sourceVars.remove(w.key) != null) {
            sourceChanged = true;
          }
        case 'temporaryVars':
          if (w.existed && w.value != null) {
            ctx.temporaryVars[w.key] = w.value!;
          } else {
            ctx.temporaryVars.remove(w.key);
          }
        case 'bookVars':
          if (w.existed && w.value != null) {
            ctx.bookVars[w.key] = w.value!;
          } else {
            ctx.bookVars.remove(w.key);
          }
        case 'bookBigVars':
          if (w.existed && w.value != null) {
            ctx.bookBigVars[w.key] = w.value!;
          } else {
            ctx.bookBigVars.remove(w.key);
          }
        case 'bookInfo':
          if (w.existed && w.value != null) {
            ctx.bookInfo[w.key] = w.value!;
          } else {
            ctx.bookInfo.remove(w.key);
          }
        case 'bookVarsDeleted':
          if (w.existed) {
            ctx.bookVarsDeleted.add(w.key);
          } else {
            ctx.bookVarsDeleted.remove(w.key);
          }
        case 'bookBigVarsDeleted':
          if (w.existed) {
            ctx.bookBigVarsDeleted.add(w.key);
          } else {
            ctx.bookBigVarsDeleted.remove(w.key);
          }
        case 'bookInfoTouched':
          if (w.existed) {
            ctx.bookInfoTouched.add(w.key);
          } else {
            ctx.bookInfoTouched.remove(w.key);
          }
      }
    }
    if (sourceChanged) ctx.markSourceVarsDirty();
  }

  /// JS 侧内容参数 → 宿主内容：字符串原样；元素包装取其内部 HTML
  /// （legado 持有 Element 本身；根元素自身属性选择器会丢失，见局限）；
  /// JSON 对象直接作为 JSON 内容求值。
  dynamic _jsRuleContentToDart(dynamic c) {
    if (c == null) return null;
    if (c is Map) {
      final v = c['v'];
      final k = c['k']?.toString();
      if (k == 'j') return v;
      return v?.toString() ?? '';
    }
    return c.toString();
  }

  /// 按 kind 求值：s=字符串、l=字符串列表、e=元素列表、g=首个元素。
  /// 结果统一序列化为 JS 缓存值（字符串/JSON 数组），由预置脚本还原类型。
  String _resolveJavaRuleOp(
      String kind, String rule, dynamic mContent, bool isUrl,
      {bool unescape = true}) {
    String run(dynamic Function() fn) {
      try {
        final value = fn();
        if (kind == 'l') {
          return jsonEncode(value is List ? value : const []);
        }
        if (kind == 'e') {
          return _elementsJsLiteral(value is List ? value : const []);
        }
        if (kind == 'g') {
          // CSS/XPath 的 single 求值仍返回元素集合（legado getElement 同），
          // JS 侧 getElement 语义取首个；正则单值（分组数组）不拆。
          var one = value;
          if (one is List && (one.isEmpty || one.first is Element)) {
            one = one.isEmpty ? null : one.first;
          }
          return _elementsJsLiteral(one == null ? const [] : [one]);
        }
        return value?.toString() ?? '';
      } catch (e) {
        AppLog.instance.w('[书源JS] java 规则桥求值失败: $rule → $e');
        return kind == 's' ? '' : '[]';
      }
    }

    if (kind == 'h') {
      // `source.getHeaderMap()`：源 header 可能是 `@js:`/`<js>` 规则，
      // 由宿主求值后回传完整表（含登录头由 JS 侧合并）。
      try {
        return jsonEncode(_resolveSourceHeaderMap(rule));
      } catch (e) {
        AppLog.instance.w('[书源JS] 源 header 求值失败: $e');
        return '{}';
      }
    }
    if (kind == 's') {
      return run(() => getString(rule,
          unescape: unescape, isUrl: isUrl, mContent: mContent));
    }
    if (mContent == null) {
      if (kind == 'l') return run(() => getStringList(rule, isUrl: isUrl));
      if (kind == 'e') return run(() => getElements(rule));
      return run(() => getElement(rule));
    }
    final saved = content;
    final savedJson = isJson;
    final savedBase = baseUrl;
    // 临时内容求值可能把 `_isRegex` 置位（`:` 开头的 allInOne 规则），
    // 求值结束后必须恢复，否则后续规则会被意外按正则模式解析。
    final savedRegex = _isRegex;
    setContent(mContent);
    try {
      if (kind == 'l') return run(() => getStringList(rule, isUrl: isUrl));
      if (kind == 'e') return run(() => getElements(rule));
      return run(() => getElement(rule));
    } finally {
      content = saved;
      isJson = savedJson;
      _isRegex = savedRegex;
      baseUrl = savedBase;
      _analyzeByJsoup = null;
      _analyzeByXPath = null;
      _analyzeByJson = null;
    }
  }

  /// 源 header 规则求值：`@js:` / `<js>` 先执行脚本，再按 JSON 或
  /// `Key: Value` 行解析。脚本失败返回空表，调用方按「无自定义头」处理。
  bool _resolvingSourceHeader = false;

  Map<String, String> _resolveSourceHeaderMap(String raw) {
    if (_resolvingSourceHeader) return <String, String>{};
    _resolvingSourceHeader = true;
    try {
      return _resolveSourceHeaderMapInner(raw);
    } finally {
      _resolvingSourceHeader = false;
    }
  }

  Map<String, String> _resolveSourceHeaderMapInner(String raw) {
    var text = raw.trim();
    if (text.isEmpty) return <String, String>{};
    final lower = text.toLowerCase();
    String evalHeader(String code) {
      // legado AnalyzeRule.getHeaderMap 对 `@js:`/`<js>` 走 BaseSource.evalJS：
      // `java` 绑源本身，java.put/get 落源变量而非规则变量。
      final v = _evalJs(code, null, structured: true, baseSourceJava: true);
      if (v is Map) return jsonEncode(v);
      return v?.toString() ?? '';
    }

    if (lower.startsWith('@js:')) {
      text = evalHeader(text.substring(4)).trim();
    } else if (lower.startsWith('<js>') && lower.contains('</js>')) {
      text = evalHeader(text.substring(4, lower.lastIndexOf('</js>'))).trim();
    }
    final out = <String, String>{};
    if (text.isEmpty) return out;
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        for (final e in decoded.entries) {
          out[e.key.toString()] = e.value?.toString() ?? '';
        }
        return out;
      }
    } catch (_) {}
    for (final line in text.split('\n')) {
      final t = line.trim();
      if (t.isEmpty) continue;
      final i = t.indexOf(': ');
      if (i > 0) {
        out[t.substring(0, i).trim()] = t.substring(i + 1).trim();
      }
    }
    return out;
  }

  String evalJs(String jsStr, dynamic result, {Map<String, dynamic>? extraBindings}) {
    return _evalJs(jsStr, result, extraBindings: extraBindings);
  }

  /// 读取并清空 URL 求值期预置脚本维护的 `__syUrlEnv`（`java.url` /
  /// `java.headerMap` 的写回、`java.initUrl()` 标记）；未进入 URL 求值或
  /// 无写入时返回 null（§157 R41-06）。
  String? takeJsUrlEnvJson() {
    final e = _jsEngine;
    if (e == null) return null;
    final raw = e.evalGlobalExpr(
        '(function(){var e=globalThis.__syUrlEnv;'
        'globalThis.__syUrlEnv=null;globalThis.__syUrlSeed=null;'
        'return e?JSON.stringify(e):"";})()');
    if (raw == null || raw.isEmpty) return null;
    return raw;
  }

  /// JS 绑定的 chapter 快照（legado 直接绑定 BookChapter 对象，脚本按
  /// `chapter.title/url/isVip…` 读取当前章节；这里按同名字段镜像）。
  Map<String, dynamic>? _chapterSeed(XiaoshuoBookChapter? ch) {
    if (ch == null) return null;
    final chBaseUrl = ch.baseUrl;
    return <String, dynamic>{
      'title': ch.title,
      'url': ch.url,
      'bookUrl': ch.bookUrl,
      // legado 绑定的是 BookChapter 实体，baseUrl 是章节自带字段；
      // 老数据缺失时退回当前解析页地址。
      'baseUrl': (chBaseUrl != null && chBaseUrl.isNotEmpty)
          ? chBaseUrl
          : (redirectUrl ?? baseUrl ?? ''),
      'index': ch.index,
      'tag': ch.tag ?? '',
      'isVolume': ch.isVolume,
      'isVip': ch.isVip,
      'isPay': ch.isPay,
      // 与 formatJs 快照同一字段面：脚本读 chapter.wordCount/reviewImg/
      // resourceUrl/tocLevel/start/end/*FragmentId/titleMD5/variable 不能是
      // undefined（legado 绑定的是完整 BookChapter 实体；审计 §127.3.4）。
      'wordCount': ch.wordCount ?? '',
      'reviewImg': ch.reviewImg ?? '',
      'resourceUrl': ch.resourceUrl ?? '',
      'tocLevel': ch.tocLevel,
      'start': ch.start,
      'end': ch.end,
      'startFragmentId': ch.startFragmentId ?? '',
      'endFragmentId': ch.endFragmentId ?? '',
      'titleMD5': ch.titleMD5 ?? ch.effectiveTitleMD5(),
      'variable': ch.variable ?? '',
      'variableMap': Map<String, String>.from(ch.variableMap),
      // 章节大变量表（legado RuleBigDataHelp）：不随 `variable` 入库，
      // 但跨规则/跨阶段求值必须可见。
      '__syBigVariables': Map<String, String>.from(ch.bigVariableMap),
    };
  }

  /// §186 R65-03：嵌套求值时的 chapter 绑定。外层 JS 里
  /// `chapter.variableMap[...] = …` / `chapter.putVariable` 的直改尚未回写
  /// 宿主实体（要等外层收敛），但引擎的章节快照已是最新——先覆盖实体旧值，
  /// 再用「删除集先移除、写入集后覆盖」还原嵌套调用点可见的章节变量状态。
  Map<String, dynamic>? _chapterSeedForEval(
      XiaoshuoBookChapter? ch, bool nested) {
    final seed = _chapterSeed(ch);
    if (!nested || seed == null) return seed;
    final engine = _jsEngine;
    if (engine == null) return seed;
    final vars = Map<String, dynamic>.from(
        (seed['variableMap'] as Map?) ?? const <String, dynamic>{});
    for (final k in engine.peekJavaChapterDeleted()) {
      vars.remove(k);
    }
    engine.peekJavaChapterVars().forEach((k, v) => vars[k] = v);
    seed['variableMap'] = vars;
    final big = Map<String, dynamic>.from(
        (seed['__syBigVariables'] as Map?) ?? const <String, dynamic>{});
    for (final k in engine.peekJavaChapterBigDeleted()) {
      big.remove(k);
    }
    engine.peekJavaChapterBigVars().forEach((k, v) => big[k] = v);
    seed['__syBigVariables'] = big;
    return seed;
  }

  // ── 规则参数化求值（$N 分组 / {{...}} / @get:{...}）──

  /// 计算规则的生效状态：按参数段重建规则文本，再分割 `##` 正则替换段。
  ///
  /// 对齐 legado `SourceRule.makeUpRule`：分组参数从当前正则命中项的
  /// 分组数组取 `N` 号元素；内嵌表达式按规则/JS 求值；`@get:` 取变量。
  /// 不修改缓存的 [SourceRule]（跨元素复用），每次返回独立状态。
  _RuleState _makeUpRule(SourceRule sourceRule, dynamic result) {
    if (!sourceRule.hasParams) {
      return _RuleState(
        sourceRule.rule,
        sourceRule.replaceRegex,
        sourceRule.replacement,
        sourceRule.replaceFirst,
        sourceRule.templateMode,
      );
    }
    // 对齐 legado `AnalyzeRule.makeUpRule`（`while (index-- > 0)` +
    // `insert(0, …)`）：参数**从右向左**求值、结果前插。拼接后的文本左右
    // 顺序不变，但内嵌 JS / `@get:` 的副作用顺序与 legado 一致——右侧参数
    // 可读到左侧参数刚写入的变量（反之在 legado 里读不到）。
    final params = sourceRule.params;
    final pieces = List<String>.filled(params.length, '');
    for (var i = params.length - 1; i >= 0; i--) {
      final param = params[i];
      final type = param.type;
      if (type > 0) {
        // legado `(result as? List<String?>)?.run { if (size > regType) this[regType]?.let { insert } } ?: insert(ruleParam[index])`：
        // Kotlin 无 else 的 `if` 作表达式值为 Unit（非 null），所以只有
        // **result 不是 List** 才走 elvis 回落 `$N` 字面量；结果是 List 而该位
        // 为 null（或越界）时不插入任何内容（空段）。旧实现把 null 位也回落
        // 成原文 `$N`（审计 §104.3.3）。
        if (result is List) {
          if (result.length > type) {
            final group = result[type];
            if (group != null) pieces[i] = group.toString();
          }
        } else {
          pieces[i] = param.text;
        }
      } else if (type == RuleParam.innerType) {
        final expr = param.text.trim();
        if (_isRuleExpr(expr)) {
          pieces[i] = getString(expr);
        } else {
          pieces[i] = _formatJsNumberText(_evalJs(expr, result));
        }
      } else if (type == RuleParam.getType) {
        pieces[i] = get(param.text);
      } else {
        pieces[i] = param.text;
      }
    }
    final parts = pieces.join().split('##');
    return _RuleState(
      parts[0].trim(),
      parts.length > 1 ? parts[1] : '',
      parts.length > 2 ? parts[2] : '',
      parts.length > 3,
      false,
    );
  }

  /// 内嵌表达式是否为规则（而非 JS 表达式）。
  static bool _isRuleExpr(String expr) {
    return expr.startsWith('@') ||
        expr.startsWith('\$.') ||
        expr.startsWith('\$[') ||
        expr.startsWith('//');
  }

  /// JS 数值结果整型化：引擎把整数算式结果返回为 `19.0` 形式时去掉
  /// 小数位（URL 分页偏移等场景不能带 `.0`）。
  ///
  /// 注意：Legado 的 `%.0f` 分支只对「JS 结果是 Double 且为整数」生效，
  /// 这里拿到的是已字符串化的结果，无法区分「数值」与「恰好形如数值的
  /// 字符串」，因此不复刻科学计数法展开（审计 R2 的数值余量按有意差异
  /// 归档）——按字符串改写会把源返回的 `1e5` 一类 id 正文改坏。
  static String _formatJsNumberText(String s) {
    if (s.length > 2 && RegExp(r'^-?\d+\.0+$').hasMatch(s)) {
      return s.substring(0, s.indexOf('.'));
    }
    return s;
  }

  /// 节点 → JS 字面量：`{t:文本, h:内部HTML, ot:自身文本, a:属性表, o:外层HTML,
  /// u:页面地址, g:标签名, p:元素子序号路径, r:根序号}`，载荷为
  /// `{r:[根HTML...], els:[...]}`。由预置脚本的 `__javaElements` 包装成
  /// jsoup 风格对象：读取类方法直接取字面量，树遍历（parent/parents/
  /// siblings/next/prev/select/children）用「根 HTML + 路径」在沙箱内定位到
  /// 同一 jsoup DOM 节点（对应 legado 里 Rhino 直调 jsoup 的上下文语义）；
  /// 根 HTML 超体积上限时省略 r/p，遍历降级为空，其余读取不受影响。
  /// JSON 模式的元素额外带 `j`（原始对象）供字段直读。
  /// 元素 DOM 根 id（引擎内按 id 缓存解析后的整页/局部根，避免逐章搬运 HTML）。
  static int _nextElementRootId = 1;
  final Expando<int> _elementRootIds = Expando<int>();

  int _rootIdFor(Element e) => _elementRootIds[e] ??= _nextElementRootId++;

  String _elementsJsLiteral(List<dynamic> elements) {
    final base = redirectUrl ?? baseUrl ?? '';
    final rootIds = <int>[];
    final els = <Map<String, dynamic>>[];
    for (final e in elements) {
      if (e is Element) {
        final lit = <String, dynamic>{
          't': e.text.trim(),
          'h': e.innerHtml,
          'ot': e.nodes
              .whereType<Text>()
              .map((n) => n.text.trim())
              .where((s) => s.isNotEmpty)
              .join(' '),
          'a': <String, String>{
            for (final entry in e.attributes.entries)
              entry.key.toString(): entry.value,
          },
          'o': e.outerHtml,
          'u': base,
          'g': (e.localName ?? '').toLowerCase(),
        };
        final ctxPath = _elementContextPath(e);
        if (ctxPath != null) {
          final html = _cachedOuterHtml(ctxPath.root);
          final limit = ctxPath.local
              ? _jsElementLocalRootHardMax
              : _jsElementRootMax;
          if (html.length <= limit) {
            final id = _rootIdFor(ctxPath.root);
            _jsEngine?.ensureElementRoot(id, html);
            rootIds.add(id);
            lit['r'] = id;
            lit['p'] = ctxPath.path;
            if (ctxPath.local) lit['lr'] = 1;
          }
        }
        els.add(lit);
      } else if (e is Map) {
        els.add(<String, dynamic>{'t': e.toString(), 'j': e});
      } else {
        els.add(<String, dynamic>{'t': e?.toString() ?? ''});
      }
    }
    return jsonEncode(<String, dynamic>{'rk': rootIds, 'els': els});
  }

  /// 元素在沙箱侧的 DOM 定位上下文：根 HTML + 从根起算的子序号路径，
  /// 以及根是否为「局部根」（JS 侧 `lr` 标记）。
  ///
  /// 普通页面用整页 `<html>` 作根，保证 parents()/siblings() 完整祖先链。
  /// 超长页面（整页 HTML > [_jsElementRootMax]，如百万字符目录页）若放弃
  /// 上下文会让 parentNode() 链全断；改为从目标元素向上取最小必要祖先作
  /// 局部根：至少保留 5 级父链（常见 `parentNode()`×5 + `select` 规则），
  /// 并尽量扩到 8 级且不超过 [_jsElementLocalRootMax]，避免每次求值搬运
  /// 整页 HTML。游离/片段树返回 null。
  ({Element root, List<int> path, bool local})? _elementContextPath(Element e) {
    // chain 从内到外：chain[0]=e，chain.last=文档根下的顶层元素（通常是 html）；
    // chain[i].$2 是 chain[i] 在其父 chain[i+1] 中的元素子序号。
    final chain = <(Element, int)>[];
    Element cur = e;
    while (true) {
      final parent = cur.parentNode;
      if (parent == null) return null;
      final idx = parent.children.indexOf(cur);
      if (idx < 0) return null;
      chain.add((cur, idx));
      if (parent is Document) break;
      if (parent is Element) {
        cur = parent;
        continue;
      }
      return null;
    }
    final last = chain.length - 1;
    var j = last;
    if (_cachedOuterHtmlLength(chain[last].$1) > _jsElementRootMax) {
      if (last < 5) return null;
      j = 5;
      for (var k = 6; k <= last && k <= 8; k++) {
        if (_cachedOuterHtmlLength(chain[k].$1) > _jsElementLocalRootMax) {
          break;
        }
        j = k;
      }
      if (_cachedOuterHtmlLength(chain[j].$1) > _jsElementLocalRootHardMax) {
        return null;
      }
    }
    final path = <int>[];
    if (j == last) path.add(chain[last].$2);
    for (var k = j - 1; k >= 0; k--) {
      path.add(chain[k].$2);
    }
    return (root: chain[j].$1, path: path, local: j < last);
  }

  /// 单个规则载荷附带的根 HTML 体积上限（字符）；超限改用局部根。
  static const int _jsElementRootMax = 512 * 1024;

  /// 局部根优先扩张的体积上限（字符）；越小越省每次求值的序列化开销。
  static const int _jsElementLocalRootMax = 256 * 1024;

  /// 局部根硬上限：超长页面里 5 级祖先可能仍包含整卷甚至近整页体积
  /// （实测 1MB 级目录页），根 DOM 在引擎内按 id 只解析一次并缓存，
  /// 放宽上限换取 `parentNode()` 父链不断。
  static const int _jsElementLocalRootHardMax = 2 * 1024 * 1024;

  String _replaceRegex(String result, _RuleState st) {
    if (st.replaceRegex.isEmpty) return result;
    // 大输入计时面包屑：catastrophic 回溯会让本同步调用无限阻塞主 isolate，
    // 起始行即卡点证据（完成行缺失 = 卡在本次替换）。
    final watch = result.length >= 20000 ? (Stopwatch()..start()) : null;
    if (watch != null) {
      AppLog.instance.i('[书源JS] 替换规则开始 输入=${result.length} '
          '规则=${st.replaceRegex.length}字符');
    }
    String finish(String out) {
      if (watch != null) {
        AppLog.instance.i('[书源JS] 替换规则完成 输出=${out.length} '
            '耗时=${watch.elapsedMilliseconds}ms');
      }
      return out;
    }

    try {
      // Java→Dart 正则兼容：`(?i)` 内联标志、\Q..\E、占有量词、\p{In…} 等。
      // 翻译不了的（如反向引用）保持原样，求值失败仍走既有 catch。
      final compat = RegexCompat.translate(st.replaceRegex);
      final regex = RegExp(
        compat.pattern,
        caseSensitive: compat.caseSensitive,
        dotAll: compat.dotAll,
        multiLine: compat.multiLine,
        unicode: compat.unicode,
      );
      String expand(Match m) => _expandReplacement(m, st.replacement);
      if (st.replaceFirst) {
        // legado `##match##replace###`：只保留「首个匹配子串替换后」的结果，
        // 匹配之外的前后缀全部丢弃；无匹配则整条为空。此前按全串
        // replaceFirst 处理，合成封面/URL 规则会残留尾部（如 `...s.jpghtml`）。
        final m = regex.firstMatch(result);
        if (m == null) return finish('');
        return finish(expand(m));
      }
      return finish(result.replaceAllMapped(regex, expand));
    } catch (_) {
      try {
        if (st.replaceFirst) {
          // 与 legado 一致：正则编译失败或替换模板非法时，直接返回替换
          // 模板本身（`runCatching` 失败后 `return replacement`），不看
          // 原文里是否真的出现过该正则字面量。
          return finish(st.replacement);
        }
        return finish(result.replaceAll(st.replaceRegex, st.replacement));
      } catch (_) {
        return finish(result);
      }
    }
  }

  /// 展开 `##` 正则替换中的分组引用，对齐 Java `Matcher.replaceAll`：
  /// - `$N`（多位数字按 Java 规则增长：超过组数就停止增长，只剩首位仍
  ///   越界时抛错）
  /// - `${name}` 命名分组（`(?<name>…)`）
  /// - `\x`：反斜杠吃掉自己并原样输出下一字符（Java `Matcher.appendExpanded-
  ///   Replacement`：`\n` → `n`、`\.` → `.`、`\\` → `\`、`\$` → `$`）；
  ///   末尾孤立 `\` 抛 `IllegalArgumentException("character to be escaped is
  ///   missing")`，由调用方回退到「整条按字面量替换」。
  ///
  /// 组号真正越界时按 Java `Matcher` 抛错，由调用方回退到「整条按字面量
  /// 替换」——旧实现把越界组号吞成空串，输出既不是模板也不是原文。
  ///
  /// Dart 的字符串替换不展开 `$N`，须显式映射。
  static String _expandReplacement(Match m, String replacement) {
    if (!replacement.contains(r'$') && !replacement.contains(r'\')) {
      return replacement;
    }
    String groupAt(int idx) {
      if (idx == 0) return m.group(0) ?? '';
      if (idx <= m.groupCount) return m.group(idx) ?? '';
      throw ArgumentError('No group $idx');
    }

    final out = StringBuffer();
    var i = 0;
    while (i < replacement.length) {
      final ch = replacement[i];
      if (ch == r'\') {
        if (i + 1 >= replacement.length) {
          throw ArgumentError('character to be escaped is missing');
        }
        out.write(replacement[i + 1]);
        i += 2;
        continue;
      }
      if (ch == r'$' && i + 1 < replacement.length) {
        final next = replacement[i + 1];
        if (next == '{') {
          final end = replacement.indexOf('}', i + 2);
          if (end > i + 2) {
            final name = replacement.substring(i + 2, end);
            final asIndex = int.tryParse(name);
            if (RegExp(r'^[A-Za-z][A-Za-z0-9]*$').hasMatch(name)) {
              String? named;
              try {
                // 命名分组只存在于 RegExpMatch（Dart 的 Match 接口无此方法）。
                named = m is RegExpMatch ? m.namedGroup(name) : null;
              } catch (_) {
                named = null;
              }
              // Java：未知命名分组直接抛 IllegalArgumentException，整条
              // 替换回退成字面量；不再把 token 原样留在输出里。
              if (named == null) throw ArgumentError('No group with name $name');
              out.write(named);
              i = end + 1;
              continue;
            }
            if (asIndex != null) {
              out.write(groupAt(asIndex));
              i = end + 1;
              continue;
            }
            throw ArgumentError('invalid group name $name');
          }
          throw ArgumentError('named capturing group is missing trailing }');
        }
        if (next.codeUnitAt(0) >= 0x30 && next.codeUnitAt(0) <= 0x39) {
          var j = i + 1;
          while (j < replacement.length) {
            final c = replacement.codeUnitAt(j);
            if (c < 0x30 || c > 0x39) break;
            j++;
          }
          var digits = replacement.substring(i + 1, j);
          // Java Matcher 的组号增长规则：数字继续增长会超过组数时停止，
          // 只有首位本身越界才抛错（`$10` 有 ≥1 组时 = group1 + "0"）。
          while (digits.length > 1 && int.parse(digits) > m.groupCount) {
            digits = digits.substring(0, digits.length - 1);
            j--;
          }
          out.write(groupAt(int.parse(digits)));
          i = j;
          continue;
        }
        // Java：`$` 后既不是数字也不是 `{` → Illegal group reference。
        throw ArgumentError('Illegal group reference');
      }
      if (ch == r'$') {
        // 末尾孤立的 `$`：Java 抛「group index is missing」。
        throw ArgumentError('Illegal group reference: group index is missing');
      }
      out.write(ch);
      i++;
    }
    return out.toString();
  }

  String _getAbsoluteUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return baseUrl ?? '';
    // legado `NetworkUtils.getAbsoluteURL(redirectUrl, str)`：相对地址固定
    // 按响应最终 URL 解析；redirectUrl 缺失时保持相对形态（不回落到
    // baseUrl，否则会把本应判空的结果拼成看似合法的地址）。
    // 请求被 302 到其他目录时，按请求 URL 解析会把分页/子页链接拼到旧
    // 路径 → 404，目录只出首页。
    return absoluteUrl(redirectUrl, trimmed);
  }

  /// scheme 后紧邻 3 个以上斜杠（`https:////host/…`）：authority 为空，
  /// Dart Uri / Dio 直接报「No host specified」，折叠回 `scheme://`。
  /// 只收敛紧贴 scheme 的斜杠运行，不碰路径内部合法的 `//`。
  static final RegExp _schemeSlashRun =
      RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*:)/{3,}');

  static String _collapseSchemeSlashes(String url) {
    if (!url.contains('://')) return url;
    return url.replaceFirstMapped(_schemeSlashRun, (m) => '${m.group(1)}//');
  }

  /// 对照 legado `NetworkUtils.getAbsoluteURL(baseURL, relativePath)`：
  /// 绝对 URL / `data:` 原样返回、`javascript:` 归空，相对路径按 [base]
  /// 解析；[base] 为空时原样返回。
  ///
  /// URL 选项后缀 `,{...}`（method/body/headers 等）须原样保留：
  /// Uri.resolve 会把 `{`/`"` 百分号转义成 `%7B`/`%22`，AnalyzeUrl 识别不出
  /// 选项 → POST 退化为 GET → 空响应（百度小说等把目录/正文 POST 描述符
  /// 拼在 URL 里的 API 源，目录/正文恒为空）。
  static String absoluteUrl(String? base, String url) {
    var trimmed = url.trim();
    if (trimmed.startsWith('data:')) return trimmed;
    if (trimmed.startsWith('javascript')) return '';
    // 原始 JSON 文本里的转义斜杠 `\/`（正文规则失败走通用抽取时拿到的是
    // 未解码 JSON，图床地址形如 `https:\/\/host\/2026\/a.jpg`）要先还原：
    // 直接交给 Uri.resolve 会被当成 `https:` + 路径，拼出
    // `https:////host//2026//a.jpg`（无 host、请求必败）。
    if (trimmed.contains(r'\/')) {
      trimmed = trimmed.replaceAll(r'\/', '/');
    }
    // 绝对地址判定对齐 legado `String.isAbsUrl()`：只认 http:// / https://
    // （大小写不敏感）。旧实现 `startsWith('http')` 会把 `httpfoo:bar`、
    // `httpsx://…` 当成绝对地址原样返回。
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return _collapseSchemeSlashes(trimmed);
    }
    if (base == null || base.isEmpty) return trimmed;
    var pathPart = trimmed;
    var optionPart = '';
    final optionMatch = RegExp(r',\s*\{').firstMatch(trimmed);
    if (optionMatch != null) {
      pathPart = trimmed.substring(0, optionMatch.start);
      optionPart = trimmed.substring(optionMatch.start);
    }
    try {
      // legado `URL(baseURL.substringBefore(","))`：基址自带的 URL 选项
      // `,{...}` 不参与解析，否则 Uri.parse 会把选项当路径片段。
      final comma = base.indexOf(',');
      final baseForParse = comma >= 0 ? base.substring(0, comma) : base;
      final parsedBase = Uri.parse(baseForParse);
      final resolved = _collapseSchemeSlashes('${parsedBase.resolve(pathPart)}');
      return '$resolved$optionPart';
    } catch (_) {
      return trimmed;
    }
  }

  /// HTML 实体还原，对齐 legado `StringEscapeUtils.unescapeHtml4`：
  /// 命名实体仅还原 Apache HTML4 全集（252 项，区分大小写、不含 apos），
  /// HTML5 专有实体 / 大小写变体原样保留；数字实体按 Apache 语义解析
  /// （允许 0 与代理区码点，非法码点 > 0x10FFFF 抛 [ArgumentError]，
  /// 超出 int32 的溢出值视为解析失败、原样保留）。
  /// 数字实体允许缺分号（HTML4 规范：`&#123` 合法），命名实体要求分号
  /// 且必须命中 HTML4 表——第二条备选分支只收数字实体，并要求其后不是
  /// 字母数字（避免把 `&#123abc` 这类普通文本吃掉）。
  static final RegExp _entityPattern = RegExp(
      r'&(?:#\d+|#[xX][0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]*);'
      r'|&(?:#\d+|#[xX][0-9a-fA-F]+)(?![0-9a-zA-Z])');

  static String unescapeHtml(String str) {
    if (!str.contains('&')) return str;
    return str.replaceAllMapped(_entityPattern, (m) {
      final entity = m.group(0)!;
      // 缺分号的数字实体：按原文补一个分号再走统一解析。
      final body = entity.endsWith(';')
          ? entity.substring(1, entity.length - 1)
          : entity.substring(1);
      if (body.startsWith('#')) {
        final hex = body.length > 1 && (body[1] == 'x' || body[1] == 'X');
        final digits = body.substring(hex ? 2 : 1);
        final code = int.tryParse(digits, radix: hex ? 16 : 10);
        if (code == null || code > 0x7FFFFFFF) return entity;
        if (code > 0x10FFFF) {
          throw ArgumentError('Invalid Unicode code point: $code');
        }
        return String.fromCharCode(code);
      }
      final codePoint = html4NamedEntities[body];
      return codePoint == null ? entity : String.fromCharCode(codePoint);
    });
  }

  String _unescapeHtml(String str) => unescapeHtml(str);

  bool _isJsonString(String str) {
    final trimmed = str.trim();
    return (trimmed.startsWith('{') && trimmed.endsWith('}')) ||
        (trimmed.startsWith('[') && trimmed.endsWith(']'));
  }

  void _putAll(Map<String, String> map) {
    for (final entry in map.entries) {
      put(entry.key, getString(entry.value));
    }
  }
}

/// 规则求值期的生效状态：[SourceRule] 的规则串经内嵌表达式替换、
/// `##` 正则替换段分割后的最终形态。
class _RuleState {
  final String rule;
  final String replaceRegex;
  final String replacement;
  final bool replaceFirst;
  final bool templateMode;

  _RuleState(this.rule, this.replaceRegex, this.replacement, this.replaceFirst,
      this.templateMode);
}
