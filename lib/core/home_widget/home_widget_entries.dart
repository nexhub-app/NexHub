/// 桌面卡片的取数口径：哪些历史 / 收藏 / 下载可以上卡片。
///
/// 卡片钉在系统桌面上，不打开 App 也一眼可见，所以比 App 内的书架多几层
/// 把关。HomeWidgetService（算快照）与 HomeWidgetLauncher（处理点卡跳转）
/// 都从这里取数，保证「卡片显示的」与「点卡打开的」同口径：
///
/// * 模块桶去重——影视 / 视频 / 音频共用媒体桶（[SourceType.mediaBucket]），
///   按 [SourceType.values] 逐类型取会把同一条媒体条目重复取三遍；
/// * 源可见性——源被隐藏、或被年龄限制拦截时
///   （[SourceRepository.isSourceContentHidden]）条目不上卡片。年龄限制默认
///   开启，不过滤的话成人源的作品会直接出现在桌面上；
/// * 媒体服务器条目不上「继续观看」——其详情页需要服务器登录态。
library;

import '../download/download_task.dart';
import '../favorites/favorites_manager.dart';
import '../history/history_manager.dart';
import '../models/plugin_config.dart';
import '../services/source_repository.dart';

class HomeWidgetEntries {
  HomeWidgetEntries._();

  /// 跨模块取数时遍历的模块表：每个持久化桶只出现一次。
  ///
  /// 不能直接遍历 [SourceType.values]：影视 / 视频 / 音频共用媒体桶
  /// （[SourceType.mediaBucket]），逐类型取会把同一条媒体历史 / 收藏重复取
  /// 三遍——「继续观看」整页同一部作品、「收藏 N 部」翻三倍都出在这里。
  static final List<SourceType> _modules =
      SourceType.values.map((SourceType t) => t.mediaBucket).toSet().toList();

  /// 可以上卡片的可见历史，每条只出现一次（各桶内部仍按浏览时间倒序）。
  static List<HistoryEntry> visibleHistory(
    HistoryManager history,
    SourceRepository sources,
  ) {
    // 源可见性判定只取一次查询表：逐条判定若每次都重算全部源，千源下
    // 一次刷新要多花几十到几百毫秒。
    final bool Function(String? sourceId) hidden =
        sources.contentHiddenPredicate();
    return <HistoryEntry>[
      for (final SourceType module in _modules)
        ...history.historyFor(module).where(
              (HistoryEntry e) => !hidden(e.sourceId),
            ),
    ];
  }

  /// 可以上卡片的可见收藏，每条只出现一次（各桶内部仍按收藏时间倒序）。
  static List<FavoriteEntry> visibleFavorites(
    FavoritesManager favorites,
    SourceRepository sources,
  ) {
    final bool Function(String? sourceId) hidden =
        sources.contentHiddenPredicate();
    return <FavoriteEntry>[
      for (final SourceType module in _modules)
        ...favorites.visibleFavoritesFor(module).where(
              (FavoriteEntry e) => !hidden(e.sourceId),
            ),
    ];
  }

  /// 「继续观看」候选：可见历史按浏览时间倒序，跳过媒体服务器条目。
  /// 取几条由调用方按设置裁剪；点卡跳转取的是同一份的第一条。
  static List<HistoryEntry> continueCandidates(
    HistoryManager history,
    SourceRepository sources,
  ) {
    final List<HistoryEntry> entries = <HistoryEntry>[
      for (final HistoryEntry e in visibleHistory(history, sources))
        if (e.kind != 'mediaServer') e,
    ];
    entries.sort((HistoryEntry a, HistoryEntry b) => b.viewedAt - a.viewedAt);
    return entries;
  }

  /// 下载卡展示的任务标题：活跃任务里第一个允许上卡片的任务。
  ///
  /// 全部被隐藏时返回空串（原生侧空串即不画标题）。任务数与进度是不含内容
  /// 的汇总值，由调用方照常统计。
  static String downloadTitle(
    List<DownloadTask> active,
    SourceRepository sources,
  ) {
    final bool Function(String? sourceId) hidden =
        sources.contentHiddenPredicate();
    for (final DownloadTask task in active) {
      if (!hidden(task.sourceId)) return task.title;
    }
    return '';
  }
}
