import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/comic/models/reader_preferences.dart';
import 'package:nexhub/core/settings/home_layout_settings.dart';

void main() {
  group('HomeLayoutSettings', () {
    test('默认顺序：最近阅读 → 统计四块 → 工具栏，全部可见', () {
      const HomeLayoutSettings s = HomeLayoutSettings();
      expect(s.order, HomeLayoutSettings.defaultOrder);
      expect(s.visibleOrder, <HomeSectionId>[
        HomeSectionId.recent,
        HomeSectionId.statsOverview,
        HomeSectionId.statsActivity,
        HomeSectionId.statsPace,
        HomeSectionId.statsTrend,
        HomeSectionId.tools,
      ]);
    });

    test('fromJson：忽略未知 id 与旧字段、去重、缺失项按默认顺序补齐', () {
      final HomeLayoutSettings s = HomeLayoutSettings.fromJson(<String, dynamic>{
        'order': <String>['tools', 'unknown', 'recent', 'tools'],
        'hidden': <String>['statsTrend', 'bogus'],
        // 旧版字段（统计模块切换已取消）应被静默忽略。
        'statsTypes': <String, String>{'statsTrend': 'comic'},
      });
      expect(s.order.first, HomeSectionId.tools);
      expect(s.order[1], HomeSectionId.recent);
      expect(s.order.toSet(), HomeSectionId.values.toSet());
      expect(s.order.length, HomeSectionId.values.length);
      expect(s.isVisible(HomeSectionId.statsTrend), isFalse);
      expect(s.hidden, <HomeSectionId>{HomeSectionId.statsTrend});
    });

    test('toJson / fromJson 往返一致', () {
      const HomeLayoutSettings s = HomeLayoutSettings(
        order: <HomeSectionId>[
          HomeSectionId.tools,
          HomeSectionId.recent,
          HomeSectionId.statsTrend,
          HomeSectionId.statsPace,
          HomeSectionId.statsActivity,
          HomeSectionId.statsOverview,
        ],
        hidden: <HomeSectionId>{HomeSectionId.statsPace},
      );
      final HomeLayoutSettings back = HomeLayoutSettings.fromJson(s.toJson());
      expect(back, s);
    });
  });

  group('HomeLayoutStore', () {
    late InMemoryBackend backend;
    late HomeLayoutStore store;

    setUp(() {
      backend = InMemoryBackend();
      store = HomeLayoutStore(backend: backend);
    });

    test('setOrder 重排并持久化，缺失 id 自动补齐', () async {
      await store.setOrder(<HomeSectionId>[
        HomeSectionId.tools,
        HomeSectionId.recent,
      ]);
      expect(store.settings.order.take(2), <HomeSectionId>[
        HomeSectionId.tools,
        HomeSectionId.recent,
      ]);
      expect(store.settings.order.length, HomeSectionId.values.length);

      final HomeLayoutStore restored = HomeLayoutStore(backend: backend);
      await restored.load();
      expect(restored.settings.order, store.settings.order);
    });

    test('setVisible 隐藏 / 显示，隐藏项保留在顺序里', () async {
      await store.setVisible(HomeSectionId.recent, false);
      expect(store.settings.isVisible(HomeSectionId.recent), isFalse);
      expect(store.settings.order.contains(HomeSectionId.recent), isTrue);
      expect(
        store.settings.visibleOrder.contains(HomeSectionId.recent),
        isFalse,
      );

      final HomeLayoutStore restored = HomeLayoutStore(backend: backend);
      await restored.load();
      expect(restored.settings.isVisible(HomeSectionId.recent), isFalse);

      await store.setVisible(HomeSectionId.recent, true);
      expect(store.settings.isVisible(HomeSectionId.recent), isTrue);
    });

    test('reset 恢复默认并通知监听者', () async {
      var notified = 0;
      store.addListener(() => notified++);
      await store.setOrder(<HomeSectionId>[
        HomeSectionId.tools,
        HomeSectionId.recent,
      ]);
      await store.setVisible(HomeSectionId.statsTrend, false);
      await store.reset();
      expect(store.settings, const HomeLayoutSettings());
      expect(notified, greaterThanOrEqualTo(3));
    });

    test('损坏 JSON 回落默认值', () async {
      await backend.set('home_layout_v1', '{not-json');
      final HomeLayoutStore restored = HomeLayoutStore(backend: backend);
      await restored.load();
      expect(restored.settings, const HomeLayoutSettings());
    });
  });
}
