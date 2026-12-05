/// 小说阅读中预下载器（跨类型对齐）。
///
/// 阅读进度越过阈值后，后台串行抓取后续 N 章正文并缓存：
/// - 内存 Map 提供会话内即时命中；
/// - Hive box `novel_pre_downloads` 持久化（键 = `novelId::chapterId`，
/// 值 = 块级 JSON），重开阅读器离线仍可读已预下载章节。
///
/// 缓存粒度：文本段与插图 URL（[NovelImageBlock.source] 不序列化，命中时
/// 由调用方按当前源回填防盗链 headers）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:hive/hive.dart';

import '../models/episode.dart' show Episode;
import '../models/novel_block.dart';
import '../models/plugin_config.dart' show PluginConfig;
import '../scraper/media_api_service.dart';
import '../utils/app_log.dart';

/// 预下载器（每次 new 一个实例即可；Hive box 懒打开）。
class NovelPreDownloader {
  static const String boxName = 'novel_pre_downloads';

  /// 会话内缓存：`novelId::chapterId` → 块列表。
  final Map<String, List<NovelBlock>> _memory = <String, List<NovelBlock>>{};

  /// 正在预下载的章节键集合（防止重复请求）。
  final Set<String> _inFlight = <String>{};

  /// 进行中的开盒（并发调用共用一次，避免重复打开/重复自愈）。
  static Future<Box<dynamic>>? _opening;

  Future<Box<dynamic>> _openBox() {
    if (Hive.isBoxOpen(boxName)) return Future<Box<dynamic>>.value(Hive.box(boxName));
    return _opening ??= _openAndHeal().whenComplete(() => _opening = null);
  }

  /// 打开缓存盒；读不出记录时删盒重建。
  ///
  /// 盒里可能残留本版本读不出的记录（别的版本按对象写入、或写坏的帧），
  /// Hive 打开时整盒读取失败：此后每次开盒都抛 HiveError，预下载永久失效
  /// 并反复产生未捕获异常。它只是预下载缓存，删掉重建即可；非读盘类错误
  /// 原样上抛。
  static Future<Box<dynamic>> _openAndHeal() async {
    try {
      return await _tryOpen();
    } on HiveError catch (e) {
      if (!e.message.contains('unknown typeId')) rethrow;
      AppLog.instance.w('[预下载] 缓存盒无法读取（$e），删除后重建');
      // Hive 关闭失败盒的句柄不等待；等它放完再删，免得撞上新盒的锁文件。
      await Future<void>.delayed(const Duration(milliseconds: 50));
      for (int attempt = 0; ; attempt++) {
        try {
          await Hive.deleteBoxFromDisk(boxName);
          return await _tryOpen();
        } on FileSystemException {
          // 文件仍被占用（Windows 删不掉正在打开的文件），稍等重试。
          if (attempt >= 4) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    }
  }

  /// 打开缓存盒，并收掉 Hive 对同一次失败的重复上报。
  ///
  /// Hive 开盒失败时，除了让返回的 Future 抛错，还会把同一个异常再上报
  /// 一次到未捕获异常处理器（内部用来通知并发开盒者的 Completer 没有监听
  /// 者），被全局兜底记成一次崩溃。带异常处理器的 zone 是错误边界——里面
  /// 的错误交给处理器而不交给外面的 await——所以把结果以值带出、在这里重抛。
  static Future<Box<dynamic>> _tryOpen() async {
    final Future<(Object, StackTrace)?> opened = runZonedGuarded(
          () => Hive.openBox<dynamic>(boxName).then<(Object, StackTrace)?>(
                (Box<dynamic> _) => null,
                onError: (Object e, StackTrace s) => (e, s),
              ),
          (Object _, StackTrace __) {},
        ) ??
        Future<(Object, StackTrace)?>.value();
    final (Object, StackTrace)? failure = await opened;
    if (failure != null) {
      Error.throwWithStackTrace(failure.$1, failure.$2);
    }
    return Hive.box<dynamic>(boxName);
  }

  static String _key(String novelId, String chapterId) =>
      '$novelId::$chapterId';

  /// 读取缓存（内存优先，未命中查 Hive）；未缓存返回 null。
  Future<List<NovelBlock>?> cached(String novelId, String chapterId) async {
    final String key = _key(novelId, chapterId);
    final List<NovelBlock>? mem = _memory[key];
    if (mem != null) return mem;
    try {
      final Box<dynamic> box = await _openBox();
      final Object? raw = box.get(key);
      if (raw is! String || raw.isEmpty) return null;
      final List<NovelBlock> blocks = _decode(raw);
      _memory[key] = blocks;
      return blocks;
    } on Object catch (e) {
      AppLog.instance.w('[预下载] 读取缓存失败 $key: $e');
      return null;
    }
  }

  /// 判断是否存在缓存（读盘）。
  Future<bool> has(String novelId, String chapterId) async {
    final String key = _key(novelId, chapterId);
    if (_memory.containsKey(key)) return true;
    try {
      final Box<dynamic> box = await _openBox();
      final Object? raw = box.get(key);
      return raw is String && raw.isNotEmpty;
    } on Object {
      return false;
    }
  }

  /// 后台预下载从 [startIndex] 起的至多 [count] 章（串行，失败即停）。
  ///
  /// 返回实际成功下载的章节数（跳过缓存 / 抓取失败的章不计入）。
  /// 仅在命中缓存或正在下载时跳过；静默失败（不打扰阅读），写日志备查。
  Future<int> preDownload({
    required MediaApiService service,
    required PluginConfig source,
    required String novelId,
    required List<Episode> chapters,
    required int startIndex,
    required int count,
  }) async {
    int downloaded = 0;
    for (int i = startIndex; i < chapters.length && downloaded < count; i++) {
      final Episode chapter = chapters[i];
      final String key = _key(novelId, chapter.id);
      if (_memory.containsKey(key) || _inFlight.contains(key)) {
        continue;
      }
      if (await has(novelId, chapter.id)) continue;
      _inFlight.add(key);
      try {
        final String? nextUrl =
            i + 1 < chapters.length ? chapters[i + 1].url : null;
        final List<NovelBlock> blocks = await service.fetchNovelContent(
          source,
          novelId: novelId,
          chapterUrl: chapter.url,
          nextChapterUrl: nextUrl,
        );
        _memory[key] = blocks;
        await _persist(key, blocks);
        downloaded++;
      } on Object catch (e) {
        AppLog.instance.w('[预下载] 章节抓取失败 ${chapter.title}: $e');
        break; // 连续失败不再继续，避免流量/请求风暴。
      } finally {
        _inFlight.remove(key);
      }
    }
    return downloaded;
  }

  /// 删除单章缓存（购买成功后强制重取正文；内存 + Hive 同步清理）。
  Future<void> dropChapter(String novelId, String chapterId) async {
    final String key = _key(novelId, chapterId);
    _memory.remove(key);
    try {
      final Box<dynamic> box = await _openBox();
      await box.delete(key);
    } on Object catch (e) {
      AppLog.instance.w('[预下载] 删除缓存失败 $key: $e');
    }
  }

  /// 按作品清空缓存（预下载设置关闭 / 源切换时可调用清理）。
  Future<void> clearForNovel(String novelId) async {
    _memory.removeWhere((k, _) => k.startsWith('$novelId::'));
    try {
      final Box<dynamic> box = await _openBox();
      final List<dynamic> keys = box.keys
          .where((k) => k is String && k.startsWith('$novelId::'))
          .toList();
      for (final Object k in keys) {
        await box.delete(k);
      }
    } on Object {
      // 清理失败忽略。
    }
  }

  Future<void> _persist(String key, List<NovelBlock> blocks) async {
    try {
      final Box<dynamic> box = await _openBox();
      await box.put(
        key,
        jsonEncode(blocks.map(_encode).toList()),
      );
    } on Object catch (e) {
      AppLog.instance.w('[预下载] 持久化失败 $key: $e');
    }
  }

  static Map<String, dynamic> _encode(NovelBlock block) {
    if (block is NovelImageBlock) {
      return <String, dynamic>{
        't': 'img',
        'url': block.url,
        'style': block.style,
      };
    }
    final NovelTextBlock text = block as NovelTextBlock;
    return <String, dynamic>{
      't': 'text',
      'text': text.text,
      'heading': text.isHeading,
    };
  }

  static List<NovelBlock> _decode(String raw) {
    final List<dynamic> list = jsonDecode(raw) as List<dynamic>;
    return list.map<NovelBlock>((dynamic e) {
      final Map<String, dynamic> m = e as Map<String, dynamic>;
      if (m['t'] == 'img') {
        return NovelImageBlock(
          m['url'] as String? ?? '',
          style: m['style'] as String?,
        );
      }
      return NovelTextBlock(
        m['text'] as String? ?? '',
        isHeading: m['heading'] as bool? ?? false,
      );
    }).toList();
  }
}