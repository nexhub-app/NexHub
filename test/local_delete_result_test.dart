/// 本地条目删除结果回归（对等余量 X27）。
///
/// 旧实现 `remove` 返回 void，SAF 路径与删除失败都被静默吞掉——UI 无法区分
/// 「只删记录」与「文件已删」，删除失败也显示成功。这里锁定四种结果。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/local/local_content_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

LocalContentEntry _entry(String id, String path) => LocalContentEntry(
      id: id,
      title: 't-$id',
      path: path,
      kind: LocalMediaKind.text,
      addedAt: 1,
      coverUrl: 'cover',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  test('删除记录 + 文件：文件真的没了', () async {
    final dir = await Directory.systemTemp.createTemp('nexhub_del_');
    final file = File('${dir.path}/a.txt')..writeAsStringSync('x');
    final manager = LocalContentManager();
    await manager.add(_entry('1', file.path));

    final result = await manager.remove('1', deleteFile: true);

    expect(result.status, LocalDeleteStatus.fileDeleted);
    expect(result.fileDeleted, isTrue);
    expect(file.existsSync(), isFalse);
    expect(manager.items, isEmpty);
    await dir.delete(recursive: true);
  });

  test('只删记录：原文件保留', () async {
    final dir = await Directory.systemTemp.createTemp('nexhub_del_');
    final file = File('${dir.path}/b.txt')..writeAsStringSync('x');
    final manager = LocalContentManager();
    await manager.add(_entry('2', file.path));

    final result = await manager.remove('2');

    expect(result.status, LocalDeleteStatus.recordOnly);
    expect(file.existsSync(), isTrue);
    await dir.delete(recursive: true);
  });

  test('文件已不存在：按已删除处理（幂等）', () async {
    final dir = await Directory.systemTemp.createTemp('nexhub_del_');
    final manager = LocalContentManager();
    await manager.add(_entry('3', '${dir.path}/missing.txt'));

    final result = await manager.remove('3', deleteFile: true);

    expect(result.status, LocalDeleteStatus.fileDeleted);
    await dir.delete(recursive: true);
  });

  test('目录条目递归删除', () async {
    final dir = await Directory.systemTemp.createTemp('nexhub_del_');
    final sub = Directory('${dir.path}/book')..createSync();
    File('${sub.path}/c1.txt').writeAsStringSync('1');
    File('${sub.path}/c2.txt').writeAsStringSync('2');
    final manager = LocalContentManager();
    await manager.add(_entry('4', sub.path));

    final result = await manager.remove('4', deleteFile: true);

    expect(result.status, LocalDeleteStatus.fileDeleted);
    expect(sub.existsSync(), isFalse);
    await dir.delete(recursive: true);
  });

  test('文档 URI 未注册处理器：报不支持，不伪装成功', () async {
    const uri =
        'content://com.android.externalstorage.documents/tree/primary%3ABook';
    final manager = LocalContentManager();
    await manager.add(_entry('5', uri));

    final result = await manager.remove('5', deleteFile: true);

    expect(result.status, LocalDeleteStatus.fileDeleteUnsupported);
    expect(result.fileDeleted, isFalse);
    // 记录仍然移除（用户意图是删条目，文件另说）。
    expect(manager.items, isEmpty);
  });

  test('注册的文档删除返回 false / 抛错分别归为不支持 / 失败', () async {
    final manager = LocalContentManager();
    await manager.add(_entry('6', 'content://x/tree/1'));
    registerDocUriDeleteHandler((_) async => false);
    expect(
      (await manager.remove('6', deleteFile: true)).status,
      LocalDeleteStatus.fileDeleteUnsupported,
    );

    await manager.add(_entry('7', 'content://x/tree/2'));
    registerDocUriDeleteHandler((_) async => throw const FileSystemException('denied'));
    final failed = await manager.remove('7', deleteFile: true);
    expect(failed.status, LocalDeleteStatus.fileDeleteFailed);
    expect(failed.error, isA<FileSystemException>());

    await manager.add(_entry('8', 'content://x/tree/3'));
    registerDocUriDeleteHandler((_) async => true);
    expect(
      (await manager.remove('8', deleteFile: true)).status,
      LocalDeleteStatus.fileDeleted,
    );
  });
}
