/// 归档内的单个小说条目（审计 PE206）。
///
/// 只保留落盘路径会让「不同子目录下的同名 txt」在选择列表里长得一模一样，
/// 也无法回溯条目属于哪个归档；这里同时带上归档内相对路径。
///
/// 单独成文件是为了保持零 UI 依赖：归档身份是纯数据契约，单元测试不需要
/// 把主题/图标那一整条依赖链拉起来。
library;

import 'package:path/path.dart' as p;

class NovelArchiveEntry {
  const NovelArchiveEntry({required this.path, required this.entryPath});

  /// 解压后的落盘绝对路径。
  final String path;

  /// 归档内相对路径（可能含子目录，如 `卷二/第03章.txt`）。
  final String entryPath;

  /// 列表展示名：优先用归档内相对路径，缺失时退回文件名。
  String get displayName => entryPath.isEmpty ? p.basename(path) : entryPath;
}
