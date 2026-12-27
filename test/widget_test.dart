import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/download/download_file_system.dart';
import 'package:nexhub/core/download/download_manager.dart';
import 'package:nexhub/core/download/download_storage.dart';
import 'package:nexhub/core/favorites/favorites_manager.dart';
import 'package:nexhub/core/history/history_manager.dart';
import 'package:nexhub/core/local/local_content_manager.dart';
import 'package:nexhub/core/locale/locale_controller.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/core/resolver/resolver_registry.dart';
import 'package:nexhub/core/rss/rss_manager.dart';
import 'package:nexhub/core/scraper/media_api_service.dart';
import 'package:nexhub/core/services/source_repository.dart';
import 'package:nexhub/core/theme/theme_controller.dart';
import 'package:nexhub/core/widgets/app_nav_bar.dart';
import 'package:nexhub/features/home/presentation/home_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('HomeScreen renders bottom nav and browse page',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});

    final registry = ResolverRegistry.instance;
    final mediaService = MediaApiService(registry);
    final sourceRepo = SourceRepository(<PluginConfig>[]);
    final fs = InMemoryFileSystem();
    final storage = DownloadStorage();
    final downloadManager = DownloadManager(
      storage: storage,
      fs: fs,
      service: mediaService,
      sourceRepo: sourceRepo,
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController(),
          ),
          ChangeNotifierProvider<LocaleController>(
            create: (_) => LocaleController(),
          ),
          ChangeNotifierProvider<SourceRepository>.value(value: sourceRepo),
          Provider<ResolverRegistry>.value(value: registry),
          Provider<MediaApiService>.value(value: mediaService),
          ChangeNotifierProvider<DownloadManager>.value(value: downloadManager),
          ChangeNotifierProvider<FavoritesManager>(
            create: (_) => FavoritesManager(),
          ),
          ChangeNotifierProvider<HistoryManager>(
            create: (_) => HistoryManager(),
          ),
          ChangeNotifierProvider<LocalContentManager>(
            create: (_) => LocalContentManager(),
          ),
          ChangeNotifierProvider<RssManager>(
            create: (_) => RssManager(),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(useMaterial3: true),
          home: const HomeScreen(),
        ),
      ),
    );

    // 主框架背景是持续的流动氛围渐变，不能 pumpAndSettle（会一直等待下一帧）；
    // 固定推进一段时间，等待首屏结构与入场动画稳定即可。
    await tester.pump(const Duration(milliseconds: 600));

    // AppNavBar 替代裸 NavigationBar，移动端用自定义控件渲染。
    expect(find.byType(AppNavBar), findsOneWidget);
    expect(find.text('主页'), findsWidgets);

    // 消费 HomeScreen 启动后延迟 8 秒的 Star 提醒判定定时器，避免测试结束时留下 pending timer。
    await tester.pump(const Duration(seconds: 9));
    await tester.pump();
  });
}
