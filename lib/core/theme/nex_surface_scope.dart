import 'dart:async';

import 'package:material_ui/material_ui.dart';
import '../settings/panel_size_settings.dart';
import 'app_tokens.dart';
import 'nex_expressive_theme.dart';
import 'nex_m3e.dart';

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

/// 底部面板内容可用的最大高度（用于替代各面板里写死的
/// `MediaQuery.sizeOf(context).height * 系数`）。
///
/// 当面板处于可拖动调高的容器内（见 [showNexFocusPanel] 的 `resizableKey`）
/// 时返回当前调节后的高度；否则回落到调用方原本的屏幕比例，保持横屏
/// 侧边抽屉 / 普通弹层行为不变。
double nexSheetMaxHeight(BuildContext context, double fallbackFactor) {
  final double? override = _NexSheetHeightScope.maybeOf(context);
  if (override != null) return override;
  return MediaQuery.sizeOf(context).height * fallbackFactor;
}

/// 可调高度面板内部向子树广播当前最大高度。
class _NexSheetHeightScope extends InheritedWidget {
  const _NexSheetHeightScope({
    required this.maxHeight,
    required super.child,
  });

  final double maxHeight;

  static double? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_NexSheetHeightScope>()
      ?.maxHeight;

  @override
  bool updateShouldNotify(_NexSheetHeightScope oldWidget) =>
      maxHeight != oldWidget.maxHeight;
}

/// 沉浸式面板统一入口：竖屏从底部弹出（沿用 [showNexFocusModalBottomSheet]），
/// 横屏从屏幕右侧滑出，避免宽屏下底部面板遮挡画面中央。
///
/// [resizableKey] 非空时，竖屏底部面板顶部出现可上下拖动的横条，拖动实时
/// 改变面板最大高度并持久化到该 key（横屏侧边抽屉忽略此参数）。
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
  String? resizableKey,
}) async {
  final bool landscape =
      MediaQuery.maybeOf(context)?.orientation == Orientation.landscape;
  if (!landscape) {
    Future<T?> showPortrait(WidgetBuilder sheetBuilder) {
      return showNexFocusModalBottomSheet<T>(
        context: context,
        builder: sheetBuilder,
        backgroundColor: backgroundColor,
        barrierLabel: barrierLabel,
        elevation: elevation,
        shape: shape,
        clipBehavior: clipBehavior,
        constraints: constraints,
        barrierColor: barrierColor,
        isScrollControlled: isScrollControlled,
        scrollControlDisabledMaxHeightRatio:
            scrollControlDisabledMaxHeightRatio,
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

    if (resizableKey == null) return showPortrait(builder);
    final double? initialFraction =
        await PanelSizeSettingsStore.instance.getFraction(resizableKey);
    if (!context.mounted) return null;
    return showPortrait(
      (BuildContext ctx) => _ResizableSheetBody(
        storageKey: resizableKey,
        initialFraction: initialFraction,
        builder: builder,
      ),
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

/// 可调高度的底部面板包装：顶部带拖动横条，上下拖动改变最大高度。
///
/// [initialFraction] 为空表示尚未保存过高度：面板先按内容自适应（不额外
/// 施加高度上限），首次拖动时从当前实际高度继续调节，松手后持久化。
class _ResizableSheetBody extends StatefulWidget {
  const _ResizableSheetBody({
    required this.storageKey,
    required this.initialFraction,
    required this.builder,
  });

  final String storageKey;
  final double? initialFraction;
  final WidgetBuilder builder;

  @override
  State<_ResizableSheetBody> createState() => _ResizableSheetBodyState();
}

class _ResizableSheetBodyState extends State<_ResizableSheetBody> {
  final GlobalKey _rootKey = GlobalKey();
  late double? _fraction;
  double _dragStartHeight = 0;
  double _dragOffset = 0;

  @override
  void initState() {
    super.initState();
    _fraction = widget.initialFraction;
  }

  void _onDragStart(DragStartDetails details) {
    final RenderBox? box =
        _rootKey.currentContext?.findRenderObject() as RenderBox?;
    _dragStartHeight = box?.size.height ?? 0;
    _dragOffset = 0;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    final double screenHeight = MediaQuery.sizeOf(context).height;
    if (screenHeight <= 0 || _dragStartHeight <= 0) return;
    _dragOffset += details.delta.dy;
    final double next = ((_dragStartHeight - _dragOffset) / screenHeight)
        .clamp(PanelSizeSettings.minFraction, PanelSizeSettings.maxFraction);
    if (next != _fraction) {
      setState(() => _fraction = next);
    }
  }

  void _onDragEnd(DragEndDetails details) {
    final double? fraction = _fraction;
    if (fraction == null) return;
    unawaited(
      PanelSizeSettingsStore.instance.setFraction(widget.storageKey, fraction),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double? fraction = _fraction;
    final double screenHeight = MediaQuery.sizeOf(context).height;
    final double? maxHeight =
        fraction == null ? null : fraction * screenHeight;
    final Widget body = Builder(builder: widget.builder);
    return ConstrainedBox(
      key: _rootKey,
      constraints: maxHeight == null
          ? const BoxConstraints()
          : BoxConstraints(maxHeight: maxHeight),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          NexSheetDragHandle(
            onVerticalDragStart: _onDragStart,
            onVerticalDragUpdate: _onDragUpdate,
            onVerticalDragEnd: _onDragEnd,
          ),
          Flexible(
            child: maxHeight == null
                ? body
                : _NexSheetHeightScope(maxHeight: maxHeight, child: body),
          ),
        ],
      ),
    );
  }
}

/// M3E 风格短横条：全圆角胶囊拖动把手（点击区加宽、视觉保持细条）。
///
/// 用于底部面板顶部，按住上下拖动调节面板高度；播放器弹层与阅读器
/// 内联设置面板共用同一样式。
class NexSheetDragHandle extends StatelessWidget {
  const NexSheetDragHandle({
    super.key,
    required this.onVerticalDragStart,
    required this.onVerticalDragUpdate,
    required this.onVerticalDragEnd,
    this.color,
  });

  final GestureDragStartCallback onVerticalDragStart;
  final GestureDragUpdateCallback onVerticalDragUpdate;
  final GestureDragEndCallback onVerticalDragEnd;

  /// 把手颜色；null 时取主题底部弹层的 dragHandleColor。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color pill = color ??
        theme.bottomSheetTheme.dragHandleColor ??
        theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: onVerticalDragStart,
      onVerticalDragUpdate: onVerticalDragUpdate,
      onVerticalDragEnd: onVerticalDragEnd,
      child: SizedBox(
        height: 32,
        width: double.infinity,
        child: Center(
          child: Container(
            width: 40,
            height: 5,
            decoration: BoxDecoration(
              color: pill,
              borderRadius: BorderRadius.circular(NexM3E.radiusFull),
            ),
          ),
        ),
      ),
    );
  }
}

/// 已知当前面板高度比例时的拖动把手封装：自动换算拖动增量并按范围夹取。
class NexSheetHeightDragHandle extends StatefulWidget {
  const NexSheetHeightDragHandle({
    super.key,
    required this.heightFraction,
    required this.onChanged,
    this.onChangeEnd,
    this.color,
  });

  /// 当前面板高度占屏幕高度比例。
  final double heightFraction;

  /// 拖动过程中实时回调新比例。
  final ValueChanged<double> onChanged;

  /// 松手回调（用于持久化最终比例）。
  final ValueChanged<double>? onChangeEnd;

  final Color? color;

  @override
  State<NexSheetHeightDragHandle> createState() =>
      _NexSheetHeightDragHandleState();
}

class _NexSheetHeightDragHandleState extends State<NexSheetHeightDragHandle> {
  double _startFraction = 0;
  double _dragDistance = 0;
  double _lastFraction = 0;

  void _onStart(DragStartDetails details) {
    _startFraction = widget.heightFraction;
    _lastFraction = widget.heightFraction;
    _dragDistance = 0;
  }

  void _onUpdate(DragUpdateDetails details) {
    final double screenHeight = MediaQuery.sizeOf(context).height;
    if (screenHeight <= 0) return;
    _dragDistance += details.delta.dy;
    final double next = (_startFraction - _dragDistance / screenHeight)
        .clamp(PanelSizeSettings.minFraction, PanelSizeSettings.maxFraction)
        .toDouble();
    if (next != _lastFraction) {
      _lastFraction = next;
      widget.onChanged(next);
    }
  }

  void _onEnd(DragEndDetails details) {
    widget.onChangeEnd?.call(_lastFraction);
  }

  @override
  Widget build(BuildContext context) {
    return NexSheetDragHandle(
      color: widget.color,
      onVerticalDragStart: _onStart,
      onVerticalDragUpdate: _onUpdate,
      onVerticalDragEnd: _onEnd,
    );
  }
}
