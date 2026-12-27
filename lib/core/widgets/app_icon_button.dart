import 'package:material_ui/material_ui.dart';
import 'app_animations.dart';
import '../theme/nex_surface_scope.dart';

/// 统一图标按钮。tooltip 必须来自 l10n。
///
/// 内部已包 [AppTapScale] 按压回弹（禁用态不缩放），全站图标按钮手感与底栏一致。
class AppIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip; // 来自 l10n
  final VoidCallback? onPressed;
  final bool filled;
  final Color? color;

  /// 紧凑占位：AppBar 右上角排多个按钮时用，单按钮占位从 48 收到 36。
  final bool compact;

  /// 是否允许在 expressive 表面启用 Material 3 Expressive 图标按钮样式。
  /// focus（阅读 / 播放）下回退标准 M3；系统「减少动画」只关闭按压动效，
  /// 静态 M3E 外形仍保留。
  final bool expressive;

  const AppIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onPressed,
    this.filled = false,
    this.color,
    this.compact = false,
    this.expressive = true,
  });

  @override
  Widget build(BuildContext context) {
    final bool useExpressive =
        expressive && NexSurfaceScope.isExpressive(context);
    final Widget btn = filled
        ? IconButton.filledTonal(
            onPressed: onPressed,
            tooltip: tooltip,
            icon: Icon(icon),
            visualDensity: compact ? VisualDensity.compact : null,
            iconSize: compact ? 20 : null,
            padding: compact ? const EdgeInsets.all(6) : null,
            constraints: compact
                ? const BoxConstraints(minWidth: 36, minHeight: 36)
                : null,
          )
        : IconButton(
            onPressed: onPressed,
            tooltip: tooltip,
            color: color,
            icon: Icon(icon),
            visualDensity: compact ? VisualDensity.compact : null,
            iconSize: compact ? 20 : null,
            padding: compact ? const EdgeInsets.all(6) : null,
            constraints: compact
                ? const BoxConstraints(minWidth: 36, minHeight: 36)
                : null,
          );
    final Widget scoped = useExpressive
        ? Theme(
            data: Theme.of(context).copyWith(
              iconButtonTheme: const IconButtonThemeData(
                variant: StyleVariant.material3Expressive,
              ),
            ),
            child: btn,
          )
        : btn;
    return AppTapScale(enable: onPressed != null, child: scoped);
  }
}
