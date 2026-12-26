import 'package:material_ui/material_ui.dart';

import 'app_tokens.dart';

/// Material 3 Expressive 视觉令牌。
///
/// 全站进入 M3E 表面后，卡片 / 对话框 / 弹层使用大圆角（28），
/// 浮层菜单与提示条使用中等圆角（16），按钮、芯片、分段与页签使用药丸形。
/// 形状只在 expressive 表面生效；Focus 与 reduceMotion 保持静态 M3E 外形，
/// 但由各组件关闭形变动效。
abstract final class NexM3E {
  const NexM3E._();

  /// 大圆角：卡片、对话框、底部弹层。
  static const double radiusExtraLarge = 28;

  /// 中等圆角：菜单、提示条、输入框。
  static const double radiusLarge = 16;

  /// 药丸半径。
  static const double radiusFull = AppTokens.radiusFull;

  static const RoundedRectangleBorder cardShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(radiusExtraLarge)),
  );

  static const RoundedRectangleBorder dialogShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(radiusExtraLarge)),
  );

  static const RoundedRectangleBorder sheetShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(
      top: Radius.circular(radiusExtraLarge),
    ),
  );

  static const RoundedRectangleBorder menuShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(radiusLarge)),
  );

  static const RoundedRectangleBorder snackBarShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(radiusLarge)),
  );

  static const RoundedRectangleBorder inputShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(radiusLarge)),
  );

  static const StadiumBorder pillShape = StadiumBorder();

  /// 芯片使用标准药丸形（胶囊）。
  ///
  /// 之前使用 `MaterialShapeBorder(shape: MaterialShapes.square, squash: 1)`：
  /// 该形状把正方形的圆角按控件宽高比横向拉伸，芯片一宽圆角就变成椭圆，
  /// 视觉上成为「椭球」。改用 [StadiumBorder] 保证两端始终是正半圆。
  static const OutlinedBorder chipShape = StadiumBorder();

  /// M3E 页签指示器：选中胶囊。
  static BoxDecoration tabIndicator(Color color) => BoxDecoration(
        color: color,
        borderRadius: const BorderRadius.all(Radius.circular(radiusFull)),
      );

  /// M3E 强动效曲线（无回弹的标准 emphasized）。用于大型形状过渡。
  static const Curve emphasized = Cubic(0.2, 0.0, 0.0, 1.0);

  /// M3E 空间弹簧曲线（带轻微回弹）。用于分段 / 导航指示器滑动。
  static const Curve spring = Cubic(0.34, 1.56, 0.64, 1.0);
}
