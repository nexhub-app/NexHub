/// 日文注音（Ruby / Furigana）提示与译文清理工具（纯函数）。
///
/// 日文轻小说常见两种注音写法：
/// 1. HTML `<ruby>小鳥遊<rt>たかなし</rt></ruby>`（含可选 `<rp>`）；
/// 2. 纯文本紧接汉字后的全角假名括号注音，如 `小鳥遊（たかなし）`。
///
/// 发给模型前统一转换为 `小鳥遊〘たかなし〙` 提示形式，帮助模型正确切分
/// 专名与读音；原文持久化不变；模型若在译文中残留 `〘…〙` 标记，回写前由
/// [stripMarkers] 彻底剥离。
library;

/// 单段注音预处理结果。
class RubyPreparedText {
  const RubyPreparedText({
    required this.text,
    required this.hasHints,
  });

  /// 发给模型的文本（可能含 `〘…〙` 注音提示）。
  final String text;

  /// 是否包含注音提示。
  final bool hasHints;
}

/// 日文注音工具。
abstract final class RubyTextHelper {
  /// 注音提示起止标记。
  static const String markLeft = '〘';
  static const String markRight = '〙';

  static final RegExp _kana = RegExp(r'[\u3040-\u309F\u30A0-\u30FF]');
  static final RegExp _htmlRuby = RegExp(
    r'<ruby\b[^>]*>([\s\S]*?)</ruby>',
    caseSensitive: false,
  );
  static final RegExp _rtTag = RegExp(
    r'<rt\b[^>]*>([\s\S]*?)</rt>',
    caseSensitive: false,
  );
  static final RegExp _rpTag = RegExp(
    r'<rp\b[^>]*>[\s\S]*?</rp>',
    caseSensitive: false,
  );
  static final RegExp _htmlTag = RegExp(r'<[^>]+>');
  static final RegExp _kanjiBeforeParen = RegExp(
    r'[\u3400-\u4DBF\u4E00-\u9FFF々〆ヵヶ]$',
  );
  static final RegExp _pureKanaReading = RegExp(
    r'^[ぁ-んァ-ヶー・]+$',
  );
  static final RegExp _markerPattern = RegExp(r'〘[^〙]*〙');

  /// 文本是否含日文假名（平假名或片假名）。
  static bool containsKana(String text) => _kana.hasMatch(text);

  /// 批量文本是否疑似日文来源（至少 2 个假名字符）。
  static bool looksJapaneseSource(Iterable<String> texts) {
    var kanaCount = 0;
    for (final t in texts) {
      for (final _ in _kana.allMatches(t)) {
        kanaCount++;
        if (kanaCount >= 2) return true;
      }
    }
    return false;
  }

  /// 为模型输入准备注音提示；不含注音时原样返回且 [RubyPreparedText.hasHints] 为 false。
  static RubyPreparedText prepareForModel(String source) {
    if (source.isEmpty) {
      return const RubyPreparedText(text: '', hasHints: false);
    }
    var working = source;
    if (working.contains('<ruby') || working.contains('<RUBY')) {
      working = working.replaceAllMapped(_htmlRuby, (m) {
        final inner = m.group(1) ?? '';
        final rtMatch = _rtTag.firstMatch(inner);
        if (rtMatch == null) {
          return inner.replaceAll(_htmlTag, '');
        }
        final reading = rtMatch
            .group(1)!
            .replaceAll(_htmlTag, '')
            .replaceAll(RegExp(r'\s+'), '')
            .trim();
        final beforeRt = inner.substring(0, rtMatch.start);
        final afterRt = inner.substring(rtMatch.end);
        final base = ('$beforeRt$afterRt')
            .replaceAll(_rpTag, '')
            .replaceAll(_htmlTag, '')
            .trim();
        if (base.isEmpty) return reading;
        if (reading.isEmpty || reading == base) return base;
        return '$base$markLeft$reading$markRight';
      });
    }
    if (working.contains('（') && working.contains('）')) {
      working = _convertParentheticalKana(working);
    }
    final hasHints = working.contains(markLeft) && working.contains(markRight);
    return RubyPreparedText(text: working, hasHints: hasHints);
  }

  /// 剥离译文中可能残留的 `〘…〙` 注音提示。
  static String stripMarkers(String text) {
    if (text.isEmpty || !text.contains(markLeft)) return text;
    return text.replaceAll(_markerPattern, '');
  }

  /// 仅转换紧接汉字后、括号内为 1–12 字纯假名的全角括号注音：`小鳥遊（たかなし）`。
  static String _convertParentheticalKana(String text) {
    final buf = StringBuffer();
    var i = 0;
    while (i < text.length) {
      final open = text.indexOf('（', i);
      if (open < 0) {
        buf.write(text.substring(i));
        break;
      }
      final close = text.indexOf('）', open + 1);
      if (close < 0) {
        buf.write(text.substring(i));
        break;
      }
      final inner = text.substring(open + 1, close);
      final canConvert = inner.isNotEmpty &&
          inner.length <= 12 &&
          _pureKanaReading.hasMatch(inner) &&
          open > 0 &&
          _kanjiBeforeParen.hasMatch(text.substring(0, open));
      if (canConvert) {
        buf
          ..write(text.substring(i, open))
          ..write(markLeft)
          ..write(inner)
          ..write(markRight);
      } else {
        buf.write(text.substring(i, close + 1));
      }
      i = close + 1;
    }
    return buf.toString();
  }
}
