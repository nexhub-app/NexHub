/// 本地书的「从来源更新」链路（审计 N29-15）。
///
/// 本地书（尤其从书源文件列表下载的那些）会带着 `originFileUrl` /
/// `archivePath` 来源绑定，但此前没有任何入口能把远端的新版本取回来：
/// 用户只能删掉重下，书签/进度跟着丢，归档还会在同一目录里堆多份产物。
///
/// 本文件把这条链补齐，顺序固定：
/// 1. 取远端文件（下载函数由调用方注入：书源走 `downloadWebFileTo`，
///    WebDAV 走带 Basic Auth 的实现，便于合成测试）；
/// 2. 归档条目：重新解压，按 `archiveEntryPath` 找回同一条目（归档里已没有
///    该文件时明确失败，不静默换一本）；
/// 3. 单文件：写同目录 `.part` 后原子改名，失败删半成品；
/// 4. 记录替换：交给 [LocalContentManager.add] 按「同归档同条目」身份去重，
///    换目录时它会更新 id/path 并删旧产物，失败不会留下半截记录。
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'archive_extractor.dart';
import 'local_content_manager.dart';

/// 下载实现：把 [url] 落到 [savePath]（流式，不整块进内存）。
typedef RemoteBookDownloader = Future<void> Function(
    String url, String savePath);

class RemoteBookUpdater {
  RemoteBookUpdater._();

  /// 从来源更新一本本地书，返回更新后的记录。
  ///
  /// [entry] 必须带 [LocalContentEntry.originFileUrl]（没有来源无法更新）。
  /// 失败时抛出异常，原记录与原文件保持不变。
  static Future<LocalContentEntry> refresh({
    required LocalContentEntry entry,
    required LocalContentManager manager,
    required RemoteBookDownloader download,
  }) async {
    final String url = (entry.originFileUrl ?? '').trim();
    if (url.isEmpty) {
      throw StateError('该书没有可再取的来源（originFileUrl 为空）');
    }
    return entry.fromArchive
        ? _refreshArchiveEntry(entry, manager, download)
        : _refreshSingleFile(entry, manager, download);
  }

  /// 归档条目：重下整包 → 重新解压 → 按归档内相对路径找回同一条目。
  static Future<LocalContentEntry> _refreshArchiveEntry(
    LocalContentEntry entry,
    LocalContentManager manager,
    RemoteBookDownloader download,
  ) async {
    final String archiveSource = entry.archivePath!;
    final String wantEntry = _normEntryPath(entry.archiveEntryPath ?? '');
    final Directory tmpDir = await getTemporaryDirectory();
    await tmpDir.create(recursive: true);
    final String suffix = p.extension(
        Uri.tryParse(archiveSource)?.path ?? archiveSource);
    final File archiveTmp =
        File(p.join(tmpDir.path, 'nexhub_refresh_${entry.id.hashCode}$suffix'));
    NovelArchiveExtraction? extraction;
    String? keepPath;
    try {
      // 归档来源可能是远端 URL（书源下载）也可能是本地路径（本地导入的归档）：
      // 后者直接用文件系统复制，不走下载器（下载器只认 http(s)）。
      final bool remote = archiveSource.startsWith('http://') ||
          archiveSource.startsWith('https://');
      if (remote) {
        await download(archiveSource, archiveTmp.path);
      } else {
        await File(archiveSource).copy(archiveTmp.path);
      }
      extraction = await extractNovelFilesFromArchive(archiveTmp.path);
      NovelArchiveEntry? matched;
      for (final e in extraction.entries) {
        if (_normEntryPath(e.entryPath) == wantEntry) {
          matched = e;
          break;
        }
      }
      if (matched == null) {
        throw StateError('更新后的归档里已找不到「${entry.archiveEntryPath}」');
      }
      keepPath = matched.path;
      // 只换 path，id 不动：id 是阅读进度/书签/阅读器设置的键，保持不变
      // 才能让这些数据跟着书走（见 LocalContentManager.add 的同款说明）。
      final LocalContentEntry updated = entry.copyWith(
        path: matched.path,
        addedAt: DateTime.now().millisecondsSinceEpoch,
      );
      // add() 按「同归档同条目」身份命中旧记录：更新 id/path/大小/时间，
      // 并删掉旧目录里已无人引用的产物（PE206）。
      await manager.add(updated);
      return updated;
    } finally {
      try {
        await archiveTmp.delete();
      } on Object {
        // 临时归档删不掉只影响磁盘占用。
      }
      if (extraction != null) {
        // 只保留选中的那一本，其余同批解压产物回收；失败路径（keep 为空）
        // 整批回收，不留半成品目录。
        await cleanupNovelArchiveExtraction(
          extraction,
          keep: keepPath == null ? const <String>{} : <String>{keepPath},
        );
      }
    }
  }

  /// 单文件条目：同目录 `.part` → 原子改名，失败删半成品。
  static Future<LocalContentEntry> _refreshSingleFile(
    LocalContentEntry entry,
    LocalContentManager manager,
    RemoteBookDownloader download,
  ) async {
    final File target = File(entry.path);
    final File part = File('${entry.path}.part');
    try {
      await download(entry.originFileUrl!, part.path);
      if (await target.exists()) await target.delete();
      await part.rename(target.path);
    } on Object {
      try {
        if (await part.exists()) await part.delete();
      } on Object {
        // 清理失败不覆盖原始错误。
      }
      rethrow;
    }
    int? size;
    int? modifiedAt;
    try {
      final stat = await target.stat();
      size = stat.size;
      modifiedAt = stat.modified.millisecondsSinceEpoch;
    } on Object {
      // 取不到 stat：保留旧值，不影响记录本身。
    }
    final LocalContentEntry updated = entry.copyWith(
      addedAt: DateTime.now().millisecondsSinceEpoch,
      sizeBytes: size,
      modifiedAt: modifiedAt,
    );
    await manager.add(updated);
    return updated;
  }

  /// 归档内相对路径归一：统一分隔符、去掉前导 `./`，避免 Windows 打包的
  /// 归档（`\` 分隔）与 Unix 归档对不上。
  static String _normEntryPath(String raw) {
    var s = raw.replaceAll('\\', '/').trim();
    while (s.startsWith('./')) {
      s = s.substring(2);
    }
    return s;
  }
}
