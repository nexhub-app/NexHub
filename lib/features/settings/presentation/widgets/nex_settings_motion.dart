/// 设置页专属 M3E 动效：弹簧折叠、弹出揭示、页面弹簧路由与弹窗/弹层助手。
///
/// 与全站共享的 [NexM3E] 令牌配合：高度折叠使用 Expressive 默认空间弹簧，
/// 弹窗 / 菜单使用带轻微过冲的快速空间弹簧，页面转场使用强动效大形变曲线。
library;

import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/nex_m3e.dart';
import '../../../../core/theme/nex_surface_scope.dart';
import '../../../../core/widgets/app_backdrop.dart';

/// 弹簧折叠容器。
///
/// 展开时用 M3E Expressive 默认空间弹簧驱动高度；收起时用强动效加速曲线
/// 快速退出。完全收起后不保留子内容（与旧实现一致，也避免隐藏内容被测试或
/// 读屏器继续找到）。
class NexM3ESpringFold extends StatefulWidget {
  const NexM3ESpringFold({
    super.key,
    required this.expanded,
    required this.child,
    this.collapseDuration = const Duration(milliseconds: 260),
    this.fade = false,
  });

  final bool expanded;
  final Widget child;
  final Duration collapseDuration;

  /// 展开/收起时是否叠加淡入淡出（Spatial 动效通常只做形变，淡入仅辅助）。
  final bool fade;

  @override
  State<NexM3ESpringFold> createState() => _NexM3ESpringFoldState();
}

class _NexM3ESpringFoldState extends State<NexM3ESpringFold>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late bool _showChild;

  @override
  void initState() {
    super.initState();
    _showChild = widget.expanded;
    _controller = AnimationController(
      vsync: this,
      value: widget.expanded ? 1.0 : 0.0,
    )..addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted && _showChild) {
      setState(() => _showChild = false);
    }
  }

  @override
  void didUpdateWidget(covariant NexM3ESpringFold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded == widget.expanded) return;
    _applyState();
  }

  void _applyState() {
    final bool reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final bool animate =
        !reduce && NexSurfaceScope.allowsExpressiveMotion(context);
    if (widget.expanded) {
      if (!_showChild) setState(() => _showChild = true);
      if (!animate) {
        _controller.stop();
        _controller.value = 1.0;
        return;
      }
      _controller.animateWith(
        SpringSimulation(
          NexM3E.expressiveSpring,
          _controller.value,
          1.0,
          _controller.velocity,
        ),
      );
    } else {
      if (!animate) {
        _controller.stop();
        _controller.value = 0.0;
        if (_showChild) setState(() => _showChild = false);
        return;
      }
      _controller.animateBack(
        0.0,
        duration: widget.collapseDuration,
        curve: NexM3E.emphasizedAccelerate,
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_showChild) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (BuildContext context, Widget? child) {
        final double raw = _controller.value;
        final double height = raw.clamp(0.0, 1.0);
        Widget content = ClipRect(
          child: Align(
            alignment: Alignment.topLeft,
            heightFactor: height,
            child: SizedBox(width: double.infinity, child: child),
          ),
        );
        if (widget.fade) {
          final double t = ((raw - 0.05) / 0.7).clamp(0.0, 1.0);
          content = Opacity(
            opacity: NexM3E.emphasized.transform(t),
            child: content,
          );
        }
        return content;
      },
    );
  }
}

/// 带轻微过冲的弹簧揭示：用于弹窗内容与菜单形态的小尺度形变。
///
/// 控制器上限设到 1.2，允许 M3E Expressive 快速空间弹簧的真实过冲；
/// 透明度在 0.75 处即达到 1，不把过冲带进透明度（避免断言与闪烁）。
class NexM3ESpringReveal extends StatefulWidget {
  const NexM3ESpringReveal({
    super.key,
    required this.child,
    this.fromScale = 0.9,
  });

  final Widget child;
  final double fromScale;

  @override
  State<NexM3ESpringReveal> createState() => _NexM3ESpringRevealState();
}

class _NexM3ESpringRevealState extends State<NexM3ESpringReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      lowerBound: 0.0,
      upperBound: 1.2,
      value: 0.0,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!NexSurfaceScope.allowsExpressiveMotion(context)) {
      _controller.stop();
      _controller.value = 1.0;
      return;
    }
    if (_controller.value == 0.0) {
      _controller.animateWith(
        SpringSimulation(
          NexM3E.expressiveFastSpring,
          0.0,
          1.0,
          0.0,
        ),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!NexSurfaceScope.allowsExpressiveMotion(context)) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (BuildContext context, Widget? child) {
        // 弹簧过冲只进入缩放；透明度先夹到 0..1，避免 Curve.transform 断言。
        final double t = _controller.value.clamp(0.0, 1.0);
        final double opacityInterval = const Interval(
          0.0,
          0.85,
          curve: NexM3E.emphasized,
        ).transform(t);
        final double scale =
            widget.fromScale + (1.0 - widget.fromScale) * _controller.value;
        return Opacity(
          opacity: opacityInterval.clamp(0.0, 1.0),
          child: Transform.scale(scale: scale, child: child),
        );
      },
    );
  }
}

/// 设置子页转场：M3E 强动效空间路由（淡入 + 轻微上移 + 平滑缩放）。
class NexM3ESettingsPageRoute<T> extends PageRouteBuilder<T> {
  NexM3ESettingsPageRoute({
    required WidgetBuilder builder,
    super.settings,
    super.fullscreenDialog,
  }) : super(
          transitionDuration: const Duration(milliseconds: 480),
          reverseTransitionDuration: const Duration(milliseconds: 320),
          pageBuilder: (
            BuildContext context,
            Animation<double> animation,
            Animation<double> secondaryAnimation,
          ) =>
              appBackdropRouteBuilder(builder)(context),
          transitionsBuilder: (
            BuildContext context,
            Animation<double> animation,
            Animation<double> secondaryAnimation,
            Widget child,
          ) {
            if (!NexSurfaceScope.isExpressive(context) ||
                !NexSurfaceScope.allowsExpressiveMotion(context)) {
              return child;
            }
            final Animation<double> fade = animation.drive(
              CurveTween(curve: NexM3E.emphasized),
            );
            final Animation<Offset> slide = animation.drive(
              Tween<Offset>(
                begin: const Offset(0, 0.035),
                end: Offset.zero,
              ).chain(CurveTween(curve: NexM3E.emphasizedDecelerate)),
            );
            final Animation<double> scale = animation.drive(
              Tween<double>(
                begin: 0.92,
                end: 1.0,
              ).chain(CurveTween(curve: NexM3E.emphasizedDecelerate)),
            );
            return FadeTransition(
              opacity: fade,
              child: SlideTransition(
                position: slide,
                child: ScaleTransition(scale: scale, child: child),
              ),
            );
          },
        );
}

/// 与系统「减少动画」兼容的弹窗样式。
///
/// 对话框路由的淡入/缩放由 [NexM3ESpringReveal] 负责真实弹簧过冲，
/// 路由本身只做 M3E emphasized 加/减速，避免透明度被过冲曲线推出 0..1。
AnimationStyle? nexM3ESettingsPopupStyle(BuildContext context) {
  if (!NexSurfaceScope.isExpressive(context) ||
      !NexSurfaceScope.allowsExpressiveMotion(context)) {
    return null;
  }
  return const AnimationStyle(
    curve: NexM3E.emphasizedDecelerate,
    duration: Duration(milliseconds: 360),
    reverseCurve: NexM3E.emphasizedAccelerate,
    reverseDuration: Duration(milliseconds: 220),
  );
}

/// 底部弹层的 M3E 路由样式。
///
/// BottomSheet 路由曲线只允许返回 0..1：Material 的 sheet 位移直接消费这条
/// 曲线，传入过冲弹簧会让整块面板先越过目标再回弹，和遮罩/圆角裁剪不同步，
/// 产生明显跳跃。这里用强调减速完成顺滑进入，收起用强调加速快速退出；
/// 面板内部的小尺度控件由各自的弹簧/脉冲负责。
AnimationStyle? nexM3ESettingsSheetStyle(BuildContext context) {
  if (!NexSurfaceScope.isExpressive(context) ||
      !NexSurfaceScope.allowsExpressiveMotion(context)) {
    return null;
  }
  return const AnimationStyle(
    curve: NexM3E.emphasizedDecelerate,
    duration: Duration(milliseconds: 420),
    reverseCurve: NexM3E.emphasizedAccelerate,
    reverseDuration: Duration(milliseconds: 220),
  );
}

/// 设置页弹窗统一入口：M3E 弹窗路由动效 + 内容弹簧揭示。
Future<T?> showNexSettingsDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
  String? barrierLabel,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
}) {
  final bool reveal = NexSurfaceScope.isExpressive(context) &&
      NexSurfaceScope.allowsExpressiveMotion(context);
  return showDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierColor: barrierColor,
    barrierLabel: barrierLabel,
    useRootNavigator: useRootNavigator,
    routeSettings: routeSettings,
    animationStyle: nexM3ESettingsPopupStyle(context),
    builder: (BuildContext ctx) {
      final Widget dialog = builder(ctx);
      return reveal ? NexM3ESpringReveal(child: dialog) : dialog;
    },
  );
}

/// 设置页底部弹层统一入口：M3E 强调减速路由动效 + 大圆角 / 拖柄。
Future<T?> showNexSettingsSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool? showDragHandle,
  ShapeBorder? shape,
  Color? backgroundColor,
  bool useSafeArea = false,
  bool isDismissible = true,
  bool enableDrag = true,
  bool useRootNavigator = false,
  RouteSettings? routeSettings,
}) {
  final bool expressive = NexSurfaceScope.isExpressive(context);
  return showModalBottomSheet<T>(
    context: context,
    builder: builder,
    isScrollControlled: isScrollControlled,
    showDragHandle: showDragHandle ?? expressive,
    shape: shape ?? (expressive ? NexM3E.sheetShape : null),
    backgroundColor: backgroundColor,
    useSafeArea: useSafeArea,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    useRootNavigator: useRootNavigator,
    routeSettings: routeSettings,
    sheetAnimationStyle: nexM3ESettingsSheetStyle(context),
  );
}
