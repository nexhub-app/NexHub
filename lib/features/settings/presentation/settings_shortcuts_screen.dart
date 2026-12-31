/// 快捷键设置页：按页面分组列出可自定义的动作，点击后录制新按键。
///
/// 仅桌面端显示入口（设置 → 播放与阅读 → 快捷键）；键位持久化在
/// [ShortcutSettingsStore]，冲突检测与「恢复默认」均由该存储兜底。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:nexhub/generated/app_localizations.dart';

import '../../../core/settings/shortcut_settings.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/widgets/app_animations.dart';
import '../../../core/widgets/app_glass_bar.dart';
import 'widgets/settings_widgets.dart';

/// 快捷键设置页。
class SettingsShortcutsScreen extends StatefulWidget {
  const SettingsShortcutsScreen({super.key});

  @override
  State<SettingsShortcutsScreen> createState() =>
      _SettingsShortcutsScreenState();
}

class _SettingsShortcutsScreenState extends State<SettingsShortcutsScreen> {
  final ShortcutSettingsStore _store = ShortcutSettingsStore.instance;

  @override
  void initState() {
    super.initState();
    if (!_store.loaded) {
      _store.load().then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  Future<void> _record(ShortcutAction action) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _ShortcutRecordDialog(action: action, store: _store),
    );
  }

  Future<void> _confirmResetAll() async {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: Text(l10n.shortcutsResetAll),
        content: Text(l10n.shortcutsResetAllConfirm),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.confirm),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _store.resetAll();
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    return AnimatedBuilder(
      animation: _store,
      builder: (BuildContext context, _) {
        return AppShrinkTitleScaffold(
          title: Text(l10n.shortcutsSettingsTitle),
          actions: <Widget>[
            if (_store.hasAnyCustomization)
              IconButton(
                icon: const Icon(Icons.restart_alt_rounded),
                tooltip: l10n.shortcutsResetAll,
                onPressed: _confirmResetAll,
              ),
          ],
          body: Entrance(
            offset: 10,
            fromScale: 0.985,
            duration: AppTokens.durBase,
            child: ListView(
              padding: context.pageInset(AppTokens.spaceLg),
              children: <Widget>[
                for (final ShortcutScope scope in ShortcutScope.values)
                  _buildScopeGroup(context, l10n, scope),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildScopeGroup(
    BuildContext context,
    AppLocalizations l10n,
    ShortcutScope scope,
  ) {
    final List<ShortcutAction> actions = ShortcutAction.values
        .where((ShortcutAction a) => a.scope == scope)
        .toList();
    return SettingsGroup(
      header: _scopeTitle(l10n, scope),
      children: <Widget>[
        for (final ShortcutAction action in actions)
          _ShortcutTile(
            action: action,
            store: _store,
            onTap: () => _record(action),
          ),
      ],
    );
  }
}

/// 单条动作行：左边动作名、右边当前键位；自定义过的动作带「恢复默认」按钮。
class _ShortcutTile extends StatelessWidget {
  const _ShortcutTile({
    required this.action,
    required this.store,
    required this.onTap,
  });

  final ShortcutAction action;
  final ShortcutSettingsStore store;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<KeyCombo> combos = store.combosFor(action);
    final bool customized = store.isCustomized(action);
    final List<String> labels = combos.map((KeyCombo c) => c.label).toList();
    // 默认别名较多时只展示前两个，其余折叠进「+N」并悬停可看完整列表。
    final String display = labels.length <= 2
        ? labels.join(' / ')
        : '${labels.take(2).join(' / ')} +${labels.length - 2}';
    return SettingsTile(
      title: _actionTitle(l10n, action),
      onTap: onTap,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Tooltip(
            message: labels.join(' / '),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 220),
              padding: const EdgeInsets.symmetric(
                horizontal: AppTokens.spaceSm,
                vertical: 5,
              ),
              decoration: BoxDecoration(
                color: customized
                    ? scheme.primaryContainer
                    : scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                border: Border.all(
                  color: customized ? scheme.primary : scheme.outlineVariant,
                ),
              ),
              child: Text(
                display,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: customized
                          ? scheme.onPrimaryContainer
                          : scheme.onSurfaceVariant,
                    ),
              ),
            ),
          ),
          if (customized)
            IconButton(
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              tooltip: l10n.restoreDefault,
              icon: Icon(Icons.undo_rounded, color: scheme.onSurfaceVariant),
              onPressed: () => store.resetAction(action),
            ),
        ],
      ),
    );
  }
}

/// 录制新按键的对话框：按 Esc 取消，按组合键保存（冲突则停留并提示）。
class _ShortcutRecordDialog extends StatefulWidget {
  const _ShortcutRecordDialog({required this.action, required this.store});

  final ShortcutAction action;
  final ShortcutSettingsStore store;

  @override
  State<_ShortcutRecordDialog> createState() => _ShortcutRecordDialogState();
}

class _ShortcutRecordDialogState extends State<_ShortcutRecordDialog> {
  ShortcutAction? _conflict;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final LogicalKeyboardKey key = event.logicalKey;
    // Esc：不带修饰键时取消录制；带修饰键（如 Ctrl+Esc）不参与绑定，忽略。
    if (key == LogicalKeyboardKey.escape) {
      if (!HardwareKeyboard.instance.isControlPressed &&
          !HardwareKeyboard.instance.isAltPressed &&
          !HardwareKeyboard.instance.isShiftPressed &&
          !HardwareKeyboard.instance.isMetaPressed) {
        if (event is KeyDownEvent) Navigator.of(context).pop();
        return KeyEventResult.handled;
      }
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    final KeyCombo? combo = comboFromKeyEvent(event);
    if (combo == null) {
      // 纯修饰键：继续等待主键。
      return KeyEventResult.handled;
    }
    final ShortcutAction? conflict =
        widget.store.conflictFor(widget.action, combo);
    if (conflict != null) {
      setState(() => _conflict = conflict);
      return KeyEventResult.handled;
    }
    widget.store.setCombo(widget.action, combo).then((bool ok) {
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop();
      }
    });
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final ShortcutAction? conflict = _conflict;
    return AlertDialog(
      title: Text(l10n.shortcutsRecordTitle),
      content: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              _actionTitle(l10n, widget.action),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: AppTokens.spaceSm),
            Text(
              l10n.shortcutsRecordHint,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (conflict != null) ...<Widget>[
              const SizedBox(height: AppTokens.spaceSm),
              Text(
                l10n.shortcutsConflict(_actionTitle(l10n, conflict)),
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () async {
            final NavigatorState navigator = Navigator.of(context);
            await widget.store.resetAction(widget.action);
            if (mounted) navigator.pop();
          },
          child: Text(l10n.restoreDefault),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
      ],
    );
  }
}

String _scopeTitle(AppLocalizations l10n, ShortcutScope scope) {
  switch (scope) {
    case ShortcutScope.player:
      return l10n.shortcutsSectionPlayer;
    case ShortcutScope.comic:
      return l10n.shortcutsSectionComic;
    case ShortcutScope.novel:
      return l10n.shortcutsSectionNovel;
  }
}

String _actionTitle(AppLocalizations l10n, ShortcutAction action) {
  switch (action) {
    case ShortcutAction.playerPlayPause:
      return l10n.shortcutPlayerPlayPause;
    case ShortcutAction.playerSeekBackward:
      return l10n.shortcutPlayerSeekBackward;
    case ShortcutAction.playerSeekForward:
      return l10n.shortcutPlayerSeekForward;
    case ShortcutAction.playerFrameBackward:
      return l10n.shortcutPlayerFrameBackward;
    case ShortcutAction.playerFrameForward:
      return l10n.shortcutPlayerFrameForward;
    case ShortcutAction.playerToggleFullscreen:
      return l10n.shortcutPlayerFullscreen;
    case ShortcutAction.playerToggleMute:
      return l10n.shortcutPlayerMute;
    case ShortcutAction.comicPrevPage:
      return l10n.shortcutComicPrevPage;
    case ShortcutAction.comicNextPage:
      return l10n.shortcutComicNextPage;
    case ShortcutAction.comicPrevPageHorizontal:
      return l10n.shortcutComicPrevHorizontal;
    case ShortcutAction.comicNextPageHorizontal:
      return l10n.shortcutComicNextHorizontal;
    case ShortcutAction.comicPrevChapter:
      return l10n.shortcutComicPrevChapter;
    case ShortcutAction.comicNextChapter:
      return l10n.shortcutComicNextChapter;
    case ShortcutAction.comicZoomIn:
      return l10n.shortcutComicZoomIn;
    case ShortcutAction.comicZoomOut:
      return l10n.shortcutComicZoomOut;
    case ShortcutAction.comicToggleFullscreen:
      return l10n.shortcutComicFullscreen;
    case ShortcutAction.comicToggleUi:
      return l10n.shortcutComicToggleUi;
    case ShortcutAction.novelPrevPage:
      return l10n.shortcutNovelPrevPage;
    case ShortcutAction.novelNextPage:
      return l10n.shortcutNovelNextPage;
    case ShortcutAction.novelPrevChapter:
      return l10n.shortcutNovelPrevChapter;
    case ShortcutAction.novelNextChapter:
      return l10n.shortcutNovelNextChapter;
    case ShortcutAction.novelToggleUi:
      return l10n.shortcutNovelToggleUi;
  }
}
