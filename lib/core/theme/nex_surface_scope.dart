import 'package:material_ui/material_ui.dart';
import 'app_tokens.dart';
import 'nex_expressive_theme.dart';

/// 界面表面风格：非沉浸页可使用 M3 Expressive；沉浸阅读/播放页固定 Focus。
enum NexSurfaceStyle { expressive, focus }

/// 场景隔离标记。
///
/// 未显式包裹时默认 [NexSurfaceStyle.expressive]；阅读器与播放器必须显式用
/// [NexSurfaceScope.focus] 包裹，其内部浮层也要通过 [showNexFocusDialog] /
/// [showNexFocusModalBottomSheet] 捕获到 focus 子树，避免 Navigator 新路由
/// 回落到根 expressive。
class NexSurfaceScope extends InheritedTheme {
  NexSurfaceScope({
    super.key,
    required this.style,
    required Widget child,
  }) : super(child: _NexSurfaceTheme(child: child));

  NexSurfaceScope.expressive({super.key, required Widget child})
      : style = NexSurfaceStyle.expressive,
        super(child: _NexSurfaceTheme(child: child));

  NexSurfaceScope.focus({super.key, required Widget child})
      : style = NexSurfaceStyle.focus,
        super(child: _NexSurfaceTheme(child: child));

  final NexSurfaceStyle style;

  static NexSurfaceStyle of(BuildContext context) =>
      maybeOf(context) ?? NexSurfaceStyle.expressive;

  static NexSurfaceStyle? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NexSurfaceScope>()?.style;

  static bool isFocus(BuildContext context) =>
      of(context) == NexSurfaceStyle.focus;

  static bool isExpressive(BuildContext context) =>
      of(context) == NexSurfaceStyle.expressive;

  /// 是否允许播放 Expressive 强动效（弹簧、形状变形）。
  ///
  /// 沉浸 focus 永远不允许；系统关闭动画时也关闭，但静态 M3E 形态仍可保留。
  static bool allowsExpressiveMotion(BuildContext context) {
    if (!isExpressive(context)) return false;
    return !(MediaQuery.maybeOf(context)?.disableAnimations ?? false);
  }

  static bool reduceMotionOf(BuildContext context) =>
      MediaQuery.maybeOf(context)?.disableAnimations ?? false;

  /// 作为 [InheritedTheme] 被 [showDialog] / [showModalBottomSheet] / 弹出菜单
  /// 的路由捕获，使从 focus 子树内打开的浮层自动保持 focus。
  @override
  Widget wrap(BuildContext context, Widget child) {
    // 通过主构造器重新包一层主题，浮层内按钮 variant 与作用域保持一致。
    return NexSurfaceScope(style: style, child: child);
  }

  @override
  bool updateShouldNotify(NexSurfaceScope oldWidget) =>
      style != oldWidget.style;
}

/// 给作用域子树切换组件主题：expressive 表面启用 M3E（含按钮 variant），
/// focus 表面回退标准 M3。系统「减少动画」只关闭形变动效，静态 M3E 保留。
///
/// 作为 [NexSurfaceScope.child] 的结构包装而不依赖 InheritedWidget 的 build，
/// 这样 [InheritedTheme.wrap] 捕获浮层时也会自动带上同一主题覆盖。
class _NexSurfaceTheme extends StatelessWidget {
  const _NexSurfaceTheme({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: NexExpressiveTheme.resolve(
        Theme.of(context),
        expressive: NexSurfaceScope.isExpressive(context),
      ),
      child: child,
    );
  }
}

WidgetBuilder _focusRouteBuilder(WidgetBuilder builder) {
  return (BuildContext routeContext) =>
      NexSurfaceScope.focus(child: builder(routeContext));
}

/// 与 [showDialog] 参数一致，只额外把弹窗内容包进 [NexSurfaceScope.focus]。
///
/// 阅读器/播放器中的弹窗必须使用本函数（或显式包 focus），因为 showDialog 的
/// 新路由挂在 Navigator overlay 上，不会继承调用页面 build 内的 focus 子树。
Future<T?> showNexFocusDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
  String? barrierLabel,
  bool useSafeArea = true,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
  Offset? anchorPoint,
  TraversalEdgeBehavior? traversalEdgeBehavior,
  bool fullscreenDialog = false,
  bool? requestFocus,
  AnimationStyle? animationStyle,
}) {
  return showDialog<T>(
    context: context,
    builder: _focusRouteBuilder(builder),
    barrierDismissible: barrierDismissible,
    barrierColor: barrierColor,
    barrierLabel: barrierLabel,
    useSafeArea: useSafeArea,
    useRootNavigator: useRootNavigator,
    routeSettings: routeSettings,
    anchorPoint: anchorPoint,
    traversalEdgeBehavior: traversalEdgeBehavior,
    fullscreenDialog: fullscreenDialog,
    requestFocus: requestFocus,
    animationStyle: animationStyle,
  );
}

/// 与 [showModalBottomSheet] 参数一致，只额外把面板内容包进 focus。
Future<T?> showNexFocusModalBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  String? barrierLabel,
  double? elevation,
  ShapeBorder? shape,
  Clip? clipBehavior,
  BoxConstraints? constraints,
  Color? barrierColor,
  bool isScrollControlled = false,
  double scrollControlDisabledMaxHeightRatio = 9 / 16,
  bool useRootNavigator = false,
  bool isDismissible = true,
  bool enableDrag = true,
  bool? showDragHandle,
  bool useSafeArea = false,
  RouteSettings? routeSettings,
  AnimationController? transitionAnimationController,
  Offset? anchorPoint,
  AnimationStyle? sheetAnimationStyle,
  bool? requestFocus,
}) {
  return showModalBottomSheet<T>(
    context: context,
    builder: _focusRouteBuilder(builder),
    backgroundColor: backgroundColor,
    barrierLabel: barrierLabel,
    elevation: elevation,
    shape: shape,
    clipBehavior: clipBehavior,
    constraints: constraints,
    barrierColor: barrierColor,
    isScrollControlled: isScrollControlled,
    scrollControlDisabledMaxHeightRatio: scrollControlDisabledMaxHeightRatio,
    useRootNavigator: useRootNavigator,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    showDragHandle: showDragHandle,
    useSafeArea: useSafeArea,
    routeSettings: routeSettings,
    transitionAnimationController: transitionAnimationController,
    anchorPoint: anchorPoint,
    sheetAnimationStyle: sheetAnimationStyle,
    requestFocus: requestFocus,
  );
}

/// 沉浸式面板统一入口：竖屏从底部弹出（沿用 [showNexFocusModalBottomSheet]），
/// 横屏从屏幕右侧滑出，避免宽屏下底部面板遮挡画面中央。
///
/// 仅用于播放器 / 阅读器等 focus 场景；横屏分支忽略底部 sheet 专属参数
/// （[enableDrag] / [showDragHandle] / [shape] 等，统一使用左侧圆角抽屉）。
Future<T?> showNexFocusPanel<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = true,
  Color? backgroundColor,
  String? barrierLabel,
  double? elevation,
  ShapeBorder? shape,
  Clip? clipBehavior,
  BoxConstraints? constraints,
  Color? barrierColor,
  bool isDismissible = true,
  bool enableDrag = true,
  bool? showDragHandle,
  bool useSafeArea = false,
  bool useRootNavigator = false,
  double scrollControlDisabledMaxHeightRatio = 9 / 16,
  Offset? anchorPoint,
  AnimationStyle? sheetAnimationStyle,
  bool? requestFocus,
}) {
  final bool landscape =
      MediaQuery.maybeOf(context)?.orientation == Orientation.landscape;
  if (!landscape) {
    return showNexFocusModalBottomSheet<T>(
      context: context,
      builder: builder,
      backgroundColor: backgroundColor,
      barrierLabel: barrierLabel,
      elevation: elevation,
      shape: shape,
      clipBehavior: clipBehavior,
      constraints: constraints,
      barrierColor: barrierColor,
      isScrollControlled: isScrollControlled,
      scrollControlDisabledMaxHeightRatio: scrollControlDisabledMaxHeightRatio,
      useRootNavigator: useRootNavigator,
      isDismissible: isDismissible,
      enableDrag: enableDrag,
      showDragHandle: showDragHandle,
      useSafeArea: useSafeArea,
      anchorPoint: anchorPoint,
      sheetAnimationStyle: sheetAnimationStyle,
      requestFocus: requestFocus,
    );
  }

  return showGeneralDialog<T>(
    context: context,
    useRootNavigator: useRootNavigator,
    barrierDismissible: isDismissible,
    barrierColor: barrierColor ?? Colors.black54,
    barrierLabel:
        barrierLabel ?? MaterialLocalizations.of(context).modalBarrierDismissLabel,
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (
      BuildContext routeContext,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
    ) {
      final mq = MediaQuery.of(routeContext);
      final double width = (mq.size.width * 0.46).clamp(280.0, 420.0);
      return NexSurfaceScope.focus(
        child: Align(
          alignment: Alignment.centerRight,
          child: SizedBox(
            width: width,
            height: mq.size.height,
            child: Material(
              color: backgroundColor ??
                  Theme.of(routeContext).colorScheme.surface,
              elevation: elevation ?? 8,
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadius.horizontal(
                  left: Radius.circular(AppTokens.radiusLg),
                ),
              ),
              clipBehavior: clipBehavior ?? Clip.antiAlias,
              // 用 Builder 把 builder 的 context 放进 focus 子树内。
              child: Builder(builder: builder),
            ),
          ),
        ),
      );
    },
    transitionBuilder: (
      BuildContext context,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
      Widget child,
    ) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(1, 0),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      );
    },
  );
}
