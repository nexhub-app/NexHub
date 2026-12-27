/// 给一段滑块铺一块连续底色（圆角矩形）：底色画在子滑块之前、其子级之下。
///
/// 用途：分组卡拆成多个滑块后（卡头 / 行 / 卡尾各自懒建），卡底不再由外层
/// Material 提供。若改为每行各画一段底色会有两个问题——行与行相接处可能
/// 出现发丝缝；拖拽排序时被拖行在原位留下透明占位，会透出页面底色，卡片
/// 像被挖空一块。把整段的底色画在一块连续的背景上，观感与整卡 Material
/// 一致，且不增加任何逐行开销。
///
/// 几何完全透传给子滑块（框架的 [RenderProxySliver]），只多一次底色绘制。
/// 圆角按子滑块的全量滚动范围计算：卡片两端被滚出视口时对应的圆角自然
/// 落在视口外，由滚动视图裁掉。
library;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 连续底色滑块：[sliver] 的几何原样透出，其可见范围之下铺 [color] 底色。
class SliverCardSlab extends SingleChildRenderObjectWidget {
  const SliverCardSlab({
    super.key,
    required this.color,
    required this.borderRadius,
    required Widget sliver,
  }) : super(child: sliver);

  /// 卡底色。
  final Color color;

  /// 底色矩形的圆角（相对子滑块的全量滚动范围）。
  final BorderRadius borderRadius;

  @override
  RenderSliverCardSlab createRenderObject(BuildContext context) {
    return RenderSliverCardSlab(color: color, borderRadius: borderRadius);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    RenderSliverCardSlab renderObject,
  ) {
    renderObject
      ..color = color
      ..borderRadius = borderRadius;
  }
}

/// [SliverCardSlab] 的渲染对象：代理滑块 + 一次底色绘制。
class RenderSliverCardSlab extends RenderProxySliver {
  RenderSliverCardSlab({
    required Color color,
    required BorderRadius borderRadius,
  })  : _color = color,
        _borderRadius = borderRadius;

  Color get color => _color;
  Color _color;
  set color(Color value) {
    if (value == _color) return;
    _color = value;
    markNeedsPaint();
  }

  BorderRadius get borderRadius => _borderRadius;
  BorderRadius _borderRadius;
  set borderRadius(BorderRadius value) {
    if (value == _borderRadius) return;
    _borderRadius = value;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child != null && child!.geometry!.visible) {
      // offset 是「已滚过的那一刀」在视口里的位置；卡片顶端 = offset 回退
      // 已滚出的量。滚动回弹（scrollOffset 为负）时同样成立。
      final Rect card = Rect.fromLTWH(
        offset.dx,
        offset.dy - constraints.scrollOffset,
        constraints.crossAxisExtent,
        child!.geometry!.scrollExtent,
      );
      context.canvas
          .drawRRect(borderRadius.toRRect(card), Paint()..color = color);
    }
    super.paint(context, offset);
  }
}
