import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/nex_m3e.dart';

/// 播放页自动连播倒计时提示条。
///
/// 固定左下角、按内容自适应宽度的紧凑悬浮条：左侧进度环 + 左对齐倒计时
/// 文案 + 取消按钮。相比全宽 `SnackBar`，它不居中、不随底部控制栏/其它
/// SnackBar 插队而跳动，进出场也更克制。
class PlayerAutoNextCountdown extends StatelessWidget {
  const PlayerAutoNextCountdown({
    super.key,
    required this.leftListenable,
    required this.totalSeconds,
    required this.labelBuilder,
    required this.cancelLabel,
    required this.onCancel,
  });

  final ValueListenable<int> leftListenable;
  final int totalSeconds;
  final String Function(int left) labelBuilder;
  final String cancelLabel;
  final VoidCallback onCancel;

  static const ValueKey<String> _emptyKey =
      ValueKey<String>('player-auto-next-empty');
  static const ValueKey<String> _pillKey =
      ValueKey<String>('player-auto-next-pill');

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool reduceMotion =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final Duration duration =
        reduceMotion ? Duration.zero : const Duration(milliseconds: 200);
    return ValueListenableBuilder<int>(
      valueListenable: leftListenable,
      builder: (BuildContext context, int left, Widget? child) {
        final bool visible = left > 0;
        return AnimatedSwitcher(
          duration: duration,
          reverseDuration: duration,
          switchInCurve: NexM3E.emphasizedDecelerate,
          switchOutCurve: NexM3E.emphasizedAccelerate,
          layoutBuilder: (
            Widget? currentChild,
            List<Widget> previousChildren,
          ) {
            return Stack(
              alignment: Alignment.bottomLeft,
              children: <Widget>[
                ...previousChildren,
                if (currentChild != null) currentChild,
              ],
            );
          },
          transitionBuilder: (Widget child, Animation<double> animation) {
            if (child.key == _emptyKey) {
              return FadeTransition(opacity: animation, child: child);
            }
            return FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(-0.08, 0),
                  end: Offset.zero,
                ).animate(animation),
                child: child,
              ),
            );
          },
          child: visible
              ? _CountdownPill(
                  key: _pillKey,
                  left: left,
                  totalSeconds: totalSeconds,
                  label: labelBuilder(left),
                  cancelLabel: cancelLabel,
                  onCancel: onCancel,
                  theme: theme,
                )
              : const SizedBox.shrink(key: _emptyKey),
        );
      },
    );
  }
}

class _CountdownPill extends StatelessWidget {
  const _CountdownPill({
    super.key,
    required this.left,
    required this.totalSeconds,
    required this.label,
    required this.cancelLabel,
    required this.onCancel,
    required this.theme,
  });

  final int left;
  final int totalSeconds;
  final String label;
  final String cancelLabel;
  final VoidCallback onCancel;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = theme.colorScheme;
    final double progress = totalSeconds > 0
        ? (left / totalSeconds).clamp(0.0, 1.0).toDouble()
        : 0.0;
    final TextStyle labelStyle =
        (theme.textTheme.labelMedium ?? const TextStyle()).copyWith(
      color: scheme.onInverseSurface,
      fontWeight: FontWeight.w500,
      height: 1.25,
      // 等宽数字：每秒递减时文字宽度稳定，不带动取消按钮抖动。
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    return ConstrainedBox(
      key: const Key('player_auto_next_countdown'),
      constraints: const BoxConstraints(maxWidth: 360),
      child: Material(
        color: scheme.inverseSurface,
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        clipBehavior: Clip.antiAlias,
        elevation: 0,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppTokens.spaceMd,
            AppTokens.spaceSm,
            AppTokens.spaceXs,
            AppTokens.spaceSm,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  key: const Key('player_auto_next_progress'),
                  value: progress,
                  strokeWidth: 2.2,
                  backgroundColor:
                      scheme.onInverseSurface.withValues(alpha: 0.18),
                  valueColor: AlwaysStoppedAnimation<Color>(
                    scheme.inversePrimary,
                  ),
                ),
              ),
              const SizedBox(width: AppTokens.spaceSm),
              Flexible(
                child: Text(
                  label,
                  key: const Key('player_auto_next_label'),
                  textAlign: TextAlign.start,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: labelStyle,
                ),
              ),
              const SizedBox(width: AppTokens.spaceXs),
              TextButton(
                key: const Key('player_auto_next_cancel'),
                onPressed: onCancel,
                style: TextButton.styleFrom(
                  foregroundColor: scheme.inversePrimary,
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppTokens.spaceSm,
                    vertical: AppTokens.spaceXs,
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                  textStyle: (theme.textTheme.labelMedium ?? const TextStyle())
                      .copyWith(fontWeight: FontWeight.w600),
                ),
                child: Text(cancelLabel),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
