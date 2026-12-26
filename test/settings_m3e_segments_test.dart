/// 设置分组 M3E 分段表面回归测试。
///
/// 锁死用户可见的三个细节：
/// 1. 组内每项是独立分段表面，相邻项之间透出 3px 水平细缝；
/// 2. 只有首项上外角、末项下外角使用 22 的大圆角；
/// 3. 中段相邻内侧角保持 2px 的极小圆角，形成细条分段感。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/theme/nex_m3e.dart';
import 'package:nexhub/core/theme/nex_surface_scope.dart';
import 'package:nexhub/features/settings/presentation/widgets/nex_settings_motion.dart';
import 'package:nexhub/features/settings/presentation/widgets/settings_widgets.dart';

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

  testWidgets('设置弹窗使用 M3E 弹簧揭示与弹层弹簧样式', (WidgetTester tester) async {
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
    expect(sheetStyle?.curve, NexM3E.spring);
    expect(sheetStyle?.duration, const Duration(milliseconds: 420));

    await tester.tap(find.text('打开设置弹窗'));
    await tester.pump();
    expect(find.byType(NexM3ESpringReveal), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('设置弹窗'), findsOneWidget);
  });
}
