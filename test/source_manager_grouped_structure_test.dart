import 'dart:typed_data' show ByteData;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/auth/source_auth_manager.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/core/services/source_group_store.dart';
import 'package:nexhub/core/services/source_library_subscription.dart';
import 'package:nexhub/core/services/source_probe_store.dart';
import 'package:nexhub/core/services/source_repository.dart';
import 'package:nexhub/core/settings/general_settings.dart';
import 'package:nexhub/core/theme/app_theme.dart';
import 'package:nexhub/core/widgets/app_search_field.dart';
import 'package:nexhub/core/widgets/unified_source_tile.dart';
import 'package:nexhub/features/sources/presentation/sliver_card_slab.dart';
import 'package:nexhub/features/sources/presentation/source_manager_screen.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 源管理页分组视图的结构 / 重建范围锁（2026-12 列表卡顿修复）。
///
/// 卡顿根因有两处，这里各锁一层：
/// 1. 页面整库 `watch`：任何一次仓库通知（切开关）都把所有行重建一遍。
///    → 页面只订阅 [SourceRepository.structureVersion]，行按源精确订阅。
/// 2. 每张分组卡是 `shrinkWrap` 的内嵌可拖拽列表：首帧必须量出全部行高，
///    进页面 / 滚到下一张卡就整组（上限百行）一次建完。→ 卡按滑块拆段，
///    行是外层滚动视图里 `SliverReorderableList` 的直接子项（懒建）。
///
/// 同时锁住拆段后不能变的观感与交互：低配卡底连续无缝、拖拽时原位仍是
/// 卡底色、卡底圆角、折叠、组内拖拽排序、「显示全部」。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SourceRepository repo;
  late SourceGroupStore groups;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  PluginConfig src(String id, {String type = 'novelSource'}) =>
      PluginConfig.fromJson(<String, dynamic>{
        'id': id,
        'name': '源$id',
        'type': type,
        'site': <String, dynamic>{
          'domain': 'https://example.com/$id',
          'baseUrl': 'https://example.com/$id',
        },
        'parser': <String, dynamic>{'type': 'builtin'},
        'routes': <String, dynamic>{},
      });

  List<PluginConfig> many(int n) =>
      List<PluginConfig>.generate(n, (int i) => src('s$i'));

  Future<void> pump(
    WidgetTester tester,
    List<PluginConfig> sources, {
    Size logical = const Size(400, 900),
    int groupCount = 0,
    bool embedded = true,
    SourceType? filterType = SourceType.novelSource,
  }) async {
    tester.view.physicalSize = logical;
    tester.view.devicePixelRatio = 1.0;
    repo = SourceRepository(sources);
    groups = SourceGroupStore();
    if (groupCount > 0) {
      final int chunk = sources.length ~/ groupCount;
      for (int g = 0; g < groupCount; g++) {
        final SourceGroup group =
            await groups.createGroup('组$g', SourceType.novelSource);
        for (int i = g * chunk; i < (g + 1) * chunk; i++) {
          await groups.assign(sources[i].id, group.id);
        }
      }
    }
    await tester.pumpWidget(
      // 取样根：toImage 需要一层 RepaintBoundary。
      RepaintBoundary(
        key: const Key('pixel-root'),
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider<SourceRepository>.value(value: repo),
            ChangeNotifierProvider<SourceLibrarySubscription>.value(
                value: SourceLibrarySubscription()),
            ChangeNotifierProvider<SourceAuthManager>.value(
              value: SourceAuthManager(
                cookieHeader: (String host) => null,
                cookieVersions: const Stream<int>.empty(),
                clearCookies: (String host) {},
                probe: (String url, {String? referer}) async => '',
              ),
            ),
            ChangeNotifierProvider<SourceGroupStore>.value(value: groups),
            ChangeNotifierProvider<SourceProbeStore>.value(
                value: SourceProbeStore()),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            supportedLocales: const <Locale>[Locale('zh'), Locale('en')],
            localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            home: Scaffold(
              body: SourceManagerScreen(
                embedded: embedded,
                filterType: filterType,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    addTearDown(tester.view.reset);
  }

  List<UnifiedSourceTile> tiles(WidgetTester tester) => tester
      .widgetList<UnifiedSourceTile>(find.byType(UnifiedSourceTile))
      .toList();

  List<String> tileNames(WidgetTester tester) =>
      tiles(tester).map((UnifiedSourceTile t) => t.name).toList();

  ScrollableState scrollable(WidgetTester tester) =>
      tester.state<ScrollableState>(find.byType(Scrollable).first);

  Future<void> jumpTo(WidgetTester tester, double offset) async {
    scrollable(tester).position.jumpTo(offset);
    await tester.pump();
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

  /// 像素颜色按 8 位整数比较：主题色是浮点分量，渲染落盘才取整，
  /// 直接比 Color 对象会差 1 级。
  Future<void> expectPixel(
    WidgetTester tester,
    Offset p,
    Color expected, {
    String? reason,
  }) async {
    final int actual = (await pixelAt(tester, p)).toARGB32();
    expect(
      actual,
      expected.toARGB32(),
      reason: reason == null
          ? null
          : '$reason（$p 实得 #${actual.toRadixString(16)}，'
              '应为 #${expected.toARGB32().toRadixString(16)}）',
    );
  }

  /// 卡头段的 Material（卡底色）；它的矩形即卡头。
  Finder headerCard() => find
      .ancestor(of: find.text('未分组'), matching: find.byType(Material))
      .first;

  testWidgets('分组卡按滑块拆段：进页面只构建视口附近的行，不整组建完', (WidgetTester tester) async {
    // 400 个未分组源：此前首帧把截断上限内的 100 行全部建完。
    await pump(tester, many(400));
    expect(tiles(tester).length, lessThan(40));
    // 滚到中段再回顶部：挂载的行数始终有界（视口 + 预建缓存区）。
    await jumpTo(tester, 2000);
    expect(tiles(tester).length, lessThan(40));
    await jumpTo(tester, 0);
    expect(tileNames(tester).take(3), <String>['源s0', '源s1', '源s2']);
  });

  testWidgets('「显示全部」后上千行仍然懒建，能滚到最后一个源', (WidgetTester tester) async {
    await pump(tester, many(1359));
    expect(tiles(tester).length, lessThan(40));
    // 「显示全部」行在截断的 100 行之后，同样只在滚到时才构建。
    await jumpTo(tester, scrollable(tester).position.maxScrollExtent);
    await tester.tap(find.textContaining('显示全部'));
    await tester.pumpAndSettle();
    // 此前点「显示全部」= 一帧内构建 1359 行（大库直接冻结）。
    expect(tiles(tester).length, lessThan(40));
    expect(find.textContaining('显示全部'), findsNothing);
    await jumpTo(tester, scrollable(tester).position.maxScrollExtent);
    await tester.pump();
    expect(tileNames(tester).last, '源s1358');
  });

  testWidgets('切开关只重建本行：分组视图与其余行的 widget 原样复用', (WidgetTester tester) async {
    await pump(tester, many(30));
    final Widget scrollViewBefore =
        tester.widget(find.byType(CustomScrollView).first);
    final List<UnifiedSourceTile> before = tiles(tester);
    final int version = repo.structureVersion;
    const int toggled = 2;

    await tester.tap(
      find.descendant(
        of: find.byType(UnifiedSourceTile).at(toggled),
        matching: find.byType(Switch),
      ),
    );
    for (int i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    // 页面 / 分组视图没有重建（否则会是新的 CustomScrollView 实例）。
    expect(
      identical(
          scrollViewBefore, tester.widget(find.byType(CustomScrollView).first)),
      isTrue,
    );
    expect(repo.structureVersion, version);
    final List<UnifiedSourceTile> after = tiles(tester);
    expect(after.length, before.length);
    for (int i = 0; i < before.length; i++) {
      if (i == toggled) continue;
      expect(identical(before[i], after[i]), isTrue, reason: '第 $i 行不应重建');
    }
    expect(identical(before[toggled], after[toggled]), isFalse);
    expect(before[toggled].enabled, isTrue);
    expect(after[toggled].enabled, isFalse);
    expect(repo.getById('s$toggled')!.isEnabled, isFalse);
  });

  testWidgets('隐藏源走结构变更：行从列表移除', (WidgetTester tester) async {
    await pump(tester, many(6));
    expect(find.text('源s2'), findsOneWidget);
    await repo.setHidden('s2', true);
    await tester.pumpAndSettle();
    expect(find.text('源s2'), findsNothing);
    expect(tileNames(tester), <String>['源s0', '源s1', '源s3', '源s4', '源s5']);
  });

  testWidgets('折叠一组只拆掉该组的行，其余组的卡头保留（滑块带 key）', (WidgetTester tester) async {
    await pump(tester, many(6), groupCount: 2);
    expect(
        tileNames(tester), <String>['源s0', '源s1', '源s2', '源s3', '源s4', '源s5']);
    final Element header1 = tester.element(find.text('组1'));
    final Rect header1RectBefore = tester.getRect(find.text('组1'));

    await tester.tap(find.text('组0'));
    await tester.pumpAndSettle();

    expect(find.text('源s0'), findsNothing);
    expect(tileNames(tester), <String>['源s3', '源s4', '源s5']);
    // 折叠箭头的旋转动画靠元素原地复用；按位置匹配会把它拆掉重建。
    expect(identical(header1, tester.element(find.text('组1'))), isTrue);
    expect(
        tester.getRect(find.text('组1')).top, lessThan(header1RectBefore.top));

    await tester.tap(find.text('组0'));
    await tester.pumpAndSettle();
    expect(tileNames(tester).length, 6);
  });

  testWidgets('组内长按拖拽排序仍然生效，并写回仓库顺序', (WidgetTester tester) async {
    await pump(tester, many(5));
    final Finder row = find.text('源s1');
    final Rect rect = tester.getRect(row);
    final TestGesture gesture = await tester.startGesture(rect.center);
    await tester.pump(kLongPressTimeout + kPressTimeout);
    await tester.pump();
    await gesture.moveBy(Offset(0, rect.height * 1.5));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(tileNames(tester), <String>['源s0', '源s2', '源s1', '源s3', '源s4']);
    expect(repo.all.map((PluginConfig c) => c.id).toList(),
        <String>['s0', 's2', 's1', 's3', 's4']);
  });

  testWidgets('搜索态回到平铺列表，行级开关照常可用', (WidgetTester tester) async {
    await pump(tester, many(20));
    await tester.enterText(
      find.descendant(
          of: find.byType(AppSearchField), matching: find.byType(TextField)),
      's1',
    );
    await tester.pumpAndSettle();
    // 平铺列表（无分组卡头与连续底板）；匹配 s1 / s10–s19。
    expect(find.text('未分组'), findsNothing);
    expect(find.byType(SliverCardSlab), findsNothing);
    expect(tileNames(tester), <String>[
      '源s1',
      '源s10',
      '源s11',
      '源s12',
      '源s13',
      '源s14',
      '源s15',
      '源s16',
      '源s17',
      '源s18',
      '源s19',
    ]);
    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: find.text('源s13'),
          matching: find.byType(UnifiedSourceTile),
        ),
        matching: find.byType(Switch),
      ),
    );
    for (int i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(repo.getById('s13')!.isEnabled, isFalse);
    expect(
      tester
          .widget<UnifiedSourceTile>(find.ancestor(
            of: find.text('源s13'),
            matching: find.byType(UnifiedSourceTile),
          ))
          .enabled,
      isFalse,
    );
  });

  testWidgets('高配（断卡动效）档位：无连续底板、行分段自绘，行同样懒建', (WidgetTester tester) async {
    await GeneralSettingsStore.instance.setSourceDragSplitEffect(true);
    addTearDown(
        () => GeneralSettingsStore.instance.setSourceDragSplitEffect(false));
    await pump(tester, many(400));
    expect(find.byType(SliverCardSlab), findsNothing);
    expect(tiles(tester).length, lessThan(40));
    expect(tileNames(tester).take(2), <String>['源s0', '源s1']);
  });

  testWidgets('总管理页（非嵌入）的分类分组视图照常工作', (WidgetTester tester) async {
    await pump(
      tester,
      <PluginConfig>[
        src('n0'),
        src('n1'),
        src('m0', type: 'mangaSource'),
      ],
      embedded: false,
      filterType: null,
    );
    expect(find.byType(TabBar), findsOneWidget);
    expect(tileNames(tester), <String>['源n0', '源n1']);
    await tester.tap(find.text('漫画'));
    await tester.pumpAndSettle();
    expect(tileNames(tester), <String>['源m0']);
  });

  testWidgets('低配卡底连续：卡头与行段之间无接缝（含小数滚动偏移），卡底圆角收口', (WidgetTester tester) async {
    await pump(tester, many(12));
    final ColorScheme scheme =
        Theme.of(tester.element(find.byType(Scaffold))).colorScheme;
    final Color card = AppTheme.cardContainer(scheme);
    final Color page =
        Theme.of(tester.element(find.byType(Scaffold))).scaffoldBackgroundColor;
    final Rect header = tester.getRect(headerCard());
    final Rect firstRow = tester.getRect(find.byType(UnifiedSourceTile).first);
    final Rect lastRow = tester.getRect(find.byType(UnifiedSourceTile).last);
    final double x = header.center.dx;

    // 行段紧接卡头：卡头底边 = 首行顶边（中间只隔卡头自带的发丝分隔线）。
    expect(header.bottom, closeTo(firstRow.top, 0.01));
    // 卡内是卡底色；卡头两侧顶端圆角外是页面底色。
    await expectPixel(tester, Offset(x, firstRow.center.dy), card);
    await expectPixel(
        tester, Offset(header.left + 0.5, header.top + 0.5), page);
    // 卡底圆角：末行下缘中点仍是卡底色，左下角圆角外与卡片正下方是页面底色。
    await expectPixel(
        tester, Offset(header.left + 30, lastRow.bottom - 0.5), card);
    await expectPixel(
        tester, Offset(header.left + 0.5, lastRow.bottom + 0.5), page);
    await expectPixel(tester, Offset(x, lastRow.bottom + 4), page);
    // 卡片左右边界（视口宽 400、左右各内缩 12）：行段两侧的留白必须是页面
    // 底色——卡底色块只能铺在内缩后的卡片宽度内，不能铺满整个视口。
    await expectPixel(tester, Offset(6, firstRow.center.dy), page,
        reason: '行段左侧留白应为页面底色');
    await expectPixel(tester, Offset(394, firstRow.center.dy), page,
        reason: '行段右侧留白应为页面底色');

    // 小数滚动偏移下，卡头与行段的接缝两侧都不得出现被页面底色稀释的一行
    // （两段各自绘制、边缘抗锯齿叠加的发丝缝）。取样点取分隔线（卡头末 1px）
    // 上下各自第一个完整像素行。
    for (final double offset in <double>[0, 0.25, 0.5, 0.75]) {
      await jumpTo(tester, offset);
      final double headerBottom = tester.getRect(headerCard()).bottom;
      final double dividerTop = headerBottom - 1;
      await expectPixel(
          tester, Offset(x, headerBottom.ceilToDouble() + 0.3), card,
          reason: 'offset=$offset 接缝下方应为卡底色');
      await expectPixel(
        tester,
        Offset(x, dividerTop.floorToDouble() - 1 + 0.3),
        card,
        reason: 'offset=$offset 分隔线上方应为卡底色',
      );
    }
  });

  testWidgets('低配拖拽时被拖行的原位仍是卡底色（卡片不像被挖空）', (WidgetTester tester) async {
    await pump(tester, many(12));
    final Color card = AppTheme.cardContainer(
        Theme.of(tester.element(find.byType(Scaffold))).colorScheme);
    final Rect row = tester.getRect(find.byType(UnifiedSourceTile).at(2));
    final TestGesture gesture = await tester.startGesture(row.center);
    await tester.pump(kLongPressTimeout + kPressTimeout);
    await tester.pump();
    await gesture.moveBy(Offset(0, row.height * 0.5));
    await tester.pump();
    // 框架把被拖项原位换成透明占位；底色由 SliverCardSlab 连续铺着。
    // 取样点避开浮卡（原位下半）与它裁在自身盒内的投影：原位上半、贴卡左缘。
    await expectPixel(tester, Offset(row.left + 4, row.top + 6), card);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tileNames(tester).take(3), <String>['源s0', '源s1', '源s2']);
  });
}
