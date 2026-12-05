/// 源年龄分级色点（general=中性灰 / teen=琥珀 / mature=红）。
///
/// 在线列表在源名称前用该色点表达分级（替代早前的文字徽章）；源管理列表
/// 复用同一组件与同一套颜色映射，保证两处视觉与无障碍语义一致。
library;

import 'package:material_ui/material_ui.dart';

import '../models/plugin_config.dart';

class SourceAgeDot extends StatelessWidget {
  const SourceAgeDot({
    super.key,
    required this.rating,
    required this.label,
    this.size = 8,
  });

  /// 年龄分级（调用方保证非空，未声明分级的源不显示色点）。
  final SourceAgeRating rating;

  /// 无障碍语义标签（来自 l10n 的分级文案）。
  final String label;

  /// 圆点直径，默认 8（与在线列表一致）。
  final double size;

  /// 分级 → 颜色映射：全年龄取中性描边色，青少年取 tertiary，成人取 error。
  static Color colorOf(SourceAgeRating rating, ColorScheme scheme) =>
      switch (rating) {
        SourceAgeRating.general => scheme.outline,
        SourceAgeRating.teen => scheme.tertiary,
        SourceAgeRating.mature => scheme.error,
      };

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: label,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: colorOf(rating, Theme.of(context).colorScheme),
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}
