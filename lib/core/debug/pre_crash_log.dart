/// 崩溃前运行日志的持续落盘镜像。
///
/// 「崩溃日志」只在 Dart 层异常被捕获时才有内容；原生代码崩溃（mpv / WebView /
/// 平台通道）、OOM 或被系统强杀时进程直接结束，异常处理器来不及执行。为了让
/// 这类闪退也留下现场，[AppLog] 在追加日志的同时把最近若干条镜像写入
/// `pre_crash_log.txt`（环形 64KB，节流写盘）。
///
/// 会话内第一次写入前，会把上一次运行留下的镜像归档为
/// `pre_crash_log.prev.txt`；「设置 → 高级 → 崩溃日志」页会把它附在正文末尾，
/// 用户重启应用后仍能看到闪退前一刻的运行日志。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 崩溃前日志镜像（静态工具类，无实例）。
class PreCrashLog {
  PreCrashLog._();

  /// 本次运行镜像文件名（应用支持目录下）。
  static const String fileName = 'pre_crash_log.txt';

  /// 上次运行归档文件名。
  static const String previousFileName = 'pre_crash_log.prev.txt';

  /// 镜像文件字节上限：超出后只保留末尾部分（环形）。
  static const int maxBytes = 64 * 1024;

  /// 单次写入最多保留的日志行数（AppLog 传快照，这里再兜底裁剪）。
  static const int maxLines = 400;

  /// 节流：至少新增 [minNewEntries] 条或间隔 [minInterval] 才写盘，
  /// 避免详细日志开启时高频 I/O（400 行 × 5s 对闪存的压力可忽略）。
  /// 崩溃记录时会无视节流立即刷一次，所以这里的间隔只影响
  /// 「原生崩溃 / 进程被杀」场景里最后几秒日志的完整度。
  // 卡死（进程被杀）时最后不足 [minNewEntries] 条或不满 [minInterval] 的
  // 日志会丢失；面包屑调查需要尽量完整的现场，这里压到 8 条/2 秒
  // （400 行小文件、只在有新增日志时触发，写入开销可忽略）。
  static const int minNewEntries = 8;
  static const Duration minInterval = Duration(seconds: 2);

  static Directory? _cachedDir;
  static Future<void>? _sessionInit;
  static Future<void> _chain = Future<void>.value();
  static DateTime? _lastWriteAt;
  static int _lastTotal = -1;

  /// 是否达到写盘节流门槛：[totalAdded] 为 AppLog 自启动以来的累计条数。
  static bool shouldWrite(int totalAdded) {
    final DateTime? last = _lastWriteAt;
    if (last == null) return true;
    if (totalAdded - _lastTotal >= minNewEntries) return true;
    return DateTime.now().difference(last) >= minInterval;
  }

  /// 日志新增后调用：按节流策略把最近快照写入镜像文件。
  ///
  /// [force] 为 true 时无视节流（崩溃记录 / 清空后重建等场景）。
  static void noteSnapshot(
    List<String> lines, {
    required int totalAdded,
    bool force = false,
  }) {
    if (lines.isEmpty) return;
    final DateTime now = DateTime.now();
    if (!force && _lastWriteAt != null) {
      final int newEntries = totalAdded - _lastTotal;
      final Duration elapsed = now.difference(_lastWriteAt!);
      if (newEntries < minNewEntries && elapsed < minInterval) return;
    }
    _lastTotal = totalAdded;
    _lastWriteAt = now;
    final List<String> snapshot = List<String>.unmodifiable(lines);
    unawaited(_enqueue(() async {
      await _ensureSession();
      await _writeSnapshot(snapshot);
    }));
  }

  /// 读取上次运行归档下来的末尾日志（不存在 / 失败返回空串）。
  ///
  /// [maxChars] 限制返回字符数，避免崩溃日志页拼出几十万字的正文。
  static Future<String> readPrevious({int maxChars = 32 * 1024}) async {
    try {
      await _ensureSession();
      final Directory? dir = await _dir();
      if (dir == null) return '';
      final File file = File(_path(dir, previousFileName));
      if (!await file.exists()) return '';
      final List<int> bytes = await file.readAsBytes();
      if (bytes.isEmpty) return '';
      String text = utf8.decode(bytes, allowMalformed: true).trimRight();
      if (text.length <= maxChars) return text;
      int start = text.length - maxChars;
      // 不把 UTF-16 代理对（emoji 等）切成半个字符。
      if (start > 0 && _isLowSurrogate(text.codeUnitAt(start))) start++;
      return text.substring(start);
    } catch (_) {
      return '';
    }
  }

  /// 清空本次运行镜像（保留上次运行归档）。
  static Future<void> clearCurrent() async {
    try {
      await _enqueue(() async {
        final Directory? dir = await _dir();
        if (dir == null) return;
        final File file = File(_path(dir, fileName));
        if (await file.exists()) await file.delete();
      });
      _lastWriteAt = null;
      _lastTotal = -1;
    } catch (_) {
      // 静默：日志系统不能影响主流程。
    }
  }

  /// 清空上次运行归档（「崩溃日志」页点清空时调用）。
  static Future<void> clearPrevious() async {
    try {
      final Directory? dir = await _dir();
      if (dir == null) return;
      final File file = File(_path(dir, previousFileName));
      if (await file.exists()) await file.delete();
    } catch (_) {
      // 同上。
    }
  }

  // ---- 内部实现 ----

  static Future<Directory?> _dir() async {
    if (_cachedDir != null) return _cachedDir;
    try {
      final Directory dir = await getApplicationSupportDirectory();
      _cachedDir = dir;
      return dir;
    } catch (_) {
      return null;
    }
  }

  static String _path(Directory dir, String name) =>
      '${dir.path}${Platform.pathSeparator}$name';

  /// 每个进程只归档一次：把上一次运行留下的镜像改名为 `.prev.txt`。
  static Future<void> _ensureSession() async {
    final Future<void>? existing = _sessionInit;
    if (existing != null) return existing;
    final Future<void> future = _archivePrevious();
    _sessionInit = future;
    return future;
  }

  static Future<void> _archivePrevious() async {
    try {
      final Directory? dir = await _dir();
      if (dir == null) return;
      final File current = File(_path(dir, fileName));
      if (!await current.exists()) return;
      if (await current.length() == 0) {
        await current.delete();
        return;
      }
      final File previous = File(_path(dir, previousFileName));
      if (await previous.exists()) await previous.delete();
      await current.rename(previous.path);
    } catch (_) {
      // 归档失败时保留现状，不阻塞后续写入。
    }
  }

  static Future<void> _writeSnapshot(List<String> lines) async {
    try {
      final Directory? dir = await _dir();
      if (dir == null) return;
      final File file = File(_path(dir, fileName));
      await file.writeAsString(_compose(lines), flush: true);
    } catch (_) {
      // 静默：磁盘不可写等情况下放弃镜像，不影响业务。
    }
  }

  /// 组装镜像正文：先按行数裁剪，再按字节裁剪（保证 UTF-8 边界）。
  static String _compose(List<String> lines) {
    final int start = lines.length > maxLines ? lines.length - maxLines : 0;
    final StringBuffer sb = StringBuffer();
    for (int i = start; i < lines.length; i++) {
      sb.writeln(lines[i]);
    }
    final String text = sb.toString();
    final List<int> bytes = utf8.encode(text);
    if (bytes.length <= maxBytes) return text;
    final List<int> tail = bytes.sublist(bytes.length - maxBytes);
    int offset = 0;
    while (offset < tail.length && (tail[offset] & 0xC0) == 0x80) {
      offset++;
    }
    return utf8.decode(tail.sublist(offset), allowMalformed: true);
  }

  /// 写盘任务串行化：避免并发覆盖导致镜像错乱。
  static Future<void> _enqueue(Future<void> Function() job) {
    final Future<void> next = _chain.then((_) async {
      try {
        await job();
      } catch (_) {
        // 单个任务失败不中断后续队列。
      }
    });
    _chain = next;
    return next;
  }

  static bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

  /// 重置静态状态（单测模拟「重启应用」）。
  @visibleForTesting
  static void debugReset() {
    _cachedDir = null;
    _sessionInit = null;
    _chain = Future<void>.value();
    _lastWriteAt = null;
    _lastTotal = -1;
  }

  /// 等待写盘队列排空（单测断言文件内容前调用）。
  @visibleForTesting
  static Future<void> debugDrain() => _chain;

  /// 直接写入一批日志行（单测构造「上次运行镜像」）。
  @visibleForTesting
  static Future<void> debugWriteNow(List<String> lines) {
    return _enqueue(() async {
      await _ensureSession();
      await _writeSnapshot(List<String>.unmodifiable(lines));
    });
  }
}
