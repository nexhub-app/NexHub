/// 翻译链路统一异常：message 为用户可读文案（错误归一化）。
///
/// 三个翻译模块（小说段落 / 漫画页 / 视频字幕）的 catch 处统一经
/// [TranslationException.from] 归一化——底层 DioException / Timeout 的
/// 原始报文不再直接上屏，而是按「连接 / 超时 / 限流 / 额度 / 认证 /
/// 服务端 / 拒答 / 返回格式」分类；原始细节由调用方写入 [AppLog]。
///
/// [TranslationKind] 同时驱动端点路由：[isEndpointSwitchable] 为 true
/// 的错误才值得切到备用端点；认证失败与拒答等切端点通常无益。
library;

import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:dio/dio.dart';

/// 翻译链路异常。
class TranslationException implements Exception {
  const TranslationException(
    this.message, {
    this.kind = TranslationKind.other,
    this.retryAfter,
    this.shouldRetryOverride,
  });

  /// 用户可读文案。
  final String message;

  /// 错误类别（失败路由：仅 connection/timeout/rateLimit/quota/server 切换）。
  final TranslationKind kind;

  /// 服务端建议的重试等待时间（来自 `Retry-After` / `retry-after-ms`，封顶 30s）。
  final Duration? retryAfter;

  /// 服务端通过 `x-should-retry` 响应头显式指定的重试/切换建议（null 表示未提供）。
  final bool? shouldRetryOverride;

  /// 是否值得切换到备用端点重试。
  bool get isEndpointSwitchable {
    if (shouldRetryOverride != null) return shouldRetryOverride!;
    return switch (kind) {
      TranslationKind.connection ||
      TranslationKind.timeout ||
      TranslationKind.rateLimit ||
      TranslationKind.quota ||
      TranslationKind.server =>
        true,
      _ => false,
    };
  }

  @override
  String toString() => message;

  /// 把底层异常归一化为可读文案。
  factory TranslationException.from(Object e) {
    if (e is TranslationException) return e;
    if (e is DioException) return _fromDio(e);
    final s = e.toString();
    final lower = s.toLowerCase();
    if (s.contains('Connection') ||
        s.contains('SocketException') ||
        s.contains('Failed host lookup') ||
        lower.contains('connection refused') ||
        lower.contains('network is unreachable')) {
      return const TranslationException(
        '网络连接失败，请检查网络后重试',
        kind: TranslationKind.connection,
      );
    }
    if (_looksQuota(lower)) {
      return const TranslationException(
        '接口额度不足或已欠费，请检查账户余额',
        kind: TranslationKind.quota,
      );
    }
    if (_looksAuth(lower)) {
      return const TranslationException(
        '接口认证失败，请检查 API Key 与接口地址',
        kind: TranslationKind.auth,
      );
    }
    if (s.contains('429') ||
        lower.contains('rate limit') ||
        lower.contains('too many requests')) {
      return const TranslationException(
        '请求过于频繁，请稍后重试',
        kind: TranslationKind.rateLimit,
      );
    }
    if (s.contains('timeout') ||
        s.contains('TimedOut') ||
        s.contains('TimeoutException')) {
      return const TranslationException(
        '请求超时，请稍后重试',
        kind: TranslationKind.timeout,
      );
    }
    if (_looksRefusal(lower)) {
      return const TranslationException(
        '模型拒绝翻译该内容',
        kind: TranslationKind.refusal,
      );
    }
    if (lower.contains('truncated') ||
        lower.contains('finish_reason') ||
        s.contains('输出被截断')) {
      return const TranslationException(
        '模型输出被截断，请缩小分块后重试',
        kind: TranslationKind.truncated,
      );
    }
    if (_looksInvalidResponse(s, lower)) {
      return const TranslationException(
        '模型返回内容无法解析',
        kind: TranslationKind.invalidResponse,
      );
    }
    // 摘要截断：原始报文可能极长（HTML 错误页等）。
    final brief = s.length > 160 ? '${s.substring(0, 160)}…' : s;
    return TranslationException('翻译失败：$brief');
  }

  static TranslationException _fromDio(DioException e) {
    final status = e.response?.statusCode;
    final headers = e.response?.headers;
    final body = _bodyMessage(e.response?.data);
    final lowerBody = body.toLowerCase();
    final retryAfter = _parseRetryAfterHeaders(
      retryAfterMs: headers?.value('retry-after-ms'),
      retryAfter: headers?.value('retry-after'),
    );
    final shouldRetry = _parseShouldRetry(headers?.value('x-should-retry'));

    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return TranslationException(
          '请求超时，请稍后重试',
          kind: TranslationKind.timeout,
          retryAfter: retryAfter,
          shouldRetryOverride: shouldRetry,
        );
      case DioExceptionType.connectionError:
        return TranslationException(
          '网络连接失败，请检查网络后重试',
          kind: TranslationKind.connection,
          retryAfter: retryAfter,
          shouldRetryOverride: shouldRetry,
        );
      case DioExceptionType.badCertificate:
        return const TranslationException(
          '接口证书校验失败，请检查网络环境',
          kind: TranslationKind.connection,
          shouldRetryOverride: false,
        );
      case DioExceptionType.cancel:
        return const TranslationException('翻译请求已取消');
      case DioExceptionType.badResponse:
      case DioExceptionType.unknown:
        break;
    }

    if (status != null) {
      if (status == 401 || status == 403) {
        return const TranslationException(
          '接口认证失败，请检查 API Key 与接口地址',
          kind: TranslationKind.auth,
        );
      }
      if (status == 402 || _looksQuota(lowerBody)) {
        return TranslationException(
          '接口额度不足或已欠费，请检查账户余额',
          kind: TranslationKind.quota,
          retryAfter: retryAfter,
          shouldRetryOverride: shouldRetry,
        );
      }
      if (status == 429 || status == 425) {
        return TranslationException(
          '请求过于频繁，请稍后重试',
          kind: TranslationKind.rateLimit,
          retryAfter: retryAfter,
          shouldRetryOverride: shouldRetry,
        );
      }
      if (status == 408) {
        return TranslationException(
          '请求超时，请稍后重试',
          kind: TranslationKind.timeout,
          retryAfter: retryAfter,
          shouldRetryOverride: shouldRetry,
        );
      }
      if (status == 409) {
        return TranslationException(
          '接口服务暂时冲突，请稍后重试',
          kind: TranslationKind.server,
          retryAfter: retryAfter,
          shouldRetryOverride: shouldRetry,
        );
      }
      // 5xx 优先按服务端错误处理：错误页里出现 authentication 等字样
      // 不应把可切换的故障误判为不可切换的认证失败。
      if (status >= 500) {
        return TranslationException(
          '接口服务端错误，请稍后重试',
          kind: TranslationKind.server,
          retryAfter: retryAfter,
          shouldRetryOverride: shouldRetry,
        );
      }
      if (_looksAuth(lowerBody)) {
        return const TranslationException(
          '接口认证失败，请检查 API Key 与接口地址',
          kind: TranslationKind.auth,
        );
      }
      if (_looksRefusal(lowerBody)) {
        return const TranslationException(
          '模型拒绝翻译该内容',
          kind: TranslationKind.refusal,
        );
      }
      final detail = body.isEmpty ? '' : '：$body';
      return TranslationException(
        '接口返回错误（HTTP $status）$detail',
        kind: TranslationKind.other,
        shouldRetryOverride: shouldRetry,
      );
    }

    if (_looksQuota(lowerBody)) {
      return TranslationException(
        '接口额度不足或已欠费，请检查账户余额',
        kind: TranslationKind.quota,
        retryAfter: retryAfter,
        shouldRetryOverride: shouldRetry,
      );
    }
    if (_looksRefusal(lowerBody)) {
      return const TranslationException(
        '模型拒绝翻译该内容',
        kind: TranslationKind.refusal,
      );
    }
    final raw = e.error?.toString() ?? e.toString();
    final lower = raw.toLowerCase();
    if (raw.contains('Connection') ||
        raw.contains('SocketException') ||
        raw.contains('Failed host lookup') ||
        lower.contains('connection refused')) {
      return const TranslationException(
        '网络连接失败，请检查网络后重试',
        kind: TranslationKind.connection,
      );
    }
    if (raw.contains('timeout') ||
        raw.contains('TimedOut') ||
        raw.contains('TimeoutException')) {
      return const TranslationException(
        '请求超时，请稍后重试',
        kind: TranslationKind.timeout,
      );
    }
    final brief = body.isNotEmpty
        ? body
        : (raw.length > 160 ? '${raw.substring(0, 160)}…' : raw);
    return TranslationException('翻译失败：$brief');
  }

  static String _bodyMessage(dynamic data) {
    if (data == null) return '';
    if (data is Map) {
      final error = data['error'];
      if (error is Map) {
        final msg = error['message'] ?? error['code'] ?? error['type'];
        if (msg != null) return _truncate(msg.toString());
      }
      final msg = data['message'];
      if (msg != null) return _truncate(msg.toString());
      try {
        return _truncate(jsonEncode(data));
      } on Object {
        return _truncate(data.toString());
      }
    }
    if (data is String) return _truncate(data);
    return _truncate(data.toString());
  }

  static String _truncate(String s) {
    final t = s.trim();
    return t.length > 160 ? '${t.substring(0, 160)}…' : t;
  }

  static bool? _parseShouldRetry(String? raw) {
    final v = raw?.trim().toLowerCase();
    if (v == 'true') return true;
    if (v == 'false') return false;
    return null;
  }

  /// 解析 `retry-after-ms` 或 `Retry-After`（秒数 / HTTP-date），等待上限 30 秒。
  static Duration? _parseRetryAfterHeaders({
    String? retryAfterMs,
    String? retryAfter,
  }) {
    final msRaw = retryAfterMs?.trim();
    if (msRaw != null && msRaw.isNotEmpty) {
      final ms = double.tryParse(msRaw);
      if (ms != null && ms >= 0) {
        return Duration(milliseconds: ms.clamp(0, 30000).round());
      }
    }
    final raw = retryAfter?.trim();
    if (raw == null || raw.isEmpty) return null;
    final seconds = double.tryParse(raw);
    if (seconds != null) {
      if (seconds <= 0) return Duration.zero;
      return Duration(milliseconds: (seconds.clamp(1, 30) * 1000).round());
    }
    try {
      // 兼容标准 HTTP-date（RFC 1123 / GMT）。
      final normalized = raw.endsWith('GMT') && !raw.contains(',')
          ? raw
          : raw.replaceFirst('GMT', 'GMT');
      final parsed = HttpDate.parse(normalized);
      final diff = parsed.difference(DateTime.now().toUtc());
      if (diff.isNegative) return Duration.zero;
      return Duration(
        milliseconds: diff.inMilliseconds.clamp(0, 30000),
      );
    } on Object {
      return null;
    }
  }

  static bool _looksQuota(String lower) =>
      lower.contains('insufficient_quota') ||
      lower.contains('quota') ||
      lower.contains('billing') ||
      lower.contains('余额') ||
      lower.contains('欠费');

  static bool _looksAuth(String lower) =>
      lower.contains('invalid api key') ||
      lower.contains('incorrect api key') ||
      lower.contains('unauthorized') ||
      lower.contains('authentication') ||
      lower.contains('invalid_api_key');

  static bool _looksRefusal(String lower) =>
      lower.contains('content_policy') ||
      lower.contains('content policy') ||
      lower.contains('content_filter') ||
      lower.contains('safety') ||
      lower.contains('refus');

  static bool _looksInvalidResponse(String raw, String lower) =>
      raw.contains('返回内容为空') ||
      raw.contains('返回格式异常') ||
      raw.contains('格式应为') ||
      lower.contains('invalid json') ||
      lower.contains('parse error') ||
      lower.contains('empty response');
}

/// 错误类别。
enum TranslationKind {
  connection,
  timeout,
  rateLimit,
  quota,
  auth,
  server,
  refusal,
  truncated,
  invalidResponse,
  other,
}
