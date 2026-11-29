// 源分组存储测试（v2 模块作用域）：建组/归属/重排/改名/删除解除/折叠
// 持久化/作用域隔离/结构版本号/损坏数据容错。
import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/core/services/source_group_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<SourceGroupStore> freshStore() async {
    final SourceGroupStore store = SourceGroupStore();
    await store.load();
    return store;
  }

  test('空库：无分组、全部源未分组、默认展开', () async {
    final SourceGroupStore store = await freshStore();
    expect(store.groupsFor(SourceType.novelSource), isEmpty);
    expect(store.groupIdOf('s1'), isNull);
    expect(store.groupNameOf('s1'), isNull);
    expect(
      store.isCollapsed(SourceGroupStore.ungroupedIdFor(
          SourceType.novelSource)),
      isFalse,
    );
    expect(store.hasNoMember('anything'), isTrue);
  });

  test('建组（作用域）、归属、重排、改名往返持久化', () async {
    final SourceGroupStore store = await freshStore();
    final SourceGroup g1 =
        await store.createGroup('常用', SourceType.novelSource);
    await store.createGroup('漫画', SourceType.novelSource);
    await store.assign('s1', g1.id);
    await store.assign('s2', g1.id);
    await store.assign('s3', null); // 显式未分组 = 移除键
    expect(store.groupIdOf('s3'), isNull);
    expect(store.memberCount(g1.id), 2);
    expect(store.groupNameOf('s1'), '常用');

    // 重排：漫画提到常用前面
    final List<String> reordered =
        store.groupsFor(SourceType.novelSource).reversed
            .map((g) => g.id)
            .toList();
    await store.reorderGroups(reordered);
    expect(
      store.groupsFor(SourceType.novelSource).map((g) => g.name).toList(),
      <String>['漫画', '常用'],
    );

    // 改名 + 新实例读回（作用域保留）
    final String comicId =
        store.groupsFor(SourceType.novelSource).first.id;
    await store.renameGroup(comicId, '二次元');
    final SourceGroupStore store2 = SourceGroupStore();
    await store2.load();
    expect(
      store2.groupsFor(SourceType.novelSource).map((g) => g.name).toList(),
      <String>['二次元', '常用'],
    );
    expect(store2.groupIdOf('s1'), g1.id);
    expect(store2.memberCount(g1.id), 2);
    expect(store2.groupNameOf('s1'), '常用');
  });

  test('作用域隔离：分组与排序只在本模块生效', () async {
    final SourceGroupStore store = await freshStore();
    await store.createGroup('小说组', SourceType.novelSource);
    await store.createGroup('影视组', SourceType.animeSource);
    expect(
      store.groupsFor(SourceType.novelSource).map((g) => g.name),
      <String>['小说组'],
    );
    expect(
      store.groupsFor(SourceType.mangaSource),
      isEmpty,
    );
    // 不同模块的 order 独立递增（各组在自己模块内从 0 排起）。
    await store.createGroup('漫画组', SourceType.mangaSource);
    expect(
      store.groupsFor(SourceType.mangaSource).map((g) => g.order).toList(),
      <int>[0],
    );
    // 重排只影响同模块分组。
    final List<String> novelIds = store
        .groupsFor(SourceType.novelSource)
        .map((g) => g.id)
        .toList();
    await store.reorderGroups(novelIds.reversed.toList());
    expect(
      store.groupsFor(SourceType.novelSource).map((g) => g.name),
      <String>['小说组'],
    );
  });

  test('assign 到不存在的组被拒；重复 assign 不重复写盘', () async {
    final SourceGroupStore store = await freshStore();
    await store.assign('s1', 'ghost');
    expect(store.groupIdOf('s1'), isNull);
    final SourceGroup g =
        await store.createGroup('A', SourceType.novelSource);
    await store.assign('s1', g.id);
    await store.assign('s1', g.id); // 幂等
    expect(store.groupIdOf('s1'), g.id);
  });

  test('删除分组仅解除归属（源回未分组），折叠态一并清除', () async {
    final SourceGroupStore store = await freshStore();
    final SourceGroup g =
        await store.createGroup('临时', SourceType.novelSource);
    await store.assign('s1', g.id);
    await store.setCollapsed(g.id, true);
    await store.deleteGroup(g.id);
    expect(store.groupsFor(SourceType.novelSource), isEmpty);
    expect(store.groupIdOf('s1'), isNull);
    expect(store.isCollapsed(g.id), isFalse);

    // 删除不存在的组：无事发生
    await store.deleteGroup('ghost');
    expect(store.groupsFor(SourceType.novelSource), isEmpty);
  });

  test('折叠状态持久化（含各模块未分组段），新实例读回', () async {
    final SourceGroupStore store = await freshStore();
    final SourceGroup g =
        await store.createGroup('A', SourceType.novelSource);
    final String novelUngrouped =
        SourceGroupStore.ungroupedIdFor(SourceType.novelSource);
    final String comicUngrouped =
        SourceGroupStore.ungroupedIdFor(SourceType.mangaSource);
    await store.setCollapsed(novelUngrouped, true);
    await store.setCollapsed(g.id, true);
    await store.setCollapsed(novelUngrouped, true); // 幂等
    await store.setCollapsed(comicUngrouped, true);

    final SourceGroupStore store2 = SourceGroupStore();
    await store2.load();
    expect(store2.isCollapsed(novelUngrouped), isTrue);
    expect(store2.isCollapsed(comicUngrouped), isTrue);
    expect(store2.isCollapsed(g.id), isTrue);
    await store2.setCollapsed(novelUngrouped, false);
    expect(store2.isCollapsed(novelUngrouped), isFalse);
  });

  test('结构版本号：折叠不递增，建/改/重排/归属/删除递增', () async {
    final SourceGroupStore store = await freshStore();
    final int v0 = store.structureVersion;
    final SourceGroup g =
        await store.createGroup('A', SourceType.novelSource);
    final int v1 = store.structureVersion;
    expect(v1, greaterThan(v0));
    await store.setCollapsed(g.id, true);
    expect(store.structureVersion, v1); // 折叠不算结构变化
    await store.renameGroup(g.id, 'B');
    final int v2 = store.structureVersion;
    expect(v2, greaterThan(v1));
    await store.assign('s1', g.id);
    final int v3 = store.structureVersion;
    expect(v3, greaterThan(v2));
    await store.assign('s1', g.id); // 幂等 assign 不递增
    expect(store.structureVersion, v3);
    await store.reorderGroups([g.id]);
    expect(store.structureVersion, greaterThan(v3));
    await store.deleteGroup(g.id);
    expect(store.structureVersion, greaterThan(v3 + 1));
  });

  test('损坏数据不崩，按无分组启动', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      SourceGroupStore.prefsKey: '{"groups":[{"id":"g1" "broken"}]}',
    });
    final SourceGroupStore store = await freshStore();
    expect(store.groupsFor(SourceType.novelSource), isEmpty);
    expect(store.groupIdOf('s1'), isNull);
  });
}
