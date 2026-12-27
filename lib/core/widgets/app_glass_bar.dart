/// 玻璃栏位基础件 —— 桌面侧栏 / 移动端底栏共用的高斯模糊半透明容器。
///
/// 原理：BackdropFilter 会模糊「栏位身后已绘制的像素」。布局保持常规
/// （内容不穿栏），栏位身后是主框架铺的 `NexAmbientBackground` 流动氛围底色
/// （带轻微明暗与主题色变化），模糊后即呈现柔和的毛玻璃质感。
///
/// P3 起本组件只是 [AppChrome] 的语义别名：档位解析（surface / glass /
/// liquidGlass）、Focus 隔离、系统降低透明度与低性能降级统一在
/// `app_chrome.dart` 完成，这里不再自己读设置或手写 `BackdropFilter`。
library;

import 'package:material_ui/material_ui.dart';

import '../settings/general_settings.dart';
import 'app_chrome.dart';

/// 高斯模糊玻璃栏容器。
///
/// [border] 用于在栏位边缘画发丝线（底栏画顶边、侧栏画侧边），
/// 替代原实色栏的 elevation 阴影——半透明栏位上投影会显得脏。
/// 默认档位 `surface`：实色表面无模糊；用户显式开启 `glass` 后才启用模糊。
class AppGlassBar extends StatelessWidget {
  const AppGlassBar({
    super.key,
    required this.child,
    this.border,
    this.store,
  });

  final Widget child;
  final Border? border;

  /// 设置存储（测试注入；默认全局单例）。
  final GeneralSettingsStore? store;

  @override
  Widget build(BuildContext context) {
    return AppChrome(border: border, store: store, child: child);
  }
}

/// 玻璃底栏（移动端）的内容避让量。
///
/// 外层 Scaffold `extendBody` 会把底栏高度注入 body 的 MediaQuery：
/// 文字列表页用 [glassBarInset] 拼进显式 padding，收尾条目可完整滚出
/// 底栏遮挡区；封面网格页用 [glassBarBottomInset] 仅做底部避让，
/// 让封面在滚动中从玻璃底栏后穿透。
///
/// 注意：[AppBar] / [Scaffold] 会**原生**消费注入的 MediaQuery padding，
/// 页面里不要再手动给 AppBar 包一层避让，否则双重偏移。
/// （桌面端当前无任何注入，left 恒为 0，侧栏保持原版实色并排布局。）
extension GlassBarInset on BuildContext {
  /// 应叠加到滚动容器 padding 上的额外避让量（左侧 + 顶部 + 底部）。
  ///
  /// 顶栏采用 `extendBodyBehindAppBar` 时，body 的 MediaQuery 顶部会注入
  /// 顶栏高度：列表首项起始在顶栏下方，向上滚动时内容从顶栏玻璃后穿透。
  EdgeInsets get glassBarInset {
    final EdgeInsets padding = MediaQuery.paddingOf(this);
    return EdgeInsets.only(
      left: padding.left,
      top: padding.top,
      bottom: padding.bottom,
    );
  }

  /// 仅底部避让量（封面网格页：内容刻意滑到侧栏后面，只保证移动端
  /// 收尾条目能滚出底栏遮挡区）。
  double get glassBarBottomInset => MediaQuery.paddingOf(this).bottom;

  /// 推入的二级路由页主列表的标准四边 padding：
  /// [all] 为设计留白，顶部叠加顶栏高度（内容从顶栏后滚过时的初始避让），
  /// 底部叠加系统导航条高度。若调用处已经在 `extendBodyBehindAppBar` 的
  /// body 内（MediaQuery 顶部已注入顶栏高度），不会重复叠加。
  EdgeInsets pageInset(double all) {
    final EdgeInsets padding = MediaQuery.paddingOf(this);
    final double barHeight =
        Theme.of(this).appBarTheme.toolbarHeight ?? kToolbarHeight;
    final double topInset = padding.top >= barHeight
        ? padding.top
        : padding.top + barHeight;
    return EdgeInsets.fromLTRB(
      all,
      all + topInset,
      all,
      all + padding.bottom,
    );
  }

  /// 未启用顶栏穿透的普通页面主列表留白（顶部仅 [all]，不叠加顶栏高度）。
  EdgeInsets contentPageInset(double all) {
    final EdgeInsets padding = MediaQuery.paddingOf(this);
    return EdgeInsets.fromLTRB(all, all, all, all + padding.bottom);
  }
}
