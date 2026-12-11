import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_novel_resolver.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('真实源：发现分类求值', () async {
    SharedPreferences.setMockInitialValues({});
    final file = File(
        'C:/Users/yukai/Desktop/nexhub_sources_pick_2026-12-10T22-22-29-664077.json');
    final raw = jsonDecode(await file.readAsString()) as List<dynamic>;
    final source = PluginConfig.fromJson(raw.first as Map<String, dynamic>);
    final shuyuan = ShuyuanAdapter.fromPluginConfig(source);
    expect(shuyuan, isNotNull);

    final resolver = ShuyuanNovelResolver();
    final result = await resolver.resolveExploreKinds(source, refresh: true);
    // ignore: avoid_print
    print('REPRO error: ${result.error}');
    // ignore: avoid_print
    print('REPRO items: ${result.items.length}');
    for (final item in result.items.take(5)) {
      // ignore: avoid_print
      print('REPRO item: ${item.kind.title} | url=${item.kind.url}');
    }
  });
}
