// P4 自定义背景图：私有副本管理、AppBackdrop 渲染与回退、取色联动与优先级。
//
// 覆盖 docs/UI_EVOLUTION_ROADMAP.md P4-1 ~ P4-4 的验收点：
// - 选图复制进应用私有目录，旧副本自动清理，损坏文件拒绝导入；
// - 默认不设背景图时渲染纯色底（跟随莫奈取色）；流动模式保留氛围底；
// - 开启背景图后只在非 Focus 区域渲染；
// - Focus 子树不出现背景图；图片缺失 / 损坏回退纯色；
// - 压暗 / 模糊参数生效；取色开关默认关闭，开启后按图片指纹提取并缓存；
// - 优先级：玄色 > 背景图 seed > 系统莫奈 > 用户自定义 seed；关闭开关回退原 seed。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/comic/models/reader_preferences.dart';
import 'package:nexhub/core/settings/background_image_store.dart';
import 'package:nexhub/core/settings/general_settings.dart';
import 'package:nexhub/core/theme/app_theme.dart';
import 'package:nexhub/core/theme/background_seed_controller.dart';
import 'package:nexhub/core/theme/nex_surface_scope.dart';
import 'package:nexhub/core/theme/theme_controller.dart';
import 'package:nexhub/core/widgets/app_backdrop.dart';
import 'package:nexhub/core/widgets/nex_ambient_background.dart';
import 'package:path/path.dart' as p;

/// 1×1 透明 PNG（合法可解码图片）。
final Uint8List _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

Directory _tempDir() =>
    Directory.systemTemp.createTempSync('nexhub_p4_backdrop_test_');

File _writePng(Directory dir, String name) {
  final File f = File(p.join(dir.path, name));
  f.writeAsBytesSync(_pngBytes);
  return f;
}

Future<GeneralSettingsStore> _store({
  NexBackgroundMode mode = NexBackgroundMode.solid,
  String? path,
  double dim = kBackgroundDimDefault,
  double blur = kBackgroundBlurDefault,
  bool seedEnabled = false,
}) async {
  final GeneralSettingsStore store = GeneralSettingsStore(
    backend: InMemoryBackend(),
    backgroundImageReadable: (String? value) =>
        value != null && File(value).existsSync(),
  );
  await store.load();
  await store.save(store.settings.copyWith(
    backgroundMode: mode,
    backgroundImagePath: path,
    backgroundDim: dim,
    backgroundBlur: blur,
    backgroundSeedEnabled: seedEnabled,
  ));
  return store;
}

Widget _host(Widget child, {NexSurfaceStyle style = NexSurfaceStyle.expressive}) {
  final Widget scoped = style == NexSurfaceStyle.focus
      ? NexSurfaceScope.focus(child: child)
      : NexSurfaceScope.expressive(child: child);
  return MaterialApp(
    theme: ThemeData(useMaterial3: true),
    home: Scaffold(body: scoped),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BackgroundImageStore', () {
    late Directory tmp;
    late Directory support;

    setUp(() {
      tmp = _tempDir();
      support = Directory(p.join(tmp.path, 'support'))..createSync();
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    BackgroundImageStore store() =>
        BackgroundImageStore(supportDirProvider: () async => support);

    test('导入合法图片：复制进受管目录，返回副本路径', () async {
      final File src = _writePng(tmp, 'source.png');
      final String? copied = await store().importFrom(src.path);
      expect(copied, isNotNull);
      expect(await store().isManaged(copied), isTrue);
      expect(p.dirname(copied!), p.join(support.path, BackgroundImageStore.dirName));
      expect(File(copied).existsSync(), isTrue);
      // 删掉源文件后副本仍可用。
      src.deleteSync();
      expect(File(copied).existsSync(), isTrue);
    });

    test('损坏 / 非图片文件拒绝导入', () async {
      final File bad = File(p.join(tmp.path, 'bad.png'))
        ..writeAsStringSync('not an image');
      expect(await store().importFrom(bad.path), isNull);
      expect(await store().importFrom(p.join(tmp.path, 'missing.png')), isNull);
      final Directory managed = Directory(
          p.join(support.path, BackgroundImageStore.dirName));
      expect(managed.existsSync() && managed.listSync().isNotEmpty, isFalse);
    });

    test('再次导入会清理旧副本；清除只删受管文件', () async {
      final File a = _writePng(tmp, 'a.png');
      final File b = _writePng(tmp, 'b.png');
      final File external = _writePng(tmp, 'external.png');
      final BackgroundImageStore imageStore = store();
      final String first = (await imageStore.importFrom(a.path))!;
      // 毫秒级时间戳可能相同：稍等确保新文件名不同。
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final String second = (await imageStore.importFrom(b.path))!;
      expect(second, isNot(first));
      expect(File(first).existsSync(), isFalse);
      expect(File(second).existsSync(), isTrue);

      // 受管副本可清除；外部源文件不动。
      await imageStore.deleteIfManaged(second);
      expect(File(second).existsSync(), isFalse);
      await imageStore.deleteIfManaged(external.path);
      expect(external.existsSync(), isTrue);
    });
  });

  group('AppBackdrop', () {
    late Directory tmp;

    setUp(() => tmp = _tempDir());
    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    testWidgets('默认：未设置背景图时渲染纯色底（无氛围光晕/图片）', (tester) async {
      final GeneralSettingsStore store = await _store();
      await tester.pumpWidget(
        _host(AppBackdrop(store: store, child: const SizedBox.expand())),
      );
      expect(find.byType(NexAmbientBackground), findsNothing);
      expect(find.byType(Image), findsNothing);
      final ColorScheme cs =
          Theme.of(tester.element(find.byType(AppBackdrop))).colorScheme;
      final ColoredBox box = tester.widget<ColoredBox>(
        find
            .descendant(
              of: find.byType(AppBackdrop),
              matching: find.byType(ColoredBox),
            )
            .first,
      );
      expect(box.color, nexSolidBackgroundColor(cs));
    });

    testWidgets('流动模式：渲染流动氛围底，不渲染图片', (tester) async {
      final GeneralSettingsStore store =
          await _store(mode: NexBackgroundMode.flow);
      await tester.pumpWidget(
        _host(AppBackdrop(store: store, child: const SizedBox.expand())),
      );
      expect(find.byType(NexAmbientBackground), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('开启背景图：非 Focus 渲染图片 + 压暗 + 模糊参数', (tester) async {
      final File img = _writePng(tmp, 'bg.png');
      final GeneralSettingsStore store = await _store(
        mode: NexBackgroundMode.image,
        path: img.path,
        dim: 0.5,
        blur: 12,
      );
      await tester.pumpWidget(
        _host(AppBackdrop(store: store, child: const SizedBox.expand())),
      );
      expect(find.byType(NexAmbientBackground), findsNothing);
      expect(find.byType(Image), findsOneWidget);
      expect(find.byType(ImageFiltered), findsOneWidget);

      // 压暗蒙版与 surface 同源、透明度为设定值。
      final ColorScheme cs = Theme.of(tester.element(find.byType(AppBackdrop))).colorScheme;
      final Iterable<ColoredBox> boxes = tester
          .widgetList<ColoredBox>(find.descendant(
            of: find.byType(AppBackdrop),
            matching: find.byType(ColoredBox),
          ));
      expect(
        boxes.any((ColoredBox b) =>
            b.color == cs.surface.withValues(alpha: 0.5)),
        isTrue,
      );

      // 关闭模糊：不再挂 ImageFiltered；调低压暗即时生效。
      await store.setBackgroundBlur(0);
      await store.setBackgroundDim(0.2);
      await tester.pump();
      expect(find.byType(ImageFiltered), findsNothing);

      // 切回纯色：回到纯色底，不再有图片或氛围光晕。
      await store.setBackgroundMode(NexBackgroundMode.solid);
      await tester.pump();
      expect(find.byType(NexAmbientBackground), findsNothing);
      expect(find.byType(Image), findsNothing);

      // 切到流动：氛围底回归。
      await store.setBackgroundMode(NexBackgroundMode.flow);
      await tester.pump();
      expect(find.byType(NexAmbientBackground), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('Focus 子树不渲染背景图（用不透明表面覆盖）', (tester) async {
      final File img = _writePng(tmp, 'bg.png');
      final GeneralSettingsStore store = await _store(
        mode: NexBackgroundMode.image,
        path: img.path,
      );
      await tester.pumpWidget(
        _host(
          AppBackdrop(store: store, child: const SizedBox.expand()),
          style: NexSurfaceStyle.focus,
        ),
      );
      expect(find.byType(Image), findsNothing);
      expect(find.byType(NexAmbientBackground), findsNothing);
      final ColorScheme cs = Theme.of(tester.element(find.byType(AppBackdrop))).colorScheme;
      final ColoredBox box = tester.widget<ColoredBox>(
        find.descendant(
          of: find.byType(AppBackdrop),
          matching: find.byType(ColoredBox),
        ).first,
      );
      expect(box.color, cs.surface);
      expect(box.color.a, 1.0);
    });

    testWidgets('图片文件丢失：不抛异常，回退纯色', (tester) async {
      final GeneralSettingsStore store = await _store(
        mode: NexBackgroundMode.image,
        path: p.join(tmp.path, 'gone.png'),
      );
      await tester.pumpWidget(
        _host(AppBackdrop(store: store, child: const SizedBox.expand())),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      // 背景层仍在，但解码失败时 errorBuilder 返回空，只剩 surface 纯色。
      expect(find.byType(Image), findsOneWidget);
    });
  });

  group('nexSolidBackgroundColor 纯色底取色', () {
    test('由 surface 与 primaryContainer 混合派生，随莫奈主题色变化', () {
      final ColorScheme a =
          ColorScheme.fromSeed(seedColor: const Color(0xFF0EA5E9));
      final ColorScheme b =
          ColorScheme.fromSeed(seedColor: const Color(0xFFB35C44));
      expect(
        nexSolidBackgroundColor(a),
        Color.lerp(a.surface, a.primaryContainer, 0.10),
      );
      expect(
        nexSolidBackgroundColor(a),
        isNot(nexSolidBackgroundColor(b)),
      );
    });
  });

  group('BackgroundSeedController 取色联动', () {
    late Directory tmp;

    setUp(() => tmp = _tempDir());
    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('开启取色 → 注入 seed；关闭 → 回到原自定义 seed', () async {
      final File img = _writePng(tmp, 'bg.png');
      final GeneralSettingsStore store = await _store(
        mode: NexBackgroundMode.image,
        path: img.path,
        seedEnabled: false,
      );
      final ThemeController theme = ThemeController(
        seed: const Color(0xFFB35C44),
        useMonet: false,
        backend: InMemoryBackend(),
      );
      const Color extracted = Color(0xFF00897B);
      int calls = 0;
      final BackgroundSeedController controller = BackgroundSeedController(
        theme: theme,
        store: store,
        extractor: (String path) async {
          calls++;
          return extracted;
        },
      )..attach();
      await Future<void>.delayed(Duration.zero);
      // 默认关闭：不取色、不改变主题。
      expect(calls, 0);
      expect(theme.backgroundSeed, isNull);

      await store.setBackgroundSeedEnabled(true);
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      expect(theme.backgroundSeed, extracted);
      expect(theme.seed, const Color(0xFFB35C44)); // 自定义 seed 未被覆盖
      expect(
        theme.lightTheme().colorScheme.primary,
        AppTheme.light(
          seed: extracted,
          variant: theme.paletteStyle.variant,
        ).colorScheme.primary,
      );

      // 同一图片重复刷新：命中缓存，不重复解码。
      await controller.refresh();
      expect(calls, 1);

      // 关闭开关：清除背景 seed，回到原自定义 seed。
      await store.setBackgroundSeedEnabled(false);
      await Future<void>.delayed(Duration.zero);
      expect(theme.backgroundSeed, isNull);
      expect(
        theme.lightTheme().colorScheme.primary,
        AppTheme.light(
          seed: const Color(0xFFB35C44),
          variant: theme.paletteStyle.variant,
        ).colorScheme.primary,
      );
      controller.dispose();
    });

    test('背景图 seed 优先于系统莫奈（浅 / 深色与系统 scheme 均不覆盖）', () async {
      final File img = _writePng(tmp, 'bg.png');
      final GeneralSettingsStore store = await _store(
        mode: NexBackgroundMode.image,
        path: img.path,
        seedEnabled: true,
      );
      final ThemeController theme = ThemeController(
        useMonet: true,
        backend: InMemoryBackend(),
      );
      const Color extracted = Color(0xFF00897B);
      const Color dynamicSeed = Color(0xFF6750A4);
      theme.setSystemDynamicSeed(dynamicSeed);
      final ColorScheme systemScheme = ColorScheme.fromSeed(
        seedColor: dynamicSeed,
      );
      final BackgroundSeedController controller = BackgroundSeedController(
        theme: theme,
        store: store,
        extractor: (String path) async => extracted,
      )..attach();
      await Future<void>.delayed(Duration.zero);
      expect(theme.backgroundSeed, extracted);
      // 背景图取色兼容莫奈风格：按所选调色板风格从背景图 seed 重建配色。
      expect(
        theme.lightTheme(systemScheme).colorScheme.primary,
        AppTheme.light(
          seed: extracted,
          variant: theme.paletteStyle.variant,
        ).colorScheme.primary,
      );
      expect(
        theme.darkTheme(systemScheme).colorScheme.primary,
        AppTheme.dark(
          seed: extracted,
          variant: theme.paletteStyle.variant,
        ).colorScheme.primary,
      );
      controller.dispose();
    });

    test('图片指纹变化才重算；取色失败 / 文件缺失清空 seed', () async {
      final File img = _writePng(tmp, 'bg.png');
      final GeneralSettingsStore store = await _store(
        mode: NexBackgroundMode.image,
        path: img.path,
        seedEnabled: true,
      );
      final ThemeController theme =
          ThemeController(useMonet: false, backend: InMemoryBackend());
      String fingerprint = 'v1';
      int calls = 0;
      final BackgroundSeedController controller = BackgroundSeedController(
        theme: theme,
        store: store,
        fingerprint: (String path) => fingerprint,
        extractor: (String path) async {
          calls++;
          return const Color(0xFF00897B);
        },
      )..attach();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);

      fingerprint = 'v2';
      await controller.refresh();
      expect(calls, 2);

      // 指纹为空（文件缺失）：清除背景 seed。
      fingerprint = '';
      final BackgroundSeedController missing = BackgroundSeedController(
        theme: theme,
        store: store,
        fingerprint: (String path) => null,
        extractor: (String path) async => const Color(0xFF00897B),
      );
      await missing.refresh();
      expect(theme.backgroundSeed, isNull);
      controller.dispose();
    });
  });
}
