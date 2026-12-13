/// 单行标题的自动滚动（跑马灯）。
///
/// 用在 AppBar title：标题比可用宽度长时，先停一下再缓慢滚到末尾、停一下再
/// 滚回开头，循环往复；没超出宽度时完全不动（不浪费动画）。
///
/// 为什么不用 GestureDetector/Ticker 自己算偏移：滚动视图的
/// `maxScrollExtent` 天然就是「需要滚多少」，文本换行/换字体/换文章后重新
/// 测量即可，不需要手动测量文本宽度，也不会因字号变化算错。
library;

import 'package:flutter/widgets.dart';

class ScrollingTitle extends StatefulWidget {
  const ScrollingTitle({
    super.key,
    required this.child,
    this.pause = const Duration(milliseconds: 1400),
    this.pixelsPerSecond = 32,
  });

  /// 单行内容（一般是 `Text` / 自动翻译文本，需自带 `maxLines: 1`）。
  final Widget child;

  /// 滚到两端后的停留时长。
  final Duration pause;

  /// 滚动速度（逻辑像素/秒）；越慢越好读。
  final double pixelsPerSecond;

  @override
  State<ScrollingTitle> createState() => _ScrollingTitleState();
}

class _ScrollingTitleState extends State<ScrollingTitle> {
  final ScrollController _scroll = ScrollController();

  /// 每次重启自增：旧的循环看到代号变化就退出，避免多个循环抢同一个控制器。
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _restart();
  }

  @override
  void didUpdateWidget(covariant ScrollingTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换了文章 / 换了标题：从头开始滚，别停在上一段的偏移上。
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
    // 等一帧让新标题完成布局，再决定要不要滚。
    WidgetsBinding.instance.addPostFrameCallback((_) => _loop(gen));
  }

  Future<void> _loop(int gen) async {
    // 布局刚变化时 maxScrollExtent 可能还没稳定，先让出一帧。
    await Future<void>.delayed(const Duration(milliseconds: 80));
    while (mounted && gen == _generation) {
      if (!_scroll.hasClients) return;
      final double max = _scroll.position.maxScrollExtent;
      if (max <= 1) {
        // 标题没超出可视宽度：不滚。标题变化会经 didUpdateWidget 重新进来。
        return;
      }
      await Future<void>.delayed(widget.pause);
      if (!_ready(gen)) return;

      final int rawMs =
          (max / widget.pixelsPerSecond * 1000).round();
      final int ms = rawMs < 300 ? 300 : (rawMs > 60000 ? 60000 : rawMs);
      await _scroll.animateTo(
        max,
        duration: Duration(milliseconds: ms),
        curve: Curves.linear,
      );
      if (!_ready(gen)) return;

      await Future<void>.delayed(widget.pause);
      if (!_ready(gen)) return;

      // 循环滚动：滚到末尾直接跳回开头继续滚，不反向滚回去。
      // 反向滚会让长标题来回晃、读起来更累；跳回只在一瞬间，读感更接近跑马灯。
      _scroll.jumpTo(0);
      await Future<void>.delayed(
        Duration(milliseconds: widget.pause.inMilliseconds ~/ 3),
      );
    }
  }

  bool _ready(int gen) =>
      mounted && gen == _generation && _scroll.hasClients;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: SingleChildScrollView(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        // 手动拖动会和 AppBar 的点击区域抢手势，这里只让代码驱动。
        physics: const NeverScrollableScrollPhysics(),
        child: widget.child,
      ),
    );
  }
}
