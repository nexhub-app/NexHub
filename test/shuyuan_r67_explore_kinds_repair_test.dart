/// R67 探索选项栏缓存（§188）：迁移门闩、分片迁移覆盖、clear/save 顺序、
/// viewName 的 infoMap 删除与 java 变量回写回归。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/explore_kind.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_novel_resolver.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:nexhub/features/shuyuan/shuyuan_explore_info_store.dart';
import 'package:nexhub/features/shuyuan/shuyuan_explore_kinds_store.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';
import 'package:nexhub/features/shuyuan/shuyuan_variable_store.dart';
import 'package:nexhub/features/shuyuan/source_prefs_shard.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _ns = 'shuyuan_explore_kinds_v2';
const String _legacy = 'shuyuan_explore_kinds_v1';
const String _baseUrl = 'https://r67.test';

PluginConfig _config(String viewName) {
  return ShuyuanAdapter.toPluginConfig(ShuyuanSource.fromJson(<String, dynamic>{
    'bookSourceName': '本地 R67 测试源',
    'bookSourceUrl': _baseUrl,
    'bookSourceType': 0,
    'enabled': true,
    'exploreUrl': '[{"title":"分类","url":"/a","viewName":'
        '${jsonEncode(viewName)}}]',
  }));
}

List<ExploreKind> _kinds(String title) => <ExploreKind>[
      ExploreKind(title: title, url: '/list'),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ShuyuanExploreKindsStore.resetCacheForTest();
    ShuyuanExploreInfoStore.resetCacheForTest();
    ShuyuanVariableStore.resetCacheForTest();
  });

  test('R67-01 迁移只补缺：分键已有新值不被旧单 JSON 覆盖', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      '$_ns:k': '{"v":3,"url":"/u","kinds":[{"title":"新","url":"/n"}]}',
      _legacy: '{"k":{"v":1,"url":"/old","kinds":[{"title":"旧"}]},"other":{"v":1}}',
    });
    const shard = SourcePrefsShard(_ns);

    // 只补旧键里缺失的 other；已有分键 k 保持不动。
    expect(await shard.migrateLegacy(_legacy), 1);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('$_ns:k'), contains('"新"'));
    expect(prefs.getString('$_ns:other'), isNotNull);
  });

  test('R67-01 并发 load 等待同一次迁移（不会因先前置位而读到未迁移数据）', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      _legacy: jsonEncode(<String, Object>{
        'a': <String, Object>{'v': 1, 'title': 'legacyA'},
      }),
    });
    final first = ShuyuanExploreKindsStore.load('a', exploreUrl: '/x');
    final second = ShuyuanExploreKindsStore.load('a', exploreUrl: '/x');
    await Future.wait(<Future<Object?>>[first, second]);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('$_ns:a'), isNotNull);
    expect(prefs.getString(_legacy), isNull);
  });

  test('R67-01 save 先等迁移完成，否则旧键的迟到迁移会覆盖新值', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      _legacy: jsonEncode(<String, Object>{
        'k': <String, Object>{
          'v': 1,
          'url': '/u',
          'kinds': <Object>[
            <String, Object>{'title': '旧', 'url': '/o'},
          ],
        },
      }),
    });
    // 不先 load：直接 save，旧实现不 await 迁移，旧键稍后被迁移写回覆盖它。
    await ShuyuanExploreKindsStore.save('k', '/u', _kinds('新'));
    ShuyuanExploreKindsStore.resetCacheForTest();
    final hit = await ShuyuanExploreKindsStore.load('k', exploreUrl: '/u');
    expect(hit, isNotNull);
    expect(hit!.single.title, '新');
  });

  test('R67-02 未 await 的 clear 与后续 load/save 串行：不会把新值删掉', () async {
    await ShuyuanExploreKindsStore.save('k', '/u', _kinds('旧'));

    final clearFuture = ShuyuanExploreKindsStore.clear('k');
    final miss = await ShuyuanExploreKindsStore.load('k', exploreUrl: '/u');
    expect(miss, isNull, reason: 'clear 之后紧接的 load 必须看到空缓存');

    final saveFuture = ShuyuanExploreKindsStore.save('k', '/u', _kinds('新'));
    await Future.wait(<Future<void>>[clearFuture, saveFuture]);
    // 迟到的 clear.remove 不能落在 save 写入之后。
    ShuyuanExploreKindsStore.resetCacheForTest();
    final hit = await ShuyuanExploreKindsStore.load('k', exploreUrl: '/u');
    expect(hit, isNotNull);
    expect(hit!.single.title, '新');
  });

  test('R67-03 viewName 删掉 infoMap 键后宿主同步删除并落盘', () async {
    await ShuyuanExploreInfoStore.save(_baseUrl, <String, String>{
      'prefix': 'X',
      'drop': 'Y',
    });
    final result = await ShuyuanNovelResolver().resolveExploreKinds(
      _config("infoMap.remove('drop'); infoMap.put('kept', '1'); '标签'"),
    );
    expect(result.error, isNull);
    expect(result.items.single.displayName, '标签');
    final saved = await ShuyuanExploreInfoStore.load(_baseUrl);
    expect(saved.containsKey('drop'), isFalse);
    expect(saved['kept'], '1');
  });

  test('R67-03 viewName 的 java.put 源变量回写并持久化', () async {
    final cfg = _config("java.put('vnameKey', 'pv'); '标签'");
    final result =
        await ShuyuanNovelResolver().resolveExploreKinds(cfg);
    expect(result.error, isNull);
    final vars = await ShuyuanVariableStore.load(cfg.id);
    expect(vars['__v:vnameKey'], 'pv');
  });
}
