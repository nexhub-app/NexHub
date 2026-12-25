import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';
import '../models/plugin_config.dart';
import '../theme/app_tokens.dart';
import '../utils/app_haptics.dart';
import 'app_icon_button.dart';
import 'source_age_dot.dart';

/// 源列表统一项（源管理页复用）。所有可见字符串来自 l10n。
class UnifiedSourceTile extends StatelessWidget {
  final String name;
  final String? url;
  final bool enabled;
  final bool deprecated;
  final bool isHidden;
  final bool useMoreMenu; // 源管理页：把操作收进「更多」菜单（其他页面保持内联）
  final String moreMenuTooltip; // 来自 l10n（「更多操作」）
  final String deprecatedLabel; // 来自 l10n
  final String mirrorSettingsTooltip; // 来自 l10n
  final String hideTooltip; // 来自 l10n
  final String unhideTooltip; // 来自 l10n
  final String editTooltip; // 来自 l10n
  final String varsTooltip; // 来自 l10n（书源变量编辑）
  final String deleteTooltip; // 来自 l10n
  final String migrateTooltip; // 来自 l10n
  final String networkOverrideTooltip; // 来自 l10n（「网络覆盖」）
  final String loginTooltip; // 来自 l10n（「源登录」）
  final String incognitoTooltip; // 来自 l10n（「无痕模式」）
  final String incognitoOnLabel; // 来自 l10n（「已无痕」，菜单项开启态文字）
  /// 发现页开关（legado `enabledExplore`，与启用状态独立）。
  final bool enabledExplore;
  final String exploreOnLabel; // 来自 l10n（当前在发现页启用）
  final String exploreOffLabel; // 来自 l10n（当前不在发现页显示）
  final String groupTooltip; // 来自 l10n（「移动到分组」）
  final bool isIncognito; // 该源是否已开启无痕
  final SourceAgeRating? ageRating; // 年龄分级（null/未声明不显示）
  final bool showNotLoggedIn; // 源需登录但尚未登录（显示「未登录」徽章）
  final VoidCallback? onTap;
  final VoidCallback? onMirrorSettings;
  final VoidCallback? onHide;
  final VoidCallback? onEdit;
  final VoidCallback? onVars;
  final VoidCallback? onDelete;
  final VoidCallback? onMigrate;
  final VoidCallback? onNetworkOverride; // 网络覆盖（走代理/自定义 Hosts 等）
  final VoidCallback? onLogin;
  final VoidCallback? onGroup; // 移动到分组（仅源管理页传入）
  final ValueChanged<bool>? onIncognitoToggle; // 切换无痕模式
  final ValueChanged<bool>? onExploreToggle; // 切换是否参与发现页
  final ValueChanged<bool>? onToggle;
  /// 标题下方的额外徽章（由调用方构造，如源可用性检测结果），null 不显示。
  final Widget? extraBadge;
  final VoidCallback? onProbe; // 检测可用性（仅源管理页传入）
  final String probeTooltip; // 来自 l10n（「检测可用性」）
  const UnifiedSourceTile({
    super.key,
    required this.name,
    this.url,
    this.enabled = true,
    this.deprecated = false,
    this.isHidden = false,
    this.useMoreMenu = false,
    this.moreMenuTooltip = '',
    required this.deprecatedLabel,
    required this.mirrorSettingsTooltip,
    this.hideTooltip = '',
    this.unhideTooltip = '',
    this.editTooltip = '',
    this.varsTooltip = '',
    this.deleteTooltip = '',
    this.migrateTooltip = '',
    this.networkOverrideTooltip = '',
    this.loginTooltip = '',
    this.incognitoTooltip = '',
    this.incognitoOnLabel = '',
    this.enabledExplore = true,
    this.exploreOnLabel = '',
    this.exploreOffLabel = '',
    this.groupTooltip = '',
    this.isIncognito = false,
    this.ageRating,
    this.showNotLoggedIn = false,
    this.onTap,
    this.onMirrorSettings,
    this.onHide,
    this.onEdit,
    this.onVars,
    this.onDelete,
    this.onMigrate,
    this.onNetworkOverride,
    this.onLogin,
    this.onGroup,
    this.onIncognitoToggle,
    this.onExploreToggle,
    this.onToggle,
    this.extraBadge,
    this.onProbe,
    this.probeTooltip = '',
  });

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    // 分级改为名称前的色点（与在线列表一致）；未登录 / 检测结果等徽章
    // 仍换行到标题下方，窄屏标题不再被 badge 挤压而截断。
    final Widget titleWidget = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            if (ageRating != null) ...<Widget>[
              SourceAgeDot(
                rating: ageRating!,
                label: _ageRatingLabel(context),
              ),
              const SizedBox(width: AppTokens.spaceSm),
            ],
            Expanded(
              child: Text(
                name,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: isHidden ? scheme.onSurfaceVariant : null,
                    ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        if (showNotLoggedIn || extraBadge != null) ...<Widget>[
          const SizedBox(height: AppTokens.spaceXxs),
          Wrap(
            spacing: AppTokens.spaceXs,
            runSpacing: AppTokens.spaceXxs,
            children: <Widget>[
              if (showNotLoggedIn) _notLoggedInChip(context, scheme),
              if (extraBadge != null) extraBadge!,
            ],
          ),
        ],
      ],
    );
    return Material(
      type: MaterialType.transparency,
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: isHidden
              ? scheme.surfaceContainerHighest
              : scheme.primaryContainer,
          child: Text(
            name.isNotEmpty ? name[0].toUpperCase() : '?',
            style: TextStyle(
              color: isHidden
                  ? scheme.onSurfaceVariant
                  : scheme.onPrimaryContainer,
            ),
          ),
        ),
        title: titleWidget,
        trailing: _buildTrailing(scheme),
        onTap: onTap,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: AppTokens.spaceLg),
      ),
    );
  }

  /// 年龄分级的无障碍文案（色点本身不显示文字）。
  String _ageRatingLabel(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return switch (ageRating!) {
      SourceAgeRating.general => l10n.ageRatingGeneral,
      SourceAgeRating.teen => l10n.ageRatingTeen,
      SourceAgeRating.mature => l10n.ageRatingMature,
    };
  }

  /// 未登录徽章（项 2）：源声明了登录入口但当前未登录时显示。
  Widget _notLoggedInChip(BuildContext context, ColorScheme scheme) {
    final l10n = AppLocalizations.of(context);
    return Chip(
      label: Text(l10n.sourceNotLoggedIn),
      backgroundColor: scheme.errorContainer,
      labelStyle: Theme.of(context)
          .textTheme
          .labelSmall
          ?.copyWith(color: scheme.onErrorContainer),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      side: BorderSide.none,
    );
  }

  /// 弃用徽章（两种模式共用）：点击触发迁移提示。
  Widget _deprecatedChip(ColorScheme scheme) => Padding(
        padding: const EdgeInsets.only(right: AppTokens.spaceSm),
        child: InkWell(
          onTap: onMigrate,
          borderRadius: BorderRadius.circular(AppTokens.radiusLg),
          child: Chip(
            label: Text(deprecatedLabel,
                style: TextStyle(color: scheme.onErrorContainer, fontSize: 11)),
            backgroundColor: scheme.errorContainer,
            visualDensity: VisualDensity.compact,
          ),
        ),
      );

  bool get _hasMenuActions =>
      onMirrorSettings != null ||
      onEdit != null ||
      onVars != null ||
      onDelete != null ||
      onHide != null ||
      onMigrate != null ||
      onNetworkOverride != null ||
      onLogin != null ||
      onGroup != null ||
      onProbe != null ||
      onIncognitoToggle != null ||
      onExploreToggle != null;

  PopupMenuEntry<String> _menuItem(
    String value,
    IconData icon,
    String text,
  ) =>
      PopupMenuItem<String>(
        value: value,
        child: Row(
          children: <Widget>[
            Icon(icon, size: 20),
            const SizedBox(width: AppTokens.spaceSm),
            Text(text),
          ],
        ),
      );

  List<PopupMenuEntry<String>> _buildMenuItems(BuildContext context) =>
      <PopupMenuEntry<String>>[
        if (onProbe != null)
          _menuItem('probe', Icons.network_check_rounded, probeTooltip),
        if (onMirrorSettings != null)
          _menuItem('mirror', Icons.settings_ethernet_rounded, mirrorSettingsTooltip),
        if (onNetworkOverride != null)
          _menuItem('network', Icons.lan_rounded, networkOverrideTooltip),
        if (onLogin != null)
          _menuItem('login', Icons.login_rounded, loginTooltip),
        if (onIncognitoToggle != null)
          _menuItem(
              'incognito',
              Icons.privacy_tip_rounded,
              isIncognito ? incognitoOnLabel : incognitoTooltip),
        if (onExploreToggle != null)
          _menuItem(
              'explore',
              enabledExplore
                  ? Icons.travel_explore_rounded
                  : Icons.explore_off_rounded,
              enabledExplore ? exploreOnLabel : exploreOffLabel),
        if (onGroup != null)
          _menuItem('group', Icons.drive_file_move_rounded, groupTooltip),
        if (onEdit != null) _menuItem('edit', Icons.edit_rounded, editTooltip),
        if (onVars != null) _menuItem('vars', Icons.tune_rounded, varsTooltip),
        if (onDelete != null)
          _menuItem('delete', Icons.delete_rounded, deleteTooltip),
        if (onHide != null)
          _menuItem('hide', isHidden ? Icons.visibility_rounded : Icons.visibility_off_rounded,
              isHidden ? unhideTooltip : hideTooltip),
        if (onMigrate != null)
          _menuItem('migrate', Icons.upgrade_rounded, migrateTooltip),
      ];

  void _onMenuSelected(String value) {
    switch (value) {
      case 'probe':
        onProbe?.call();
        break;
      case 'mirror':
        onMirrorSettings?.call();
        break;
      case 'network':
        onNetworkOverride?.call();
        break;
      case 'login':
        onLogin?.call();
        break;
      case 'group':
        onGroup?.call();
        break;
      case 'incognito':
        onIncognitoToggle?.call(!isIncognito);
        break;
      case 'explore':
        onExploreToggle?.call(!enabledExplore);
        break;
      case 'edit':
        onEdit?.call();
        break;
      case 'vars':
        onVars?.call();
        break;
      case 'delete':
        onDelete?.call();
        break;
      case 'hide':
        onHide?.call();
        break;
      case 'migrate':
        onMigrate?.call();
        break;
    }
  }

  /// 右侧操作区。
  /// - [useMoreMenu]=true（源管理页）：开关保留，其余操作收进「更多」菜单；
  /// - 否则：保持原来的内联图标按钮（其他页面复用，行为不变）。
  Widget _buildTrailing(ColorScheme scheme) {
    if (useMoreMenu) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (deprecated) _deprecatedChip(scheme),
          if (onToggle != null)
            Switch(
              value: enabled,
              onChanged: (v) {
                v == true ? AppHaptics.toggleOn() : AppHaptics.toggleOff();
                onToggle!(v);
              },
            ),
          if (_hasMenuActions)
            PopupMenuButton<String>(
              icon: Icon(Icons.more_vert_rounded, color: scheme.onSurfaceVariant),
              tooltip: moreMenuTooltip,
              itemBuilder: _buildMenuItems,
              onSelected: _onMenuSelected,
            ),
        ],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (deprecated) _deprecatedChip(scheme),
        if (onEdit != null)
          AppIconButton(
            icon: Icons.edit_rounded,
            tooltip: editTooltip,
            onPressed: onEdit,
          ),
        if (onDelete != null)
          AppIconButton(
            icon: Icons.delete_rounded,
            tooltip: deleteTooltip,
            onPressed: onDelete,
          ),
        if (onHide != null)
          AppIconButton(
            icon: isHidden ? Icons.visibility_rounded : Icons.visibility_off_rounded,
            tooltip: isHidden ? unhideTooltip : hideTooltip,
            onPressed: onHide,
          ),
        if (onMirrorSettings != null)
          AppIconButton(
            icon: Icons.settings_ethernet_rounded,
            tooltip: mirrorSettingsTooltip,
            onPressed: onMirrorSettings,
          ),
        if (onToggle != null)
          Switch(
            value: enabled,
            onChanged: (v) {
              v == true ? AppHaptics.toggleOn() : AppHaptics.toggleOff();
              onToggle!(v);
            },
          ),
      ],
    );
  }
}
