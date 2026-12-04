/// 源变量的权威形态（审计 PE201 拍板）。
///
/// legado `BaseSource` 只存一段字符串（`sourceVariable_<key>`）；NexHub 早期
/// 为了 UI 好编辑，把它拆成键值表，于是同一份数据出现两个真相：
/// `putVariable('{"a":1}')` 之后 `getVariable('a')` 读不到，反过来
/// `putVariable('a','1')` 之后 `getVariable()`（无参）也读不到。
///
/// 口径：**整段字符串 `__variable` 为权威**，键值表只是由它派生的兼容层。
/// 归一动作只在两个边界做（载入 / 落盘），运行期的读写在 JS 侧按同一口径
/// 处理（`java_extensions` 的 `sySourceVar*`）。
library;

import 'dart:convert';

/// 权威整段字符串在键值表里的键名（与 legado `bookSourceVariable` 对应）。
const String kSourceVariableWholeKey = '__variable';

/// 内部键（`__` 前缀：`__variable` 与 `__v:` 缓存命名空间）不参与镜像。
bool _isInternal(String key) => key.startsWith('__');

/// 按权威字符串归一源变量表。
///
/// - 整段为空 / 非 JSON 对象（纯文本变量）：原样返回，镜像不被清掉；
/// - 整段是 JSON 对象：镜像重建为它的键值，旧镜像里多出来的键丢弃；
/// - `__variable` 与 `__v:` 等内部键保留。
Map<String, String> normalizeSourceVariables(Map<String, String> vars) {
  if (vars.isEmpty) return <String, String>{};
  final String whole = vars[kSourceVariableWholeKey] ?? '';
  if (whole.isEmpty) return Map<String, String>.of(vars);
  Object? decoded;
  try {
    decoded = jsonDecode(whole);
  } on Object {
    return Map<String, String>.of(vars);
  }
  if (decoded is! Map) return Map<String, String>.of(vars);

  final out = <String, String>{kSourceVariableWholeKey: whole};
  decoded.forEach((Object? k, Object? v) {
    final String key = '$k';
    if (key.isEmpty || _isInternal(key)) return;
    out[key] = v == null ? '' : '$v';
  });
  // 内部命名空间（`__v:`）不属于镜像，原样保留，避免一次归一清空脚本缓存。
  vars.forEach((String k, String v) {
    if (_isInternal(k) && k != kSourceVariableWholeKey) out[k] = v;
  });
  return out;
}

/// 键值读取：镜像优先，未命中再解析权威字符串的 JSON 键（与 JS 侧同口径）。
String readSourceVariable(Map<String, String> vars, String key) {
  final String? mirror = vars[key];
  if (mirror != null) return mirror;
  final String whole = vars[kSourceVariableWholeKey] ?? '';
  if (whole.isEmpty) return '';
  try {
    final Object? decoded = jsonDecode(whole);
    if (decoded is Map && decoded[key] != null) return '${decoded[key]}';
  } on Object {
    // 非 JSON 整段：没有键可读。
  }
  return '';
}
