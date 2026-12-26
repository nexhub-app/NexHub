/// AI 端点失败路由（多提供商与失败路由）。
///
/// 每个翻译功能支持「主 + 备用」端点列表；请求按序尝试，仅在
/// **连接失败 / 超时 / 429 限流 / 额度不足 / 5xx 服务端错误** 等可恢复
/// 错误上落到下一端点（[TranslationException.isEndpointSwitchable] 判定），
/// 认证失败、拒答、解析失败等不切换。
///
/// **会话内健康度**：某端点连续 2 次失败后停用 5 分钟（内存记忆，
/// 不跨进程），路由直接跳过被熔断的端点；切换记录入 [AppLog]。
library;

import 'package:meta/meta.dart' show visibleForTesting;

import '../../../core/utils/app_log.dart';
import 'translation_exception.dart';
import 'vision_translation_client.dart' show AiEndpointConfig;

/// 端点路由器（无状态实例即可；健康度为类级会话记忆）。
abstract final class AiEndpointRouter {
  /// 连续失败次数达到该值后熔断端点 5 分钟。
  static const int _kFailuresToTrip = 2;
  static const Duration _kCooldown = Duration(minutes: 5);

  /// 会话内健康度记忆：端点标识 → (连续失败次数, 熔断截止时间)。
  static final Map<String, (int, DateTime)> _health =
      <String, (int, DateTime)>{};

  /// 清空健康度记忆（测试用；生产路由跨请求保持会话记忆）。
  @visibleForTesting
  static void resetHealth() => _health.clear();

  static String _identity(AiEndpointConfig cfg) =>
      '${cfg.baseUrl.trim()}|${cfg.model.trim()}';

  static bool _isCoolingDown(AiEndpointConfig cfg) {
    final state = _health[_identity(cfg)];
    if (state == null) return false;
    return state.$1 >= _kFailuresToTrip &&
        DateTime.now().isBefore(state.$2);
  }

  static void _recordFailure(AiEndpointConfig cfg) {
    final key = _identity(cfg);
    final state = _health[key] ?? (0, DateTime.fromMillisecondsSinceEpoch(0));
    _health[key] = (
      state.$1 + 1,
      state.$1 + 1 >= _kFailuresToTrip
          ? DateTime.now().add(_kCooldown)
          : state.$2
    );
  }

  static void _recordSuccess(AiEndpointConfig cfg) {
    _health.remove(_identity(cfg));
  }

  /// 按端点顺序执行 [task]：
  /// - 跳过未配置（baseUrl 为空）与熔断中的端点；
  /// - 仅 [TranslationException.isEndpointSwitchable] 为 true 的错误切换；
  /// - 全部失败时抛最后一次异常（调用方按现状展示）；
  /// - 仅当某端点因熔断被跳过（本轮尚未实际尝试过）时，才在末尾强制兜底
  ///   尝试一次，绝不对本轮刚刚失败并触发熔断的端点立刻多打一次。
  static Future<T> execute<T>(
    List<AiEndpointConfig> endpoints,
    Future<T> Function(AiEndpointConfig config) task,
  ) async {
    if (endpoints.isEmpty) {
      throw const TranslationException('未配置云端 AI 接口');
    }
    Object? lastError;
    var switched = false;
    final triedIdentities = <String>{};
    AiEndpointConfig? skippedCooling;
    for (final cfg in endpoints) {
      if (!cfg.isConfigured) continue;
      if (_isCoolingDown(cfg)) {
        skippedCooling ??= cfg;
        AppLog.instance
            .w('[路由] 端点熔断中，跳过: ${cfg.baseUrl} (${cfg.model})');
        continue;
      }
      triedIdentities.add(_identity(cfg));
      try {
        final result = await task(cfg);
        _recordSuccess(cfg);
        if (switched) {
          AppLog.instance.w('[路由] 已切换到备用端点成功: ${cfg.baseUrl}');
        }
        return result;
      } on Object catch (e) {
        lastError = e;
        final error = TranslationException.from(e);
        _recordFailure(cfg);
        final switchable = error.isEndpointSwitchable;
        AppLog.instance.w('[路由] 端点失败（${error.kind}，可切换=$switchable）: '
            '${cfg.baseUrl}${error.retryAfter == null ? '' : '（建议 ${error.retryAfter!.inSeconds}s 后重试）'}');
        if (!switchable) rethrow;
        switched = true;
      }
    }
    // 若所有配置端点均因处于熔断期而被跳过（未在本轮尝试过），仍兜底尝试一次，
    // 避免冷却期内完全无服务；本轮刚刚失败并触发熔断的端点不再重复补打。
    if (skippedCooling != null &&
        !triedIdentities.contains(_identity(skippedCooling))) {
      AppLog.instance.w('[路由] 冷却期内强制尝试端点: ${skippedCooling.baseUrl}');
      try {
        return await task(skippedCooling);
      } on Object catch (e) {
        lastError = e;
      }
    }
    if (lastError is TranslationException) throw lastError;
    throw TranslationException.from(lastError ?? Exception('无可用端点'));
  }
}
