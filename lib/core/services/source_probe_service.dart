/// 源可用性检测：对单个源发起一次真实搜索请求，按结果判定该源「可用 /
/// 可达但无结果 / 不可用」。
///
/// 判定口径刻意区分「空结果」与「失败」：
/// - 空结果 = 网络与解析链路都跑通了，只是这个关键词在源站没有命中
///   （规则可能变了，也可能只是词不合适）→ 黄色提示，不算坏源；
/// - 失败 = 请求或解析抛错（域名不通、超时、反爬验证、规则报错）→ 红色，
///   这类源基本等于不可用。
///
/// 只做检测、不改任何源状态：是否禁用/删除由用户决定。
library;

import 'dart:async';

import '../models/media_item.dart';
import '../models/plugin_config.dart';
import '../scraper/media_api_service.dart';
import '../scraper/verification_navigator.dart';
import '../utils/app_log.dart';
import '../utils/concurrency_limiter.dart';

/// 检测结论。
enum SourceProbeStatus {
  /// 请求成功且返回了结果。
  ok,

  /// 请求成功但没解析出结果。
  empty,

  /// 请求或解析抛错。
  failed,
}

/// 单源检测结果。
class SourceProbeResult {
  const SourceProbeResult({
    required this.status,
    required this.latencyMs,
    required this.checkedAt,
    this.message,
    this.sampleCount = 0,
  });

  final SourceProbeStatus status;

  /// 单次搜索耗时（毫秒）；超时为探测上限值。
  final int latencyMs;

  /// 检测时刻。
  final DateTime checkedAt;

  /// 失败原因 / 附加说明（已截断，供 UI 直接展示）。
  final String? message;

  /// 返回的条目数（仅 [SourceProbeStatus.ok] 有意义）。
  final int sampleCount;

  bool get isOk => status == SourceProbeStatus.ok;

  bool get isFailed => status == SourceProbeStatus.failed;

  String get statusKey => switch (status) {
        SourceProbeStatus.ok => 'ok',
        SourceProbeStatus.empty => 'empty',
        SourceProbeStatus.failed => 'failed',
      };

  Map<String, dynamic> toJson() => <String, dynamic>{
        's': statusKey,
        if (message != null) 'm': message,
        'ms': latencyMs,
        'n': sampleCount,
        'at': checkedAt.millisecondsSinceEpoch,
      };

  static SourceProbeResult? fromJson(Map<String, dynamic> json) {
    final String raw = (json['s'] ?? '').toString();
    final SourceProbeStatus status;
    switch (raw) {
      case 'ok':
        status = SourceProbeStatus.ok;
        break;
      case 'empty':
        status = SourceProbeStatus.empty;
        break;
      case 'failed':
        status = SourceProbeStatus.failed;
        break;
      default:
        return null;
    }
    final int at = (json['at'] as num?)?.toInt() ?? 0;
    return SourceProbeResult(
      status: status,
      latencyMs: (json['ms'] as num?)?.toInt() ?? -1,
      checkedAt: DateTime.fromMillisecondsSinceEpoch(at),
      message: json['m']?.toString(),
      sampleCount: (json['n'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 批量检测汇总。
class SourceProbeSummary {
  int ok = 0;
  int empty = 0;
  int failed = 0;

  int get total => ok + empty + failed;

  void add(SourceProbeResult result) {
    switch (result.status) {
      case SourceProbeStatus.ok:
        ok++;
        break;
      case SourceProbeStatus.empty:
        empty++;
        break;
      case SourceProbeStatus.failed:
        failed++;
        break;
    }
  }
}

/// 检测器：只依赖 [MediaApiService]（与搜索页同一条解析链路，检测结论与
/// 真实搜索行为一致）。
class SourceProbeService {
  SourceProbeService(this._api);

  final MediaApiService _api;

  /// 检测关键词。取中文高频词，绝大多数源站都能搜到同名条目；
  /// 只用于判断链路是否走得通，不追求命中指定作品。
  static const String defaultKeyword = '我的';

  /// 单源检测上限。搜索本身有多段重试，给足时间避免把慢源误判成坏源。
  static const Duration probeTimeout = Duration(seconds: 25);

  /// 批量检测并发上限：设为 4，兼顾速度与源站压力（源多了再快也意义不大，
  /// 反而容易触发源站限流，把正常源一起测成失败）。
  static const int defaultConcurrency = 4;

  Future<SourceProbeResult> probe(
    PluginConfig source, {
    String keyword = defaultKeyword,
  }) async {
    final Stopwatch sw = Stopwatch()..start();
    try {
      final List<MediaItem> items = await _api
          .fetchApiResults(
            source,
            'search',
            vars: <String, String>{'keyword': keyword, 'page': '1'},
          )
          .timeout(probeTimeout);
      sw.stop();
      final int ms = sw.elapsedMilliseconds;
      if (items.isEmpty) {
        return SourceProbeResult(
          status: SourceProbeStatus.empty,
          latencyMs: ms,
          checkedAt: DateTime.now(),
        );
      }
      // 源声明了搜索校验关键字（`ruleSearch.checkKeyWord`）时，返回结果里必须
      // 至少有一条命中它：搜索结果全是无关条目说明规则取错了字段（或被源站
      // 换成了占位结果），这类源在真实搜索里同样不可信，按失败上报。
      final String? checkKeyWord = _checkKeyWordOf(source);
      if (checkKeyWord != null &&
          !_matchesCheckKeyWord(items, checkKeyWord)) {
        return SourceProbeResult(
          status: SourceProbeStatus.failed,
          latencyMs: ms,
          checkedAt: DateTime.now(),
          message: 'checkKeyWord: $checkKeyWord',
          sampleCount: items.length,
        );
      }
      return SourceProbeResult(
        status: SourceProbeStatus.ok,
        latencyMs: ms,
        checkedAt: DateTime.now(),
        sampleCount: items.length,
      );
    } on TimeoutException {
      sw.stop();
      AppLog.instance.w('[Probe] ${source.name} 超时（${probeTimeout.inSeconds}s）');
      return SourceProbeResult(
        status: SourceProbeStatus.failed,
        latencyMs: probeTimeout.inMilliseconds,
        checkedAt: DateTime.now(),
        message: 'timeout',
      );
    } catch (e) {
      sw.stop();
      // 验证码/登录拦截单列一类：源可能只是需要先在源站验证，不是真坏。
      final String message = VerificationNavigator.isVerificationError(e)
          ? 'verification'
          : _briefError(e);
      AppLog.instance.w('[Probe] ${source.name} 失败：$message');
      return SourceProbeResult(
        status: SourceProbeStatus.failed,
        latencyMs: sw.elapsedMilliseconds,
        checkedAt: DateTime.now(),
        message: message,
      );
    }
  }

  /// 源声明的搜索校验关键字（`ruleSearch.checkKeyWord`，书源 JSON 原文）。
  ///
  /// 直接读 selectors 里的原始声明，不经 feature 层模型，避免 core 反向依赖；
  /// 规则脚本形态（`@js:` / `<js>`）不在此求值（检测链路没有书源求值上下文），
  /// 视为未声明。
  String? _checkKeyWordOf(PluginConfig source) {
    final Object? xiaoshuo = source.selectors?['xiaoshuo'];
    if (xiaoshuo is! Map) return null;
    final Object? ruleSearch = xiaoshuo['ruleSearch'];
    if (ruleSearch is! Map) return null;
    final Object? raw = ruleSearch['checkKeyWord'];
    if (raw == null) return null;
    final String text = raw.toString().trim();
    if (text.isEmpty) return null;
    if (text.startsWith('@js:') || text.startsWith('<js>')) return null;
    return text;
  }

  /// 返回结果里是否至少有一条命中校验关键字（书名或作者包含即算命中，
  /// 忽略大小写）。
  bool _matchesCheckKeyWord(List<MediaItem> items, String keyword) {
    final String kw = keyword.toLowerCase();
    for (final MediaItem item in items) {
      if (item.title.toLowerCase().contains(kw)) return true;
      final String author = (item.author ?? '').toLowerCase();
      if (author.isNotEmpty && author.contains(kw)) return true;
    }
    return false;
  }

  /// 批量检测。[onResult] 逐源回调（先到达先回调）。
  ///
  /// [cancellation] 取消后：**已在跑的探测立即作废**（结果丢弃、不阻塞队列），
  /// 未开始的任务直接跳过。旧实现只在任务开始前查停止标志，点「停止」要等
  /// 当前并发批次（最多 4 个 × 25s 超时）自然结束，表现为点了没反应。
  Future<SourceProbeSummary> probeAll(
    List<PluginConfig> sources, {
    int concurrency = defaultConcurrency,
    String keyword = defaultKeyword,
    void Function(PluginConfig source, SourceProbeResult result)? onResult,
    void Function(int done, int total)? onProgress,
    SourceProbeCancellation? cancellation,
  }) async {
    final SourceProbeSummary summary = SourceProbeSummary();
    if (sources.isEmpty) return summary;
    final ConcurrencyLimiter limiter = ConcurrencyLimiter(concurrency);
    int done = 0;
    await Future.wait(<Future<void>>[
      for (final PluginConfig source in sources)
        limiter.run<void>(() async {
          if (cancellation?.isCancelled ?? false) return;
          final SourceProbeResult? result = await _probeOrCancelled(
            source,
            keyword: keyword,
            cancellation: cancellation,
          );
          // null = 已被取消：不进汇总、不推进进度。
          if (result == null) return;
          summary.add(result);
          try {
            onResult?.call(source, result);
          } catch (e) {
            AppLog.instance.w('[Probe] 结果回调异常：$e');
          }
          done++;
          try {
            onProgress?.call(done, sources.length);
          } catch (_) {}
        }),
    ]);
    AppLog.instance.i(
      '[Probe] 批量检测完成：可用 ${summary.ok} / 空结果 ${summary.empty} / '
      '失败 ${summary.failed}（完成 $done / ${sources.length}）',
    );
    return summary;
  }

  /// 让一次探测可被取消：与取消信号赛跑，取消先到则立即返回 null。
  ///
  /// 底层请求无法真正 abort（HTTP 客户端不支持），这里只保证**界面立刻停**
  /// 且结果作废；探测自身的异常在 race 里被消费，不会变成未处理错误。
  Future<SourceProbeResult?> _probeOrCancelled(
    PluginConfig source, {
    required String keyword,
    SourceProbeCancellation? cancellation,
  }) {
    final Future<SourceProbeResult> probeFuture =
        probe(source, keyword: keyword);
    if (cancellation == null) return probeFuture;
    final Completer<SourceProbeResult?> completer =
        Completer<SourceProbeResult?>();
    probeFuture.then<void>(
      (SourceProbeResult result) {
        if (!completer.isCompleted) completer.complete(result);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );
    cancellation.signal.then((_) {
      if (!completer.isCompleted) completer.complete(null);
    });
    return completer.future;
  }
}

/// 批量检测的取消句柄。
///
/// 一次运行一个实例：`cancel()` 后所有在跑/待跑的探测立即作废。
class SourceProbeCancellation {
  final Completer<void> _completer = Completer<void>();

  /// 取消信号（完成即表示已取消）。
  Future<void> get signal => _completer.future;

  bool get isCancelled => _completer.isCompleted;

  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }
}

/// 异常摘要：去掉换行、截断，直接可用于界面展示。
String _briefError(Object error) {
  final String text = error.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.length <= 120) return text;
  return '${text.substring(0, 120)}…';
}
