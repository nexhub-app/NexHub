/// 语言码归一与同语言启发式判定（Bing 免费翻译链路共用）。
library;

import 'dart:ui' show Locale;

/// 语言工具：常见语言名/码 → Bing 码，以及脚本占比判定。
abstract final class TranslationLanguage {
  /// Bing 支持且应用常见的语言码（小写比较）。
  static const Set<String> _bingCodes = <String>{
    'ar', 'bg', 'ca', 'cs', 'da', 'de', 'el', 'en', 'es', 'et', 'fa', 'fi',
    'fr', 'he', 'hi', 'hr', 'hu', 'id', 'it', 'ja', 'ko', 'lt', 'lv', 'ms',
    'nl', 'no', 'pl', 'pt', 'ro', 'ru', 'sk', 'sl', 'sr', 'sv', 'th', 'tr',
    'uk', 'vi', 'zh-Hans', 'zh-Hant',
  };

  /// 常见 ISO 639-1/2/3 别名 → 规范 BCP-47 基础码（保留文字与地区子标签由
  /// [canonicalTag] 统一附加，绝不把繁体折叠为简体）。
  static const Map<String, String> _isoAliases = <String, String>{
    'zh': 'zh-Hans',
    'chs': 'zh-Hans',
    'zho': 'zh-Hans',
    'zho-hans': 'zh-Hans',
    'zho-hant': 'zh-Hant',
    'cht': 'zh-Hant',
    'cmn': 'zh-Hans',
    'cmn-hans': 'zh-Hans',
    'cmn-hant': 'zh-Hant',
    'eng': 'en',
    'jpn': 'ja',
    'kor': 'ko',
    'rus': 'ru',
    'ara': 'ar',
    'tha': 'th',
    'fra': 'fr',
    'fre': 'fr',
    'deu': 'de',
    'ger': 'de',
    'spa': 'es',
    'por': 'pt',
    'ita': 'it',
    'vie': 'vi',
    'ind': 'id',
    'tur': 'tr',
    'hin': 'hi',
    'pol': 'pl',
    'nld': 'nl',
    'dut': 'nl',
    'swe': 'sv',
    'ukr': 'uk',
    'ces': 'cs',
    'cze': 'cs',
    'ell': 'el',
    'gre': 'el',
    'heb': 'he',
    'dan': 'da',
    'fin': 'fi',
    'nor': 'no',
    'nob': 'no',
    'nno': 'no',
    'ron': 'ro',
    'rum': 'ro',
    'hun': 'hu',
    'slk': 'sk',
    'bul': 'bg',
    'hrv': 'hr',
    'msa': 'ms',
    'may': 'ms',
    'fas': 'fa',
    'per': 'fa',
    'cat': 'ca',
    'est': 'et',
    'lat': 'lv',
    'lit': 'lt',
    'slv': 'sl',
    'srp': 'sr',
  };

  static final RegExp _bcp47Pattern =
      RegExp(r'^([a-z]{2,3})(?:-([a-z]{4}))?(?:-([a-z]{2}|\d{3}))?$');

  static const Map<String, String> _names = <String, String>{
    '中文': 'zh-Hans',
    '简体中文': 'zh-Hans',
    '中文（简体）': 'zh-Hans',
    '中文(简体)': 'zh-Hans',
    '汉语': 'zh-Hans',
    '中文简体': 'zh-Hans',
    'simplified chinese': 'zh-Hans',
    '繁体中文': 'zh-Hant',
    '繁體中文': 'zh-Hant',
    '中文（繁體）': 'zh-Hant',
    '中文(繁體)': 'zh-Hant',
    '中文（繁体）': 'zh-Hant',
    'traditional chinese': 'zh-Hant',
    '英文': 'en',
    '英语': 'en',
    'english': 'en',
    '日文': 'ja',
    '日语': 'ja',
    '日語': 'ja',
    '日本語': 'ja',
    'japanese': 'ja',
    '韩文': 'ko',
    '韩语': 'ko',
    '韓語': 'ko',
    '한국어': 'ko',
    'korean': 'ko',
    '俄文': 'ru',
    '俄语': 'ru',
    'русский': 'ru',
    'russian': 'ru',
    '阿拉伯语': 'ar',
    '阿拉伯語': 'ar',
    'arabic': 'ar',
    '泰文': 'th',
    '泰语': 'th',
    'ไทย': 'th',
    'thai': 'th',
    '法文': 'fr',
    '法语': 'fr',
    'français': 'fr',
    'french': 'fr',
    '德文': 'de',
    '德语': 'de',
    'deutsch': 'de',
    'german': 'de',
    '西班牙语': 'es',
    '西班牙語': 'es',
    'español': 'es',
    'spanish': 'es',
    '葡萄牙语': 'pt',
    '葡萄牙語': 'pt',
    'português': 'pt',
    'portuguese': 'pt',
    '意大利语': 'it',
    '義大利語': 'it',
    'italiano': 'it',
    'italian': 'it',
    '越南语': 'vi',
    '越南語': 'vi',
    'tiếng việt': 'vi',
    'vietnamese': 'vi',
    '印尼语': 'id',
    '印尼語': 'id',
    'indonesian': 'id',
    '土耳其语': 'tr',
    '土耳其語': 'tr',
    'turkish': 'tr',
    '印地语': 'hi',
    '印地語': 'hi',
    'hindi': 'hi',
    '波兰语': 'pl',
    '波蘭語': 'pl',
    'polish': 'pl',
    '荷兰语': 'nl',
    '荷蘭語': 'nl',
    'dutch': 'nl',
    '瑞典语': 'sv',
    '瑞典語': 'sv',
    'swedish': 'sv',
    '乌克兰语': 'uk',
    '烏克蘭語': 'uk',
    'ukrainian': 'uk',
    '捷克语': 'cs',
    '捷克語': 'cs',
    'czech': 'cs',
    '希腊语': 'el',
    '希臘語': 'el',
    'greek': 'el',
    '希伯来语': 'he',
    '希伯來語': 'he',
    'hebrew': 'he',
    '丹麦语': 'da',
    '丹麥語': 'da',
    'danish': 'da',
    '芬兰语': 'fi',
    '芬蘭語': 'fi',
    'finnish': 'fi',
    '挪威语': 'no',
    '挪威語': 'no',
    'norwegian': 'no',
    '罗马尼亚语': 'ro',
    '羅馬尼亞語': 'ro',
    'romanian': 'ro',
    '匈牙利语': 'hu',
    '匈牙利語': 'hu',
    'hungarian': 'hu',
    '马来语': 'ms',
    '馬來語': 'ms',
    'malay': 'ms',
    '波斯语': 'fa',
    '波斯語': 'fa',
    'persian': 'fa',
  };

  static final RegExp _urlPattern = RegExp(r'https?://\S+');
  static final RegExp _han = RegExp(r'[\u3400-\u4dbf\u4e00-\u9fff]');
  static final RegExp _kana = RegExp(r'[\u3040-\u30ff]');
  static final RegExp _hangul = RegExp(r'[\u1100-\u11ff\uac00-\ud7af]');
  static final RegExp _latin = RegExp(r'[A-Za-z\u00C0-\u024F]');

  /// 英文单词（≥2 个字母，避免把 "a" / 单个字母算作外文片段）。
  static final RegExp _latinWord = RegExp(r"[A-Za-z][A-Za-z'’-]+");
  static final RegExp _cyrillic = RegExp(r'[\u0400-\u04ff]');
  static final RegExp _arabic = RegExp(r'[\u0600-\u06ff]');
  static final RegExp _thai = RegExp(r'[\u0e00-\u0e7f]');
  static final RegExp _greek = RegExp(r'[\u0370-\u03ff]');
  static final RegExp _hebrew = RegExp(r'[\u0590-\u05ff]');
  static final RegExp _devanagari = RegExp(r'[\u0900-\u097f]');
  static final RegExp _englishStopword = RegExp(
    r"\b(the|a|an|and|or|of|to|in|is|are|was|were|be|been|it|this|that|with|"
    r"for|on|as|at|by|from|you|your|we|our|they|their|he|she|his|her|i|my|"
    r"not|but|have|has|had|will|would|can|could|should|do|does|did|what|"
    r"which|who|how|why|when|where)\b",
    caseSensitive: false,
  );

  /// 规范化 BCP-47 / ISO 639 语言标签（保留文字与地区子标签，绝不把繁体或
  /// 地区变体粗暴折叠为简体，如 `zh-Hant-HK`、`es-MX`、`pt-BR`、`sr-Latn`）。
  ///
  /// 无法识别为合法语言标签时返回 null。
  static String? canonicalTag(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final lower = s.toLowerCase().replaceAll('_', '-');
    final named = _names[lower];
    if (named != null) return named;
    final alias = _isoAliases[lower];
    if (alias != null) return alias;
    final match = _bcp47Pattern.firstMatch(lower);
    if (match != null) {
      final rawLang = match.group(1)!;
      final script = match.group(2);
      final region = match.group(3);
      final base = _isoAliases[rawLang] ??
          (_bingCodes.contains(rawLang) ? rawLang : null);
      if (base == null) return null;
      if (base == 'zh-Hans' || base == 'zh-Hant') {
        final isHant = base == 'zh-Hant' ||
            script == 'hant' ||
            region == 'tw' ||
            region == 'hk' ||
            region == 'mo';
        final canonicalBase = isHant ? 'zh-Hant' : 'zh-Hans';
        final parts = <String>[
          canonicalBase,
          if (region != null && region != 'cn') region.toUpperCase(),
        ];
        return parts.join('-');
      }
      if (base.startsWith('zh-')) {
        final parts = base.split('-');
        return <String>[
          parts.first,
          parts[1].toLowerCase() == 'hant' ? 'Hant' : 'Hans',
          if (region != null) region.toUpperCase(),
        ].join('-');
      }
      return <String>[
        base,
        if (script != null) _titleCase(script),
        if (region != null) region.toUpperCase(),
      ].join('-');
    }
    return null;
  }

  /// 目标语言是否为简体中文（用于决定是否注入大陆全角标点规范）。
  static bool isSimplifiedChinese(String raw) {
    final tag = canonicalTag(raw);
    return tag == 'zh-Hans' || (tag != null && tag.startsWith('zh-Hans-'));
  }

  /// 目标语言是否为繁体中文。
  static bool isTraditionalChinese(String raw) {
    final tag = canonicalTag(raw);
    return tag == 'zh-Hant' || (tag != null && tag.startsWith('zh-Hant-'));
  }

  /// 用户填写的目标语言 / 语言码 → Bing 码；无法映射返回 null。
  static String? bingCode(String raw) {
    final canonical = canonicalTag(raw);
    if (canonical == null) return null;
    if (canonical == 'zh-Hans' || canonical.startsWith('zh-Hans-')) {
      return 'zh-Hans';
    }
    if (canonical == 'zh-Hant' || canonical.startsWith('zh-Hant-')) {
      return 'zh-Hant';
    }
    final base = canonical.split('-').first;
    if (_bingCodes.contains(canonical)) return canonical;
    if (_bingCodes.contains(base)) return base;
    return null;
  }

  /// 当前界面 Locale 的默认目标语言。
  static String preferredCodeForLocale(Locale locale) {
    final lang = locale.languageCode.toLowerCase();
    if (lang == 'zh') {
      final script = locale.scriptCode?.toLowerCase();
      final country = locale.countryCode?.toUpperCase();
      if (script == 'hant' ||
          country == 'TW' ||
          country == 'HK' ||
          country == 'MO') {
        return 'zh-Hant';
      }
      return 'zh-Hans';
    }
    return bingCode(lang) ?? 'en';
  }

  /// AI 提示词使用的可读语言名。
  static String readableName(String raw) {
    final code = bingCode(raw);
    return switch (code) {
      'zh-Hans' => '中文（简体）',
      'zh-Hant' => '中文（繁體）',
      'en' => '英文',
      'ja' => '日文',
      'ko' => '韩文',
      'ru' => '俄文',
      'ar' => '阿拉伯语',
      'th' => '泰语',
      'fr' => '法文',
      'de' => '德文',
      'es' => '西班牙语',
      'pt' => '葡萄牙语',
      'it' => '意大利语',
      'vi' => '越南语',
      'id' => '印尼语',
      'tr' => '土耳其语',
      'hi' => '印地语',
      'pl' => '波兰语',
      'nl' => '荷兰语',
      'sv' => '瑞典语',
      'uk' => '乌克兰语',
      'cs' => '捷克语',
      'el' => '希腊语',
      'he' => '希伯来语',
      'da' => '丹麦语',
      'fi' => '芬兰语',
      'no' => '挪威语',
      'ro' => '罗马尼亚语',
      'hu' => '匈牙利语',
      'ms' => '马来语',
      'fa' => '波斯语',
      _ => raw.trim().isEmpty ? '英文' : raw.trim(),
    };
  }

  /// 文本是否值得翻译：同语言、纯数字、URL、空串返回 false。
  ///
  /// 判定按「主导脚本」而不是「有没有目标语言字符」：中文标题里夹一句英文
  /// （中英混杂）过去会被当成「已是中文」整体跳过，现在只有真正纯中文才跳过。
  ///
  /// [label] 为真时按「标签」放宽混排阈值：标签本身就是短语，一个成词的外文
  /// 片段（`奇幻 Fantasy`、`校园生活 School`）就足以需要翻译，不能要求两个
  /// 英文单词；纯大写的短缩写（`CG` / `TV` / `AI` / `JM`）仍视为无需翻译。
  static bool shouldTranslate(
    String text,
    String target, {
    bool label = false,
  }) {
    final cleaned = text.replaceAll(_urlPattern, '').trim();
    if (cleaned.isEmpty) return false;
    final code = bingCode(target) ?? target.trim().toLowerCase();
    final han = _count(cleaned, _han);
    final kana = _count(cleaned, _kana);
    final hangul = _count(cleaned, _hangul);
    final latin = _count(cleaned, _latin);
    final cyrillic = _count(cleaned, _cyrillic);
    final arabic = _count(cleaned, _arabic);
    final thai = _count(cleaned, _thai);
    final greek = _count(cleaned, _greek);
    final hebrew = _count(cleaned, _hebrew);
    final devanagari = _count(cleaned, _devanagari);
    final total = han +
        kana +
        hangul +
        latin +
        cyrillic +
        arabic +
        thai +
        greek +
        hebrew +
        devanagari;
    if (total == 0) return false;
    double ratio(int n) => n / total;
    switch (code) {
      case 'zh-Hans':
      case 'zh-Hant':
        if (ratio(han) < 0.3) return true;
        // 中文主导：混排（中英 / 中日 / 中韩）仍需翻译，纯中文才跳过。
        return isMixedLanguage(text, target, label: label);
      case 'ja':
        if (kana == 0) return true;
        return isMixedLanguage(text, target, label: label);
      case 'ko':
        if (ratio(hangul) < 0.3) return true;
        return isMixedLanguage(text, target, label: label);
      case 'en':
        if (ratio(latin) >= 0.7 && _englishStopword.hasMatch(cleaned)) {
          // 英文明主导但混入成串中文（中英混杂）时仍需翻译。
          return isMixedLanguage(text, target, label: label);
        }
        return true;
      case 'ru':
      case 'uk':
      case 'bg':
        return ratio(cyrillic) < 0.5;
      case 'ar':
      case 'fa':
        return ratio(arabic) < 0.5;
      case 'th':
        return ratio(thai) < 0.5;
      case 'el':
        return ratio(greek) < 0.5;
      case 'he':
        return ratio(hebrew) < 0.5;
      case 'hi':
        return ratio(devanagari) < 0.5;
      default:
        return true;
    }
  }

  static String _titleCase(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1).toLowerCase()}';

  /// 目标语言之外是否夹带「成句的双语片段」。
  ///
  /// 只看「有没有外文字符」会误伤（中文标题带一个英文型号名并不需要翻译），
  /// 因此要求外文构成至少两个单词或两字假名/谚文，且字符占比达到下限。
  ///
  /// [label] 为真时按标签放宽：单个成词英文（[hasTranslatableLatinWord]）即可，
  /// 因为标签的英文片段往往就是独立的一个词（`奇幻 Fantasy`）。
  static bool isMixedLanguage(
    String text,
    String target, {
    bool label = false,
  }) {
    final cleaned = text.replaceAll(_urlPattern, '').trim();
    if (cleaned.isEmpty) return false;
    final code = bingCode(target) ?? target.trim().toLowerCase();
    final han = _count(cleaned, _han);
    final kana = _count(cleaned, _kana);
    final hangul = _count(cleaned, _hangul);
    final latin = _count(cleaned, _latin);
    final cyrillic = _count(cleaned, _cyrillic);
    final arabic = _count(cleaned, _arabic);
    final thai = _count(cleaned, _thai);
    final total = han + kana + hangul + latin + cyrillic + arabic + thai;
    if (total == 0) return false;
    double share(int n) => n / total;
    final cjk = han + kana + hangul;
    final latinWords = _count(cleaned, _latinWord);
    switch (code) {
      case 'zh-Hans':
      case 'zh-Hant':
        // 没有中文的纯外文不算「混杂」，走 shouldTranslate 的常规占比判定。
        if (label) {
          if (han < 1) return false;
          if (kana >= 2 || hangul >= 2) return true;
          if (share(latin) >= 0.15 && hasTranslatableLatinWord(cleaned)) {
            return true;
          }
          return latinWords >= 2 && share(latin) >= 0.25;
        }
        if (han < 2) return false;
        if (kana >= 2 || hangul >= 2) return true;
        return latinWords >= 2 && share(latin) >= 0.25;
      case 'en':
        return latinWords >= 1 && cjk >= 2 && share(cjk) >= 0.15;
      case 'ja':
        return kana >= 1 && latinWords >= 2 && share(latin) >= 0.25;
      case 'ko':
        return hangul >= 2 && latinWords >= 2 && share(latin) >= 0.25;
      default:
        return false;
    }
  }

  /// 混杂文本里占据主要地位的外文语言码（供翻译端点显式指定源语言用）。
  ///
  /// 中英混杂的标题会被翻译端点判为「已是目标语言」而原样回显，显式给出
  /// `from` 才能让它把外文片段真正译出来。无法判定时返回 null。
  static String? foreignSourceCode(
    String text,
    String target, {
    bool label = false,
  }) {
    final cleaned = text.replaceAll(_urlPattern, '').trim();
    if (cleaned.isEmpty) return null;
    final code = bingCode(target) ?? target.trim().toLowerCase();
    final kana = _count(cleaned, _kana);
    final hangul = _count(cleaned, _hangul);
    final han = _count(cleaned, _han);
    final latinWords = _count(cleaned, _latinWord);
    switch (code) {
      case 'zh-Hans':
      case 'zh-Hant':
        if (kana >= 2) return 'ja';
        if (hangul >= 2) return 'ko';
        if (latinWords >= 2 || (label && hasTranslatableLatinWord(cleaned))) {
          return 'en';
        }
        return null;
      case 'en':
        if (kana >= 2) return 'ja';
        if (hangul >= 2) return 'ko';
        if (han >= 2) return 'zh-Hans';
        return null;
      case 'ja':
      case 'ko':
        return latinWords >= 2 ? 'en' : null;
      default:
        return null;
    }
  }

  static int _count(String text, RegExp pattern) =>
      pattern.allMatches(text).length;

  /// 是否含「值得翻译」的英文单词（标签场景专用）。
  ///
  /// 排除 1–2 字母与三位以内的纯大写缩写：`CG` / `TV` / `AI` / `JM` 这类
  /// 占位缩写对机器翻译几乎只会原样回显，发请求没有收益；`Fantasy` /
  /// `SCHOOL` / `School` 才算成词，值得显式指定英文源重译一次。
  static bool hasTranslatableLatinWord(String text) {
    for (final match in _latinWord.allMatches(text)) {
      final word = match.group(0) ?? '';
      if (word.length < 3) continue;
      if (word == word.toUpperCase() && word.length < 4) continue;
      return true;
    }
    return false;
  }
}
