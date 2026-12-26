/// 滚动翻译上下文（纯内存，可从缓存重建）。
///
/// 保留最近若干段原文+译文，渲染时只取尾部若干段注入提示词：
/// - 块与块、章与章之间保持指代、语气与人名译名连续；
/// - 保留量远大于注入量，续跑时无需重新请求已译段落即可复原语境；
/// - 按段数与字符双重封顶，避免长段落把提示词预算吃光。
library;

import 'token_budget.dart';
import 'vision_translation_client.dart' show TranslationContextPair;

class RollingContext {
  RollingContext({
    this.maxRetained = 40,
    this.renderPairs = 12,
    this.maxChars = 2000,
    this.maxTokens = TranslationTokenBudget.defaultRollingContextTokens,
    Iterable<TranslationContextPair> seed = const <TranslationContextPair>[],
  }) {
    addAll(seed);
  }

  /// 内存中保留的最大段数（超出丢弃最早段）。
  final int maxRetained;

  /// 渲染时最多注入的段数。
  final int renderPairs;

  /// 渲染时原文+译文总字符上限（至少保留最后一段，便于断句衔接）。
  final int maxChars;

  /// 渲染时估算 token 上限（≤ 0 表示不按 token 限制；默认 512）。
  final int maxTokens;

  final List<TranslationContextPair> _pairs = <TranslationContextPair>[];

  bool get isEmpty => _pairs.isEmpty;
  int get length => _pairs.length;

  void add(String source, String translation) {
    final s = source.trim();
    final t = translation.trim();
    if (s.isEmpty || t.isEmpty) return;
    _pairs.add((source: s, translation: t));
    if (_pairs.length > maxRetained) {
      _pairs.removeRange(0, _pairs.length - maxRetained);
    }
  }

  void addAll(Iterable<TranslationContextPair> pairs) {
    for (final p in pairs) {
      add(p.source, p.translation);
    }
  }

  void clear() => _pairs.clear();

  /// 尾部待注入段（从最后一段向前累计，按段数、字符与 token 预算封顶后正序返回）。
  ///
  /// 若最新一段本身超出预算，保留该段并按 Unicode 码点安全裁剪尾部，
  /// 避免单段超长导致上下文彻底为空或吃光全部预算。
  List<TranslationContextPair> render() {
    final picked = <TranslationContextPair>[];
    var chars = 0;
    var tokens = 0;
    for (var i = _pairs.length - 1; i >= 0 && picked.length < renderPairs; i--) {
      final p = _pairs[i];
      final charCost = p.source.length + p.translation.length;
      final tokenCost = TranslationTokenBudget.estimateTokens(p.source) +
          TranslationTokenBudget.estimateTokens(p.translation);
      if (picked.isNotEmpty &&
          (chars + charCost > maxChars ||
              (maxTokens > 0 && tokens + tokenCost > maxTokens))) {
        break;
      }
      if (picked.isEmpty &&
          maxTokens > 0 &&
          tokenCost > maxTokens &&
          charCost > 40) {
        final safeSrc = TranslationTokenBudget.tailWithinTokens(
          p.source,
          maxTokens ~/ 2,
        );
        final safeTr = TranslationTokenBudget.tailWithinTokens(
          p.translation,
          maxTokens - (maxTokens ~/ 2),
        );
        if (safeSrc.isNotEmpty && safeTr.isNotEmpty) {
          picked.add((source: safeSrc, translation: safeTr));
          break;
        }
      }
      picked.add(p);
      chars += charCost;
      tokens += tokenCost;
    }
    return picked.reversed.toList(growable: false);
  }

  /// 从已缓存译文重建（原文与译文按位对齐，任一为空则跳过）。
  static RollingContext fromCache({
    List<String>? sources,
    List<String>? translations,
    int maxRetained = 40,
    int renderPairs = 12,
    int maxChars = 2000,
    int maxTokens = TranslationTokenBudget.defaultRollingContextTokens,
  }) {
    final ctx = RollingContext(
      maxRetained: maxRetained,
      renderPairs: renderPairs,
      maxChars: maxChars,
      maxTokens: maxTokens,
    );
    if (sources == null || translations == null) return ctx;
    final n = sources.length < translations.length
        ? sources.length
        : translations.length;
    for (var i = 0; i < n; i++) {
      ctx.add(sources[i], translations[i]);
    }
    return ctx;
  }
}
