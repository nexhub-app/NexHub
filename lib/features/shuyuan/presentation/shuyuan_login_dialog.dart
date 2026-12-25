/// legado 书源登录入口（P2-1）。
///
/// loginUrl 形态分派：
/// - URL（非脚本）→ [ShuyuanBrowserScreen]，完成时回传 Cookie 至
///   书源上下文覆盖层（per-source overlay）；
/// - `@js:`/`<js>` 脚本 → loginUi（RowUi）表单收集值写入 ctx.loginInfo →
///   执行脚本（mini-settle：脚本内 java.ajax 走确定性重放）。
///
/// 表单行按 legado `RowUi` 类型渲染（text/password/button/toggle/select），
/// 行 action 以 `loginJs + action` 求值（绑定 result/isLongClick），
/// viewName 支持单引号字面量与脚本求值。
///
/// loginCheckJs 校验由 WebBook 五个入口对首响应消费
/// （AnalyzeUrl.applyLoginCheck，code==500 → ShuyuanLoginRequiredException）。
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/models/plugin_config.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/navigation/app_page_route.dart';
import '../analyze/analyze_url.dart';
import '../analyze/js_engine.dart';
import '../analyze/source_context.dart';
import '../model/book_source.dart';
import '../shuyuan_source_service.dart';
import 'shuyuan_browser_screen.dart';
import 'shuyuan_interactive.dart';
import 'shuyuan_variable_dialog.dart' show isShuyuanSourceConfig;

/// 提取书源的 loginUrl（selectors['xiaoshuo'] 原图内）。
String? shuyuanLoginUrl(PluginConfig source) {
  if (!isShuyuanSourceConfig(source)) return null;
  final xiaoshuo = source.selectors!['xiaoshuo'] as Map<String, dynamic>;
  final v = xiaoshuo['loginUrl'];
  if (v == null) return null;
  final s = '$v'.trim();
  return s.isEmpty ? null : s;
}

/// 提取书源的 loginUi 原文（RowUi 数组，或 `@js:`/`<js>` 脚本、JSON 字符串）。
Object? shuyuanLoginUiRaw(PluginConfig source) {
  if (!isShuyuanSourceConfig(source)) return null;
  return source.selectors!['xiaoshuo']['loginUi'];
}

/// loginUi 值 → RowUi 映射列表（JSON 字符串/数组两种形态）。
List<Map<String, dynamic>> rowsFromLoginUi(Object? value) {
  if (value == null) return const [];
  try {
    final decoded = value is String
        ? (value.trim().isEmpty ? null : jsonDecode(value))
        : value;
    if (decoded is List) {
      return [
        for (final e in decoded)
          if (e is Map) Map<String, dynamic>.from(e.cast<String, dynamic>()),
      ];
    }
  } catch (_) {}
  return const [];
}

/// 提取书源的 loginUi（RowUi 数组，JSON 字符串或数组形态）。
List<Map<String, dynamic>> shuyuanLoginUi(PluginConfig source) =>
    rowsFromLoginUi(shuyuanLoginUiRaw(source));

/// 登录表单行（legado `RowUi`：type/action/chars/default/viewName/style）。
class ShuyuanLoginRow {
  ShuyuanLoginRow({
    required this.name,
    required this.type,
    this.action,
    this.chars = const <String>[],
    this.defaultValue,
    this.viewName,
    this.flexGrow = 0,
    this.flexBasisPercent = -1,
    this.wrapBefore = false,
    this.justifySelf = 'auto',
  }) : title = name;

  final String name;

  /// text / password / button / toggle / select（未知类型按文本行渲染）。
  final String type;
  final String? action;
  final List<String> chars;
  final String? defaultValue;
  final String? viewName;
  final double flexGrow;
  final double flexBasisPercent;
  final bool wrapBefore;
  final String justifySelf;

  /// viewName 解析后的显示名（[shuyuanLoginRowTitle] 写入）。
  String title;

  static ShuyuanLoginRow fromJson(Map<String, dynamic> row) {
    final style = row['style'];
    final styleMap =
        style is Map ? style.cast<dynamic, dynamic>() : const <dynamic, dynamic>{};
    double numOf(String key, double fallback) {
      final v = styleMap[key];
      if (v is num) return v.toDouble();
      return double.tryParse('${v ?? ''}') ?? fallback;
    }

    return ShuyuanLoginRow(
      name: '${row['name'] ?? ''}'.trim(),
      type: '${row['type'] ?? 'text'}'.trim().toLowerCase(),
      action: row['action'] == null ? null : '${row['action']}',
      chars: <String>[
        for (final c in (row['chars'] as List?) ?? const <dynamic>[])
          if (c != null) '$c',
      ],
      defaultValue: row['default'] == null ? null : '${row['default']}',
      viewName: row['viewName'] == null ? null : '${row['viewName']}',
      flexGrow: numOf('layout_flexGrow', 0),
      flexBasisPercent: numOf('layout_flexBasisPercent', -1),
      wrapBefore: styleMap['layout_wrapBefore'] == true,
      justifySelf: '${styleMap['layout_justifySelf'] ?? 'auto'}',
    );
  }
}

/// loginUi 原始行 → 表单行（名字为空的行丢弃，对齐「无名行不产值」）。
List<ShuyuanLoginRow> shuyuanLoginRows(List<Map<String, dynamic>> ui) => <
    ShuyuanLoginRow>[
  for (final row in ui)
    if ('${row['name'] ?? ''}'.trim().isNotEmpty)
      ShuyuanLoginRow.fromJson(row),
];

/// 表单初始值（legado buildForm/getLoginInfoMap 口径）：
/// toggle/select 已有非空值优先，否则 `default`，再否则 `chars.first`；
/// 文本类已有值优先，否则 `default`。button/label 不产值。
Map<String, String> shuyuanLoginRowDefaults(
  List<ShuyuanLoginRow> rows,
  Map<String, String> saved,
) {
  final values = <String, String>{};
  for (final row in rows) {
    if (row.type == 'button' || row.type == 'label') continue;
    final existing = saved[row.name];
    if (row.type == 'toggle' || row.type == 'select') {
      values[row.name] = (existing != null && existing.isNotEmpty)
          ? existing
          : (row.defaultValue ??
              (row.chars.isNotEmpty ? row.chars.first : ''));
    } else {
      values[row.name] = existing ?? row.defaultValue ?? '';
    }
  }
  return values;
}

/// 行显示名（legado `SourceLoginViewModel.resolveTitle`）：
/// 3..19 长度且首尾单引号 → 字面量去引号；否则脚本求值，空结果回落 name。
String shuyuanLoginRowTitle(
  ShuyuanLoginRow row,
  String? Function(String script)? evaluate,
) {
  final viewName = row.viewName;
  if (viewName == null || viewName.isEmpty) return row.name;
  if (viewName.length >= 3 &&
      viewName.length <= 19 &&
      viewName.startsWith("'") &&
      viewName.endsWith("'")) {
    return viewName.substring(1, viewName.length - 1);
  }
  final out = evaluate?.call(viewName);
  return (out == null || out.isEmpty) ? row.name : out;
}

/// toggle 点击循环：当前值在 chars 的下一项（未匹配时回落首项）。
String shuyuanLoginToggleNext(String current, List<String> chars) {
  final options = chars.isEmpty ? const <String>['chars', 'is null'] : chars;
  final index = options.indexOf(current);
  return options[index < 0 ? 0 : (index + 1) % options.length];
}

const int _loginFormMaxSpan = 6;

/// 行分组布局（legado `calculateFlexRows` 移植，maxSpan=6）：
/// 文本行整行独占（basisPercent=1 + wrapBefore），其余行按
/// style 的 flexGrow/basisPercent/wrapBefore 拼行。
List<List<(ShuyuanLoginRow, int)>> shuyuanLoginRowsLayout(
  List<ShuyuanLoginRow> rows, {
  int maxSpan = _loginFormMaxSpan,
}) {
  final result = <List<(ShuyuanLoginRow, int)>>[];
  var current = <(ShuyuanLoginRow, int)>[];
  var currentSpan = 0;

  void fillTail() {
    if (current.isEmpty) return;
    final remain = maxSpan - currentSpan;
    if (remain <= 0) return;
    final spans = current.map((e) => e.$2).toSet();
    if (spans.length == 1 && current.length > 1) {
      final addEach = remain ~/ current.length;
      var extra = remain % current.length;
      for (var i = 0; i < current.length; i++) {
        var add = addEach;
        if (extra > 0) {
          extra -= 1;
          add += 1;
        }
        current[i] = (current[i].$1, current[i].$2 + add);
      }
    } else {
      current[current.length - 1] =
          (current.last.$1, current.last.$2 + remain);
    }
    currentSpan += remain;
  }

  for (final row in rows) {
    final isTextRow = !<String>{'button', 'select', 'toggle'}.contains(row.type);
    final int span;
    if (isTextRow || row.wrapBefore || row.flexBasisPercent >= 1) {
      span = maxSpan;
    } else if (row.flexBasisPercent > 0) {
      span = (maxSpan * row.flexBasisPercent).round().clamp(1, maxSpan);
    } else if (row.flexGrow > 0) {
      span = 3;
    } else {
      span = 2;
    }
    if ((row.wrapBefore && current.isNotEmpty) ||
        (currentSpan + span > maxSpan)) {
      fillTail();
      result.add(current);
      current = <(ShuyuanLoginRow, int)>[];
      currentSpan = 0;
    }
    current.add((row, span));
    currentSpan += span;
    if (currentSpan >= maxSpan) {
      result.add(current);
      current = <(ShuyuanLoginRow, int)>[];
      currentSpan = 0;
    }
  }
  if (current.isNotEmpty) {
    fillTail();
    result.add(current);
  }
  return result;
}

/// 登录表单控件（legado `SourceLoginFormSheet` 行渲染口径）。
///
/// [values] 是调用方持有的可变表：控件用其初始化，改动直接写回。
/// [onAction] 对应 legado `runRowAction`（text 行输入完成、toggle/select
/// 值变化、button 点击均触发）。
/// 登录表单的外部控制面：脚本 `java.upLoginData` / `java.reLoginView` 写回
/// 界面用（legado 的 ViewModel 直接改 loginData 再让 Compose 重组）。
class ShuyuanLoginFormController {
  void Function(Map<String, String> delta)? _apply;
  void Function(Map<String, String> next)? _replace;

  /// 把增量值写进输入框（不存在对应行的键忽略）。
  void apply(Map<String, String> delta) {
    if (delta.isEmpty) return;
    _apply?.call(delta);
  }

  /// 整表替换（`java.upLoginData(null)` 重置为行默认值，§153 R38-07）：
  /// 清掉不在 [next] 里的旧键并按新表刷新输入框。
  void replace(Map<String, String> next) {
    final r = _replace;
    if (r == null) {
      apply(next);
      return;
    }
    r(Map<String, String>.from(next));
  }
}

class ShuyuanLoginForm extends StatefulWidget {
  const ShuyuanLoginForm({
    super.key,
    required this.rows,
    required this.values,
    this.onAction,
    this.onChanged,
    this.controller,
  });

  final List<ShuyuanLoginRow> rows;
  final Map<String, String> values;

  /// 行动作回调（legado `runRowAction`）：[isLongClick] 透传给脚本的
  /// `isLongClick` 绑定（按钮行长按为 true）。
  final Future<void> Function(ShuyuanLoginRow row, bool isLongClick)?
      onAction;

  /// 单值变更回调（legado `SourceLoginViewModel`：编辑立即写回 loginInfo）。
  final void Function(ShuyuanLoginRow row, String value)? onChanged;

  /// 脚本回传值的写入口（`upLoginData` / `reLoginView`）。
  final ShuyuanLoginFormController? controller;

  @override
  State<ShuyuanLoginForm> createState() => _ShuyuanLoginFormState();
}

class _ShuyuanLoginFormState extends State<ShuyuanLoginForm> {
  final Map<String, TextEditingController> _controllers =
      <String, TextEditingController>{};
  final Map<String, FocusNode> _focusNodes = <String, FocusNode>{};
  final Set<String> _focusWired = <String>{};

  /// 文本行获得焦点时的值：失焦时对比决定是否提交（有改动才触发 action）。
  final Map<String, String> _focusEnterValues = <String, String>{};

  @override
  void initState() {
    super.initState();
    for (final row in widget.rows) {
      if (_isTextRow(row)) {
        _controllers[row.name] =
            TextEditingController(text: widget.values[row.name] ?? '');
      }
    }
    widget.controller?._apply = _applyDelta;
    widget.controller?._replace = _replaceValues;
  }

  /// 行表重建（`reLoginView` / 行脚本刷新）：为新增文本行补建输入控制器，
  /// 移除已消失行的控制器，并按当前 values 同步文本（旧实现只在 initState
  /// 建控制器，重建后新增文本行渲染为空、旧行控制器泄漏）。
  @override
  void didUpdateWidget(covariant ShuyuanLoginForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    final names = <String>{};
    for (final row in widget.rows) {
      if (!_isTextRow(row)) continue;
      names.add(row.name);
      final text = widget.values[row.name] ?? '';
      final existing = _controllers[row.name];
      if (existing == null) {
        _controllers[row.name] = TextEditingController(text: text);
      } else if (existing.text != text) {
        existing.text = text;
      }
    }
    final stale = _controllers.keys.where((k) => !names.contains(k)).toList();
    for (final name in stale) {
      _controllers.remove(name)?.dispose();
      _focusNodes.remove(name)?.dispose();
    }
    _focusWired.removeWhere((k) => !names.contains(k));
    _focusEnterValues.removeWhere((k, _) => !names.contains(k));
    widget.controller?._apply = _applyDelta;
    widget.controller?._replace = _replaceValues;
  }

  /// 脚本回传的增量值：同步 `values`（提交/脚本读取都走它）与输入框。
  void _applyDelta(Map<String, String> delta) {
    if (!mounted) return;
    setState(() {
      delta.forEach((k, v) {
        widget.values[k] = v;
        final c = _controllers[k];
        if (c != null && c.text != v) c.text = v;
      });
    });
  }

  /// 整表替换（`upLoginData(null)` 重置行默认值）：旧键清空，文本输入框
  /// 按新表刷新。
  void _replaceValues(Map<String, String> next) {
    if (!mounted) return;
    setState(() {
      widget.values
        ..clear()
        ..addAll(next);
      for (final row in widget.rows) {
        if (!_isTextRow(row)) continue;
        final c = _controllers[row.name];
        final text = widget.values[row.name] ?? '';
        if (c != null && c.text != text) c.text = text;
      }
    });
  }

  @override
  void dispose() {
    if (widget.controller?._apply == _applyDelta) {
      widget.controller?._apply = null;
    }
    if (widget.controller?._replace == _replaceValues) {
      widget.controller?._replace = null;
    }
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    for (final node in _focusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  static bool _isTextRow(ShuyuanLoginRow row) =>
      !<String>{'button', 'select', 'toggle'}.contains(row.type);

  @override
  Widget build(BuildContext context) {
    final layout = shuyuanLoginRowsLayout(widget.rows);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final group in layout)
          Padding(
            padding: const EdgeInsets.only(bottom: AppTokens.spaceSm),
            child: Row(
              children: <Widget>[
                for (var i = 0; i < group.length; i++) ...<Widget>[
                  if (i > 0) const SizedBox(width: AppTokens.spaceSm),
                  Expanded(
                    flex: group[i].$2,
                    child: _buildRow(context, group[i].$1),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildRow(BuildContext context, ShuyuanLoginRow row) {
    final current = widget.values[row.name] ?? '';
    if (row.type == 'button') {
      // legado（审计 U28）：按钮行支持长按——action 以 isLongClick=true 执行。
      return FilledButton.tonal(
        onPressed: () => widget.onAction?.call(row, false),
        onLongPress: () => widget.onAction?.call(row, true),
        child: Text(row.title),
      );
    }
    if (row.type == 'toggle') {
      final text = row.justifySelf == 'right'
          ? '${row.title}$current'
          : '$current${row.title}';
      return OutlinedButton(
        onPressed: () {
          final next = shuyuanLoginToggleNext(current, row.chars);
          setState(() => widget.values[row.name] = next);
          widget.onChanged?.call(row, next);
          widget.onAction?.call(row, false);
        },
        onLongPress: () => widget.onAction?.call(row, true),
        child: Text(text, overflow: TextOverflow.ellipsis),
      );
    }
    if (row.type == 'select') {
      final options = row.chars;
      return PopupMenuButton<String>(
        tooltip: '',
        onSelected: (value) {
          if (value == current) return;
          setState(() => widget.values[row.name] = value);
          widget.onChanged?.call(row, value);
          widget.onAction?.call(row, false);
        },
        itemBuilder: (_) => <PopupMenuEntry<String>>[
          for (final option in options)
            PopupMenuItem<String>(value: option, child: Text(option)),
        ],
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            border: Border.all(color: Theme.of(context).colorScheme.outline),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Expanded(
                child: Text(
                  '${row.title} $current',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Icon(Icons.arrow_drop_down, size: 18),
            ],
          ),
        ),
      );
    }
    final controller = _controllers[row.name];
    if (controller == null) return const SizedBox.shrink();
    // legado（审计 U28）：文本行在「失焦且内容有改动」时也提交 action
    //（SourceLoginSheets 的 onFocusChanged → ValueCommitted），不只回车。
    // Focus 的 onFocusChanged 在 material_ui fork 缺失，用 FocusNode 监听等价实现。
    final node = _focusNodes.putIfAbsent(row.name, FocusNode.new);
    if (!_focusWired.contains(row.name)) {
      _focusWired.add(row.name);
      node.addListener(() {
        if (node.hasFocus) {
          _focusEnterValues[row.name] = controller.text;
          return;
        }
        final entered = _focusEnterValues[row.name];
        if (entered != null && controller.text != entered) {
          widget.onAction?.call(row, false);
        }
      });
    }
    return TextField(
      controller: controller,
      focusNode: node,
      obscureText: row.type == 'password',
      onChanged: (value) {
        widget.values[row.name] = value;
        widget.onChanged?.call(row, value);
      },
      onSubmitted: (_) => widget.onAction?.call(row, false),
      decoration: InputDecoration(isDense: true, labelText: row.title),
    );
  }
}

/// 登录脚本求值结果：是否成功、最后一次失败原因，以及「脚本未声明
/// `login()`」这一特定失败（legado confirm 用 throw 区分的两类错误）。
class ShuyuanLoginScriptOutcome {
  const ShuyuanLoginScriptOutcome({
    required this.ok,
    this.error,
    this.missingLoginFunction = false,
  });

  final bool ok;
  final String? error;
  final bool missingLoginFunction;
}

/// legado `SourceLoginViewModel.confirm` 的按钮调用尾缀：表单确认后必须
/// 真正执行 `login()`，函数缺失按 legado 原文抛错。
///
/// [ShuyuanSourceContext] 预置的 `login` 兜底（仅 toast）不算实现，故用它
/// 身上的 `__syFallback` 标记排除。
const String kShuyuanLoginCallJs =
    "if (typeof login == 'function' && !login.__syFallback) {"
    " login.apply(this); } else {"
    " throw new Error('Function login not implements!!!'); }";

/// 登录脚本求值（mini-settle：脚本内 java.ajax 走确定性重放）。
/// 供登录提交与行 action 共用；[bindings] 同 [JsEngine.eval]。
Future<ShuyuanLoginScriptOutcome> evalShuyuanLoginScript(
  ShuyuanSourceContext ctx,
  JsEngine engine,
  XiaoshuoBookSource bookSource,
  PluginConfig pluginSource,
  String script, {
  Map<String, dynamic>? bindings,
}) async {
  return ShuyuanSourceContext.run(ctx, () async {
    var deadline = DateTime.now().add(const Duration(seconds: 120));
    String? lastError;
    // 登录脚本上下文：`java.reLoginView` 在登录里重载表单、在发现页里
    // 重取分类，靠这个标记分流（页面/沙箱全局同名开关）。
    ctx.inLoginScript = true;
    final loginScript = 'globalThis.__syInLoginScript = true;\n$script';
    for (var pass = 0; pass < 10; pass++) {
      ctx.ajaxPending.clear();
      ctx.webviewPending.clear();
      // 顺序表与本轮待办同生命周期（RJ02）。
      ctx.replayOrder.clear();
      ctx.clearScriptDelays();
      final outcome = engine.evalChecked(loginScript, bindings: bindings);
      final out = outcome.value;
      lastError = outcome.error;
      if (ctx.ajaxPending.isEmpty &&
          ctx.fileOpPending.isEmpty &&
          ctx.webviewPending.isEmpty &&
          !hasPendingInteractive(ctx)) {
        // 有输出，或本轮确实发过请求并重放过，才算执行成功。
        return _loginOutcome(pass > 0 || out.isNotEmpty, lastError);
      }
      if (!DateTime.now().isBefore(deadline)) {
        return _loginOutcome(false, lastError);
      }
      final interactive = await settleShuyuanReplay(
        ctx,
        bookSource,
        pluginSource: pluginSource,
        openBrowsers: true,
      );
      deadline = deadline.add(interactive.waited);
      final fetched = interactive.fetched;
      // 本轮没有任何新进展：不再空转到预算耗尽。
      if (fetched == 0) {
        return _loginOutcome(pass > 0 || out.isNotEmpty, lastError);
      }
    }
    return _loginOutcome(false, lastError);
  }).whenComplete(() {
    ctx.inLoginScript = false;
  });
}

ShuyuanLoginScriptOutcome _loginOutcome(bool ok, String? error) {
  return ShuyuanLoginScriptOutcome(
    ok: ok,
    error: error,
    // legado 用同一句抛错区分「函数没实现」与普通脚本异常。
    missingLoginFunction: error != null &&
        error.contains('Function login not implements'),
  );
}

/// 登录入口形态（legado `SourceLoginViewModel`：按 `loginUi` 是否为空分派）。
enum ShuyuanLoginMode {
  /// 既无 loginUi 也无 loginUrl：无法登录。
  none,

  /// 有 loginUi：表单模式（loginUrl 可为空，登录逻辑在 loginJs/login 里）。
  form,

  /// 无 loginUi 但有 loginUrl：可见浏览器登录。
  web,
}

/// 登录形态判定：**先看 loginUi**，只有它为空才回落到 loginUrl。
///
/// 基准 `SourceLoginViewModel`：`mode = if (loginUi.isNullOrBlank()) Web else
/// Form`。旧实现按 loginUrl 形态分派，只有 loginUi、没有 loginUrl 的表单源
/// 直接被告知「未声明登录方式」（审计 U29-21）。
ShuyuanLoginMode shuyuanLoginModeOf(PluginConfig source) {
  if (shuyuanLoginUi(source).isNotEmpty) return ShuyuanLoginMode.form;
  final loginUrl = shuyuanLoginUrl(source);
  if (loginUrl == null) return ShuyuanLoginMode.none;
  // NexHub 既有超集：loginUrl 是脚本、且没有 loginUi 时仍走表单壳执行 login()
  // （基准会把它当 Web 地址加载而失败）。
  if (loginUrl.startsWith('@js:') || loginUrl.contains('<js>')) {
    return ShuyuanLoginMode.form;
  }
  return ShuyuanLoginMode.web;
}

/// 书源登录入口：按 [shuyuanLoginModeOf] 分派（应用内浏览器 / 表单脚本）。
Future<void> showShuyuanLogin(BuildContext context, PluginConfig source) async {
  final mode = shuyuanLoginModeOf(source);
  final rawLoginUrl = shuyuanLoginUrl(source);
  if (mode == ShuyuanLoginMode.none) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('该源未声明登录方式（loginUi / loginUrl）')),
    );
    return;
  }
  if (mode == ShuyuanLoginMode.form) {
    // 表单模式允许空 loginUrl：row action / `login()` 自会发请求。
    // loginUrl 是脚本时作为 loginJs 前置执行；是普通 URL 时表单模式不使用它
    // （基准 Form 模式只跑 loginUi + login()）。
    var loginJs = '';
    if (rawLoginUrl != null) {
      final absolute = _absoluteLoginUrl(source, rawLoginUrl);
      if (absolute.startsWith('@js:') || absolute.contains('<js>')) {
        loginJs = absolute;
      }
    }
    await _runFormLogin(context, source, loginJs);
    return;
  }
  // legado `SourceLoginViewModel`：打开前先
  // `NetworkUtils.getAbsoluteURL(source.key, loginUrl)`——相对 loginUrl
  //（`/login`、`login.php`）必须按书源地址补全，否则浏览器打开的是非法地址。
  final loginUrl = _absoluteLoginUrl(source, rawLoginUrl!);
  final ctx = await ShuyuanSourceContext.forSource(source.id);
  if (!context.mounted) return;
  // 可见浏览器带同一套认证头（源 header + 登录头 + Cookie 覆盖层 + UA），
  // 否则按未登录渲染（审计 UN25）。
  final headers = _authHeadersFor(source, loginUrl, ctx);
  final outcome = await Navigator.of(context).push<ShuyuanBrowserOutcome>(
    AppPageRoute<ShuyuanBrowserOutcome>(
      builder: (_) => ShuyuanBrowserScreen(
        url: loginUrl,
        title: source.name,
        source: source,
        requestHeaders: headers,
      ),
    ),
  );
  if (outcome != null) {
    for (final e in outcome.cookieHeaders.entries) {
      ctx.syncCookies(e.key, e.value);
    }
    await ctx.persistIfNeeded();
  }
}

/// 组装登录浏览器的认证头（失败时退回空表，浏览器仍可打开）。
Map<String, String> _authHeadersFor(
  PluginConfig source,
  String url,
  ShuyuanSourceContext ctx,
) {
  try {
    final xiaoshuo = source.selectors?['xiaoshuo'];
    if (xiaoshuo is! Map) return const <String, String>{};
    final bookSource = ShuyuanSource.fromJson(
      Map<String, dynamic>.from(xiaoshuo),
    ).toBookSource();
    ctx.bindSource(bookSource);
    return AnalyzeUrl.buildAuthHeaders(
      url: url,
      source: bookSource,
      ctx: ctx,
    );
  } catch (_) {
    return const <String, String>{};
  }
}

/// loginUrl 绝对化（legado `NetworkUtils.getAbsoluteURL(source.key, loginUrl)`）。
///
/// 脚本形态（`@js:` / `<js>`）与非 http(s) 协议（`data:`/`javascript:`）原样
/// 保留——它们不是网络地址，不能当相对路径拼。
String _absoluteLoginUrl(PluginConfig source, String loginUrl) {
  if (loginUrl.startsWith('@js:') || loginUrl.contains('<js>')) return loginUrl;
  final lower = loginUrl.toLowerCase();
  if (lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('data:') ||
      lower.startsWith('javascript:')) {
    return loginUrl;
  }
  final xiaoshuo = source.selectors?['xiaoshuo'];
  final key = xiaoshuo is Map ? '${xiaoshuo['bookSourceUrl'] ?? ''}'.trim() : '';
  final base = key.isNotEmpty ? key : source.site.baseUrl;
  if (base.isEmpty) return loginUrl;
  try {
    return Uri.parse(base).resolve(loginUrl).toString();
  } catch (_) {
    return loginUrl;
  }
}

Future<void> _runFormLogin(
  BuildContext context,
  PluginConfig source,
  String loginUrl,
) async {
  final l10n = AppLocalizations.of(context);
  final xiaoshuo = source.selectors!['xiaoshuo'] as Map<String, dynamic>;
  final ctx = await ShuyuanSourceContext.forSource(source.id);
  final vcRaw = xiaoshuo['variableComment'];
  final variableComment = vcRaw == null ? '' : '$vcRaw'.trim();

  final bookSource = ShuyuanSource.fromJson(
    Map<String, dynamic>.from(xiaoshuo),
  ).toBookSource();
  ctx.bindSource(bookSource);
  // 对齐 `SourceLoginViewModel.initialize`：`loginInfo = getLoginInfoMap()`
  // （已保存值，或按 loginUi 默认值自举并落库，§153 R38-05）。
  await ctx.ensureLoginInfoBootstrapped();
  final engine = JsEngine.forSource(source.id);
  final js = loginUrl.startsWith('@js:')
      ? loginUrl.substring(4)
      : _extractJsBody(loginUrl);

  final values = <String, String>{};
  var rows = <ShuyuanLoginRow>[];
  final formController = ShuyuanLoginFormController();

  /// 解析 loginUi：字符串形态先按 `@js:`/`<js>` 求值（legado `buildForm`），
  /// 再解析 RowUi 数组。`reLoginView`/`java.refreshExplore` 后重新调用即可
  /// 拿到脚本新生成的表单行（审计 UN32）。
  List<ShuyuanLoginRow> resolveRows() {
    Object? ui = shuyuanLoginUiRaw(source);
    if (ui is String) {
      final text = ui.trim();
      if (text.startsWith('@js:') || text.contains('<js>')) {
        try {
          final code =
              text.startsWith('@js:') ? text.substring(4) : _extractJsBody(text);
          ui = ShuyuanSourceContext.run(
            ctx,
            () => engine.eval(
              js.isEmpty ? code : '$js\n$code',
              bindings: <String, dynamic>{
                // 基准 buildForm/evaluate 的 `result` 绑定是已保存的
                // loginInfo（含自举默认值），不是尚未填充的输入表
                //（§153 R38-08）。
                'result': Map<String, String>.from(ctx.loginInfo),
              },
            ),
          );
        } catch (_) {
          ui = null;
        }
      }
    }
    final parsed = shuyuanLoginRows(rowsFromLoginUi(ui));
    for (final row in parsed) {
      row.title = shuyuanLoginRowTitle(row, (script) {
        try {
          return ShuyuanSourceContext.run(
            ctx,
            () => engine.eval(
              js.isEmpty ? script : '$js\n$script',
              bindings: <String, dynamic>{
                'result': Map<String, String>.from(ctx.loginInfo),
              },
            ),
          );
        } catch (_) {
          return null;
        }
      });
    }
    return parsed;
  }

  /// 按 loginInfo 重填表单值（首次打开与 reLoginView 重建共用）。
  void syncValues() {
    values
      ..clear()
      ..addAll(shuyuanLoginRowDefaults(rows, ctx.loginInfo));
  }

  rows = resolveRows();
  syncValues();

  /// 提交：写表单值 → 执行登录脚本 → 排空 upLoginData/reLoginView。
  /// 返回是否要求重建表单（脚本改动了 loginUi 生成的条件行）。
  Future<({ShuyuanLoginScriptOutcome outcome, bool reload})> runLogin() async {
    for (final row in rows) {
      if (row.type == 'button' || row.type == 'label') continue;
      ctx.loginInfo[row.name] = values[row.name] ?? '';
    }
    ctx.loginDirty = true;
    // 每次登录都重新抓取：清掉上次尝试的 ajax 缓存（宿主表 + JS 全局），
    // 否则重试会命中旧响应（典型是上次失败留下的登录页）。
    ctx.clearStageCaches();
    engine.resetReplayCaches();
    // legado confirm：先求值 loginJs，再显式 `login.apply(this)`——真正的
    // 登录请求写在 login() 里，只求值不调用等于没登录。绑定 result（表单值）
    // 与 isLongClick:false，和 legado 的求值环境一致。
    final outcome = await evalShuyuanLoginScript(
      ctx,
      engine,
      bookSource,
      source,
      js.isEmpty ? kShuyuanLoginCallJs : '$js\n$kShuyuanLoginCallJs',
      bindings: <String, dynamic>{
        'result': Map<String, String>.from(ctx.loginInfo),
        'isLongClick': false,
      },
    );
    // 提交脚本里的 upLoginData 也要落到 loginInfo（表单已关闭，只走数据面）。
    final reload = _drainLoginFormPushes(
      ctx,
      formController: formController,
      rows: rows,
    );
    await ctx.persistIfNeeded();
    return (outcome: outcome, reload: reload);
  }

  String messageOf(ShuyuanLoginScriptOutcome outcome) => outcome.ok
      ? l10n.bookSourceLoginSubmitted
      : outcome.missingLoginFunction
          ? l10n.bookSourceLoginMissingFunction
          : outcome.error != null
              ? l10n.bookSourceLoginScriptError(outcome.error!)
              : l10n.failed;

  if (!context.mounted) return;
  var submitting = false;
  final saved = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        title: Text(l10n.bookSourceLogin),
        content: SizedBox(
          width: 400,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (variableComment.isNotEmpty) ...<Widget>[
                  Text(variableComment,
                      style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: AppTokens.spaceSm),
                ],
                if (!rows.any((r) => r.type != 'button' && r.type != 'label'))
                  Text(l10n.bookSourceLoginNoForm,
                      style: Theme.of(context).textTheme.bodySmall),
                ShuyuanLoginForm(
                  rows: rows,
                  values: values,
                  controller: formController,
                  // 审计 UN31：编辑即写回 ctx.loginInfo 并标 dirty，后续行
                  // action（source.getLoginInfoMap / result）读到的是最新值，
                  // 不再停留在打开表单时的快照。
                  onChanged: (row, value) {
                    ctx.loginInfo[row.name] = value;
                    ctx.loginDirty = true;
                  },
                  onAction: (row, isLongClick) => _runRowAction(
                    context,
                    ctx,
                    engine,
                    bookSource,
                    source,
                    js,
                    row,
                    rows,
                    values,
                    formController,
                    isLongClick: isLongClick,
                    // 行脚本 reLoginView / refreshExplore → 按新 loginUi 重建
                    // 行表并回填（§153 R38-06，对齐 ViewModel.rebuildFromJs）。
                    onReloadForm: () {
                      if (!context.mounted) return;
                      rows = resolveRows();
                      syncValues();
                      setDialogState(() {});
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          // legado `SourceLoginViewModel` 的 ShowLoginHeader/DeleteLoginHeader/
          // CopyLoginHeader 三项操作面：脚本写入的登录头此前只能靠脚本自己
          // 删除，用户无从检查/清理。
          TextButton(
            onPressed: () => _showLoginHeaderSheet(context, ctx, l10n),
            child: Text(l10n.bookSourceLoginHeader),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(
                MaterialLocalizations.of(dialogContext).cancelButtonLabel),
          ),
          FilledButton(
            // 基准 `SourceLoginViewModel.confirm`：登录脚本在窗体关闭**之前**
            // 执行；失败时提示并留在表单里，用户可原地重试（旧实现先关窗再
            // 跑脚本，失败后只能从头再来）。
            onPressed: submitting
                ? null
                : () async {
                    setDialogState(() => submitting = true);
                    final result = await runLogin();
                    if (!dialogContext.mounted) return;
                    if (result.outcome.ok) {
                      Navigator.of(dialogContext).pop(true);
                      return;
                    }
                    if (result.reload) {
                      // 脚本重载了登录视图：按新的 loginUi 重建行并回填值。
                      rows = resolveRows();
                      syncValues();
                    }
                    setDialogState(() => submitting = false);
                    ScaffoldMessenger.of(dialogContext).showSnackBar(
                      SnackBar(content: Text(messageOf(result.outcome))),
                    );
                  },
            child: submitting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(l10n.bookSourceLoginSubmit),
          ),
        ],
      ),
    ),
  );
  if (saved == true) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.bookSourceLoginSubmitted)),
      );
    }
    return;
  }
  // legado `SourceLoginViewModel`：取消/返回时把当前表单写回登录信息
  //（草稿），下次打开保留用户已填内容。旧实现直接丢弃本次修改。
  var draftChanged = false;
  for (final row in rows) {
    if (row.type == 'button' || row.type == 'label') continue;
    final value = values[row.name] ?? '';
    if (ctx.loginInfo[row.name] != value) {
      ctx.loginInfo[row.name] = value;
      draftChanged = true;
    }
  }
  if (draftChanged) {
    ctx.loginDirty = true;
    await ctx.persistIfNeeded();
  }
}

/// 登录头查看/复制/删除（legado `SourceLoginViewModel` 三项 UI action）。
///
/// 展示 `loginHeaderRaw` 原文（脚本可能写入非 JSON 私有格式），空则回落到
/// 解析后的键值对；删除同时清 `loginHeader` 与原文，并标脏落盘。
Future<void> _showLoginHeaderSheet(
  BuildContext context,
  ShuyuanSourceContext ctx,
  AppLocalizations l10n,
) async {
  final raw = ctx.loginHeaderRaw.trim();
  final text = raw.isNotEmpty
      ? raw
      : ctx.loginHeader.entries.map((e) => '${e.key}: ${e.value}').join('\n');
  final messenger = ScaffoldMessenger.of(context);
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(l10n.bookSourceLoginHeader),
      content: SizedBox(
        width: 420,
        child: text.isEmpty
            ? Text(l10n.bookSourceLoginHeaderEmpty,
                style: Theme.of(dialogContext).textTheme.bodySmall)
            : SingleChildScrollView(
                child: SelectableText(
                  text,
                  style: Theme.of(dialogContext).textTheme.bodySmall,
                ),
              ),
      ),
      actions: <Widget>[
        if (text.isNotEmpty)
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (!dialogContext.mounted) return;
              Navigator.of(dialogContext).pop();
              messenger.showSnackBar(
                SnackBar(content: Text(l10n.shareCopied)),
              );
            },
            child: Text(MaterialLocalizations.of(dialogContext).copyButtonLabel),
          ),
        if (text.isNotEmpty)
          TextButton(
            onPressed: () async {
              // 与基准 `BaseSource.removeLoginHeader` 同口径：登录头与本源
              // Cookie 覆盖层一起清（旧实现只清头，旧会话 Cookie 仍随请求发）。
              ctx.removeLoginHeader();
              await ctx.persistIfNeeded();
              if (!dialogContext.mounted) return;
              Navigator.of(dialogContext).pop();
              messenger.showSnackBar(
                SnackBar(content: Text(l10n.bookSourceLoginHeaderCleared)),
              );
            },
            child: Text(l10n.delete),
          ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text(MaterialLocalizations.of(dialogContext).cancelButtonLabel),
        ),
      ],
    ),
  );
}

/// 执行 loginUi 行 action（legado `SourceLoginViewModel.runRowAction`）：
/// http(s) 绝对地址 → 系统浏览器打开；否则执行 `loginJs + "\n" + action`，
/// 绑定 result（当前表单值）与 isLongClick（[isLongClick] 来自按钮行长按），
/// 脚本内 java.ajax 走 mini-settle。
Future<void> _runRowAction(
  BuildContext context,
  ShuyuanSourceContext ctx,
  JsEngine engine,
  XiaoshuoBookSource bookSource,
  PluginConfig source,
  String loginJs,
  ShuyuanLoginRow row,
  List<ShuyuanLoginRow> rows,
  Map<String, String> values,
  ShuyuanLoginFormController formController, {
  bool isLongClick = false,
  VoidCallback? onReloadForm,
}) async {
  final action = row.action?.trim();
  if (action == null || action.isEmpty) return;
  // legado isAbsUrl 仅认 http(s)：绝对地址交给系统浏览器。
  if (action.startsWith('http://') || action.startsWith('https://')) {
    try {
      await launchUrl(Uri.parse(action), mode: LaunchMode.externalApplication);
    } catch (_) {}
    return;
  }
  ctx.clearStageCaches();
  engine.resetReplayCaches();
  // 审计 UN31：行 action 执行前把本地表单值合并进 ctx.loginInfo——文本行
  // 的 onChanged 可能尚未触发（焦点未离开），只读 ctx 的脚本会拿到旧值。
  ctx.loginInfo.addAll(values);
  ctx.loginDirty = true;
  final script = loginJs.isEmpty ? action : '$loginJs\n$action';
  await evalShuyuanLoginScript(
    ctx,
    engine,
    bookSource,
    source,
    script,
    bindings: <String, dynamic>{
      'result': Map<String, String>.from(ctx.loginInfo),
      'isLongClick': isLongClick,
    },
  );
  // 脚本回写（upLoginData/reLoginView）落到输入框与 loginInfo；reLoginView
  // 触发的整表重建在此消费（旧实现丢弃返回值，行按钮改条件行后界面不变。
  // §153 R38-06）。
  final reload = _drainLoginFormPushes(
    ctx,
    formController: formController,
    rows: rows,
  );
  await ctx.persistIfNeeded();
  if (reload) onReloadForm?.call();
}

/// 把脚本写入的表单增量/重载请求落到界面与 `loginInfo` 上。
///
/// 对话框已关闭时 `formController` 的写入口为 null，只更新 loginInfo；
/// 行 action 期间两个通道都更新（legado 的 ViewModel 是同一份状态）。
///
/// 返回是否请求了**表单重建**（`reLoginView` / 登录态 `refreshExplore`）：
/// 调用方据此按最新的 loginUi 重新生成行（审计 UN32）。
bool _drainLoginFormPushes(
  ShuyuanSourceContext ctx, {
  ShuyuanLoginFormController? formController,
  List<ShuyuanLoginRow>? rows,
}) {
  var reload = false;
  if (ctx.loginViewReloadRequested) {
    ctx.loginViewReloadRequested = false;
    reload = true;
  }
  // 按脚本调用顺序依次应用 reset / 增量：`upLoginData({a}); upLoginData(null)`
  // 终态为全默认，反序则为默认 + a（§156 R40-05；旧实现拆成布尔 + 列表，
  // 固定 reset 在前会把先写的增量回放到重置之后）。
  final pushes = List<ShuyuanLoginFormPush>.of(ctx.pendingLoginPushes);
  ctx.pendingLoginPushes.clear();
  for (final push in pushes) {
    if (push.isReset) {
      // `java.upLoginData(null)`：整表重置为当前行默认值（legado
      // updateFromJs(null)，§153 R38-07）。
      final defaults = <String, String>{
        for (final r in rows ?? const <ShuyuanLoginRow>[])
          if (r.name.isNotEmpty) r.name: r.defaultValue ?? '',
      };
      ctx.loginInfo
        ..clear()
        ..addAll(defaults);
      ctx.loginDirty = true;
      formController?.replace(Map<String, String>.from(ctx.loginInfo));
    } else {
      final delta = push.delta!;
      ctx.loginInfo.addAll(delta);
      ctx.loginDirty = true;
      formController?.apply(delta);
    }
  }
  // 重载 = 按当前 loginInfo 重填。
  if (reload) formController?.apply(Map<String, String>.from(ctx.loginInfo));
  return reload;
}

String _extractJsBody(String s) {
  final start = s.indexOf('<js>');
  final end = s.lastIndexOf('</js>');
  if (start >= 0 && end > start) return s.substring(start + 4, end);
  return s;
}
