/// 桌面卡片取数口径测试（HomeWidgetEntries）。
///
/// 两条回归：
/// * 模块桶去重——影视 / 视频 / 音频共用媒体桶（[SourceType.mediaBucket]），按
///   [SourceType.values] 逐类型取会把同一条媒体历史 / 收藏重复取三遍；
/// * 源可见性——年龄限制默认开启，卡片若不按源过滤，成人源的作品会直接出现在
///   系统桌面上（App 内书架历史早有这层过滤，卡片此前漏了）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/comic/models/reader_preferences.dart';
import 'package:nexhub/core/download/download_task.dart';
import 'package:nexhub/core/favorites/favorites_manager.dart';
import 'package:nexhub/core/history/history_manager.dart';
import 'package:nexhub/core/home_widget/home_widget_entries.dart';
import 'package:nexhub/core/models/media_item.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/core/services/source_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// `HomeWidgetSettings.continueLimit` 的默认值，大卡就取这么多条。
const int defaultLimit = 4;

Map<String, dynamic> _source(String id, String type, {String? ageRating}) =>
    <String, dynamic>{
      'id': id,
      'name': id,
      'type': type,
      if (ageRating != null) 'ageRating': ageRating,
      'site': <String, dynamic>{
        'domain': 'https://$id.example.com',
        'baseUrl': 'https://$id.example.com',
      },
      'parser': <String, dynamic>{'type': 'builtin'},
      'routes': <String, dynamic>{},
      'enabled': true,
    };

/// 六个源：普通视频 / 成人影视 / 普通漫画 / 普通小说 / 成人小说 / 用来测
/// 「隐藏源」的小说。
SourceRepository _repo() =>
    SourceRepository.fromJsonList(<Map<String, dynamic>>[
      _source('video_normal', 'videoSource'),
      _source('anime_r18', 'animeSource', ageRating: 'mature'),
      _source('manga_normal', 'mangaSource'),
      _source('novel_normal', 'novelSource'),
      _source('novel_r18', 'novelSource', ageRating: 'mature'),
      _source('novel_hidden', 'novelSource'),
    ]);

/// 写一条带明确浏览时间的历史（[sourceId] 为空 = 本地 / 导入内容）。
Future<void> _seed(
  HistoryManager history,
  String id,
  SourceType type,
  int viewedAt, {
  String? sourceId,
  String? kind,
}) =>
    history.addEntryRaw(
      HistoryEntry(
        id: id,
        title: id,
        sourceId: sourceId,
        sourceType: type,
        viewedAt: viewedAt,
        kind: kind,
      ),
      type: type,
    );

DownloadTask _task(String id, {String? sourceId}) => DownloadTask(
      id: id,
      title: '任务_$id',
      sourceType: SourceType.videoSource,
      contentId: id,
      format: DownloadFormat.video,
      sourceId: sourceId,
      createdAt: 0,
    );

void main() {
  setUp(() {
    // setHidden 会把源状态覆盖写进 SharedPreferences。
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('模块桶去重', () {
    late HistoryManager history;
    late FavoritesManager favorites;
    late SourceRepository repo;

    setUp(() {
      history = HistoryManager(backend: InMemoryBackend());
      favorites = FavoritesManager(backend: InMemoryBackend());
      repo = _repo();
    });

    test('继续观看候选里每条媒体历史只出现一次', () async {
      // 三种媒体成员类型走真实写入路径，全部落进同一个媒体桶。
      await history.addHistory(
        const MediaItem(id: 'v1', title: '视频源作品', sourceId: 'video_src'),
        sourceType: SourceType.videoSource,
      );
      await history.addHistory(
        const MediaItem(id: 'a1', title: '影视源作品', sourceId: 'anime_src'),
        sourceType: SourceType.animeSource,
      );
      await history.addHistory(
        const MediaItem(id: 'au1', title: '音频源作品', sourceId: 'audio_src'),
        sourceType: SourceType.audioSource,
      );
      await history.addHistory(
        const MediaItem(id: 'm1', title: '漫画', sourceId: 'manga_src'),
        sourceType: SourceType.mangaSource,
      );
      await history.addHistory(
        const MediaItem(id: 'n1', title: '小说', sourceId: 'novel_src'),
        sourceType: SourceType.novelSource,
      );

      // 回归前提：三个成员类型读到的是同一份媒体历史。
      final Set<String> mediaBucketIds =
          history.historyFor(SourceType.animeSource).map((e) => e.id).toSet();
      expect(
        history.historyFor(SourceType.videoSource).map((e) => e.id).toSet(),
        mediaBucketIds,
      );
      expect(
        history.historyFor(SourceType.audioSource).map((e) => e.id).toSet(),
        mediaBucketIds,
      );

      final List<String> candidates =
          HomeWidgetEntries.continueCandidates(history, repo)
              .map((e) => e.id)
              .toList();
      expect(candidates, unorderedEquals(['v1', 'a1', 'au1', 'm1', 'n1']));

      // 卡片实际取的前 N 条：修复前每条媒体历史占三个槽位。
      final List<String> shown = candidates.take(defaultLimit).toList();
      expect(shown, hasLength(defaultLimit));
      expect(shown.toSet(), hasLength(defaultLimit));
    });

    test('继续观看候选按浏览时间倒序，跳过已清空（软删除）与媒体服务器条目', () async {
      await _seed(history, 'old_media', SourceType.videoSource, 1000);
      await _seed(history, 'new_manga', SourceType.mangaSource, 5000);
      await _seed(history, 'mid_novel', SourceType.novelSource, 3000);
      await _seed(history, 'old_novel', SourceType.novelSource, 2000);
      await _seed(
        history,
        'server',
        SourceType.animeSource,
        9000,
        kind: 'mediaServer',
      );
      await history.markHidden('old_novel', sourceType: SourceType.novelSource);

      expect(
        HomeWidgetEntries.continueCandidates(history, repo).map((e) => e.id),
        ['new_manga', 'mid_novel', 'old_media'],
      );
    });

    test('媒体收藏每条只出现一次', () async {
      await favorites.toggleFavorite(
        const MediaItem(id: 'v1', title: '视频源作品'),
        type: SourceType.videoSource,
      );
      await favorites.toggleFavorite(
        const MediaItem(id: 'n1', title: '小说'),
        type: SourceType.novelSource,
      );

      // 修复前：媒体收藏被数三遍，这里是 [v1, v1, v1, n1]。
      expect(
        HomeWidgetEntries.visibleFavorites(favorites, repo).map((e) => e.id),
        ['v1', 'n1'],
      );
    });
  });

  group('源可见性（年龄限制 / 隐藏源）', () {
    late HistoryManager history;
    late FavoritesManager favorites;
    late SourceRepository repo;

    /// 卡片「继续观看」候选的 id 列表（按展示顺序）。
    List<String> shown() => HomeWidgetEntries.continueCandidates(history, repo)
        .map((e) => e.id)
        .toList();

    /// 可以上卡片的收藏 id 列表。
    List<String> shownFavorites() =>
        HomeWidgetEntries.visibleFavorites(favorites, repo)
            .map((e) => e.id)
            .toList();

    setUp(() {
      history = HistoryManager(backend: InMemoryBackend());
      favorites = FavoritesManager(backend: InMemoryBackend());
      repo = _repo();
    });

    test('年龄限制开启（默认）：成人源的历史不上卡片，哪怕是最近看的那一部', () async {
      // 回归前提：年龄限制默认开启。
      expect(repo.ageRestrictionEnabled, isTrue);

      await _seed(history, 'local', SourceType.mangaSource, 1000);
      await _seed(
        history,
        'video_ok',
        SourceType.videoSource,
        3000,
        sourceId: 'video_normal',
      );
      await _seed(
        history,
        'manga_ok',
        SourceType.mangaSource,
        5000,
        sourceId: 'manga_normal',
      );
      await _seed(
        history,
        'r18_newest',
        SourceType.animeSource,
        9000,
        sourceId: 'anime_r18',
      );

      // 修复前：r18_newest 是最新一条，直接占据卡片第一页（标题 + 封面 +
      // 卡片背景图都取它）。
      expect(shown(), ['manga_ok', 'video_ok', 'local']);
    });

    test('关闭年龄限制后成人源条目恢复，重新开启后再次隐藏', () async {
      await _seed(
        history,
        'r18_newest',
        SourceType.animeSource,
        9000,
        sourceId: 'anime_r18',
      );
      await _seed(
        history,
        'video_ok',
        SourceType.videoSource,
        3000,
        sourceId: 'video_normal',
      );

      expect(shown(), ['video_ok']);

      repo.setAgeRestrictionEnabled(false);
      expect(shown(), ['r18_newest', 'video_ok']);

      repo.setAgeRestrictionEnabled(true);
      expect(shown(), ['video_ok']);
    });

    test('源在源管理里被隐藏时条目不上卡片，取消隐藏后恢复', () async {
      await _seed(
        history,
        'video_newest',
        SourceType.videoSource,
        9000,
        sourceId: 'video_normal',
      );
      await _seed(
        history,
        'manga_ok',
        SourceType.mangaSource,
        3000,
        sourceId: 'manga_normal',
      );

      await repo.setHidden('video_normal', true);
      expect(shown(), ['manga_ok']);

      await repo.setHidden('video_normal', false);
      expect(shown(), ['video_newest', 'manga_ok']);
    });

    test('源已卸载（无法判定分级）与无源的条目保持可见，与书架历史一致', () async {
      await _seed(
        history,
        'orphan',
        SourceType.novelSource,
        3000,
        sourceId: 'src_uninstalled',
      );
      await _seed(history, 'local', SourceType.novelSource, 2000);

      expect(shown(), ['orphan', 'local']);
    });

    test('成人源与隐藏源的收藏不上追更卡，关闭年龄限制后成人源收藏恢复', () async {
      await favorites.toggleFavorite(
        const MediaItem(
          id: 'fav_ok',
          title: '普通小说',
          sourceId: 'novel_normal',
        ),
        type: SourceType.novelSource,
      );
      await favorites.toggleFavorite(
        const MediaItem(
          id: 'fav_r18',
          title: '成人小说',
          sourceId: 'novel_r18',
        ),
        type: SourceType.novelSource,
      );
      await favorites.toggleFavorite(
        const MediaItem(
          id: 'fav_hidden',
          title: '待隐藏的小说',
          sourceId: 'novel_hidden',
        ),
        type: SourceType.novelSource,
      );
      await repo.setHidden('novel_hidden', true);

      // 回归前提：三个源各有一条收藏。修复前成人源与隐藏源的收藏都会上卡片
      // （「收藏 N 部」与最近收藏标题）。
      expect(favorites.favoritesFor(SourceType.novelSource), hasLength(3));
      expect(shownFavorites(), ['fav_ok']);

      repo.setAgeRestrictionEnabled(false);
      expect(shownFavorites(), unorderedEquals(['fav_ok', 'fav_r18']));
    });

    test('下载卡标题跳过成人源与隐藏源的任务，全部被隐藏时不给标题', () async {
      await repo.setHidden('novel_hidden', true);

      expect(
        HomeWidgetEntries.downloadTitle(<DownloadTask>[
          _task('t_r18', sourceId: 'anime_r18'),
          _task('t_hidden', sourceId: 'novel_hidden'),
          _task('t_ok', sourceId: 'video_normal'),
        ], repo),
        '任务_t_ok',
      );
      // 没有源（本地 / 导入内容）或源已卸载的任务照常展示。
      expect(
        HomeWidgetEntries.downloadTitle(<DownloadTask>[_task('t_local')], repo),
        '任务_t_local',
      );
      expect(
        HomeWidgetEntries.downloadTitle(<DownloadTask>[
          _task('t_r18', sourceId: 'anime_r18'),
          _task('t_hidden', sourceId: 'novel_hidden'),
        ], repo),
        '',
      );
    });
  });
}
