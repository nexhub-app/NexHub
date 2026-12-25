/// 自动同步调度器：云同步到点触发；本地自动备份随同一个定时器到点检查，
/// 并在启动后延迟单独补做一次。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:nexhub/core/novel/novel_highlight_manager.dart';
import 'package:nexhub/core/services/auto_sync_scheduler.dart';
import 'package:nexhub/core/services/backup_archive.dart';
import 'package:nexhub/core/services/cloud_sync_service.dart';
import 'package:nexhub/core/services/local_auto_backup.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只记录调用、不联网的云同步服务。
class _RecordingCloudSyncService extends CloudSyncService {
  int syncCalls = 0;

  @override
  Future<bool> syncNow({Set<BackupCategory>? scope}) async {
    syncCalls++;
    return true;
  }
}

/// 只记录调用、不写盘的本地备份服务（真实落盘在 local_auto_backup_test 里测）。
class _RecordingBackupService extends LocalAutoBackupService {
  int runs = 0;

  @override
  Future<LocalBackupResult> runIfDue({bool force = false}) async {
    runs++;
    return LocalBackupResult.done;
  }
}

/// 等到 [predicate] 成立（上限 5 秒，超时由调用处的断言报出）。
Future<void> _waitFor(bool Function() predicate) async {
  final DateTime deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!predicate() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// 开着自动同步（每天）的服务。[lastUpload] 为 null 表示从未上传过。
Future<_RecordingCloudSyncService> _autoSyncService({
  bool? syncHighlights,
  SyncStatusEntry? lastUpload,
}) async {
  final service = _RecordingCloudSyncService();
  await service.updateConfig(
    CloudSyncConfig(
      autoSync: true,
      frequency: SyncFrequency.daily,
      syncHighlights: syncHighlights,
      lastUpload: lastUpload,
    ),
    null,
  );
  return service;
}

/// 距今 [ago] 的一次上传记录。
SyncStatusEntry _uploadAt(Duration ago, {bool success = true}) =>
    SyncStatusEntry(
      timestamp: DateTime.now().millisecondsSinceEpoch - ago.inMilliseconds,
      success: success,
    );

/// 云同步成功后还会同步划线（开 Hive 盒是真实 I/O）：等它做完再收尾，
/// 免得异步工作拖到用例结束之后。
Future<void> _settleHighlightSync() async {
  await _waitFor(() => Hive.isBoxOpen(NovelHighlightManager.boxName));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _RecordingCloudSyncService cloud;
  late _RecordingBackupService backup;
  late Directory hiveDir;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    cloud = _RecordingCloudSyncService();
    backup = _RecordingBackupService();
    LocalAutoBackupService.instance = backup;
    // 划线同步要开 Hive 盒：给个临时目录（本测试里没有划线数据）。
    hiveDir = Directory.systemTemp.createTempSync('nexhub_scheduler_test');
    Hive.init(hiveDir.path);
    // 真实时钟等不了 20s / 60s：测试里缩短定时器。
    AutoSyncScheduler.localBackupInitialDelay =
        const Duration(milliseconds: 40);
    AutoSyncScheduler.tickInterval = const Duration(milliseconds: 200);
  });

  tearDown(() async {
    AutoSyncScheduler.instance.stop();
    AutoSyncScheduler.localBackupInitialDelay =
        AutoSyncScheduler.kLocalBackupInitialDelay;
    AutoSyncScheduler.tickInterval = AutoSyncScheduler.kTickInterval;
    LocalAutoBackupService.instance = LocalAutoBackupService();
    await Hive.close();
    if (hiveDir.existsSync()) hiveDir.deleteSync(recursive: true);
  });

  test('tickNow：每次都检查一次本地备份；自动云同步未开启时不联网', () async {
    AutoSyncScheduler.instance.start(cloud);
    await AutoSyncScheduler.instance.tickNow();
    expect(backup.runs, 1);
    expect(cloud.syncCalls, 0);
  });

  test('自动云同步开启且已过间隔：启动时立即补跑一次', () async {
    cloud = await _autoSyncService(lastUpload: _uploadAt(const Duration(days: 2)));
    AutoSyncScheduler.instance.start(cloud);
    await _waitFor(() => cloud.syncCalls > 0);
    expect(cloud.syncCalls, 1);
    await _settleHighlightSync();
  });

  test('自动云同步开启但从未上传过：同样立即同步，不需要先手动同步一次', () async {
    cloud = await _autoSyncService();
    expect(cloud.config.lastUpload, isNull);
    AutoSyncScheduler.instance.start(cloud);
    await _waitFor(() => cloud.syncCalls > 0);
    expect(cloud.syncCalls, 1);
    await _settleHighlightSync();
  });

  test('自动云同步开启但未到点：不执行', () async {
    cloud = await _autoSyncService(lastUpload: _uploadAt(Duration.zero));
    AutoSyncScheduler.instance.start(cloud);
    await AutoSyncScheduler.instance.tickNow();
    expect(cloud.syncCalls, 0);
  });

  test('上次自动同步失败：5 分钟后就重试，而不是等满一个周期', () async {
    cloud = await _autoSyncService(
      lastUpload: _uploadAt(const Duration(minutes: 4), success: false),
    );
    AutoSyncScheduler.instance.start(cloud);
    await AutoSyncScheduler.instance.tickNow();
    expect(cloud.syncCalls, 0);

    // 失败已超过 5 分钟：到点重试。
    await cloud.updateConfig(
      cloud.config.copyWith(
        lastUpload: _uploadAt(const Duration(minutes: 6), success: false),
      ),
      null,
    );
    await AutoSyncScheduler.instance.tickNow();
    expect(cloud.syncCalls, 1);
    await _settleHighlightSync();
  });

  test('勾了「划线笔记」：云同步成功后接着同步划线；未勾选则不同步', () async {
    // 缺省（未设置）按开启：云同步后会去读本机划线盒。
    cloud = await _autoSyncService();
    AutoSyncScheduler.instance.start(cloud);
    await _waitFor(() => cloud.syncCalls > 0);
    await _waitFor(() => Hive.isBoxOpen(NovelHighlightManager.boxName));
    expect(Hive.isBoxOpen(NovelHighlightManager.boxName), isTrue);
    AutoSyncScheduler.instance.stop();

    await Hive.close();
    cloud = await _autoSyncService(syncHighlights: false);
    AutoSyncScheduler.instance.start(cloud);
    await _waitFor(() => cloud.syncCalls > 0);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(cloud.syncCalls, 1);
    expect(Hive.isBoxOpen(NovelHighlightManager.boxName), isFalse);
  });

  test('启动后不立刻备份：先等首轮延迟单独检查一次，之后随定时器检查', () async {
    AutoSyncScheduler.instance.start(cloud);
    // 刚启动：云同步检查是立即的，本地备份检查要等延迟。
    await Future<void>.delayed(Duration.zero);
    expect(backup.runs, 0);

    await _waitFor(() => backup.runs >= 1);
    expect(backup.runs, 1);

    // 首个定时器 tick 晚于首轮延迟：到点再检查一次。
    await _waitFor(() => backup.runs >= 2);
    expect(backup.runs, 2);
  });
}
