/// 备份导入格式兼容回归测试：本地 JSON / 云备份 ZIP / bundle ZIP 三条路径。
///
/// 背景：本地导入过去只认 `.json` 且按 JSON 解析，用户把 WebDAV 下载的
/// `nexhub-backup-<ts>.zip` 拖进来会先被选择器过滤、强行选择则报「文件格式无效」。
/// 本测试锁定 [decodeBackupBytes] 对三种输入的识别能力。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/services/backup_archive.dart';
import 'package:nexhub/core/storage/storage_boxes.dart';

/// 按条目名 → 文本内容打一个 ZIP。
List<int> _zip(Map<String, String> entries) {
  final archive = Archive();
  for (final e in entries.entries) {
    final bytes = Uint8List.fromList(utf8.encode(e.value));
    archive.addFile(ArchiveFile(e.key, bytes.length, bytes));
  }
  return ZipEncoder().encode(archive)!;
}

void main() {
  final hiveJson = jsonEncode(<String, dynamic>{
    'favorites': <String, dynamic>{
      'a': <String, dynamic>{'id': 'a', 'title': 'T'},
    },
  });
  final prefsJson = jsonEncode(<String, dynamic>{'player_volume': 0.8});
  final bundleJson = jsonEncode(<String, dynamic>{
    'format': kBackupFormat,
    'version': kBackupVersion,
    'createdAt': 1,
    'boxes': jsonDecode(hiveJson),
    'prefs_by_category': <String, dynamic>{
      'bookmark': <String, dynamic>{'favorites_v1': '[]'},
    },
  });

  test('云端备份 ZIP（hive_boxes.json + preferences.json）可解析', () {
    final bundle = decodeBackupBytes(_zip(<String, String>{
      kCloudHiveEntry: hiveJson,
      kCloudPrefsEntry: prefsJson,
    }));
    expect(isValidBackupBundle(bundle), isTrue);
    expect((bundle!['boxes'] as Map).keys, contains('favorites'));
    expect((bundle['preferences'] as Map)['player_volume'], 0.8);
    expect(bundle['createdAt'], isA<int>());
    expect(countBundleEntries(bundle), 2); // 1 box 条目 + 1 偏好
  });

  test('云端备份 ZIP 的 file_prefs 段被解析并计入条目数', () {
    final filePrefsJson = jsonEncode(<String, dynamic>{
      'favorites_v1': jsonEncode(<dynamic>[
        <String, dynamic>{'id': 'a'},
        <String, dynamic>{'id': 'b'},
      ]),
      'history_v1': jsonEncode(<dynamic>[
        <String, dynamic>{'id': 'h'},
      ]),
    });
    final bundle = decodeBackupBytes(_zip(<String, String>{
      kCloudHiveEntry: hiveJson,
      kCloudFilePrefsEntry: filePrefsJson,
    }));
    expect(isValidBackupBundle(bundle), isTrue);
    final filePrefs = bundle!['file_prefs'] as Map;
    expect(filePrefs.keys, containsAll(<String>['favorites_v1', 'history_v1']));
    // hive 1 条 + 收藏 2 条 + 历史 1 条
    expect(countBundleEntries(bundle), 4);
  });

  test('偏好键归类：收藏 → bookmark，历史 → progress，下载 → download', () {
    expect(backupCategoryForPrefKey('favorites_v1'), BackupCategory.bookmark);
    expect(
      backupCategoryForPrefKey('favorite_groups_v1'),
      BackupCategory.bookmark,
    );
    expect(backupCategoryForPrefKey('history_v1'), BackupCategory.progress);
    expect(backupCategoryForPrefKey('download_tasks'), BackupCategory.download);
    expect(backupCategoryForPrefKey('comic_progress_123'), BackupCategory.progress);
    expect(backupCategoryForPrefKey('unknown_key'), isNull);
  });

  test('「源与订阅」带上导入源 / 源状态 / 排序 / 网络覆盖等偏好', () {
    final keys = kBackupExtraPrefsKeys[BackupCategory.source]!;
    expect(
      keys,
      containsAll(<String>[
        'imported_sources_v1',
        'source_state_overrides_v1',
        'source_order_v1',
        'source_builtin_overrides_v1',
        'rss_feeds_v1',
        'rss_groups_v1',
        'http_cookies',
        'source_network_overrides',
      ]),
    );
    expect(kBackupCategoryBoxes[BackupCategory.source], contains('source_keys'));
  });

  test('默认六类覆盖全部 Hive box，不存在「从未进备份」的 box', () {
    final covered = resolveBoxNames(<BackupCategory>{
      BackupCategory.source,
      BackupCategory.bookmark,
      BackupCategory.progress,
      BackupCategory.settings,
      BackupCategory.download,
      BackupCategory.danmaku,
    });
    expect(covered, containsAll(kStorageBoxNames));
  });

  test('云端 ZIP 的 prefs_by_category 段可解析', () {
    final byCatJson = jsonEncode(<String, dynamic>{
      'source': <String, dynamic>{
        'imported_sources_v1': '[{"id":"demo"}]',
      },
    });
    final bundle = decodeBackupBytes(_zip(<String, String>{
      kCloudHiveEntry: hiveJson,
      kCloudPrefsByCategoryEntry: byCatJson,
    }));
    expect(isValidBackupBundle(bundle), isTrue);
    expect((bundle!['prefs_by_category'] as Map).keys, contains('source'));
  });

  test('云端备份 ZIP 未含偏好时也能解析（无 preferences 段）', () {
    final bundle = decodeBackupBytes(_zip(<String, String>{
      kCloudHiveEntry: hiveJson,
    }));
    expect(isValidBackupBundle(bundle), isTrue);
    expect(bundle!.containsKey('preferences'), isFalse);
  });

  test('ZIP 内含 bundle JSON 时按 bundle 原样解析（保留分类 prefs）', () {
    final bundle = decodeBackupBytes(_zip(<String, String>{
      'nexhub_backup.json': bundleJson,
    }));
    expect(isValidBackupBundle(bundle), isTrue);
    expect((bundle!['prefs_by_category'] as Map).keys, contains('bookmark'));
  });

  test('纯 JSON 备份仍可解析', () {
    expect(
      isValidBackupBundle(decodeBackupBytes(utf8.encode(bundleJson))),
      isTrue,
    );
  });

  test('无关 ZIP / 垃圾字节 / 空内容返回 null 且不抛异常', () {
    expect(decodeBackupBytes(_zip(<String, String>{'readme.txt': 'hi'})), isNull);
    expect(decodeBackupBytes(<int>[1, 2, 3]), isNull);
    expect(decodeBackupBytes(<int>[]), isNull);
  });
}
