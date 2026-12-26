import 'package:material_ui/material_ui.dart';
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
  });

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final List<NavigationDestination> destinations;

  @override
  Widget build(BuildContext context) {
    final double width = MediaQuery.sizeOf(context).width;
    if (width >= AppTokens.desktopBreakpoint) {
      return _buildRail(context);
    }
    return _buildBar(context);
  }

  /// 窄屏：底部横向导航（毛玻璃质感，底色来自主框架氛围层）。
  Widget _buildBar(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final int n = destinations.length;
    final bool expressive = NexSurfaceScope.isExpressive(context);
    final double pillW = expressive ? _kPillWExpressive : _kPillW;
    final double pillH = expressive ? _kPillHExpressive : _kPillH;
    return AppGlassBar(
      // 发丝顶边替代原 elevation 阴影：半透明栏上投影会透出模糊内容。
      border: Border(
        top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: AppTokens.bottomNavHeight,
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints c) {
              final double w = c.maxWidth;
              final double h = c.maxHeight;
              final double itemW = w / n;
              final double iconCenterY = _iconCenterOffset(h);
              final double pillLeft =
                  selectedIndex * itemW + (itemW - pillW) / 2;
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
