/// 孤立代理项（unpaired surrogate）净化工具。
///
/// 书源规则把上游站点数据拼成字符串时，非 BMP 字符（emoji 等）可能被
/// `substring` / `slice` 等截断成半个代理对；JS 的 `JSON.stringify` 会把它
/// 输出成 `\ud83d` 这类孤立转义，Dart `jsonDecode` 再还原成非法 UTF-16。
/// 这类字符串一旦进入 Flutter 的 Text/TextSpan，鸿蒙引擎会直接抛
/// `Invalid argument(s): string is not well-formed UTF-16` 并崩溃。
///
/// 因此在书源数据进入 UI 之前统一净化：孤立代理替换为 U+FFFD（与 UTF-8
/// `allowMalformed` 解码口径一致），合法的代理对（非 BMP 字符）原样保留。
library;

class Utf16Sanitizer {
  Utf16Sanitizer._();

  /// 替换字符（U+FFFD）。
  static const int replacement = 0xFFFD;

  static bool _isHigh(int unit) => unit >= 0xD800 && unit <= 0xDBFF;

  static bool _isLow(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

  /// 是否含有孤立代理项（合法代理对不算）。
  static bool hasUnpairedSurrogate(String input) {
    final n = input.length;
    var i = 0;
    while (i < n) {
      final unit = input.codeUnitAt(i);
      if (_isHigh(unit)) {
        if (i + 1 < n && _isLow(input.codeUnitAt(i + 1))) {
          i += 2;
          continue;
        }
        return true;
      }
      if (_isLow(unit)) return true;
      i++;
    }
    return false;
  }

  /// 净化 [input]：孤立代理项替换为 U+FFFD。
  ///
  /// 不含孤立代理时原样返回（同一对象，不产生拷贝）；[input] 为 null 时
  /// 返回空串。
  static String sanitize(String? input) {
    if (input == null || input.isEmpty) return '';
    final n = input.length;
    StringBuffer? buffer;
    var i = 0;
    while (i < n) {
      final unit = input.codeUnitAt(i);
      if (!_isHigh(unit) && !_isLow(unit)) {
        buffer?.writeCharCode(unit);
        i++;
        continue;
      }
      if (_isHigh(unit) && i + 1 < n && _isLow(input.codeUnitAt(i + 1))) {
        // 合法代理对（非 BMP 字符）原样保留。
        buffer
          ?..writeCharCode(unit)
          ..writeCharCode(input.codeUnitAt(i + 1));
        i += 2;
        continue;
      }
      // 孤立代理：首次遇到坏项时把前面的干净内容落进缓冲，再写替换字符。
      buffer ??= StringBuffer(input.substring(0, i));
      buffer.writeCharCode(replacement);
      i++;
    }
    return buffer == null ? input : buffer.toString();
  }

  /// 批量净化字符串列表（[sanitize] 的列表形态）。
  static List<String> sanitizeList(Iterable<String> input) =>
      [for (final item in input) sanitize(item)];

  /// 递归净化 JSON 风格结构（String / List / Map 内的字符串）。
  ///
  /// 无变化时返回原对象（[identical] 语义），便于调用方判断是否产生拷贝。
  /// Map 键保持原样：JSON 键不参与 UI 渲染，改动键会破坏按原键查找。
  static dynamic sanitizeDeep(dynamic value) {
    if (value is String) return sanitize(value);
    if (value is List) {
      var changed = false;
      final out = <dynamic>[];
      for (final item in value) {
        final cleaned = sanitizeDeep(item);
        if (!identical(cleaned, item)) changed = true;
        out.add(cleaned);
      }
      return changed ? out : value;
    }
    if (value is Map) {
      var changed = false;
      final out = <dynamic, dynamic>{};
      for (final entry in value.entries) {
        final cleaned = sanitizeDeep(entry.value);
        if (!identical(cleaned, entry.value)) changed = true;
        out[entry.key] = cleaned;
      }
      if (!changed) return value;
      // JSON 对象（键全为 String）保持 `Map<String, dynamic>` 类型，避免
      // 调用方 `as Map<String, dynamic>` 时因运行期泛型不同而抛异常。
      return out.keys.every((key) => key is String)
          ? Map<String, dynamic>.from(out)
          : out;
    }
    return value;
  }
}
