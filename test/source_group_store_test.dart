// 源分组存储测试：建组/改名/重排/归属/删除解除/折叠持久化/损坏数据容错。
import 'package:flutter_test/flutter_test.dart';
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
    expect(store.groups, isEmpty);
    expect(store.groupIdOf('s1'), isNull);
    expect(store.groupNameOf('s1'), isNull);
    expect(store.isCollapsed(SourceGroupStore.ungroupedId), isFalse);
    expect(store.hasNoMember('anything'), isTrue);
  });

  test('建组、归属、重排、改名往返持久化', () async {
    final SourceGroupStore store = await freshStore();
    final SourceGroup g1 = await store.createGroup('常用');
    await store.createGroup('漫画');
    await store.assign('s1', g1.id);
    await store.assign('s2', g1.id);
    await store.assign('s3', null); // 显式未分组 = 移除键
    expect(store.groupIdOf('s3'), isNull);
    expect(store.memberCount(g1.id), 2);
    expect(store.groupNameOf('s1'), '常用');

    // 重排：漫画提到常用前面
    final List<String> reordered =
        store.groups.reversed.map((g) => g.id).toList();
    await store.reorderGroups(reordered);
    expect(store.groups.map((g) => g.name).toList(), <String>['漫画', '常用']);

    // 改名 + 新实例读回
    final String comicId = store.groups.first.id;
    await store.renameGroup(comicId, '二次元');
    final SourceGroupStore store2 = SourceGroupStore();
    await store2.load();
    expect(store2.groups.map((g) => g.name).toList(), <String>['二次元', '常用']);
    expect(store2.groupIdOf('s1'), g1.id);
    expect(store2.memberCount(g1.id), 2);
    expect(store2.groupNameOf('s1'), '常用');
  });

  test('assign 到不存在的组被拒；重复 assign 不重复写盘', () async {
    final SourceGroupStore store = await freshStore();
    await store.assign('s1', 'ghost');
    expect(store.groupIdOf('s1'), isNull);
    final SourceGroup g = await store.createGroup('A');
    await store.assign('s1', g.id);
    await store.assign('s1', g.id); // 幂等
    expect(store.groupIdOf('s1'), g.id);
  });

  test('删除分组仅解除归属（源回未分组），折叠态一并清除', () async {
    final SourceGroupStore store = await freshStore();
    final SourceGroup g = await store.createGroup('临时');
    await store.assign('s1', g.id);
    await store.setCollapsed(g.id, true);
    await store.deleteGroup(g.id);
    expect(store.groups, isEmpty);
    expect(store.groupIdOf('s1'), isNull);
    expect(store.isCollapsed(g.id), isFalse);

    // 删除不存在的组：无事发生
    await store.deleteGroup('ghost');
    expect(store.groups, isEmpty);
  });

  test('折叠状态持久化（含未分组段），新实例读回', () async {
    final SourceGroupStore store = await freshStore();
    final SourceGroup g = await store.createGroup('A');
    await store.setCollapsed(SourceGroupStore.ungroupedId, true);
    await store.setCollapsed(g.id, true);
    await store.setCollapsed(SourceGroupStore.ungroupedId, true); // 幂等

    final SourceGroupStore store2 = SourceGroupStore();
    await store2.load();
    expect(store2.isCollapsed(SourceGroupStore.ungroupedId), isTrue);
    expect(store2.isCollapsed(g.id), isTrue);
    await store2.setCollapsed(SourceGroupStore.ungroupedId, false);
    expect(store2.isCollapsed(SourceGroupStore.ungroupedId), isFalse);
  });

  test('损坏数据不崩，按无分组启动', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      SourceGroupStore.prefsKey: '{"groups":[{"id":"g1" "broken"}]}',
    });
    final SourceGroupStore store = await freshStore();
    expect(store.groups, isEmpty);
    expect(store.groupIdOf('s1'), isNull);
  });
}
