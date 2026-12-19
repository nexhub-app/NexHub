/// 本地自动备份：配置往返、到点判定、落盘产物、保留份数与失败退避。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/services/backup_archive.dart';
import 'package:nexhub/core/services/local_auto_backup.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late int nowMs;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    dir = Directory.systemTemp.createTempSync('nexhub_local_backup_test');
    nowMs = DateTime.now().millisecondsSinceEpoch;
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  LocalAutoBackupService newService({
    LocalBackupInterval interval = LocalBackupInterval.day1,
  }) =>
      LocalAutoBackupService(
        dirProvider: () async => dir,
        now: () => nowMs,
      );

  Future<int> advanceBy(Duration d) async {
    nowMs += d.inMilliseconds;
    return nowMs;
  }

  group('LocalAutoBackupConfig', () {
    test('默认关闭、每天、保留 10 份', () {
      const cfg = LocalAutoBackupConfig();
      expect(cfg.enabled, isFalse);
      expect(cfg.interval, LocalBackupInterval.day1);
      expect(cfg.keep, 10);
      expect(cfg.lastAttemptAt, isNull);
      expect(cfg.lastBackupAt, isNull);
    });

    test('JSON 往返保持', () {
      const cfg = LocalAutoBackupConfig(
        enabled: true,
        interval: LocalBackupInterval.days3,
        keep: 5,
        lastAttemptAt: 100,
        lastAttemptFailed: true,
        lastBackupAt: 90,
        lastCount: 7,
      );
      final restored = LocalAutoBackupConfig.fromJson(cfg.toJson());
      expect(restored.enabled, isTrue);
      expect(restored.interval, LocalBackupInterval.days3);
      expect(restored.keep, 5);
      expect(restored.lastAttemptAt, 100);
      expect(restored.lastAttemptFailed, isTrue);
      expect(restored.lastBackupAt, 90);
      expect(restored.lastCount, 7);
    });

    test('坏数据回落：未知间隔 → 每天，保留份数 < 1 → 10', () {
      final cfg = LocalAutoBackupConfig.fromJson(<String, dynamic>{
        'interval': 'sometime',
        'keep': 0,
      });
      expect(cfg.interval, LocalBackupInterval.day1);
      expect(cfg.keep, 10);
      expect(LocalBackupInterval.fromName(null), LocalBackupInterval.day1);
      expect(LocalBackupInterval.fromName('week1'), LocalBackupInterval.week1);
    });
  });

  group('LocalAutoBackupService', () {
    test('未开启时到点检查返回 disabled 且不写文件', () async {
      final svc = newService();
      expect(await svc.runIfDue(), LocalBackupResult.disabled);
      expect(await svc.listBackups(), isEmpty);
    });

    test('开启后首次到点写出一份可恢复的备份，并记录时间与条数', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('history_v1', 'h1');
      final svc = newService();
      await svc.setEnabled(true);

      expect(await svc.runIfDue(), LocalBackupResult.done);

      final files = await svc.listBackups();
      expect(files, hasLength(1));
      expect(files.single.timestamp, nowMs);
      expect(LocalAutoBackupService.timestampOf(
          p.basename(files.single.path)), nowMs);
      expect(files.single.sizeBytes, greaterThan(0));

      // 产物是标准备份 bundle，可直接被导入解析。
      final bundle =
          decodeBackupBytes(File(files.single.path).readAsBytesSync());
      expect(isValidBackupBundle(bundle), isTrue);
      expect((bundle!['preferences'] as Map)['history_v1'], 'h1');

      final cfg = svc.config;
      expect(cfg.lastBackupAt, nowMs);
      expect(cfg.lastAttemptAt, nowMs);
      expect(cfg.lastAttemptFailed, isFalse);
      expect(cfg.lastCount, countBundleEntries(bundle));

      // 状态已落盘：新实例读到同一份。
      final reloaded = newService();
      await reloaded.ensureLoaded();
      expect(reloaded.config.enabled, isTrue);
      expect(reloaded.config.lastBackupAt, nowMs);
      expect(reloaded.config.lastCount, cfg.lastCount);
    });

    test('间隔未到不重复备份，到点后再备一份', () async {
      final svc = newService(interval: LocalBackupInterval.hours6);
      await svc.setEnabled(true);
      await svc.setInterval(LocalBackupInterval.hours6);

      expect(await svc.runIfDue(), LocalBackupResult.done);
      await advanceBy(const Duration(hours: 5, minutes: 59));
      expect(await svc.runIfDue(), LocalBackupResult.notDue);
      await advanceBy(const Duration(minutes: 2));
      expect(await svc.runIfDue(), LocalBackupResult.done);
      expect(await svc.listBackups(), hasLength(2));
    });

    test('force 无视开关与间隔，未开启也能立即备份', () async {
      final svc = newService();
      expect(await svc.runIfDue(force: true), LocalBackupResult.done);
      await advanceBy(const Duration(seconds: 1));
      expect(await svc.runIfDue(force: true), LocalBackupResult.done);
      // 开关仍是关的：force 不改开关。
      expect(svc.config.enabled, isFalse);
      expect(await svc.listBackups(), hasLength(2));
    });

    test('只保留最近 N 份', () async {
      final svc = newService();
      await svc.setEnabled(true);
      await svc.setKeep(2);

      final stamps = <int>[];
      for (var i = 0; i < 3; i++) {
        expect(await svc.runIfDue(force: true), LocalBackupResult.done);
        stamps.add(nowMs);
        await advanceBy(const Duration(minutes: 1));
      }

      final files = await svc.listBackups();
      expect(
        files.map((e) => e.timestamp).toList(),
        <int>[stamps[2], stamps[1]],
      );
    });

    test('清理时顺带删掉写一半被杀留下的 .tmp，不动无关文件', () async {
      dir.createSync(recursive: true);
      final File stale = File(
          '${dir.path}/${LocalAutoBackupService.fileNameFor(5)}.tmp');
      final File unrelated = File('${dir.path}/notes.tmp');
      stale.writeAsStringSync('{');
      unrelated.writeAsStringSync('keep');

      final svc = newService();
      expect(await svc.runIfDue(force: true), LocalBackupResult.done);

      expect(stale.existsSync(), isFalse);
      expect(unrelated.existsSync(), isTrue);
      // 目录里只剩刚写出的那一份备份。
      expect(await svc.listBackups(), hasLength(1));
    });

    test('失败后记录失败态，按 5 分钟退避重试', () async {
      var fail = true;
      final svc = LocalAutoBackupService(
        dirProvider: () async {
          if (fail) throw const FileSystemException('disk full');
          return dir;
        },
        now: () => nowMs,
      );
      await svc.setEnabled(true);

      expect(await svc.runIfDue(), LocalBackupResult.failed);
      expect(svc.config.lastAttemptFailed, isTrue);
      expect(svc.config.lastBackupAt, isNull);
      expect(await svc.listBackups(), isEmpty);

      // 失败后的等待是 5 分钟，而不是等满一个备份间隔。
      fail = false;
      await advanceBy(const Duration(minutes: 4));
      expect(await svc.runIfDue(), LocalBackupResult.notDue);
      await advanceBy(const Duration(minutes: 1));
      expect(await svc.runIfDue(), LocalBackupResult.done);
      expect(svc.config.lastAttemptFailed, isFalse);
      expect(await svc.listBackups(), hasLength(1));
    });

    test('listBackups 新的在前，忽略无关文件与残留 .tmp', () async {
      dir.createSync(recursive: true);
      File('${dir.path}/notes.txt').writeAsStringSync('x');
      File('${dir.path}/${LocalAutoBackupService.fileNameFor(300)}.tmp')
          .writeAsStringSync('{');
      final List<File> ordered = <File>[
        File('${dir.path}/${LocalAutoBackupService.fileNameFor(500)}'),
        File('${dir.path}/${LocalAutoBackupService.fileNameFor(100)}'),
        File('${dir.path}/${LocalAutoBackupService.fileNameFor(999999)}'),
      ];
      for (final f in ordered) {
        f.writeAsStringSync('{}');
      }

      final svc = newService();
      final files = await svc.listBackups();
      expect(
        files.map((e) => e.timestamp).toList(),
        <int>[999999, 500, 100],
      );
      expect(LocalAutoBackupService.timestampOf('notes.txt'), isNull);
      expect(
        LocalAutoBackupService.timestampOf(
            '${LocalAutoBackupService.fileNameFor(300)}.tmp'),
        isNull,
      );

      await svc.deleteBackup(files.first);
      expect((await svc.listBackups()).map((e) => e.timestamp),
          <int>[500, 100]);
    });

    test('目录不存在时 listBackups 返回空', () async {
      final missing = Directory('${dir.path}/missing');
      final svc = LocalAutoBackupService(dirProvider: () async => missing);
      expect(await svc.listBackups(), isEmpty);
    });
  });
}
