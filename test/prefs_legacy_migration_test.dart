/// 单键大值存储的一次性迁移（鸿蒙缺陷账 A10 收尾）：旧版本把 RSS 订阅 /
/// RSS 文章缓存 / 按剧集播放器设置 / 线路记忆放在 shared_preferences，现改存
/// 独立 JSON 文件；首次读取时旧值必须能搬过来，且升级不丢数据。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/comic/models/reader_preferences.dart';
import 'package:nexhub/core/rss/rss_article_store.dart';
import 'package:nexhub/core/rss/rss_manager.dart';
import 'package:nexhub/core/settings/player_settings.dart';
import 'package:nexhub/core/storage/file_prefs_backend.dart';
import 'package:nexhub/core/storage/legacy_prefs_migration.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 文件后端的纯内存替身：`is FilePrefsBackend` 为真（会触发迁移分支），
/// 但不碰 path_provider，`flutter test` 下可用。
class _MemFileBackend extends FilePrefsBackend {
  final Map<String, String> store = <String, String>{};

  @override
  Future<String?> get(String key) async => store[key];

  @override
  Future<void> set(String key, String value) async {
    store[key] = value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('通用迁移：文件后端为空时搬入旧偏好值，二次读取不再回旧键', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{'big_v1': '老数据'});
    final backend = _MemFileBackend();
    final first = await migrateLegacyPrefsValue(
      backend: backend,
      key: 'big_v1',
      tag: '测试',
    );
    expect(first, '老数据');
    expect(backend.store['big_v1'], '老数据');

    // 旧键被改也不影响（之后以文件为准）。
    SharedPreferences.setMockInitialValues(<String, Object>{'big_v1': '新出现'});
    final second = await migrateLegacyPrefsValue(
      backend: backend,
      key: 'big_v1',
      tag: '测试',
    );
    expect(second, '老数据');
  });

  test('非文件后端不迁移（测试/自定义后端保持原语义）', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{'k': 'v'});
    final backend = InMemoryBackend();
    expect(
      await migrateLegacyPrefsValue(backend: backend, key: 'k', tag: '测试'),
      isNull,
    );
    expect(await backend.get('k'), isNull);
  });

  test('RSS 订阅与分组：旧偏好键搬到文件后 init 能读到', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'rss_feeds_v1': jsonEncode(<Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'f1',
          'title': '旧订阅',
          'url': 'https://example.com/feed.xml',
        },
      ]),
      'rss_groups_v1': jsonEncode(<String>['旧分组']),
    });
    final manager = RssManager(backend: _MemFileBackend());
    await manager.init();
    expect(manager.feeds.single.title, '旧订阅');
    expect(manager.allGroups, contains('旧分组'));
  });

  test('RSS 文章缓存：旧偏好键搬到文件后 init 能读到条目', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'rss_feed_cache_v1': jsonEncode(<String, dynamic>{
        'f1': <Map<String, dynamic>>[
          <String, dynamic>{'title': '旧文章', 'url': 'https://example.com/a'},
        ],
      }),
    });
    final backend = _MemFileBackend();
    final store = RssArticleStore.instance..useBackendForTest(backend);
    addTearDown(() => store.useBackendForTest(_MemFileBackend()));
    await store.init();
    expect(store.getFeedItems('f1').single.title, '旧文章');
    expect(backend.store.containsKey('rss_feed_cache_v1'), isTrue);
  });

  test('按剧集播放器设置：旧偏好键搬入后覆盖字段可读', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'episode_player_settings_v1': jsonEncode(<String, dynamic>{
        'item1': <String, dynamic>{'playbackSpeed': 1.75},
      }),
    });
    final store = EpisodePlayerSettingsStore(backend: _MemFileBackend());
    expect(await store.loadOverrides('item1'), <String, dynamic>{
      'playbackSpeed': 1.75,
    });
  });

  test('线路记忆：旧偏好键搬入后取值正常', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'episode_line_selection_v1': jsonEncode(<String, dynamic>{
        'src::ep1': '备用线路',
      }),
    });
    final store = LineSelectionStore(backend: _MemFileBackend());
    expect(await store.getSelectedLine('src', 'ep1'), '备用线路');
  });
}
