import 'package:material_ui/material_ui.dart';

import 'app_theme.dart';
import 'app_tokens.dart';
import 'nex_m3e.dart';

/// Expressive 表面与 Focus 表面的组件主题切换。
///
/// `material_ui` 1.11+ 让按钮 / FAB 主题通过 `variant` 选择 M3E 样式，
/// 同时本类为卡片、对话框、底部弹层、菜单、提示条、芯片、分段、页签、
/// 导航、输入框、滑块与进度指示统一注入 M3E 形状与配色。
///
/// [resolve] 的 `expressive` 参数只表示「表面是否为 M3E 静态形态」：
/// Focus（阅读 / 播放）回退标准 M3；系统「减少动画」仍保留 M3E 静态外形，
/// 由各组件通过 [NexSurfaceScope.allowsExpressiveMotion] 关闭形变动效。
class NexExpressiveTheme {
  const NexExpressiveTheme._();

  static const StyleVariant expressiveVariant =
      StyleVariant.material3Expressive;
  static const StyleVariant standardVariant = StyleVariant.material3;

  /// 返回应用（或回退）M3E 组件主题后的主题副本。
  ///
  /// [expressive] 为 false 时强制标准 M3 variant 与标准 M3 形状
  ///（即使 [base] 来自 Expressive 作用域），供 Focus 子树覆盖外层主题。
  static ThemeData resolve(ThemeData base, {required bool expressive}) {
    return expressive ? _resolveExpressive(base) : _resolveStandard(base);
  }

  static ThemeData _resolveExpressive(ThemeData base) {
    final ColorScheme cs = base.colorScheme;
    final TextTheme text = _expressiveTextTheme(base.textTheme);
    final WidgetStateProperty<TextStyle?> navLabelStyle =
        WidgetStateProperty.resolveWith<TextStyle?>((Set<WidgetState> states) {
      final bool selected = states.contains(WidgetState.selected);
      return text.labelMedium?.copyWith(
        color: selected ? cs.onSurface : cs.onSurfaceVariant,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      );
    });
    final WidgetStateProperty<IconThemeData?> navIconTheme =
        WidgetStateProperty.resolveWith<IconThemeData?>(
            (Set<WidgetState> states) {
      final bool selected = states.contains(WidgetState.selected);
      return IconThemeData(
        color: selected ? cs.onSecondaryContainer : cs.onSurfaceVariant,
        size: 24,
      );
    });

    return base.copyWith(
      textTheme: text,
      appBarTheme: base.appBarTheme.copyWith(
        toolbarHeight: 68,
        titleSpacing: 20,
        titleTextStyle: text.titleLarge?.copyWith(
          fontSize: 24,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.4,
          color: cs.onSurface,
        ),
        iconTheme: IconThemeData(color: cs.onSurface, size: 26),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: base.elevatedButtonTheme.style,
        variant: expressiveVariant,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: base.filledButtonTheme.style,
        variant: expressiveVariant,
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: base.outlinedButtonTheme.style,
        variant: expressiveVariant,
      ),
      textButtonTheme: TextButtonThemeData(
        style: base.textButtonTheme.style,
        variant: expressiveVariant,
      ),
      iconButtonTheme: IconButtonThemeData(
        style: base.iconButtonTheme.style,
        variant: expressiveVariant,
      ),
      floatingActionButtonTheme: base.floatingActionButtonTheme.copyWith(
        variant: expressiveVariant,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        clipBehavior: Clip.antiAlias,
        color: AppTheme.cardContainer(cs),
        shape: NexM3E.cardShape,
      ),
      dialogTheme: const DialogThemeData(
        elevation: 0,
        shape: NexM3E.dialogShape,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        elevation: 0,
        modalElevation: 0,
        shape: NexM3E.sheetShape,
        clipBehavior: Clip.antiAlias,
        dragHandleColor: cs.onSurfaceVariant.withValues(alpha: 0.4),
      ),
      popupMenuTheme: PopupMenuThemeData(
        elevation: 0,
        shape: NexM3E.menuShape,
        color: cs.surfaceContainerHigh,
        textStyle: text.labelLarge?.copyWith(color: cs.onSurface),
        iconColor: cs.onSurfaceVariant,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: NexM3E.snackBarShape,
        backgroundColor: cs.inverseSurface,
        contentTextStyle: TextStyle(color: cs.onInverseSurface),
      ),
      chipTheme: ChipThemeData(
        shape: NexM3E.chipShape,
        selectedColor: cs.secondaryContainer,
        backgroundColor: cs.surfaceContainerLow,
        padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceSm),
        labelStyle: text.labelLarge?.copyWith(color: cs.onSurface),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          shape: NexM3E.pillShape,
          padding: const EdgeInsets.symmetric(
            horizontal: AppTokens.spaceLg,
            vertical: AppTokens.spaceMd,
          ),
        ),
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: cs.onSurface,
        unselectedLabelColor: cs.onSurfaceVariant,
        indicatorSize: TabBarIndicatorSize.tab,
        dividerColor: Colors.transparent,
        indicator: NexM3E.tabIndicator(cs.secondaryContainer),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 72,
        indicatorColor: cs.secondaryContainer,
        indicatorShape: NexM3E.pillShape,
        labelTextStyle: navLabelStyle,
        iconTheme: navIconTheme,
      ),
      navigationRailTheme: NavigationRailThemeData(
        indicatorColor: cs.secondaryContainer,
        indicatorShape: NexM3E.pillShape,
        selectedIconTheme: IconThemeData(color: cs.onSecondaryContainer),
        unselectedIconTheme: IconThemeData(color: cs.onSurfaceVariant),
        selectedLabelTextStyle: text.labelMedium?.copyWith(
          color: cs.onSurface,
          fontWeight: FontWeight.w700,
        ),
        unselectedLabelTextStyle: text.labelMedium?.copyWith(
          color: cs.onSurfaceVariant,
          fontWeight: FontWeight.w500,
        ),
      ),
      sliderTheme: SliderThemeData(
        year2023: false,
        activeTrackColor: cs.primary,
        inactiveTrackColor: cs.surfaceContainerHighest,
        thumbColor: cs.primary,
        overlayColor: cs.primary.withValues(alpha: 0.12),
        trackHeight: 16,
        trackGap: 6,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: cs.primary,
        year2023: false,
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: cs.surfaceContainerHighest,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppTokens.spaceLg,
          vertical: AppTokens.spaceMd,
        ),
        hintStyle: text.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(NexM3E.radiusLarge),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(NexM3E.radiusLarge),
          borderSide: BorderSide(color: cs.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(NexM3E.radiusLarge),
          borderSide: BorderSide(color: cs.primary, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(NexM3E.radiusLarge),
          borderSide: BorderSide(color: cs.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(NexM3E.radiusLarge),
          borderSide: BorderSide(color: cs.error, width: 2),
        ),
      ),
      loadingIndicatorTheme: LoadingIndicatorThemeData(
        color: cs.primary,
        containerColor: cs.primaryContainer,
      ),
    );
  }

  /// M3E 字阶：更大字号、更重字重、更紧字距，让页面第一眼就有
  /// Expressive 的视觉张力（Focus 阅读 / 播放表面仍使用标准 M3 字阶）。
  static TextTheme _expressiveTextTheme(TextTheme base) {
    return base.copyWith(
      displayLarge: base.displayLarge?.copyWith(
        fontSize: 57,
        fontWeight: FontWeight.w800,
        height: 1.05,
        letterSpacing: -1.2,
      ),
      displayMedium: base.displayMedium?.copyWith(
        fontSize: 45,
        fontWeight: FontWeight.w800,
        height: 1.1,
        letterSpacing: -0.8,
      ),
      displaySmall: base.displaySmall?.copyWith(
        fontSize: 36,
        fontWeight: FontWeight.w800,
        height: 1.12,
        letterSpacing: -0.6,
      ),
      headlineLarge: base.headlineLarge?.copyWith(
        fontSize: 32,
        fontWeight: FontWeight.w800,
        height: 1.18,
        letterSpacing: -0.4,
      ),
      headlineMedium: base.headlineMedium?.copyWith(
        fontSize: 28,
        fontWeight: FontWeight.w800,
        height: 1.22,
        letterSpacing: -0.3,
      ),
      headlineSmall: base.headlineSmall?.copyWith(
        fontSize: 24,
        fontWeight: FontWeight.w800,
        height: 1.28,
        letterSpacing: -0.2,
      ),
      titleLarge: base.titleLarge?.copyWith(
        fontSize: 22,
        fontWeight: FontWeight.w700,
        height: 1.32,
        letterSpacing: -0.2,
      ),
      titleMedium: base.titleMedium?.copyWith(
        fontSize: 16,
        fontWeight: FontWeight.w700,
        height: 1.35,
      ),
      titleSmall: base.titleSmall?.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w700,
        height: 1.35,
      ),
      bodyLarge: base.bodyLarge?.copyWith(
        fontSize: 16,
        height: 1.5,
      ),
      bodyMedium: base.bodyMedium?.copyWith(
        fontSize: 14,
        height: 1.5,
      ),
      bodySmall: base.bodySmall?.copyWith(
        fontSize: 12,
        height: 1.45,
      ),
      labelLarge: base.labelLarge?.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w700,
        height: 1.35,
      ),
      labelMedium: base.labelMedium?.copyWith(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        height: 1.35,
      ),
      labelSmall: base.labelSmall?.copyWith(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        height: 1.35,
      ),
    );
  }

  static ThemeData _resolveStandard(ThemeData base) {
    final ColorScheme cs = base.colorScheme;
    return base.copyWith(
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: base.elevatedButtonTheme.style,
        variant: standardVariant,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: base.filledButtonTheme.style,
        variant: standardVariant,
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: base.outlinedButtonTheme.style,
        variant: standardVariant,
      ),
      textButtonTheme: TextButtonThemeData(
        style: base.textButtonTheme.style,
        variant: standardVariant,
      ),
      iconButtonTheme: IconButtonThemeData(
        style: base.iconButtonTheme.style,
        variant: standardVariant,
      ),
      floatingActionButtonTheme: base.floatingActionButtonTheme.copyWith(
        variant: standardVariant,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        clipBehavior: Clip.antiAlias,
        color: AppTheme.cardContainer(cs),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        ),
      ),
      dialogTheme: DialogThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        elevation: 0,
        modalElevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppTokens.radiusLg),
          ),
        ),
        clipBehavior: Clip.antiAlias,
      ),
      popupMenuTheme: const PopupMenuThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(AppTokens.radiusMd)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        ),
        backgroundColor: cs.inverseSurface,
        contentTextStyle: TextStyle(color: cs.onInverseSurface),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusFull),
        ),
        padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceSm),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTokens.radiusFull),
          ),
        ),
      ),
      tabBarTheme: const TabBarThemeData(),
      navigationBarTheme: const NavigationBarThemeData(),
      navigationRailTheme: const NavigationRailThemeData(),
      sliderTheme: const SliderThemeData(year2023: true),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: cs.primary,
        year2023: true,
      ),
      inputDecorationTheme: const InputDecorationThemeData(),
      loadingIndicatorTheme: const LoadingIndicatorThemeData(),
    );
  }
}
