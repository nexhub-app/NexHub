/// 页面内容限宽容器：宽屏居中限宽，窄屏（宽 < [maxWidth]）自动占满。
///
/// 用于源管理页/在线列表等「列表不需要吃满窗口宽」的页面，防止宽屏/
/// 平板横向拉得过长。Align 顶对齐：限宽只收水平，垂直保持撑满父级。
library;

import 'package:material_ui/material_ui.dart';

class AppNarrowContent extends StatelessWidget {
  /// 内容最大宽度（逻辑像素）。
  final double maxWidth;
  final Widget child;

  const AppNarrowContent({
    super.key,
    this.maxWidth = 720,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}
