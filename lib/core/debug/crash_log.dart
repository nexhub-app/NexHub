/// 崩溃 / 未捕获异常日志落盘工具。
///
/// 在 [main] 的 zone 错误处理器与 [FlutterError.onError] 中调用 [record]，
/// 把运行期异常追加写入应用支持目录下的 `crash_log.txt`，供「高级设置 →
/// 崩溃日志」页查看 / 复制 / 清空。用户无需 adb/logcat 即可把日志发给开发者。
///
/// 每条记录都会自动附上一段「崩溃前运行日志」——崩溃前最近若干条
/// [AppLog] 运行日志。原生崩溃（进程被杀）走不到 Dart 异常处理器，
/// 由 [PreCrashLog] 持续落盘的镜像在下次启动时补上，见 [read]。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../utils/app_log.dart';
import 'pre_crash_log.dart';

class CrashLog {
  CrashLog._();

  /// 日志文件名（应用支持目录下）。
  static const String fileName = 'crash_log.txt';

  /// 日志最大字节数：超过后保留末尾 [trimKeepBytes] 字节（先裁后写）。
  static const int maxBytes = 256 * 1024;
  static const int trimKeepBytes = 192 * 1024;

  /// 每条崩溃记录附带的崩溃前运行日志上限。
  static const int preCrashLines = 120;
  static const int preCrashMaxChars = 24 * 1024;
  static const int _preCrashLineMaxChars = 500;

  static File? _cachedFile;

  /// 写盘串行化：崩溃可能连续触发（多个异常），避免先读后写互相覆盖。
  static Future<void> _writeChain = Future<void>.value();

  /// 取日志文件（懒加载目录；失败返回 null，绝不抛到调用方）。
  static Future<File?> _file() async {
    try {
      if (_cachedFile != null) return _cachedFile;
      final dir = await getApplicationSupportDirectory();
      final file = File('${dir.path}${Platform.pathSeparator}$fileName');
      _cachedFile = file;
      return file;
    } catch (_) {
      return null;
    }
  }

  /// 记录一条崩溃 / 异常日志。
  ///
  /// [kind] 为短类别（如「未捕获异常」「构建错误」），[details] 为正文，
  /// [stack] 为可选堆栈。写入失败静默忽略（日志系统本身不能影响应用运行）。
  ///
  /// 正文之后会自动附加崩溃前最近的运行日志（[preCrashLines] 条 /
  /// [preCrashMaxChars] 字符以内），并在同一时刻把崩溃前镜像刷到最新。
  static Future<void> record(
    String kind,
    String details, {
    StackTrace? stack,
  }) async {
    try {
      // 快照必须在任何 await 之前抓取：await 期间 AppLog 可能继续追加，
      // 但那已不是「崩溃前」的日志。
      final String preCrash = _preCrashSection(details);
      final List<String> mirror =
          AppLog.instance.recent(limit: PreCrashLog.maxLines);
      final int mirrorTotal = AppLog.instance.totalAdded;

      final file = await _file();
      if (file == null) return;

      // 崩溃瞬间尽量把原生崩溃镜像刷到最新（Dart 崩溃可走到这里）。
      if (mirror.isNotEmpty) {
        PreCrashLog.noteSnapshot(
          mirror,
          totalAdded: mirrorTotal,
          force: true,
        );
      }

      final now = DateTime.now().toLocal();
      final stamp = '${now.year}-${_pad(now.month)}-${_pad(now.day)} '
          '${_pad(now.hour)}:${_pad(now.minute)}:${_pad(now.second)}';
      final entry = StringBuffer()
        ..writeln('[$stamp] $kind')
        ..writeln(details);
      if (stack != null) {
        entry.writeln(stack.toString());
      }
      if (preCrash.isNotEmpty) {
        entry.write(preCrash);
      }
      entry.writeln('---');
      await _appendTrimmed(file, entry.toString());
    } catch (_) {
      // 静默：日志失败不影响主流程。
    }
  }

  /// 读取完整日志（不存在返回空串）。
  ///
  /// 若存在上次运行归档的崩溃前镜像，会附在正文末尾：原生崩溃 / 闪退
  /// 来不及写崩溃条目，这段日志是重启后唯一能看到的现场。
  static Future<String> read() async {
    String main = '';
    try {
      final file = await _file();
      if (file != null && await file.exists()) {
        main = await _readLossy(file);
      }
    } catch (_) {
      // 读取失败按空处理，仍尝试展示上次运行镜像。
    }
    final String previous = await PreCrashLog.readPrevious();
    if (previous.isEmpty) return main;
    final buffer = StringBuffer();
    if (main.trim().isNotEmpty) {
      buffer
        ..write(main.trimRight())
        ..writeln()
        ..writeln();
    }
    buffer
      ..writeln('===== 上次运行末尾日志（崩溃前镜像，正常退出时也会保留）=====')
      ..writeln(previous);
    return buffer.toString();
  }

  /// 清空日志（含上次运行归档的崩溃前镜像）。返回是否成功。
  static Future<bool> clear() async {
    try {
      final file = await _file();
      if (file == null) return false;
      if (await file.exists()) await file.delete();
      await PreCrashLog.clearPrevious();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 组装「崩溃前运行日志」段落：从最新往旧取，按字符预算截断，
  /// 输出仍按时间正序。
  ///
  /// 调用方（[main]）习惯先写一条运行日志再调 [record]，于是缓冲区最后
  /// 一条与 [details] 是同一件事；这里跳过它，避免正文和段落重复刷屏。
  static String _preCrashSection(String details) {
    final List<String> lines = AppLog.instance.recent(limit: preCrashLines);
    if (lines.isEmpty) return '';
    final String detailHead = _firstLine(details);
    int end = lines.length;
    if (detailHead.isNotEmpty && lines.last.contains(detailHead)) {
      end--;
    }
    if (end <= 0) return '';
    final List<String> kept = <String>[];
    int used = 0;
    for (int i = end - 1; i >= 0; i--) {
      String line = lines[i];
      if (line.length > _preCrashLineMaxChars) {
        final String cut = _safeCut(line, _preCrashLineMaxChars);
        line = '$cut…（本行过长已截断，原长 ${line.length} 字）';
      }
      if (kept.isNotEmpty && used + line.length + 1 > preCrashMaxChars) break;
      kept.add(line);
      used += line.length + 1;
    }
    final List<String> ordered = kept.reversed.toList();
    final int omitted = end - ordered.length;
    final buffer = StringBuffer()
      ..writeln(
        '--- 崩溃前运行日志（最近 ${ordered.length} 条，时间正序'
        '${omitted > 0 ? '；更早 $omitted 条未附' : ''}）---',
      );
    for (final String line in ordered) {
      buffer.writeln(line);
    }
    buffer.writeln('--- 崩溃前运行日志结束 ---');
    return buffer.toString();
  }

  /// 追加并裁剪：按**字节**判断上限，中文日志不会被 UTF-16 长度低估；
  /// 裁剪后从 UTF-8 字符起始边界开始，避免切出乱码。串行写避免并发覆盖。
  static Future<void> _appendTrimmed(File file, String entry) {
    final Future<void> next = _writeChain.then((_) async {
      try {
        await _doAppend(file, entry);
      } catch (_) {
        // 单次写失败不影响后续记录。
      }
    });
    _writeChain = next;
    return next;
  }

  static Future<void> _doAppend(File file, String entry) async {
    final bool exists = await file.exists();
    final String existing = exists ? await _readLossy(file) : '';
    final String merged = '$existing$entry';
    final List<int> bytes = utf8.encode(merged);
    if (bytes.length <= maxBytes) {
      await file.writeAsString(merged, flush: true);
      return;
    }
    final List<int> tail = bytes.sublist(bytes.length - trimKeepBytes);
    int offset = 0;
    while (offset < tail.length && (tail[offset] & 0xC0) == 0x80) {
      offset++;
    }
    final String kept = utf8.decode(
      tail.sublist(offset),
      allowMalformed: true,
    );
    await file.writeAsString(kept, flush: true);
  }

  /// 宽容读取：历史文件可能已被旧版按字符截断出半个 UTF-8 字符。
  static Future<String> _readLossy(File file) async {
    try {
      return utf8.decode(await file.readAsBytes(), allowMalformed: true);
    } catch (_) {
      return '';
    }
  }

  static String _safeCut(String text, int maxChars) {
    int end = maxChars;
    if (end > 0 &&
        end < text.length &&
        text.codeUnitAt(end - 1) >= 0xD800 &&
        text.codeUnitAt(end - 1) <= 0xDBFF) {
      end--;
    }
    return text.substring(0, end);
  }

  static String _firstLine(String text) {
    final int idx = text.indexOf('\n');
    final String line = idx >= 0 ? text.substring(0, idx) : text;
    return line.trim();
  }

  static String _pad(int v) => v.toString().padLeft(2, '0');

  /// 重置文件缓存（单测换临时目录时调用）。
  @visibleForTesting
  static void debugReset() {
    _cachedFile = null;
    _writeChain = Future<void>.value();
  }
}
