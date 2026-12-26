/// 翻译链路轻量 Token 预算估算、分块与结构护栏（纯函数，零外部依赖）。
///
/// 职责：
/// - [estimateTokens]：基于 UTF-8 字节与 CJK 密度的快速估算，用于滚动上下文
///   预算裁剪、按 token 预算保护分块与章节标题批处理；
/// - [needsTranslation]：判断段落是否包含可翻译文字字符，纯数字/分隔线/标点
///   直接原样保留，避免模型返回空串破坏对齐；
/// - [hasNeighborRepeat]：检测相邻不同原文是否产出完全相同的长译文（典型段号
///   错位或复读缺陷）；
/// - [groupIndicesByTokenBudget]：在保持原始顺序前提下按「条数 + token 双上限」
///   划分批次；
/// - [tailWithinTokens]：按 Unicode 码点安全截取不超过预算的尾部文本。
library;

import 'dart:convert';

/// 轻量 token 估算与段落结构辅助。
abstract final class TranslationTokenBudget {
  /// 常见滚动上下文默认预算（约 512 tokens）。
  static const int defaultRollingContextTokens = 512;

  /// 常规小说翻译单块源文 token 上限（防超长段撑爆输出上限）。
  static const int defaultBatchMaxTokens = 2400;

  /// 章节标题批量翻译单次 token 上限。
  static const int titleBatchMaxTokens = 4000;

  /// 章节标题批量翻译单次条数上限。
  static const int titleBatchMaxItems = 40;

  static final RegExp _wideChar = RegExp(
    r'[\u2E80-\u2EFF\u3000-\u303F\u3040-\u30FF\u3400-\u4DBF\u4E00-\u9FFF'
    r'\uAC00-\uD7AF\uF900-\uFAFF\uFF00-\uFFEF]',
  );

  static final RegExp _translatableLetter = RegExp(
    r'[A-Za-z\u00C0-\u024F\u0370-\u03FF\u0400-\u04FF\u0590-\u05FF'
    r'\u0600-\u06FF\u0900-\u097F\u0E00-\u0E7F\u3040-\u30FF'
    r'\u3400-\u4DBF\u4E00-\u9FFF\uAC00-\uD7AF\uF900-\uFAFF]',
  );

  static final RegExp _compareNoise = RegExp(
    r'''[\s\.,!?;:，。！？；：、…—–\-_"'“”‘’()（）\[\]【】《》「」『』]+''',
  );

  /// 估算文本的等效 token 数（空串返回 0）。
  ///
  /// 经验权重：CJK/假名/谚文/全角字符按约 1.0 token/字，其余文本按约
  /// 3.5 字符/token（对应 UTF-8 字节除数约 2.0–3.5 的折中），零外部词表、
  /// 毫秒级执行。
  static int estimateTokens(String text) {
    if (text.isEmpty) return 0;
    final wide = _wideChar.allMatches(text).length;
    final otherRunes = text.runes.length - wide;
    final est = wide + (otherRunes + 2) ~/ 3;
    return est < 1 ? 1 : est;
  }

  /// 段落是否包含需要模型翻译的自然语言文字。
  ///
  /// 纯空白、纯数字（如页码 `12`）、纯符号分隔线（`***`、`───`、`……`）
  /// 返回 false，调用方可直接原样保留不发模型。
  static bool needsTranslation(String source) {
    final trimmed = source.trim();
    if (trimmed.isEmpty) return false;
    return _translatableLetter.hasMatch(trimmed);
  }

  /// 检测译文中是否存在「相邻不同原文产出完全相同长译文」的异常。
  ///
  /// 短于 [minVisibleChars] 个可见字符的译文（如「嗯」「好的」「……」）
  /// 天然可能重复，直接豁免。
  static bool hasNeighborRepeat(
    List<String> sources,
    List<String> translations, {
    int minVisibleChars = 12,
  }) {
    final n =
        sources.length < translations.length ? sources.length : translations.length;
    if (n < 2) return false;
    final normSrc = List<String>.generate(n, (i) => _norm(sources[i]));
    final normTr = List<String>.generate(n, (i) => _norm(translations[i]));
    for (var i = 1; i < n; i++) {
      final a = normTr[i - 1];
      final b = normTr[i];
      if (a.isEmpty || a != b) continue;
      if (a.runes.length < minVisibleChars) continue;
      if (normSrc[i - 1] != normSrc[i]) return true;
    }
    return false;
  }

  /// 按顺序把索引划分成满足「最多 [maxItems] 条且总估算 token ≤ [maxTokens]」的批次。
  ///
  /// 单条本身超过 [maxTokens] 时独占一批，确保不丢段也不死循环。
  static List<List<int>> groupIndicesByTokenBudget(
    List<String> texts, {
    required int maxItems,
    required int maxTokens,
  }) {
    if (texts.isEmpty) return const <List<int>>[];
    final safeItems = maxItems < 1 ? 1 : maxItems;
    final safeTokens = maxTokens < 1 ? 1 : maxTokens;
    final groups = <List<int>>[];
    var current = <int>[];
    var usedTokens = 0;
    for (var i = 0; i < texts.length; i++) {
      final cost = estimateTokens(texts[i]);
      if (current.isNotEmpty &&
          (current.length >= safeItems || usedTokens + cost > safeTokens)) {
        groups.add(current);
        current = <int>[];
        usedTokens = 0;
      }
      current.add(i);
      usedTokens += cost;
    }
    if (current.isNotEmpty) groups.add(current);
    return groups;
  }

  /// 按 Unicode 码点安全截取不超过 [maxTokens] 的最长后缀。
  static String tailWithinTokens(String text, int maxTokens) {
    if (text.isEmpty || maxTokens <= 0) return '';
    if (estimateTokens(text) <= maxTokens) return text;
    final runes = text.runes.toList(growable: false);
    var low = 0;
    var high = runes.length;
    while (low < high) {
      final mid = (low + high + 1) >> 1;
      final candidate = String.fromCharCodes(runes.sublist(runes.length - mid));
      if (estimateTokens(candidate) <= maxTokens) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    if (low <= 0) return '';
    return String.fromCharCodes(runes.sublist(runes.length - low));
  }

  static String _norm(String text) =>
      text.trim().toLowerCase().replaceAll(_compareNoise, '');

  /// 估算 UTF-8 字节数（供诊断/统计使用）。
  static int utf8Bytes(String text) => utf8.encode(text).length;
}
