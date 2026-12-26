/// 界面外壳（Chrome）玻璃层统一入口 —— P3。
///
/// 业务页面不再手写 `BackdropFilter`：侧栏 / 底栏走 [AppGlassBar]，
/// 顶栏走 [AppTopBar]，二者最终都落到 [AppChrome]，由它按
/// 「用户档位 + 平台能力 + 场景边界 + 系统偏好」解析出实际外壳样式：
///
/// - `surface`：实色表面（默认、Focus 场景、降级后的唯一结果）；
/// - `glass`：`BackdropFilter` 高斯模糊 + 半透明表面；
/// - `liquidGlass`：通过 [NexLiquidGlass.adapter] 接入的折射玻璃，
///   未接入 / 不支持 / 减少动效时自动回退 `glass`，再不行回退 `surface`。
///
/// 解析顺序见 [resolveNexChromeStyle]，任何「不确定」都向更保守的一档回退，
/// 保证液态玻璃 / 玻璃初始化失败时界面仍可用。
library;

import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../settings/general_settings.dart';
import '../theme/app_tokens.dart';
import '../theme/nex_surface_scope.dart';

/// 外壳能力与运行期降级开关。
///
/// - [supportsGlass]：所有平台都支持 Flutter 自带 `BackdropFilter`；
/// - [supportsLiquidGlass]：与设置页「液态玻璃」可见性保持一致
///   （D6 定案前仅 iOS / macOS 候选启用）；
/// - [lowPerformance]：低内存 / 低性能设备（D4 以用户开关为主，运行期探测
///   只作为自动降级触发），置 true 时不弹窗、直接降级到 `surface`。
class NexChromeCapabilities {
  NexChromeCapabilities._();

  /// 平台是否支持普通高斯模糊玻璃。
  static bool supportsGlass = true;

  /// 平台是否支持液态玻璃（与 [defaultLiquidGlassSupported] 同源）。
  static bool supportsLiquidGlass = defaultLiquidGlassSupported;

  /// 运行期低性能标记：true 时玻璃档位自动回退 `surface`。
  static bool lowPerformance = false;
}

/// 液态玻璃适配器签名。
///
/// 返回 null 表示当前适配器不可用（初始化失败 / 平台不支持），
/// [AppChrome] 会回退到普通 `glass`，绝不阻塞启动（P6 决定是否接入三方实现）。
typedef NexLiquidGlassBuilder = Widget? Function(
  BuildContext context, {
  required double sigma,
  required Color tintColor,
  required double tintOpacity,
  required Widget child,
});

/// 液态玻璃适配器注册点（P6 接入时在此注入；默认未接入）。
class NexLiquidGlass {
  NexLiquidGlass._();

  /// 当前生效的适配器；null = 未接入（自动回退普通玻璃）。
  static NexLiquidGlassBuilder? adapter;

  /// 测试 / 平台切换时重置为默认（未接入）。
  static void reset() {
    adapter = null;
  }
}

/// 按优先级解析实际生效的外壳档位。
///
/// 1. [forceOpaque]（顶栏未滚动穿透时）→ `surface`；
/// 2. Focus 场景（阅读器 / 播放器及其浮层）→ `surface`，玻璃永不侵入；
/// 3. 系统「增强对比 / 降低透明度」（`MediaQuery.highContrast`）→ `surface`；
/// 4. 低性能降级 → `surface`；
/// 5. `liquidGlass`：平台不支持或系统「减少动效」→ 回退 `glass`；
/// 6. `glass`：平台不支持 → `surface`。
NexChromeStyle resolveNexChromeStyle(
  BuildContext context, {
  required NexChromeStyle requested,
  bool forceOpaque = false,
  bool supportsGlass = true,
  bool supportsLiquidGlass = true,
  bool lowPerformance = false,
}) {
  if (forceOpaque) return NexChromeStyle.surface;
  if (NexSurfaceScope.isFocus(context)) return NexChromeStyle.surface;
  final MediaQueryData? mq = MediaQuery.maybeOf(context);
  if (mq?.highContrast ?? false) return NexChromeStyle.surface;
  if (lowPerformance) return NexChromeStyle.surface;
  NexChromeStyle style = requested;
  if (style == NexChromeStyle.liquidGlass &&
      (!supportsLiquidGlass || (mq?.disableAnimations ?? false))) {
    style = NexChromeStyle.glass;
  }
  if (style == NexChromeStyle.glass && !supportsGlass) {
    style = NexChromeStyle.surface;
  }
  return style;
}

/// 玻璃栏位半透明底色不透明度：浅色直接用用户档位，深色整体减一档
/// 保证图标 / 文字对比度（与既有 `AppGlassBar` 观感一致）。
double nexChromeTintOpacity(ColorScheme scheme, double baseOpacity) {
  if (scheme.brightness == Brightness.light) return baseOpacity;
  return (baseOpacity + (AppTokens.glassTintDark - AppTokens.glassTintLight))
      .clamp(0.35, 0.95);
}

/// 外壳统一容器：实色表面 / 高斯模糊玻璃 / 液态玻璃适配器。
///
/// 监听通用设置（档位、模糊强度、不透明度）即时刷新，无需重启。
class AppChrome extends StatelessWidget {
  const AppChrome({
    super.key,
    required this.child,
    this.border,
    this.store,
    this.forceOpaque = false,
    this.opacityOverride,
    this.blurSigmaOverride,
    this.glassWash = false,
  });

  final Widget child;

  /// 栏位边缘发丝线（底栏画顶边、侧栏画侧边、顶栏滚动后画底边）。
  final Border? border;

  /// 设置存储（测试注入；默认全局单例）。
  final GeneralSettingsStore? store;

  /// true 时强制实色（顶栏内容未滚过其下方 / 需要绝对对比度）。
  final bool forceOpaque;

  /// 玻璃底色不透明度覆盖值（null 时用全局 `glassBarOpacity`）。
  ///
  /// 顶栏使用独立的 [GeneralSettings.topBarGlassOpacity]，默认更通透，
  /// 让背景透过顶栏的效果明显且可自定义。
  final double? opacityOverride;

  /// 玻璃模糊强度覆盖值（sigma，null 时用全局 `glassBlurSigma`）。
  ///
  /// 顶栏使用独立的 [GeneralSettings.topBarGlassBlurSigma]。
  final double? blurSigmaOverride;

  /// 是否在玻璃层后方铺一层主题色光晕（顶栏使用）。
  ///
  /// 页面底层是纯色表面时（如多数二级设置页），仅靠背景本身看不出模糊 /
  /// 透明度变化；这层 M3E 色晕会被顶栏的 [BackdropFilter] 一起模糊，
  /// 让不透明度与模糊强度调节都有可见效果，且各页面观感统一。
  final bool glassWash;

  @override
  Widget build(BuildContext context) {
    final GeneralSettingsStore settingsStore =
        store ?? GeneralSettingsStore.instance;
    return ListenableBuilder(
      listenable: settingsStore,
      builder: (BuildContext context, Widget? _) {
        final ColorScheme cs = Theme.of(context).colorScheme;
        final double sigma = blurSigmaOverride ?? settingsStore.glassBlurSigma;
        final double tint = nexChromeTintOpacity(
          cs,
          opacityOverride ?? settingsStore.glassBarOpacity,
        );
        final NexChromeStyle style = resolveNexChromeStyle(
          context,
          requested: settingsStore.chromeStyle,
          forceOpaque: forceOpaque,
          supportsGlass: NexChromeCapabilities.supportsGlass,
          supportsLiquidGlass: NexChromeCapabilities.supportsLiquidGlass,
          lowPerformance: NexChromeCapabilities.lowPerformance,
        );

        Widget bar;
        switch (style) {
          case NexChromeStyle.surface:
            bar = Material(color: cs.surface, child: child);
          case NexChromeStyle.liquidGlass:
            final Widget? custom = NexLiquidGlass.adapter?.call(
              context,
              sigma: sigma,
              tintColor: cs.surface,
              tintOpacity: tint,
              child: child,
            );
            bar = custom ??
                _buildGlass(cs, sigma, tint, child, withWash: glassWash);
          case NexChromeStyle.glass:
            bar = _buildGlass(cs, sigma, tint, child, withWash: glassWash);
        }

        if (border == null) return bar;
        return DecoratedBox(
          decoration: BoxDecoration(border: border),
          child: bar,
        );
      },
    );
  }

  Widget _buildGlass(
    ColorScheme cs,
    double sigma,
    double tint,
    Widget child, {
    bool withWash = false,
  }) {
    final Widget material = Material(
      color: cs.surface.withValues(alpha: tint),
      child: child,
    );
    if (!withWash) {
      if (sigma <= 0) return material;
      return ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
          child: material,
        ),
      );
    }
    // 顶栏玻璃：先在玻璃层后面铺 M3E 色雾（被同一层 BackdropFilter 一起
    // 模糊），再叠半透明表面 —— 页面背景是纯色时也能看出毛玻璃与调节变化。
    final Widget front = sigma > 0
        ? BackdropFilter(
            filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
            child: material,
          )
        : material;
    return ClipRect(
      child: Stack(
        fit: StackFit.passthrough,
        children: <Widget>[
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(painter: _GlassWashPainter(cs)),
            ),
          ),
          front,
        ],
      ),
    );
  }
}

/// 顶栏玻璃后方的 M3E 主题色雾：几团沿顶栏分布的柔和色晕。
///
/// 实心圆形让 [BackdropFilter] 的模糊强度变化有可见差异；玻璃表面的
/// 不透明度越低，这层色雾透出得越明显。
class _GlassWashPainter extends CustomPainter {
  _GlassWashPainter(this.scheme);

  final ColorScheme scheme;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final double w = size.width;
    final double h = size.height;
    final double r = h * 0.9;

    void blob(Offset center, double radius, Color color) {
      canvas.drawCircle(center, radius, Paint()..color = color);
    }

    blob(
      Offset(w * 0.12, h * 0.25),
      r * 1.15,
      scheme.primary.withValues(alpha: 0.78),
    );
    blob(
      Offset(w * 0.52, h * 0.85),
      r * 1.05,
      scheme.tertiary.withValues(alpha: 0.72),
    );
    blob(
      Offset(w * 0.9, h * 0.2),
      r * 1.2,
      scheme.secondary.withValues(alpha: 0.74),
    );
  }

  @override
  bool shouldRepaint(covariant _GlassWashPainter oldDelegate) =>
      oldDelegate.scheme != scheme;
}

/// 顶栏统一入口（替代页面里手写的 `AppBar` + 自绘玻璃）。
///
/// 行为：
/// - `glass` / `liquidGlass` 档位 + 顶栏常显（默认）：静止即半透明模糊，
///   底色不透明度与模糊强度分别走独立的 `topBarGlassOpacity` /
///   `topBarGlassBlurSigma`，可在外观设置自定义；
/// - 顶栏常显关闭时：静止保持不透明表面，内容滚过顶栏下方才启用模糊；
///   两种情况下 `surface` 档位与 Focus / 高对比 / 低性能回退始终实色；
/// - 滑动过程中只在「越过 / 回落」翻转时重建一次，不逐帧重建顶栏，
///   避免滚动时重复嵌套 `BackdropFilter`。
class AppTopBar extends StatelessWidget implements PreferredSizeWidget {
  const AppTopBar({
    super.key,
    this.title,
    this.leading,
    this.actions,
    this.bottom,
    this.centerTitle,
    this.scrolledUnder = false,
    this.foregroundColor,
    this.backgroundColor,
    this.store,
    this.toolbarHeight,
    this.leadingWidth,
    this.titleSpacing,
    this.iconTheme,
    this.actionsIconTheme,
    this.titleTextStyle,
    this.toolbarTextStyle,
    this.elevation,
    this.scrolledUnderElevation,
    this.shape,
    this.flexibleSpace,
    this.actionsPadding,
    this.automaticallyImplyLeading = true,
    this.forceMaterialTransparency = false,
    this.clipBehavior,
  });

  final Widget? title;
  final Widget? leading;
  final List<Widget>? actions;
  final PreferredSizeWidget? bottom;
  final bool? centerTitle;

  /// 页面主滚动是否已滚过顶栏下方（由页面滚动监听驱动）。
  final bool scrolledUnder;

  final Color? foregroundColor;

  /// 页面自定义顶栏底色（null = 透明，交给 [AppChrome] 的实色 / 玻璃层）。
  final Color? backgroundColor;

  /// 设置存储（测试注入；默认全局单例）。
  final GeneralSettingsStore? store;

  /// 顶栏高度。显式传入主题的 `appBarTheme.toolbarHeight`（expressive 68），
  /// 否则 [preferredSize] 只能按框架默认 56 计算，Scaffold 会把 M3E 顶栏
  /// 压回 56 高导致标题/图标拥挤、无法真正 M3E 化。null 时按框架默认值。
  final double? toolbarHeight;

  /// 前置区宽度（顶栏左侧并排多个图标按钮时放大）。
  final double? leadingWidth;

  /// 标题起始间距（留空走主题默认）。
  final double? titleSpacing;

  /// 以下为透传给 [AppBar] 的常见参数（迁移普通页面时保持原有外观）。
  final IconThemeData? iconTheme;
  final IconThemeData? actionsIconTheme;
  final TextStyle? titleTextStyle;
  final TextStyle? toolbarTextStyle;
  final double? elevation;
  final double? scrolledUnderElevation;
  final ShapeBorder? shape;
  final Widget? flexibleSpace;
  final EdgeInsetsGeometry? actionsPadding;
  final bool automaticallyImplyLeading;
  final bool forceMaterialTransparency;
  final Clip? clipBehavior;

  @override
  Size get preferredSize => Size.fromHeight(
        (toolbarHeight ?? kToolbarHeight) + (bottom?.preferredSize.height ?? 0),
      );

  @override
  Widget build(BuildContext context) {
    final GeneralSettingsStore settingsStore =
        store ?? GeneralSettingsStore.instance;
    return ListenableBuilder(
      listenable: settingsStore,
      builder: (BuildContext context, Widget? _) {
        final ColorScheme cs = Theme.of(context).colorScheme;
        // 顶栏常显玻璃（默认）：开启玻璃档位即半透明模糊，可自定义通透度；
        // 关闭后仅在内容滚过顶栏下方时启用（滚动穿透）。
        final bool frosted = scrolledUnder || settingsStore.topBarGlassAlways;
        // 页面自带不透明底色（如纯黑阅读器）时不套玻璃，保持原样。
        final bool opaqueCustom =
            backgroundColor != null && backgroundColor!.a >= 1.0;
        return AppChrome(
          store: settingsStore,
          opacityOverride: settingsStore.topBarGlassOpacity,
          blurSigmaOverride: settingsStore.topBarGlassBlurSigma,
          glassWash: true,
          forceOpaque: !frosted || opaqueCustom,
          border: scrolledUnder
              ? Border(
                  bottom: BorderSide(
                    color: cs.outlineVariant.withValues(alpha: 0.4),
                  ),
                )
              : null,
          child: AppBar(
            title: title,
            leading: leading,
            actions: actions,
            bottom: bottom,
            centerTitle: centerTitle,
            foregroundColor: foregroundColor,
            iconTheme: iconTheme,
            actionsIconTheme: actionsIconTheme,
            titleTextStyle: titleTextStyle,
            toolbarTextStyle: toolbarTextStyle,
            backgroundColor: backgroundColor ?? Colors.transparent,
            surfaceTintColor: Colors.transparent,
            shadowColor: Colors.transparent,
            elevation: elevation ?? 0,
            scrolledUnderElevation: scrolledUnderElevation ?? 0,
            shape: shape,
            flexibleSpace: flexibleSpace,
            actionsPadding: actionsPadding,
            automaticallyImplyLeading: automaticallyImplyLeading,
            forceMaterialTransparency: forceMaterialTransparency,
            clipBehavior: clipBehavior,
            toolbarHeight: toolbarHeight,
            leadingWidth: leadingWidth,
            titleSpacing: titleSpacing,
          ),
        );
      },
    );
  }
}

/// 只在「滚过 / 回落」翻转时重建 [AppTopBar] 的随动容器。
///
/// 保持 [PreferredSizeWidget] 契约：`builder` 返回的顶栏 `preferredSize`
/// 只取决于主题高度 / bottom，不随 `scrolledUnder` 变化。滚动过程中只通知
/// 翻转一次，避免逐帧重建顶栏与重复挂载 `BackdropFilter`。
class ScrolledAppTopBar extends StatelessWidget implements PreferredSizeWidget {
  const ScrolledAppTopBar({
    super.key,
    required this.scrolledUnder,
    required this.builder,
  });

  final ValueListenable<bool> scrolledUnder;
  final PreferredSizeWidget Function(bool scrolledUnder) builder;

  @override
  Size get preferredSize => builder(false).preferredSize;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: scrolledUnder,
      builder: (BuildContext context, bool value, Widget? _) => builder(value),
    );
  }
}
