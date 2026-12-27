/// RSS 更新通知设置页（文档 + 16.13 RSS 更新通知）。
///
/// 提供：
/// - 启用/禁用 RSS 更新检测开关
/// - 轮询间隔选择（15min/30min/1h/2h/4h）
/// - 立即检测按钮
/// - 总未读数显示
library;

import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';

import '../../../core/rss/rss_background.dart';
import '../../../core/rss/rss_update_checker.dart';
import '../../../core/settings/general_settings.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/app_haptics.dart';
import '../../../core/widgets/app_glass_bar.dart';
import './widgets/settings_widgets.dart';
import 'widgets/nex_settings_motion.dart';
import '../../../core/widgets/app_animations.dart';

class SettingsRssNotificationsScreen extends StatelessWidget {
  const SettingsRssNotificationsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final checker = context.watch<RssUpdateChecker>();

    return AppShrinkTitleScaffold(
      title: Text(l10n.rssNotificationsTitle),
      body: ListView(
        padding: context.pageInset(AppTokens.spaceLg),
        children: <Widget>[
          // ── 通知设置（连体组卡，行间发丝分隔线）──
          SettingsGroup(
            header: l10n.rssNotificationsTitle,
            children: <Widget>[
              SettingsTile(
                icon: Icons.notifications_rounded,
                title: l10n.rssNotificationEnabled,
                subtitle: l10n.rssNotificationEnabledSubtitle,
                trailing: Switch(
                  value: checker.enabled,
                  onChanged: (v) {
                    v == true ? AppHaptics.toggleOn() : AppHaptics.toggleOff();
                    checker.setEnabled(v);
                  },
                ),
              ),
              if (checker.enabled) ...<Widget>[
                // ── 轮询间隔 ──
                SettingsTile(
                  icon: Icons.schedule_rounded,
                  title: l10n.rssUpdateInterval,
                  subtitle: _intervalLabel(l10n, checker.interval),
                  onTap: () => _showIntervalPicker(context, checker),
                ),
                // ── 充电时自动检测（触发条件：充电）──
                SettingsTile(
                  icon: Icons.battery_charging_full_rounded,
                  title: l10n.rssChargeCheck,
                  subtitle: l10n.rssChargeCheckSubtitle,
                  trailing: Switch(
                    value: checker.chargeCheck,
                    onChanged: (v) {
                      v == true
                          ? AppHaptics.toggleOn()
                          : AppHaptics.toggleOff();
                      checker.setChargeCheck(v);
                    },
                  ),
                ),
                // ── 系统通知（OS 通知，-3）──
                SettingsTile(
                  icon: Icons.notification_important_rounded,
                  title: l10n.rssSystemNotification,
                  subtitle: l10n.rssSystemNotificationSubtitle,
                  trailing: Switch(
                    value: checker.systemNotification,
                    onChanged: (v) {
                      v == true
                          ? AppHaptics.toggleOn()
                          : AppHaptics.toggleOff();
                      checker.setSystemNotification(v);
                    },
                  ),
                ),
                // ── 立即检测 ──
                SettingsTile(
                  icon: Icons.refresh_rounded,
                  title: l10n.rssCheckNow,
                  // 隐私「隐藏通知内容」开启时只显示中性文案，不暴露具体数量。
                  subtitle: GeneralSettingsStore
                          .instance.settings.hideNotificationContent
                      ? l10n.rssNewContentGeneric
                      : l10n.rssTotalNewCount(checker.totalNewCount),
                  onTap: () async {
                    await checker.checkAllFeeds();
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(l10n.rssCheckDone)),
                      );
                    }
                  },
                ),
                // ── 后台检测（应用未打开时由系统唤醒；仅接入系统调度的平台显示）──
                if (checker.backgroundState != RssBackgroundState.unsupported)
                  SettingsTile(
                    icon: Icons.cloud_sync_rounded,
                    title: l10n.rssBackgroundStatus,
                    subtitle: _backgroundSubtitle(context, l10n, checker),
                    // 登记失败时才可点：重试一次登记。
                    onTap: checker.backgroundState == RssBackgroundState.failed
                        ? () => checker.retryBackgroundSchedule()
                        : null,
                  ),
                // ── 关键词自动已读（信息降噪）──
                SettingsTile(
                  icon: Icons.auto_delete_rounded,
                  title: l10n.rssAutoReadTitle,
                  subtitle: l10n.rssAutoReadDesc,
                ),
                if (checker.autoReadKeywords.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppTokens.spaceLg,
                      0,
                      AppTokens.spaceLg,
                      AppTokens.spaceSm,
                    ),
                    child: Text(
                      l10n.rssAutoReadEmpty,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppTokens.spaceLg,
                      AppTokens.spaceXs,
                      AppTokens.spaceLg,
                      AppTokens.spaceXs,
                    ),
                    child: Wrap(
                      spacing: AppTokens.spaceSm,
                      runSpacing: AppTokens.spaceXs,
                      children: <Widget>[
                        for (final k in checker.autoReadKeywords)
                          InputChip(
                            label: Text(k),
                            onDeleted: () {
                              AppHaptics.selectionClick();
                              checker.setAutoReadKeywords(
                                checker.autoReadKeywords
                                    .where((e) => e != k)
                                    .toList(),
                              );
                            },
                          ),
                      ],
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppTokens.spaceLg,
                    0,
                    AppTokens.spaceLg,
                    AppTokens.spaceSm,
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: Text(l10n.rssAutoReadAdd),
                      onPressed: () => _promptKeyword(context, checker),
                    ),
                  ),
                ),
              ],
            ],
          ),

          // ── 说明 ──
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppTokens.spaceLg,
              AppTokens.spaceMd,
              AppTokens.spaceLg,
              0,
            ),
            child: Text(
              checker.backgroundState == RssBackgroundState.unsupported
                  ? l10n.rssNotificationHint
                  : l10n.rssNotificationHintBackground,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ),
        ],
      ),
    );
  }

  /// 后台检测一行的说明：调度状态 + 系统实际生效的间隔 + 上次检测。
  String _backgroundSubtitle(
    BuildContext context,
    AppLocalizations l10n,
    RssUpdateChecker checker,
  ) {
    final RssBackgroundState state = checker.backgroundState;
    if (state == RssBackgroundState.off) return l10n.rssBackgroundOff;
    if (state == RssBackgroundState.failed) return l10n.rssBackgroundFailed;

    final int chosen = checker.interval.duration.inMinutes;
    final int effective = checker.backgroundIntervalMinutes ?? chosen;
    final String interval = _minutesLabel(l10n, effective);
    final RssLastCheck? last = checker.lastCheck;
    final String lastLine = last == null
        ? l10n.rssLastCheckNever
        : l10n.rssLastCheckAt(_formatDateTime(context, last.at), last.newCount);
    // 平台下限高于用户所选（如鸿蒙最短 2 小时）时如实说明。
    final String raised = effective > chosen
        ? '\n${l10n.rssBackgroundIntervalRaised(interval)}'
        : '';
    return '${l10n.rssBackgroundScheduled(interval)}$raised\n$lastLine';
  }

  String _minutesLabel(AppLocalizations l10n, int minutes) {
    switch (minutes) {
      case 15:
        return l10n.interval15m;
      case 30:
        return l10n.interval30m;
      case 60:
        return l10n.interval1h;
      case 120:
        return l10n.interval2h;
      case 240:
        return l10n.interval4h;
      default:
        return l10n.rssIntervalMinutes(minutes);
    }
  }

  String _formatDateTime(BuildContext context, DateTime time) {
    final MaterialLocalizations loc = MaterialLocalizations.of(context);
    return '${loc.formatShortDate(time)} '
        '${loc.formatTimeOfDay(TimeOfDay.fromDateTime(time))}';
  }

  String _intervalLabel(AppLocalizations l10n, RssUpdateInterval interval) {
    switch (interval) {
      case RssUpdateInterval.minutes15:
        return l10n.interval15m;
      case RssUpdateInterval.minutes30:
        return l10n.interval30m;
      case RssUpdateInterval.hour1:
        return l10n.interval1h;
      case RssUpdateInterval.hours2:
        return l10n.interval2h;
      case RssUpdateInterval.hours4:
        return l10n.interval4h;
    }
  }

  /// 输入自动已读关键词（空输入取消）。
  Future<void> _promptKeyword(
    BuildContext context,
    RssUpdateChecker checker,
  ) async {
    final l10n = AppLocalizations.of(context);
    final ctrl = TextEditingController();
    await showNexSettingsDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(l10n.rssAutoReadAdd),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            hintText: l10n.rssAutoReadHint,
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (v) {
            Navigator.of(dialogCtx).pop();
          },
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: Text(l10n.ok),
          ),
        ],
      ),
    );
    final value = ctrl.text.trim();
    if (value.isEmpty) return;
    final existing = checker.autoReadKeywords;
    if (existing.contains(value)) return;
    await checker.setAutoReadKeywords(<String>[...existing, value]);
  }

  void _showIntervalPicker(
    BuildContext context,
    RssUpdateChecker checker,
  ) {
    final l10n = AppLocalizations.of(context);
    showNexSettingsDialog<void>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(l10n.rssUpdateInterval),
        children: RssUpdateInterval.values.map((i) {
          return SimpleDialogOption(
            onPressed: () {
              checker.setInterval(i);
              Navigator.pop(ctx);
            },
            child: Row(
              children: <Widget>[
                if (checker.interval == i)
                  Icon(
                    Icons.check_rounded,
                    color: Theme.of(context).colorScheme.primary,
                  )
                else
                  const SizedBox(width: AppTokens.spaceXl),
                const SizedBox(width: AppTokens.spaceSm),
                Text(_intervalLabel(l10n, i)),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }
}
