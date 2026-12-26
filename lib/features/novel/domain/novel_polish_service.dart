/// 小说译文润色服务（多阶段质量：翻译 → 润色 二阶段）。
///
/// 仅在设置开启且用户对已定稿章节显式触发时运行（成本护栏，默认关闭）：
/// - 输入：章节原文 + 初译（分段对齐），按分块大小走 [BatchProtocol] 批量；
/// - 输出：与输入等长的润色译文；术语表注入与冲突检测同初译链路；
/// - 结果由调用方写入 [NovelTranslationManager] 的润色独立槽位
/// （`…|polished`），用户可在对照面板切换初译/润色。
library;

import 'package:dio/dio.dart';

import '../../../core/ai/batch_protocol.dart';
import '../../../core/ai/glossary_manager.dart';
import '../../../core/ai/glossary_matcher.dart';
import '../../../core/ai/prompt_builder.dart';
import '../../../core/ai/ruby_text_helper.dart';
import '../../../core/ai/token_budget.dart';
import '../../../core/ai/translation_exception.dart';
import '../../../core/utils/app_log.dart';
import 'novel_summary_service.dart' show NovelSummaryConfig;

/// 译文润色服务。
class NovelPolishService {
  NovelPolishService({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  /// 润色分块大小（润色输入含原文+初译两份文本，块取小些防截断）。
  static const int kPolishChunkSize = 8;

  /// 润色整章译文；返回与 [translations] 等长的润色结果。
  ///
  /// [onProgress] 回调 (已完成段数, 总数)；[glossary] 注入术语约束；
  /// [style]/[styleGuide] 注入风格约束。system 提示词跨块恒定以复用前缀缓存。
  Future<List<String>> polishParagraphs({
    required NovelSummaryConfig cfg,
    required String lang,
    required List<String> sources,
    required List<String> translations,
    List<GlossaryEntry> glossary = const <GlossaryEntry>[],
    TranslationStyle style = TranslationStyle.standard,
    String? styleGuide,
    void Function(int done, int total)? onProgress,
  }) async {
    if (sources.length != translations.length) {
      throw const TranslationException('润色输入原文与译文长度不一致');
    }
    final hasJapaneseSource = RubyTextHelper.looksJapaneseSource(sources);
    final result = List<String>.of(translations);
    for (var start = 0; start < translations.length; start += kPolishChunkSize) {
      final end = (start + kPolishChunkSize).clamp(0, translations.length);
      final pendingIdx = <int>[];
      final srcChunk = <String>[];
      final trChunk = <String>[];
      for (var i = start; i < end; i++) {
        if (!TranslationTokenBudget.needsTranslation(sources[i])) {
          result[i] = sources[i];
          continue;
        }
        pendingIdx.add(i);
        srcChunk.add(sources[i]);
        trChunk.add(translations[i]);
      }
      if (srcChunk.isNotEmpty) {
        final scopedGlossary = GlossaryMatcher.entriesInTexts(glossary, srcChunk);
        final user = PromptBuilder.polishUserPrompt(
          sources: srcChunk,
          translations: trChunk,
          lang: lang,
          glossary: scopedGlossary,
          style: style,
          styleGuide: styleGuide,
          nextSource: _nextTranslatable(sources, end),
          hasJapaneseSource: hasJapaneseSource,
        );
        final parsed = await _requestAndDecode(
          cfg: cfg,
          lang: lang,
          user: user,
          sources: srcChunk,
          hasJapaneseSource: hasJapaneseSource,
        );
        for (var i = 0; i < srcChunk.length; i++) {
          result[pendingIdx[i]] = RubyTextHelper.stripMarkers(parsed[i]);
        }
      }
      onProgress?.call(end, translations.length);
    }
    return result;
  }

  Future<List<String>> _requestAndDecode({
    required NovelSummaryConfig cfg,
    required String lang,
    required String user,
    required List<String> sources,
    required bool hasJapaneseSource,
  }) async {
    final system = PromptBuilder.polishStaticSystemPrompt(lang: lang);
    final firstRaw = await _postMessages(
      cfg,
      <Map<String, String>>[
        <String, String>{'role': 'system', 'content': system},
        <String, String>{'role': 'user', 'content': user},
      ],
    );
    final parsed = BatchProtocol.decode(firstRaw, sources.length);
    if (parsed != null &&
        !TranslationTokenBudget.hasNeighborRepeat(sources, parsed)) {
      return parsed;
    }
    // HTTP 200 协议异常或邻段重复：追加 1 轮带反馈纠错重试。
    final found = RegExp(r'<<<\s*\d+\s*>>>').allMatches(firstRaw).length;
    final secondRaw = await _postMessages(
      cfg,
      <Map<String, String>>[
        <String, String>{'role': 'system', 'content': system},
        <String, String>{'role': 'user', 'content': user},
        <String, String>{'role': 'assistant', 'content': firstRaw},
        <String, String>{
          'role': 'user',
          'content': '上一次润色输出未通过格式校验（期望 ${sources.length} 段，'
              '检测到 $found 个编号段）。请严格按 <<<1>>> 到 <<<${sources.length}>>> '
              '输出与原文一一对应的 ${sources.length} 段译文，不要合并、遗漏或重复相邻段。',
        },
      ],
    );
    final retried = BatchProtocol.decode(secondRaw, sources.length);
    if (retried != null &&
        !TranslationTokenBudget.hasNeighborRepeat(sources, retried)) {
      return retried;
    }
    throw const TranslationException('润色返回格式异常');
  }

  static String? _nextTranslatable(List<String> sources, int from) {
    for (var i = from; i < sources.length; i++) {
      final text = sources[i].trim();
      if (text.isNotEmpty && TranslationTokenBudget.needsTranslation(text)) {
        return text;
      }
    }
    return null;
  }

  Future<String> _postMessages(
    NovelSummaryConfig cfg,
    List<Map<String, String>> messages,
  ) async {
    final trimmedBase = cfg.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    try {
      final resp = await _dio.post<Map<String, dynamic>>(
        '$trimmedBase/chat/completions',
        options: Options(
          headers: <String, dynamic>{
            'Content-Type': 'application/json',
            if (cfg.apiKey.trim().isNotEmpty)
              'Authorization': 'Bearer ${cfg.apiKey.trim()}',
          },
          sendTimeout: const Duration(seconds: 30),
          receiveTimeout: const Duration(seconds: 120),
        ),
        data: <String, dynamic>{
          'model': cfg.model.trim().isNotEmpty
              ? cfg.model.trim()
              : 'gpt-3.5-turbo',
          'messages': messages,
          'temperature': 0.3,
        },
      );
      final choices = resp.data?['choices'] as List?;
      if (choices == null || choices.isEmpty) {
        throw const TranslationException('AI 返回内容为空');
      }
      final first = choices.first as Map?;
      if (first?['finish_reason'] == 'length') {
        throw const TranslationException(
          '模型输出被截断，请缩小分块后重试',
          kind: TranslationKind.truncated,
        );
      }
      final content = (first?['message'] as Map?)?['content'] as String?;
      if (content == null || content.trim().isEmpty) {
        throw const TranslationException('AI 返回内容为空');
      }
      return content;
    } on Object catch (e) {
      AppLog.instance.w('[小说润色] 请求失败: $e');
      throw TranslationException.from(e);
    }
  }
}
