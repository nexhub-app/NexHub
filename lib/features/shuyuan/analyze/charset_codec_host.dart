/// 书源 JS 的字符集编解码宿主（审计 U41）。
///
/// 为什么需要：legado `JsExtensions.strToBytes/bytesToStr/base64Decode` 的
/// charset 重载走真实 Java `Charset`，登录签名脚本常用 GBK/Big5 取字节。
/// QuickJS 沙箱只有 UTF-8 编解码，旧实现直接忽略参数一律按 UTF-8——签名
/// 值时对时错，且没有任何可见失败。
///
/// 协议与非对称加密（[AsymmetricCryptoHost]）同构：脚本侧登记 op 并返回
/// 占位值，[JsEngine] 用 Dart 侧的 [ShuyuanCharset] 计算后回填
/// `__csCache`，重放轮命中缓存得真值。
///
/// 语义对齐 Java：
/// - 参数按 `Charset.forName` 归一（`gb2312`/`cp936`/`utf8` 等别名）；
/// - 未知字符集抛 `UnsupportedEncodingException`（脚本可 try/catch）；
/// - 编码遇不可映射字符用 `'?'` 替换（`String.getBytes` 的 REPLACE 口径，
///   不抛 `UnmappableCharacterException`）；
/// - 解码对非法字节序列用 U+FFFD 替换（`new String(bytes, cs)` 口径）。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';

import 'charset_registry.dart';

/// 一次字符集编解码 op 的宿主侧计算。
class CharsetCodecHost {
  CharsetCodecHost._();

  /// [op] 字段：`k` 缓存键、`d` 方向（`e` 编码 / `d` 解码）、`c` 字符集标签、
  /// `t` 待编码文本（编码时）、`b` base64 字节（解码时）。
  ///
  /// 返回 `{'v': base64 字节}`（编码）或 `{'s': 文本}`（解码）；
  /// 失败返回 `{'e': '异常文本'}`，脚本重放时按异常抛出。
  static Map<String, String> execute(Map<String, dynamic> op) {
    final direction = op['d']?.toString() ?? 'e';
    final label = op['c']?.toString() ?? '';
    try {
      if (direction == 'e') {
        final text = op['t']?.toString() ?? '';
        return <String, String>{'v': base64Encode(_encodeLenient(text, label))};
      }
      final bytes = base64Decode(op['b']?.toString() ?? '');
      return <String, String>{'s': _decodeLenient(bytes, label)};
    } on ShuyuanUnsupportedCharsetException catch (e) {
      return <String, String>{
        'e': 'java.io.UnsupportedEncodingException: ${e.label}',
      };
    } on Object catch (e) {
      return <String, String>{
        'e': 'java.io.UnsupportedEncodingException: $label（$e）',
      };
    }
  }

  /// 编码：不可映射字符回落成 `'?'`（Java `String.getBytes(name)` 的
  /// REPLACE 语义）。Dart 侧各 codec 对不可映射字符有的抛错有的用自有替换
  /// 符（fast_gbk 对代理对只写单字节 0xF6），签名脚本拿到错字节比整段脚本
  /// 崩掉更难排查，因此统一成 Java 的 `'?'`。
  ///
  /// 非 UTF-16 字符集先替换非 BMP 字符（`😀` 这类代理对在 GBK/Big5/单字节
  /// 字符集里都不可映射）；BMP 内不可映射字符仍由各 codec 的替换符兜底。
  static List<int> _encodeLenient(String value, String label) {
    final normalized = ShuyuanCharset.normalize(label) ?? 'utf-8';
    // UTF-16 保留全部码点；GB18030 的四字节区本身覆盖补充平面（审计
    // G29-01 已实现），只有其余字符集才需要先把非 BMP 字符换成 '?'。
    final keepsAstral = normalized.startsWith('utf-16') ||
        normalized == 'gb18030';
    final text = keepsAstral ? value : value.replaceAll(_nonBmp, '?');
    try {
      return ShuyuanCharset.encode(text, label);
    } on ShuyuanUnsupportedCharsetException {
      rethrow;
    } on Object {
      final out = <int>[];
      for (final rune in text.runes) {
        final ch = String.fromCharCode(rune);
        try {
          out.addAll(ShuyuanCharset.encode(ch, label));
        } on Object {
          out.add(0x3F);
        }
      }
      return out;
    }
  }

  /// 非 BMP 码点（代理对表示，GBK/Big5/单字节字符集都不可映射）。
  static final RegExp _nonBmp =
      RegExp(r'[\u{10000}-\u{10FFFF}]', unicode: true);

  /// 解码：非法字节序列替换为 U+FFFD（Java `new String(bytes, cs)`）。
  /// GBK 系在注册表里是严格解码（文件读取口依赖它的失败可见性），这里补
  /// 一次容错重解，避免脚本因一个坏字节整段异常。
  static String _decodeLenient(Uint8List bytes, String label) {
    try {
      return ShuyuanCharset.decode(bytes, label);
    } on ShuyuanUnsupportedCharsetException {
      rethrow;
    } on Object {
      final normalized = ShuyuanCharset.normalize(label);
      if (normalized == 'gb18030') {
        // 四字节区 + U+FFFD 替换，本身不抛错。
        return Gb18030Codec.decode(bytes);
      }
      if (normalized == 'gbk') {
        return gbk.decode(bytes, allowMalformed: true);
      }
      return utf8.decode(bytes, allowMalformed: true);
    }
  }
}
