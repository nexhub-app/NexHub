/// 设置分组 M3E 分段表面回归测试。
///
/// 锁死用户可见的三个细节：
/// 1. 组内每项是独立分段表面，相邻项之间透出 3px 水平细缝；
/// 2. 只有首项上外角、末项下外角使用 22 的大圆角；
/// 3. 中段相邻内侧角保持 2px 的极小圆角，形成细条分段感。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/comic/models/motion_effect_settings.dart';
import 'package:nexhub/core/theme/app_tokens.dart';
import 'package:nexhub/core/theme/nex_m3e.dart';
import 'package:nexhub/core/theme/nex_surface_scope.dart';
import 'package:nexhub/core/widgets/app_animations.dart';
import 'package:nexhub/features/settings/presentation/widgets/motion_effects_adjustments.dart';
import 'package:nexhub/features/settings/presentation/widgets/nex_settings_motion.dart';
import 'package:nexhub/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:nexhub/generated/app_localizations.dart';

Widget _host(Widget child) => MaterialApp(
      home: NexSurfaceScope.expressive(
        child: Scaffold(
          body: SingleChildScrollView(child: child),
        ),
      ),
    );

void main() {
  testWidgets('设置分组为首尾大外角、中段极小内角的 3px 分段列表', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        const SettingsGroup(
          children: <Widget>[
            SettingsTile(title: '第一项', icon: Icons.wifi_rounded),
            SettingsTile(title: '第二项', icon: Icons.lock_rounded),
            SettingsTile(title: '第三项', icon: Icons.storage_rounded),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    const Radius outer = Radius.circular(NexM3E.settingsSegmentOuterRadius);
    const Radius inner = Radius.circular(NexM3E.settingsSegmentInnerRadius);

    for (var i = 0; i < 3; i++) {
      final Finder segment =
          find.byKey(ValueKey<String>('settings-segment-$i'));
      expect(segment, findsOneWidget);
      final Material material = tester.widget<Material>(
        find.descendant(of: segment, matching: find.byType(Material)).first,
      );
      final BorderRadius radius = (material.shape! as RoundedRectangleBorder)
          .borderRadius as BorderRadius;
      expect(radius.topLeft, i == 0 ? outer : inner);
      expect(radius.topRight, i == 0 ? outer : inner);
      expect(radius.bottomLeft, i == 2 ? outer : inner);
      expect(radius.bottomRight, i == 2 ? outer : inner);
    }

    final Rect first = tester.getRect(
      find.byKey(const ValueKey<String>('settings-segment-0')),
    );
    final Rect second = tester.getRect(
      find.byKey(const ValueKey<String>('settings-segment-1')),
    );
    final Rect third = tester.getRect(
      find.byKey(const ValueKey<String>('settings-segment-2')),
    );
    expect(second.top - first.bottom, closeTo(NexM3E.settingsSegmentGap, 0.01));
    expect(third.top - second.bottom, closeTo(NexM3E.settingsSegmentGap, 0.01));
  });

  testWidgets('设置卡片分段并支持弹簧折叠/展开', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        const SettingsCard(
          title: '外观',
          description: '主题与字体',
          children: <Widget>[
            SettingsTile(title: '主题', icon: Icons.palette_rounded),
            SettingsTile(title: '字体', icon: Icons.text_fields_rounded),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    const ValueKey<String> headerKey = ValueKey<String>('settings-card-header');
    const ValueKey<String> firstKey =
        ValueKey<String>('settings-card-segment-0');
    const ValueKey<String> secondKey =
        ValueKey<String>('settings-card-segment-1');
    expect(find.byKey(headerKey), findsOneWidget);
    expect(find.byKey(firstKey), findsOneWidget);
    expect(find.byKey(secondKey), findsOneWidget);

    final Rect header = tester.getRect(find.byKey(headerKey));
    final Rect first = tester.getRect(find.byKey(firstKey));
    final Rect second = tester.getRect(find.byKey(secondKey));
    expect(first.top - header.bottom, closeTo(NexM3E.settingsSegmentGap, 0.01));
    expect(second.top - first.bottom, closeTo(NexM3E.settingsSegmentGap, 0.01));

    await tester.tap(find.byKey(headerKey));
    await tester.pumpAndSettle();
    expect(find.byKey(firstKey), findsNothing);
    expect(find.byKey(secondKey), findsNothing);

    await tester.tap(find.byKey(headerKey));
    await tester.pumpAndSettle();
    expect(find.byKey(firstKey), findsOneWidget);
    expect(find.byKey(secondKey), findsOneWidget);
  });

  testWidgets('设置弹窗使用 M3E 弹簧揭示与弹层减速路由样式', (WidgetTester tester) async {
    AnimationStyle? sheetStyle;
    await tester.pumpWidget(
      _host(
        Builder(
          builder: (BuildContext context) {
            sheetStyle = nexM3ESettingsSheetStyle(context);
            return TextButton(
              onPressed: () => showNexSettingsDialog<void>(
                context: context,
                builder: (_) => const AlertDialog(
                  content: Text('设置弹窗'),
                ),
              ),
              child: const Text('打开设置弹窗'),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 路由位移曲线必须单调（0..1），避免 BottomSheet 整体回弹跳跃；
    // 弹簧感由弹窗内容自身的小尺度揭示动画负责。
    expect(sheetStyle?.curve, NexM3E.emphasizedDecelerate);
    expect(sheetStyle?.duration, const Duration(milliseconds: 420));

    await tester.tap(find.text('打开设置弹窗'));
    await tester.pump();
    expect(find.byType(NexM3ESpringReveal), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('设置弹窗'), findsOneWidget);
  });

  testWidgets('卡片内的分段/芯片控件自动平铺，不再生成卡中卡', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        SettingsCard(
          title: '阅读',
          children: <Widget>[
            SettingsChoiceChips<String>(
              title: '翻页模式',
              selected: 'horizontal',
              onSelected: (_) {},
              options: const <SettingsChoiceChipData<String>>[
                SettingsChoiceChipData<String>(
                  value: 'horizontal',
                  label: '横向',
                ),
                SettingsChoiceChipData<String>(value: 'vertical', label: '纵向'),
              ],
            ),
            SettingsSegmentedTile<String>(
              title: '阅读方向',
              selected: const <String>{'ltr'},
              onSelectionChanged: (_) {},
              segments: const <ButtonSegment<String>>[
                ButtonSegment<String>(value: 'ltr', label: Text('从左到右')),
                ButtonSegment<String>(value: 'rtl', label: Text('从右到左')),
              ],
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SettingsCard), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('settings-card-header')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('settings-card-segment-0')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('settings-card-segment-1')),
        findsOneWidget);
    expect(find.text('翻页模式'), findsOneWidget);
    expect(find.text('阅读方向'), findsOneWidget);
  });

  testWidgets('动态效果复合面板摊平进外层卡片并保持分段顺序', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const <Locale>[Locale('zh'), Locale('en')],
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: NexSurfaceScope.expressive(
          child: Builder(
            builder: (BuildContext context) => Scaffold(
              body: SingleChildScrollView(
                child: SettingsCard(
                  title: '动态效果',
                  leading: Icons.animation_rounded,
                  children: MotionEffectsAdjustments.buildItems(
                    context,
                    settings: const MotionEffectSettings(enabled: true),
                    onChanged: (_) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SettingsCard), findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('motion.enabled')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('motion.devStageBanner')),
        findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('motion.group.ambient')),
      findsOneWidget,
    );

    Rect rectOf(String key) =>
        tester.getRect(find.byKey(ValueKey<String>(key)));
    final Rect header = rectOf('settings-card-header');
    final Rect first = rectOf('settings-card-segment-0');
    final Rect second = rectOf('settings-card-segment-1');
    final Rect third = rectOf('settings-card-segment-2');
    expect(first.top - header.bottom, closeTo(NexM3E.settingsSegmentGap, 0.01));
    expect(second.top - first.bottom, closeTo(NexM3E.settingsSegmentGap, 0.01));
    expect(third.top - second.bottom, closeTo(NexM3E.settingsSegmentGap, 0.01));
    // 主开关 → 开发阶段警示 → 互动开关：顺序与旧面板一致。
    expect(first.top, lessThan(second.top));
    expect(second.top, lessThan(third.top));
  });

  testWidgets('条件展开区即时自上而下显隐、左对齐，开关项无弹出动画', (WidgetTester tester) async {
    bool enabled = false;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return SettingsCard(
              title: '自动连播',
              children: <Widget>[
                const SettingsTile(
                  key: ValueKey<String>('order.before'),
                  title: '前置项',
                ),
                SettingsSwitchTile(
                  key: const ValueKey<String>('order.toggle'),
                  title: '显示更多',
                  value: enabled,
                  onChanged: (bool value) {
                    setState(() => enabled = value);
                  },
                ),
                SettingsExpand(
                  visible: enabled,
                  child: const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SizedBox(
                        key: ValueKey<String>('order.dependent'),
                        width: 120,
                        child: Text('依赖项'),
                      ),
                    ],
                  ),
                ),
                const SettingsTile(
                  key: ValueKey<String>('order.after'),
                  title: '后置项',
                ),
              ],
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 开关项不再包 AppValuePulse，点击时不会整体弹跳。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('order.toggle')),
        matching: find.byType(SwitchListTile),
      ),
      findsOneWidget,
    );
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey<String>('order.toggle')),
        matching: find.byType(AppValuePulse),
      ),
      findsNothing,
    );

    // 收起时依赖项不占位，后置项紧接控制项；段数在展开前后保持稳定。
    expect(find.byKey(const ValueKey<String>('order.dependent')), findsNothing);
    final Rect before0 =
        tester.getRect(find.byKey(const ValueKey<String>('order.before')));
    final Rect toggle0 =
        tester.getRect(find.byKey(const ValueKey<String>('order.toggle')));
    final Rect afterCollapsed =
        tester.getRect(find.byKey(const ValueKey<String>('order.after')));
    expect(toggle0.top, greaterThan(before0.top));
    expect(afterCollapsed.top, greaterThan(toggle0.top));
    expect(
      find.byKey(const ValueKey<String>('settings-card-segment-2')),
      findsOneWidget,
    );

    // 打开：依赖项按源码顺序即时出现在控制项与后置项之间，且左对齐。
    await tester.tap(find.byKey(const ValueKey<String>('order.toggle')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('order.dependent')),
      findsOneWidget,
    );
    final Rect toggle1 =
        tester.getRect(find.byKey(const ValueKey<String>('order.toggle')));
    final Rect dependent =
        tester.getRect(find.byKey(const ValueKey<String>('order.dependent')));
    final Rect afterExpanded =
        tester.getRect(find.byKey(const ValueKey<String>('order.after')));
    final Rect card = tester.getRect(find.byType(SettingsCard));
    expect(dependent.top, greaterThanOrEqualTo(toggle1.bottom - 0.5));
    expect(afterExpanded.top, greaterThan(dependent.bottom - 0.5));
    // 窄内容也必须贴左侧内容边距，不能因松约束缩到中间。
    expect(dependent.left, closeTo(card.left + AppTokens.spaceLg, 0.5));
    expect(
      find.byKey(const ValueKey<String>('settings-card-segment-2')),
      findsOneWidget,
    );

    // 关闭：即时移除并回到初始位置，不残留高度或动画。
    await tester.tap(find.byKey(const ValueKey<String>('order.toggle')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('order.dependent')),
      findsNothing,
    );
    expect(
      tester.getRect(find.byKey(const ValueKey<String>('order.after'))).top,
      closeTo(afterCollapsed.top, 0.5),
    );
  });
}
