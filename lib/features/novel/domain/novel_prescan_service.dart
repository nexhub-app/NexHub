/// 全书预扫描服务：章节摘要批量生成 + 全书概述汇总。
///
/// 纯云端调用层（编排/落盘由调用方完成）：
/// - **章节摘要**：多个章节片段按 [BatchProtocol] 编号拼成一次请求
/// （每批最多 [_kChaptersPerBatch] 章），返回逐章 1–2 句摘要；
/// - **全书概述**：全部章节摘要汇总为一段约 200 字的概述；
/// - 接口读取翻译功能级配置（与小说翻译同端点）；异常经
/// [TranslationException] 归一化，原始细节入 [AppLog]。
library;

import 'dart:math' as math;

import 'package:dio/dio.dart';

import '../../../core/ai/batch_protocol.dart';
import '../../../core/ai/prompt_builder.dart';
import '../../../core/ai/token_budget.dart';
import '../../../core/ai/translation_exception.dart';
import '../../../core/utils/app_log.dart';
import 'novel_summary_service.dart' show NovelSummaryConfig;

/// 一章的预扫描输入（章节正文抽样片段）。
class PrescanChapterInput {
  final String chapterId;
  final String title;

  /// 章节正文抽样（建议完整正文段落，头/中/尾均衡覆盖，约 400–800 字符）。
  final String head;

  const PrescanChapterInput({
    required this.chapterId,
    required this.title,
    required this.head,
  });
}

/// 全书文风采样的单个正文窗口。
class PrescanStyleWindow {
  const PrescanStyleWindow({
    required this.percent,
    required this.chapterTitle,
    required this.excerpt,
  });

  /// 位于全书正文的大致位置百分比（如 10 / 30 / 50 / 70 / 90）。
  final int percent;

  /// 窗口所属章节名（仅用于定位语境）。
  final String chapterTitle;

  /// 该窗口的连续正文段落抽样。
  final String excerpt;
}

/// 预扫描云端调用。
class NovelPrescanService {
  NovelPrescanService({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  /// 每次请求的章节数上限：摘要是生成任务，批太大易截断。
  static const int chaptersPerBatch = 8;

  /// 概述输入的章节摘要上限（超长书按前 N 章汇总，成本封顶）。
  static const int _kOverviewMaxChapters = 40;

  /// 文风采样默认窗口数与总字符上限。
  static const int styleSampleWindows = 5;
  static const int styleSampleMaxChars = 2400;

  /// 批量生成章节摘要；返回与 [items] 等长的摘要列表（顺序一致）。
  Future<List<String>> summarizeChapters({
    required NovelSummaryConfig cfg,
    required String lang,
    required List<PrescanChapterInput> items,
  }) async {
    final result = <String>[];
    for (var start = 0; start < items.length; start += chaptersPerBatch) {
      final end = (start + chaptersPerBatch).clamp(0, items.length);
      final batch = items.sublist(start, end);
      final user = StringBuffer();
      for (var i = 0; i < batch.length; i++) {
        final head = batch[i].head.trim().isEmpty
            ? '（正文片段缺失，仅依据章节名）'
            : batch[i].head.trim();
        user.writeln('<<<${i + 1}>>>');
        user.writeln('《${batch[i].title}》：$head');
      }
      final content = await _post(
        cfg,
        system: PromptBuilder.prescanChapterSystemPrompt(lang: lang),
        user: user.toString(),
      );
      final parsed = BatchProtocol.decode(content, batch.length);
      if (parsed == null) {
        throw const TranslationException('预扫描返回格式异常');
      }
      result.addAll(parsed);
    }
    return result;
  }

  /// 汇总全书概述（约 200 字）。
  Future<String> bookOverview({
    required NovelSummaryConfig cfg,
    required String lang,
    required String novelTitle,
    required List<String> chapterSummaries,
  }) async {
    final take = chapterSummaries.take(_kOverviewMaxChapters).toList();
    final user = StringBuffer('《$novelTitle》各章摘要：\n');
    for (var i = 0; i < take.length; i++) {
      user.writeln('${i + 1}. ${take[i]}');
    }
    return _post(
      cfg,
      system: PromptBuilder.prescanOverviewSystemPrompt(lang: lang),
      user: user.toString(),
    );
  }

  /// 从全书多点正文窗口分析纯写作文风（严格剥离人物表与命名指令）。
  Future<String> analyzeStyle({
    required NovelSummaryConfig cfg,
    required String lang,
    required String novelTitle,
    required List<PrescanStyleWindow> windows,
  }) async {
    final nonEmpty = <PrescanStyleWindow>[
      for (final w in windows)
        if (w.excerpt.trim().isNotEmpty) w,
    ];
    if (nonEmpty.isEmpty) return '';
    final user = StringBuffer('《$novelTitle》正文抽样窗口：\n');
    for (final w in nonEmpty) {
      final title = w.chapterTitle.trim();
      final titlePart = title.isEmpty ? '' : '，所属章节「$title」';
      user
        ..writeln()
        ..writeln('【全书约 ${w.percent}% 处$titlePart】')
        ..writeln(w.excerpt.trim());
    }
    return _post(
      cfg,
      system: PromptBuilder.prescanStyleSystemPrompt(lang: lang),
      user: user.toString(),
    );
  }

  /// 从全书各章正文中均匀抽取最多 [windows] 个连续段落窗口（10%/30%/50%/70%/90%）。
  ///
  /// 只采含自然语言文字的正文段落，自动跳过纯符号/空行；总字符不超过 [maxChars]。
  static List<PrescanStyleWindow> sampleBodyWindows(
    List<({String title, List<String> paragraphs})> chapters, {
    int windows = styleSampleWindows,
    int maxChars = styleSampleMaxChars,
  }) {
    if (chapters.isEmpty || windows <= 0 || maxChars <= 0) {
      return const <PrescanStyleWindow>[];
    }
    final flat = <({int chapterIdx, String title, String text})>[];
    for (var ci = 0; ci < chapters.length; ci++) {
      final ch = chapters[ci];
      for (final p in ch.paragraphs) {
        final t = p.trim();
        if (!TranslationTokenBudget.needsTranslation(t)) continue;
        flat.add((chapterIdx: ci, title: ch.title.trim(), text: t));
      }
    }
    if (flat.isEmpty) return const <PrescanStyleWindow>[];
    final totalChars = flat.fold<int>(0, (sum, item) => sum + item.text.length);
    if (totalChars <= maxChars) {
      return <PrescanStyleWindow>[
        for (var w = 0; w < windows; w++) _buildWindow(flat, w, windows, maxChars ~/ windows),
      ].where((w) => w.excerpt.isNotEmpty).toList();
    }
    final share = math.max(120, maxChars ~/ windows);
    final out = <PrescanStyleWindow>[];
    final taken = <int>{};
    for (var w = 0; w < windows; w++) {
      final point = (2 * w + 1) / (2 * windows);
      final targetOffset = (point * totalChars).round();
      var acc = 0;
      var first = flat.length - 1;
      for (var i = 0; i < flat.length; i++) {
        acc += flat[i].text.length;
        if (acc >= targetOffset) {
          first = i;
          break;
        }
      }
      if (taken.contains(first)) continue;
      final chapterIdx = flat[first].chapterIdx;
      final buf = StringBuffer();
      var used = 0;
      var pos = first;
      while (pos < flat.length &&
          !taken.contains(pos) &&
          flat[pos].chapterIdx == chapterIdx) {
        final text = flat[pos].text;
        if (used + text.length > share) {
          if (used >= share ~/ 2) break;
          final clipped = _clipAtSentence(text, share - used);
          if (clipped.isNotEmpty) {
            taken.add(pos);
            if (buf.isNotEmpty) buf.writeln();
            buf.write(clipped);
          }
          break;
        }
        taken.add(pos);
        if (buf.isNotEmpty) buf.writeln();
        buf.write(text);
        used += text.length;
        pos++;
      }
      final excerpt = buf.toString().trim();
      if (excerpt.isEmpty) continue;
      out.add(PrescanStyleWindow(
        percent: (point * 100).round().clamp(1, 99),
        chapterTitle: flat[first].title,
        excerpt: excerpt,
      ));
    }
    return out;
  }

  static PrescanStyleWindow _buildWindow(
    List<({int chapterIdx, String title, String text})> flat,
    int w,
    int windows,
    int share,
  ) {
    final point = (2 * w + 1) / (2 * windows);
    final idx = ((point * flat.length).floor()).clamp(0, flat.length - 1);
    final item = flat[idx];
    return PrescanStyleWindow(
      percent: (point * 100).round().clamp(1, 99),
      chapterTitle: item.title,
      excerpt: item.text.length <= share ? item.text : _clipAtSentence(item.text, share),
    );
  }

  /// 单章正文均衡抽样（仅标题与完整正文段落，跳过纯符号，优先覆盖首/中/尾）。
  static String sampleChapterProse(
    List<String> paragraphs, {
    int maxChars = 800,
  }) {
    final prose = <String>[
      for (final p in paragraphs)
        if (TranslationTokenBudget.needsTranslation(p)) p.trim(),
    ];
    if (prose.isEmpty || maxChars <= 0) return '';
    final total = prose.fold<int>(0, (s, p) => s + p.length);
    if (total <= maxChars) return prose.join('\n');
    // 均分 3 段（开头 50%、中段 25%、结尾 25%），优先取完整段落。
    final headBudget = (maxChars * 0.50).round();
    final midBudget = (maxChars * 0.25).round();
    final tailBudget = math.max(80, maxChars - headBudget - midBudget);

    final head = _takeProseFromStart(prose, headBudget);
    final tail = _takeProseFromEnd(prose, tailBudget, skip: head.usedCount);
    final remaining = prose.sublist(
      head.usedCount,
      math.max(head.usedCount, prose.length - tail.usedCount),
    );
    final mid = remaining.isEmpty
        ? ''
        : _takeMiddleProse(remaining, midBudget);
    return <String>[
      if (head.text.isNotEmpty) head.text,
      if (mid.isNotEmpty) '……\n$mid',
      if (tail.text.isNotEmpty) '……\n${tail.text}',
    ].join('\n');
  }

  static ({String text, int usedCount}) _takeProseFromStart(
    List<String> prose,
    int budget,
  ) {
    final buf = StringBuffer();
    var used = 0;
    var count = 0;
    for (final p in prose) {
      if (used + p.length > budget) {
        if (count == 0) {
          final clipped = _clipAtSentence(p, budget);
          if (clipped.isNotEmpty) return (text: clipped, usedCount: 1);
        }
        break;
      }
      if (buf.isNotEmpty) buf.writeln();
      buf.write(p);
      used += p.length;
      count++;
    }
    return (text: buf.toString(), usedCount: count);
  }

  static ({String text, int usedCount}) _takeProseFromEnd(
    List<String> prose,
    int budget, {
    required int skip,
  }) {
    final picked = <String>[];
    var used = 0;
    for (var i = prose.length - 1; i >= skip; i--) {
      final p = prose[i];
      if (used + p.length > budget) {
        if (picked.isEmpty) {
          final clipped = _clipAtSentence(p, budget);
          if (clipped.isNotEmpty) return (text: clipped, usedCount: 1);
        }
        break;
      }
      picked.add(p);
      used += p.length;
    }
    return (text: picked.reversed.join('\n'), usedCount: picked.length);
  }

  static String _takeMiddleProse(List<String> prose, int budget) {
    if (prose.isEmpty) return '';
    final midIdx = prose.length ~/ 2;
    final p = prose[midIdx];
    return p.length <= budget ? p : _clipAtSentence(p, budget);
  }

  static String _clipAtSentence(String text, int maxLen) {
    if (text.length <= maxLen) return text;
    final sub = text.substring(0, maxLen);
    for (var i = sub.length - 1; i >= maxLen ~/ 2; i--) {
      final ch = sub[i];
      if (ch == '。' ||
          ch == '！' ||
          ch == '？' ||
          ch == '.' ||
          ch == '!' ||
          ch == '?' ||
          ch == '…' ||
          ch == '\n') {
        return sub.substring(0, i + 1).trim();
      }
    }
    return sub.trim();
  }

  Future<String> _post(
    NovelSummaryConfig cfg, {
    required String system,
    required String user,
  }) async {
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
          'messages': <Map<String, dynamic>>[
            <String, dynamic>{'role': 'system', 'content': system},
            <String, dynamic>{'role': 'user', 'content': user},
          ],
          'temperature': 0.3,
        },
      );
      final choices = resp.data?['choices'] as List?;
      if (choices == null || choices.isEmpty) {
        throw const TranslationException('AI 返回内容为空');
      }
      final content = (choices.first['message'] as Map?)?['content'] as String?;
      if (content == null || content.trim().isEmpty) {
        throw const TranslationException('AI 返回内容为空');
      }
      return content;
    } on Object catch (e) {
      AppLog.instance.w('[预扫描] 请求失败: $e');
      throw TranslationException.from(e);
    }
  }
}
