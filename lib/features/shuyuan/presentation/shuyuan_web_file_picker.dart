/// 文件类书源（legado bookSourceType=3）的文件下载、本地书导入与选择弹层。
///
/// 对照 md3 `BookInfoViewModel.loadWebFile` / `handleWebFileSelection`：
/// 书籍文件直接落盘为「书名 作者：作者.后缀」并入库；归档下载后解压出
/// 小说文件，单条直接导入、多条弹出选择；其余格式提示未识别。
/// 下载完成只入库不打开，由调用方（详情页）刷新文件列表后自行决定阅读。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../../../core/local/archive_extractor.dart'
    show
        NovelArchiveEntry,
        NovelArchiveExtraction,
        cleanupNovelArchiveExtraction,
        extractNovelFilesFromArchive;
import '../../../core/local/local_content_manager.dart'
    show LocalContentEntry, LocalContentManager, LocalMediaKind;
import '../../../core/local/local_novel_parser.dart' show LocalNovelParser;
import '../../../core/models/plugin_config.dart';
import '../../../core/models/web_file_item.dart';
import '../../../core/scraper/media_api_service.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../generated/app_localizations.dart';
import '../analyze/web_file_naming.dart';

/// 下载并导入结果：互斥的三种终态。
class _WebFileImportStage {
  const _WebFileImportStage.unsupported()
      : bookPath = null,
        archiveEntries = null,
        extraction = null;

  const _WebFileImportStage.book(String path)
      : bookPath = path,
        archiveEntries = null,
        extraction = null;

  const _WebFileImportStage.archive(
      List<NovelArchiveEntry> entries, this.extraction)
      : bookPath = null,
        archiveEntries = entries;

  final String? bookPath;

  /// 归档解压出的条目（带归档内相对路径，选择列表据此区分同名文件）。
  final List<NovelArchiveEntry>? archiveEntries;

  /// 归档解压产物（取消 / 入库完成后据此回收未选文件）。
  final NovelArchiveExtraction? extraction;

  bool get isUnsupported => bookPath == null && archiveEntries == null;
}

/// 下载并入库源文件列表中的一项（不打开书籍，停留原页面）。
///
/// 返回入库的本地条目；取消归档内选择、格式未识别或下载失败返回 null
/// （失败与未识别均已用 SnackBar 提示）。下载成功后回显「已下载」提示。
Future<LocalContentEntry?> downloadShuyuanWebFile(
  BuildContext context, {
  required PluginConfig source,
  required String contentId,
  required String bookName,
  required String bookAuthor,
  required WebFileItem file,
}) async {
  final AppLocalizations l10n = AppLocalizations.of(context);
  final MediaApiService service = context.read<MediaApiService>();
  final _WebFileImportStage stage;
  try {
    stage = await _runWithProgress(
      context,
      l10n,
      () => _downloadToLocal(
        service,
        source: source,
        picked: file,
        bookName: bookName,
        bookAuthor: bookAuthor,
      ),
    );
  } on Object catch (e) {
    if (!context.mounted) return null;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.importFailed('$e'))),
    );
    return null;
  }
  if (!context.mounted) return null;

  if (stage.isUnsupported) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.unrecognizedFile(file.name))),
    );
    return null;
  }

  String? importPath = stage.bookPath;
  final NovelArchiveExtraction? extraction = stage.extraction;
  final List<NovelArchiveEntry>? archiveEntries = stage.archiveEntries;
  // 复用目录里**已被书库引用**的文件：同一归档再次导入时，上一次选中的书
  // 还指向这个目录，本次没选它也不能删（否则老条目变死链）。
  final Set<String> registeredInDir = extraction == null
      ? const <String>{}
      : context.read<LocalContentManager>().registeredPathsUnder(extraction.dir);
  NovelArchiveEntry? pickedEntry;
  if (importPath == null && archiveEntries != null && archiveEntries.isNotEmpty) {
    if (archiveEntries.length == 1) {
      pickedEntry = archiveEntries.first;
    } else {
      final int? index = await _pickArchiveEntry(context, archiveEntries, l10n);
      if (index != null && index >= 0 && index < archiveEntries.length) {
        pickedEntry = archiveEntries[index];
      }
    }
    importPath = pickedEntry?.path;
  }
  if (importPath == null || !context.mounted) {
    // 取消选择（或页面已退出）：本次解压产物没有归属，回收未登记的部分。
    if (extraction != null) {
      await cleanupNovelArchiveExtraction(extraction, keep: registeredInDir);
    }
    return null;
  }

  final LocalContentEntry entry;
  try {
    entry = await _registerEntry(
      context,
      importPath,
      originSourceId: source.id,
      originContentId: contentId,
      originFileUrl: file.url,
      // 归档身份：远程归档地址 + 归档内相对路径（PE206）。
      archivePath: pickedEntry == null ? null : file.url,
      archiveEntryPath: pickedEntry?.entryPath,
    );
  } on Object {
    // 入库失败：解压产物同样没有归属，回收未登记的部分后再抛出。
    if (extraction != null) {
      await cleanupNovelArchiveExtraction(extraction, keep: registeredInDir);
    }
    rethrow;
  }
  // 成功：保留本次选中的这本 + 已登记的文件，其余同批解压文件删除。
  if (extraction != null) {
    await cleanupNovelArchiveExtraction(
      extraction,
      keep: <String>{...registeredInDir, importPath},
    );
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(l10n.sourceWebFileDownloaded(p.basename(importPath))),
      ),
    );
  }
  return entry;
}

/// 弹出文件列表并下载选中项；取消返回 null。
Future<LocalContentEntry?> pickAndDownloadShuyuanWebFile(
  BuildContext context, {
  required PluginConfig source,
  required String contentId,
  required String bookName,
  required String bookAuthor,
  required List<WebFileItem> files,
}) async {
  if (files.isEmpty) return null;
  final AppLocalizations l10n = AppLocalizations.of(context);
  final WebFileItem? picked = await _pickFile(context, files, l10n);
  if (picked == null || !context.mounted) return null;
  return downloadShuyuanWebFile(
    context,
    source: source,
    contentId: contentId,
    bookName: bookName,
    bookAuthor: bookAuthor,
    file: picked,
  );
}

/// 单文件尚未下载时的确认弹窗：确认返回 true。
Future<bool> confirmShuyuanWebFileDownload(
  BuildContext context, {
  required WebFileItem file,
}) async {
  final AppLocalizations l10n = AppLocalizations.of(context);
  final bool? ok = await showDialog<bool>(
    context: context,
    builder: (BuildContext ctx) => AlertDialog(
      title: Text(l10n.download),
      content: Text(l10n.sourceWebFileDownloadPrompt(file.name)),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(l10n.download),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// 下载并把文件落到应用支持目录。
///
/// 书籍文件按「书名 作者：作者.后缀」命名；归档写入 `web_archives/`
/// 解压后删除归档本体（解压产物才是书库本体）。
Future<_WebFileImportStage> _downloadToLocal(
  MediaApiService service, {
  required PluginConfig source,
  required WebFileItem picked,
  required String bookName,
  required String bookAuthor,
}) async {
  final String name = picked.name;
  // 格式预检（legado `handleWebFileSelection` 先判 isSupported）：未知格式
  // 直接拒绝，不再先下载整份响应再返回「不支持」——错误链接/超大附件的
  // 流量与内存成本已经发生且无法回滚。
  final bool asBook = isWebBookFile(name);
  final bool asArchive = !asBook && isWebArchiveFile(name);
  if (!asBook && !asArchive) {
    return const _WebFileImportStage.unsupported();
  }
  final Directory support = await getApplicationSupportDirectory();

  if (asBook) {
    final String exportName = webBookExportName(
      bookName: bookName,
      author: bookAuthor,
      suffix: webFileSuffix(name),
    );
    final Directory dir =
        Directory(p.join(support.path, 'novel_imports', 'web_files'));
    await dir.create(recursive: true);
    final File target = File(p.join(dir.path, exportName));
    await _downloadAtomic(service, source: source, url: picked.url, target: target);
    return _WebFileImportStage.book(target.path);
  }

  if (asArchive) {
    final Directory dir =
        Directory(p.join(support.path, 'novel_imports', 'web_archives'));
    await dir.create(recursive: true);
    final File archive =
        File(p.join(dir.path, sanitizeWebFileName(p.basename(name))));
    await _downloadAtomic(service, source: source, url: picked.url, target: archive);
    try {
      final NovelArchiveExtraction extraction =
          await extractNovelFilesFromArchive(archive.path);
      return _WebFileImportStage.archive(extraction.entries, extraction);
    } finally {
      try {
        await archive.delete();
      } on Object {
        // 归档仅作解压中转，删除失败不影响已解压的书文件。
      }
    }
  }

  return const _WebFileImportStage.unsupported();
}

/// 流式下载到 [target]：先写同目录的 `.part`，成功后原子改名发布（PE202）。
///
/// 失败或中断时删掉 `.part`，不把半截文件留在书库目录里被当成「已下载」。
/// 同名文件已存在（重新下载）时先删旧文件，再发布新文件。
Future<void> _downloadAtomic(
  MediaApiService service, {
  required PluginConfig source,
  required String url,
  required File target,
}) async {
  final File part = File('${target.path}.part');
  try {
    await service.downloadWebFileTo(source, url, part.path);
    if (await target.exists()) {
      await target.delete();
    }
    await part.rename(target.path);
  } on Object {
    try {
      if (await part.exists()) await part.delete();
    } on Object {
      // 清理失败不覆盖原始错误（用户仍能看到下载失败的提示）。
    }
    rethrow;
  }
}

/// 入库本地书（书名/作者按导出文件名解析），并写入下载来源绑定。
Future<LocalContentEntry> _registerEntry(
  BuildContext context,
  String path, {
  required String originSourceId,
  required String originContentId,
  required String originFileUrl,
  String? archivePath,
  String? archiveEntryPath,
}) async {
  // 归档条目优先用归档内相对路径做展示名（不同子目录同名文件不再同名），
  // 单文件 / 旧路径退回「去哈希前缀」的旧规则。
  final String displayBase =
      (archiveEntryPath != null && archiveEntryPath.trim().isNotEmpty)
          ? archiveEntryPath
          : webArchiveEntryDisplayName(p.basename(path));
  final ({String name, String? author}) parsed =
      LocalNovelParser.analyzeNameAuthor(displayBase);
  final LocalContentEntry entry = LocalContentEntry(
    id: path,
    title: parsed.name,
    path: path,
    kind: LocalMediaKind.text,
    addedAt: DateTime.now().millisecondsSinceEpoch,
    author: parsed.author,
    originSourceId: originSourceId,
    originContentId: originContentId,
    originFileUrl: originFileUrl,
    archivePath: archivePath,
    archiveEntryPath: archiveEntryPath,
  );
  await context.read<LocalContentManager>().add(entry);
  return entry;
}

Future<WebFileItem?> _pickFile(
  BuildContext context,
  List<WebFileItem> files,
  AppLocalizations l10n,
) {
  return showModalBottomSheet<WebFileItem>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (BuildContext ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppTokens.spaceMd,
              0,
              AppTokens.spaceMd,
              AppTokens.spaceSm,
            ),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                l10n.sourceWebFilesTitle,
                style: Theme.of(ctx).textTheme.titleMedium,
              ),
            ),
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: files.length,
              itemBuilder: (BuildContext ctx, int i) {
                final WebFileItem f = files[i];
                final bool archive = isWebArchiveFile(f.name);
                return ListTile(
                  leading: Icon(
                    archive
                        ? Icons.folder_zip_rounded
                        : Icons.description_rounded,
                  ),
                  title: Text(
                    f.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => Navigator.of(ctx).pop(f),
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}

/// 归档内多本书时选择一本（返回下标；取消为 null）。
Future<int?> _pickArchiveEntry(
  BuildContext context,
  List<NovelArchiveEntry> entries,
  AppLocalizations l10n,
) {
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (BuildContext ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppTokens.spaceMd,
              0,
              AppTokens.spaceMd,
              AppTokens.spaceSm,
            ),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                l10n.sourceWebFilesTitle,
                style: Theme.of(ctx).textTheme.titleMedium,
              ),
            ),
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: entries.length,
              itemBuilder: (BuildContext ctx, int i) => ListTile(
                leading: const Icon(Icons.menu_book_rounded),
                title: Text(
                  entries[i].displayName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => Navigator.of(ctx).pop(i),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// 下载/解压期间显示不可取消的进度弹层。
Future<T> _runWithProgress<T>(
  BuildContext context,
  AppLocalizations l10n,
  Future<T> Function() task,
) async {
  final NavigatorState navigator = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    useRootNavigator: true,
    builder: (BuildContext ctx) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: <Widget>[
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            const SizedBox(width: AppTokens.spaceMd),
            Expanded(child: Text(l10n.sourceWebFileImporting)),
          ],
        ),
      ),
    ),
  );
  try {
    return await task();
  } finally {
    // showDialog 同步压栈，任务再快也只会弹掉进度层本身。
    navigator.pop();
  }
}
