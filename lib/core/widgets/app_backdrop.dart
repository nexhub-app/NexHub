/// 主界面背景层（P4）：按 [NexBackgroundMode] 渲染三种非 Focus 背景：
/// - `solid`（默认）：纯色底，颜色由当前主题（莫奈动态取色 / 自定义主色）
///   派生（见 [nexSolidBackgroundColor]）；
/// - `flow`：流动氛围底（主题色光晕缓慢游走，见 [NexAmbientBackground]）；
/// - `image`：`surface → 背景图 → 压暗 → 模糊 → 页面内容`。
///
/// 约束：
/// - 仅在表达性（非 Focus）作用域渲染背景；阅读器 / 播放器等 Focus 子树
///   直接返回不透明表面，纯色 / 流动光晕 / 背景图绝不透出；
/// - 背景图解码交给 Flutter `ImageCache`（同一 `FileImage` 只解码一次），
///   外层 `RepaintBoundary` 隔离背景重绘；
/// - 文件丢失 / 无法解码时 `errorBuilder` 留空，画面自然回退为纯色 `surface`，
///   不抛异常、不阻塞启动。
library;

import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../settings/general_settings.dart';
import '../theme/nex_surface_scope.dart';
import 'nex_ambient_background.dart';

/// 纯色背景配色（跟随莫奈动态取色 / 当前主题）。
///
/// 由 `surface` 混入 10% `primaryContainer`：整体偏白，只带一层很淡的主
/// 题色倾向（浅色模式近白、深色模式近墨）；开启莫奈时随系统壁纸动态变化。
/// 比设置卡片（`AppTheme.cardContainer`，primaryContainer 45% 叠在容器
/// 底色上）更浅，卡片仍能从底色中分辨出来，正文对比度也足够。
Color nexSolidBackgroundColor(ColorScheme scheme) => Color.lerp(
      scheme.surface,
      scheme.primaryContainer,
      0.10,
    )!;

/// 沉浸（Focus）页面标记。
///
/// 阅读器 / 播放器等自带不透明表面的页面实现本接口，路由包装据此跳过背景层，
/// 避免在沉浸页下渲染背景图或维持氛围底动画。
abstract interface class FocusSurfacePage {}

/// 页面路由包装：为推入的页面铺一层 [AppBackdrop]，并把该页面的 Scaffold
/// 默认底色设为透明，使背景图 / 氛围底能透出。每个路由各自持有一层，转场时
/// 新页背景会盖住旧页，不会透出上一页内容。
///
/// 目标页面实现 [FocusSurfacePage] 时不包背景层（由页面自身不透明表面兜底）。
WidgetBuilder appBackdropRouteBuilder(WidgetBuilder builder) {
  return (BuildContext context) {
    final Widget page = builder(context);
    if (page is FocusSurfacePage) return page;
    return AppBackdrop(
      child: Theme(
        data: Theme.of(context).copyWith(
          scaffoldBackgroundColor: Colors.transparent,
        ),
        child: page,
      ),
    );
  };
}

/// 应用背景统一容器。
class AppBackdrop extends StatelessWidget {
  const AppBackdrop({super.key, required this.child, this.store});

  final Widget child;

  /// 设置存储（测试注入；默认全局单例）。
  final GeneralSettingsStore? store;

  @override
  Widget build(BuildContext context) {
    final GeneralSettingsStore settingsStore =
        store ?? GeneralSettingsStore.instance;
    return ListenableBuilder(
      listenable: settingsStore,
      builder: (BuildContext context, Widget? _) {
        final ColorScheme cs = Theme.of(context).colorScheme;
        if (NexSurfaceScope.isFocus(context)) {
          return ColoredBox(color: cs.surface, child: child);
        }
        final NexBackgroundMode mode = settingsStore.backgroundMode;
        final String? path = settingsStore.backgroundImagePath;
        final bool imageOn = mode == NexBackgroundMode.image &&
            path != null &&
            path.isNotEmpty;
        if (!imageOn) {
          if (mode == NexBackgroundMode.solid) {
            // 纯色底：单一底色，无流动光晕；颜色跟随莫奈取色。
            return ColoredBox(
              color: nexSolidBackgroundColor(cs),
              child: child,
            );
          }
          // 流动：主题色光晕缓慢游走的氛围底。
          return NexAmbientBackground(child: child);
        }
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            RepaintBoundary(
              child: _BackdropImageLayer(
                key: ValueKey<String>('backdrop:$path'),
                path: path,
                surface: cs.surface,
                dim: settingsStore.backgroundDim,
                blur: settingsStore.backgroundBlur,
              ),
            ),
            child,
          ],
        );
      },
    );
  }
}

class _BackdropImageLayer extends StatelessWidget {
  const _BackdropImageLayer({
    super.key,
    required this.path,
    required this.surface,
    required this.dim,
    required this.blur,
  });

  final String path;
  final Color surface;
  final double dim;
  final double blur;

  @override
  Widget build(BuildContext context) {
    final double blurSigma =
        blur.clamp(kBackgroundBlurMin, kBackgroundBlurMax).toDouble();
    final double dimAlpha =
        dim.clamp(kBackgroundDimMin, kBackgroundDimMax).toDouble();
    Widget image = Image.file(
      File(path),
      fit: BoxFit.cover,
      alignment: Alignment.center,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
      // 失效（被删除 / 损坏 / 非图片）：留空由纯色 surface 兜底。
      errorBuilder: (BuildContext context, Object error, StackTrace? stack) =>
          const SizedBox.shrink(),
    );
    if (blurSigma > 0) {
      // 轻微放大盖住模糊在边缘产生的透明衰减。
      image = ClipRect(
        child: Transform.scale(
          scale: 1.08,
          child: ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
            child: image,
          ),
        ),
      );
    }
    return ColoredBox(
      color: surface,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          image,
          // 压暗 / 蒙版：从 surface 派生，图片缺失时叠在 surface 上不改变颜色。
          if (dimAlpha > 0)
            ColoredBox(color: surface.withValues(alpha: dimAlpha)),
        ],
      ),
    );
  }
}
