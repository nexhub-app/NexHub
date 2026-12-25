/// 源管理面回归（2026-11-29）：
/// - 启用/隐藏走 `copyWith` 时不再丢 CDN/图片变换/媒体域名改写；
/// - 发现可见子集拖动只重排可见项在全表中的槽位；
/// - 批量导入对结构错误/必填项缺失给出整批可见失败，不静默丢项。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/core/services/source_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _cfg(String id, {Map<String, dynamic>? selectors}) =>
    <String, dynamic>{
      'id': id,
      'name': id,
      'type': 'mangaSource',
      'site': <String, dynamic>{
        'domain': 'https://$id.test',
        'baseUrl': 'https://$id.test',
      },
      'parser': <String, dynamic>{'type': 'builtin'},
      'routes': <String, dynamic>{},
      if (selectors != null) 'selectors': selectors,
    };

void main() {
  SharedPreferences.setMockInitialValues(<String, Object>{});

  group('copyWith 保留扩展配置', () {
    test('启用开关不再清空 cdn / imageTransform / mediaHostRewrite', () {
      final config = PluginConfig.fromJson(<String, dynamic>{
        ..._cfg('pe06'),
        'cdn': <String, dynamic>{'url': '/api/cdn'},
        'imageTransform': <String, dynamic>{
          'matchHosts': <String>['img.pe06.test'],
          'decrypt': <String, dynamic>{'algo': 'aes-cbc'},
        },
        'mediaHostRewrite': <String, String>{'a.test': 'b.test'},
      });
      final toggled = config.copyWith(enabled: false, isHidden: true);
      expect(toggled.enabled, isFalse);
      expect(toggled.isHidden, isTrue);
      expect(toggled.cdn?.url, '/api/cdn');
      expect(toggled.imageTransform?.matchHosts, <String>['img.pe06.test']);
      expect(toggled.mediaHostRewrite, <String, String>{'a.test': 'b.test'});
    });
  });

  group('可见子集排序', () {
    test('只重排可见项槽位，未显示源原地不动', () async {
      final repo = SourceRepository.fromJsonList(<Map<String, dynamic>>[
        _cfg('a'),
        _cfg('b'),
        _cfg('c'),
        _cfg('d'),
      ]);
      await repo.setSourceOrder(<String>['a', 'b', 'c', 'd']);
      // 过滤视图里只看到 c、a，拖成 [c, a]。
      await repo.setVisibleSourceOrder(<String>['c', 'a']);
      expect(repo.all.map((e) => e.id).toList(), <String>['c', 'b', 'a', 'd']);
    });

    test('可见项多于全表时多余 id 追加在末尾', () async {
      final repo = SourceRepository.fromJsonList(<Map<String, dynamic>>[
        _cfg('a'),
        _cfg('b'),
      ]);
      await repo.setVisibleSourceOrder(<String>['b', 'a', 'x']);
      expect(repo.all.map((e) => e.id).toList(), <String>['b', 'a', 'x']);
    });
  });

  group('导入解析整批可见失败', () {
    test('数组里缺 baseUrl 的项会让整批报错并给出来源位置', () {
      final result = SourceRepository.parseMixedSourcesDetailed(
        '[{"bookSourceName":"好源","bookSourceUrl":"https://ok.test"},'
        '{"bookSourceName":"坏源"}]',
      );
      expect(result.hasIssues, isTrue);
      expect(result.describeIssues(), contains('第 2 项'));
      expect(result.configs, isEmpty);
    });

    test('干净数组无问题', () {
      final result = SourceRepository.parseMixedSourcesDetailed(
        '[{"bookSourceName":"A","bookSourceUrl":"https://a.test"},'
        '{"bookSourceName":"B","bookSourceUrl":"https://b.test"}]',
      );
      expect(result.hasIssues, isFalse);
      expect(result.configs.length, 2);
    });

    test('坏 JSON 报解析失败而不是静默空结果', () {
      final result = SourceRepository.parseMixedSourcesDetailed('[{');
      expect(result.hasIssues, isTrue);
      expect(result.configs, isEmpty);
    });
  });

  group('导入动作预判', () {
    Map<String, dynamic> shuyuan(String name, {int version = 1}) =>
        <String, dynamic>{
          'id': 'sy_$name',
          'name': name,
          'type': 'mangaSource',
          'version': version,
          'site': <String, dynamic>{
            'domain': 'https://$name.test',
            'baseUrl': 'https://$name.test',
          },
          'parser': <String, dynamic>{'type': 'builtin'},
          'selectors': <String, dynamic>{
            'xiaoshuo': <String, dynamic>{
              'bookSourceUrl': 'https://$name.test',
              'bookSourceName': name,
            },
          },
        };

    test('未安装 → added', () {
      final repo = SourceRepository.fromJsonList(const <Map<String, dynamic>>[]);
      expect(
        repo.classifyImport(PluginConfig.fromJson(shuyuan('a'))),
        SourceImportAction.added,
      );
    });

    test('已安装同版本 → updated；低版本 → skipped', () {
      final repo = SourceRepository.fromJsonList(const <Map<String, dynamic>>[]);
      repo.addSource(PluginConfig.fromJson(shuyuan('a', version: 2)));
      expect(
        repo.classifyImport(PluginConfig.fromJson(shuyuan('a', version: 2))),
        SourceImportAction.updated,
      );
      expect(
        repo.classifyImport(PluginConfig.fromJson(shuyuan('a', version: 1))),
        SourceImportAction.skipped,
      );
    });
  });

  group('替换保存生命周期', () {
    test('保存后刷新 lastUpdateTime，并保留启用状态覆盖', () async {
      final repo = SourceRepository.fromJsonList(const <Map<String, dynamic>>[]);
      final base = PluginConfig.fromJson(<String, dynamic>{
        'id': 'sy_edit',
        'name': 'edit',
        'type': 'mangaSource',
        'site': <String, dynamic>{
          'domain': 'https://edit.test',
          'baseUrl': 'https://edit.test',
        },
        'parser': <String, dynamic>{'type': 'builtin'},
        'selectors': <String, dynamic>{
          'xiaoshuo': <String, dynamic>{
            'bookSourceUrl': 'https://edit.test',
            'bookSourceName': 'edit',
            'lastUpdateTime': 1,
          },
        },
      });
      repo.addSource(base);
      await repo.setEnabled('sy_edit', false);
      final edited = base.copyWith(name: 'edit2');
      await repo.replaceSource(edited);
      final saved = repo.getById('sy_edit')!;
      expect(saved.name, 'edit2');
      final stamp = saved.selectors!['xiaoshuo']['lastUpdateTime'] as int;
      expect(stamp, greaterThan(1));
      expect(saved.enabled, isFalse);
    });
  });

  group('customOrder 解析', () {
    test('读取 shuyuan 源声明的 customOrder', () {
      final config = PluginConfig.fromJson(_cfg('order', selectors: {
        'xiaoshuo': <String, dynamic>{
          'bookSourceUrl': 'https://order.test',
          'bookSourceName': 'order',
          'customOrder': 42,
        },
      }));
      expect(SourceRepository.declaredCustomOrder(config), 42);
    });

    test('缺省/非正数视为未声明', () {
      expect(SourceRepository.declaredCustomOrder(
          PluginConfig.fromJson(_cfg('none'))), isNull);
      final zero = PluginConfig.fromJson(_cfg('zero', selectors: {
        'xiaoshuo': <String, dynamic>{
          'bookSourceUrl': 'https://zero.test',
          'customOrder': 0,
        },
      }));
      expect(SourceRepository.declaredCustomOrder(zero), isNull);
    });
  });

  group('导入即合并声明 customOrder（N29-13）', () {
    PluginConfig shuyuan(String id, int order) =>
        PluginConfig.fromJson(_cfg(id, selectors: {
          'xiaoshuo': <String, dynamic>{
            'bookSourceUrl': 'https://$id.test',
            'bookSourceName': id,
            'customOrder': order,
          },
        }));

    test('批量导入后按声明顺序立即生效，不用等下次启动播种', () {
      final repo = SourceRepository.fromJsonList(<Map<String, dynamic>>[]);
      final saved = repo.addSources(<PluginConfig>[
        shuyuan('late', 30),
        shuyuan('early', 10),
      ]);
      expect(saved, 2);
      expect(repo.all.map((e) => e.id).toList(), <String>['early', 'late']);
    });

    test('单个导入同样立即生效', () {
      final repo = SourceRepository.fromJsonList(<Map<String, dynamic>>[]);
      repo.addSource(shuyuan('only', 5));
      expect(repo.all.map((e) => e.id).toList(), <String>['only']);
    });

    test('已手动排序的源不被导入打断，新源追加在末尾', () async {
      final repo = SourceRepository.fromJsonList(<Map<String, dynamic>>[
        _cfg('a'),
        _cfg('b'),
      ]);
      await repo.setSourceOrder(<String>['b', 'a']);
      repo.addSource(shuyuan('c', 1));
      expect(repo.all.map((e) => e.id).toList(), <String>['b', 'a', 'c']);
    });
  });
}
