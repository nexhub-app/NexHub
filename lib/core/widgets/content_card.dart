import 'package:material_ui/material_ui.dart';
import '../models/plugin_config.dart';
import '../settings/layout_settings.dart';
import '../theme/app_tokens.dart';
import '../theme/nex_m3e.dart';
import '../theme/nex_surface_scope.dart';
import '../utils/utf16_sanitizer.dart';
import 'app_animations.dart';
import 'app_cover_image.dart';
import 'highlight_text.dart';

// 卡片文字区固定槽位高度（与 [ContentCard] 内部布局一一对应，改槽位需同步改这里）。
const double _kAuthorLineHeight = 16; // bodySmall 11 * height 1.45 ≈ 16
const double _kMetaLineHeight = 14; // labelSmall 10 * height 1.4 = 14
const double _kProgressSlotHeight = 5;

/// 卡片封面下方文字区固定总高：同一行卡片等高，封面不因标题行数而变高变矮。
///
/// [hasMeta] 表示该卡片带 meta（来源/年份）槽位。
/// [titleLines] 为该行作品实际占用的最高标题行数（缺省用布局设置的最大行数）。
/// 网格单元格高度、固定高度横排容器都按此函数计算，保证卡片内容与行高严丝合缝。
double contentCardTextHeight(
  LayoutSettings layout, {
  bool hasMeta = false,
  int? titleLines,
}) {
  final int lines = (titleLines ?? layout.titleMaxLines).clamp(1, 3);
  double h = AppTokens.spaceXs; // 封面与标题间距
  if (layout.showTitle) {
    h += layout.titleFontSize * 1.5 * lines;
  }
  if (layout.showAuthor) h += AppTokens.spaceXxs + _kAuthorLineHeight;
  if (hasMeta) h += AppTokens.spaceXxs + _kMetaLineHeight;
  if (layout.showProgress && layout.progressDisplay == ProgressDisplayMode.bar) {
    h += AppTokens.spaceXs + _kProgressSlotHeight;
  }
  return h;
}

/// 指定封面宽度的 [ContentCard] 固定总高（固定比例封面 + 文字槽位）。
double contentCardHeight(
  double width,
  LayoutSettings layout, {
  bool hasMeta = false,
  int? titleLines,
}) =>
    width / AppTokens.coverAspectRatio +
    contentCardTextHeight(layout, hasMeta: hasMeta, titleLines: titleLines);

/// 内容卡片（封面 + 标题 + 元信息 + 进度条/徽标）。
/// 动漫 / 漫画 / 小说 / 影视 四模块共用的统一卡片。
class ContentCard extends StatelessWidget {
  final String? coverUrl;
  final String title;

  /// 源配置：非空时 AppCoverImage 注入防盗链 headers，修复远程封面灰屏。
  final PluginConfig? source;
  final String? subtitle;
  final String? meta;
  final double? progress; // 0..1，非空时显示进度
  final VoidCallback? onTap;
  final String? heroTag;
  final double width;

  /// 标题占位行数：由所在行作品的最高标题行数决定（缺省用布局最大行数）。
  final int? titleLines;

  /// 搜索关键词高亮：非空时标题中命中的片段以主题色加粗强调
  /// （搜索结果列表用；普通卡片不传保持原样）。
  final String? highlightQuery;

  /// 入场动画的去重 key：非空时同一 key 全局只入场一次（避免列表滚动回来重复播放）。
  /// 缺省回退到 [heroTag]；两者皆空则该卡片每次挂载都播放。
  final String? entranceKey;
  const ContentCard({
    super.key,
    this.coverUrl,
    required this.title,
    this.subtitle,
    this.meta,
    this.progress,
    this.onTap,
    this.heroTag,
    this.source,
    this.width = 120,
    this.titleLines,
    this.entranceKey,
    this.highlightQuery,
  });

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final LayoutSettings layout = LayoutSettingsStore.instance.settings;
    final bool expressive = NexSurfaceScope.isExpressive(context);
    // M3E：封面统一至少 16 圆角（respect 用户更大的自定义值），
    // 让书架/搜索结果里的卡片一眼区别于旧 MD3 小圆角。
    final double coverRadius = expressive
        ? (layout.coverRadius < NexM3E.radiusLarge
            ? NexM3E.radiusLarge
            : layout.coverRadius)
        : layout.coverRadius;
    // 渲染层兜底：标题/副标题来自各种持久化与网络入口，若含孤立 UTF-16
    // 代理项（鸿蒙引擎会抛 `string is not well-formed UTF-16` 并闪退），
    // 在此统一替换为 U+FFFD，避免卡片 Text 崩溃。
    final String safeTitle = Utf16Sanitizer.sanitize(title);
    final String? safeSubtitle =
        subtitle == null ? null : Utf16Sanitizer.sanitize(subtitle);
    final bool _showProg =
        layout.showProgress && progress != null && progress! > 0;
    final bool _asBar = layout.progressDisplay == ProgressDisplayMode.bar;
    // 封面锁死为固定比例（宽 / coverAspectRatio），不随标题行数或父级高度伸缩。
    final double coverHeight = width / AppTokens.coverAspectRatio;
    final int effectiveTitleLines =
        (titleLines ?? layout.titleMaxLines).clamp(1, 3);
    final double titleSlotHeight =
        layout.titleFontSize * 1.5 * effectiveTitleLines;
    final Widget body = SizedBox(
      width: width,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(
          expressive ? NexM3E.radiusExtraLarge : AppTokens.radiusMd,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SizedBox(
              width: width,
              height: coverHeight,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  AppCoverImage(
                    coverUrl: coverUrl,
                    source: source,
                    title: safeTitle,
                    width: width,
                    height: coverHeight,
                    heroTag: heroTag,
                    radius: coverRadius,
                  ),
                  // 封面左下角：进度百分比徽标（仅"文字"显示方式时）
                  if (_showProg && !_asBar)
                    Positioned(
                      left: AppTokens.spaceSm,
                      bottom: AppTokens.spaceSm,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppTokens.spaceSm,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.primary
                              .withValues(alpha: expressive ? 0.94 : 0.88),
                          borderRadius: BorderRadius.circular(
                            expressive ? NexM3E.radiusFull : AppTokens.radiusSm,
                          ),
                        ),
                        child: Text(
                          '${(progress! * 100).toInt()}%',
                          style: TextStyle(
                            color: scheme.onPrimary,
                            fontSize: expressive ? 12 : 11,
                            fontWeight:
                                expressive ? FontWeight.w700 : FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: AppTokens.spaceXs),
            // 以下文字槽位高度固定（见 [contentCardTextHeight]）：
            // 标题不足最大行数、无作者/无来源时也保留空槽，同行卡片封面等高。
            if (layout.showTitle)
              SizedBox(
                height: titleSlotHeight,
                width: double.infinity,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: HighlightText(
                    text: safeTitle,
                    query: highlightQuery,
                    maxLines: effectiveTitleLines,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontSize: layout.titleFontSize,
                          fontWeight: expressive ? FontWeight.w700 : null,
                          letterSpacing: expressive ? -0.1 : null,
                        ),
                  ),
                ),
              ),
            if (layout.showAuthor) ...<Widget>[
              const SizedBox(height: AppTokens.spaceXxs),
              SizedBox(
                height: _kAuthorLineHeight,
                width: double.infinity,
                child: safeSubtitle == null
                    ? null
                    : Align(
                        alignment: Alignment.topLeft,
                        child: Text(safeSubtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(color: scheme.onSurfaceVariant)),
                      ),
              ),
            ],
            if (meta != null) ...<Widget>[
              const SizedBox(height: AppTokens.spaceXxs),
              SizedBox(
                height: _kMetaLineHeight,
                width: double.infinity,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Text(meta!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context)
                          .textTheme
                          .labelSmall
                          ?.copyWith(color: scheme.onSurfaceVariant)),
                ),
              ),
            ],
            // 底部线性进度条槽位（仅"进度条"显示方式时）：无进度也保留同高。
            if (layout.showProgress && _asBar) ...<Widget>[
              const SizedBox(height: AppTokens.spaceXs),
              SizedBox(
                height: _kProgressSlotHeight,
                width: double.infinity,
                child: _showProg
                    ? Center(
                        child: SizedBox(
                          height: expressive ? 5 : 3,
                          width: double.infinity,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(
                              expressive ? NexM3E.radiusFull : 2,
                            ),
                            child: LinearProgressIndicator(
                              value: progress,
                              minHeight: expressive ? 5 : 3,
                              backgroundColor: scheme.surfaceContainerHighest,
                              color: scheme.primary,
                            ),
                          ),
                        ),
                      )
                    : null,
              ),
            ],
          ],
        ),
      ),
    );

    // 移动端按压回弹：手指按下时卡片轻轻缩一下、松手弹性复位。
    // 纯交互驱动（按下才有、松手即停），零空闲开销；与底栏图标按钮同手感。
    // onTap 为空（如占位卡）时不缩放，避免静态卡无故晃动。
    final Widget tappable = AppTapScale(
      scale: 0.92,
      enable: onTap != null,
      haptic: true,
      child: body,
    );

    // 桌面端悬停微抬：鼠标悬停时轻轻放大上浮（触摸屏无 hover，天然不触发）。
    final Widget hoverable = AppHoverLift(child: tappable);

    // 「划入显现」入场：从下方划入 + 淡入（去缩放，纯 slide 感）。
    // 按 key 派生 0~300ms 错峰，首屏呈现自然的瀑布式划入。
    final String? key = entranceKey ?? heroTag;
    final Duration delay = key != null
        ? Duration(milliseconds: key.hashCode.abs() % 300)
        : Duration.zero;
    return Entrance(
      onceKey: key,
      delay: delay,
      fromScale: 1.0,
      offset: 30,
      duration: AppTokens.durSlow,
      child: hoverable,
    );
  }
}
