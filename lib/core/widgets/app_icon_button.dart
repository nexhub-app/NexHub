import 'package:material_ui/material_ui.dart';
import 'app_animations.dart';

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

  const AppIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onPressed,
    this.filled = false,
    this.color,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final Widget btn = filled
        ? IconButton.filledTonal(
            onPressed: onPressed,
            tooltip: tooltip,
            icon: Icon(icon),
            visualDensity: compact ? VisualDensity.compact : null,
            iconSize: compact ? 20 : null,
            padding: compact ? const EdgeInsets.all(6) : null,
            constraints:
                compact ? const BoxConstraints(minWidth: 36, minHeight: 36) : null,
          )
        : IconButton(
            onPressed: onPressed,
            tooltip: tooltip,
            color: color,
            icon: Icon(icon),
            visualDensity: compact ? VisualDensity.compact : null,
            iconSize: compact ? 20 : null,
            padding: compact ? const EdgeInsets.all(6) : null,
            constraints:
                compact ? const BoxConstraints(minWidth: 36, minHeight: 36) : null,
          );
    return AppTapScale(enable: onPressed != null, child: btn);
  }
}
