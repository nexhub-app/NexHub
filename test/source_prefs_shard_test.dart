/// 按源分键存储的回归（审计 X29）。
///
/// 覆盖三件事：旧单 JSON 一次性拆分并删除、单源坏数据不牵连其它源、
/// 空值写入即删除键（避免留下空字符串占位）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/source_prefs_shard.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('迁移旧单 JSON：逐源拆到分键并删除旧键', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'legacy_v1': '{"a":{"x":"1"},"b":{"y":"2"}}',
    });
    const shard = SourcePrefsShard('ns_v2');

    expect(await shard.migrateLegacy('legacy_v1'), 2);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('legacy_v1'), isNull);
    expect(prefs.getString('ns_v2:a'), '{"x":"1"}');
    expect(prefs.getString('ns_v2:b'), '{"y":"2"}');
  });

  test('迁移旧 JSON 解析失败：丢弃旧键，不抛错', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'legacy_v1': '{not json',
    });
    const shard = SourcePrefsShard('ns_v2');

    expect(await shard.migrateLegacy('legacy_v1'), 0);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('legacy_v1'), isNull);
  });

  test('没有旧键时迁移是空操作', () async {
    const shard = SourcePrefsShard('ns_v2');
    expect(await shard.migrateLegacy('legacy_v1'), 0);
  });

  test('单源读取只碰自己的键：坏数据不影响其它源', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'ns_v2:good': '{"k":"v"}',
      'ns_v2:bad': '{not json',
    });
    const shard = SourcePrefsShard('ns_v2');

    expect(await shard.readRaw('good'), '{"k":"v"}');
    // 坏数据原样返回，由各存储自己兜成「未命中」，不抛给调用方。
    expect(await shard.readRaw('bad'), '{not json');
    expect(await shard.readRaw('missing'), isNull);
  });

  test('keys 只返回本命名空间下的源键', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'ns_v2:a': '1',
      'ns_v2:b': '2',
      'other_ns:c': '3',
      'unrelated': '4',
    });
    const shard = SourcePrefsShard('ns_v2');

    expect((await shard.keys())..sort(), <String>['a', 'b']);
  });

  test('writeRaw 空值即删除键', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{'ns_v2:a': '1'});
    const shard = SourcePrefsShard('ns_v2');

    await shard.writeRaw('a', '');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('ns_v2:a'), isNull);

    await shard.writeRaw('a', '{"k":"v"}');
    expect((await shard.readRaw('a')), '{"k":"v"}');

    await shard.remove('a');
    expect(await shard.readRaw('a'), isNull);
  });
}
