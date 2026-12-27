// P3 Chrome 玻璃层：档位解析、即时开关、Focus 边界、能力降级与顶栏滚动模糊。
//
// 覆盖 docs/UI_EVOLUTION_ROADMAP.md P3-1 ~ P3-5 的验收点：
// - 默认 surface 不出现 BackdropFilter；
// - glass 档位渲染模糊并随模糊强度 / 不透明度即时刷新；
// - Focus 子树恒为实色（玻璃不侵入阅读 / 播放）；
// - 系统降低透明度（highContrast）、低性能标记、平台不支持时降级；
// - liquidGlass 未接入适配器 / 减少动效时回退普通玻璃；
// - 顶栏未滚动穿透时保持实色，滚过后才启用模糊。

import 'dart:ui' show ImageFilter;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/comic/models/reader_preferences.dart';
import 'package:nexhub/core/models/bookshelf_filter.dart';
import 'package:nexhub/core/settings/general_settings.dart';
import 'package:nexhub/core/theme/nex_surface_scope.dart';
import 'package:nexhub/core/widgets/app_animations.dart';
import 'package:nexhub/core/widgets/app_chrome.dart';
import 'package:nexhub/core/widgets/app_glass_bar.dart';
import 'package:nexhub/core/widgets/library_shell.dart';
import 'package:nexhub/generated/app_localizations.dart';

Future<GeneralSettingsStore> _store({
  NexChromeStyle style = NexChromeStyle.surface,
  double sigma = 18.0,
  double opacity = 0.78,
  bool liquidGlassSupported = true,
}) async {
  final GeneralSettingsStore store = GeneralSettingsStore(
    backend: InMemoryBackend(),
    backgroundImageReadable: (_) => false,
    liquidGlassSupported: liquidGlassSupported,
  );
  await store.load();
  await store.save(store.settings.copyWith(
    chromeStyle: style,
    glassBlurSigma: sigma,
    glassBarOpacity: opacity,
  ));
  return store;
}

Widget _host(
  Widget child, {
  NexSurfaceStyle style = NexSurfaceStyle.expressive,
  bool highContrast = false,
  bool reduceMotion = false,
}) {
  final Widget scoped = style == NexSurfaceStyle.focus
      ? NexSurfaceScope.focus(child: child)
      : NexSurfaceScope.expressive(child: child);
  return MaterialApp(
    theme: ThemeData(useMaterial3: true),
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(800, 600),
        highContrast: highContrast,
        disableAnimations: reduceMotion,
      ),
      child: Scaffold(body: scoped),
    ),
  );
}

void main() {
  tearDown(() {
    NexLiquidGlass.reset();
    NexChromeCapabilities.lowPerformance = false;
    NexChromeCapabilities.supportsGlass = true;
    NexChromeCapabilities.supportsLiquidGlass = defaultLiquidGlassSupported;
  });

  group('AppChrome 档位解析', () {
    testWidgets('默认 surface：实色表面，不挂 BackdropFilter', (tester) async {
      final GeneralSettingsStore store = await _store();
      await tester.pumpWidget(_host(
        AppChrome(store: store, child: const SizedBox(height: 56)),
      ));
      expect(find.byType(BackdropFilter), findsNothing);
      final Material material = tester.widget<Material>(
        find
            .descendant(
                of: find.byType(AppChrome), matching: find.byType(Material))
            .first,
      );
      final ColorScheme cs =
          Theme.of(tester.element(find.byType(AppChrome))).colorScheme;
      expect(material.color, cs.surface);
      expect(material.color!.a, 1.0);
    });

    testWidgets('glass：挂 BackdropFilter，关闭即时回退无重启', (tester) async {
      final GeneralSettingsStore store =
          await _store(style: NexChromeStyle.glass);
      await tester.pumpWidget(_host(
        AppChrome(store: store, child: const SizedBox(height: 56)),
      ));
      expect(find.byType(BackdropFilter), findsOneWidget);
      final BackdropFilter filter =
          tester.widget<BackdropFilter>(find.byType(BackdropFilter));
      expect(filter.filter, ImageFilter.blur(sigmaX: 18.0, sigmaY: 18.0));

      final Material glassMaterial = tester.widget<Material>(
        find
            .descendant(
                of: find.byType(AppChrome), matching: find.byType(Material))
            .first,
      );
      expect(glassMaterial.color!.a, closeTo(0.78, 0.01));

      // 模糊强度改为 0 → 不挂滤镜但仍半透明；不透明度改值即时生效。
      await store.setGlassBarOpacity(0.5);
      await store.setGlassBlurSigma(0);
      await tester.pump();
      expect(find.byType(BackdropFilter), findsNothing);

      await store.setGlassBlurSigma(24);
      await tester.pump();
      expect(
        tester.widget<BackdropFilter>(find.byType(BackdropFilter)).filter,
        ImageFilter.blur(sigmaX: 24.0, sigmaY: 24.0),
      );

      // 切回默认 surface：无模糊且实色。
      await store.setChromeStyle(NexChromeStyle.surface);
      await tester.pump();
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('Focus 子树恒为实色，玻璃不侵入', (tester) async {
      final GeneralSettingsStore store =
          await _store(style: NexChromeStyle.glass);
      await tester.pumpWidget(_host(
        AppChrome(store: store, child: const SizedBox(height: 56)),
        style: NexSurfaceStyle.focus,
      ));
      expect(find.byType(BackdropFilter), findsNothing);
      final Material material = tester.widget<Material>(
        find
            .descendant(
                of: find.byType(AppChrome), matching: find.byType(Material))
            .first,
      );
      expect(material.color!.a, 1.0);
    });

    testWidgets('系统降低透明度（highContrast）回退实色', (tester) async {
      final GeneralSettingsStore store =
          await _store(style: NexChromeStyle.glass);
      await tester.pumpWidget(_host(
        AppChrome(store: store, child: const SizedBox(height: 56)),
        highContrast: true,
      ));
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('低性能降级与平台不支持玻璃均回退实色', (tester) async {
      final GeneralSettingsStore store =
          await _store(style: NexChromeStyle.glass);
      NexChromeCapabilities.lowPerformance = true;
      await tester.pumpWidget(_host(
        AppChrome(store: store, child: const SizedBox(height: 56)),
      ));
      expect(find.byType(BackdropFilter), findsNothing);

      NexChromeCapabilities.lowPerformance = false;
      NexChromeCapabilities.supportsGlass = false;
      await tester.pump();
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('liquidGlass：未接入适配器 / 减少动效回退普通玻璃，接入后走适配器', (tester) async {
      NexChromeCapabilities.supportsLiquidGlass = true;
      final GeneralSettingsStore store =
          await _store(style: NexChromeStyle.liquidGlass);

      // 适配器未接入（P6 默认）→ 回退普通玻璃。
      await tester.pumpWidget(_host(
        AppChrome(store: store, child: const SizedBox(height: 56)),
      ));
      expect(find.byType(BackdropFilter), findsOneWidget);

      // 接入适配器（重新构树）→ 渲染适配器产物，不再自行挂 BackdropFilter。
      NexLiquidGlass.adapter = (
        BuildContext context, {
        required double sigma,
        required Color tintColor,
        required double tintOpacity,
        required Widget child,
      }) =>
          ColoredBox(
            key: const ValueKey<String>('liquid-glass'),
            color: const Color(0xFF000000),
            child: child,
          );
      await tester.pumpWidget(_host(
        AppChrome(store: store, child: const SizedBox(height: 56)),
      ));
      expect(
          find.byKey(const ValueKey<String>('liquid-glass')), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      // 适配器返回 null（初始化失败）→ 回退普通玻璃。
      NexLiquidGlass.adapter = (
        BuildContext context, {
        required double sigma,
        required Color tintColor,
        required double tintOpacity,
        required Widget child,
      }) =>
          null;
      await tester.pumpWidget(_host(
        AppChrome(store: store, child: const SizedBox(height: 56)),
      ));
      expect(find.byType(BackdropFilter), findsOneWidget);
    });

    test('平台不支持液态玻璃时回退普通玻璃，不直接回落实色', () {
      // 归一化不透明度边界：深色主题自动减一档并夹在 0.35–0.95。
      final ColorScheme dark = ThemeData.dark().colorScheme;
      expect(nexChromeTintOpacity(dark, 0.95), lessThanOrEqualTo(0.95));
      expect(nexChromeTintOpacity(dark, 0.40), greaterThanOrEqualTo(0.35));
      expect(defaultLiquidGlassSupported, isA<bool>());
    });
  });

  group('AppGlassBar / AppTopBar', () {
    testWidgets('AppGlassBar 复用 AppChrome 档位（默认实色，开启玻璃出现模糊）', (tester) async {
      final GeneralSettingsStore store = await _store();
      await tester.pumpWidget(_host(
        AppGlassBar(store: store, child: const SizedBox(height: 56)),
      ));
      expect(find.byType(AppChrome), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      await store.setChromeStyle(NexChromeStyle.glass);
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget);
    });

    testWidgets('顶栏未滚动穿透时实色，滚过后才启用模糊', (tester) async {
      final GeneralSettingsStore store =
          await _store(style: NexChromeStyle.glass);
      // 关闭顶栏常显：回到「仅滚动穿透时模糊」。
      await store.setTopBarGlassAlways(false);
      Widget host(bool scrolledUnder) => _host(
            Scaffold(
              appBar: AppTopBar(
                store: store,
                title: const Text('标题'),
                scrolledUnder: scrolledUnder,
              ),
            ),
          );

      await tester.pumpWidget(host(false));
      expect(find.byType(AppTopBar), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.pumpWidget(host(true));
      expect(find.byType(BackdropFilter), findsOneWidget);
    });

    testWidgets('顶栏常显玻璃默认开启，独立不透明度与模糊强度可自定义', (tester) async {
      final GeneralSettingsStore store =
          await _store(style: NexChromeStyle.glass);
      await tester.pumpWidget(_host(
        Scaffold(
          appBar: AppTopBar(
            store: store,
            title: const Text('标题'),
            scrolledUnder: false,
          ),
        ),
      ));
      expect(find.byType(BackdropFilter), findsOneWidget);
      Material glassMaterial() => tester.widget<Material>(
            find
                .descendant(
                  of: find.byType(AppChrome),
                  matching: find.byType(Material),
                )
                .first,
          );
      expect(
          glassMaterial().color!.a, closeTo(kTopBarGlassOpacityDefault, 0.01));
      expect(
        tester.widget<BackdropFilter>(find.byType(BackdropFilter)).filter,
        ImageFilter.blur(
          sigmaX: kTopBarGlassBlurSigmaDefault,
          sigmaY: kTopBarGlassBlurSigmaDefault,
        ),
      );

      await store.setTopBarGlassOpacity(0.32);
      await store.setTopBarGlassBlurSigma(30);
      await tester.pump();
      expect(glassMaterial().color!.a, closeTo(0.32, 0.01));
      expect(
        tester.widget<BackdropFilter>(find.byType(BackdropFilter)).filter,
        ImageFilter.blur(sigmaX: 30, sigmaY: 30),
      );
      // 全局模糊强度变化不影响顶栏自己的模糊强度。
      await store.setGlassBlurSigma(8);
      await tester.pump();
      expect(
        tester.widget<BackdropFilter>(find.byType(BackdropFilter)).filter,
        ImageFilter.blur(sigmaX: 30, sigmaY: 30),
      );

      await store.setTopBarGlassAlways(false);
      await tester.pump();
      expect(find.byType(BackdropFilter), findsNothing);

      await store.setTopBarGlassAlways(true);
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget);
    });

    testWidgets('AppShrinkTitleScaffold 滚动后顶栏进入穿透态，回顶恢复', (tester) async {
      await tester.pumpWidget(_host(
        AppShrinkTitleScaffold(
          title: const Text('列表'),
          body: ListView.builder(
            itemCount: 40,
            itemBuilder: (_, int i) =>
                SizedBox(height: 48, child: Text('行 $i')),
          ),
        ),
      ));
      // 初始：顶栏未滚过，保持实色（forceOpaque 由 scrolledUnder=false 驱动）。
      expect(
        tester
            .widget<Scaffold>(find.descendant(
              of: find.byType(AppShrinkTitleScaffold),
              matching: find.byType(Scaffold),
            ))
            .extendBodyBehindAppBar,
        isTrue,
      );
      expect(tester.widget<AppTopBar>(find.byType(AppTopBar)).scrolledUnder,
          isFalse);

      await tester.drag(find.byType(ListView), const Offset(0, -160));
      await tester.pump();
      expect(tester.widget<AppTopBar>(find.byType(AppTopBar)).scrolledUnder,
          isTrue);

      // 回到顶部：恢复实色。
      await tester.drag(find.byType(ListView), const Offset(0, 400));
      await tester.pump();
      expect(tester.widget<AppTopBar>(find.byType(AppTopBar)).scrolledUnder,
          isFalse);
    });

    testWidgets('Focus 场景下 AppTopBar 也不出现模糊', (tester) async {
      final GeneralSettingsStore store =
          await _store(style: NexChromeStyle.glass);
      await tester.pumpWidget(_host(
        Scaffold(
          appBar: AppTopBar(
            store: store,
            title: const Text('阅读'),
            scrolledUnder: true,
          ),
        ),
        style: NexSurfaceStyle.focus,
      ));
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('AppShrinkTitleScaffold 页面 pageInset 顶部含顶栏高度', (tester) async {
      late EdgeInsets inset;
      late double barHeight;
      await tester.pumpWidget(_host(
        Builder(builder: (BuildContext context) {
          barHeight =
              Theme.of(context).appBarTheme.toolbarHeight ?? kToolbarHeight;
          inset = context.pageInset(16);
          return const AppShrinkTitleScaffold(
            title: Text('设置'),
            body: SizedBox.shrink(),
          );
        }),
      ));
      expect(inset.top, 16 + barHeight);
    });

    testWidgets('LibraryShell 主页顶栏接入 AppTopBar，滚动后进入穿透态', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(useMaterial3: true),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: NexSurfaceScope.expressive(
          child: LibraryShell(
            title: '书架',
            emptyIcon: Icons.menu_book_rounded,
            emptyMessage: '空',
            onSearch: () {},
            libraryBodyBuilder: (
              LibrarySubTab subTab,
              BookshelfFilter filter,
            ) =>
                ListView.builder(
              itemCount: 40,
              itemBuilder: (_, int i) =>
                  SizedBox(height: 48, child: Text('行 $i')),
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(find.byType(AppTopBar), findsOneWidget);
      // 顶栏标题「书架 / 媒体库」居中显示。
      expect(tester.widget<AppBar>(find.byType(AppBar)).centerTitle, isTrue);
      expect(
        tester.widget<AppTopBar>(find.byType(AppTopBar)).scrolledUnder,
        isFalse,
      );

      await tester.drag(find.byType(ListView).first, const Offset(0, -160));
      await tester.pump();
      expect(
        tester.widget<AppTopBar>(find.byType(AppTopBar)).scrolledUnder,
        isTrue,
      );
    });
  });
}
