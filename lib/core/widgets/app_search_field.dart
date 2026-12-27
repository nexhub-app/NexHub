import 'package:material_ui/material_ui.dart';
import '../theme/app_tokens.dart';
import '../theme/nex_m3e.dart';
import '../theme/nex_surface_scope.dart';

/// M3E 纯填充搜索框：全圆角药丸 + 表面色填充，聚焦时加深一档表面色并轻微抬升。
///
/// 强调不依赖主色描边或主色上染，避免聚焦时「周围被主题色包围」。
/// 内部用 [AnimatedContainer] 平滑过渡表面色与阴影（[TextField] 自带的
/// focusedBorder 是瞬切不平滑的），配合焦点监听实现反馈。
///
/// 用法：把原本的 `TextField(... InputDecoration(border: OutlineInputBorder()))`
/// 换成 `AppSearchField(controller: ..., hint: ..., onChanged: ...)` 即可。
class AppSearchField extends StatefulWidget {
  const AppSearchField({
    super.key,
    this.controller,
    this.focusNode,
    this.hint,
    this.prefixIcon,
    this.suffixIcon,
    this.onChanged,
    this.onSubmitted,
    this.autofocus = false,
    this.textInputAction = TextInputAction.search,
  });

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String? hint;
  final Widget? prefixIcon;
  final Widget? suffixIcon;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;
  final TextInputAction? textInputAction;

  @override
  State<AppSearchField> createState() => _AppSearchFieldState();
}

class _AppSearchFieldState extends State<AppSearchField> {
  late final FocusNode _focus = widget.focusNode ?? FocusNode();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focused = _focus.hasFocus;
    _focus.addListener(_onFocusChanged);
  }

  void _onFocusChanged() {
    if (mounted) setState(() => _focused = _focus.hasFocus);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChanged);
    if (widget.focusNode == null) _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool expressive = NexSurfaceScope.isExpressive(context);
    final bool reduceMotion = NexSurfaceScope.reduceMotionOf(context);
    final Color fillColor = expressive
        ? (_focused
            ? scheme.surfaceContainerHighest
            : scheme.surfaceContainerHigh)
        : (_focused ? scheme.surfaceContainerHigh : scheme.surfaceContainerLow);
    return AnimatedContainer(
      duration: reduceMotion ? Duration.zero : AppTokens.durFast,
      curve: Curves.easeOutCubic,
      // 强制撑满可用宽度：组件自身不带宽度时，在默认 crossAxisAlignment
      // 居中的 Column 里会收缩为内容宽并整框居中，提示文字表现为「居中」
      // （2026-11-21 源管理列表实测）。现有使用点均为有界宽度，不受影响。
      width: double.infinity,
      // 固定统一高度：与旁边图标按钮（视觉 40×40）等高，避免桌面端因
      // 平台密度 / 字号不同被压成 34 而矮于按钮。
      height: AppTokens.inputHeight,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(
          expressive ? NexM3E.radiusFull : AppTokens.radiusMd,
        ),
        // 不画主色描边：M3E 靠药丸形态与表面色层级强调，聚焦不出现彩色外圈。
        color: fillColor,
        boxShadow: expressive && _focused
            ? <BoxShadow>[
                BoxShadow(
                  color: scheme.shadow.withValues(alpha: 0.12),
                  blurRadius: 10,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: TextField(
        controller: widget.controller,
        focusNode: _focus,
        autofocus: widget.autofocus,
        // 显式锁定对齐：文字水平靠左、垂直居中（双保险，防止任何继承/
        // 主题行为把它变成居中排版）。
        textAlign: TextAlign.start,
        textAlignVertical: TextAlignVertical.center,
        textInputAction: widget.textInputAction,
        decoration: InputDecoration(
          hintText: widget.hint,
          prefixIcon: widget.prefixIcon,
          suffixIcon: widget.suffixIcon,
          border: InputBorder.none,
          isDense: true,
          // 固定高度后前景图标统一按 40×40 占位：默认 48（桌面密度收紧后
          // 又有 40/44 差异）会把输入框顶高，或让清除按钮把内容挤出容器。
          prefixIconConstraints: const BoxConstraints.tightFor(
            width: AppTokens.inputHeight,
            height: AppTokens.inputHeight,
          ),
          suffixIconConstraints: const BoxConstraints.tightFor(
            width: AppTokens.inputHeight,
            height: AppTokens.inputHeight,
          ),
          contentPadding: EdgeInsets.symmetric(
            horizontal: expressive ? AppTokens.spaceMd : AppTokens.spaceSm,
            vertical: AppTokens.spaceXs + 4,
          ),
        ),
        onChanged: widget.onChanged,
        onSubmitted: widget.onSubmitted,
      ),
    );
  }
}
