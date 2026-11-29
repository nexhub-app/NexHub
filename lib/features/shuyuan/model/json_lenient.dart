/// Gson 宽松标量转换（对齐 legado `GsonExtensions` 的适配器）。
///
/// 基准给 `String` 与 `Int` 各注册了宽松反序列化器：
/// - String：原始类型（数字/布尔）取原文，对象/数组取 JSON 文本，null 仍 null；
/// - Int：只有数字原始类型才转（double 截断），字符串/布尔/对象一律 null。
///
/// 书源 JSON 由社区手写，字段类型漂移很常见；直接 `as String?` / `as int?`
/// 会抛 CastError 把整个源打成失效，这里统一收敛到同一套语义。
library;

import 'dart:convert';

/// 宽松字符串（Gson `StringJsonDeserializer` 等价）。
String? lenientString(Object? value) {
  if (value == null) return null;
  if (value is String) return value;
  if (value is num || value is bool) return value.toString();
  try {
    return jsonEncode(value);
  } catch (_) {
    return value.toString();
  }
}

/// 宽松字符串（缺省空串）。
String lenientStringOr(Object? value, [String fallback = '']) =>
    lenientString(value) ?? fallback;

/// 宽松整数（Gson `IntJsonDeserializer` 等价：只认数字原始类型）。
int? lenientInt(Object? value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.toInt();
  return null;
}

/// 宽松整数（缺省 [fallback]）。
int lenientIntOr(Object? value, [int fallback = 0]) =>
    lenientInt(value) ?? fallback;

/// 宽松布尔（Gson 默认布尔适配器：bool 或 `"true"`/`"false"`）。
bool lenientBool(Object? value, {bool fallback = false}) {
  if (value is bool) return value;
  if (value is String) {
    final t = value.trim().toLowerCase();
    if (t == 'true') return true;
    if (t == 'false') return false;
  }
  return fallback;
}

/// 字符串列表（非列表返回 null；列表项按 [lenientString] 转换）。
List<String>? lenientStringList(Object? value) {
  if (value is! List) return null;
  return <String>[
    for (final e in value) lenientString(e) ?? '',
  ];
}

/// 字符串映射（非 Map 返回 null；键值都走 [lenientString]）。
Map<String, String>? lenientStringMap(Object? value) {
  if (value is! Map) return null;
  final out = <String, String>{};
  value.forEach((k, v) {
    final key = lenientString(k);
    if (key == null) return;
    out[key] = lenientString(v) ?? '';
  });
  return out;
}
