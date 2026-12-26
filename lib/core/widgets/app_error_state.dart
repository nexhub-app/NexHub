import 'package:material_ui/material_ui.dart';
import '../theme/app_tokens.dart';
import '../theme/nex_m3e.dart';
import '../theme/nex_surface_scope.dart';
import 'app_animations.dart';

/// 统一错误状态。
class AppErrorState extends StatelessWidget {
  final String message; // 来自 l10n
  final VoidCallback? onRetry;
  final String? retryLabel; // 来自 l10n（onRetry 不为空时应传入）
  final String? secondaryActionLabel; // 来自 l10n（可选次按钮，如"去验证"）
  final VoidCallback? onSecondaryAction;

  /// 次按钮图标；默认「去验证」的盾牌，失败详情入口传信息图标。
  final IconData secondaryIcon;
  const AppErrorState({
    super.key,
    required this.message,
    this.onRetry,
    this.retryLabel,
    this.secondaryActionLabel,
    this.onSecondaryAction,
    this.secondaryIcon = Icons.verified_user_rounded,
  });

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool expressive = NexSurfaceScope.isExpressive(context);
    final Widget iconView = AppFloatyIcon(
      icon: Icons.error_rounded,
      size: 64,
      color: expressive
          ? scheme.onErrorContainer
          : scheme.error.withValues(alpha: 0.8),
    );
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppTokens.spaceXl),
        // 入场弹入（每次挂载播一次）。
        child: Entrance(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (expressive)
                Container(
                  width: 104,
                  height: 104,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: scheme.errorContainer.withValues(alpha: 0.72),
                    borderRadius:
                        BorderRadius.circular(NexM3E.radiusExtraLarge),
                  ),
                  child: iconView,
                )
              else
                iconView,
              const SizedBox(height: AppTokens.spaceLg),
              Text(
                message,
                style: Theme.of(context)
                    .textTheme
                    .bodyLarge
                    ?.copyWith(color: scheme.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
              if (onRetry != null || onSecondaryAction != null) ...<Widget>[
                const SizedBox(height: AppTokens.spaceLg),
                Wrap(
                  spacing: AppTokens.spaceMd,
                  runSpacing: AppTokens.spaceSm,
                  alignment: WrapAlignment.center,
                  children: <Widget>[
                    if (onRetry != null)
                      FilledButton.icon(
                        onPressed: onRetry,
                        icon: const Icon(Icons.refresh_rounded),
                        label: Text(retryLabel ?? ''),
                      ),
                    if (onSecondaryAction != null)
                      OutlinedButton.icon(
                        onPressed: onSecondaryAction,
                        icon: Icon(secondaryIcon),
                        label: Text(secondaryActionLabel ?? ''),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
