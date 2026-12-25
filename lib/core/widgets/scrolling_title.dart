/// 单行标题的自动滚动（跑马灯，无缝循环）。
///
/// 用在 AppBar title：标题比可用宽度长时，内容连续向左滚动；末尾接一份副本，
/// 滚完一个「文本宽 + 间隙」正好接回开头继续，不来回反向、也不跳回原位。
/// 没超出宽度时完全不动。
///
/// 实现刻意用 `SingleChildScrollView` + `ScrollController`：它只在自己这一层
/// 滚动，不改变父级给 AppBar 的约束。之前用 `OverflowBox + Transform` 的写法
/// 会把无限宽约束往下传，触发 `!_debugDoingThisLayout` 断言与 NaN 矩形，
/// 标题还会整个消失——那条路不能再走。
library;

import 'package:flutter/widgets.dart';

class ScrollingTitle extends StatefulWidget {
  const ScrollingTitle({
    super.key,
    required this.child,
    this.gap = 56,
    this.pixelsPerSecond = 34,
    this.initialDelay = const Duration(milliseconds: 2500),
  });

  /// 单行内容（一般是 `Text` / 自动翻译文本，需自带 `maxLines: 1`）。
  final Widget child;

  /// 两份内容之间的空隙（逻辑像素），避免首尾粘在一起。
  final double gap;

  /// 滚动速度（逻辑像素/秒）；越慢越好读。
  final double pixelsPerSecond;

  /// 首次开始滚动前的静置时长。
  ///
  /// 刚打开页面时正文/图片还在加载，标题这时就动会明显卡一下；先让它站住
  /// 几秒再匀速滚，观感更稳（切换文章后也按同样节奏重新等）。
  final Duration initialDelay;

  @override
  State<ScrollingTitle> createState() => _ScrollingTitleState();
}

class _ScrollingTitleState extends State<ScrollingTitle> {
  final ScrollController _scroll = ScrollController();
  final GlobalKey _firstKey = GlobalKey();

  /// 每次重启自增：旧循环看到代号变化就退出，避免多个循环抢同一个控制器。
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _restart();
  }

  @override
  void didUpdateWidget(covariant ScrollingTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换了文章 / 换了标题：从头开始滚。
    _restart();
  }

  @override
  void dispose() {
    _generation++;
    _scroll.dispose();
    super.dispose();
  }

  void _restart() {
    final int gen = ++_generation;
    if (_scroll.hasClients) {
      _scroll.jumpTo(0);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _loop(gen));
  }

  Future<void> _loop(int gen) async {
    // 布局刚变化时宽度可能还没稳定，先让出一帧。
    await Future<void>.delayed(const Duration(milliseconds: 80));
    // 首屏静置：刚打开文章时正文/图片还在加载，这时候就动会明显卡一下。
    await Future<void>.delayed(widget.initialDelay);
    if (!mounted || gen != _generation) return;

    // 布局可能还没给出可滚范围（首帧 maxScrollExtent 为 0）：短暂轮询，
    // 而不是直接退出——之前那样一旦首帧没量到就再也不滚了。
    int waits = 0;
    while (mounted && gen == _generation) {
      if (!_scroll.hasClients) return;
      final RenderObject? ro = _firstKey.currentContext?.findRenderObject();
      if (ro is! RenderBox || !ro.hasSize) return;
      final double textWidth = ro.size.width;
      if (!textWidth.isFinite || textWidth <= 0) return;

      final double viewport = _scroll.position.viewportDimension;
      if (!viewport.isFinite || viewport <= 0) return;
      if (textWidth <= viewport + 1) {
        // 没超出可用宽度：不滚。标题变化会经 didUpdateWidget 重新进来。
        return;
      }

      // 一个循环的位移 = 一份文本宽 + 间隙。滚到这一点时，第二份刚好落到
      // 第一份的起始位置，此时跳回 0 视觉上完全等价（无缝接续）。
      final double period = textWidth + widget.gap;
      final double max = _scroll.position.maxScrollExtent;
      if (!max.isFinite || max <= 0) {
        if (++waits > 30) return; // 最多再等约 3 秒
        await Future<void>.delayed(const Duration(milliseconds: 100));
        continue;
      }
      waits = 0;
      final double target = period <= max ? period : max;
      final int rawMs = (target / widget.pixelsPerSecond * 1000).round();
      final int ms = rawMs < 400 ? 400 : rawMs;

      await _scroll.animateTo(
        target,
        duration: Duration(milliseconds: ms),
        curve: Curves.linear,
      );
      if (!mounted || gen != _generation || !_scroll.hasClients) return;
      _scroll.jumpTo(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: SingleChildScrollView(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        // 手动拖动会和 AppBar 的点击区域抢手势，这里只让代码驱动。
        physics: const NeverScrollableScrollPhysics(),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            KeyedSubtree(key: _firstKey, child: widget.child),
            SizedBox(width: widget.gap),
            // 副本只为接续滚动，读屏时不重复朗读。
            ExcludeSemantics(child: widget.child),
          ],
        ),
      ),
    );
  }
}
