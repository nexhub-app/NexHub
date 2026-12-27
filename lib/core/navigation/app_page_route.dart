import 'package:material_ui/material_ui.dart';

import '../widgets/app_backdrop.dart';

/// 应用统一页面路由。
///
/// 不覆盖转场时长与动画，交由 Flutter 按当前平台取系统默认：
/// Android 预测性返回 / Zoom，iOS / macOS Cupertino 侧滑，桌面与鸿蒙 Zoom。
/// 仅保留 [MaterialPageRoute] 的默认参数，作为全局页面跳转的统一入口，
/// 便于后续在单点调整路由行为。
///
/// 默认给页面套一层 [AppBackdrop] 并把该页 Scaffold 默认底色设为透明，
/// 让背景图 / 氛围底在设置子页等推入页面同样生效；目标页实现
/// [FocusSurfacePage] 时自动跳过（沉浸页自带不透明表面）。
///
/// 仅作用于**页面路由**（[Navigator.push] 的匿名路由）。对话框走 [DialogRoute]、
/// 底部抽屉走 [ModalBottomSheetRoute]，二者各自保留动画，不受此影响。
class AppPageRoute<T> extends MaterialPageRoute<T> {
  AppPageRoute({
    required WidgetBuilder builder,
    bool withBackdrop = true,
    super.settings,
    super.maintainState = true,
    super.fullscreenDialog = false,
    super.allowSnapshotting = true,
  }) : super(
          builder: withBackdrop ? appBackdropRouteBuilder(builder) : builder,
        );
}
