/// 内容封面网格的统一几何计算、按行最高标题行数占位与末行占位辅助。
///
/// 统一规则（所有含作品封面的网格/横排页面共用）：
/// - **封面固定大小**：封面宽度基准为 [AppTokens.contentCoverWidth]（112），
///   高 = 宽 / [AppTokens.coverAspectRatio]（112×160），不随标题行数变化；
/// - **每行列数听布局设置**：列数 = `LayoutSettings.gridColumns`，间距 =
///   `gridSpacing`；宽屏时内容区最大宽度 = `列数 × 112 + 间距 × (列数 - 1)`，
///   多出的宽度两侧留白、整体居中，封面不再被屏幕拉大；
/// - **行高按该行作品的最高标题行数**：同一行里标题最长占几行，整行就预留几行；
///   完全空的行/分区按布局允许的最大行数（默认 2 行）占位，避免内容加载后跳动；
/// - **占位**：末行不足列数时用空白格补满（[CoverGridGeometry.placeholderCountFor]）。
library;

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../settings/layout_settings.dart';
import '../theme/app_tokens.dart';
import 'content_card.dart' show contentCardTextHeight;

/// 一次网格布局计算的结果。
class CoverGridGeometry {
  /// 布局设置（列数/间距/字号/标题最大行数/显示开关）。
  final LayoutSettings layout;

  /// 每行列数（来自布局设置 1–8）。
  final int columns;

  /// 横/纵向间距（来自布局设置 4–24）。
  final double spacing;

  /// 单个封面卡片宽度（固定基准宽，窄屏时按可用宽度等比缩小）。
  final double itemWidth;

  /// 单元格默认高度（按标题最大行数计算，空行占位用）。
  final double itemHeight;

  /// 网格左右内边距（含宽屏居中留白）。
  final double horizontalInset;

  const CoverGridGeometry({
    required this.layout,
    required this.columns,
    required this.spacing,
    required this.itemWidth,
    required this.itemHeight,
    required this.horizontalInset,
  });

  /// 封面高度（固定宽高比）。
  double get coverHeight => itemWidth / AppTokens.coverAspectRatio;

  /// 指定标题行数的行高。
  double heightForTitleLines(int titleLines, {bool hasMeta = false}) =>
      coverHeight +
      contentCardTextHeight(
        layout,
        hasMeta: hasMeta,
        titleLines: titleLines,
      );

  /// 末行不足一行时需补的空白格数（恰好占满时返回 0）。
  int placeholderCountFor(int cellCount) {
    if (cellCount <= 0) return 0;
    final int remainder = cellCount % columns;
    return remainder == 0 ? 0 : columns - remainder;
  }
}

/// 测量单个标题在给定宽度下实际占用的行数（1..layout.titleMaxLines）。
int titleLineCount(
  String text,
  double maxWidth,
  LayoutSettings layout, {
  TextStyle? titleStyle,
}) {
  final int maxLines = layout.titleMaxLines.clamp(1, 3);
  if (text.trim().isEmpty || maxWidth <= 0) return 1;
  final TextPainter painter = TextPainter(
    text: TextSpan(
      text: text,
      style: (titleStyle ?? const TextStyle()).copyWith(
        fontSize: layout.titleFontSize,
        height: 1.5,
      ),
    ),
    maxLines: maxLines,
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: maxWidth);
  final double lineHeight = layout.titleFontSize * 1.5;
  return (painter.height / lineHeight).round().clamp(1, maxLines);
}

/// 求一组标题中的最高行数；空列表按布局最大行数（保守占位）。
int maxTitleLineCount(
  Iterable<String> titles,
  double maxWidth,
  LayoutSettings layout, {
  TextStyle? titleStyle,
}) {
  int maxLines = 1;
  bool hasAny = false;
  for (final String title in titles) {
    hasAny = true;
    maxLines = math.max(
      maxLines,
      titleLineCount(title, maxWidth, layout, titleStyle: titleStyle),
    );
  }
  return hasAny ? maxLines : layout.titleMaxLines.clamp(1, 3);
}

/// 按可用宽度与布局设置计算统一网格几何。
///
/// [availableWidth] 为网格所在区域的完整可用宽度；
/// [horizontalPadding] 为常规页面左右留白（spaceLg/spaceMd）。
/// [hasMeta] 与卡片是否带来源/年份槽位一致，决定文字槽位高度。
CoverGridGeometry resolveCoverGrid({
  required double availableWidth,
  required LayoutSettings layout,
  double horizontalPadding = AppTokens.spaceLg,
  bool hasMeta = false,
  double? maxContentWidth,
}) {
  final int columns = layout.gridColumns.clamp(1, 8);
  double spacing = layout.gridSpacing.clamp(4, 24);
  // 参考内容宽度：列数 × 固定封面宽 + 列间距；可显式覆盖（如列表模式单列全宽）。
  final double referenceWidth = maxContentWidth ??
      (columns * AppTokens.contentCoverWidth + spacing * (columns - 1));
  final double maxInner = math.max(0.0, availableWidth - horizontalPadding * 2);
  final double innerWidth = math.min(referenceWidth, maxInner);
  // 极端窄屏 + 高列数：压缩间距，至少保证每格有 1px 宽，避免负宽/除零。
  if (columns > 1 &&
      spacing * (columns - 1) > math.max(0.0, innerWidth - columns)) {
    spacing = math.max(0.0, (innerWidth - columns) / (columns - 1));
  }
  final double itemWidth = math.max(
    1.0,
    (innerWidth - spacing * (columns - 1)) / columns,
  );
  final double actualInner = itemWidth * columns + spacing * (columns - 1);
  final double horizontalInset =
      math.max(horizontalPadding, (availableWidth - actualInner) / 2);
  final double itemHeight = itemWidth / AppTokens.coverAspectRatio +
      contentCardTextHeight(layout, hasMeta: hasMeta);
  return CoverGridGeometry(
    layout: layout,
    columns: columns,
    spacing: spacing,
    itemWidth: itemWidth,
    itemHeight: itemHeight,
    horizontalInset: horizontalInset,
  );
}

/// 横排（横向滚动）封面卡片统一宽度：封面固定 112 宽，卡片与网格封面同尺寸。
const double kCoverStripCardWidth = AppTokens.contentCoverWidth;

/// 横排封面行统一高度（按该行作品的最高标题行数；空行按最大行数占位）。
double coverStripRowHeight(
  LayoutSettings layout, {
  bool hasMeta = false,
  int? titleLines,
}) =>
    kCoverStripCardWidth / AppTokens.coverAspectRatio +
    contentCardTextHeight(layout, hasMeta: hasMeta, titleLines: titleLines);

/// 求横排作品的最高标题行数（空行按布局最大行数占位）。
int coverStripTitleLines(
  Iterable<String> titles,
  LayoutSettings layout, {
  TextStyle? titleStyle,
}) =>
    maxTitleLineCount(
      titles,
      kCoverStripCardWidth,
      layout,
      titleStyle: titleStyle,
    );

/// 按「该行作品的最高标题行数」决定每行高度的封面网格。
///
/// 替代普通的 GridView：每行的高度由本行真实作品标题的最长行数决定
/// （同一行的卡片向上对齐、标题占位一致），末行不足列数的格子用空白占位；
/// 用 [titles] 传入真实作品的标题（长度等于真实作品数），[cellCount] 为
/// 含占位/加载添加的单元格总数。[cellBuilder] 的 `rowTitleLines` 参数即为
/// 该行最高标题行数，需透传给 ContentCard 的 `titleLines`。
class CoverGrid extends StatelessWidget {
  const CoverGrid({
    super.key,
    required this.geometry,
    required this.titles,
    required this.cellCount,
    required this.cellBuilder,
    this.hasMeta = false,
    this.titleStyle,
    this.controller,
    this.physics,
    this.shrinkWrap = false,
    this.padding = EdgeInsets.zero,
    this.rowHeightForLines,
    this.leading,
  });

  final CoverGridGeometry geometry;
  final List<String> titles;
  final int cellCount;
  final Widget Function(
    BuildContext context,
    int index,
    int rowTitleLines,
  ) cellBuilder;
  final bool hasMeta;

  /// 测量标题行数时使用的文字样式（与卡片实际标题样式一致更精确）。
  final TextStyle? titleStyle;
  final ScrollController? controller;
  final ScrollPhysics? physics;
  final bool shrinkWrap;
  final EdgeInsets padding;

  /// 自定义行高（用于文字槽位与 ContentCard 不同的卡片，如已下载卡片）。
  final double Function(int rowTitleLines)? rowHeightForLines;

  /// 网格前导内容（如搜索页条件栏）：作为滚动列表第一项，随网格一起滚走。
  final Widget? leading;

  int _rowTitleLines(int row) {
    final int start = row * geometry.columns;
    final int end = math.min(start + geometry.columns, titles.length);
    if (start >= end) return geometry.layout.titleMaxLines.clamp(1, 3);
    return maxTitleLineCount(
      titles.sublist(start, end),
      geometry.itemWidth,
      geometry.layout,
      titleStyle: titleStyle,
    );
  }

  @override
  Widget build(BuildContext context) {
    final int cols = geometry.columns;
    final int rowCount = (cellCount + cols - 1) ~/ cols;
    final bool hasLeading = leading != null;
    return ListView.separated(
      controller: controller,
      physics: physics,
      shrinkWrap: shrinkWrap,
      padding: EdgeInsets.fromLTRB(
        geometry.horizontalInset,
        padding.top,
        geometry.horizontalInset,
        padding.bottom,
      ),
      itemCount: rowCount + (hasLeading ? 1 : 0),
      separatorBuilder: (BuildContext context, int row) =>
          SizedBox(height: geometry.spacing),
      itemBuilder: (BuildContext context, int index) {
        if (hasLeading && index == 0) return leading!;
        final int row = hasLeading ? index - 1 : index;
        final int lines = _rowTitleLines(row);
        final double height = rowHeightForLines != null
            ? rowHeightForLines!(lines)
            : geometry.heightForTitleLines(lines, hasMeta: hasMeta);
        return SizedBox(
          height: height,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (int col = 0; col < cols; col++) ...<Widget>[
                if (col > 0) SizedBox(width: geometry.spacing),
                SizedBox(
                  width: geometry.itemWidth,
                  height: height,
                  child: row * cols + col < cellCount
                      ? cellBuilder(context, row * cols + col, lines)
                      : const SizedBox.shrink(),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
