/// 归档条目身份的静态契约（审计 PE206）。
///
/// 只锁最小可见行为：展示名优先用归档内相对路径，缺失时退回文件名——
/// 这是「不同子目录同名条目在列表里可区分」的前提。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/local/archive_entry.dart';

void main() {
  group('NovelArchiveEntry', () {
    test('展示名用归档内相对路径（含子目录）', () {
      const entry = NovelArchiveEntry(
        path: '/tmp/out/123456_第03章.txt',
        entryPath: '卷二/第03章.txt',
      );
      expect(entry.displayName, '卷二/第03章.txt');
    });

    test('没有相对路径时退回文件名', () {
      const entry = NovelArchiveEntry(
        path: '/tmp/out/book.txt',
        entryPath: '',
      );
      expect(entry.displayName, 'book.txt');
    });

  });
}
