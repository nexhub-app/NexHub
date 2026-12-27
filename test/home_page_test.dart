/// 主页（HomePage）行为测试：最近阅读横向滚动 + 自定义面板显隐。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/comic/models/reader_preferences.dart';
import 'package:nexhub/core/history/history_manager.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/core/services/source_repository.dart';
import 'package:nexhub/core/settings/home_layout_settings.dart';
import 'package:nexhub/core/theme/app_theme.dart';
import 'package:nexhub/core/theme/nex_expressive_theme.dart';
import 'package:nexhub/core/theme/nex_m3e.dart';
import 'package:nexhub/core/theme/nex_surface_scope.dart';
import 'package:nexhub/features/home/presentation/home_page.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _host({
  required HistoryManager history,
  required SourceRepository sources,
}) {
  return NexSurfaceScope.expressive(
    child: MaterialApp(
      theme: AppTheme.light(),
      locale: const Locale('zh'),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (BuildContext context, Widget? child) {
        return Theme(
          data: NexExpressiveTheme.resolve(
            Theme.of(context),
            expressive: true,
          ),
          child: child!,
        );
      },
      home: MultiProvider(
        providers: [
          ChangeNotifierProvider<HistoryManager>.value(value: history),
          ChangeNotifierProvider<SourceRepository>.value(value: sources),
        ],
        child: const HomePage(),
      ),
    ),
  );
}

Future<void> _seed(
  HistoryManager history,
  String id,
  String title,
  int viewedAt, {
  String? chapter,
}) {
  return history.addEntryRaw(
    HistoryEntry(
      id: id,
      title: title,
      sourceId: '',
      sourceType: SourceType.novelSource,
      viewedAt: viewedAt,
      lastChapter: chapter,
    ),
    type: SourceType.novelSource,
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(() async {
    await HomeLayoutStore.instance.reset();
  });

  testWidgets('最近阅读：横向滚动展示历史，卡片可点击跳转', (tester) async {
    final HistoryManager history = HistoryManager(backend: InMemoryBackend());
    await _seed(history, 'w1', '作品甲', 3000, chapter: '第 10 章');
    await _seed(history, 'w2', '作品乙', 2000, chapter: '第 2 章');
    final SourceRepository sources = SourceRepository(<PluginConfig>[]);

    await tester.pumpWidget(_host(history: history, sources: sources));
    await tester.pump(const Duration(milliseconds: 900));
    expect(tester.takeException(), isNull);

    expect(find.text('最近阅读'), findsOneWidget);
    expect(find.text('作品甲'), findsOneWidget);
    expect(find.text('第 10 章'), findsOneWidget);

    // 横向滚动列表。
    final ListView list = tester.widget<ListView>(
      find.byType(ListView).first,
    );
    expect(list.scrollDirection, Axis.horizontal);

    // 卡片可点击（点击进入详情由 AppNavigator 统一处理）。
    final InkWell tappable = tester.widget<InkWell>(
      find
          .ancestor(of: find.text('作品甲'), matching: find.byType(InkWell))
          .first,
    );
    expect(tappable.onTap, isNotNull);
  });

  testWidgets('自定义主页：隐藏最近阅读后主页不再显示该区块', (tester) async {
    await HomeLayoutStore.instance.reset();
    final HistoryManager history = HistoryManager(backend: InMemoryBackend());
    await _seed(history, 'w1', '作品甲', 3000, chapter: '第 10 章');
    final SourceRepository sources = SourceRepository(<PluginConfig>[]);

    tester.view.physicalSize = const Size(360 * 3, 640 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_host(history: history, sources: sources));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('最近阅读'), findsOneWidget);

    await tester.tap(find.text('自定义'));
    await tester.pumpAndSettle();
    expect(find.text('自定义主页'), findsOneWidget);

    // 第一项为最近阅读，关闭其显示开关后点「完成」。
    await tester.tap(find.byType(Switch).first);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    expect(HomeLayoutStore.instance.settings.isVisible(HomeSectionId.recent),
        isFalse);
    expect(find.text('最近阅读'), findsNothing);
    expect(find.text('作品甲'), findsNothing);
  });

  testWidgets('主页窄屏 360 宽：统计小组件使用 M3E 28 圆角', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 640 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final HistoryManager history = HistoryManager(backend: InMemoryBackend());
    final SourceRepository sources = SourceRepository(<PluginConfig>[]);
    await tester.pumpWidget(_host(history: history, sources: sources));
    await tester.pump(const Duration(milliseconds: 900));
    expect(tester.takeException(), isNull);

    final Iterable<Material> cards = tester
        .widgetList<Material>(find.byType(Material))
        .where((Material m) =>
            m.shape is RoundedRectangleBorder &&
            (m.shape! as RoundedRectangleBorder).borderRadius ==
                BorderRadius.circular(NexM3E.radiusExtraLarge));
    expect(cards, isNotEmpty);

    // 总览 / 活跃 / 节奏 三张统计卡默认都带模块切换药丸。
    expect(find.text('总览'), findsOneWidget);
    expect(find.text('活跃'), findsOneWidget);
  });
}
