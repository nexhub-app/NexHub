import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/nex_surface_scope.dart';

/// M3E 主框架的「流动氛围」背景。
///
/// 在 surface 底色上叠加三团随主题色缓慢游走的柔和色晕：
/// - Expressive 且允许动效：18 秒一个循环，色团位置与半径轻微呼吸；
/// - 减少动画 / Focus：保留同一套静态渐变，不启动 ticker。
///
/// 页面本身保持透明，文字和卡片直接落在柔和的主题色氛围上；
/// 玻璃底栏 / 侧栏也能在模糊后透出流动的色彩层次。
class NexAmbientBackground extends StatefulWidget {
  const NexAmbientBackground({
    super.key,
    required this.child,
    this.period = const Duration(seconds: 18),
  });

  final Widget child;
  final Duration period;

  @override
  State<NexAmbientBackground> createState() => _NexAmbientBackgroundState();
}

class _NexAmbientBackgroundState extends State<NexAmbientBackground>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.period,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  @override
  void didUpdateWidget(covariant NexAmbientBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.period != widget.period) {
      _controller.duration = widget.period;
      if (_controller.isAnimating) _controller.repeat();
    }
    _syncMotion();
  }

  void _syncMotion() {
    final bool allowMotion = NexSurfaceScope.allowsExpressiveMotion(context);
    if (allowMotion) {
      if (!_controller.isAnimating) _controller.repeat();
    } else if (_controller.isAnimating) {
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool allowMotion = NexSurfaceScope.allowsExpressiveMotion(context);
    final _NexAmbientPainter staticPainter = _NexAmbientPainter(
      progress: 0,
      surface: cs.surface,
      primary: Color.lerp(cs.surface, cs.primaryContainer, 0.78)!,
      secondary: Color.lerp(cs.surface, cs.secondaryContainer, 0.62)!,
      tertiary: Color.lerp(cs.surface, cs.tertiaryContainer, 0.72)!,
    );
    final Widget background = allowMotion
        ? AnimatedBuilder(
            animation: _controller,
            builder: (BuildContext context, Widget? _) => CustomPaint(
              painter: _NexAmbientPainter(
                progress: _controller.value,
                surface: cs.surface,
                primary: staticPainter.primary,
                secondary: staticPainter.secondary,
                tertiary: staticPainter.tertiary,
              ),
            ),
          )
        : CustomPaint(painter: staticPainter);
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        RepaintBoundary(child: background),
        widget.child,
      ],
    );
  }
}

class _NexAmbientPainter extends CustomPainter {
  _NexAmbientPainter({
    required this.progress,
    required this.surface,
    required this.primary,
    required this.secondary,
    required this.tertiary,
  });

  final double progress;
  final Color surface;
  final Color primary;
  final Color secondary;
  final Color tertiary;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final Rect rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = surface);

    final double w = size.width;
    final double h = size.height;
    final double shortest = size.shortestSide;
    final double phase = progress * math.pi * 2;

    // 左上主色晕：缓慢横向摆动。
    _drawBlob(
      canvas,
      center: Offset(
        w * (0.16 + 0.10 * math.sin(phase)),
        h * (0.12 + 0.06 * math.cos(phase * 0.8)),
      ),
      radius: shortest * (0.96 + 0.08 * math.sin(phase * 1.3)),
      color: primary,
      alpha: 0.62,
    );
    // 右下第三色晕：与主色晕反向游走，形成流动感。
    _drawBlob(
      canvas,
      center: Offset(
        w * (0.86 + 0.09 * math.cos(phase * 0.9 + 0.5)),
        h * (0.66 + 0.12 * math.sin(phase * 0.7 + 0.8)),
      ),
      radius: shortest * (1.04 + 0.07 * math.cos(phase * 1.1)),
      color: tertiary,
      alpha: 0.58,
    );
    // 左下辅助色晕：低透明度，补足下半区层次。
    _drawBlob(
      canvas,
      center: Offset(
        w * (0.32 + 0.12 * math.sin(phase * 0.6 + 2.0)),
        h * (0.92 + 0.06 * math.cos(phase * 0.8 + 1.0)),
      ),
      radius: shortest * (0.72 + 0.06 * math.sin(phase * 0.9 + 1.2)),
      color: secondary,
      alpha: 0.42,
    );
  }

  void _drawBlob(
    Canvas canvas, {
    required Offset center,
    required double radius,
    required Color color,
    required double alpha,
  }) {
    final Paint paint = Paint()
      ..shader = RadialGradient(
        colors: <Color>[
          color.withValues(alpha: alpha),
          color.withValues(alpha: 0),
        ],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawCircle(center, radius, paint);
  }

  @override
  bool shouldRepaint(covariant _NexAmbientPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.surface != surface ||
        oldDelegate.primary != primary ||
        oldDelegate.secondary != secondary ||
        oldDelegate.tertiary != tertiary;
  }
}
