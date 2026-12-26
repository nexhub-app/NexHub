/// 设置子页公共组件。
///
/// 把散落在播放器 / 阅读器 / 布局 / 弹幕等设置页里重复的
/// "分组标题 + 滑块 + 开关 + 分段单选"代码收敛到一处，统一风格：
/// - [SettingsLeadingIcon]：动态主色图标瓦（入口行 leading）；
/// - [SettingsSection]：分组标题 + 可选说明；
/// - [SettingsCard]：带标题的卡片容器（圆角 + 阴影 + 统一内边距）；
/// - [SettingsSliderTile]：带当前值的滑块；
/// - [SettingsSwitchTile]：开关项；
/// - [SettingsSegmentedTile]：分段单选（SegmentedButton 包装）；
/// - [SettingsChoiceChips]：单选 Chip。
library;

import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/theme/nex_m3e.dart';
import '../../../../core/theme/nex_surface_scope.dart';
import '../../../../core/utils/app_haptics.dart';
import '../../../../core/widgets/app_animations.dart';
import 'package:nexhub/core/widgets/app_filter_chip.dart';
import 'nex_settings_motion.dart';

/// 动态主色图标瓦：用于设置子页入口行的 leading。
///
/// 背景取 `primaryContainer`、图标取 `onPrimaryContainer`，随用户选择的
/// 种子色（Monet / 预设 / 自定义）实时变化，实现全设置层级色彩统一。
class SettingsLeadingIcon extends StatelessWidget {
  final IconData icon;
  final double iconSize;
  final double containerSize;

  const SettingsLeadingIcon({
    super.key,
    required this.icon,
    this.iconSize = 22,
    this.containerSize = 44,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bool expressive = NexSurfaceScope.isExpressive(context);
    return Container(
      width: containerSize,
      height: containerSize,
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(
          expressive ? NexM3E.radiusLarge : AppTokens.radiusMd,
        ),
      ),
      child: Icon(icon, color: scheme.onPrimaryContainer, size: iconSize),
    );
  }
}

/// 分组标题（不含卡片背景）。用于卡片外部的独立小标题。
class SettingsSection extends StatelessWidget {
  final String title;
  final String? description;
  final EdgeInsetsGeometry? padding;

  const SettingsSection({
    super.key,
    required this.title,
    this.description,
    this.padding,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: padding ??
          const EdgeInsets.symmetric(
            horizontal: AppTokens.spaceXs,
            vertical: AppTokens.spaceXs,
          ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (description != null) ...<Widget>[
            const SizedBox(height: AppTokens.spaceXs),
            Text(
              description!,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }
}

/// 可被 [SettingsCard] 摊平的分段子项列表。
///
/// 复合设置面板（例如动态效果调节）由多个逻辑项组成，直接返回 `Column`
/// 会被卡片当成“一个大分段”，内部又只能靠嵌套卡片或分隔线区分。返回本
/// 控件后，[SettingsCard] 会把 [children] 逐个纳入外层的分段半径与 3px
/// 缝隙计算，既保留面板复用，也避免卡中卡。脱离卡片单独使用时按同样
/// 的缝隙规则渲染为纵向列表。
class SettingsSectionList extends StatelessWidget {
  final List<Widget> children;

  const SettingsSectionList({
    super.key,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final bool expressive = NexSurfaceScope.isExpressive(context);
    final double gap =
        expressive ? NexM3E.settingsSegmentGap : AppTokens.spaceSm;
    final List<Widget> visible = <Widget>[
      for (final Widget child in children)
        if (child is! Divider && !(child is SizedBox && child.child == null))
          child,
    ];
    if (visible.length == 1) return visible.single;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (var i = 0; i < visible.length; i++) ...<Widget>[
          if (i > 0) SizedBox(height: gap),
          visible[i],
        ],
      ],
    );
  }
}

/// 标记“已经处于某个分段内部”。嵌入卡片内的 [SettingsChoiceChips] /
/// [SettingsSegmentedTile] 据此自动取消自带卡框，避免卡中卡与嵌套折叠。
class _NexSettingsSegmentScope extends InheritedWidget {
  const _NexSettingsSegmentScope({required super.child});

  static bool of(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<_NexSettingsSegmentScope>() !=
        null;
  }

  @override
  bool updateShouldNotify(_NexSettingsSegmentScope oldWidget) => false;
}

/// 带标题的卡片容器。把所有同类设置项收进一个 [AppCard]，视觉分组更清晰。
///
/// 支持可展开/折叠：传 [expandable] = true（默认）时，标题栏可点击切换
/// 内容区的显示/隐藏，使用 [AnimatedSize] 实现平滑过渡动画。
class SettingsCard extends StatefulWidget {
  final String? title;
  final String? description;
  final IconData? leading;
  final List<Widget> children;
  final EdgeInsetsGeometry? margin;
  final Color? backgroundColor;

  /// 是否可展开/折叠（默认 true）。无标题时强制不展开。
  final bool expandable;

  /// 初始状态是否展开（默认 true）。仅在 [expandable] = true 时生效。
  final bool initiallyExpanded;

  /// 交错入场序列索引。传此值后卡片按 index*80ms 延迟入场。
  final int? index;

  const SettingsCard({
    super.key,
    this.title,
    this.description,
    this.leading,
    required this.children,
    this.margin,
    this.backgroundColor,
    this.expandable = true,
    this.initiallyExpanded = true,
    this.index,
  });

  @override
  State<SettingsCard> createState() => _SettingsCardState();
}

class _SettingsCardState extends State<SettingsCard> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool expressive = NexSurfaceScope.isExpressive(context);
    // 「灵动」入场：设置卡片淡入 + 轻微上滑。onceKey 用 title 或 widget.key，
    // 保证同一卡片在生命周期内只播一次，避免滚动 / 重建时抖动重播。
    return Entrance(
      onceKey: widget.title ?? widget.key?.toString(),
      index: widget.index,
      offset: 16,
      fromScale: 0.97,
      duration: AppTokens.durSpring,
      child: Container(
        margin:
            widget.margin ?? const EdgeInsets.only(bottom: AppTokens.spaceMd),
        child: expressive
            ? _buildExpressive(context, theme)
            : _buildLegacy(context, theme),
      ),
    );
  }

  /// Expressive：把卡片内容拆成独立分段表面。
  ///
  /// 每个逻辑项是一段：首段保留上外角 22、末段保留下外角 22，相邻内侧角
  /// 收为 2，项与项之间只留 3px 水平缝隙透出页面底色。普通文字说明会作为
  /// 「前导标签」并入紧随其后的控件段，避免把一句提示拆成独立小卡。
  Widget _buildExpressive(BuildContext context, ThemeData theme) {
    final ColorScheme scheme = theme.colorScheme;
    final bool hasTitle = widget.title != null;
    final bool canExpand = widget.expandable && hasTitle;
    final Color surface =
        widget.backgroundColor ?? AppTheme.cardContainer(scheme);
    final List<Widget> contentSegments = _buildCardContent(context, theme);
    final int contentCount = (hasTitle ? 1 : 0) + contentSegments.length;
    final int headerCount = canExpand && !_expanded ? 1 : contentCount;

    final List<Widget> column = <Widget>[];
    if (hasTitle) {
      column.add(
        _SettingsSegment(
          key: const ValueKey<String>('settings-card-header'),
          index: 0,
          count: headerCount,
          color: surface,
          child: _buildExpressiveHeader(context, theme, canExpand),
        ),
      );
    }

    final List<Widget> body = <Widget>[];
    for (var i = 0; i < contentSegments.length; i++) {
      if (i > 0 || hasTitle) {
        body.add(const SizedBox(height: NexM3E.settingsSegmentGap));
      }
      body.add(
        _SettingsSegment(
          key: ValueKey<String>('settings-card-segment-$i'),
          index: (hasTitle ? 1 : 0) + i,
          count: contentCount,
          color: surface,
          child: contentSegments[i],
        ),
      );
    }

    if (canExpand) {
      // 弹簧折叠必须始终留在树上，折叠结束后只隐藏子内容，才能在下一次
      // 点击时由 NexM3ESpringFold 从 0 驱动到 1 的真实弹簧展开。
      column.add(
        NexM3ESpringFold(
          expanded: _expanded,
          fade: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: body,
          ),
        ),
      );
    } else {
      column.addAll(body);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: column,
    );
  }

  Widget _buildExpressiveHeader(
    BuildContext context,
    ThemeData theme,
    bool canExpand,
  ) {
    final ColorScheme scheme = theme.colorScheme;
    final Widget header = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.spaceLg,
        vertical: AppTokens.spaceMd,
      ),
      child: Row(
        children: <Widget>[
          if (widget.leading != null) ...<Widget>[
            Icon(widget.leading, size: 22, color: scheme.primary),
            const SizedBox(width: AppTokens.spaceMd),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  widget.title!,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.1,
                  ),
                ),
                if (widget.description != null) ...<Widget>[
                  const SizedBox(height: AppTokens.spaceXs),
                  Text(
                    widget.description!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (canExpand)
            AnimatedRotation(
              turns: _expanded ? 0.5 : 0.0,
              duration: AppTokens.durSpring,
              curve: NexM3E.spring,
              child: Icon(
                Icons.expand_more_rounded,
                color: scheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
    if (!canExpand) return header;
    return InkWell(
      onTap: () => setState(() => _expanded = !_expanded),
      child: header,
    );
  }

  /// 将卡片 children 归并为语义分段：间距/分隔线丢弃；纯文字作为前导标签
  /// 并入下一个控件；条件展开区并入前一个控件所在分段并始终保持挂载，
  /// 由 [SettingsExpand] 自身的弹簧折叠完成自上而下展开/收起；
  /// [SettingsSectionList] 递归摊平，保证复合面板内的每个逻辑项都参与外层
  /// 缝隙与圆角计算。
  List<Widget> _buildCardContent(BuildContext context, ThemeData theme) {
    final List<List<Widget>> buckets = <List<Widget>>[];
    List<Widget>? pendingLabels;

    void collect(Widget child) {
      if (_isCardChrome(child)) return;

      if (child is SettingsSectionList) {
        for (final Widget nested in child.children) {
          collect(nested);
        }
        return;
      }

      if (child is SettingsExpand) {
        final List<Widget>? labels = pendingLabels;
        if (labels != null && labels.isNotEmpty) {
          buckets.add(<Widget>[...labels, child]);
          pendingLabels = null;
        } else if (buckets.isEmpty) {
          buckets.add(<Widget>[child]);
        } else {
          // 始终挂载：visible=false 时由 SettingsExpand 内部弹簧动画把高度
          // 收到 0，避免父级直接卸载导致瞬间跳位、后续分段索引重排。
          buckets.last.add(child);
        }
        return;
      }

      if (child is Text || child is RichText || child is SelectableText) {
        (pendingLabels ??= <Widget>[]).add(child);
        return;
      }

      buckets.add(<Widget>[...?pendingLabels, child]);
      pendingLabels = null;
    }

    for (final Widget child in widget.children) {
      collect(child);
    }
    final List<Widget>? trailingLabels = pendingLabels;
    if (trailingLabels != null && trailingLabels.isNotEmpty) {
      buckets.add(trailingLabels);
    }

    return <Widget>[
      for (final List<Widget> bucket in buckets)
        _buildCardSegmentBody(context, theme, bucket),
    ];
  }

  bool _isCardChrome(Widget child) {
    return child is Divider || (child is SizedBox && child.child == null);
  }

  Widget _buildCardSegmentBody(
    BuildContext context,
    ThemeData theme,
    List<Widget> items,
  ) {
    if (items.length == 1) {
      return _wrapCardSegmentChild(context, theme, items.single);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (var i = 0; i < items.length; i++) ...<Widget>[
          // 条件展开区自身紧贴所属控件下方，不再额外插入固定间距，收起时
          // 分段底部不会残留 4px 空档。
          if (i > 0 && items[i] is! SettingsExpand)
            const SizedBox(height: AppTokens.spaceXs),
          _wrapCardSegmentChild(context, theme, items[i]),
        ],
      ],
    );
  }

  Widget _wrapCardSegmentChild(
    BuildContext context,
    ThemeData theme,
    Widget child,
  ) {
    // SettingsTile 自带左右 16 内边距与最小行高，直接作为段内容。
    if (child is SettingsTile) return child;
    // 条件展开区自己负责顶部留白，这里只补足与其它分段一致的左右内边距。
    if (child is SettingsExpand) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceLg),
        child: child,
      );
    }
    // Material 标准列表行（含 SettingsSwitchTile 内的 SwitchListTile）已有
    // 自己的水平内边距或依赖外层卡片内边距，这里只补上下呼吸空间。
    if (child is ListTile ||
        child is SwitchListTile ||
        child is CheckboxListTile ||
        child is RadioListTile) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppTokens.spaceXs),
        child: child,
      );
    }
    // 调用方已经自带左右内边距的 Padding（如按钮行）不再叠加，避免双倍缩进。
    if (child is Padding) {
      final EdgeInsets inset = child.padding
          .resolve(Directionality.maybeOf(context) ?? TextDirection.ltr);
      if (inset.left >= AppTokens.spaceMd && inset.right >= AppTokens.spaceMd) {
        return child;
      }
    }
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.spaceLg,
        vertical: AppTokens.spaceSm,
      ),
      child: child,
    );
  }

  Widget _buildLegacy(BuildContext context, ThemeData theme) {
    final bool hasTitle = widget.title != null;
    final bool canExpand = widget.expandable && hasTitle;

    final List<Widget> columnChildren = <Widget>[];
    if (hasTitle) {
      columnChildren.add(
        InkWell(
          onTap:
              canExpand ? () => setState(() => _expanded = !_expanded) : null,
          borderRadius: BorderRadius.circular(AppTokens.radiusSm),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppTokens.spaceXs),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        widget.title!,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (widget.description != null) ...<Widget>[
                        const SizedBox(height: AppTokens.spaceXs),
                        Text(
                          widget.description!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (canExpand)
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0.0,
                    duration: AppTokens.durBase,
                    curve: AppCurves.smooth,
                    child: Icon(
                      Icons.expand_more_rounded,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      if (canExpand) {
        final Widget content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const SizedBox(height: AppTokens.spaceMd),
            ..._spaced(widget.children, AppTokens.spaceMd),
          ],
        );
        columnChildren.add(
          AnimatedSize(
            duration: AppTokens.durBase,
            curve: Curves.easeInOutCubic,
            alignment: Alignment.topCenter,
            child: _expanded ? content : const SizedBox.shrink(),
          ),
        );
      } else {
        columnChildren.add(const SizedBox(height: AppTokens.spaceMd));
        columnChildren.add(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: _spaced(widget.children, AppTokens.spaceMd),
          ),
        );
      }
    } else {
      // 无标题：直接显示内容，不可展开
      columnChildren.add(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: _spaced(widget.children, AppTokens.spaceMd),
        ),
      );
    }

    // 用 Material 而非 Container+DecoratedBox 承载背景色：内部 ListTile /
    // SwitchListTile 的最近 Material 祖先即本卡片，不会因「DecoratedBox 与
    // 最近 Material 之间夹了带色 DecoratedBox」而触发
    // "background color or ink splashes may be invisible" 断言（设置页洪水）。
    return Material(
      color:
          widget.backgroundColor ?? AppTheme.cardContainer(theme.colorScheme),
      // 柔和填充卡（Legado MD3 观感）：无描边无投影，靠色阶划界。
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(AppTokens.spaceLg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: columnChildren,
        ),
      ),
    );
  }

  static List<Widget> _spaced(List<Widget> children, double gap) {
    if (children.isEmpty) return children;
    final List<Widget> out = <Widget>[children.first];
    for (var i = 1; i < children.length; i++) {
      out
        ..add(const SizedBox(height: AppTokens.spaceMd))
        ..add(children[i]);
    }
    return out;
  }
}

/// 带当前显示值的滑块。
class SettingsSliderTile extends StatefulWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String display;
  final ValueChanged<double> onChanged;

  /// 是否可调；false 时仅展示当前值（如开启「跟随系统」后的亮度滑块）。
  final bool enabled;

  const SettingsSliderTile({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.display,
    required this.onChanged,
    this.enabled = true,
  });

  @override
  State<SettingsSliderTile> createState() => _SettingsSliderTileState();
}

/// 有状态以记录拖动中已震过的档位，保证 MD3「逐档一次 tick」。
class _SettingsSliderTileState extends State<SettingsSliderTile> {
  int? _lastStep;

  void _onDrag(double v) {
    final int divisions = widget.divisions;
    if (divisions > 0) {
      final int step =
          ((v - widget.min) / (widget.max - widget.min) * divisions).round();
      if (step != _lastStep) {
        _lastStep = step;
        AppHaptics.tick();
      }
    }
    widget.onChanged(v);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.spaceXs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              Expanded(
                  child: Text(
                widget.label,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: widget.enabled ? null : theme.disabledColor,
                ),
              )),
              // 数值变化时轻弹一下，给「正在调」的即时反馈。
              AppValuePulse(
                trigger: widget.display,
                from: 0.7,
                child: Text(
                  widget.display,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: widget.enabled
                        ? theme.colorScheme.primary
                        : theme.disabledColor,
                  ),
                ),
              ),
            ],
          ),
          Slider(
            value: widget.value,
            min: widget.min,
            max: widget.max,
            divisions: widget.divisions,
            onChanged: widget.enabled ? _onDrag : null,
            // MD3「Tick」：拖动跨过每一档刻度轻震一次（单档一次，不高频打扰），
            // 松手再轻震确认。官方规范：滑块按分档逐档 tick。
            onChangeEnd: widget.enabled
                ? (_) {
                    _lastStep = null;
                    AppHaptics.tick();
                  }
                : null,
          ),
        ],
      ),
    );
  }
}

/// 开关项。
class SettingsSwitchTile extends StatelessWidget {
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  const SettingsSwitchTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    // 切换时整行轻微弹性脉冲（力度收敛，避免大面积晃动）。
    return AppValuePulse(
      trigger: value,
      from: 0.94,
      child: SwitchListTile(
        title: Text(title),
        subtitle: subtitle != null ? Text(subtitle!) : null,
        value: value,
        // MD3「Toggle on/off」：开强关弱，与官方开关触感一致。
        onChanged: (v) {
          v ? AppHaptics.toggleOn() : AppHaptics.toggleOff();
          onChanged(v);
        },
        contentPadding: EdgeInsets.zero,
      ),
    );
  }
}

/// 分段单选（SegmentedButton 包装）。标题在上、选项在下。
class SettingsSegmentedTile<T extends Object> extends StatelessWidget {
  final String title;
  final String? description;
  final Set<T> selected;
  final void Function(Set<T>) onSelectionChanged;
  final List<ButtonSegment<T>> segments;
  final EdgeInsetsGeometry? margin;

  /// 是否自带卡框（默认 true，与历史行为一致）。传 false 时平铺渲染
  ///（标题小字 + 分段按钮，无 SettingsCard 包裹），用于嵌入已有卡片的
  /// 场景——与卡内其他行（文本框/开关）视觉统一，不出现「卡中卡」。
  final bool boxed;

  /// 选中段是否显示对勾图标（默认 true，MD3 标准行为）。
  /// 段数较多（≥4）时分段按钮宽度吃紧，可关掉对勾避免窄屏溢出。
  final bool showSelectedIcon;

  /// 段数多到窄屏放不下时是否允许横向滚动（默认 false，保持原布局）。
  final bool scrollable;

  const SettingsSegmentedTile({
    super.key,
    required this.title,
    this.description,
    required this.selected,
    required this.onSelectionChanged,
    required this.segments,
    this.margin,
    this.boxed = true,
    this.showSelectedIcon = true,
    this.scrollable = false,
  });

  @override
  Widget build(BuildContext context) {
    final Widget segmented = AppValuePulse(
      trigger: selected.isEmpty ? null : selected.first,
      from: 0.93,
      child: SegmentedButton<T>(
        selected: selected,
        showSelectedIcon: showSelectedIcon,
        onSelectionChanged: (selection) {
          // MD3「Selected」：单选组选中 → tick。
          AppHaptics.tick();
          onSelectionChanged(selection);
        },
        segments: segments,
      ),
    );
    // 段数多时允许横向滚动：窄屏下不出现 RenderFlex 溢出。
    final Widget segmentedView = scrollable
        ? SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: segmented,
          )
        : segmented;
    // 非卡框模式：平铺（标题/说明由本控件渲染，无卡中卡）。已经位于
    // SettingsCard / SettingsGroup 分段内部时自动降级为平铺，避免嵌套卡片。
    final bool nested = _NexSettingsSegmentScope.of(context);
    if (!boxed || nested) {
      return Padding(
        padding: const EdgeInsets.only(top: AppTokens.spaceXxs),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              title,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
            ),
            if (description != null && description!.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppTokens.spaceXxs),
              Text(
                description!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
            ],
            const SizedBox(height: AppTokens.spaceXs),
            segmentedView,
          ],
        ),
      );
    }
    return SettingsCard(
      title: title,
      description: description,
      margin: margin,
      children: <Widget>[segmentedView],
    );
  }
}

/// 单选 Chip 组。
class SettingsChoiceChips<T> extends StatelessWidget {
  final String title;
  final String? description;
  final T selected;
  final void Function(T) onSelected;
  final List<SettingsChoiceChipData<T>> options;
  final EdgeInsetsGeometry? margin;

  /// 是否自带卡框（默认 true，与历史行为一致）。传 false 时只渲染裸 chips
  ///（无 SettingsCard 包裹、无标题/说明），用于嵌入已有卡片的场景——
  /// 否则「卡中卡」会出现两层框。
  final bool boxed;

  const SettingsChoiceChips({
    super.key,
    required this.title,
    this.description,
    required this.selected,
    required this.onSelected,
    required this.options,
    this.margin,
    this.boxed = true,
  });

  @override
  Widget build(BuildContext context) {
    final Widget chips = Wrap(
      spacing: AppTokens.spaceSm,
      runSpacing: AppTokens.spaceXs,
      children: <Widget>[
        for (final opt in options)
          // 选中状态变化时该 Chip 弹一下（选中与取消都有反馈）。
          AppValuePulse(
            trigger: opt.value == selected,
            from: 0.9,
            child: AppFilterChip(
              label: Text(opt.label),
              selected: opt.value == selected,
              onSelected: (_) {
                // MD3「Selected」：chip 选中 → tick。
                AppHaptics.tick();
                onSelected(opt.value);
              },
            ),
          ),
      ],
    );
    // 非卡框模式：自身渲染标题 + chips；位于分段内部时自动取消自带卡框。
    final bool nested = _NexSettingsSegmentScope.of(context);
    if (!boxed || nested) {
      if (title.isEmpty && (description == null || description!.isEmpty)) {
        return chips;
      }
      return Padding(
        padding: const EdgeInsets.only(top: AppTokens.spaceXxs),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (title.isNotEmpty)
              Text(
                title,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            if (description != null && description!.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppTokens.spaceXxs),
              Text(
                description!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
            ],
            const SizedBox(height: AppTokens.spaceXs),
            chips,
          ],
        ),
      );
    }
    return SettingsCard(
      title: title,
      description: description,
      margin: margin,
      children: <Widget>[chips],
    );
  }
}

/// [SettingsChoiceChips] 的单选项。
class SettingsChoiceChipData<T> {
  final T value;
  final String label;
  const SettingsChoiceChipData({required this.value, required this.label});
}

/// 条件展开区域：依赖开关/选项显隐的子设置项组。
///
/// 包住「开启某开关后才会出现」的一组设置项，[visible] 变化时高度平滑
/// 过渡（[AnimatedSize]）+ 内容淡入上滑（[AnimatedSwitcher]），避免生硬
/// 地"啪"一下出现/消失，与卡片折叠手感一致。
class SettingsExpand extends StatelessWidget {
  final bool visible;
  final Widget child;

  /// 展开时内容区顶部留白（与卡片内其它项拉开距离）。
  final EdgeInsetsGeometry? padding;

  const SettingsExpand({
    super.key,
    required this.visible,
    required this.child,
    this.padding,
  });

  @override
  Widget build(BuildContext context) {
    final bool expressive = NexSurfaceScope.isExpressive(context);
    if (expressive) {
      return NexM3ESpringFold(
        expanded: visible,
        fade: true,
        child: Padding(
          key: const ValueKey<String>('settings-expand-open'),
          padding: padding ?? EdgeInsets.zero,
          child: child,
        ),
      );
    }
    return AnimatedSize(
      duration: AppTokens.durBase,
      curve: AppCurves.smooth,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: AppTokens.durBase,
        switchInCurve: AppCurves.smooth,
        switchOutCurve: Curves.easeOutCubic,
        transitionBuilder: (Widget child, Animation<double> animation) {
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, -0.04),
                end: Offset.zero,
              ).animate(animation),
              child: child,
            ),
          );
        },
        child: visible
            ? Padding(
                key: const ValueKey<String>('settings-expand-open'),
                padding:
                    padding ?? const EdgeInsets.only(top: AppTokens.spaceMd),
                child: child,
              )
            : const SizedBox(
                key: ValueKey<String>('settings-expand-closed'),
                width: double.infinity,
              ),
      ),
    );
  }
}

/// 设置分组：分组小标题 + 分段列表表面。
///
/// Expressive 表面下，组内列表项纵向紧密堆叠成一个整体，项与项之间只留
/// 2–4px 的极窄水平缝隙；首项保留上外角大圆角、末项保留下外角大圆角，
/// 中段相邻内侧角保持极小圆角，让缝隙呈水平贯穿的细条。Focus / 旧表面
/// 仍保留「一张连体卡 + 发丝分隔线」的原有样式。
class SettingsGroup extends StatelessWidget {
  final String? header;
  final List<Widget> children;

  const SettingsGroup({super.key, this.header, required this.children});

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool expressive = NexSurfaceScope.isExpressive(context);
    if (expressive) {
      return _buildExpressive(context, theme);
    }
    final List<Widget> cardChildren = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        cardChildren.add(
          // 发丝分隔线：随主题 outlineVariant，与行内图标左缘对齐后两侧留白。
          const Divider(
            height: 1,
            thickness: 1,
            indent: AppTokens.spaceLg,
            endIndent: AppTokens.spaceLg,
          ),
        );
      }
      cardChildren.add(children[i]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (header != null)
          Padding(
            padding: const EdgeInsets.only(
              left: AppTokens.spaceLg,
              top: AppTokens.spaceLg,
              bottom: AppTokens.spaceSm,
            ),
            child: Text(
              header!,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ),
        Material(
          color: AppTheme.cardContainer(theme.colorScheme),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(
              expressive ? NexM3E.radiusExtraLarge : AppTokens.radiusLg,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(children: cardChildren),
        ),
      ],
    );
  }

  bool _isGroupChrome(Widget child) {
    // 旧分组里的发丝 Divider / 纯间距 SizedBox 在分段表面里不再需要：
    // 项与项之间的呼吸由 3px 缝隙承担。
    return child is Divider || (child is SizedBox && child.child == null);
  }

  Widget _buildExpressive(BuildContext context, ThemeData theme) {
    final ColorScheme scheme = theme.colorScheme;
    final List<Widget> segments = <Widget>[
      for (final Widget child in children)
        if (!_isGroupChrome(child)) child,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (header != null)
          Padding(
            padding: const EdgeInsets.only(
              left: AppTokens.spaceLg,
              right: AppTokens.spaceLg,
              top: AppTokens.spaceSm,
              bottom: AppTokens.spaceSm,
            ),
            child: Text(
              header!,
              style: theme.textTheme.titleSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.1,
              ),
            ),
          ),
        if (segments.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: AppTokens.spaceMd),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (var i = 0; i < segments.length; i++) ...<Widget>[
                  if (i > 0) const SizedBox(height: NexM3E.settingsSegmentGap),
                  _SettingsSegment(
                    key: ValueKey<String>('settings-segment-$i'),
                    index: i,
                    count: segments.length,
                    child: segments[i],
                  ),
                ],
              ],
            ),
          )
        else
          const SizedBox(height: AppTokens.spaceMd),
      ],
    );
  }
}

/// 设置分段列表的单个分段表面。
///
/// 独立 [Material] 让每项都有自己的背景与裁剪，缝隙直接透出页面底色；
/// 仅首项顶部外角、末项底部外角使用 22 的大圆角，中段保持 2 的内圆角。
class _SettingsSegment extends StatelessWidget {
  const _SettingsSegment({
    super.key,
    required this.index,
    required this.count,
    required this.child,
    this.color,
  });

  final int index;
  final int count;
  final Widget child;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    const Radius outer = Radius.circular(NexM3E.settingsSegmentOuterRadius);
    const Radius inner = Radius.circular(NexM3E.settingsSegmentInnerRadius);
    final bool isFirst = index == 0;
    final bool isLast = index == count - 1;
    return Material(
      color: color ?? AppTheme.cardContainer(scheme),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.only(
          topLeft: isFirst ? outer : inner,
          topRight: isFirst ? outer : inner,
          bottomLeft: isLast ? outer : inner,
          bottomRight: isLast ? outer : inner,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: _NexSettingsSegmentScope(child: child),
    );
  }
}

/// 设置行：组卡内的一行（自身不带卡底，Material 祖先由 [SettingsGroup] 提供）。
///
/// - 行高：有副标题最小 76、无副标题最小 64，内容垂直居中；
/// - 强调色层次：图标与分组小标题同为 primary（Legado 截图的锈棕图标），
/// 标题 onSurface、副标题 onSurfaceVariant、chevron 再浅一档；
/// - [trailing] 缺省且 [onTap] 非空时，自动渲染 chevron_right_rounded；
/// 需要放开关等自定义控件时显式传 [trailing] 且不传 [onTap]。
class SettingsTile extends StatelessWidget {
  final IconData? icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  const SettingsTile({
    super.key,
    this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;
    final bool expressive = NexSurfaceScope.isExpressive(context);

    final Widget row = ConstrainedBox(
      constraints: BoxConstraints(minHeight: subtitle == null ? 64 : 76),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppTokens.spaceLg,
          vertical: AppTokens.spaceMd,
        ),
        child: Row(
          children: <Widget>[
            if (icon != null) ...<Widget>[
              if (expressive)
                Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(NexM3E.radiusLarge),
                  ),
                  child: Icon(
                    icon,
                    size: 24,
                    color: scheme.onSecondaryContainer,
                  ),
                )
              else
                Icon(icon, size: 22, color: scheme.primary),
              SizedBox(
                width: expressive ? AppTokens.spaceMd : AppTokens.spaceLg,
              ),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Text(
                    title,
                    style: expressive
                        ? text.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.1,
                          )
                        : text.titleMedium,
                  ),
                  if (subtitle != null) ...<Widget>[
                    const SizedBox(height: AppTokens.spaceXxs),
                    Text(
                      subtitle!,
                      style: text.bodyMedium
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ],
              ),
            ),
            // chevron 比标题浅一档；仅交互/选中态用 primary 由图标承担。
            if (trailing != null)
              trailing!
            else if (onTap != null)
              Icon(
                Icons.chevron_right_rounded,
                size: 22,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
          ],
        ),
      ),
    );

    if (onTap == null) return row;
    return InkWell(onTap: onTap, child: row);
  }
}

/// 作用域提示条：说明本面板的设置只作用于「当前作品」，全局默认在设置页。
///
/// 阅读器（漫画 / 小说）内联设置面板的条目全部落在作品层偏好，而设置页里的
/// 同名条目是全局默认值——用户在阅读器中改完容易误以为改了全局。此条在面板
/// 顶部把边界讲清楚，并给出全局入口路径（弱底色 + 信息图标，不抢视觉焦点）。
class SettingsScopeNote extends StatelessWidget {
  final String message;

  const SettingsScopeNote({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool expressive = NexSurfaceScope.isExpressive(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppTokens.spaceMd),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(
            expressive ? NexM3E.radiusLarge : AppTokens.radiusMd,
          ),
          border: Border.all(color: scheme.primary.withValues(alpha: 0.16)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.spaceMd),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                Icons.info_outline_rounded,
                size: 18,
                color: scheme.primary,
              ),
              const SizedBox(width: AppTokens.spaceSm),
              Expanded(
                child: Text(
                  message,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        height: 1.5,
                      ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
