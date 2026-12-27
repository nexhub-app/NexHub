/// 统一封面网格几何 / 按行最高标题行数占位 / ContentCard 固定尺寸回归测试。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/models/media_item.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/core/services/source_repository.dart';
import 'package:nexhub/core/settings/layout_settings.dart';
import 'package:nexhub/core/theme/app_theme.dart';
import 'package:nexhub/core/theme/app_tokens.dart';
import 'package:nexhub/core/widgets/app_cover_image.dart';
import 'package:nexhub/core/widgets/content_card.dart';
import 'package:nexhub/core/widgets/content_grid.dart';
import 'package:nexhub/core/widgets/online_home_section.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const LayoutSettings _layout = LayoutSettings();

void main() {
  test('宽屏：封面锁死 112 宽、按布局列数排布、整体居中留白', () {
    final CoverGridGeometry geo = resolveCoverGrid(
      availableWidth: 1200,
      layout: _layout, // 默认 3 列 / 间距 8
      horizontalPadding: AppTokens.spaceLg,
    );
    expect(geo.columns, 3);
    expect(geo.itemWidth, closeTo(AppTokens.contentCoverWidth, 0.01));
    expect(geo.coverHeight, closeTo(160, 0.01));
    // 内容宽 = 3×112 + 2×8 = 352，左右居中留白 (1200-352)/2 = 424。
    expect(geo.horizontalInset, closeTo(424, 0.01));
    expect(geo.heightForTitleLines(2), closeTo(geo.itemHeight, 0.01));
    expect(
      geo.heightForTitleLines(1),
      lessThan(geo.heightForTitleLines(2)),
    );
  });

  test('窄屏：封面随可用宽度等比缩小，不溢出', () {
    final CoverGridGeometry geo = resolveCoverGrid(
      availableWidth: 360,
      layout: _layout,
      horizontalPadding: AppTokens.spaceLg,
    );
    // 可用内宽 328，3 列间距 8×2 → (328-16)/3 = 104。
    expect(geo.itemWidth, closeTo(104, 0.01));
    expect(geo.horizontalInset, closeTo(AppTokens.spaceLg, 0.01));
  });

  test('末行占位格数：不足一行时补齐，恰好整除时为 0', () {
    final CoverGridGeometry geo = resolveCoverGrid(
      availableWidth: 400,
      layout: _layout,
    );
    expect(geo.placeholderCountFor(0), 0);
    expect(geo.placeholderCountFor(3), 0);
    expect(geo.placeholderCountFor(4), 2);
    expect(geo.placeholderCountFor(7), 2);
    expect(geo.placeholderCountFor(9), 0);
  });

  test('标题行数测量：短标题 1 行、长标题 2 行、空列表按最大行数', () {
    const double w = 112;
    final int shortLines = titleLineCount('短', w, _layout);
    final int longLines = titleLineCount(
      '一个很长很长很长很长很长很长很长的作品标题',
      w,
      _layout,
    );
    expect(shortLines, 1);
    expect(longLines, _layout.titleMaxLines);
    expect(maxTitleLineCount(<String>[], w, _layout), _layout.titleMaxLines);
    expect(maxTitleLineCount(<String>['短', '长'], w, _layout), 1);
  });

  testWidgets('ContentCard：封面固定 112×160，同行同行数卡片等高', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ContentCard(
                width: 112,
                title: '短',
                subtitle: '作者',
                titleLines: 2,
                coverUrl: 'https://example.com/a.jpg',
              ),
              ContentCard(
                width: 112,
                title: '一个很长很长很长很长很长很长很长的作品标题',
                titleLines: 2,
                coverUrl: 'https://example.com/b.jpg',
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    final List<Size> covers = tester
        .widgetList<AppCoverImage>(find.byType(AppCoverImage))
        .map((AppCoverImage w) => tester.getSize(find.byWidget(w)))
        .toList();
    expect(covers, hasLength(2));
    for (final Size s in covers) {
      expect(s.width, closeTo(112, 0.01));
      expect(s.height, closeTo(160, 0.01));
    }

    final double expected = contentCardHeight(112, _layout, titleLines: 2);
    final List<Size> cards = tester
        .widgetList<ContentCard>(find.byType(ContentCard))
        .map((ContentCard w) => tester.getSize(find.byWidget(w)))
        .toList();
    expect(cards, hasLength(2));
    for (final Size s in cards) {
      expect(s.height, closeTo(expected, 0.01));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('CoverGrid：每行按本行最高标题行数占位，宽屏封面仍为 112 宽', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final CoverGridGeometry geo = resolveCoverGrid(
      availableWidth: 1200,
      layout: _layout,
      horizontalPadding: AppTokens.spaceLg,
    );
    const List<String> titles = <String>[
      '短一',
      '短二',
      '短三',
      '一个很长很长很长很长很长很长很长的作品标题',
      '短四',
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 1200,
              height: 800,
              child: CoverGrid(
                geometry: geo,
                titles: titles,
                cellCount: titles.length + geo.placeholderCountFor(titles.length),
                cellBuilder: (BuildContext context, int i, int rowTitleLines) =>
                    i >= titles.length
                        ? const SizedBox.shrink()
                        : ContentCard(
                            width: geo.itemWidth,
                            title: titles[i],
                            titleLines: rowTitleLines,
                          ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.byType(ContentCard), findsNWidgets(titles.length));
    // 第一行全为短标题 → 1 行高度；第二行有长标题 → 2 行高度。
    final List<ContentCard> cards =
        tester.widgetList<ContentCard>(find.byType(ContentCard)).toList();
    expect(cards[0].titleLines, 1);
    expect(cards[1].titleLines, 1);
    expect(cards[2].titleLines, 1);
    expect(cards[3].titleLines, 2);
    expect(cards[4].titleLines, 2);
    expect(
      tester.getSize(find.byWidget(cards[0])).height,
      closeTo(contentCardHeight(112, _layout, titleLines: 1), 0.5),
    );
    expect(
      tester.getSize(find.byWidget(cards[3])).height,
      closeTo(contentCardHeight(112, _layout, titleLines: 2), 0.5),
    );
    final double coverWidth =
        tester.getSize(find.byType(AppCoverImage).first).width;
    expect(coverWidth, closeTo(112, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('OnlineHomeSection：空分区按最大行数占位，短标题行更矮', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SourceRepository sources = SourceRepository(<PluginConfig>[]);

    Widget host(Widget child) => MaterialApp(
          theme: AppTheme.light(),
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: MultiProvider(
            providers: [
              ChangeNotifierProvider<SourceRepository>.value(value: sources),
            ],
            child: Scaffold(body: SingleChildScrollView(child: child)),
          ),
        );

    await tester.pumpWidget(host(
      const OnlineHomeSection(
        title: '测试分区',
        items: <MediaItem>[],
        onItemTap: _noopItem,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 900));
    final double emptyHeight =
        tester.getSize(find.byType(OnlineHomeSection)).height;
    expect(
      emptyHeight,
      greaterThan(coverStripRowHeight(_layout, hasMeta: true, titleLines: 2)),
    );

    await tester.pumpWidget(host(
      const OnlineHomeSection(
        title: '测试分区',
        items: <MediaItem>[
          MediaItem(
            id: '1',
            title: '短',
            sourceType: SourceType.animeSource,
          ),
        ],
        onItemTap: _noopItem,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 900));
    final double shortHeight =
        tester.getSize(find.byType(OnlineHomeSection)).height;
    expect(shortHeight, lessThan(emptyHeight));

    await tester.pumpWidget(host(
      const OnlineHomeSection(
        title: '测试分区',
        items: <MediaItem>[
          MediaItem(
            id: '1',
            title: '一个很长很长很长很长很长很长很长的作品标题',
            sourceType: SourceType.animeSource,
          ),
        ],
        onItemTap: _noopItem,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 900));
    final double longHeight =
        tester.getSize(find.byType(OnlineHomeSection)).height;
    expect(longHeight, closeTo(emptyHeight, 0.5));
    expect(tester.takeException(), isNull);
  });
}

void _noopItem(MediaItem item, String? heroTag) {}
