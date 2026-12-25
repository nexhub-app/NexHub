/// 本地自动备份服务 —— 按固定间隔把备份 bundle 写进本机应用目录。
///
/// 与手动导出（[buildBackupBundle]）同一份 bundle 结构，产物不依赖网络，经
/// 导入/导出页的「从本地备份恢复」或「导入数据」都能恢复。
///
/// - 范围：全部可选分类（[kSelectableBackupCategories]）。自动备份是兜底保险，
///   不让用户再配一遍勾选。
/// - 触发：[AutoSyncScheduler] 每分钟检查一次是否到点；应用没开时错过的那次
///   在下次启动后补做。到点必写——不做「内容没变就跳过」，备份与保留份数
///   都是可预期的「每隔多久一份、留最近几份」。
/// - 保留份数：只留最近 N 份，其余删除。
/// - 落盘：先写 `.tmp` 再改名，写一半被杀不会留下损坏的备份；JSON 编码放到
///   isolate，数据量大时不卡主线程。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/app_log.dart';
import 'backup_archive.dart';

/// 自动备份间隔。
enum LocalBackupInterval {
  hour1(Duration(hours: 1)),
  hours6(Duration(hours: 6)),
  hours12(Duration(hours: 12)),
  day1(Duration(days: 1)),
  days3(Duration(days: 3)),
  week1(Duration(days: 7));

  const LocalBackupInterval(this.duration);

  final Duration duration;

  static LocalBackupInterval fromName(String? name) {
    for (final v in values) {
      if (v.name == name) return v;
    }
    return LocalBackupInterval.day1;
  }
}

/// 一次到点检查的结果。
enum LocalBackupResult {
  /// 写出了一份新备份。
  done,

  /// 备份失败（写盘 / 编码出错，详见日志）。
  failed,

  /// 未开启自动备份。
  disabled,

  /// 还没到下一个间隔。
  notDue,

  /// 已有一轮备份在进行。
  busy,
}

/// 本地自动备份配置 + 运行状态。
class LocalAutoBackupConfig {
  final bool enabled;
  final LocalBackupInterval interval;

  /// 保留份数（只留最近 N 份）。
  final int keep;

  /// 上次到点检查的时间（毫秒）；null = 开启后还没检查过。
  final int? lastAttemptAt;

  /// 上次检查是否失败。失败后按较短的退避间隔重试，而不是等满一个间隔。
  final bool lastAttemptFailed;

  /// 上次成功落盘的时间 / 条数。
  final int? lastBackupAt;
  final int lastCount;

  const LocalAutoBackupConfig({
    this.enabled = false,
    this.interval = LocalBackupInterval.day1,
    this.keep = 10,
    this.lastAttemptAt,
    this.lastAttemptFailed = false,
    this.lastBackupAt,
    this.lastCount = 0,
  });

  LocalAutoBackupConfig copyWith({
    bool? enabled,
    LocalBackupInterval? interval,
    int? keep,
    int? lastAttemptAt,
    bool? lastAttemptFailed,
    int? lastBackupAt,
    int? lastCount,
  }) {
    return LocalAutoBackupConfig(
      enabled: enabled ?? this.enabled,
      interval: interval ?? this.interval,
      keep: keep ?? this.keep,
      lastAttemptAt: lastAttemptAt ?? this.lastAttemptAt,
      lastAttemptFailed: lastAttemptFailed ?? this.lastAttemptFailed,
      lastBackupAt: lastBackupAt ?? this.lastBackupAt,
      lastCount: lastCount ?? this.lastCount,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'enabled': enabled,
        'interval': interval.name,
        'keep': keep,
        if (lastAttemptAt != null) 'lastAttemptAt': lastAttemptAt,
        'lastAttemptFailed': lastAttemptFailed,
        if (lastBackupAt != null) 'lastBackupAt': lastBackupAt,
        'lastCount': lastCount,
      };

  factory LocalAutoBackupConfig.fromJson(Map<String, dynamic> json) {
    // 保留份数至少 1，坏数据（0 / 负数）会让清理逻辑删光全部备份。
    final int keep = (json['keep'] as int?) ?? 10;
    return LocalAutoBackupConfig(
      enabled: (json['enabled'] as bool?) ?? false,
      interval: LocalBackupInterval.fromName(json['interval'] as String?),
      keep: keep < 1 ? 10 : keep,
      lastAttemptAt: json['lastAttemptAt'] as int?,
      lastAttemptFailed: (json['lastAttemptFailed'] as bool?) ?? false,
      lastBackupAt: json['lastBackupAt'] as int?,
      lastCount: (json['lastCount'] as int?) ?? 0,
    );
  }
}

/// 本地备份目录里的一份备份。
class LocalBackupEntry {
  final String path;
  final int timestamp;
  final int sizeBytes;

  const LocalBackupEntry({
    required this.path,
    required this.timestamp,
    required this.sizeBytes,
  });
}

/// bundle → 紧凑 JSON 的 UTF-8 字节（纯函数，在 isolate 中执行）。
Uint8List encodeBackupBundleBytes(Map<String, dynamic> bundle) =>
    Uint8List.fromList(utf8.encode(jsonEncode(bundle)));

class LocalAutoBackupService extends ChangeNotifier {
  LocalAutoBackupService({
    Future<Directory> Function()? dirProvider,
    int Function()? now,
  })  : _dirProvider = dirProvider ?? defaultDirectory,
        _now = now ?? _wallClockMs;

  /// 全局共享实例；测试可整体替换（注入临时目录与可控时钟）。
  static LocalAutoBackupService instance = LocalAutoBackupService();

  static const String _prefsKey = 'local_auto_backup_config_v1';

  /// 备份失败后的重试间隔。
  static const Duration kFailureRetryDelay = Duration(minutes: 5);

  /// 备份文件名：`nexhub_auto_backup_<毫秒时间戳>.json`。
  static String fileNameFor(int timestamp) => 'nexhub_auto_backup_$timestamp.json';
  static final RegExp _filePattern =
      RegExp(r'^nexhub_auto_backup_(\d+)\.json$');

  static int _wallClockMs() => DateTime.now().millisecondsSinceEpoch;

  /// 默认备份目录：应用支持目录下的 `nexhub_auto_backups`。
  ///
  /// 用支持目录而不是文档目录：它在本应用所有平台（含鸿蒙）上都已承载文件型
  /// 偏好，不依赖各平台对「文档」目录的不同约束。
  static Future<Directory> defaultDirectory() async {
    final support = await getApplicationSupportDirectory();
    return Directory(p.join(support.path, 'nexhub_auto_backups'));
  }

  final Future<Directory> Function() _dirProvider;
  final int Function() _now;

  LocalAutoBackupConfig _config = const LocalAutoBackupConfig();
  bool _loaded = false;
  Future<void>? _loading;
  bool _running = false;

  LocalAutoBackupConfig get config => _config;
  bool get isRunning => _running;

  /// 读取持久化配置（幂等，可重复调用）。
  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loading ??= () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_prefsKey);
        if (raw != null) {
          _config = LocalAutoBackupConfig.fromJson(
              jsonDecode(raw) as Map<String, dynamic>);
        }
      } on Object catch (e) {
        AppLog.instance.w('[自动备份] 读取配置失败: $e');
      }
      _loaded = true;
      notifyListeners();
    }();
  }

  Future<void> _save(LocalAutoBackupConfig next) async {
    _config = next;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(next.toJson()));
  }

  /// 开关自动备份。开启时清掉上次检查时间，下一次检查（至多一分钟内）即到点。
  Future<void> setEnabled(bool enabled) async {
    await ensureLoaded();
    await _save(LocalAutoBackupConfig(
      enabled: enabled,
      interval: _config.interval,
      keep: _config.keep,
      lastAttemptAt: enabled ? null : _config.lastAttemptAt,
      lastAttemptFailed: enabled ? false : _config.lastAttemptFailed,
      lastBackupAt: _config.lastBackupAt,
      lastCount: _config.lastCount,
    ));
  }

  Future<void> setInterval(LocalBackupInterval interval) async {
    await ensureLoaded();
    await _save(_config.copyWith(interval: interval));
  }

  Future<void> setKeep(int keep) async {
    await ensureLoaded();
    await _save(_config.copyWith(keep: keep));
  }

  bool get _isDue {
    final last = _config.lastAttemptAt;
    if (last == null) return true;
    final gap = _config.lastAttemptFailed
        ? kFailureRetryDelay
        : _config.interval.duration;
    return _now() - last >= gap.inMilliseconds;
  }

  /// 到点则备份一次；[force] 为 true 时无视开关与间隔立即备份（「立即备份」）。
  Future<LocalBackupResult> runIfDue({bool force = false}) async {
    if (_running) return LocalBackupResult.busy;
    await ensureLoaded();
    if (!force && !_config.enabled) return LocalBackupResult.disabled;
    if (!force && !_isDue) return LocalBackupResult.notDue;
    _running = true;
    notifyListeners();
    final int startedAt = _now();
    try {
      final bundle = await buildBackupBundle(
        categories: kSelectableBackupCategories.toSet(),
      );
      final int count = countBundleEntries(bundle);
      final Uint8List bytes =
          await Isolate.run(() => encodeBackupBundleBytes(bundle));

      final Directory dir = await _dirProvider();
      await dir.create(recursive: true);
      final File file = File(p.join(dir.path, fileNameFor(startedAt)));
      final File tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
      await _cleanupOldBackups(dir, _config.keep);

      await _save(_config.copyWith(
        lastAttemptAt: startedAt,
        lastAttemptFailed: false,
        lastBackupAt: startedAt,
        lastCount: count,
      ));
      AppLog.instance.i(
          '[自动备份] 已写入 ${file.path}（$count 项，${bytes.length} 字节）');
      return LocalBackupResult.done;
    } on Object catch (e) {
      AppLog.instance.w('[自动备份] 备份失败: $e');
      try {
        await _save(_config.copyWith(
          lastAttemptAt: startedAt,
          lastAttemptFailed: true,
        ));
      } on Object catch (saveError) {
        // 状态都写不下去（偏好存储故障）：只记日志，本轮按失败结束。
        AppLog.instance.w('[自动备份] 写入失败状态失败: $saveError');
      }
      return LocalBackupResult.failed;
    } finally {
      _running = false;
      notifyListeners();
    }
  }

  /// 列出备份目录里的全部备份，新的在前。
  Future<List<LocalBackupEntry>> listBackups() async {
    final List<LocalBackupEntry> out = <LocalBackupEntry>[];
    try {
      final Directory dir = await _dirProvider();
      if (!await dir.exists()) return out;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final int? ts = timestampOf(p.basename(entity.path));
        if (ts == null) continue;
        out.add(LocalBackupEntry(
          path: entity.path,
          timestamp: ts,
          sizeBytes: await entity.length(),
        ));
      }
    } on Object catch (e) {
      AppLog.instance.w('[自动备份] 列出备份失败: $e');
    }
    out.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return out;
  }

  Future<void> deleteBackup(LocalBackupEntry entry) async {
    try {
      final File file = File(entry.path);
      if (await file.exists()) await file.delete();
    } on Object catch (e) {
      AppLog.instance.w('[自动备份] 删除备份失败: $e');
      rethrow;
    }
  }

  /// 只保留最近 [keep] 份，其余删除；单个删除失败不影响其它。
  ///
  /// 顺带清掉写一半被杀留下的 `.tmp`（见 [runIfDue] 的「先写临时文件再改名」）。
  Future<void> _cleanupOldBackups(Directory dir, int keep) async {
    final List<File> backups = <File>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final String name = p.basename(entity.path);
      final bool staleTmp = name.endsWith('.tmp') &&
          timestampOf(
                  name.substring(0, name.length - '.tmp'.length)) !=
              null;
      if (staleTmp) {
        await _deleteQuietly(entity, '清理残留临时文件');
      } else if (timestampOf(name) != null) {
        backups.add(entity);
      }
    }
    backups.sort((a, b) =>
        timestampOf(p.basename(b.path))!.compareTo(timestampOf(p.basename(a.path))!));
    for (final old in backups.skip(keep)) {
      await _deleteQuietly(old, '清理旧备份');
    }
  }

  Future<void> _deleteQuietly(File file, String what) async {
    try {
      await file.delete();
    } on Object catch (e) {
      AppLog.instance.w('[自动备份] $what失败 ${file.path}: $e');
    }
  }

  /// 从文件名解析备份时间戳；不是本服务命名规则的文件返回 null。
  static int? timestampOf(String fileName) {
    final match = _filePattern.firstMatch(fileName);
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }
}
