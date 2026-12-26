/// 跟随 wenyi v1.8–v1.11 优化项的净室实现单元测试套件。
///
/// 覆盖：
/// - Token 预算估算、纯符号直通、邻段重复检测、按 token 分块、Unicode 安全截尾；
/// - 日文注音（HTML ruby / 括号假名）预处理与译文残留清理；
/// - ISO 639 语言标签规范化（保留文字与地区，绝不把繁体/香港折叠成简体）；
/// - LlmJson 修复安全分级（none / boundaryOnly）；
/// - TranslationException 扩展（retry-after-ms / HTTP-date / x-should-retry / 409 / truncated）；
/// - AiEndpointRouter 熔断边界（本轮刚失败端点不再多打一次）；
/// - RollingContext 按 token 预算裁剪；
/// - GlossaryEntry reading/gender 持久化、追加式别名保序、日文读音提取与非稳定词过滤；
/// - 提示词前缀缓存不变量（跨批 system 恒定 + user 全书→章→批前缀逐字节一致）；
/// - 小说主翻译纯符号直通、日文注音端到端、有界对齐纠错重试、截断识别、精译草稿去重、标题批量翻译；
/// - 预扫描多点正文采样、文风分析（剥离人物/命名指令）、styleGuide 持久化；
/// - AI 审校完成回执校验 + 自适应二分恢复 + 影子修订护栏（无改动/丢引号拒绝）；
/// - 本地审查词边界匹配与邻段重复告警；
/// - NovelTranslationManager.listAllForNovel 多语言导出查找兜底。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:nexhub/core/ai/endpoint_router.dart';
import 'package:nexhub/core/ai/glossary_extractor.dart';
import 'package:nexhub/core/ai/glossary_manager.dart';
import 'package:nexhub/core/ai/glossary_matcher.dart';
import 'package:nexhub/core/ai/llm_json.dart';
import 'package:nexhub/core/ai/prompt_builder.dart';
import 'package:nexhub/core/ai/rolling_context.dart';
import 'package:nexhub/core/ai/ruby_text_helper.dart';
import 'package:nexhub/core/ai/token_budget.dart';
import 'package:nexhub/core/ai/translation_exception.dart';
import 'package:nexhub/core/ai/translation_feature_flags.dart';
import 'package:nexhub/core/ai/translation_language.dart';
import 'package:nexhub/core/novel/novel_prescan_manager.dart';
import 'package:nexhub/core/novel/novel_review_manager.dart';
import 'package:nexhub/core/novel/novel_translation_manager.dart';
import 'package:nexhub/core/ai/vision_translation_client.dart'
    show AiEndpointConfig;
import 'package:nexhub/features/novel/domain/novel_ai_review_fixer.dart';
import 'package:nexhub/features/novel/domain/novel_ai_review_service.dart';
import 'package:nexhub/features/novel/domain/novel_prescan_service.dart';
import 'package:nexhub/features/novel/domain/novel_review_service.dart';
import 'package:nexhub/features/novel/domain/novel_summary_service.dart'
    show NovelSummaryConfig;
import 'package:nexhub/features/novel/domain/novel_translation_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ScriptedAdapter implements HttpClientAdapter {
  _ScriptedAdapter(this.handler);

  final Future<ResponseBody> Function(
    RequestOptions options,
    Map<String, dynamic> data,
    int callIndex,
  ) handler;

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<List<Map<String, dynamic>>> messageLists =
      <List<Map<String, dynamic>>>[];
  int _index = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final idx = _index++;
    requests.add(options);
    final data = (options.data as Map).cast<String, dynamic>();
    final msgs = (data['messages'] as List)
        .map((m) => (m as Map).cast<String, dynamic>())
        .toList();
    messageLists.add(msgs);
    return handler(options, data, idx);
  }
}

ResponseBody _jsonResp(
  String content, {
  int status = 200,
  String? finishReason,
  Map<String, List<String>>? extraHeaders,
}) {
  final choice = <String, dynamic>{
    'message': <String, dynamic>{'content': content},
    if (finishReason != null) 'finish_reason': finishReason,
  };
  return ResponseBody.fromString(
    jsonEncode(<String, dynamic>{
      'choices': <Map<String, dynamic>>[choice],
    }),
    status,
    headers: <String, List<String>>{
      Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      ...?extraHeaders,
    },
  );
}

String _echoBatch(String user) {
  final matches = RegExp(r'<<<\s*(\d+)\s*>>>').allMatches(user).toList();
  final buf = StringBuffer();
  for (var i = 0; i < matches.length; i++) {
    final end = i + 1 < matches.length ? matches[i + 1].start : user.length;
    buf
      ..writeln('<<<${i + 1}>>>')
      ..writeln('译:${user.substring(matches[i].end, end).trim()}');
  }
  return buf.toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    AiEndpointRouter.resetHealth();
    SharedPreferences.setMockInitialValues(<String, Object>{
      'novel_translation_api_base_v1': 'http://test.local',
      'translation_bing_enabled_v1': false,
    });
  });

  group('TranslationTokenBudget 与结构护栏', () {
    test('estimateTokens 区分空串/英文/CJK', () {
      expect(TranslationTokenBudget.estimateTokens(''), 0);
      expect(TranslationTokenBudget.estimateTokens('Hello, world!'), 5);
      expect(TranslationTokenBudget.estimateTokens('这是一段中文小说正文。'), 11);
    });

    test('needsTranslation 放行纯符号/纯数字，仅翻译含文字字符的段落', () {
      expect(TranslationTokenBudget.needsTranslation(''), isFalse);
      expect(TranslationTokenBudget.needsTranslation('   '), isFalse);
      expect(TranslationTokenBudget.needsTranslation('12345'), isFalse);
      expect(TranslationTokenBudget.needsTranslation('***'), isFalse);
      expect(TranslationTokenBudget.needsTranslation('──────'), isFalse);
      expect(TranslationTokenBudget.needsTranslation('……?!'), isFalse);
      expect(TranslationTokenBudget.needsTranslation('第1章'), isTrue);
      expect(TranslationTokenBudget.needsTranslation('Hello!'), isTrue);
      expect(TranslationTokenBudget.needsTranslation('こんにちは'), isTrue);
    });

    test('hasNeighborRepeat 拦截不同原文的相同长译文，豁免短对话与相同原文', () {
      expect(
        TranslationTokenBudget.hasNeighborRepeat(
          const <String>['これは長い日本語の段落です。', 'まったく別の内容の段落です。'],
          const <String>['这是一段完全一模一样的重复长译文内容。', '这是一段完全一模一样的重复长译文内容。'],
        ),
        isTrue,
      );
      // 短对话天然可重复。
      expect(
        TranslationTokenBudget.hasNeighborRepeat(
          const <String>['はい', 'ええ'],
          const <String>['嗯。', '嗯。'],
        ),
        isFalse,
      );
      // 相同原文重复不算异常。
      expect(
        TranslationTokenBudget.hasNeighborRepeat(
          const <String>['Same long sentence here.', 'Same long sentence here.'],
          const <String>['相同的长句子译文内容在这里。', '相同的长句子译文内容在这里。'],
        ),
        isFalse,
      );
    });

    test('groupIndicesByTokenBudget 遵守双上限且保序，单条超限独占一批', () {
      final texts = <String>[
        'a' * 30, // ~10 tokens
        'b' * 30, // ~10 tokens
        '中' * 40, // 40 tokens > maxTokens 25 → 独占一批
        'c' * 15, // ~5 tokens
        'd' * 15, // ~5 tokens
      ];
      final groups = TranslationTokenBudget.groupIndicesByTokenBudget(
        texts,
        maxItems: 2,
        maxTokens: 25,
      );
      expect(groups, <List<int>>[
        <int>[0, 1],
        <int>[2],
        <int>[3, 4],
      ]);
    });

    test('tailWithinTokens 按 Unicode 码点安全截尾，不截断代理对', () {
      const text = '你好世界🌟测试文本结尾';
      final tail = TranslationTokenBudget.tailWithinTokens(text, 4);
      expect(tail.isNotEmpty, isTrue);
      expect(tail.length, lessThan(text.length));
      expect(text.endsWith(tail), isTrue);
      expect(tail.runes.length, lessThanOrEqualTo(4));
    });
  });

  group('RubyTextHelper 日文注音预处理与清理', () {
    test('HTML ruby 与紧接汉字的纯假名括号注音转换为提示标记', () {
      const html = '「<ruby>小鳥遊<rt>たかなし</rt></ruby>先輩」';
      final r1 = RubyTextHelper.prepareForModel(html);
      expect(r1.hasHints, isTrue);
      expect(r1.text, '「小鳥遊〘たかなし〙先輩」');

      const paren = '小鳥遊（たかなし）は友人（親友）と話した。';
      final r2 = RubyTextHelper.prepareForModel(paren);
      expect(r2.hasHints, isTrue);
      // 纯假名注音转换，非假名括号说明保留不动。
      expect(r2.text, '小鳥遊〘たかなし〙は友人（親友）と話した。');

      expect(RubyTextHelper.stripMarkers('小鸟游〘たかなし〙前辈'), '小鸟游前辈');
    });
  });

  group('TranslationLanguage ISO 639 规范化与多脚本支持', () {
    test('保留文字与地区子标签，不把繁体或香港地区折叠成简体', () {
      expect(TranslationLanguage.canonicalTag('zh-HK'), 'zh-Hant-HK');
      expect(TranslationLanguage.canonicalTag('zh_Hant_TW'), 'zh-Hant-TW');
      expect(TranslationLanguage.canonicalTag('zho-Hant'), 'zh-Hant');
      expect(TranslationLanguage.canonicalTag('es-MX'), 'es-MX');
      expect(TranslationLanguage.canonicalTag('pt_br'), 'pt-BR');
      expect(TranslationLanguage.canonicalTag('SR_latn'), 'sr-Latn');
      expect(TranslationLanguage.canonicalTag('tha'), 'th');
      expect(TranslationLanguage.canonicalTag('Thai'), 'th');
      expect(TranslationLanguage.canonicalTag('Polish'), 'pl');
      expect(TranslationLanguage.isSimplifiedChinese('zh-CN'), isTrue);
      expect(TranslationLanguage.isSimplifiedChinese('zh-HK'), isFalse);
      expect(TranslationLanguage.isTraditionalChinese('zh-HK'), isTrue);
    });

    test('希腊语/希伯来语/印地语同语言脚本可跳过', () {
      expect(TranslationLanguage.shouldTranslate('Καλημέρα κόσμε', 'el'), isFalse);
      expect(TranslationLanguage.shouldTranslate('שלום עולם', 'he'), isFalse);
      expect(TranslationLanguage.shouldTranslate('नमस्ते दुनिया', 'hi'), isFalse);
    });
  });

  group('LlmJson 修复分级与 TranslationException / AiEndpointRouter', () {
    test('LlmJson 区分严格解析与边界修复', () {
      final strict = LlmJson.tryDecodeWithMeta('{"a":1}');
      expect(strict, isNotNull);
      expect(strict!.repaired, isFalse);
      expect(strict.repairKind, JsonRepairKind.none);
      expect(strict.isSafeForCompletePayload, isTrue);

      final fenced = LlmJson.tryDecodeWithMeta('```json\n{"a":1}\n```');
      expect(fenced, isNotNull);
      expect(fenced!.repaired, isTrue);
      expect(fenced.repairKind, JsonRepairKind.boundaryOnly);
      expect(fenced.isSafeForCompletePayload, isTrue);

      expect(LlmJson.tryDecodeWithMeta('not json'), isNull);
    });

    test('TranslationException 支持 retry-after-ms、HTTP-date、x-should-retry 与 409', () {
      final req = RequestOptions(path: 'http://test.local/chat');
      final msEx = TranslationException.from(DioException(
        requestOptions: req,
        type: DioExceptionType.badResponse,
        response: Response<void>(
          requestOptions: req,
          statusCode: 429,
          headers: Headers.fromMap(<String, List<String>>{
            'retry-after-ms': <String>['2500'],
          }),
        ),
      ));
      expect(msEx.retryAfter, const Duration(milliseconds: 2500));
      expect(msEx.isEndpointSwitchable, isTrue);

      // x-should-retry: false 即使 500 也不切换。
      final noRetry = TranslationException.from(DioException(
        requestOptions: req,
        type: DioExceptionType.badResponse,
        response: Response<void>(
          requestOptions: req,
          statusCode: 500,
          headers: Headers.fromMap(<String, List<String>>{
            'x-should-retry': <String>['false'],
          }),
        ),
      ));
      expect(noRetry.isEndpointSwitchable, isFalse);

      // HTTP 409 可切换。
      final conflict = TranslationException.from(DioException(
        requestOptions: req,
        type: DioExceptionType.badResponse,
        response: Response<void>(requestOptions: req, statusCode: 409),
      ));
      expect(conflict.isEndpointSwitchable, isTrue);

      // truncated 不可切换端点。
      const trunc = TranslationException('截断', kind: TranslationKind.truncated);
      expect(trunc.isEndpointSwitchable, isFalse);
    });

    test('AiEndpointRouter 刚触发熔断的端点绝不在同一次 execute 内多打一次', () async {
      const ep = AiEndpointConfig(baseUrl: 'http://cb.local', apiKey: '', model: 'm');
      var calls = 0;
      await expectLater(
        AiEndpointRouter.execute<String>(const <AiEndpointConfig>[ep], (_) async {
          calls++;
          throw DioException(
            requestOptions: RequestOptions(path: 'http://cb.local'),
            type: DioExceptionType.connectionError,
          );
        }),
        throwsA(isA<TranslationException>()),
      );
      expect(calls, 1);
    });
  });

  group('RollingContext Token 预算', () {
    test('超长单段按 token 预算安全截尾，多段不越预算', () {
      final ctx = RollingContext(maxTokens: 30, maxChars: 2000)
        ..add('短原文', '短译文')
        ..add('这是一段非常长的原文' * 10, '这是一段非常长的译文' * 10);
      final rendered = ctx.render();
      expect(rendered, hasLength(1));
      final totalTokens = TranslationTokenBudget.estimateTokens(rendered.single.source) +
          TranslationTokenBudget.estimateTokens(rendered.single.translation);
      expect(totalTokens, lessThanOrEqualTo(32));
    });
  });

  group('术语表升级（reading / gender / 别名保序 / 过滤）', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('nexhub_wenyi_gl');
      Hive.init(tempDir.path);
    });

    tearDown(() async {
      for (final box in <String>[
        GlossaryManager.boxName,
        GlossaryManager.conflictBoxName,
        GlossaryManager.metaBoxName,
      ]) {
        if (Hive.isBoxOpen(box)) await Hive.deleteBoxFromDisk(box);
      }
      try {
        await tempDir.delete(recursive: true);
      } on Object {
        // 临时目录清理失败忽略。
      }
    });

    test('PromptBuilder.glossarySection 渲染类型/性别/仅日文读音', () {
      const entries = <GlossaryEntry>[
        GlossaryEntry(
          id: '1',
          term: '小鳥遊',
          preferred: '小鸟游',
          type: 'person',
          gender: 'female',
          reading: 'たかなし',
        ),
      ];
      final jp = PromptBuilder.glossarySection(
        entries,
        includeJapaneseReading: true,
      );
      expect(jp, contains('小鳥遊→小鸟游（人物，女，读音:たかなし）'));

      final en = PromptBuilder.glossarySection(
        entries,
        includeJapaneseReading: false,
      );
      expect(en, contains('小鳥遊→小鸟游（人物，女）'));
      expect(en, isNot(contains('读音:')));
    });

    test('upsertExtracted 保留已有别名顺序仅末尾追加，补齐缺失 gender/reading', () async {
      final m = GlossaryManager();
      await m.saveEntry(
        'b1',
        '中文',
        const GlossaryEntry(
          id: '1',
          term: '小鳥遊',
          preferred: '小鸟游',
          type: 'person',
          aliases: <String>['タカナシ', '小鳥遊ちゃん'],
        ),
      );
      await m.upsertExtracted(
        'b1',
        '中文',
        const <GlossaryEntry>[
          GlossaryEntry(
            id: '',
            term: '小鳥遊',
            preferred: '小鸟游',
            type: 'person',
            gender: 'female',
            reading: 'たかなし',
            aliases: <String>['タカナシ', 'たかなし'],
          ),
        ],
      );
      final stored = (await m.entriesFor('b1', '中文')).single;
      expect(stored.aliases, <String>['タカナシ', '小鳥遊ちゃん', 'たかなし']);
      expect(stored.gender, 'female');
      expect(stored.reading, 'たかなし');
    });

    test('GlossaryExtractor 过滤非稳定词与英文所有格亲属短语，非日文不收 reading', () {
      final jp = GlossaryExtractor.parseCandidates(<dynamic>[
        <String, dynamic>{
          'term': '小鳥遊',
          'translation': '小鸟游',
          'type': 'person',
          'gender': '女',
          'reading': 'たかなし',
        },
        <String, dynamic>{
          'term': '一時的な噂',
          'translation': '临时传闻',
          'scope': 'temporary',
        },
      ], allowJapaneseReading: true);
      expect(jp, hasLength(1));
      expect(jp.single.gender, 'female');
      expect(jp.single.reading, 'たかなし');

      final en = GlossaryExtractor.parseCandidates(<dynamic>[
        <String, dynamic>{
          'term': 'my elder brother',
          'translation': '我的哥哥',
          'type': 'person',
        },
        <String, dynamic>{
          'term': 'Alice',
          'translation': '爱丽丝',
          'type': 'person',
          'gender': 'female',
          'reading': 'ありす', // 非日文源应丢弃
        },
      ], allowJapaneseReading: false);
      expect(en, hasLength(1));
      expect(en.single.term, 'Alice');
      expect(en.single.reading, isEmpty);
    });

    test('GlossaryMatcher 归一化剥离注音提示', () {
      expect(
        GlossaryMatcher.occursIn('小鳥遊', '小鳥遊〘たかなし〙先輩が来た。'),
        isTrue,
      );
    });
  });

  group('小说主翻译链路升级（前缀缓存 / 纯符号直通 / 注音 / 对齐纠错 / 精译去重 / 标题翻译）', () {
    late Directory tempDir;

    setUp(() async {
      await TranslationFeatureFlags.instance.reload();
      tempDir = await Directory.systemTemp.createTemp('nexhub_wenyi_tr');
      Hive.init(tempDir.path);
    });

    tearDown(() async {
      for (final box in <String>[
        GlossaryManager.boxName,
        GlossaryManager.conflictBoxName,
        GlossaryManager.metaBoxName,
      ]) {
        if (Hive.isBoxOpen(box)) await Hive.deleteBoxFromDisk(box);
      }
      try {
        await tempDir.delete(recursive: true);
      } on Object {
        // 临时目录清理失败忽略。
      }
    });

    test('跨批 system 恒定、user 全书→章前缀逐字节一致，纯符号段不进编号原文', () async {
      final adapter = _ScriptedAdapter((options, data, idx) async {
        final user = (data['messages'] as List).last['content'] as String;
        return _jsonResp(_echoBatch(user));
      });
      final service = NovelTranslationService(
        dio: Dio()..httpClientAdapter = adapter,
        targetLanguage: '中文',
      );
      final result = await service.translateParagraphs(
        const <String>[
          '小鳥遊（たかなし）が来た。',
          '***',
          '先輩は笑った。',
          '12345',
        ],
        batchSize: 2,
        bookOverview: '《测试》概述：校园日常。',
        chapterDigest: '第一章放学后相遇。',
        styleGuide: '轻快口语、第一人称。',
      );
      expect(result, hasLength(4));
      expect(result[1], '***');
      expect(result[3], '12345');
      // 两批请求的 system 完全一致。
      expect(adapter.messageLists, hasLength(2));
      expect(adapter.messageLists[0].first['content'],
          adapter.messageLists[1].first['content']);
      // 第一批 user 中包含注音提示与全书→章稳定前缀，且纯符号 `***` 已直通不送模型。
      final u0 = adapter.messageLists[0].last['content'] as String;
      final u1 = adapter.messageLists[1].last['content'] as String;
      expect(u0, contains('小鳥遊〘たかなし〙が来た。'));
      expect(u0, isNot(contains('***')));
      expect(u1, isNot(contains('12345')));
      // 概述与文风位于章节摘要之前（稳定→动态）。
      expect(u0.indexOf('全书文风观察'), lessThan(u0.indexOf('作品背景')));
      expect(u0.indexOf('作品背景'), lessThan(u0.indexOf('本章前情')));
      // 两批共享「全书文风 + 作品背景 + 本章前情」完全一致的稳定前缀。
      final digestEnd0 = u0.indexOf('本章前情');
      final prefix0 = u0.substring(0, u0.indexOf('\n', digestEnd0));
      final digestEnd1 = u1.indexOf('本章前情');
      final prefix1 = u1.substring(0, u1.indexOf('\n', digestEnd1));
      expect(prefix0, prefix1);
    });

    test('邻段重复译文触发 1 轮对齐纠错重试并恢复正确译文', () async {
      final adapter = _ScriptedAdapter((options, data, idx) async {
        if (idx == 0) {
          return _jsonResp(
            '<<<1>>>\n这是一段完全重复的长译文用来验证邻段重复拦截。\n'
            '<<<2>>>\n这是一段完全重复的长译文用来验证邻段重复拦截。',
          );
        }
        expect((data['messages'] as List), hasLength(4));
        return _jsonResp(
          '<<<1>>>\n这是第一段完全独立的正确译文内容。\n'
          '<<<2>>>\n这是第二段截然不同的正确译文内容。',
        );
      });
      final service = NovelTranslationService(
        dio: Dio()..httpClientAdapter = adapter,
        targetLanguage: '中文',
      );
      final out = await service.translateParagraphs(
        const <String>[
          'First long distinct English paragraph.',
          'Second completely different English paragraph.',
        ],
        batchSize: 2,
      );
      expect(out, <String>[
        '这是第一段完全独立的正确译文内容。',
        '这是第二段截然不同的正确译文内容。',
      ]);
      expect(adapter.requests, hasLength(2));
    });

    test('模型返回错误段数时触发 1 轮带反馈对齐纠错重试并恢复', () async {
      final adapter = _ScriptedAdapter((options, data, idx) async {
        if (idx == 0) {
          // 故意只返回 1 段（期望 2 段）。
          return _jsonResp('<<<1>>>\n只有一段。');
        }
        // 第二次应携带纠错反馈消息（4 轮消息）。
        expect((data['messages'] as List), hasLength(4));
        return _jsonResp('<<<1>>>\n第一段完整译文。\n<<<2>>>\n第二段完整译文。');
      });
      final service = NovelTranslationService(
        dio: Dio()..httpClientAdapter = adapter,
        targetLanguage: '中文',
      );
      final out = await service.translateParagraphs(
        const <String>['First paragraph here.', 'Second paragraph here.'],
        batchSize: 2,
      );
      expect(out, <String>['第一段完整译文。', '第二段完整译文。']);
      expect(adapter.requests, hasLength(2));
    });

    test('finish_reason=length 抛出 TranslationKind.truncated 且不追加反馈重试', () async {
      final adapter = _ScriptedAdapter((options, data, idx) async {
        return _jsonResp(
          '<<<1>>>\n半截译文',
          finishReason: 'length',
        );
      });
      final service = NovelTranslationService(
        dio: Dio()..httpClientAdapter = adapter,
        targetLanguage: '中文',
      );
      await expectLater(
        service.translateParagraphs(
          const <String>['Paragraph one.', 'Paragraph two.'],
          batchSize: 2,
        ),
        throwsA(isA<TranslationException>()
            .having((e) => e.kind, 'kind', TranslationKind.truncated)),
      );
      expect(adapter.requests, hasLength(1));
    });

    test('精译三稿完全相同时去重直接采用，省去合成请求', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'novel_translation_api_base_v1': 'http://test.local',
        'translation_bing_enabled_v1': false,
        'translation_refined_v1': '1',
      });
      final adapter = _ScriptedAdapter((options, data, idx) async {
        final user = (data['messages'] as List).last['content'] as String;
        // 三稿返回完全相同的译文。
        final matches = RegExp(r'<<<\s*(\d+)\s*>>>').allMatches(user).toList();
        final buf = StringBuffer();
        for (var i = 0; i < matches.length; i++) {
          buf.writeln('<<<${i + 1}>>>\n完全一致的译文第${i + 1}段。');
        }
        return _jsonResp(buf.toString());
      });
      final service = NovelTranslationService(
        dio: Dio()..httpClientAdapter = adapter,
        targetLanguage: '中文',
      );
      final out = await service.translateParagraphs(
        const <String>['原文一段。', '原文二段。'],
      );
      expect(out, <String>['完全一致的译文第1段。', '完全一致的译文第2段。']);
      // 仅 3 次草稿请求，0 次合成请求。
      expect(adapter.requests, hasLength(3));
    });

    test('translateTitles 使用专用标题提示词并跳过已是目标语言的标题', () async {
      final adapter = _ScriptedAdapter((options, data, idx) async {
        final system = (data['messages'] as List).first['content'] as String;
        final user = (data['messages'] as List).last['content'] as String;
        expect(system, contains('章节标题'));
        expect(user, isNot(contains('第一章 已是中文')));
        return _jsonResp('<<<1>>>\n尾声');
      });
      final service = NovelTranslationService(
        dio: Dio()..httpClientAdapter = adapter,
        targetLanguage: '中文',
      );
      final titles = await service.translateTitles(
        const <String>['エピローグ', '第一章 已是中文'],
      );
      expect(titles, <String>['尾声', '第一章 已是中文']);
      expect(adapter.requests, hasLength(1));
    });
  });

  group('预扫描多点正文采样、文风分析与 styleGuide 持久化', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('nexhub_wenyi_ps');
      Hive.init(tempDir.path);
    });

    tearDown(() async {
      if (Hive.isBoxOpen(NovelPrescanManager.boxName)) {
        await Hive.deleteBoxFromDisk(NovelPrescanManager.boxName);
      }
      try {
        await tempDir.delete(recursive: true);
      } on Object {
        // 临时目录清理失败忽略。
      }
    });

    test('sampleBodyWindows 均匀分布 5 窗并跳过纯符号，sampleChapterProse 保留完整段落', () {
      final chapters = <({String title, List<String> paragraphs})>[
        for (var c = 1; c <= 10; c++)
          (
            title: '第$c章',
            paragraphs: <String>[
              '***',
              for (var p = 1; p <= 6; p++) '第$c章第$p段正文内容描述场景与人物心理活动。',
            ],
          ),
      ];
      final windows = NovelPrescanService.sampleBodyWindows(chapters);
      expect(windows, hasLength(5));
      expect(windows.first.percent, 10);
      expect(windows.last.percent, 90);
      expect(windows.any((w) => w.excerpt.contains('***')), isFalse);

      final prose = NovelPrescanService.sampleChapterProse(
        <String>[
          '***',
          for (var i = 1; i <= 20; i++) '这是第$i段较长的小说正文描写，用来验证头中尾均衡抽样。',
        ],
        maxChars: 300,
      );
      expect(prose, isNot(contains('***')));
      expect(prose, contains('第1段'));
      expect(prose, contains('第20段'));
    });

    test('analyzeStyle 提示词禁止人物表/命名指令；NovelPrescanData 持久化 styleGuide', () async {
      final adapter = _ScriptedAdapter((options, data, idx) async {
        final sys = (data['messages'] as List).first['content'] as String;
        expect(sys, contains('严禁列出人物表'));
        expect(sys, contains('严禁向译者下达'));
        return _jsonResp('- 叙事克制冷静\n- 对话简洁干脆');
      });
      final service = NovelPrescanService(dio: Dio()..httpClientAdapter = adapter);
      final style = await service.analyzeStyle(
        cfg: const NovelSummaryConfig(
          baseUrl: 'http://test.local',
          apiKey: 'k',
          model: 'm',
        ),
        lang: '中文',
        novelTitle: '测试书',
        windows: const <PrescanStyleWindow>[
          PrescanStyleWindow(percent: 10, chapterTitle: '第一章', excerpt: '正文抽样。'),
        ],
      );
      expect(style, contains('叙事克制冷静'));

      final mgr = NovelPrescanManager();
      final saved = NovelPrescanData(
        novelId: 'b1',
        lang: '中文',
        novelTitle: '测试书',
        chapters: const <NovelPrescanChapterSummary>[
          NovelPrescanChapterSummary(chapterId: 'c1', title: '一', summary: '事件A'),
        ],
        overview: '总述',
        styleGuide: style,
        updatedAt: 1,
      );
      await mgr.save(saved);
      final loaded = await mgr.load('b1', lang: '中文');
      expect(loaded!.styleGuide, style);
      expect(NovelPrescanManager.novelOverview(loaded), contains('总述'));
      expect(NovelPrescanManager.chapterDigest(loaded, 'c1'), '事件A');
      expect(NovelPrescanManager.styleGuideOf(loaded), style);

      final merged = mgr.mergeWithCurrentChapters(
        existing: loaded,
        novelTitle: '测试书',
        currentChapters: const <({String id, String title})>[
          (id: 'c1', title: '一'),
        ],
      );
      expect(merged.styleGuide, isNull);
    });
  });

  group('AI 审校完成回执、自适应二分恢复与修订护栏', () {
    test('完成回执不完整时触发二分拆块恢复，不标 partial', () async {
      const endpoints = <AiEndpointConfig>[
        AiEndpointConfig(baseUrl: 'http://review.local', apiKey: 'k', model: 'm'),
      ];
      final adapter = _ScriptedAdapter((options, data, idx) async {
        final user = (data['messages'] as List).last['content'] as String;
        if (idx == 0) {
          // 4 段块回报不完整（只审了 2 段），触发二分拆成 2+2。
          return _jsonResp(jsonEncode(<String, dynamic>{
            'complete': false,
            'reviewed_segments': 2,
            'issues': <dynamic>[],
          }));
        }
        if (user.contains('段落2\n原文：原2')) {
          // 拆成 2 段后成功，左半发现段落 2 误译。
          return _jsonResp(jsonEncode(<String, dynamic>{
            'complete': true,
            'reviewed_segments': 2,
            'issues': <Map<String, dynamic>>[
              <String, dynamic>{
                'index': 2,
                'type': 'mistranslation',
                'detail': '语义反了',
                'suggestion': '改回原意',
                'revision': '修正后的第二段。',
              },
            ],
          }));
        }
        return _jsonResp(jsonEncode(<String, dynamic>{
          'complete': true,
          'reviewed_segments': 2,
          'issues': <dynamic>[],
        }));
      });

      final service = NovelAiReviewService(dio: Dio()..httpClientAdapter = adapter);
      final outcome = await service.reviewChapters(
        chapters: const <NovelChapterTranslation>[
          NovelChapterTranslation(
            novelId: 'n1',
            chapterId: 'c1',
            chapterTitle: '第一章',
            lang: '中文',
            translations: <String>['译1', '译2', '译3', '译4'],
            sources: <String>['原1', '原2', '原3', '原4'],
            updatedAt: 1,
          ),
        ],
        lang: '中文',
        endpoints: endpoints,
      );
      expect(outcome.partial, isFalse);
      expect(outcome.findings, hasLength(1));
      expect(outcome.findings.single.paragraphIndex, 1);
      expect(adapter.requests, hasLength(3)); // 1 次整块 + 2 次二分块。
      // 跨块 system 恒定。
      expect(adapter.messageLists[1].first['content'],
          adapter.messageLists[2].first['content']);
    });

    test('NovelAiReviewFixer 拦截无改动修订与丢失成对引号的修订', () {
      expect(
        NovelAiReviewFixer.isSafeRevision(before: '原译', revision: '原译'),
        isFalse,
      );
      expect(
        NovelAiReviewFixer.isSafeRevision(
          before: '「你来了。」她说道。',
          revision: '你来了，她说。',
        ),
        isFalse,
      );
      expect(
        NovelAiReviewFixer.isSafeRevision(
          before: '「你来了。」她说道。',
          revision: '「你终于来了。」她轻声说道。',
        ),
        isTrue,
      );
    });

    test('NovelReviewService 词边界匹配防误伤，且能检出邻段重复译文', () {
      final findings = NovelReviewService.review(
        chapters: const <NovelChapterTranslation>[
          NovelChapterTranslation(
            novelId: 'n1',
            chapterId: 'c1',
            chapterTitle: 'ch1',
            lang: '中文',
            translations: <String>[
              '安娜走進了房間並看到了一把長劍。',
              '这是一段非常长且完全重复的错误译文用来测试邻段重复检测。',
              '这是一段非常长且完全重复的错误译文用来测试邻段重复检测。',
            ],
            sources: <String>[
              'Anna walked into the room.',
              'First completely different English sentence.',
              'Second totally unrelated English sentence.',
            ],
            updatedAt: 1,
          ),
        ],
        lang: '中文',
        glossary: const <GlossaryEntry>[
          GlossaryEntry(id: '1', term: 'Ann', preferred: '安'),
        ],
      );
      // `Ann` 不应误命中 `Anna`；第 2 段（0 基）应命中邻段重复告警。
      expect(findings.where((f) => f.type == ReviewFindingType.glossary), isEmpty);
      expect(
        findings.any((f) =>
            f.type == ReviewFindingType.literal &&
            f.paragraphIndex == 2 &&
            f.detail.contains('重复')),
        isTrue,
      );
    });
  });

  group('多语言导出兜底 listAllForNovel', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('nexhub_wenyi_exp');
      Hive.init(tempDir.path);
    });

    tearDown(() async {
      if (Hive.isBoxOpen(NovelTranslationManager.boxName)) {
        await Hive.deleteBoxFromDisk(NovelTranslationManager.boxName);
      }
      try {
        await tempDir.delete(recursive: true);
      } on Object {
        // 临时目录清理失败忽略。
      }
    });

    test('按中文缓存也能经 listAllForNovel 读出，不再因默认 zh 键漏空', () async {
      final mgr = NovelTranslationManager();
      await mgr.save(const NovelChapterTranslation(
        novelId: 'n1',
        chapterId: 'c1',
        chapterTitle: '第一章',
        lang: '中文',
        translations: <String>['译文一'],
        updatedAt: 100,
      ));
      expect(await mgr.listForNovel('n1'), isEmpty); // 默认 lang='zh' 查不到。
      final all = await mgr.listAllForNovel('n1');
      expect(all, hasLength(1));
      expect(all.single.translations, <String>['译文一']);
    });
  });
}
