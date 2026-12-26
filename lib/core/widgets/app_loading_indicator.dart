import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import '../theme/nex_surface_scope.dart';
import '../theme/app_tokens.dart';

/// 统一加载指示器。
///
/// - expressive 且允许动效：使用 `material_ui` 官方 M3E [LoadingIndicator]
///   （形状变形 + 旋转）；
/// - focus（阅读 / 播放）或系统「减少动画」：展示静止的三点形态，不启动
///   任何 Ticker / 无限动画。
///
/// API 与旧版兼容（message / center），所有调用点无需改动。
class AppLoadingIndicator extends StatelessWidget {
  final String? message; // 来自 l10n
  final bool center;
  const AppLoadingIndicator({
    super.key,
    this.message,
    this.center = true,
  });

  @override
  Widget build(BuildContext context) {
    final bool useExpressiveLoading =
        NexSurfaceScope.allowsExpressiveMotion(context);
    final Widget child = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (useExpressiveLoading)
          const LoadingIndicator(
            constraints: BoxConstraints.tightFor(width: 44, height: 44),
          )
        else
          const AppBouncingDots(),
        if (message != null) ...<Widget>[
          const SizedBox(height: AppTokens.spaceMd),
          Text(message!, style: Theme.of(context).textTheme.bodyMedium),
        ],
      ],
    );
    return center ? Center(child: child) : child;
  }
}

/// 三点弹跳动画本体（可单独嵌入按钮 / 行内等紧凑场景）。
class AppBouncingDots extends StatefulWidget {
  const AppBouncingDots({
    super.key,
    this.dotSize = 9,
    this.color,
  });

  /// 单个圆点直径。
  final double dotSize;

  /// 圆点颜色；默认主题主色。
  final Color? color;

  @override
  State<AppBouncingDots> createState() => _AppBouncingDotsState();
}

class _AppBouncingDotsState extends State<AppBouncingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  bool _animate = false;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool allowed = NexSurfaceScope.allowsExpressiveMotion(context);
    if (allowed == _animate) return;
    _animate = allowed;
    if (allowed) {
      _ctrl.repeat();
    } else {
      _ctrl.stop();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool isDark = scheme.brightness == Brightness.dark;
    final Color rawColor = widget.color ?? scheme.primary;
    // 暗色模式：改用低对比的中性灰（outline），并大幅压低透明度。
    // 亮色 primary 在黑底上满透明度（1.0）会刺眼；这里峰值降到约 0.45，
    // 圆点呈柔和灰、近乎「半透明呼吸」，不再夺目。
    final Color color = isDark ? scheme.outline : rawColor;
    final double baseAlpha = isDark ? 0.22 : 0.55;
    final double liftAlpha = isDark ? 0.23 : 0.45;
    final double size = widget.dotSize;
    // 弹跳高度约 1.1 倍点径，视觉轻快不夸张。
    final double bounce = size * 1.1;
    // focus（阅读 / 播放）与系统「减少动画」下不启动无限弹跳，只渲染静止三点。
    if (!_animate) {
      return SizedBox(
        height: size + bounce + 4,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: List<Widget>.generate(
            3,
            (_) => Padding(
              padding: EdgeInsets.symmetric(horizontal: size * 0.28),
              child: Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: baseAlpha),
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
        ),
      );
    }
    return SizedBox(
      height: size + bounce + 4,
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (context, _) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: List<Widget>.generate(3, (int i) {
              // 每个点错峰 0.145（≈160ms），只在前 55% 周期内完成一次上抛，
              // 其余时间停在地面，形成「哒-哒-哒…停」的波浪节奏。
              final double t = (_ctrl.value - i * 0.145) % 1.0;
              final double phase = t < 0 ? t + 1.0 : t;
              double lift = 0;
              if (phase < 0.55) {
                // 正弦上抛：0→1→0，天然的加速/减速手感。
                lift = math.sin(phase / 0.55 * math.pi);
              }
              // 顶点轻微放大 + 提亮，落地还原。
              final double scale = 1.0 + 0.18 * lift;
              return Padding(
                padding: EdgeInsets.symmetric(horizontal: size * 0.28),
                child: Transform.translate(
                  offset: Offset(0, -bounce * lift),
                  child: Transform.scale(
                    scale: scale,
                    child: Container(
                      width: size,
                      height: size,
                      decoration: BoxDecoration(
                        color: color.withValues(
                            alpha: baseAlpha + liftAlpha * lift),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
              );
            }),
          );
        },
      ),
    );
  }
}
