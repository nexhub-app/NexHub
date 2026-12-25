/// JS 沙箱引擎：执行书源内嵌的 `@js` / `<js>` 脚本。
///
/// 运行时按平台分派（lib/core/js/js_runtime_factory.dart）：安卓/桌面走
/// flutter_js（QuickJS/JavaScriptCore），鸿蒙走随 HAP 打包的 QuickJS 原生桥。
/// 全局 `java` 对象由 java_extensions.dart 预置（P0 第一梯队：纯计算族），
/// toast/log/put 经排空协议回传宿主。
library;

import 'dart:convert';

import '../../../core/js/js_runtime.dart';
import '../../../core/js/js_runtime_factory.dart';

import '../../../core/novel/novel_chinese_converter.dart';
import '../../../core/utils/app_log.dart';
import '../../../core/utils/utf16_sanitizer.dart';
import 'asymmetric_crypto_host.dart';
import 'charset_codec_host.dart';
import 'java_extensions.dart';
import 'js_syntax_compat.dart';
import 'jsoup_dom.dart';
import 'source_context.dart';

/// JS 求值结果：成功时 [error] 为 null；失败时 [value] 为空串、[error]
/// 为 QuickJS 错误文本（供发现脚本等上层以可见错误态呈现，而非静默空）。
class JsEvalOutcome {
  final String value;
  final String? error;

  const JsEvalOutcome(this.value, {this.error});
}

/// 「有无覆盖值」三态求值结果（legado `eval(...)?.toString()` 语义）：
/// - [failed] 为 true：脚本异常（调用方保留原值）；
/// - [value] 为 null：脚本返回 `null`/`undefined`（不覆盖）；
/// - [value] 非 null：覆盖值（**含空串**，legado 对任何非 null 值都覆盖）。
class JsNullableOutcome {
  final String? value;
  final bool failed;
  final String? error;

  const JsNullableOutcome({this.value, this.failed = false, this.error});

  static const JsNullableOutcome absent = JsNullableOutcome();

  static JsNullableOutcome failure([String? error]) =>
      JsNullableOutcome(failed: true, error: error);
}

/// 绑定注入用的原始 JS 表达式：宿主直接把 `var x = <expr>;` 写入沙箱，
/// 不做字符串化（jsoup 元素包装等对象绑定依赖它，见 AnalyzeRule._evalJs）。
class RawJs {
  final String expr;

  const RawJs(this.expr);
}

/// 一次结构化求值的结果（[failed] 区分「脚本抛错」与「返回空值」）。
class JsStructuredOutcome {
  const JsStructuredOutcome(this.value, {this.failed = false, this.error});

  /// 结构化完成值：JSON 可表达的 Map/List/num/String，或 null。
  final dynamic value;

  /// 脚本是否抛错（错误文本见 [error]）。
  final bool failed;

  final String? error;
}

/// jsLib 执行结果（决定本轮主脚本是否执行）。
enum _JsLibState {
  /// 全部库执行成功，可以继续主脚本。
  applied,

  /// 库脚本还在下载/待抓取，本轮阻断主脚本，settle 后重放。
  pending,

  /// 某个库执行失败，本轮阻断主脚本（基准在库阶段抛错）。
  failed,
}

/// 主预置脚本没能建立 `global.source` 时的最小兜底（见 [_injectPrelude]）。
///
/// 只提供脚本最常用的读接口：getKey / getTag / getVariable / get / getLoginInfo
/// 读上下文；写接口除写入 `__syRuleWrites` 覆盖层外，还按预置脚本同款格式登记
/// `__syop_*` 操作（`__javaVars`），保证 `putVariable/put` 的写入能随本轮排空
/// 真正落库——只写覆盖层会在下一次求值（ctx 重新注入）时丢掉。
const String _sourceShimPrelude = r"""
(function (g) {
  // `null` 也算缺失：脚本里 `source = null` 之后 typeof 得到 "object"，
  // 只判 undefined 会让兜底静默跳过，后面 `source.getVariable(...)` 直接
  // TypeError: cannot read property of null。
  if (typeof g.source !== 'undefined' && g.source !== null) return;
  function ctx() { return g.__shuyuanCtx || {}; }
  function writes() {
    return g.__syRuleWrites || (g.__syRuleWrites = { vars: {}, cache: {}, cacheDel: [] });
  }
  function op(name, a, b) {
    try {
      if (typeof g.__syCheckDeadline === 'function') g.__syCheckDeadline();
      var v = g.__javaVars;
      if (!v || typeof v !== 'object') { v = {}; g.__javaVars = v; }
      // 与主预置 `syOp` 共用 `__syopSeq` 与 `__syop_<n>` 键名：独立计数器
      // 会与主预置同号（都从 1 起）互相覆盖，降级路径上源变量/副作用静默
      // 丢失（审计 §110.3.2）。
      var n = (g.__syopSeq = (g.__syopSeq || 0) + 1);
      v['__syop_' + n] = JSON.stringify({
        op: name,
        a: a == null ? '' : a,
        b: b == null ? '' : b,
        n: n
      });
    } catch (e) {}
  }
  g.source = {
    getKey: function () { var c = ctx(); return c.sourceKey || c.sourceId || ''; },
    getTag: function () { var m = ctx().sourceMeta || {}; return m.bookSourceName == null ? '' : String(m.bookSourceName); },
    getVariable: function (k) {
      var w = writes();
      var t = (ctx().temporaryVars || {});
      if (k == null || k === '') {
        return w.vars['__variable'] !== undefined ? w.vars['__variable']
            : (t['__variable'] !== undefined ? t['__variable'] : ((ctx().sourceVars || {})['__variable'] || ''));
      }
      var key = String(k);
      if (w.vars[key] !== undefined) return w.vars[key];
      if (t[key] !== undefined) return t[key];
      var v = (ctx().sourceVars || {})[key];
      return v == null ? '' : v;
    },
    setVariable: function (v) {
      var s = v == null ? '' : String(v);
      writes().vars['__variable'] = s;
      op('sourceVar', '__variable', s);
    },
    putVariable: function (k, v) {
      var w = writes();
      if (arguments.length < 2) {
        var s = k == null ? '' : String(k);
        w.vars['__variable'] = s;
        op('sourceVar', '__variable', s);
      } else {
        var key = String(k);
        var val = v == null ? '' : String(v);
        w.vars[key] = val;
        op('sourceVar', key, val);
      }
    },
    get: function (k) { var v = (ctx().sourceVars || {})['__v:' + String(k)]; return v == null ? '' : v; },
    put: function (k, v) {
      var s = v == null ? '' : String(v);
      writes().vars['__v:' + String(k)] = s;
      op('sourceVar', '__v:' + String(k), s);
      return s;
    },
    getLoginInfo: function (k) { var v = (ctx().loginInfo || {})[String(k)]; return v == null ? '' : v; }
  };
})(globalThis);
""";

class JsEngine {
  NexJsRuntime? _runtime;
  /// 是否已注入全局预置脚本（繁简转换 t2s()/s2t() + java.* 第一梯队）。
  ///
  /// 只有「注入完成且 `source` 可用」才置真；失败时下次求值重试。
  bool _preludeInjected = false;

  /// 正在注入（防止 `runtime` getter 重入期间再次进来）。
  bool _injecting = false;

  /// 已尝试注入的次数（上限 [_preludeMaxAttempts]，避免每次求值都重灌 60KB）。
  int _preludeAttempts = 0;

  static const int _preludeMaxAttempts = 3;

  /// 上一轮 eval 中 `java.put` 写入的变量（takeJavaVars 取走并清空）。
  Map<String, String> _lastJavaVars = const {};

  /// 上一轮 eval 中 `java.put(k, null)` 请求删除的键（legado
  /// `putVariable(key, null)` 语义；takeJavaDeletedVars 取走并清空）。
  Set<String> _lastJavaDeletedVars = const {};

  /// §185 R64-01：上一轮 eval 的 `java.put` 完整写入日志，元素为
  /// `[seq, key, value]`（value=null 表示删除；与 ruleCall / syOp 共用
  /// `__syopSeq` 单调序号）。保留同键中间值，供规则桥按 get op 序号还原
  /// 「get 前/后 put」及「put A → get → put B → get」的真实状态。
  List<List<dynamic>> _lastJavaPutLog = const [];

  /// §186 R65-02：是否把「变量值层」syOp（bookVar/bookBigVar/bookField/
  /// sourceVar 及其删除）延迟到规则桥按序号回放时再应用到 ctx。
  /// 仅 AnalyzeRule 规则桥（`_evalJsWithRuleBridge`，javaSeed!=null）置 true；
  /// 直接 `eval` 的调用方保持默认 false（drain 时立即应用，行为不变）。
  bool deferSyValueOps = false;

  /// 本轮排空出来、尚未应用到 ctx 的变量值层 syOp（按 `n` 升序）。
  List<Map<String, dynamic>> _pendingValueOps = const [];

  /// 变量值层 syOp 类型：只改 ctx 的值表（bookVars/bookBigVars/bookInfo/
  /// sourceVars），不触发网络/UI/缓存等副作用。
  static bool isDeferredValueOp(String op) =>
      op == 'bookVar' ||
      op == 'bookVarDel' ||
      op == 'bookBigVar' ||
      op == 'bookBigVarDel' ||
      op == 'bookField' ||
      op == 'sourceVar' ||
      op == 'sourceVarDel';

  /// 只读查看本轮待应用的变量值层 syOp（`n` 升序，不消费）。
  List<Map<String, dynamic>> peekPendingValueOps() => _pendingValueOps;

  /// 取走并清空待应用的变量值层 syOp。
  List<Map<String, dynamic>> takePendingValueOps() {
    final taken = _pendingValueOps;
    _pendingValueOps = const [];
    return taken;
  }

  /// 上一轮 eval 结束时 JS `chapter.variableMap` 的快照（脚本直改变量或
  /// java.put 都会体现；takeJavaChapterVars 取走并清空）。
  Map<String, String> _lastJavaChapterVars = const {};

  /// 上一轮 eval 中 `chapter.putVariable(k, null)` 删除的键
  /// （`chapter.__syDeleted`；takeJavaChapterDeleted 取走并清空）。
  Set<String> _lastJavaChapterDeleted = const {};

  /// 上一轮 eval 结束时 JS `chapter.__syBigVariables` 的快照（章节大变量表，
  /// legado `RuleBigDataHelp` 的章节级存储）。
  Map<String, String> _lastJavaChapterBigVars = const {};

  /// 上一轮 eval 中从大变量表删除的键（`__syBigDeleted`）。
  Set<String> _lastJavaChapterBigDeleted = const {};

  /// 已预执行的 jsLib 内容（同引擎同内容去重）。
  String? _jsLibApplied;

  /// jsLib 执行未成功（下载未就绪或首库失败）时置位：上一次尝试可能已把
  /// 前几个库的全局写进运行时，下次尝试前必须先重建干净作用域，否则重试
  /// 会在旧定义上叠加（审计 R29-15/R29-16）。
  bool _jsLibDirty = false;

  /// 已经为哪份 jsLib 内容做过一次「干净作用域重试」。
  ///
  /// 库脚本执行失败时第一次重试前会重建运行时（丢掉部分全局）；同一份内容
  /// 再次失败就不再重建——否则一个永久失败的库会让每次求值都重灌预置脚本。
  String? _jsLibCleanRetryFor;

  /// 上一轮求值注入的绑定键。`var k = …` 落在全局，跨轮不会自动消失；
  /// legado 每次求值都用独立 bindings 作用域，缺失的键在读到时是未定义
  ///（审计 R29-13）。这里按差集把上一轮多出来的键置回 undefined。
  Set<String> _lastBindingKeys = const <String>{};

  /// formatJs 整轮共享顶层声明的作用域（R57-01）。
  ///
  /// legado 整份目录在同一个 ScriptBindings 作用域里执行 formatJs：章与章
  /// 之间 `var`/`function` 声明互相可见，整轮结束后作用域销毁。NexHub 引擎
  /// 按源池化，必须显式划界：开启后第一次求值（jsLib 应用、绑定注入完毕）
  /// 记录全局基线，结束时撤掉此间新增的声明。
  bool _sharedTopLevelScope = false;
  Set<String>? _sharedScopeBaseline;

  /// 最近一次顶层求值的完成值是否为 undefined/null（R57-01 evalNullable
  /// 用它区分「空值」与脚本返回的空串）。
  bool _lastEvalNullish = false;

  /// 预置脚本/引擎自管的全局名：不参与跨轮绑定清理。
  static const Set<String> _reservedGlobals = <String>{
    'java',
    'source',
    'cookie',
    'cache',
    'book',
    '__syBookProxy',
  };

  /// 当前求值的截止时间（重建运行时的场景需要重新登记原生中断）。
  DateTime? _activeEvalDeadline;

  /// 当前同步求值的进入深度：QuickJS 同步求值不能重入（同一次求值内
  /// 再调 evaluate 会让原生桥的状态互踩）。正常恒为 0/1；>1 说明有
  /// 异步桥回调或重放路径重入了求值，记日志便于定位卡死现场。
  int _evalDepth = 0;

  /// [_evalTopLevel] 暂存完成值用的全局槽位序号（每次求值独立槽名，
  /// 防止脚本内重入求值覆盖外层结果）。
  int _evalResultSeq = 0;

  /// 已推送进 JS 全局的重放缓存键（增量同步用，避免整表重灌）。
  final Set<String> _syncedAjaxKeys = <String>{};
  final Set<String> _syncedAjaxBytesKeys = <String>{};
  final Set<String> _syncedAjaxMetaKeys = <String>{};
  final Set<String> _syncedWebviewKeys = <String>{};
  final Set<String> _syncedBrowserAwaitKeys = <String>{};
  final Set<String> _syncedVerificationKeys = <String>{};
  final Set<String> _syncedFileOpKeys = <String>{};

  // ── 按源复用 ──
  //
  // 书源解析是「一源多阶段、一阶段多规则」的密集调用：搜索列表逐条目、
  // 目录逐页、正文逐章都会求值规则。旧实现每个 AnalyzeRule 新建一个
  // JsEngine → 重建 QuickJS 运行时 + 重跑三段预置脚本（~40KB），且从不
  // dispose（原生句柄泄漏）。这里按 sourceId 池化，上限 [_poolLimit]，
  // 超限淘汰最早创建的实例（先摘出池再 dispose，避免自引用死循环）。
  static const int _poolLimit = 8;
  static final Map<String, JsEngine> _pool = <String, JsEngine>{};

  /// 取（或创建）某书源专属引擎；[sourceId] 为空时返回独立实例（不池化）。
  static JsEngine forSource(String? sourceId) {
    if (sourceId == null || sourceId.isEmpty) return JsEngine();
    final exist = _pool[sourceId];
    if (exist != null) return exist;
    if (_pool.length >= _poolLimit) {
      final oldest = _pool.keys.first;
      _pool.remove(oldest)?.dispose();
    }
    final engine = JsEngine();
    _pool[sourceId] = engine;
    return engine;
  }

  /// 清空某源 JS 侧重放缓存；该源还没有池化引擎时为空操作（不新建）。
  static void resetReplayCachesFor(String sourceId) {
    _pool[sourceId]?.resetReplayCaches();
  }

  /// 丢弃某源引擎（源删除/重载时调用）。
  static void evict(String sourceId) {
    _pool.remove(sourceId)?.dispose();
  }

  /// 测试隔离：释放全部池化引擎。
  static void resetPoolForTest() {
    final engines = List<JsEngine>.from(_pool.values);
    _pool.clear();
    for (final engine in engines) {
      engine.dispose();
    }
  }

  NexJsRuntime get runtime {
    if (_runtime == null) {
      _runtime = createJsRuntime();
      _injectPrelude();
    }
    return _runtime!;
  }

  /// 取运行时（不存在则创建），但**不**触发预置注入。
  ///
  /// 预置注入流程自身必须用这个入口：走 [runtime] getter 会形成
  /// 「getter → _injectPrelude → getter」递归，且 `_runtime!` 在首次求值时
  /// 为 null 会抛异常——异常被注入流程的 catch 吞掉后，`_preludeInjected`
  /// 仍为假、`_preludeAttempts` 却被白白消耗，重试次数耗尽后预置脚本
  /// 永不注入，`source` 就永远缺失（发现页报 source is not defined）。
  NexJsRuntime _ensureRuntime() => _runtime ??= createJsRuntime();

  /// 注入全局预置脚本：繁简转换（`t2s/s2t`）+ java.* 第一梯队桥
  /// （[javaExtensionsJsPrelude]，定义全局 `java` 对象）。
  /// QuickJS 同一运行时的全局声明跨 eval 持久，注入一次即可。
  ///
  /// 只有「走完全程且 `source` 真的可用」才算注入完成：任一段中途抛错时保持
  /// 未完成状态，下一次求值会重试（上限 [_preludeMaxAttempts] 次）。旧实现
  /// 一进来就把标记置真，首次注入撞上刚重建/已释放的运行时就会**永久**没有
  /// 预置脚本——所有书源脚本连带 `source is not defined`，且日志只有一条
  /// 「检查失败」看不出所以然。
  void _injectPrelude() {
    if (_preludeInjected || _injecting) return;
    if (_preludeAttempts >= _preludeMaxAttempts) return;
    _injecting = true;
    _preludeAttempts++;
    try {
      // 先确保运行时存在：本方法可能在 `runtime` getter 之外的入口被调用
      // （求值前的补注入），此时 `_runtime` 可能还是 null。
      final NexJsRuntime rt = _ensureRuntime();
      // 第一步就发布一个可用的 `source`：书源脚本里 `source.getKey()` /
      // `source.getVariable()` 是最常见的入口，一旦 `source` 不存在就整段
      // ReferenceError（用户反馈「打开源/发现页报 source is not defined」）。
      // 兜底对象是幂等的：后面真正的预置脚本会把 `global.source` 覆盖成完整实现，
      // 覆盖失败（脚本中途抛错）时也仍留着一个能用的最小版本。
      try {
        rt.evaluate(_sourceShimPrelude);
      } catch (e) {
        AppLog.instance.w('[书源JS] source 预发布失败: $e');
      }
      _injectSection('繁简转换', chineseConverterJsPrelude);
      _injectSection('java.* 桥', javaExtensionsJsPrelude);
      // 设备时区名：`SimpleDateFormat` 的 `z` 与 `Date.toString()` 要输出
      // 设备默认时区的显示名（Java 口径）。取不到时留空串，脚本侧退成
      // `GMT+08:00`（审计 §78）。
      _injectSection('设备时区', _timezonePrelude());
      _injectSection('注入对象', sourceContextJsPrelude);
      // 兜底：主预置脚本若在 `global.source = source` 之前中断，脚本里
      // `source.getKey()` 会直接变成 ReferenceError。这里检测并补一个最小
      // 可用实现，保证 `source` 永不缺失；同时留日志便于定位真因。
      _ensureSourceGlobal();
      // org.jsoup.Jsoup.parse + 最小 DOM/CSS 选择器（Rhino 直调 jsoup 的
      // 脚本面）。依赖上方预置脚本已建立 global.org.jsoup.Jsoup。
      _injectSection('jsoup DOM', jsoupDomJsPrelude);
      _preludeInjected = _sourceAvailable();
      if (!_preludeInjected) {
        AppLog.instance.w('[书源JS] 预置脚本注入未完成（第 $_preludeAttempts 次），'
            '下次求值重试');
      }
    } catch (e) {
      // 运行时创建失败：不算「已尝试完」，下一次求值重建后再试。
      _preludeAttempts--;
      AppLog.instance.e('[书源JS] 预置脚本注入失败（运行时不可用）: $e');
    } finally {
      _injecting = false;
    }
  }

  /// 设备时区名 → JS 全局 `__syTzName`（`z` / `Date.toString()` 用）。
  ///
  /// 系统报什么用什么（Android/iOS 多为 `CST`、Windows 可能是全名）；
  /// 取不到时留空串，脚本侧按偏移输出 `GMT+08:00`。
  static String _timezonePrelude() {
    var name = '';
    try {
      name = DateTime.now().timeZoneName;
    } catch (_) {
      name = '';
    }
    return 'globalThis.__syTzName = ${jsonEncode(name)};';
  }

  /// 注入一段预置脚本并记录失败原因（错误文本进运行日志，便于定位）。
  void _injectSection(String name, String code) {
    try {
      final result = _ensureRuntime().evaluate(code);
      if (result.isError) {
        AppLog.instance
            .e('[书源JS] $name 预置脚本注入失败: ${result.stringResult}');
      }
    } catch (e) {
      AppLog.instance.e('[书源JS] $name 预置脚本注入异常: $e');
    }
  }

  /// `source` 是否可用（判据见 [_ensureSourceGlobal]）。
  bool _sourceAvailable() {
    // 运行时还没创建：不算「缺失」——[runtime] getter 首次建立时会注入预置。
    final NexJsRuntime? rt = _runtime;
    if (rt == null) return true;
    try {
      final check = rt.evaluate('(typeof globalThis.source === "undefined" || '
          'globalThis.source === null) ? 1 : 0');
      if (check.isError) return false;
      return check.stringResult.trim() == '0';
    } catch (_) {
      return false;
    }
  }

  /// 确保 JS 全局 `source` 可用（缺失时注入 [_sourceShimPrelude]）。
  ///
  /// 判据见 [_sourceAvailable]：三元表达式回 `1`/`0` 而不是比较 `typeof` 的
  /// 字符串结果（不同运行时对字符串是否带引号的呈现不一致，直接比较会漏判，
  /// 兜底看起来「没生效」）。检查本身报错时也按缺失处理——多注入一次幂等的
  /// 兜底对象，好过脚本里 `source` 直接 ReferenceError。
  void _ensureSourceGlobal() {
    // 运行时不存在时不在这里创建：交给 [runtime] getter 走完整首轮注入，
    // 避免「只补了 source 桩、完整预置（java/jsoup）没注入」的半成品状态。
    final NexJsRuntime? rt = _runtime;
    if (rt == null) return;
    if (_sourceAvailable()) return;
    try {
      rt.evaluate(_sourceShimPrelude);
      AppLog.instance
          .w('[书源JS] 预置脚本未建立 source，已注入最小实现 ${_engineTag()}');
    } catch (e) {
      AppLog.instance.e('[书源JS] source 兜底注入失败 ${_engineTag()}: $e');
    }
  }

  /// 日志用的引擎标识（池化引擎按源复用，排查时必须知道是哪个源）。
  String _engineTag() {
    final sid = ShuyuanSourceContext.current?.sourceId;
    if (sid != null && sid.isNotEmpty) return '(源 $sid)';
    for (final entry in _pool.entries) {
      if (identical(entry.value, this)) return '(源 ${entry.key})';
    }
    return '(独立实例)';
  }

  /// 显式确保 `source` / `java` 等预置全局可用（幂等）。
  ///
  /// 给「直接 eval 一段源脚本」的入口用（发现分类脚本、源页面桥、选项栏
  /// action）：这些调用不像规则求值那样有上下文兜底，一旦运行时里缺预置，
  /// 脚本第一句就是 `ReferenceError: source is not defined`，且上层只看到
  /// 一行错误文本、没有日志。这里在求值前把状态摆正，并允许重置重试预算
  /// （入口调用频次低，不会被滥用）。
  void ensureGlobals() {
    if (!_preludeInjected) {
      _preludeAttempts = 0;
      _injectPrelude();
    }
    if (!_sourceAvailable()) _ensureSourceGlobal();
  }

  /// 非规则入口（源 header `@js:` / 发现脚本等）里基准把 `java` 绑成
  /// `BaseSource`：`java.put/get` 就是 `v_<sourceKey>_<key>` 源变量（本实现
  /// `__v:` 命名空间）。种子只暴露该命名空间给 `__javaVars`；其余源变量
  /// 走 `source.get/put` 通道（审计 §127.3.1）。
  static Map<String, String> baseSourceVarSeed(ShuyuanSourceContext? ctx) {
    if (ctx == null || ctx.sourceVars.isEmpty) return const <String, String>{};
    final out = <String, String>{};
    ctx.sourceVars.forEach((k, v) {
      if (k.startsWith('__v:') && k.length > 4) out[k.substring(4)] = v;
    });
    return out;
  }

  /// 排空 BaseSource 入口的 `java.put/delete` 并回写 `__v:` 源变量。
  void drainBaseSourceVars(
      ShuyuanSourceContext? ctx, Map<String, String> seed) {
    final vars = takeJavaVars();
    final deleted = takeJavaDeletedVars();
    if (ctx == null) return;
    var changed = false;
    vars.forEach((k, v) {
      if (seed[k] != v) {
        ctx.sourceVars['__v:$k'] = v;
        changed = true;
      }
    });
    for (final k in deleted) {
      if (ctx.sourceVars.remove('__v:$k') != null) changed = true;
    }
    if (changed) {
      ctx.markSourceVarsDirty();
      ctx.persistIfNeeded();
    }
  }

  /// 取走上一轮 eval 中脚本经 `java.put` 写入的变量（取后清空）。
  /// 仅变量表持有方（AnalyzeRule）需要调用；未调用即丢弃。
  Map<String, String> takeJavaVars() {
    final taken = _lastJavaVars;
    _lastJavaVars = const {};
    return taken;
  }

  /// 只读查看上一轮 eval 的 `__javaVars` 清理后快照（不清空），供规则桥在
  /// 宿主解析 `@get`/`java.get` 前同步 `java.put` 的写入（§157 R41-02）。
  Map<String, String> peekJavaVars() => Map<String, String>.from(_lastJavaVars);

  /// 只读查看上一轮 `java.put(k,null)` 删除集（不清空）。
  Set<String> peekJavaDeletedVars() =>
      Set<String>.from(_lastJavaDeletedVars);

  /// §185 R64-01：只读查看上一轮 `java.put` 完整写入日志（`[seq, key, value]`）。
  List<List<dynamic>> peekJavaPutLog() =>
      _lastJavaPutLog.map(List<dynamic>.of).toList(growable: false);

  /// §186 R65-03：只读查看上一轮 eval 结束时 JS `chapter.variableMap`
  /// 快照（不清空）。嵌套 `_evalJs` 重建 chapter 绑定时用它覆盖宿主实体
  /// 旧值，避免外层脚本刚写入的章节变量在嵌套求值里读不到。
  Map<String, String> peekJavaChapterVars() =>
      Map<String, String>.from(_lastJavaChapterVars);

  /// §186 R65-03：只读查看上一轮 `chapter.putVariable(k, null)` 删除集。
  Set<String> peekJavaChapterDeleted() =>
      Set<String>.from(_lastJavaChapterDeleted);

  /// §186 R65-03：只读查看上一轮末尾 JS `chapter.__syBigVariables` 快照。
  Map<String, String> peekJavaChapterBigVars() =>
      Map<String, String>.from(_lastJavaChapterBigVars);

  /// §186 R65-03：只读查看上一轮章节大变量删除集。
  Set<String> peekJavaChapterBigDeleted() =>
      Set<String>.from(_lastJavaChapterBigDeleted);

  /// §186 R65-04：把当前「上一轮排空快照」整体打包保存（深拷贝）。
  ///
  /// 外层解析规则 op 时可能重入 `_evalJs`（嵌套求值），嵌套的 drain 会
  /// 覆盖这些引擎级字段；外层在 `_resolveJavaRuleOpGuarded` 前后保存/恢复
  /// 自己的快照，避免嵌套结果在外层尾部被当作外层结果回写。
  Map<String, dynamic> saveJavaDrainSnapshot() => <String, dynamic>{
        'vars': Map<String, String>.from(_lastJavaVars),
        'deleted': Set<String>.from(_lastJavaDeletedVars),
        'putLog':
            _lastJavaPutLog.map(List<dynamic>.of).toList(growable: false),
        'chapterVars': Map<String, String>.from(_lastJavaChapterVars),
        'chapterDeleted': Set<String>.from(_lastJavaChapterDeleted),
        'chapterBigVars': Map<String, String>.from(_lastJavaChapterBigVars),
        'chapterBigDeleted':
            Set<String>.from(_lastJavaChapterBigDeleted),
        'pendingValueOps':
            List<Map<String, dynamic>>.from(_pendingValueOps),
      };

  /// §186 R65-04：还原 [saveJavaDrainSnapshot] 保存的快照。
  void restoreJavaDrainSnapshot(Map<String, dynamic> snapshot) {
    _lastJavaVars =
        Map<String, String>.from(snapshot['vars'] as Map);
    _lastJavaDeletedVars =
        Set<String>.from(snapshot['deleted'] as Set);
    _lastJavaPutLog = (snapshot['putLog'] as List)
        .map((e) => List<dynamic>.of(e as List))
        .toList(growable: false);
    _lastJavaChapterVars =
        Map<String, String>.from(snapshot['chapterVars'] as Map);
    _lastJavaChapterDeleted =
        Set<String>.from(snapshot['chapterDeleted'] as Set);
    _lastJavaChapterBigVars =
        Map<String, String>.from(snapshot['chapterBigVars'] as Map);
    _lastJavaChapterBigDeleted =
        Set<String>.from(snapshot['chapterBigDeleted'] as Set);
    _pendingValueOps =
        List<Map<String, dynamic>>.from(
            (snapshot['pendingValueOps'] as List?) ?? const []);
  }

  /// 取走上一轮 eval 中 `java.put(k, null)` 请求删除的键（取后清空）。
  Set<String> takeJavaDeletedVars() {
    final taken = _lastJavaDeletedVars;
    _lastJavaDeletedVars = const {};
    return taken;
  }

  /// 读取 JS 全局表达式的字符串结果（不注入种子、不派发排空/绑定重置）：
  /// 供 AnalyzeUrl 读取 URL 求值期 `java.url/headerMap/initUrl` 的写回状态。
  String? evalGlobalExpr(String expr) {
    final rt = _runtime;
    if (rt == null) return null;
    try {
      final r = rt.evaluate(expr);
      if (r.isError) return null;
      return r.stringResult;
    } catch (_) {
      return null;
    }
  }

  /// 取走上一轮 eval 结束时 JS `chapter.variableMap` 的变量快照（取后清空）。
  /// 当前未绑定章节时返回空表。
  Map<String, String> takeJavaChapterVars() {
    final taken = _lastJavaChapterVars;
    _lastJavaChapterVars = const {};
    return taken;
  }

  /// 取走上一轮 eval 中 `chapter.putVariable(k, null)` 删除的键（取后清空）。
  Set<String> takeJavaChapterDeleted() {
    final taken = _lastJavaChapterDeleted;
    _lastJavaChapterDeleted = const {};
    return taken;
  }

  /// 取走上一轮 eval 的章节大变量表快照与删除集（取后清空）。
  ({Map<String, String> vars, Set<String> deleted}) takeJavaChapterBigVars() {
    final vars = _lastJavaChapterBigVars;
    final deleted = _lastJavaChapterBigDeleted;
    _lastJavaChapterBigVars = const {};
    _lastJavaChapterBigDeleted = const {};
    return (vars: vars, deleted: deleted);
  }

  /// 把宿主已抓取、JS 侧还没有的 ajax 响应增量推给全局 `__ajaxCache`。
  ///
  /// 只推新增键：一轮 settle 通常只填 1–N 个请求，避免把整表重新序列化
  /// 进 JS 源码（旧实现把 ajaxCache 放进每轮 ctx 种子，长目录 O(n²)）。
  void _pushAjaxDeltas(Map<String, String> cache) {
    _pushDeltas('__ajaxCache', cache, _syncedAjaxKeys);
  }

  /// `bodyAsBytes` 的二进制重放（base64）同样增量推送。
  void _pushAjaxBytesDeltas(Map<String, String> cache) {
    _pushDeltas('__ajaxBytesCache', cache, _syncedAjaxBytesKeys);
  }

  /// 响应元数据（状态码/响应头/最终 URL）同样增量推送。
  void _pushAjaxMetaDeltas(Map<String, String> cache) {
    _pushDeltas('__ajaxMetaCache', cache, _syncedAjaxMetaKeys);
  }

  /// `java.webView` 的重放结果（整页 HTML）同样增量推送。
  void _pushWebviewDeltas(Map<String, String> cache) {
    _pushDeltas('__webviewCache', cache, _syncedWebviewKeys);
  }

  /// `java.startBrowserAwait` 的宿主响应（JSON 载荷）增量推送。
  void _pushBrowserAwaitDeltas(Map<String, String> cache) {
    _pushDeltas('__browserAwaitCache', cache, _syncedBrowserAwaitKeys);
  }

  /// `java.getVerificationCode` 的用户输入值增量推送。
  void _pushVerificationDeltas(Map<String, String> cache) {
    _pushDeltas('__verificationCodeCache', cache, _syncedVerificationKeys);
  }

  /// 文件/归档族本地运算结果（解压条目/包内文件/文本解码）增量推送。
  void _pushFileOpDeltas(Map<String, String> cache) {
    _pushDeltas('__fileOpCache', cache, _syncedFileOpKeys);
  }

  void _pushDeltas(
    String globalName,
    Map<String, String> cache,
    Set<String> synced,
  ) {
    if (cache.isEmpty) return;
    final delta = <String, String>{};
    for (final entry in cache.entries) {
      if (synced.add(entry.key)) delta[entry.key] = entry.value;
    }
    if (delta.isEmpty) return;
    try {
      runtime.evaluate(
          'Object.assign(globalThis.$globalName || '
          '(globalThis.$globalName = Object.create(null)), ${jsonEncode(delta)});');
    } catch (_) {
      // 推送失败：撤销标记，下一轮重试。
      for (final key in delta.keys) {
        synced.remove(key);
      }
    }
  }

  /// 清空 JS 侧重放缓存（ajax + webview + 交互）。每个解析阶段开始时调用，
  /// 配合宿主 `ctx.clearStageCaches()`，防止缓存跨阶段无限增长。
  void resetReplayCaches() {
    _clearSyncedCaches();
    if (_runtime == null) return;
    try {
      _runtime!.evaluate(
          'globalThis.__ajaxCache = Object.create(null);'
          'globalThis.__ajaxBytesCache = Object.create(null);'
          'globalThis.__ajaxMetaCache = Object.create(null);'
          'globalThis.__webviewCache = Object.create(null);'
          'globalThis.__browserAwaitCache = Object.create(null);'
          'globalThis.__verificationCodeCache = Object.create(null);'
          'globalThis.__fileOpCache = Object.create(null);'
          // 字符集编解码缓存按内容寻址，但逐章签名会产生大量一次性键，
          // 随阶段清理（审计 U41）。
          'globalThis.__csCache = Object.create(null);'
          'globalThis.__csPending = [];'
          'globalThis.__asymReset && globalThis.__asymReset();');
    } catch (_) {}
  }

  void _clearSyncedCaches() {
    _syncedAjaxKeys.clear();
    _syncedAjaxBytesKeys.clear();
    _syncedAjaxMetaKeys.clear();
    _syncedWebviewKeys.clear();
    _syncedBrowserAwaitKeys.clear();
    _syncedVerificationKeys.clear();
    _syncedFileOpKeys.clear();
  }

  /// 已注入当前运行时的元素 DOM 根 id（`AnalyzeRule` 按根 Element 分配）。
  /// 目录页几百章共用同一卷容器，首次注入解析后，后续每章只传 id + 路径，
  /// 不再反复把整卷/整页 HTML 塞进 JS 源码并重新解析。运行时重建时清空。
  final Set<int> _cachedElementRootIds = <int>{};

  /// 幂等登记一个元素 DOM 根；[id] 在引擎生命周期内唯一。
  void ensureElementRoot(int id, String html) {
    if (_cachedElementRootIds.contains(id)) return;
    if (_cachedElementRootIds.length >= 32) {
      _cachedElementRootIds.clear();
      try {
        runtime.evaluate('globalThis.__syElRoots = {};');
      } catch (_) {}
    }
    _cachedElementRootIds.add(id);
    // 首次求值时 bindings 构造早于 _evaluatePrepared 的预置注入：
    // 这里用到的 org.jsoup.Jsoup 必须先就位。
    if (!_preludeInjected) _injectPrelude();
    try {
      runtime.evaluate('globalThis.__syElRoots[$id] = '
          'org.jsoup.Jsoup.parse("${_escapeJs(html)}", "");');
    } catch (e) {
      _cachedElementRootIds.remove(id);
      AppLog.instance.w('[书源JS] DOM 根缓存注入失败 id=$id '
          '长度=${html.length} → $e');
    }
  }

  /// 丢弃当前运行时并按需重建（预置脚本下次访问 [runtime] 时重新注入）。
  ///
  /// 用于 jsLib 刷新/重试：legado `SharedJsScope.remove` 与「库失败不缓存
  /// scope」都要求旧库声明的函数/变量整体消失，只重置应用标记会让新库已
  /// 删除或改名的入口继续被旧定义满足（审计 R29-16）。
  ///
  /// 重建后 JS 侧的重放缓存随运行时一起消失，因此同步清掉增量推送的
  /// 已同步标记，下一轮会把宿主缓存全量重推一遍。
  void _rebuildRuntime() {
    _runtime?.dispose();
    _runtime = null;
    _cachedElementRootIds.clear();
    _preludeInjected = false;
    _preludeAttempts = 0;
    _jsLibApplied = null;
    _jsLibDirty = false;
    _lastBindingKeys = const <String>{};
    // 新运行时没有旧全局：作用域基线作废，下一轮求值时重新取。
    if (_sharedTopLevelScope) _sharedScopeBaseline = null;
    _clearSyncedCaches();
    final deadline = _activeEvalDeadline;
    if (deadline != null) {
      try {
        runtime.setEvaluationDeadline(deadline);
      } catch (_) {}
    }
  }

  /// 按本轮上下文发布 JS 全局 `book`。
  ///
  /// legado `AnalyzeRule.evalJS` 把 `book` 直接绑成实体（可为 null），因此
  /// 无书阶段的 `if (book)` / `book == null` 与有书阶段是两条分支；旧实现
  /// 常驻真值代理，脚本永远走「有书」一侧（审计 R29-14）。本轮绑定里没有
  /// `__syBookPresent`（引擎直调、非规则求值）时同样按无书处理。
  void _publishBook() {
    try {
      runtime.evaluate('globalThis.book = '
          '(typeof __syBookPresent !== "undefined" && __syBookPresent && '
          'globalThis.__syBookProxy) ? globalThis.__syBookProxy : null;');
    } catch (_) {}
  }

  /// 把上一轮注入、本轮不再提供的绑定键置回 undefined。
  ///
  /// `var result/src/chapter/…` 在 QuickJS 全局是永久属性，legado 则是每次
  /// 求值新建 bindings 作用域：本轮没绑定的键读到 undefined。旧实现只覆盖
  /// 本轮传入的键，脚本读到的是上一条规则的残值（审计 R29-13）。
  void _resetStaleBindings(Set<String> current) {
    final previous = _lastBindingKeys;
    _lastBindingKeys = current;
    if (previous.isEmpty) return;
    final stale = <String>[
      for (final k in previous)
        if (!current.contains(k) && !_reservedGlobals.contains(k)) k,
    ];
    if (stale.isEmpty) return;
    final sb = StringBuffer();
    for (final k in stale) {
      // var 声明的全局属性不可删除，置 undefined 才能让 `typeof k` 回到
      // 未定义语义；configurable 的（本文件内的辅助键）直接删掉。
      // jsLib 定义过同名全局时还原库值（legado 库在独立作用域/原型上，
      // 绑定撤掉后脚本仍能读到库值；审计 §119.3.6）。
      final lit = jsonEncode(k);
      sb.write('try{ if (globalThis.__syLibSaved && '
          'Object.prototype.hasOwnProperty.call(globalThis.__syLibSaved, $lit)){ '
          'globalThis.$k = globalThis.__syLibSaved[$lit]; '
          '}else{ delete globalThis.$k; globalThis.$k = undefined; } }catch(e){}');
    }
    try {
      runtime.evaluate(sb.toString());
    } catch (_) {}
  }

  /// 保存 jsLib 应用后的全局快照，供 [_resetStaleBindings] 在撤掉同名
  /// 绑定后还原库定义的值（审计 §119.3.6）。
  void _snapshotLibGlobals() {
    final rt = _runtime;
    if (rt == null) return;
    try {
      rt.evaluate('''
(function (g) {
  try {
    var saved = {};
    var keys = Object.getOwnPropertyNames(g);
    for (var i = 0; i < keys.length; i++) {
      var k = keys[i];
      if (k === '__syLibSaved' || k === '__javaVars' || k.indexOf('__sy') === 0) continue;
      try { saved[k] = g[k]; } catch (e) {}
    }
    g.__syLibSaved = saved;
  } catch (e) {}
})(globalThis);
''');
    } catch (_) {}
  }

  /// 开始一轮 java 规则桥重放：清空 JS 侧规则缓存/待办并递增根内容版本。
  /// 缓存只在一次宿主规则求值的多轮重放内有效（跨求值内容不同，不能复用）。
  void resetRuleReplay() {
    if (_runtime == null) return;
    try {
      _runtime!.evaluate('globalThis.__javaRuleReset && globalThis.__javaRuleReset();');
    } catch (_) {}
  }

  /// 一轮重放开始：根内容版本归零，使脚本内 setContent 的缓存键跨轮稳定。
  void beginRuleRound() {
    // §185 R64-01：写入日志只反映本轮排空结果（嵌套求值会覆盖引擎字段，
    // 外层必须在进入 op 解析前就取走自己的快照）。
    _lastJavaPutLog = const [];
    if (_runtime == null) return;
    try {
      _runtime!
          .evaluate('globalThis.__javaRuleRound && globalThis.__javaRuleRound();');
    } catch (_) {}
  }

  /// 取走本轮 JS 记录的 java 规则桥待办（setContent/getString 等，按调用顺序）。
  List<Map<String, dynamic>> takeRuleOps() {
    if (_runtime == null) return const [];
    try {
      final r = _runtime!.evaluate(
          'globalThis.__javaRuleDrain ? globalThis.__javaRuleDrain() : "[]"');
      if (r.isError) return const [];
      final decoded = jsonDecode(r.stringResult);
      if (decoded is! List) return const [];
      return decoded.whereType<Map>().map(Map<String, dynamic>.from).toList();
    } catch (_) {
      return const [];
    }
  }

  /// 把宿主求值结果写回 JS 侧规则缓存，供重放脚本命中。
  void fillRuleCache(Map<String, String> values) {
    if (values.isEmpty) return;
    try {
      // __javaRuleFill(json) 接收 JSON 文本，须再编码一层成 JS 字符串字面量
      // （直接把 JSON 对象字面量传进去会走 JSON.parse(object) → SyntaxError）。
      runtime.evaluate(
          'globalThis.__javaRuleFill && '
          'globalThis.__javaRuleFill(${jsonEncode(jsonEncode(values))});');
    } catch (_) {}
  }

  /// AsymmetricCrypto 重放上限：每轮宿主计算解掉本轮登记的全部待办，
  /// 链式调用（解密结果再当输入）按依赖深度逐轮收敛。
  static const int _asymReplayRounds = 8;

  /// 字符集编解码重放上限（审计 U41）：`strToBytes`/`bytesToStr`/
  /// `base64Decode` 的 charset 重载由宿主计算，一轮即收敛；留几轮给
  /// 「编码后再解码」这类链式用法。
  static const int _charsetReplayRounds = 6;

  /// 取走本轮脚本登记的字符集编解码待办（按调用顺序）。
  List<Map<String, dynamic>> _takeCharsetOps() {
    if (_runtime == null) return const [];
    try {
      final r = _runtime!.evaluate(
          'globalThis.__csDrain ? globalThis.__csDrain() : "[]"');
      if (r.isError) return const [];
      final decoded = jsonDecode(r.stringResult);
      if (decoded is! List) return const [];
      return decoded.whereType<Map>().map(Map<String, dynamic>.from).toList();
    } catch (_) {
      return const [];
    }
  }

  void _fillCharsetCache(Map<String, Map<String, String>> values) {
    if (values.isEmpty) return;
    try {
      // __csFill 收到 JSON 文本后逐键写入（值是对象，不是字符串）。
      runtime.evaluate('globalThis.__csFill && '
          'globalThis.__csFill(${jsonEncode(jsonEncode(values))});');
    } catch (_) {}
  }

  /// 是否还有未结算的字符集 op（只窥探不排空）。
  bool _hasPendingCharsetOps() {
    try {
      final r = runtime
          .evaluate('globalThis.__csPendingCount ? globalThis.__csPendingCount() : 0');
      if (r.isError) return false;
      final v = int.tryParse(r.stringResult.trim());
      return v != null && v > 0;
    } catch (_) {
      return false;
    }
  }

  /// 重放中间轮丢弃的一次性副作用 op（审计 X10）：最终轮会重新产生，
  /// 与 legado 的恰好一次提交对齐。
  ///
  /// `browserOpen`（`startBrowser` 非等待版）同样只应提交一次：旧实现只在
  /// 中间轮累积，脚本同时用到加密/编码重放时每轮都弹一次浏览器
  /// 。`browserAwait` 是同步返回结果的桥，走独立的
  /// pending/args 通道，不在此列。
  static const Set<String> _oneShotOps = {
    'open',
    'copyText',
    'browserOpen',
    'searchBook',
  };

  /// 取走本轮脚本登记的 createAsymmetricCrypto 待办（按调用顺序）。
  List<Map<String, dynamic>> _takeAsymOps() {
    if (_runtime == null) return const [];
    try {
      final r = _runtime!.evaluate(
          'globalThis.__asymDrain ? globalThis.__asymDrain() : "[]"');
      if (r.isError) return const [];
      final decoded = jsonDecode(r.stringResult);
      if (decoded is! List) return const [];
      return decoded.whereType<Map>().map(Map<String, dynamic>.from).toList();
    } catch (_) {
      return const [];
    }
  }

  void _fillAsymCache(Map<String, Map<String, String>> values) {
    if (values.isEmpty) return;
    try {
      runtime.evaluate('globalThis.__asymFill && '
          'globalThis.__asymFill(${jsonEncode(jsonEncode(values))});');
    } catch (_) {}
  }

  /// 执行 [jsStr]，绑定 [bindings] 为 JS 全局变量。
  ///
  /// 返回值规整（对齐书源脚本语义）：
  /// - 脚本异常 / 返回 `undefined` / `null` → 空串（书源表达式里无意义，
  /// 避免 URL 等场景出现字面量 "null"）；
  /// - QuickJS 把整数表达式返回为 double（`19.0`）时去掉小数位；
  /// - 其余按字符串原样返回。
  ///
  /// 执行失败记录到运行日志（设置 → 高级 → 运行日志），便于真机排查
  /// 「书源 JS 规则不生效」类问题（脚本摘要 + 错误信息）。
  String eval(String jsStr, {Map<String, dynamic>? bindings}) {
    return evalChecked(jsStr, bindings: bindings).value;
  }

  /// 求值 + 「预置全局缺失」自愈。
  ///
  /// 报 `source/java is not defined` 说明这一份运行时里没有预置脚本（注入
  /// 时机竞态、脚本把全局抹成 null 等）。书源脚本本身没写错，不该把这次
  /// 求值判死：重建运行时、重新注入预置后重试一次。只重试一次，避免把
  /// 真实脚本错误变成死循环。
  NexJsEvalResult _evaluateHealing(
      String jsStr, Map<String, dynamic>? bindings) {
    var result = _evaluatePrepared(jsStr, bindings);
    if (result.isError && _looksLikeMissingPrelude(result.stringResult)) {
      AppLog.instance.w('[书源JS] 检测到预置全局缺失（${result.stringResult}），'
          '重建运行时后重试一次 ${_engineTag()}');
      _rebuildRuntime();
      result = _evaluatePrepared(jsStr, bindings);
    }
    return result;
  }

  /// 与 [eval] 相同，但保留错误信息（失败时 [JsEvalOutcome.error] 非空）。
  JsEvalOutcome evalChecked(
    String jsStr, {
    Map<String, dynamic>? bindings,
  }) {
    try {
      final result = _evaluateHealing(jsStr, bindings);
      if (result.isError) {
        final msg = Utf16Sanitizer.sanitize(result.stringResult);
        AppLog.instance.w('[书源JS] 执行失败: ${_brief(jsStr)} → $msg');
        return JsEvalOutcome('', error: msg.isEmpty ? '脚本执行失败' : msg);
      }
      var s = result.stringResult;
      // 只有真正的 undefined/null 值才归空：_evalTopLevel 已按 JS 值类型把
      // 它们换成空串；这里不能再按文本比较，否则脚本返回的字符串 "null" /
      // "undefined"（`typeof x`、`JSON.stringify(null)`、`String(null)`）
      // 会被误吞成空串（R55-01）。
      if (s.isEmpty) {
        return const JsEvalOutcome('');
      }
      // 整数结果带 .0（QuickJS 按 double 返回）时规整，避免 URL 拼接出错。
      if (s.length > 2 && RegExp(r'^-?\d+\.0+$').hasMatch(s)) {
        s = s.substring(0, s.indexOf('.'));
      }
      // JS 字符串截断 emoji 等会留下孤立代理项，进入 Flutter Text 会抛
      // `string is not well-formed UTF-16`；所有脚本结果在出口处净化。
      return JsEvalOutcome(Utf16Sanitizer.sanitize(s));
    } catch (e) {
      AppLog.instance.w('[书源JS] 执行异常: ${_brief(jsStr)} → $e');
      return JsEvalOutcome('', error: Utf16Sanitizer.sanitize('$e'));
    }
  }

  /// 元素提取专用求值：返回 JS 完成值的 **结构化** 形态（List/Map/String）。
  ///
  /// [eval] 只回传 `stringResult`，对象数组会被字符串化成
  /// `[object Object],...`，规则层拿不到数组（JS 目录/列表规则全失效）。
  /// 这里在**同一次执行**里完成「求值 + 序列化」：脚本只跑一遍，序列化失败
  /// （循环引用/不可序列化）由脚本自身回落到 `String(v)`，不再回退到第二次
  /// `eval`——旧实现的 fallback 会把变量写、网络请求、随机序列等副作用全部
  /// 重放一遍（legado 是单次 eval）。
  dynamic evalStructured(String jsStr, {Map<String, dynamic>? bindings}) {
    final out = evalStructuredChecked(jsStr, bindings: bindings);
    return out.failed ? '' : out.value;
  }

  /// 结构化求值 + 失败可见性（图片解密等「必须拿到真值否则算失败」的场景）。
  ///
  /// [evalStructured] 把异常归一成空串，调用方无法区分「脚本抛错」与「脚本
  /// 返回空串」；需要明确失败语义时用这个入口（审计 F29-03）。
  JsStructuredOutcome evalStructuredChecked(
    String jsStr, {
    Map<String, dynamic>? bindings,
  }) {
    try {
      final src = _escapeJs(jsStr);
      // 注意：不能在闭包里 eval——脚本里的 `var` 必须留在全局，后续规则
      // 依赖这些全局变量（legado 顶层 eval 同语义）。
      final wrapped = 'globalThis.__syStructRaw = eval("$src");\n'
          'try {\n'
          '  globalThis.__syStructOut = JSON.stringify('
          '{k:"j", v: globalThis.__syStructRaw === undefined ? null : globalThis.__syStructRaw});\n'
          '} catch (e) {\n'
          '  globalThis.__syStructOut = JSON.stringify('
          '{k:"s", v: String(globalThis.__syStructRaw)});\n'
          '}\n'
          'globalThis.__syStructOut';
      final result = _evaluateHealing(wrapped, bindings);
      if (result.isError) {
        final msg = Utf16Sanitizer.sanitize(result.stringResult);
        AppLog.instance.w('[书源JS] 结构化求值失败: ${_brief(jsStr)} → $msg');
        return JsStructuredOutcome(null, failed: true, error: msg);
      }
      final s = result.stringResult;
      if (s.isEmpty || s == 'null' || s == 'undefined') {
        return const JsStructuredOutcome(null);
      }
      final decoded = jsonDecode(s);
      if (decoded is Map) {
        if (decoded['k'] == 's') {
          return JsStructuredOutcome(
              Utf16Sanitizer.sanitize(decoded['v']?.toString() ?? ''));
        }
        return JsStructuredOutcome(Utf16Sanitizer.sanitizeDeep(decoded['v']));
      }
      return JsStructuredOutcome(Utf16Sanitizer.sanitizeDeep(decoded));
    } catch (e) {
      AppLog.instance.w('[书源JS] 结构化求值异常: ${_brief(jsStr)} → $e');
      return JsStructuredOutcome(null,
          failed: true, error: Utf16Sanitizer.sanitize('$e'));
    }
  }

  /// 直接读取全局绑定的当前值（不重新执行脚本、不重复注入上下文/jsLib）。
  ///
  /// 用于脚本原地修改绑定对象后的回读：`evalStructured(name)` 会再走一遍
  /// `_evaluatePrepared`（上下文注入、jsLib 检查、java 排空），而这里只是
  /// 把已存在的全局对象序列化回来，没有脚本副作用。
  dynamic readGlobalJson(String name) {
    try {
      final r = runtime.evaluate(
          'JSON.stringify(typeof $name === "undefined" ? null : $name)');
      if (r.isError) return null;
      final s = r.stringResult;
      if (s.isEmpty || s == 'null' || s == 'undefined') return null;
      return Utf16Sanitizer.sanitizeDeep(jsonDecode(s));
    } catch (e) {
      AppLog.instance.w('[书源JS] 读取绑定失败: $name → $e');
      return null;
    }
  }

  /// 三态求值：区分「脚本失败 / 无返回值 / 有返回值（含空串）」。
  ///
  /// 对齐 legado `RhinoScriptEngine.eval` 的 `unwrapReturnValue`
  /// （Undefined→null）：`formatJs` 用 `eval(...)?.toString()?.let {...}`
  /// 决定是否覆盖章节标题——空串也是覆盖值，`null`/`undefined` 才跳过。
  JsNullableOutcome evalNullable(
    String jsStr, {
    Map<String, dynamic>? bindings,
  }) {
    try {
      // 顶层求值（R57-01）：不能再包在函数闭包里——`var`/`function` 声明
      // 必须落在全局，formatJs 下一章才看得到（legado 整轮同一个作用域）。
      // 完成值的 nullish 判定由 [_evalTopLevel] 记录，空串仍是有效返回值。
      final result = _evaluateHealing(jsStr, bindings);
      if (result.isError) {
        final msg = Utf16Sanitizer.sanitize(result.stringResult);
        AppLog.instance.w('[书源JS] 执行失败: ${_brief(jsStr)} → $msg');
        return JsNullableOutcome.failure(msg.isEmpty ? '脚本执行失败' : msg);
      }
      if (_lastEvalNullish) return JsNullableOutcome.absent;
      return JsNullableOutcome(
          value: Utf16Sanitizer.sanitize(result.stringResult));
    } catch (e) {
      AppLog.instance.w('[书源JS] 执行异常: ${_brief(jsStr)} → $e');
      return JsNullableOutcome.failure(Utf16Sanitizer.sanitize('$e'));
    }
  }

  /// 开启 formatJs 整轮共享顶层声明的作用域（R57-01），配对
  /// [endSharedTopLevelScope]。作用域内各次求值的 `var`/`function` 落全局
  /// 并跨章可见；结束时只撤掉本轮新增的声明，jsLib/预置全局不受影响。
  void beginSharedTopLevelScope() {
    _sharedTopLevelScope = true;
    _sharedScopeBaseline = null;
  }

  /// 结束 [beginSharedTopLevelScope] 开启的作用域：删除本轮新增的全局
  /// 声明（`__` 前缀的引擎内部键与保留全局不在此列）。
  void endSharedTopLevelScope() {
    if (!_sharedTopLevelScope) return;
    _sharedTopLevelScope = false;
    final baseline = _sharedScopeBaseline;
    _sharedScopeBaseline = null;
    if (baseline == null) return;
    try {
      final r = runtime.evaluate(
          'JSON.stringify(Object.getOwnPropertyNames(globalThis))');
      final cur = jsonDecode(r.stringResult);
      if (cur is! List) return;
      final sb = StringBuffer();
      for (final raw in cur) {
        final k = '$raw';
        if (baseline.contains(k)) continue;
        if (k.startsWith('__') || _reservedGlobals.contains(k)) continue;
        final lit = jsonEncode(k);
        // 脚本里的 `let/const` 不在 globalThis 自有属性里；`var`/function
        // 声明一般可删，删不掉的置回 undefined。
        sb.write('try{ delete globalThis[$lit]; }catch(e){} '
            'try{ if (globalThis[$lit] !== undefined) globalThis[$lit] = undefined; }catch(e){} ');
      }
      if (sb.isNotEmpty) runtime.evaluate(sb.toString());
    } catch (_) {}
  }

  /// 作用域内第一次求值时记录全局基线（此时 jsLib 已应用、绑定已注入，
  /// 库函数不会被误当成本轮声明清掉）。
  void _captureSharedScopeBaselineIfNeeded() {
    if (!_sharedTopLevelScope || _sharedScopeBaseline != null) return;
    try {
      final r = runtime.evaluate(
          'JSON.stringify(Object.getOwnPropertyNames(globalThis))');
      final list = jsonDecode(r.stringResult);
      if (list is List) {
        _sharedScopeBaseline = {for (final k in list) '$k'};
      }
    } catch (_) {}
  }

  /// 单次脚本求值的硬上限（无阶段截止时的兜底）。
  ///
  /// 审计 R29-12：legado Rhino 在 `coroutineContext[Job]` 存在时每 1e4 条指令
  /// `ensureActive`，NexHub 旧实现没有任何中断点——一条 `while(true)` 规则
  /// 会把主 isolate 永久挂死。这里给每次求值一个上限（取阶段截止与
  /// [evalBudget] 的较早者），由原生中断句柄或宿主调用点检查执行。
  static Duration evalBudget = const Duration(seconds: 30);

  /// 本次求值的绝对截止时间覆盖（事件回调按基准分档时使用）。
  ///
  /// 基准 `SourceCallBack` 的书籍事件是整次回调 60 秒、源级事件 30 秒，而
  /// [evalBudget] 是「每次求值」的上限，多轮重放会逐轮重置。回调入口在进入
  /// 前设置、退出后恢复（求值同步执行，不会与其它调用交错）。
  static DateTime? deadlineOverride;

  /// 注入上下文/绑定后执行脚本并排空 java 桥（[eval]/[evalStructured] 共用）。
  ///
  /// 外层负责登记/撤销求值截止：无论求值成功、抛错还是被中断，都要把原生
  /// 中断句柄与 JS 侧截止清掉，否则后续求值会被残留截止直接打断。
  NexJsEvalResult _evaluatePrepared(
      String jsStr, Map<String, dynamic>? bindings) {
    // 预置脚本没注入成功（运行时刚重建/首次注入中途出错）时补注入：否则
    // 引擎里没有 `source`/`java`，脚本一上来就 ReferenceError，而所有书源
    // 规则都会连带失败（用户看到的是「发现页 source is not defined」）。
    if (!_preludeInjected) _injectPrelude();
    // 顶层求值再确认一次 `source` 还在：jsLib / 脚本可以把全局删掉或换成
    // null（预置脚本注入成功过一次不代表一直有效），一旦缺失本条及后续所有
    // 规则都会 ReferenceError。判据是一次极小的 eval，成本可忽略。
    if (_evalDepth == 0 && !_sourceAvailable()) _ensureSourceGlobal();
    // 本轮已被取消（退出详情页/搜索换词）：直接短路，不再执行脚本——脚本
    // 里的分页循环每轮都会发一次请求，不短路的话退出后日志里仍不断出现
    // 「规则求值开始」，看起来像后台还在抓。
    final bool Function()? cancelProbe =
        ShuyuanSourceContext.current?.cancelProbe;
    if (cancelProbe != null && cancelProbe()) {
      AppLog.instance.i('[书源JS] 本轮已取消，跳过求值 ${_brief(jsStr)}');
      return const NexJsEvalResult('ScriptInterrupted: 本轮已取消', isError: true);
    }
    final depth = ++_evalDepth;
    if (depth > 1) {
      AppLog.instance.w('[书源JS] 检测到重入求值 depth=$depth（上一轮尚未退出）'
          ' 片段=${_brief(jsStr)}');
    }
    final deadline = _resolveEvalDeadline();
    _activeEvalDeadline = deadline;
    runtime.setEvaluationDeadline(deadline);
    _pushEvalDeadline(deadline);
    // 取消失败兜底：脚本正在同步执行时无法从 Dart 侧打断，但脚本里每次
    // 宿主调用（java.ajax 等）都会经过 `__syCheckDeadline`——把 JS 侧截止
    // 推到「已过期」，下一次调用即抛 ScriptInterrupted，分页循环立刻收口。
    if (cancelProbe != null && cancelProbe()) _pushEvalDeadlinePast();
    if (jsStr.length >= 800) {
      AppLog.instance.i('[书源JS] 求值登记 depth=$depth '
          '截止=${deadline?.toIso8601String() ?? '不限'}'
          ' 阶段截止=${ShuyuanSourceContext.current?.phaseDeadline?.toIso8601String() ?? '无'}');
    }
    try {
      final result = _evaluatePreparedInner(jsStr, bindings);
      if (result.isError && _isInterrupted(result.stringResult)) {
        AppLog.instance.w('[书源JS] 求值被截止时间中止（按次预算 '
            '${evalBudget.inMilliseconds}ms，回调覆盖 '
            '${deadlineOverride?.toIso8601String() ?? '无'}，阶段截止 '
            '${ShuyuanSourceContext.current?.phaseDeadline?.toIso8601String() ?? '无'}）'
            ' 片段=${_brief(jsStr)}');
      }
      return result;
    } finally {
      _evalDepth--;
      _activeEvalDeadline = null;
      runtime.setEvaluationDeadline(null);
      _pushEvalDeadline(null);
    }
  }

  /// 本次求值的截止时间：阶段截止（resolver 登记）与「预算 / 覆盖」取较早者。
  DateTime? _resolveEvalDeadline() {
    // 回调入口的覆盖是整次回调的总时限（基准 withTimeout），优先于按次预算。
    final DateTime budget =
        deadlineOverride ?? DateTime.now().add(evalBudget);
    final phase = ShuyuanSourceContext.current?.phaseDeadline;
    if (phase != null && phase.isBefore(budget)) return phase;
    return budget;
  }

  void _pushEvalDeadline(DateTime? deadline) {
    final ms = deadline?.millisecondsSinceEpoch ?? 0;
    try {
      runtime.evaluate('globalThis.__syEvalDeadline = $ms;');
    } catch (_) {
      // 注入失败保持不限：脚本照常执行（旧行为），只是没有协作中断点。
    }
  }

  /// 把 JS 侧截止推到「已过期」：脚本下一次走到 `__syCheckDeadline`
  /// （每次 java.ajax / java.webView / 文件 / 加密调用都会走）即抛
  /// ScriptInterrupted，用于「页面已退出但仍要立刻停手」的场景。
  void _pushEvalDeadlinePast() {
    try {
      runtime.evaluate('globalThis.__syEvalDeadline = 1;');
    } catch (_) {}
  }

  static bool _isInterrupted(String message) {
    final text = message.toLowerCase();
    return text.contains('interrupted') || text.contains('scriptinterrupted');
  }

  /// 错误是否代表「预置全局缺失」（source / java 未定义）。
  ///
  /// 只认 `<名字> is not defined` 形态且要求是独立标识符：脚本自己写错变量名
  /// 不会恰好叫这两个名字，避免把真实脚本错误误判成注入问题、白白重建一次
  /// 运行时。各运行时的引号风格不同（V8 无引号、QuickJS 带单引号、鸿蒙原生
  /// 桥可能带双引号），比较前统一去掉引号。
  static final RegExp _missingGlobalPattern =
      RegExp(r'\b(source|java)\b\s+is not defined', caseSensitive: false);

  static bool _looksLikeMissingPrelude(String message) {
    final String text =
        message.toLowerCase().replaceAll(RegExp("[\"'`]"), '');
    return _missingGlobalPattern.hasMatch(text);
  }

  NexJsEvalResult _evaluatePreparedInner(
      String jsStr, Map<String, dynamic>? bindings) {
    final activeCtx = ShuyuanSourceContext.current;
    // 上下文种子 + 重放缓存增量推送（运行时重建后需要再执行一遍）。
    void injectSeed() {
      if (activeCtx == null) return;
      runtime.evaluate(
          'var __shuyuanCtx = ${_toJsValue(activeCtx.toSeed())};');
      // ajax / webview 重放缓存增量推送（不进 ctx 种子，避免每轮整表序列化）。
      _pushAjaxDeltas(activeCtx.ajaxCache);
      _pushAjaxBytesDeltas(activeCtx.ajaxBytesCache);
      _pushAjaxMetaDeltas(activeCtx.ajaxMetaCache);
      _pushWebviewDeltas(activeCtx.webviewCache);
      _pushBrowserAwaitDeltas(activeCtx.browserAwaitCache);
      _pushVerificationDeltas(activeCtx.verificationCodeCache);
      _pushFileOpDeltas(activeCtx.fileOpResults);
    }

    // source.refreshJSLib()：legado `SharedJsScope.remove(jsLib)` 会丢弃旧库
    // 作用域。只重置应用标记会让新库里删除/改名的入口继续命中旧定义，因此
    // 这里直接重建运行时（预置脚本 + 库全局一起换新），并重新注入种子与
    // 求值截止（审计 R29-16）。
    if (activeCtx != null && activeCtx.jsLibRefreshRequested) {
      activeCtx.jsLibRefreshRequested = false;
      _rebuildRuntime();
      // legado `SharedJsScope.remove` 同时删掉下载缓存（`aCache.remove`）：
      // 刷新后的库必须重新下载，否则旧脚本文本会继续被复用（审计 R29-16）。
      for (final u in _jsLibUrls(activeCtx.jsLib) ?? const <String>[]) {
        activeCtx.ajaxCache.remove(u);
        activeCtx.ajaxBytesCache.remove(u);
        activeCtx.ajaxMetaCache.remove(u);
      }
      _pushEvalDeadline(_activeEvalDeadline);
    }
    injectSeed();
    if (activeCtx != null) {
      // jsLib 预执行（按源，同引擎同内容只执行一次）：书源自定义函数/
      // 变量对所有后续脚本可见（legado SharedJsScope 等效）。
      if (activeCtx.jsLib.isNotEmpty && _jsLibApplied != activeCtx.jsLib) {
        // 上次尝试是失败/未就绪：先换干净作用域，避免已执行的前几个库
        // 与本次重试叠加（审计 R29-15）。
        if (_jsLibDirty) {
          _rebuildRuntime();
          _pushEvalDeadline(_activeEvalDeadline);
          injectSeed();
        }
        // 应用库前先清掉上一轮绑定（不把旧绑定值当成库快照保存）。
        try {
          _runtime?.evaluate('try{ delete globalThis.__syLibSaved; }catch(e){}');
        } catch (_) {}
        if (_lastBindingKeys.isNotEmpty) _resetStaleBindings(const <String>{});
        final state = _applyJsLib(activeCtx);
        if (state != _JsLibState.applied) {
          // legado 在 jsLib 阶段抛错：后续库与主脚本都不执行，整段求值
          // 失败（审计 R29-15）。待下载的请求已登记进 ajaxPending，上层
          // settle 后会重放本轮，届时库可用再执行主脚本。
          return const NexJsEvalResult('jsLib 未就绪或执行失败', isError: true);
        }
        // 库脚本可能覆盖/抹掉全局 source（重声明同名变量、`source = null` 等）：
        // 每次应用库后确认一次，避免后续脚本 `source.xxx` 直接 ReferenceError。
        _ensureSourceGlobal();
        _snapshotLibGlobals();
      }
    }
    if (bindings != null) {
      // 本轮不再提供的绑定键先置回未定义（legado 每次求值都是新 bindings
      // 作用域，审计 R29-13）。
      _resetStaleBindings(bindings.keys.toSet());
      for (final entry in bindings.entries) {
        // `java` 由 java_extensions 预置对象提供（全局函数桥），
        // 宿主传入的字符串占位绑定一律跳过，避免覆盖。
        if (entry.key == 'java') continue;
        runtime.evaluate('var ${entry.key} = ${_toJsValue(entry.value)};');
      }
      // legado bindings["book"] = book：无书上下文时 `book` 就是 null，
      // `if (book)` / `book == null` 必须能区分（审计 R29-14）。预置脚本把
      // 书代理挂在 __syBookProxy，这里按本轮标记发布可见值。
      if (!bindings.containsKey('book')) _publishBook();
      // legado 绑定的是 BookChapter 实体，脚本可调 chapter.getVariable /
      // putVariable / getAbsoluteURL / getFileName。绑定的字段快照对象由
      // 预置脚本补齐同名方法（每次绑定是新对象，需重新安装）。
      if (bindings['chapter'] != null) {
        try {
          runtime.evaluate('globalThis.__syInstallChapterHelpers && '
              'globalThis.__syInstallChapterHelpers();');
        } catch (_) {}
      }
    } else {
      _resetStaleBindings(const <String>{});
      _publishBook();
    }
    // R57-02：重放轮（asym / charset）重新执行同一脚本前，绑定恢复成本轮
    // 初始值。legado 是单次求值：脚本对 chapter/title/gInt 的修改不能在
    // 重放轮里被当成新的输入（旧实现第二轮读到上一轮改过的快照）。
    final replayBindings = StringBuffer();
    if (bindings != null) {
      for (final entry in bindings.entries) {
        if (entry.key == 'java') continue;
        replayBindings.write('var ${entry.key} = ${_toJsValue(entry.value)};');
      }
      if (bindings['chapter'] != null) {
        replayBindings.write('globalThis.__syInstallChapterHelpers && '
            'globalThis.__syInstallChapterHelpers();');
      }
    }
    // 经直接 eval 求值：每次调用获得独立词法环境，顶层 `let/const/class`
    // 不再残留在全局。引擎按源池化，目录类规则（每章一条，企鹅浏览的
    // `let data = …; let option = …`）第二次求值原本整段报
    // `SyntaxError: redeclaration` → 章节 URL 全部为空。legado 的 Rhino
    // 每次 eval 也是新脚本作用域；`var`/function 仍挂全局（跨规则共享，
    // 与 legado SharedJsScope 等效）。完成值语义不变（eval 的完成值）。
    //
    // 大脚本计时面包屑：QuickJS 同步执行在主 isolate，无中断手段——若卡死，
    // 起始行是最后一条日志（完成行缺失），据「输入长度 + 片段」定位肇事脚本。
    final Stopwatch? watch =
        jsStr.length >= 800 ? (Stopwatch()..start()) : null;
    if (watch != null) {
      AppLog.instance.i('[书源JS] 大脚本求值开始 长度=${jsStr.length} '
          '片段=${_brief(jsStr)}');
    }
    _seedDeterministicRandom(jsStr);
    _captureSharedScopeBaselineIfNeeded();
    var result = _evalTopLevel(jsStr);
    if (watch != null) {
      AppLog.instance.i('[书源JS] 大脚本求值完成 长度=${jsStr.length} '
          '耗时=${watch.elapsedMilliseconds}ms 错误=${result.isError}');
    }
    // 排空必须先于一切早退（isError 也一样）：脚本中途抛错（ajax 占位符
    // 下游解析失败）同样产生 ajax 记录，settle 循环依赖它暖缓存重试；
    // 完成值 undefined/null 的纯写脚本同样产生写操作（2026-11-14 实测）。
    // chapter 绑定存在时必须排空：脚本可能只直改 chapter.variableMap
    //（无 java. 调用、离线单测也无活动上下文），快照通道同样要落回宿主。
    final needDrain = jsStr.contains('java.') ||
        ShuyuanSourceContext.current != null ||
        (bindings?.containsKey('chapter') ?? false);
    // 审计 X10：密码学 op 未结算时脚本会整段重放——中间轮的一次性副作用
    //（toast/log/copyText/open）不能重复提交，最终轮才是 legado 的
    // 「脚本执行时刻」。
    if (needDrain) {
      _drainJavaBridge(
          suppressOneShot: _hasPendingAsymOps() || _hasPendingCharsetOps());
    }
    // createAsymmetricCrypto：脚本首轮登记的操作在宿主用 Dart BigInt 计算
    // （毫秒级）并回填 __asymCache，重跑脚本命中缓存得真值；每轮重放前
    // 重置随机序列，保证多轮间脚本自身的 Math.random 与首轮一致。
    for (var round = 0; round < _asymReplayRounds; round++) {
      final ops = _takeAsymOps();
      if (ops.isEmpty) break;
      final fills = <String, Map<String, String>>{};
      for (final op in ops) {
        final key = op['k']?.toString() ?? '';
        if (key.isEmpty) continue;
        fills[key] = AsymmetricCryptoHost.execute(op);
      }
      _fillAsymCache(fills);
      _seedDeterministicRandom(jsStr);
      _reinjectReplayBindings(replayBindings.toString());
      result = _evalTopLevel(jsStr);
      if (needDrain) {
        _drainJavaBridge(
            suppressOneShot: _hasPendingAsymOps() || _hasPendingCharsetOps());
      }
    }
    // 字符集编解码（审计 U41）：`java.strToBytes/bytesToStr/base64Decode`
    // 的 charset 重载在宿主用 ShuyuanCharset 计算（沙箱无 GBK/Big5 编码器），
    // 回填后重跑脚本命中缓存。上面密码学轮次可能先产出一批签名输入，
    // 因此放在同一求值内串行收敛。
    for (var round = 0; round < _charsetReplayRounds; round++) {
      final ops = _takeCharsetOps();
      if (ops.isEmpty) break;
      final fills = <String, Map<String, String>>{};
      for (final op in ops) {
        final key = op['k']?.toString() ?? '';
        if (key.isEmpty) continue;
        fills[key] = CharsetCodecHost.execute(op);
      }
      _fillCharsetCache(fills);
      _seedDeterministicRandom(jsStr);
      _reinjectReplayBindings(replayBindings.toString());
      result = _evalTopLevel(jsStr);
      if (needDrain) {
        _drainJavaBridge(
            suppressOneShot: _hasPendingAsymOps() || _hasPendingCharsetOps());
      }
    }
    return result;
  }

  /// 重放轮前把绑定恢复成本轮初始值（R57-02）。
  void _reinjectReplayBindings(String js) {
    if (js.isEmpty) return;
    try {
      runtime.evaluate(js);
    } catch (_) {}
  }

  /// 是否还有未结算的密码学 op（只窥探不排空：真正的排空由
  /// [_takeAsymOps] 在下一轮完成）。
  bool _hasPendingAsymOps() {
    try {
      final r = runtime.evaluate(
          'globalThis.__asymPending && globalThis.__asymPending.length');
      if (r.isError) return false;
      final v = int.tryParse(r.stringResult.trim());
      return v != null && v > 0;
    } catch (_) {
      return false;
    }
  }

  /// 顶层 eval：先重置 `java.ajax` 同键计数与 genkey 调用序号再执行脚本。
  /// 重放轮（asym/规则/网络排空）共享同一份 ajax 缓存，同一脚本每轮按
  /// 相同顺序拼出的第 n 个重复请求必须得到相同缓存键，才能逐轮收敛；
  /// genkey 的调用序号同理（同一调用点跨轮必须命中同一把生成密钥）。
  ///
  /// 大脚本（≥800 字符）在原生 `JS_Eval` 前后各留一条面包屑：卡死时
  /// 「有进入无退出」即定位到原生求值内部，「有退出无完成」则卡在
  /// 求值之后的桥接排空。
  NexJsEvalResult _evalTopLevel(String jsStr) {
    final trace = jsStr.length >= 800;
    if (trace) {
      AppLog.instance.i('[书源JS] evalTopLevel 进入 长度=${jsStr.length}');
    }
    final slot = '__syEvalResult${++_evalResultSeq}';
    _lastEvalNullish = false;
    try {
      runtime.evaluate('globalThis.__ajaxCallSeq = Object.create(null);'
          'globalThis.__webviewCallSeq = Object.create(null);'
          'globalThis.__baCallSeq = Object.create(null);'
          'globalThis.__vcCallSeq = Object.create(null);'
          'globalThis.__asymGenSeq = 0;'
          'globalThis.__sySleepMs = 0;');
      // 完成值先落到本次求值独立的全局槽：`runtime.evaluate` 只回传字符串化
      // 文本，无法区分「JS 值 undefined/null」与「脚本返回字符串 "undefined"/
      // "null"」（`typeof x`、`String(null)`）。直接 eval 的完成值语义不变
      //（var/function 仍落全局，见上），赋值表达式的值就是原完成值。
      final r = runtime.evaluate('globalThis.$slot = eval(${jsonEncode(jsStr)})');
      if (r.isError) return r;
      String nullish = '';
      try {
        nullish = runtime
            .evaluate('globalThis.$slot === undefined || '
                'globalThis.$slot === null ? "1" : "0"')
            .stringResult
            .trim();
      } catch (_) {}
      _lastEvalNullish = nullish == '1';
      if (_lastEvalNullish) {
        // 真正的 undefined/null 值 → 空串（书源脚本口径，见 evalChecked 注释）。
        return NexJsEvalResult('',
            isPromise: r.isPromise, raw: r.raw);
      }
      return r;
    } finally {
      try {
        runtime.evaluate('try{ delete globalThis.$slot; }catch(e){}');
      } catch (_) {}
      if (trace) {
        AppLog.instance.i('[书源JS] evalTopLevel 退出 长度=${jsStr.length}');
      }
    }
  }

  /// 书源脚本的随机源在重放轮之间必须可复现。
  ///
  /// legado 桥是同步的：一次求值就是一次真实请求，脚本里的随机 UUID、
  /// jsLib 签名算法里的 `Math.random()` 只影响这一次。确定性重放却要把
  /// 同一脚本跑多轮：若每轮随机序列不同，拼出的 URL/签名每轮都变，
  /// 占位符缓存永远无法命中（多跳握手在轮次预算内不收敛，发现页分类
  /// 直接报错）。这里按脚本内容散列定种子并逐次求值重置序列：同一脚本
  /// 跨轮同序列（可收敛），单次求值内仍逐次推进（同轮多次 randomUUID
  /// 互不相同）。种子只依赖脚本文本，跨阶段无关。
  void _seedDeterministicRandom(String jsStr) {
    var seed =
        (jsStr.hashCode ^ (jsStr.length * 2654435761)) & 0x7fffffff;
    if (seed == 0) seed = 1;
    try {
      runtime.evaluate(
        'globalThis.__shuyuanRng = $seed >>> 0;'
        'Math.random = function () {'
        '  var x = globalThis.__shuyuanRng >>> 0;'
        '  x ^= x << 13; x >>>= 0;'
        '  x ^= x >>> 17;'
        '  x ^= x << 5; x >>>= 0;'
        '  globalThis.__shuyuanRng = x;'
        '  return x / 4294967296;'
        '};',
      );
    } catch (_) {
      // 注入失败保持原生随机：脚本照常执行，只是重放可能不收敛。
    }
    _freezeReplayTime();
  }

  /// 把 `Date.now()` 冻结到本轮重放的锚点。
  ///
  /// 与 [Math.random] 同理：请求头/签名里带时间戳的源每轮都会算出新请求键，
  /// 缓存永不命中 → 重放跑到轮次上限仍留着待办（实测正文多轮反复请求，
  /// 段评列表永远拿不到）。
  /// legado 的 `java.ajax` 同步执行，天然只有一次时间取值，不存在该问题。
  ///
  /// 锚点由 [ShuyuanSourceContext.beginReplayAnchor] 每阶段登记一次：同阶段
  /// 各轮同值（可收敛），跨阶段回到真实时间（token 过期等语义不变）。无活动
  /// 上下文（离线单测）时不冻结，保持原生行为。
  void _freezeReplayTime() {
    final int? anchor = ShuyuanSourceContext.current?.replayAnchorMs;
    if (anchor == null || anchor <= 0) {
      // 无活动上下文（离线单测/脱离阶段的求值）：恢复原生时间，避免沿用
      // 上一阶段冻结的时刻。
      try {
        runtime.evaluate(
            'try{ globalThis.__syFixedNow=null;'
            ' if (globalThis.__syNativeDate) globalThis.Date=globalThis.__syNativeDate;'
            ' if (globalThis.__syNativeDateNow) globalThis.Date.now=globalThis.__syNativeDateNow;'
            '}catch(e){}');
      } catch (_) {}
      return;
    }
    try {
      // `Date.now()` 与无参 `new Date()` / `Date()` 共用同一锚点，保证同一次
      // 求值里两种取时自洽（§153 R38-13：旧实现只冻结 Date.now，new Date()
      // 仍走真实时钟）。带参构造与 parse/UTC 保留原生语义。
      runtime.evaluate(
        '(function(g){'
        'var a=$anchor;'
        'g.__syFixedNow=a;'
        'if(!g.__syNativeDate) g.__syNativeDate=Date;'
        'if(!g.__syNativeDateNow) g.__syNativeDateNow=g.__syNativeDate.now;'
        'var N=g.__syNativeDate, NN=g.__syNativeDateNow;'
        'function SyDate(){'
        'var fixed=g.__syFixedNow;'
        'if(!(this instanceof SyDate)){'
        'return fixed!=null?new N(fixed).toString():N();'
        '}'
        'if(arguments.length===0) return new N(fixed!=null?fixed:NN());'
        'var A=[null];'
        'for(var i=0;i<arguments.length;i++) A.push(arguments[i]);'
        'return new (Function.prototype.bind.apply(N,A))();'
        '}'
        'SyDate.prototype=N.prototype;'
        'SyDate.parse=N.parse;'
        'SyDate.UTC=N.UTC;'
        'SyDate.now=function(){return g.__syFixedNow!=null?g.__syFixedNow:NN();};'
        'g.Date=SyDate;'
        '})(globalThis);',
      );
    } catch (_) {
      // 注入失败保持原生时间：脚本照常执行，只是重放可能不收敛。
    }
  }

  /// 执行 jsLib 源码；整段脚本解析失败（Rhino 专有语法）时按兼容写法
  /// 重试一次。仅在语法类错误且可改写时执行，避免把运行期错误误判为
  /// 脚本语法问题（鸿蒙 QuickJS 桥的错误文本无 `<eval>:` 定位，不能只靠
  /// 堆栈位置判定）。
  NexJsEvalResult _evalLibSource(String code) {
    final r = runtime.evaluate(code);
    if (!r.isError) return r;
    final msg = r.stringResult;
    if (!isLegacySyntaxFailure(msg)) return r;
    final adapted = adaptLegacyJs(code);
    if (identical(adapted, code)) return r;
    AppLog.instance.w('[书源JS] jsLib 含 Rhino 专有语法，按兼容写法重试');
    return runtime.evaluate(adapted);
  }

  /// 执行书源 jsLib（单段源码或 JSON 对象里的多个绝对 URL）。
  ///
  /// 对齐 legado `SharedJsScope`（审计 R29-15）：
  /// - 首个库失败即停止，后续库不再执行，本轮主脚本也不执行；
  /// - 下载未就绪时登记待抓取并同样阻断本轮（基准里下载失败直接抛错）；
  /// - 只要没跑完，就置脏标记让下次尝试前重建干净作用域，避免部分全局叠加。
  _JsLibState _applyJsLib(ShuyuanSourceContext ctx) {
    final lib = ctx.jsLib;
    // legado 的库在顶层作用域执行，没有 `book` 绑定：脚本读 `book` 得到
    // null 而不是上一个阶段的旧书代理（审计 R29-14）。
    try {
      runtime.evaluate('globalThis.book = null;');
    } catch (_) {}
    if (lib.trimLeft().startsWith('{')) {
      final urls = _jsLibUrls(lib);
      if (urls != null) {
        var missing = false;
        for (final u in urls) {
          if (ctx.ajaxCache.containsKey(u)) continue;
          missing = true;
          if (!ctx.ajaxPending.contains(u)) ctx.ajaxPending.add(u);
        }
        if (missing) {
          // 还没开始执行，作用域是干净的；下载完成后本轮再执行。
          _jsLibApplied = null;
          _jsLibDirty = false;
          return _JsLibState.pending;
        }
        for (var i = 0; i < urls.length; i++) {
          final u = urls[i];
          final code = ctx.ajaxCache[u] ?? '';
          final usable = code.isNotEmpty &&
              !ShuyuanSourceContext.looksLikeAjaxFailure(code);
          if (!usable) {
            _jsLibApplied = null;
            // 前面已有库执行过 → 它们的全局必须随重试丢弃（R29-15）；首个
            // 库就失败时没有可叠加的旧全局，不必重建运行时。重建只做一次，
            // 同一份内容再失败不再重灌预置脚本。
            _jsLibDirty = i > 0 || _jsLibCleanRetryFor != lib;
            if (_jsLibDirty) _jsLibCleanRetryFor = lib;
            AppLog.instance.w('[书源JS] jsLib 下载结果不可用，本轮不执行脚本: $u');
            return _JsLibState.failed;
          }
          final r = _evalLibSource(code);
          if (r.isError) {
            _jsLibApplied = null;
            _jsLibDirty = i > 0 || _jsLibCleanRetryFor != lib;
            if (_jsLibDirty) _jsLibCleanRetryFor = lib;
            AppLog.instance
                .w('[书源JS] jsLib 下载脚本执行失败 $u: ${r.stringResult}');
            return _JsLibState.failed;
          }
        }
        _jsLibApplied = lib;
        _jsLibDirty = false;
        _jsLibCleanRetryFor = null;
        _restoreBridgeGlobals();
        return _JsLibState.applied;
      }
    }
    final r = _evalLibSource(lib);
    if (r.isError) {
      _jsLibApplied = null;
      _jsLibDirty = _jsLibCleanRetryFor != lib;
      if (_jsLibDirty) _jsLibCleanRetryFor = lib;
      AppLog.instance.w('[书源JS] jsLib 执行失败: ${r.stringResult}');
      return _JsLibState.failed;
    }
    _jsLibApplied = lib;
    _jsLibDirty = false;
    _jsLibCleanRetryFor = null;
    _restoreBridgeGlobals();
    return _JsLibState.applied;
  }

  /// jsLib 在同一个 QuickJS 全局求值，`var cache/cookie/source` 会顶掉预置
  /// 桥。基准里规则绑定的 cache/cookie/source 在独立求值作用域，始终可见；
  /// 这里在库执行后把桥引用还原（§153 R38-18）。
  void _restoreBridgeGlobals() {
    final rt = _runtime;
    if (rt == null) return;
    try {
      rt.evaluate('''
try {
  if (globalThis.__syBridgeCache) globalThis.cache = globalThis.__syBridgeCache;
  if (globalThis.__syBridgeCookie) globalThis.cookie = globalThis.__syBridgeCookie;
  if (globalThis.__syBridgeSource) globalThis.source = globalThis.__syBridgeSource;
} catch (e) {}
''');
    } catch (_) {}
  }

  /// eval 成功后统一排空 java.* 桥的三类宿主交互：
  /// toast/longToast → [JavaFeedback.onToast]（缺省运行日志）、
  /// log/logType → 运行日志、put → [_lastJavaVars]（由变量表持有方取走）。
  ///
  /// [suppressOneShot]（审计 X10）：本轮之后脚本还会因未结算的密码学 op
  /// 整段重放时，一次性副作用（toast/log/copyText/open）在中间轮丢弃——
  /// 最终轮会重新产生并提交，与 legado「脚本执行时刻恰好一次」对齐。
  /// 状态类 op（cookie/变量/缓存）幂等，照常回放以保持收敛。
  void _drainJavaBridge({bool suppressOneShot = false}) {
    // 每轮排空只反映本轮 eval：删除表先清空，避免上一轮未被取走的键
    // 落到后面的求值里误删变量。
    _lastJavaDeletedVars = const {};
      _lastJavaPutLog = const [];
    Map<String, dynamic>? payload;
    try {
      final r = runtime.evaluate(javaDrainExpr);
      if (!r.isError && r.stringResult.isNotEmpty) {
        final decoded = jsonDecode(r.stringResult);
        if (decoded is Map<String, dynamic>) payload = decoded;
      }
    } catch (_) {
      return;
    }
    if (payload == null) return;
    final toasts = payload['t'];
    if (toasts is List && !suppressOneShot) {
      final activeCtx = ShuyuanSourceContext.current;
      for (final t in toasts) {
        if (t is Map) {
          final msg = t['msg']?.toString() ?? '';
          final long = t['long'] == true;
          if (msg.isEmpty) continue;
          if (activeCtx != null && activeCtx.deferFeedback) {
            activeCtx.deferredToasts.add((msg: msg, long: long));
            continue;
          }
          final sink = JavaFeedback.onToast;
          if (sink != null) {
            sink(msg, long: long);
          } else {
            AppLog.instance.i('[书源toast] $msg');
          }
        }
      }
    }
    final logs = payload['l'];
    if (logs is List && !suppressOneShot) {
      for (final l in logs) {
        final msg = l?.toString() ?? '';
        if (msg.isEmpty) continue;
        final sink = JavaFeedback.onLog;
        if (sink != null) {
          sink(msg);
        } else {
          AppLog.instance.d('[书源log] $msg');
        }
      }
    }
    final vars = payload['v'];
    if (vars is Map) {
      // 注入对象写操作（__syop_* 前缀，JSON 序列化的 op 记录）先行剥离，
      // 回放到活动上下文；其余进入 _lastJavaVars 供变量表持有方取走。
      final syops = <Map<String, dynamic>>[];
      final cleanVars = <String, String>{};
      var hadSyop = false;
      vars.forEach((k, v) {
        final key = k.toString();
        if (key.startsWith('__syop_')) {
          hadSyop = true;
          try {
            final decoded = jsonDecode(v?.toString() ?? '');
            if (decoded is Map<String, dynamic>) {
              // 一次性副作用在中间轮丢弃（最终轮重放时会重新入队）。
              if (!suppressOneShot ||
                  !_oneShotOps.contains(decoded['op']?.toString())) {
                syops.add(decoded);
              }
            }
          } catch (_) {}
          return;
        }
        if (v != null) cleanVars[key] = v.toString();
      });
      _lastJavaVars = cleanVars;
      if (syops.length > 1) {
        // 按跨类别单调序号显式排序后再回放，不依赖 JS 对象键遍历顺序
        // （审计 §110.3.1）。
        syops.sort((a, b) {
          final na = a['n'] is num
              ? (a['n'] as num)
              : num.tryParse('${a['n']}');
          final nb = b['n'] is num
              ? (b['n'] as num)
              : num.tryParse('${b['n']}');
          if (na == null || nb == null) return 0;
          return na.compareTo(nb);
        });
      }
      final deleted = payload['d'];
      if (deleted is List) {
        _lastJavaDeletedVars = <String>{
          for (final k in deleted)
            if (k != null && k.toString().isNotEmpty) k.toString(),
        };
      } else {
        _lastJavaDeletedVars = const {};
      }
      if (hadSyop) {
        // 已读即删：即使本轮没有活动上下文（op 只能丢弃），也必须从 JS 侧
        // __javaVars 清掉。旧实现只在 syops 非空时清理，ctx 为空时 op 残留
        // 在全局对象里，会在「下一次恰好有 ctx」的排空里被迟到重放
        // （表现为 cookie / 源变量莫名晚一步写入）。
        runtime.evaluate(
            'if (globalThis.__javaVars) { for (var k in globalThis.__javaVars) '
            '{ if (String(k).indexOf("__syop_") === 0) '
            'delete globalThis.__javaVars[k]; } }');
      }
      // §185 R64-01：java.put 完整写入日志 `[seq, key, value]`
      // （apply 见 analyze_rule._applyJavaRuleOps，按 op.q 分批同步）。
      _lastJavaPutLog = _parseJavaPutLog(payload['vs']);
      final ctx = ShuyuanSourceContext.current;
      // §186 R65-02：规则桥（deferSyValueOps）把变量值层 syOp 留到宿主按
      // op 序号回放时再应用，保证嵌套求值读到的是「调用点之前」的 ctx
      // 状态；其余调用方保持 drain 时立即应用（行为不变）。
      if (deferSyValueOps && ctx != null) {
        final deferred = <Map<String, dynamic>>[];
        final immediate = <Map<String, dynamic>>[];
        for (final op in syops) {
          if (isDeferredValueOp(op['op']?.toString() ?? '')) {
            deferred.add(op);
          } else {
            immediate.add(op);
          }
        }
        _pendingValueOps = deferred;
        if (immediate.isNotEmpty) ctx.applyOps(immediate);
        if (syops.isNotEmpty) ctx.persistIfNeeded();
      } else {
        _pendingValueOps = const [];
        if (ctx != null && syops.isNotEmpty) {
          ctx.applyOps(syops);
          // 持久化（fire-and-forget：下一轮种子取内存镜像）。
          ctx.persistIfNeeded();
        }
      }
    }
    // 本轮 JS chapter 绑定快照（未绑定章节时 drain 表达式给 null）。
    final chapterVars = payload['c'];
    if (chapterVars is Map) {
      final clean = <String, String>{};
      chapterVars.forEach((k, v) {
        if (v != null) clean[k.toString()] = v.toString();
      });
      _lastJavaChapterVars = clean;
    } else {
      _lastJavaChapterVars = const {};
    }
    // 章节普通变量删除集：显式回传，宿主按集合 putVariable(k, null)。
    final chapterDeleted = payload['cd'];
    _lastJavaChapterDeleted = chapterDeleted is List
        ? <String>{
            for (final k in chapterDeleted)
              if (k != null && k.toString().isNotEmpty) k.toString(),
          }
        : const {};
    // 章节大变量：整表快照 + 本轮删除集（删除必须显式回传，否则宿主旧值
    // 会被下一轮种子重新注入，表现为“删了又回来”）。
    final chapterBig = payload['bc'];
    _lastJavaChapterBigVars = chapterBig is Map
        ? <String, String>{
            for (final e in chapterBig.entries)
              if (e.value != null) '${e.key}': '${e.value}',
          }
        : const {};
    final chapterBigDeleted = payload['bd'];
    _lastJavaChapterBigDeleted = chapterBigDeleted is List
        ? <String>{
            for (final k in chapterBigDeleted)
              if (k != null && '$k'.isNotEmpty) '$k',
          }
        : const {};
  }

  String evalWithResult(String jsStr, {Map<String, dynamic>? bindings}) {
    return eval(jsStr, bindings: bindings);
  }

  /// §185 R64-01：解析 `java.put` 写入日志（`[[seq, key, value], ...]`），
  /// 丢弃非法项；value 为 null 表示删除。
  static List<List<dynamic>> _parseJavaPutLog(dynamic raw) {
    if (raw is! List) return const [];
    final out = <List<dynamic>>[];
    for (final item in raw) {
      if (item is! List || item.length < 3) continue;
      final n = item[0] is num ? (item[0] as num).toInt() : int.tryParse('${item[0]}');
      final key = '${item[1]}';
      if (n == null || key.isEmpty) continue;
      out.add([n, key, item[2] == null ? null : '${item[2]}']);
    }
    return out;
  }

  /// 截断脚本为单行摘要（日志用，避免长脚本刷屏）。
  static String _brief(String js) {
    final oneLine = js.replaceAll('\n', ' ').trim();
    return oneLine.length > 140 ? '${oneLine.substring(0, 140)}…' : oneLine;
  }

  String _toJsValue(dynamic value) {
    if (value is RawJs) return value.expr;
    if (value == null) return 'null';
    if (value is String) return '"${_escapeJs(value)}"';
    if (value is num) return value.toString();
    if (value is bool) return value.toString();
    if (value is List) {
      final items = value.map(_toJsValue).join(',');
      return '[$items]';
    }
    if (value is Map) {
      final entries = value.entries.map((e) => '"${_escapeJs(e.key.toString())}":${_toJsValue(e.value)}').join(',');
      return '{$entries}';
    }
    return '"${_escapeJs(value.toString())}"';
  }

  String _escapeJs(String s) {
    return s
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"')
        .replaceAll('\n', '\\n')
        .replaceAll('\r', '\\r')
        .replaceAll('\t', '\\t')
        // JS 行分隔符/段分隔符（正文等文本可能含，直接放入 JS 字符串字面量
        // 会触发 SyntaxError，须按 \u 转义）。
        .replaceAll('\u2028', '\\u2028')
        .replaceAll('\u2029', '\\u2029');
  }

  /// jsLib JSON 对象（`{"name":"https://host/lib.js"}`）里的绝对脚本 URL。
  /// 解析失败返回 null（按普通 JS 内容处理）。
  static List<String>? _jsLibUrls(String lib) {
    try {
      final decoded = jsonDecode(lib);
      if (decoded is! Map) return null;
      final urls = <String>[];
      for (final v in decoded.values) {
        final s = v?.toString() ?? '';
        if (s.startsWith('http://') || s.startsWith('https://')) {
          urls.add(s);
        }
      }
      return urls;
    } catch (_) {
      return null;
    }
  }

  void dispose() {
    // 若本实例仍挂在按源池里，一并摘除，避免池中留下已释放的引擎。
    _pool.removeWhere((_, engine) => identical(engine, this));
    _runtime?.dispose();
    _runtime = null;
    // 运行时重建后需重新注入预置脚本。
    _preludeInjected = false;
    _preludeAttempts = 0;
    _jsLibApplied = null;
    _jsLibDirty = false;
    _lastBindingKeys = const <String>{};
    _activeEvalDeadline = null;
    _clearSyncedCaches();
  }
}
