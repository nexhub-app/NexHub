/// 书源变量存储测试（P0-4）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/shuyuan_variable_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ShuyuanVariableStore.resetCacheForTest();
    ShuyuanSourceContext.resetForTest();
  });

  test('save/load 往返', () async {
    await ShuyuanVariableStore.save('src_a', {'token': 'abc', 'uid': '1'});
    final loaded = await ShuyuanVariableStore.load('src_a');
    expect(loaded, {'token': 'abc', 'uid': '1'});
  });

  test('put/get 单键与跨源隔离', () async {
    await ShuyuanVariableStore.put('src_a', 'k', 'v1');
    await ShuyuanVariableStore.put('src_b', 'k', 'v2');
    expect(await ShuyuanVariableStore.get('src_a', 'k'), 'v1');
    expect(await ShuyuanVariableStore.get('src_b', 'k'), 'v2');
    expect(await ShuyuanVariableStore.get('src_a', 'missing'), '');
  });

  test('空表保存清除条目', () async {
    await ShuyuanVariableStore.save('src_a', {'k': 'v'});
    await ShuyuanVariableStore.save('src_a', {});
    expect(await ShuyuanVariableStore.load('src_a'), isEmpty);
  });

  test('运行期镜像：未落盘的写对 peek/load 可见', () async {
    await ShuyuanVariableStore.save('src_live', {'k': 'old'});
    ShuyuanVariableStore.mirrorLive('src_live', {'k': 'new', 'extra': '1'});
    expect(ShuyuanVariableStore.peek('src_live'),
        {'k': 'new', 'extra': '1'});
    expect(await ShuyuanVariableStore.load('src_live'),
        {'k': 'new', 'extra': '1'});
    expect(await ShuyuanVariableStore.get('src_live', 'k'), 'new');
    expect(ShuyuanVariableStore.peek('src_other'), isEmpty);
  });

  test('运行期镜像为空表时覆盖缓存（删除可见）', () async {
    await ShuyuanVariableStore.save('src_live', {'k': 'v'});
    ShuyuanVariableStore.mirrorLive('src_live', {});
    expect(ShuyuanVariableStore.peek('src_live'), isEmpty);
    expect(await ShuyuanVariableStore.load('src_live'), isEmpty);
  });

  test('forget 同时清除运行期镜像', () async {
    ShuyuanVariableStore.mirrorLive('src_live', {'k': 'v'});
    await ShuyuanVariableStore.forget('src_live');
    expect(ShuyuanVariableStore.peek('src_live'), isEmpty);
    expect(await ShuyuanVariableStore.load('src_live'), isEmpty);
  });

  test('主上下文 @put 未落盘时新上下文 seed 即可见（§130.4②）', () async {
    await ShuyuanVariableStore.save('src_live', {'old': '1'});
    final main = await ShuyuanSourceContext.forSource('src_live');
    await ShuyuanSourceContext.run(main, () async {
      // @put 无书/章节对象 → 写源级变量（内存，尚未 persistIfNeeded）。
      AnalyzeRule().put('token', 'fresh');
      expect(ShuyuanVariableStore.peek('src_live')['token'], 'fresh');
      // 取图/封面解码路径：新建临时 ctx 后同步补种。
      final temp = ShuyuanSourceContext('src_live');
      ShuyuanSourceContext.seedPersistedAuth(temp);
      expect(temp.sourceVars['token'], 'fresh');
    });
    // 之后主上下文显式删掉，同步读取立即看不到旧值，也不被旧缓存回填。
    await ShuyuanSourceContext.run(main, () async {
      AnalyzeRule().put('token', null);
      expect(ShuyuanVariableStore.peek('src_live').containsKey('token'), isFalse);
      final temp = ShuyuanSourceContext('src_live');
      ShuyuanSourceContext.seedPersistedAuth(temp);
      expect(temp.sourceVars.containsKey('token'), isFalse);
    });
  });
}
