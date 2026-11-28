/// Sponsor screen —— 赞助支持独立页。
///
/// 结构：页首赞助说明卡 + [PageView] 作者卡横向滑动（开发者赞赏码 /
/// 协作者占位空位），底部圆点指示器可点击切换。
/// 每张作者卡：身份徽标 + 作者名 + 赞赏码 + 可选说明 + 「保存赞赏码」
/// （经 [ImageSaver] 落相册/下载目录，带 SnackBar 反馈）。
/// 新增作者只需往 `_SponsorAuthor` 列表追加一条（带赞赏码资产即成实页，
/// 不带则为占位空页）。
library;

import 'dart:typed_data' show ByteData, Uint8List;

import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';

import '../../../core/platform/image_saver.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/app_haptics.dart';
import '../../../core/widgets/app_glass_bar.dart';

/// 作者卡数据：[qrAsset] 为空表示占位空位（协作者等后续补齐）。
class _SponsorAuthor {
  final String role;
  final String name;
  final String? note;
  final String? qrAsset;
  final IconData icon;
  const _SponsorAuthor({
    required this.role,
    required this.name,
    required this.icon,
    this.note,
    this.qrAsset,
  });
}

class SponsorScreen extends StatefulWidget {
  const SponsorScreen({super.key});

  @override
  State<SponsorScreen> createState() => _SponsorScreenState();
}

class _SponsorScreenState extends State<SponsorScreen> {
  final PageController _controller = PageController();
  int _page = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// 当前作者列表（含占位空位；新作者在此追加）。
  List<_SponsorAuthor> _authors(AppLocalizations l10n) {
    return <_SponsorAuthor>[
      _SponsorAuthor(
        role: l10n.sponsorRoleDeveloper,
        name: 'jiangbai0z0',
        icon: Icons.code_rounded,
        note: l10n.sponsorDevNote,
        qrAsset: 'assets/sponsor/appreciation_qr.png',
      ),
      // 协作者空位：补上 name 与 qrAsset 即成实页。
      _SponsorAuthor(
        role: l10n.sponsorRoleCollaborator,
        name: l10n.sponsorSlotEmpty,
        icon: Icons.person_add_alt_1_rounded,
      ),
    ];
  }

  /// 保存赞赏码到公共相册 / 下载目录（复用全局「保存图片」链路）。
  Future<void> _saveQr(BuildContext pageContext, String asset) async {
    AppHaptics.selectionClick();
    final AppLocalizations l10n = AppLocalizations.of(pageContext);
    final ScaffoldMessengerState? messenger =
        ScaffoldMessenger.maybeOf(pageContext);
    if (messenger == null) return;
    try {
      final ByteData data = await rootBundle.load(asset);
      final Uint8List bytes = data.buffer.asUint8List();
      final String savedTo = await ImageSaver.saveImage(
        bytes: bytes,
        fileName:
            'nexhub_sponsor_${DateTime.now().millisecondsSinceEpoch}.png',
      );
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.imageSavedTo(savedTo))),
      );
    } on Object {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.imageSaveFailed)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final List<_SponsorAuthor> authors = _authors(l10n);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.sponsorSupport),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.maybePop(context),
        ),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // ── 页首赞助说明 ──
          Padding(
            padding: EdgeInsets.fromLTRB(
              context.pageInset(AppTokens.spaceLg).left,
              AppTokens.spaceLg,
              context.pageInset(AppTokens.spaceLg).right,
              0,
            ),
            child: Container(
              padding: const EdgeInsets.all(AppTokens.spaceMd),
              decoration: _cardDecoration(context),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    Icons.favorite_rounded,
                    size: 20,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: AppTokens.spaceMd),
                  Expanded(
                    child: Text(
                      l10n.sponsorIntro,
                      style: textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
          ),

          // ── 作者卡横向滑动 ──
          Expanded(
            child: PageView.builder(
              controller: _controller,
              itemCount: authors.length,
              onPageChanged: (int i) => setState(() => _page = i),
              itemBuilder: (BuildContext ctx, int i) =>
                  _AuthorCard(author: authors[i], onSave: _saveQr),
            ),
          ),

          // ── 圆点指示器（点击切换）──
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppTokens.spaceLg),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                for (int i = 0; i < authors.length; i++) ...<Widget>[
                  if (i > 0) const SizedBox(width: AppTokens.spaceSm),
                  _Dot(
                    active: i == _page,
                    onTap: () {
                      AppHaptics.selectionClick();
                      _controller.animateToPage(
                        i,
                        duration: AppTokens.durSpring,
                        curve: Curves.easeOutCubic,
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 描边圆角卡（与设置子页的连体卡观感一致：发丝线 + 大圆角）。
  BoxDecoration _cardDecoration(BuildContext context) {
    return BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: const BorderRadius.all(Radius.circular(AppTokens.radiusLg)),
      border: Border.all(
        color: Theme.of(context).colorScheme.outlineVariant,
        width: 1,
      ),
    );
  }
}

/// 圆点指示器。
class _Dot extends StatelessWidget {
  final bool active;
  final VoidCallback onTap;
  const _Dot({required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: AnimatedContainer(
        duration: AppTokens.durSpring,
        curve: Curves.easeOutCubic,
        width: active ? 20 : 8,
        height: 8,
        decoration: BoxDecoration(
          color: active
              ? Theme.of(context).colorScheme.primary
              : Theme.of(context).colorScheme.outlineVariant,
          borderRadius: BorderRadius.circular(AppTokens.radiusFull),
        ),
      ),
    );
  }
}

/// 单张作者卡：身份徽标 + 名字 + 赞赏码（或占位）+ 说明 + 保存按钮。
class _AuthorCard extends StatelessWidget {
  final _SponsorAuthor author;
  final Future<void> Function(BuildContext, String) onSave;
  const _AuthorCard({required this.author, required this.onSave});

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ColorScheme cs = Theme.of(context).colorScheme;
    final EdgeInsets inset = context.pageInset(AppTokens.spaceLg);

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(inset.left, AppTokens.spaceLg, inset.right,
          AppTokens.spaceSm),
      child: Container(
        padding: const EdgeInsets.all(AppTokens.spaceLg),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius:
              const BorderRadius.all(Radius.circular(AppTokens.radiusLg)),
          border: Border.all(color: cs.outlineVariant, width: 1),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            // ── 身份徽标 + 作者名 ──
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: cs.primaryContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(author.icon, size: 28, color: cs.onPrimaryContainer),
            ),
            const SizedBox(height: AppTokens.spaceMd),
            Text(
              author.name,
              style: textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: AppTokens.spaceXs),
            // 身份标签（开发者 / 协作者）
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppTokens.spaceMd,
                vertical: AppTokens.spaceXs,
              ),
              decoration: BoxDecoration(
                color: cs.secondaryContainer,
                borderRadius: BorderRadius.circular(AppTokens.radiusFull),
              ),
              child: Text(
                author.role,
                style: textTheme.labelSmall?.copyWith(
                  color: cs.onSecondaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),

            const SizedBox(height: AppTokens.spaceLg),

            // ── 赞赏码 / 占位空位 ──
            if (author.qrAsset != null) ...<Widget>[
              ClipRRect(
                borderRadius:
                    const BorderRadius.all(Radius.circular(AppTokens.radiusMd)),
                child: Image.asset(
                  author.qrAsset!,
                  width: 240,
                  height: 240,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(height: AppTokens.spaceLg),
              FilledButton.icon(
                onPressed: () => onSave(context, author.qrAsset!),
                icon: const Icon(Icons.save_alt_rounded, size: 18),
                label: Text(l10n.sponsorSaveQr),
              ),
              const SizedBox(height: AppTokens.spaceMd),
              Text(
                l10n.sponsorSaveHint,
                textAlign: TextAlign.center,
                style: textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ] else ...<Widget>[
              Container(
                width: 240,
                height: 240,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLowest,
                  borderRadius: const BorderRadius.all(
                    Radius.circular(AppTokens.radiusMd),
                  ),
                  border: Border.all(color: cs.outlineVariant, width: 1),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(Icons.qr_code_2_rounded,
                        size: 40, color: cs.onSurfaceVariant),
                    const SizedBox(height: AppTokens.spaceMd),
                    Text(
                      l10n.sponsorSlotBody,
                      textAlign: TextAlign.center,
                      style: textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // ── 作者个人说明（可选）──
            if (author.note != null && author.note!.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppTokens.spaceLg),
              Text(
                author.note!,
                textAlign: TextAlign.center,
                style: textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
