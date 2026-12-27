import 'package:material_ui/material_ui.dart';
import '../settings/general_settings.dart';
import '../theme/app_tokens.dart';
import '../theme/nex_m3e.dart';
import '../theme/nex_surface_scope.dart';
import '../utils/app_haptics.dart';
import 'app_glass_bar.dart';

/// 统一设计常量（仅本组件内部使用）。
const double _kPillW = 36; // 选中胶囊宽度（只罩图标）
const double _kPillH = 24; // 选中胶囊高度
const double _kPillWExpressive = 56; // M3E 选中胶囊宽度
const double _kPillHExpressive = 32; // M3E 选中胶囊高度
const double _kIconBox = 44; // 图标占位盒（留足缩放空间）
const double _kLabelGap = 4; // 图标与文字间距
const double _kLabelH = 12; // 文字估算高度（用于把胶囊对准图标中心）
const double _kFloatingBarHeight = 64; // 悬浮底栏高度
const double _kFloatingBarMargin = 16; // 悬浮底栏左右留白
const double _kFloatingBarBottomGap = 8; // 悬浮底栏距系统安全区下沿

/// 图标中心相对「单元格」的纵向偏移：列整体居中，图标盒在上、文字在下，
/// 故图标中心比单元格中心上移 (文字高 + 间距)/2。
double _iconCenterOffset(double cellMain) =>
    (cellMain - (_kIconBox + _kLabelGap + _kLabelH)) / 2 + _kIconBox / 2;

/// 应用导航栏统一封装。
///
/// 宽屏（≥ [AppTokens.desktopBreakpoint]）与窄屏共用**同一套视觉与动效**：
/// - expressive 表面：M3E 56×32 药丸（`secondaryContainer` /
///   `onSecondaryContainer`），选中图标 1.12 倍 + 弹簧滑动；
/// - focus（阅读 / 播放）表面：保留原 36×24 小胶囊与 `primary` 淡色体系；
/// - 系统「减少动画」时保留 M3E 静态药丸但位移/缩放时长归零。
///
/// API 保持与 [NavigationBar] 一致：
/// [selectedIndex] / [onDestinationSelected] / [destinations]。
class AppNavBar extends StatelessWidget {
  const AppNavBar({
    super.key,
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.destinations,
    this.store,
    this.hidden = false,
  });

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final List<NavigationDestination> destinations;

  /// 设置存储（测试注入；默认全局单例）。
  final GeneralSettingsStore? store;

  /// 仅悬浮底栏生效：true 时底栏向下滑出屏外，false 时带回弹弹出归位。
  ///
  /// 贴底通栏与宽屏侧栏忽略该值。
  final bool hidden;

  @override
  Widget build(BuildContext context) {
    final double width = MediaQuery.sizeOf(context).width;
    if (width >= AppTokens.desktopBreakpoint) {
      return _buildRail(context);
    }
    final GeneralSettingsStore settingsStore =
        store ?? GeneralSettingsStore.instance;
    return ListenableBuilder(
      listenable: settingsStore,
      builder: (BuildContext context, Widget? _) => _buildBar(
        context,
        floating: settingsStore.floatingBottomNav,
        settingsStore: settingsStore,
        hidden: hidden,
      ),
    );
  }

  /// 窄屏：底部横向导航（毛玻璃质感，底色来自主框架氛围层）。
  ///
  /// [floating] 为 true 时脱离屏幕左右与底边，渲染为圆角胶囊悬浮条：
  /// 左右留白、底部叠加系统安全区距离，并在胶囊下方投柔和阴影。
  /// [hidden] 为 true 时悬浮条向下滑出屏外（滚动收起）。
  Widget _buildBar(
    BuildContext context, {
    required bool floating,
    required GeneralSettingsStore settingsStore,
    required bool hidden,
  }) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final int n = destinations.length;
    final bool expressive = NexSurfaceScope.isExpressive(context);
    final double pillW = expressive ? _kPillWExpressive : _kPillW;
    final double pillH = expressive ? _kPillHExpressive : _kPillH;
    final Widget content = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final double w = c.maxWidth;
        final double h = c.maxHeight;
        final double itemW = w / n;
        final double iconCenterY = _iconCenterOffset(h);
        final double pillLeft = selectedIndex * itemW + (itemW - pillW) / 2;
        final double pillTop = iconCenterY - pillH / 2;
        return _NavStack(
          axis: Axis.horizontal,
          cs: cs,
          pillLeft: pillLeft,
          pillTop: pillTop,
          pillWidth: pillW,
          pillHeight: pillH,
          pillColor: expressive
              ? cs.secondaryContainer
              : cs.primary.withValues(alpha: 0.14),
          expressive: expressive,
          allowMotion: NexSurfaceScope.allowsExpressiveMotion(context),
          reduceMotion: NexSurfaceScope.reduceMotionOf(context),
          children: List<Widget>.generate(n, (int i) {
            return SizedBox(
              width: itemW,
              height: h,
              child: _AppNavItem(
                destination: destinations[i],
                selected: i == selectedIndex,
                onTap: () {
                  // MD3「Selected」：导航项单选 → tick。
                  AppHaptics.tick();
                  onDestinationSelected(i);
                },
              ),
            );
          }),
        );
      },
    );

    if (!floating) {
      return AppGlassBar(
        store: settingsStore,
        // 发丝顶边替代原 elevation 阴影：半透明栏上投影会透出模糊内容。
        border: Border(
          top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.4)),
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: AppTokens.bottomNavHeight,
            child: content,
          ),
        ),
      );
    }

    // 悬浮胶囊：圆角约等于半高，四周发丝边线 + 柔和投影区分层次。
    // 滑出/弹入外壳放在 Padding 内层，让它只作用于胶囊本身（向胶囊中心
    // 缩小 + 向下退出），左右与底部留白不参与变换。
    final BorderRadius radius =
        BorderRadius.circular(_kFloatingBarHeight / 2);
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    final double bottomInset = MediaQuery.paddingOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        _kFloatingBarMargin,
        0,
        _kFloatingBarMargin,
        bottomInset + _kFloatingBarBottomGap,
      ),
      child: _FloatingNavSlide(
        hidden: hidden,
        // 滑到完全看不见：胶囊高 + 距安全区间距 + 安全区本身。
        hideDistance:
            _kFloatingBarHeight + _kFloatingBarBottomGap + bottomInset,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: Colors.black.withValues(alpha: dark ? 0.45 : 0.14),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: radius,
            child: AppGlassBar(
              store: settingsStore,
              border: Border.all(
                color: cs.outlineVariant.withValues(alpha: 0.5),
              ),
              child: SizedBox(
                height: _kFloatingBarHeight,
                child: content,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 宽屏：左侧竖向导航（同套视觉与动效），项固定高度、顶部集中排列，
  /// 避免整屏均分导致过散。毛玻璃质感：模糊栏后氛围底色（不穿透内容），
  /// 与内容区的分隔仍由主框架的 VerticalDivider 承担。
  Widget _buildRail(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final int n = destinations.length;
    final bool expressive = NexSurfaceScope.isExpressive(context);
    final double pillW = expressive ? _kPillWExpressive : _kPillW;
    final double pillH = expressive ? _kPillHExpressive : _kPillH;
    const double itemH = AppTokens.navRailItemHeight;
    return AppGlassBar(
      child: SizedBox(
        width: AppTokens.navRailWidth,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints c) {
            final double w = c.maxWidth;
            final double iconCenterYinCell = _iconCenterOffset(itemH);
            final double pillTop =
                selectedIndex * itemH + iconCenterYinCell - pillH / 2;
            final double pillLeft = (w - pillW) / 2;
            return _NavStack(
              axis: Axis.vertical,
              cs: cs,
              pillLeft: pillLeft,
              pillTop: pillTop,
              pillWidth: pillW,
              pillHeight: pillH,
              pillColor: expressive
                  ? cs.secondaryContainer
                  : cs.primary.withValues(alpha: 0.14),
              expressive: expressive,
              allowMotion: NexSurfaceScope.allowsExpressiveMotion(context),
              reduceMotion: NexSurfaceScope.reduceMotionOf(context),
              children: List<Widget>.generate(n, (int i) {
                return SizedBox(
                  width: w,
                  height: itemH,
                  child: _AppNavItem(
                    destination: destinations[i],
                    selected: i == selectedIndex,
                    onTap: () {
                      // MD3「Selected」：导航项单选 → tick。
                      AppHaptics.tick();
                      onDestinationSelected(i);
                    },
                  ),
                );
              }),
            );
          },
        ),
      ),
    );
  }
}

/// 悬浮底栏滚动显隐状态机（纯逻辑，供 HomeScreen 喂滚动通知与单测）。
///
/// 规则：
/// - 垂直向下滚动（看后续内容）累计超过 [hideThreshold] → 收起；
/// - 向上滚动累计超过 [showThreshold] → 弹出（阈值更小，回头一滑就回来）；
/// - 滚到最顶、滚动结束、切换 Tab → 清空累计；滚到顶强制弹出。
class NavBarAutoHideState {
  NavBarAutoHideState({
    this.hideThreshold = 16,
    this.showThreshold = 8,
  });

  /// 向下滚动累计位移达到该像素数即收起。
  final double hideThreshold;

  /// 向上滚动累计位移达到该像素数即弹出。
  final double showThreshold;

  bool _hidden = false;
  double _accum = 0;

  /// 当前是否处于收起状态。
  bool get hidden => _hidden;

  /// 喂入一条滚动通知；返回 true 表示 [hidden] 发生翻转（应触发重建）。
  bool handleScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    if (notification is ScrollUpdateNotification) {
      return handleScrollDelta(
        notification.scrollDelta ?? 0,
        pixels: notification.metrics.pixels,
      );
    }
    if (notification is ScrollEndNotification) _accum = 0;
    return false;
  }

  /// 喂入一次垂直滚动位移；返回 true 表示 [hidden] 发生翻转。
  ///
  /// [delta] 正值为向下浏览内容（收起方向），负值为向上回看（弹出方向）；
  /// [pixels] 为当前滚动偏移，≤0（回到顶部）时强制弹出。
  bool handleScrollDelta(double delta, {double pixels = 1}) {
    if (delta == 0) return false;
    // 回到顶部一律展开（含惯性滑到顶）。
    if (pixels <= 0) {
      if (_hidden) return _flip(false);
      _accum = 0;
      return false;
    }
    if (_hidden) {
      // 已收起：向下滚重置累计，向上滚累计到阈值才弹出。
      if (delta < 0) {
        _accum += -delta;
        if (_accum >= showThreshold) return _flip(false);
      } else {
        _accum = 0;
      }
    } else {
      // 展开中：向下滚累计到阈值收起，向上滚重置累计。
      if (delta > 0) {
        _accum += delta;
        if (_accum >= hideThreshold) return _flip(true);
      } else {
        _accum = 0;
      }
    }
    return false;
  }

  /// 强制展开（切换 Tab / 关闭悬浮底栏时调用）；返回 true 表示状态变化。
  bool expand() => _hidden ? _flip(false) : false;

  bool _flip(bool hidden) {
    _hidden = hidden;
    _accum = 0;
    return true;
  }
}

/// 悬浮底栏收起/弹出外壳：边向中间缩小边向下退出屏幕；弹出为完全相反的
/// 逆过程——从屏外下方边向中间放大边回升归位（弹簧过硬回弹）。
class _FloatingNavSlide extends StatefulWidget {
  const _FloatingNavSlide({
    required this.hidden,
    required this.hideDistance,
    required this.child,
  });

  final bool hidden;

  /// 向下平移多远才完全移出屏幕（胶囊高 + 底部间距 + 安全区）。
  final double hideDistance;

  final Widget child;

  /// 收起终点：胶囊缩到原尺寸的 40%。
  static const double hiddenScale = 0.4;

  @override
  State<_FloatingNavSlide> createState() => _FloatingNavSlideState();
}

class _FloatingNavSlideState extends State<_FloatingNavSlide>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppTokens.durSpring,
    value: widget.hidden ? 1 : 0,
  );

  @override
  void didUpdateWidget(covariant _FloatingNavSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.hidden == widget.hidden) return;
    final bool reduceMotion =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (reduceMotion) {
      _controller.value = widget.hidden ? 1 : 0;
      return;
    }
    if (widget.hidden) {
      // 收起：利落滑出屏外（屏外回弹看不见，用加速曲线更干脆）。
      _controller.animateTo(
        1,
        duration: AppTokens.durBase,
        curve: Curves.easeInCubic,
      );
    } else {
      // 弹出：M3E 弹簧曲线，冲过落点再轻轻回弹归位。
      _controller.animateBack(
        0,
        duration: AppTokens.durSpring,
        curve: NexM3E.spring,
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
    return IgnorePointer(
      ignoring: widget.hidden,
      child: AnimatedBuilder(
        animation: _controller,
        child: widget.child,
        builder: (BuildContext context, Widget? child) {
          final double t = _controller.value;
          // 收起时向胶囊中心等比缩小 + 向下移出屏外；弹出时弹簧过冲会让
          // t 短暂为负，表现为略微放大并向上冲过落点再回弹。
          return Transform.translate(
            offset: Offset(0, t * widget.hideDistance),
            child: Transform.scale(
              scale: 1 - (1 - _FloatingNavSlide.hiddenScale) * t,
              alignment: Alignment.center,
              child: child,
            ),
          );
        },
      ),
    );
  }
}

/// 导航主体：底层是滑动胶囊，上层是可点击项。
class _NavStack extends StatelessWidget {
  const _NavStack({
    required this.axis,
    required this.cs,
    required this.pillLeft,
    required this.pillTop,
    required this.pillWidth,
    required this.pillHeight,
    required this.pillColor,
    required this.expressive,
    required this.allowMotion,
    required this.reduceMotion,
    required this.children,
  });

  final Axis axis;
  final ColorScheme cs;
  final double pillLeft;
  final double pillTop;
  final double pillWidth;
  final double pillHeight;
  final Color pillColor;
  final bool expressive;
  final bool allowMotion;
  final bool reduceMotion;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final Widget pill = AnimatedPositioned(
      duration: reduceMotion ? Duration.zero : AppTokens.durBase,
      curve: expressive
          ? (allowMotion ? NexM3E.spring : Curves.easeOutCubic)
          : Curves.easeOutCubic,
      left: pillLeft,
      top: pillTop,
      width: pillWidth,
      height: pillHeight,
      child: Container(
        decoration: BoxDecoration(
          color: pillColor,
          borderRadius: BorderRadius.circular(pillHeight / 2),
        ),
      ),
    );

    return Stack(
      children: <Widget>[
        pill,
        axis == Axis.horizontal
            ? Row(children: children)
            : Column(children: children),
      ],
    );
  }
}

/// 单个导航项：图标弹性缩放 + 按压回弹 + 水波纹 + 文字平滑过渡。
class _AppNavItem extends StatefulWidget {
  const _AppNavItem({
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final NavigationDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_AppNavItem> createState() => _AppNavItemState();
}

class _AppNavItemState extends State<_AppNavItem> {
  bool _pressed = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool expressive = NexSurfaceScope.isExpressive(context);
    final bool allowMotion = NexSurfaceScope.allowsExpressiveMotion(context);
    final bool reduceMotion = NexSurfaceScope.reduceMotionOf(context);
    final Color active =
        expressive ? cs.onSecondaryContainer : cs.primary; // M3E / focus 选中色
    final Color inactive = cs.onSurfaceVariant;
    final Widget icon =
        widget.selected && widget.destination.selectedIcon != null
            ? widget.destination.selectedIcon!
            : widget.destination.icon;

    // 选中放大、按下回弹、松开复位。
    final double scale =
        widget.selected ? (expressive ? 1.12 : 1.18) : (_pressed ? 0.9 : 1.0);
    // 预点击：未选中项被悬停/按下时显示带主题色调的浅灰胶囊。
    final bool showGray = !widget.selected && (_pressed || _hovered);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: InkWell(
        onTap: widget.onTap,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SizedBox(
              width: _kIconBox,
              height: _kIconBox,
              child: Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  // 预点击浅灰胶囊（非中性灰，带主题色调）。
                  AnimatedOpacity(
                    opacity: showGray ? 1.0 : 0.0,
                    duration: AppTokens.durFast,
                    child: Container(
                      width: expressive ? _kPillWExpressive : _kPillW,
                      height: expressive ? _kPillHExpressive : _kPillH,
                      decoration: BoxDecoration(
                        color: cs.onSurfaceVariant.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(
                          (expressive ? _kPillHExpressive : _kPillH) / 2,
                        ),
                      ),
                    ),
                  ),
                  AnimatedScale(
                    scale: scale,
                    duration: reduceMotion ? Duration.zero : AppTokens.durFast,
                    curve: expressive
                        ? (allowMotion ? NexM3E.spring : Curves.linear)
                        : Curves.easeOutBack,
                    child: IconTheme.merge(
                      data: IconThemeData(
                        color: widget.selected ? active : inactive,
                        size: 24,
                      ),
                      child: icon,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: _kLabelGap),
            AnimatedDefaultTextStyle(
              duration: reduceMotion ? Duration.zero : AppTokens.durFast,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: widget.selected ? active : inactive,
                        fontWeight: expressive
                            ? (widget.selected
                                ? FontWeight.w700
                                : FontWeight.w500)
                            : (widget.selected
                                ? FontWeight.w600
                                : FontWeight.w400),
                      ) ??
                  const TextStyle(),
              child: Text(widget.destination.label),
            ),
          ],
        ),
      ),
    );
  }
}
