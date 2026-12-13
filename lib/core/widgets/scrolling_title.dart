/// 单行标题的自动滚动（跑马灯，无缝循环）。
///
/// 用在 AppBar title：标题比可用宽度长时，内容连续向左滚动；末尾与开头之间
/// 用一份副本接上，滚完一个「文本宽 + 间隙」就无缝接回起点——不会来回反向
/// 滚，也不会看到跳回原位的顿挫。没超出宽度时完全不动。
library;

import 'package:flutter/widgets.dart';

class ScrollingTitle extends StatefulWidget {
  const ScrollingTitle({
    super.key,
    required this.child,
    this.gap = 56,
    this.pixelsPerSecond = 34,
  });

  /// 单行内容（一般是 `Text` / 自动翻译文本，需自带 `maxLines: 1`）。
  final Widget child;

  /// 两份内容之间的空隙（逻辑像素），避免首尾粘在一起。
  final double gap;

  /// 滚动速度（逻辑像素/秒）；越慢越好读。
  final double pixelsPerSecond;

  @override
  State<ScrollingTitle> createState() => _ScrollingTitleState();
}

class _ScrollingTitleState extends State<ScrollingTitle>
    with SingleTickerProviderStateMixin {
  final GlobalKey _contentKey = GlobalKey();
  late final AnimationController _controller = AnimationController(vsync: this);

  /// 一个循环的位移：一份文本宽 + 间隙。
  double _period = 0;

  /// 可视宽度（由 LayoutBuilder 提供）。
  double _viewport = 0;

  @override
  void initState() {
    super.initState();
    _measure();
  }

  @override
  void didUpdateWidget(covariant ScrollingTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换了文章 / 换了标题：重新量宽并从头开始。
    _controller.value = 0;
    _measure();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _measure() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final RenderObject? ro = _contentKey.currentContext?.findRenderObject();
      if (ro is! RenderBox || !ro.hasSize) return;
      final double textWidth = ro.size.width;
      if (!textWidth.isFinite || textWidth <= 0) return;
      final double viewport = _viewport.isFinite ? _viewport : 0;
      if (viewport <= 0 || textWidth <= viewport + 1) {
        // 没超出可用宽度：不滚（标题变化会重新进来量一次）。
        _controller.stop();
        _controller.value = 0;
        if (_period != 0) setState(() => _period = 0);
        return;
      }
      final double period = textWidth + widget.gap;
      final int ms = (period / widget.pixelsPerSecond * 1000).round();
      _controller.duration = Duration(milliseconds: ms < 400 ? 400 : ms);
      if (_period != period) setState(() => _period = period);
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        _viewport = constraints.maxWidth;
        return ClipRect(
          child: OverflowBox(
            alignment: Alignment.centerLeft,
            minWidth: 0,
            maxWidth: double.infinity,
            minHeight: 0,
            // 高度无界时交回父约束，避免给 Row 一个无限高。
            maxHeight:
                constraints.hasBoundedHeight ? constraints.maxHeight : null,
            child: AnimatedBuilder(
              animation: _controller,
              builder: (BuildContext context, Widget? _) {
                return Transform.translate(
                  offset: Offset(-_period * _controller.value, 0),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      KeyedSubtree(key: _contentKey, child: widget.child),
                      SizedBox(width: widget.gap),
                      // 副本只为接续滚动，读屏时不重复朗读。
                      ExcludeSemantics(child: widget.child),
                    ],
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}
