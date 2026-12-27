import 'dart:typed_data' show ByteData;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/auth/source_auth_manager.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/core/services/source_group_store.dart';
import 'package:nexhub/core/services/source_library_subscription.dart';
import 'package:nexhub/core/services/source_probe_store.dart';
import 'package:nexhub/core/services/source_repository.dart';
import 'package:nexhub/core/theme/app_theme.dart';
import 'package:nexhub/core/widgets/app_segmented_tabs.dart';
import 'package:nexhub/core/widgets/unified_source_tile.dart';
import 'package:nexhub/features/sources/presentation/source_manager_screen.dart';
import 'package:nexhub/features/sources/presentation/sliver_card_slab.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 源管理页顶部导航与列表卡布局测试（2026-10-04 格式互换 + 整卡收缩）：
/// - 低配整卡模式（sourceDragSplitEffect 默认关）：强调色卡只包住有源的行，
///   末行以下的无源空白回到页面底色（此前被 Expanded/TabBarView 的紧约束
///   撑满视口，shrinkWrap 不生效）；
/// - 第一行「源列表/源库/网络导入/本地导入」= 下划线文字页签，点击切换内容；
/// - 第二行「小说/媒体/漫画」= 胶囊分段，点击切分类；
/// - 空状态「添加源」程序化跳转网络导入页签时内容随之切换。
///
/// 2026-12 分组卡改为滑块拆段（卡头 / 行各自一个滑块，行懒建）后，卡底色
/// 由 [SliverCardSlab] 连续铺在行段之下、不再是包住整卡的 Material，所以
/// 「卡底只包有源行」改用像素取样断言（见 [pixelAt]）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  PluginConfig novelSource(String id) =>
      PluginConfig.fromJson(<String, dynamic>{
        'id': id,
        'name': '小说源$id',
        'type': 'novelSource',
        'responseType': 'json',
        'site': <String, dynamic>{
          'domain': 'https://example.com/$id',
          'baseUrl': 'https://example.com/$id',
        },
        'parser': <String, dynamic>{'type': 'builtin'},
        'routes': <String, dynamic>{'images': '/images?cid={cid}'},
        'selectors': <String, dynamic>{'images': r'$.images'},
      });

  Future<void> pumpManager(
    WidgetTester tester,
    List<PluginConfig> sources, {
    SourceType? filterType,
    double bottomInset = 0,
    bool embedded = true,
  }) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SourceRepository>.value(
            value: SourceRepository(sources),
          ),
          ChangeNotifierProvider<SourceLibrarySubscription>.value(
            value: SourceLibrarySubscription(),
          ),
          ChangeNotifierProvider<SourceAuthManager>.value(
            value: SourceAuthManager(
              cookieHeader: (String host) => null,
              cookieVersions: const Stream<int>.empty(),
              clearCookies: (String host) {},
              probe: (String url, {String? referer}) async => '',
            ),
          ),
          // 分组视图与检测徽章的依赖（默认视图即分组视图）。
          ChangeNotifierProvider<SourceGroupStore>.value(
            value: SourceGroupStore(),
          ),
          ChangeNotifierProvider<SourceProbeStore>.value(
            value: SourceProbeStore(),
          ),
        ],
        // 取样根：toImage 需要一层 RepaintBoundary。
        child: RepaintBoundary(
          key: const Key('pixel-root'),
          child: MaterialApp(
            locale: const Locale('zh'),
            supportedLocales: const <Locale>[Locale('zh'), Locale('en')],
            // 与 lib/app.dart 同款：GlobalMaterialLocalizations 须经 material_ui
            // 分叉导出（fork 的 MaterialLocalizations 类型），TabBar 的分叉检查
            // 才认账；AppLocalizations.delegate 提供应用自身文案。
            localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            // 嵌入模式依赖外层外壳的 Scaffold 提供 Material 祖先（网络导入
            // 页的输入框需要），与真实使用场景（LibraryShell）一致。
            home: Builder(
              builder: (BuildContext ctx) => MediaQuery(
                // 模拟主框架 extendBody + 玻璃底栏注入的底部避让量（鸿蒙等
                // 移动端模块内页的真实环境）。
                data: MediaQuery.of(ctx).copyWith(
                  padding: EdgeInsets.only(bottom: bottomInset),
                ),
                child: Scaffold(
                  body: SourceManagerScreen(
                    embedded: embedded,
                    filterType: filterType,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 逻辑坐标 [p] 处的像素颜色（整树按 1:1 栅格化后取样）。
  Future<Color> pixelAt(WidgetTester tester, Offset p) async {
    final RenderRepaintBoundary boundary =
        tester.renderObject<RenderRepaintBoundary>(
            find.byKey(const Key('pixel-root')));
    late Color result;
    await tester.runAsync(() async {
      final ui.Image image = await boundary.toImage(pixelRatio: 1);
      final ByteData data = (await image.toByteData())!;
      final int offset = (p.dy.floor() * image.width + p.dx.floor()) * 4;
      result = Color.fromARGB(
        data.getUint8(offset + 3),
        data.getUint8(offset),
        data.getUint8(offset + 1),
        data.getUint8(offset + 2),
      );
      image.dispose();
    });
    return result;
  }

  /// 低配模式卡头段的 Material（卡底色），它的顶边即整张卡的顶边。
  Material headerCard(WidgetTester tester) {
    final BuildContext rowCtx = tester.element(find.text('小说源a').first);
    final Color card = AppTheme.cardContainer(Theme.of(rowCtx).colorScheme);
    return tester
        .widgetList<Material>(
          find.byWidgetPredicate(
            (Widget w) => w is Material && w.color == card,
          ),
        )
        .first;
  }

  testWidgets('低配整卡模式：卡底只包有源行，不再撑满视口', (WidgetTester tester) async {
    await pumpManager(
      tester,
      <PluginConfig>[novelSource('a'), novelSource('b')],
    );
    final Rect header = tester.getRect(find.byWidget(headerCard(tester)));
    final Rect lastRow = tester.getRect(find.byType(UnifiedSourceTile).last);
    // 默认测试视口 600 高，卡头 + 两行源 + 留白 ≈ 240；旧行为卡被撑满到
    // 可用区底（> 400）。
    final double cardHeight = lastRow.bottom - header.top;
    expect(cardHeight, lessThan(400));
    // 卡内（末行高度中点）是卡底色；卡底下 8px 回到页面底色。
    final Color card = headerCard(tester).color!;
    final Color page =
        Theme.of(tester.element(find.byType(Scaffold))).scaffoldBackgroundColor;
    final double x = header.center.dx;
    expect((await pixelAt(tester, Offset(x, lastRow.center.dy))).toARGB32(),
        card.toARGB32());
    expect((await pixelAt(tester, Offset(x, lastRow.bottom + 8))).toARGB32(),
        page.toARGB32());
  });

  testWidgets('低配整卡模式：底栏避让量不涂进卡片，末行可完整滚出遮挡区', (WidgetTester tester) async {
    // 行数要撑得出视口，滚到底才有意义。
    await pumpManager(
      tester,
      List<PluginConfig>.generate(10, (int i) => novelSource('s$i')),
      bottomInset: 80,
    );
    final ScrollableState scrollable =
        tester.state<ScrollableState>(find.byType(Scrollable).first);
    scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
    await tester.pump();
    final Rect viewport = tester.getRect(find.byType(CustomScrollView).first);
    final Rect lastRow = tester.getRect(find.byType(UnifiedSourceTile).last);
    // 卡头此时已滚出视口（懒建），卡底色取主题值。
    final BuildContext ctx = tester.element(find.byType(Scaffold));
    final Color card = AppTheme.cardContainer(Theme.of(ctx).colorScheme);
    final Color page = Theme.of(ctx).scaffoldBackgroundColor;
    final double x = lastRow.center.dx;
    // 避让量留在滚动内容末尾：滚到底时末行下缘恰好高出视口底 80。
    expect(viewport.bottom - lastRow.bottom, closeTo(80, 0.01));
    // 若把这段避让量也算进卡内留白，末行以下会被整体涂成强调色。
    expect((await pixelAt(tester, Offset(x, lastRow.center.dy))).toARGB32(),
        card.toARGB32());
    expect((await pixelAt(tester, Offset(x, lastRow.bottom + 8))).toARGB32(),
        page.toARGB32());
  });

  testWidgets('第一行下划线页签：点击切换内容，分类分段随页签离开', (WidgetTester tester) async {
    // 总管理页（非嵌入）：四个页面模式页签在 AppBar 底部，分类分段在其下。
    await pumpManager(tester, <PluginConfig>[novelSource('a')],
        embedded: false);
    expect(find.text('小说源a'), findsOneWidget);
    expect(find.byType(TabBar), findsOneWidget);
    await tester.tap(find.text('网络导入'));
    await tester.pumpAndSettle();
    expect(find.text('小说源a'), findsNothing);
    expect(find.byWidgetPredicate((Widget w) => w is AppSegmentedTabs),
        findsNothing);
  });

  testWidgets('第二行胶囊分段：点击切分类', (WidgetTester tester) async {
    await pumpManager(tester, <PluginConfig>[novelSource('a')]);
    // 漫画分类为空 → 空状态，小说源不再可见。
    await tester.tap(find.text('漫画'));
    await tester.pumpAndSettle();
    expect(find.text('小说源a'), findsNothing);
  });

  testWidgets('分区源管理（filterType 非空）保留原胶囊分段样式', (WidgetTester tester) async {
    await pumpManager(
      tester,
      <PluginConfig>[novelSource('a')],
      filterType: SourceType.novelSource,
    );
    // 分区页面不出现下划线页签，顶栏仍是原胶囊分段（图标+文字）。
    expect(find.byType(TabBar), findsNothing);
    expect(find.byWidgetPredicate((Widget w) => w is AppSegmentedTabs),
        findsOneWidget);
    expect(find.text('小说源a'), findsOneWidget);
  });

  testWidgets('空态「添加源」程序化跳转网络导入，指示条同步', (WidgetTester tester) async {
    await pumpManager(tester, <PluginConfig>[], embedded: false);
    await tester.tap(find.text('添加源'));
    await tester.pumpAndSettle();
    // 页面模式页签停在「网络导入」（源列表 / 源库 / 网络导入 / 本地导入），
    // 分类分段随源列表页签离开。
    final TabController controller =
        tester.widget<TabBar>(find.byType(TabBar)).controller!;
    expect(controller.index, 2);
    expect(find.byWidgetPredicate((Widget w) => w is AppSegmentedTabs),
        findsNothing);
  });
}
