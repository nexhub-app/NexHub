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

  /// 批量检测。[onResult] 逐源回调（先到达先回调），[shouldStop] 返回 true
  /// 时不再启动新任务（已在跑的让其自然结束）。
  Future<SourceProbeSummary> probeAll(
    List<PluginConfig> sources, {
    int concurrency = defaultConcurrency,
    String keyword = defaultKeyword,
    void Function(PluginConfig source, SourceProbeResult result)? onResult,
    void Function(int done, int total)? onProgress,
    bool Function()? shouldStop,
  }) async {
    final SourceProbeSummary summary = SourceProbeSummary();
    if (sources.isEmpty) return summary;
    final ConcurrencyLimiter limiter = ConcurrencyLimiter(concurrency);
    int done = 0;
    await Future.wait(<Future<void>>[
      for (final PluginConfig source in sources)
        limiter.run<void>(() async {
          if (shouldStop?.call() ?? false) return;
          final SourceProbeResult result = await probe(source, keyword: keyword);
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
      '失败 ${summary.failed}（共 ${sources.length}）',
    );
    return summary;
  }
}

/// 异常摘要：去掉换行、截断，直接可用于界面展示。
String _briefError(Object error) {
  final String text = error.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.length <= 120) return text;
  return '${text.substring(0, 120)}…';
}
