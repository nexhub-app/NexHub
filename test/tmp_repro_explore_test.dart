import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_novel_resolver.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('真实源：模拟已有 infoMap 后发现分类', () async {
    SharedPreferences.setMockInitialValues({});
    final raw = jsonDecode(await File(
            'C:/Users/yukai/Desktop/nexhub_sources_pick_2026-12-10T22-22-29-664077.json')
        .readAsString()) as List<dynamic>;
    final source = PluginConfig.fromJson(raw.first as Map<String, dynamic>);
    final resolver = ShuyuanNovelResolver();

    // 第一次：冷启动
    final first = await resolver.resolveExploreKinds(source, refresh: true);
    // ignore: avoid_print
    print('REPRO-1 items=${first.items.length} err=${first.error}');

    // 第二次：不 refresh（走 infoMap / kinds 缓存，模拟真机重复打开）
    final second = await resolver.resolveExploreKinds(source);
    // ignore: avoid_print
    print('REPRO-2 items=${second.items.length} err=${second.error}');
    for (final item in second.items.take(5)) {
      // ignore: avoid_print
      print('REPRO-2 item: ${item.kind.title}');
    }
  });
}
