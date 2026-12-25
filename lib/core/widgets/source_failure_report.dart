/// 源失败的错误契约（搜索页与发现页共用）。
///
/// 搜索是「多源并发」，发现是「单源单页」，但失败原因应当只有一种读法：
/// 一行「源名 · 首因」+ 可点开的完整原因。旧实现两侧各写一套（搜索侧压缩
/// 单行、发现页直接 `e.toString()` 或只有通用「加载失败」），同一个异常在
/// 两个入口给用户的观感完全不同。
library;

import 'package:material_ui/material_ui.dart';

import '../../generated/app_localizations.dart';
import '../theme/app_tokens.dart';

/// 单个源的失败记录。
class SourceFailure {
  const SourceFailure({
    required this.id,
    required this.name,
    required this.reason,
  });

  final String id;
  final String name;
  final String reason;

  /// 单行摘要：「源名 · 原因」（源名缺失时只给原因）。
  String get summary => name.isEmpty
      ? reason
      : reason.isEmpty
          ? name
          : '$name · $reason';
}

/// 把异常压成单段可读原因：压平换行、剥掉 Dart 前缀；上限 300 字符
/// （提示条会自动省略号截断，详情弹层用完整段落）。
String shortErrorMessage(Object? error, {int maxLength = 300}) {
  String text = '${error ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim();
  const String prefix = 'Exception: ';
  if (text.startsWith(prefix)) text = text.substring(prefix.length);
  return text.length <= maxLength ? text : '${text.substring(0, maxLength)}…';
}

/// 失败源详情弹层：逐条列出完整原因（可长按选择复制）。
Future<void> showSourceFailureSheet(
  BuildContext context,
  List<SourceFailure> entries,
) {
  if (entries.isEmpty) return Future<void>.value();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (BuildContext ctx) => _SourceFailureSheet(entries: entries),
  );
}

class _SourceFailureSheet extends StatelessWidget {
  const _SourceFailureSheet({required this.entries});

  final List<SourceFailure> entries;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ThemeData theme = Theme.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppTokens.spaceLg,
                AppTokens.spaceLg,
                AppTokens.spaceLg,
                AppTokens.spaceSm,
              ),
              child: Text(
                l10n.searchSourcesFailedSummary(entries.length),
                style: theme.textTheme.titleMedium,
              ),
            ),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: AppTokens.spaceLg),
                itemCount: entries.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (BuildContext ctx, int i) {
                  final SourceFailure e = entries[i];
                  return ListTile(
                    dense: true,
                    title: Text(
                      e.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    subtitle: e.reason.isEmpty
                        ? null
                        : Padding(
                            padding:
                                const EdgeInsets.only(top: AppTokens.spaceXs),
                            child: SelectableText(
                              e.reason,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 单条失败摘要条：一行「源名 · 首因」，点击打开详情弹层。
///
/// 用于「页面已有内容、只有某个源/某一页失败」的场景（搜索多源、发现
/// 首屏部分板块失败）；整页失败走 `AppErrorState` + 同一个详情弹层。
class SourceFailureBar extends StatelessWidget {
  const SourceFailureBar({
    super.key,
    required this.failures,
    this.margin = const EdgeInsets.fromLTRB(
        AppTokens.spaceLg, AppTokens.spaceSm, AppTokens.spaceLg, 0),
  });

  final List<SourceFailure> failures;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    if (failures.isEmpty) return const SizedBox.shrink();
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: () => showSourceFailureSheet(context, failures),
      child: Container(
        width: double.infinity,
        margin: margin,
        padding: const EdgeInsets.symmetric(
            horizontal: AppTokens.spaceMd, vertical: AppTokens.spaceSm),
        decoration: BoxDecoration(
          color: scheme.errorContainer,
          borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        ),
        child: Row(
          children: <Widget>[
            Icon(Icons.cloud_off_rounded,
                size: 16, color: scheme.onErrorContainer),
            const SizedBox(width: AppTokens.spaceXs),
            Expanded(
              child: Text(
                '${l10n.searchSourcesFailedSummary(failures.length)} · '
                '${l10n.searchSourcesFailedFirst(failures.first.summary)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.onErrorContainer),
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                size: 16, color: scheme.onErrorContainer),
          ],
        ),
      ),
    );
  }
}

/// 整页失败的首因行：错误页上方的「源名 · 原因」摘要（点击同样开弹层）。
class SourceFailureSummary extends StatelessWidget {
  const SourceFailureSummary({super.key, required this.failure});

  final SourceFailure failure;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: () => showSourceFailureSheet(context, <SourceFailure>[failure]),
      child: Container(
        width: double.infinity,
        margin: const EdgeInsets.symmetric(horizontal: AppTokens.spaceLg),
        padding: const EdgeInsets.symmetric(
            horizontal: AppTokens.spaceMd, vertical: AppTokens.spaceSm),
        decoration: BoxDecoration(
          color: scheme.errorContainer.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        ),
        child: Text(
          failure.summary,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context)
              .textTheme
              .bodySmall
              ?.copyWith(color: scheme.onErrorContainer),
        ),
      ),
    );
  }
}
