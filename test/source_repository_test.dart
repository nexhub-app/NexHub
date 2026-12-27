import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/core/services/source_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  group('SourceRepository', () {
    final repo = SourceRepository.fromJsonList(<Map<String, dynamic>>[
      {
        'id': 'pms_test',
        'name': 'Test Media',
        'type': 'animeSource',
        'site': {
          'domain': 'https://example.com',
          'baseUrl': 'https://example.com',
        },
        'parser': {'type': 'builtin'},
        'routes': {
          'latest': {'url': '/api.php/provide/vod/?ac=list'},
        },
        'enabled': true,
      },
      {
        'id': 'manga_test',
        'name': 'Test Manga',
        'type': 'mangaSource',
        'site': {
          'domain': 'https://m.example.com',
          'baseUrl': 'https://m.example.com',
        },
        'parser': {'type': 'builtin'},
        'routes': {},
        'enabled': false,
      },
    ]);

    test('byType filters active sources', () {
      expect(repo.byType(SourceType.animeSource), hasLength(1));
      expect(repo.byType(SourceType.mangaSource), isEmpty);
    });

    test('getById returns matching config', () {
      expect(repo.getById('pms_test')?.name, 'Test Media');
      expect(repo.getById('missing'), isNull);
    });

    test('activeSources excludes disabled', () {
      expect(repo.activeSources, hasLength(1));
    });

    test('内置新版自动覆盖过期的用户导入副本', () {
      // 用户导入过 demo 旧版（v4：无 UA、旧 CDN）→ 应被内置新版（v5）自动覆盖。
      final staleRepo = SourceRepository.fromJsonList(<Map<String, dynamic>>[
        {
          'id': 'manga_demo',
          'name': '示例漫画(旧副本)',
          'type': 'mangaSource',
          'version': 4,
          'site': {
            'domain': 'demo.example',
            'baseUrl': 'https://demo.example',
          },
          'parser': {'type': 'hybrid'},
          'routes': {},
          'enabled': true,
        },
      ]);
      staleRepo.seedBuiltinsForTest(<PluginConfig>[
        PluginConfig.fromJson(<String, dynamic>{
          'id': 'manga_demo',
          'name': '示例漫画',
          'type': 'mangaSource',
          'version': 5,
          'site': {
            'domain': 'demo.example',
            'baseUrl': 'https://demo.example',
            'userAgent': 'Mozilla/5.0 test',
          },
          'parser': {'type': 'hybrid'},
          'routes': {},
          'enabled': true,
        }),
      ]);
      final demo = staleRepo.getById('manga_demo');
      expect(demo, isNotNull);
      // 内置 v5 胜出：名称/版本/UA 均为内置新值。
      expect(demo!.version, 5);
      expect(demo.name, '示例漫画');
      expect(demo.site.userAgent, isNotEmpty);
    });

    test('用户导入的更新版本（≥内置）仍优先', () {
      // 用户导入 v99（高于内置）→ 保留用户副本。
      final freshRepo = SourceRepository.fromJsonList(<Map<String, dynamic>>[
        {
          'id': 'manga_demo',
          'name': '示例漫画(用户版)',
          'type': 'mangaSource',
          'version': 99,
          'site': {
            'domain': 'demo.example',
            'baseUrl': 'https://demo.example',
          },
          'parser': {'type': 'hybrid'},
          'routes': {},
          'enabled': true,
        },
      ]);
      freshRepo.seedBuiltinsForTest(<PluginConfig>[
        PluginConfig.fromJson(<String, dynamic>{
          'id': 'manga_demo',
          'name': '示例漫画',
          'type': 'mangaSource',
          'version': 5,
          'site': {
            'domain': 'demo.example',
            'baseUrl': 'https://demo.example',
          },
          'parser': {'type': 'hybrid'},
          'routes': {},
          'enabled': true,
        }),
      ]);
      final demo = freshRepo.getById('manga_demo');
      expect(demo, isNotNull);
      expect(demo!.version, 99);
      expect(demo.name, '示例漫画(用户版)');
    });

    test('用户编辑过（屏蔽内置）但内置更新 → 内置新版恢复展示', () async {
      // 模拟 replaceSource 编辑：内置被屏蔽 + 导入副本生效。
      final editedRepo = SourceRepository.fromJsonList(<Map<String, dynamic>>[
        {
          'id': 'manga_demo',
          'name': '示例漫画(用户改镜像)',
          'type': 'mangaSource',
          'version': 5,
          'site': {
            'domain': 'demo.example',
            'baseUrl': 'https://mirror.user.example',
          },
          'parser': {'type': 'hybrid'},
          'routes': {},
          'enabled': true,
        },
      ]);
      editedRepo.seedBuiltinsForTest(<PluginConfig>[
        PluginConfig.fromJson(<String, dynamic>{
          'id': 'manga_demo',
          'name': '示例漫画',
          'type': 'mangaSource',
          'version': 6,
          'site': {
            'domain': 'demo.example',
            'baseUrl': 'https://demo.example',
          },
          'parser': {'type': 'hybrid'},
          'routes': {},
          'enabled': true,
        }),
      ]);
      // 用户编辑过 → 内置被屏蔽。
      await editedRepo.replaceSource(editedRepo.getById('manga_demo')!);
      final demo = editedRepo.getById('manga_demo');
      // 内置 v6 > 导入 v5 → 内置新版恢复。
      expect(demo, isNotNull);
      expect(demo!.version, 6);
      expect(demo.site.baseUrl, 'https://demo.example');
    });
  });

  group('SourceRepository 结构版本与行状态', () {
    // 源管理页行级订阅的依据：页面只 select structureVersion、行只 select
    // rowStateOf。这里锁住两件事——哪些变更算「结构变更」，以及 rowStateOf
    // 与 all 对同一个源的解析始终一致。

    PluginConfig cfg(
      String id, {
      int version = 1,
      bool enabled = true,
      bool hidden = false,
      bool explore = true,
    }) =>
        PluginConfig.fromJson(<String, dynamic>{
          'id': id,
          'name': '源$id',
          'type': 'novelSource',
          'version': version,
          'site': {
            'domain': 'https://example.com',
            'baseUrl': 'https://example.com',
          },
          'parser': {'type': 'builtin'},
          'routes': {},
          'enabled': enabled,
        }).copyWith(isHidden: hidden, enabledExplore: explore);

    test('切开关 / 发现开关不算结构变更，行状态随之更新', () async {
      final repo = SourceRepository(<PluginConfig>[cfg('a'), cfg('b')]);
      final int v0 = repo.structureVersion;
      expect(repo.rowStateOf('a'),
          (enabled: true, isHidden: false, enabledExplore: true));
      await repo.setEnabled('a', false);
      expect(repo.structureVersion, v0);
      expect(repo.rowStateOf('a'),
          (enabled: false, isHidden: false, enabledExplore: true));
      await repo.setEnabledExplore('a', false);
      expect(repo.structureVersion, v0);
      expect(repo.rowStateOf('a'),
          (enabled: false, isHidden: false, enabledExplore: false));
      // 不在列表里的源：null（行回退到构建时捕获的字段）。
      expect(repo.rowStateOf('zzz'), isNull);
    });

    test('隐藏 / 排序 / 排序方式 / 增删 / 年龄拦截算结构变更', () async {
      final repo = SourceRepository(<PluginConfig>[cfg('a'), cfg('b')]);
      int v = repo.structureVersion;
      // 隐藏会改变可见集合（默认不显示隐藏源）。
      await repo.setHidden('a', true);
      expect(repo.structureVersion, ++v);
      await repo.setSourceOrder(<String>['b', 'a']);
      expect(repo.structureVersion, ++v);
      await repo.setSortMode(SourceSortMode.weight);
      expect(repo.structureVersion, ++v);
      repo.addSource(cfg('c'));
      expect(repo.structureVersion, ++v);
      repo.removeSource('c');
      expect(repo.structureVersion, ++v);
      repo.setAgeRestrictionEnabled(false);
      expect(repo.structureVersion, ++v);
    });

    test('rowStateOf 与 all 同口径：导入 / 内置叠加覆盖 / 过期副本被内置顶替', () async {
      final repo = SourceRepository(<PluginConfig>[
        cfg('imp'),
        cfg('stale', version: 1, enabled: true, explore: true),
      ]);
      repo.seedBuiltinsForTest(<PluginConfig>[
        cfg('bin'),
        cfg('stale', version: 2, enabled: false, explore: false),
        cfg('gone'),
      ]);
      void expectConsistent(String id) {
        final PluginConfig c =
            repo.all.firstWhere((PluginConfig c) => c.id == id);
        expect(
          repo.rowStateOf(id),
          (
            enabled: c.isEnabled,
            isHidden: c.isHidden,
            enabledExplore: c.enabledExplore
          ),
          reason: '$id 的行状态应与 all 一致',
        );
      }

      // 过期副本（v1）被内置新版（v2）顶替：取内置的字段。
      expectConsistent('imp');
      expectConsistent('bin');
      expectConsistent('stale');
      expect(repo.rowStateOf('stale')!.enabled, isFalse);

      await repo.setEnabled('bin', false);
      await repo.setHidden('imp', true);
      await repo.setEnabledExplore('stale', true);
      expectConsistent('imp');
      expectConsistent('bin');
      expectConsistent('stale');
      expect(repo.rowStateOf('bin')!.enabled, isFalse);
      expect(repo.rowStateOf('stale')!.enabledExplore, isTrue);

      // 重新导入同名源：addSource 重新套用用户此前的状态覆盖。
      repo.addSource(cfg('imp', enabled: true, hidden: false));
      expectConsistent('imp');
      expect(repo.rowStateOf('imp')!.isHidden, isTrue);
    });

    test('被屏蔽且无导入副本的内置源不在列表里，行状态为 null', () {
      final repo = SourceRepository(<PluginConfig>[cfg('imp')]);
      repo.seedBuiltinsForTest(<PluginConfig>[cfg('bin')]);
      expect(repo.rowStateOf('bin'), isNotNull);
      // 删除内置源 = 屏蔽；没有导入副本顶上 → 彻底消失。
      repo.removeSource('bin');
      expect(repo.all.where((PluginConfig c) => c.id == 'bin'), isEmpty);
      expect(repo.rowStateOf('bin'), isNull);
    });
  });
}
