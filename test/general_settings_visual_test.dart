// P1 外观外壳/背景图设置：模型默认值、旧数据迁移、字段校验与持久化。
//
// 覆盖 docs/UI_EVOLUTION_ROADMAP.md §9.1 / §9.2 的验收点：
// - 新装默认 surface / 背景样式为纯色（solid）；
// - 缺 chromeStyle 时由旧 glassEffectEnabled 迁移（true → glass，否则 surface）；
// - 非法字符串与越界数值回落默认/裁剪；
// - 背景图路径缺失或不可读时 mode 回落默认 solid；旧版 none 迁移为 solid；
// - 保存双写 chromeStyle + glassEffectEnabled（旧版本可读）；
// - setter 即时广播（notifyListeners）；
// - 不支持液态玻璃的平台静默回退 surface，不抛异常。

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/comic/models/reader_preferences.dart';
import 'package:nexhub/core/settings/general_settings.dart';

const String _key = 'general_settings_v1';

Future<GeneralSettingsStore> _storeWith(
  Map<String, dynamic>? raw, {
  bool Function(String? path)? readable,
  bool? liquidGlassSupported,
}) async {
  final InMemoryBackend backend = InMemoryBackend();
  if (raw != null) {
    await backend.set(_key, jsonEncode(raw));
  }
  final GeneralSettingsStore store = GeneralSettingsStore(
    backend: backend,
    backgroundImageReadable: readable ?? (_) => false,
    liquidGlassSupported: liquidGlassSupported,
  );
  await store.load();
  return store;
}

void main() {
  group('GeneralSettings 默认值', () {
    test('新装（无持久化数据）默认实色表面、背景样式为纯色', () {
      const GeneralSettings s = GeneralSettings();
      expect(s.chromeStyle, NexChromeStyle.surface);
      expect(s.glassEffectEnabled, isFalse);
      expect(s.backgroundMode, NexBackgroundMode.solid);
      expect(s.backgroundImagePath, isNull);
      expect(s.backgroundDim, kBackgroundDimDefault);
      expect(s.backgroundBlur, kBackgroundBlurDefault);
      expect(s.backgroundSeedEnabled, isFalse);
      expect(s.floatingBottomNav, isFalse);
      expect(s.glassBlurSigma, kGlassBlurSigmaDefault);
      expect(s.glassBarOpacity, kGlassBarOpacityDefault);
      // 顶栏常显玻璃默认开启，独立通透度更低（透过效果直接可见）。
      expect(s.topBarGlassAlways, isTrue);
      expect(s.topBarGlassOpacity, kTopBarGlassOpacityDefault);
      expect(s.topBarGlassBlurSigma, kTopBarGlassBlurSigmaDefault);
    });

    test('构造时显式 chromeStyle 与旧开关互相同步', () {
      const GeneralSettings glass =
          GeneralSettings(chromeStyle: NexChromeStyle.glass);
      expect(glass.glassEffectEnabled, isTrue);

      const GeneralSettings surface = GeneralSettings();
      expect(surface.glassEffectEnabled, isFalse);

      // 仅传旧开关：true → glass，false → surface。
      const GeneralSettings legacyOn =
          GeneralSettings(glassEffectEnabled: true);
      expect(legacyOn.chromeStyle, NexChromeStyle.glass);
      const GeneralSettings legacyOff =
          GeneralSettings(glassEffectEnabled: false);
      expect(legacyOff.chromeStyle, NexChromeStyle.surface);
    });
  });

  group('fromJson 迁移', () {
    test('缺 chromeStyle：旧 glassEffectEnabled=true → glass，镜像为 true', () {
      final GeneralSettings s = GeneralSettings.fromJson(<String, dynamic>{
        'glassEffectEnabled': true,
        'glassBlurSigma': 24.0,
        'glassBarOpacity': 0.6,
      });
      expect(s.chromeStyle, NexChromeStyle.glass);
      expect(s.glassEffectEnabled, isTrue);
      expect(s.glassBlurSigma, 24.0);
      expect(s.glassBarOpacity, 0.6);
    });

    test('缺 chromeStyle：旧 glassEffectEnabled=false 或缺失 → surface', () {
      expect(
        GeneralSettings.fromJson(<String, dynamic>{'glassEffectEnabled': false})
            .chromeStyle,
        NexChromeStyle.surface,
      );
      expect(
        GeneralSettings.fromJson(<String, dynamic>{}).chromeStyle,
        NexChromeStyle.surface,
      );
    });

    test('新字段 chromeStyle 优先于旧镜像；liquidGlass 保留', () {
      final GeneralSettings s = GeneralSettings.fromJson(<String, dynamic>{
        'chromeStyle': 'liquidGlass',
        'glassEffectEnabled': false, // 旧镜像不一致时以新字段为准
      });
      expect(s.chromeStyle, NexChromeStyle.liquidGlass);
      expect(s.glassEffectEnabled, isTrue);
    });

    test('非法 chromeStyle / backgroundMode 字符串回落默认', () {
      final GeneralSettings s = GeneralSettings.fromJson(<String, dynamic>{
        'chromeStyle': 'neon',
        'backgroundMode': 'video',
      });
      expect(s.chromeStyle, NexChromeStyle.surface);
      expect(s.backgroundMode, NexBackgroundMode.solid);
    });

    test('旧数据 backgroundMode=none 迁移为新版默认纯色；solid/flow 往返', () {
      final GeneralSettings legacy = GeneralSettings.fromJson(
        <String, dynamic>{'backgroundMode': 'none'},
      );
      expect(legacy.backgroundMode, NexBackgroundMode.solid);

      final GeneralSettings flow = GeneralSettings.fromJson(
        <String, dynamic>{'backgroundMode': 'flow'},
      );
      expect(flow.backgroundMode, NexBackgroundMode.flow);
      expect(flow.toJson()['backgroundMode'], 'flow');
      expect(
        const GeneralSettings(backgroundMode: NexBackgroundMode.solid)
            .toJson()['backgroundMode'],
        'solid',
      );
    });

    test('数值越界被裁剪，非数值回落默认', () {
      final GeneralSettings high = GeneralSettings.fromJson(<String, dynamic>{
        'glassBlurSigma': 999,
        'glassBarOpacity': 5.0,
        'topBarGlassOpacity': 5.0,
        'topBarGlassBlurSigma': 999,
        'backgroundDim': 9.0,
        'backgroundBlur': 500,
      });
      expect(high.glassBlurSigma, kGlassBlurSigmaMax);
      expect(high.glassBarOpacity, kGlassBarOpacityMax);
      expect(high.topBarGlassOpacity, kTopBarGlassOpacityMax);
      expect(high.topBarGlassBlurSigma, kTopBarGlassBlurSigmaMax);
      expect(high.backgroundDim, kBackgroundDimMax);
      expect(high.backgroundBlur, kBackgroundBlurMax);

      final GeneralSettings low = GeneralSettings.fromJson(<String, dynamic>{
        'glassBlurSigma': -5,
        'glassBarOpacity': 0.0,
        'topBarGlassOpacity': 0.0,
        'topBarGlassBlurSigma': -5,
        'backgroundDim': -1,
        'backgroundBlur': -3,
      });
      expect(low.glassBlurSigma, kGlassBlurSigmaMin);
      expect(low.glassBarOpacity, kGlassBarOpacityMin);
      expect(low.topBarGlassOpacity, kTopBarGlassOpacityMin);
      expect(low.topBarGlassBlurSigma, kTopBarGlassBlurSigmaMin);
      expect(low.backgroundDim, kBackgroundDimMin);
      expect(low.backgroundBlur, kBackgroundBlurMin);

      final GeneralSettings bad = GeneralSettings.fromJson(<String, dynamic>{
        'glassBlurSigma': 'abc',
        'glassBarOpacity': double.nan,
        'topBarGlassOpacity': 'abc',
        'topBarGlassBlurSigma': 'abc',
        'backgroundDim': null,
        'backgroundBlur': 'x',
      });
      expect(bad.glassBlurSigma, kGlassBlurSigmaDefault);
      expect(bad.topBarGlassOpacity, kTopBarGlassOpacityDefault);
      expect(bad.topBarGlassBlurSigma, kTopBarGlassBlurSigmaDefault);
      expect(bad.glassBarOpacity, kGlassBarOpacityDefault);
      expect(bad.backgroundDim, kBackgroundDimDefault);
      expect(bad.backgroundBlur, kBackgroundBlurDefault);
    });

    test('backgroundMode=image 但路径缺失/不可读 → 回落默认纯色', () {
      final GeneralSettings missing =
          GeneralSettings.fromJson(<String, dynamic>{
        'backgroundMode': 'image',
      });
      expect(missing.backgroundMode, NexBackgroundMode.solid);

      final GeneralSettings unreadable = GeneralSettings.fromJson(
        <String, dynamic>{
          'backgroundMode': 'image',
          'backgroundImagePath': '/no/such/file.png',
        },
        backgroundImageReadable: (_) => false,
      );
      expect(unreadable.backgroundMode, NexBackgroundMode.solid);
      expect(unreadable.backgroundImagePath, '/no/such/file.png');

      final GeneralSettings readable = GeneralSettings.fromJson(
        <String, dynamic>{
          'backgroundMode': 'image',
          'backgroundImagePath': '  /tmp/bg.png  ',
        },
        backgroundImageReadable: (String? p) => p == '/tmp/bg.png',
      );
      expect(readable.backgroundMode, NexBackgroundMode.image);
      expect(readable.backgroundImagePath, '/tmp/bg.png');
    });
  });

  group('toJson 双写与回滚兼容', () {
    test('glass / liquidGlass 镜像为 true，surface 镜像为 false', () {
      final Map<String, dynamic> glass =
          const GeneralSettings(chromeStyle: NexChromeStyle.glass).toJson();
      expect(glass['chromeStyle'], 'glass');
      expect(glass['glassEffectEnabled'], isTrue);

      final Map<String, dynamic> liquid =
          const GeneralSettings(chromeStyle: NexChromeStyle.liquidGlass)
              .toJson();
      expect(liquid['chromeStyle'], 'liquidGlass');
      expect(liquid['glassEffectEnabled'], isTrue);

      final Map<String, dynamic> surface = const GeneralSettings().toJson();
      expect(surface['chromeStyle'], 'surface');
      expect(surface['glassEffectEnabled'], isFalse);
    });

    test('旧版本只读 glassEffectEnabled 仍能还原毛玻璃开关', () {
      final Map<String, dynamic> json =
          const GeneralSettings(chromeStyle: NexChromeStyle.glass).toJson();
      // 模拟旧版本：忽略 chromeStyle，只按旧字段解析。
      final Map<String, dynamic> legacy = Map<String, dynamic>.from(json)
        ..remove('chromeStyle');
      final GeneralSettings old = GeneralSettings.fromJson(legacy);
      expect(old.chromeStyle, NexChromeStyle.glass);
      expect(old.glassEffectEnabled, isTrue);
    });

    test('全字段 toJson → fromJson 往返一致', () {
      const GeneralSettings original = GeneralSettings(
        chromeStyle: NexChromeStyle.liquidGlass,
        glassBlurSigma: 30,
        glassBarOpacity: 0.5,
        backgroundMode: NexBackgroundMode.image,
        backgroundImagePath: '/tmp/bg.png',
        backgroundDim: 0.6,
        backgroundBlur: 12,
        backgroundSeedEnabled: true,
        floatingBottomNav: true,
      );
      final GeneralSettings restored = GeneralSettings.fromJson(
        original.toJson(),
        backgroundImageReadable: (String? p) => p == '/tmp/bg.png',
      );
      expect(restored.chromeStyle, NexChromeStyle.liquidGlass);
      expect(restored.glassEffectEnabled, isTrue);
      expect(restored.glassBlurSigma, 30);
      expect(restored.glassBarOpacity, 0.5);
      expect(restored.backgroundMode, NexBackgroundMode.image);
      expect(restored.backgroundImagePath, '/tmp/bg.png');
      expect(restored.backgroundDim, 0.6);
      expect(restored.backgroundBlur, 12);
      expect(restored.backgroundSeedEnabled, isTrue);
      expect(restored.floatingBottomNav, isTrue);
    });
  });

  group('GeneralSettingsStore setter 与广播', () {
    test('悬浮底栏开关默认关闭，切换持久化并广播', () async {
      final GeneralSettingsStore store = await _storeWith(null);
      expect(store.floatingBottomNav, isFalse);
      int notified = 0;
      store.addListener(() => notified++);

      await store.setFloatingBottomNav(true);
      expect(store.floatingBottomNav, isTrue);
      expect(notified, 1);

      // 同值不重复广播。
      await store.setFloatingBottomNav(true);
      expect(notified, 1);

      await store.setFloatingBottomNav(false);
      expect(store.floatingBottomNav, isFalse);
      expect(notified, 2);
    });

    test('setChromeStyle 持久化并通知；旧开关跟随', () async {
      final GeneralSettingsStore store = await _storeWith(null);
      int notified = 0;
      store.addListener(() => notified++);

      await store.setChromeStyle(NexChromeStyle.glass);
      expect(store.chromeStyle, NexChromeStyle.glass);
      expect(store.glassEffectEnabled, isTrue);
      expect(notified, 1);

      // 同值不重复广播/写入。
      await store.setChromeStyle(NexChromeStyle.glass);
      expect(notified, 1);

      await store.setChromeStyle(NexChromeStyle.surface);
      expect(store.chromeStyle, NexChromeStyle.surface);
      expect(store.glassEffectEnabled, isFalse);
      expect(notified, 2);
    });

    test('setChromeStyle(liquidGlass) 在不支持的平台静默回退 surface', () async {
      final GeneralSettingsStore store =
          await _storeWith(null, liquidGlassSupported: false);
      expect(store.liquidGlassSupported, isFalse);

      await store.setChromeStyle(NexChromeStyle.liquidGlass);
      expect(store.chromeStyle, NexChromeStyle.surface);
      expect(store.glassEffectEnabled, isFalse);
    });

    test('setChromeStyle(liquidGlass) 在支持的平台生效', () async {
      final GeneralSettingsStore store =
          await _storeWith(null, liquidGlassSupported: true);
      await store.setChromeStyle(NexChromeStyle.liquidGlass);
      expect(store.chromeStyle, NexChromeStyle.liquidGlass);
      expect(store.glassEffectEnabled, isTrue);
    });

    test('旧兼容入口 setGlassEffectEnabled 映射到档位', () async {
      final GeneralSettingsStore store =
          await _storeWith(null, liquidGlassSupported: true);
      await store.setGlassEffectEnabled(true);
      expect(store.chromeStyle, NexChromeStyle.glass);

      await store.setChromeStyle(NexChromeStyle.liquidGlass);
      // 开启时保留已有 liquidGlass。
      await store.setGlassEffectEnabled(true);
      expect(store.chromeStyle, NexChromeStyle.liquidGlass);

      await store.setGlassEffectEnabled(false);
      expect(store.chromeStyle, NexChromeStyle.surface);
    });

    test('背景图路径 setter：null/空清除回纯色；可读启用；不可读回退纯色', () async {
      final GeneralSettingsStore store = await _storeWith(
        null,
        readable: (String? p) => p == '/ok/bg.png',
      );

      await store.setBackgroundImagePath('/ok/bg.png');
      expect(store.backgroundMode, NexBackgroundMode.image);
      expect(store.backgroundImagePath, '/ok/bg.png');

      await store.setBackgroundImagePath('  /ok/bg.png  ');
      expect(store.backgroundImagePath, '/ok/bg.png');

      await store.setBackgroundImagePath('/bad/bg.png');
      expect(store.backgroundImagePath, '/bad/bg.png');
      expect(store.backgroundMode, NexBackgroundMode.solid);

      await store.setBackgroundImagePath(null);
      expect(store.backgroundImagePath, isNull);
      expect(store.backgroundMode, NexBackgroundMode.solid);
    });

    test('背景样式 solid / flow 可切换，默认纯色', () async {
      final GeneralSettingsStore store = await _storeWith(null);
      expect(store.backgroundMode, NexBackgroundMode.solid);
      await store.setBackgroundMode(NexBackgroundMode.flow);
      expect(store.backgroundMode, NexBackgroundMode.flow);
      await store.setBackgroundMode(NexBackgroundMode.solid);
      expect(store.backgroundMode, NexBackgroundMode.solid);
    });

    test('setBackgroundMode(image) 无可用路径时保持原样式', () async {
      final GeneralSettingsStore store =
          await _storeWith(null, readable: (_) => true);
      // 新装默认纯色：无图时切 image 被忽略，保持纯色。
      await store.setBackgroundMode(NexBackgroundMode.image);
      expect(store.backgroundMode, NexBackgroundMode.solid);

      await store.setBackgroundImagePath('/ok/bg.png');
      expect(store.backgroundMode, NexBackgroundMode.image);
      expect(store.hasReadableBackgroundImage, isTrue);

      await store.setBackgroundMode(NexBackgroundMode.flow);
      expect(store.backgroundMode, NexBackgroundMode.flow);
      // 路径保留，便于再次开启自定义背景图。
      expect(store.backgroundImagePath, '/ok/bg.png');

      await store.setBackgroundMode(NexBackgroundMode.image);
      expect(store.backgroundMode, NexBackgroundMode.image);
    });

    test('背景压暗/模糊 setter 裁剪越界值并广播', () async {
      final GeneralSettingsStore store = await _storeWith(null);
      int notified = 0;
      store.addListener(() => notified++);

      await store.setBackgroundDim(2.5);
      expect(store.backgroundDim, kBackgroundDimMax);
      await store.setBackgroundDim(-1);
      expect(store.backgroundDim, kBackgroundDimMin);
      await store.setBackgroundBlur(99);
      expect(store.backgroundBlur, kBackgroundBlurMax);
      await store.setBackgroundBlur(-2);
      expect(store.backgroundBlur, kBackgroundBlurMin);
      expect(notified, 4);

      // 同值不广播。
      await store.setBackgroundBlur(kBackgroundBlurMin);
      expect(notified, 4);
    });

    test('背景图取色开关持久化并广播', () async {
      final GeneralSettingsStore store = await _storeWith(null);
      int notified = 0;
      store.addListener(() => notified++);

      await store.setBackgroundSeedEnabled(true);
      expect(store.backgroundSeedEnabled, isTrue);
      expect(notified, 1);

      await store.setBackgroundSeedEnabled(true);
      expect(notified, 1);

      await store.setBackgroundSeedEnabled(false);
      expect(store.backgroundSeedEnabled, isFalse);
      expect(notified, 2);
    });

    test('setter 写回后端后可被新 store 重新加载', () async {
      final InMemoryBackend backend = InMemoryBackend();
      final GeneralSettingsStore first = GeneralSettingsStore(
        backend: backend,
        backgroundImageReadable: (String? p) => p == '/ok/bg.png',
        liquidGlassSupported: true,
      );
      await first.load();
      await first.setChromeStyle(NexChromeStyle.liquidGlass);
      await first.setBackgroundImagePath('/ok/bg.png');
      await first.setBackgroundDim(0.5);
      await first.setBackgroundBlur(8);
      await first.setBackgroundSeedEnabled(true);

      final GeneralSettingsStore second = GeneralSettingsStore(
        backend: backend,
        backgroundImageReadable: (String? p) => p == '/ok/bg.png',
        liquidGlassSupported: true,
      );
      final GeneralSettings loaded = await second.load();
      expect(loaded.chromeStyle, NexChromeStyle.liquidGlass);
      expect(loaded.glassEffectEnabled, isTrue);
      expect(loaded.backgroundMode, NexBackgroundMode.image);
      expect(loaded.backgroundImagePath, '/ok/bg.png');
      expect(loaded.backgroundDim, 0.5);
      expect(loaded.backgroundBlur, 8);
      expect(loaded.backgroundSeedEnabled, isTrue);

      // 后端里同时存在新字段与旧镜像（双写）。
      final Map<String, dynamic> persisted =
          jsonDecode((await backend.get(_key))!) as Map<String, dynamic>;
      expect(persisted['chromeStyle'], 'liquidGlass');
      expect(persisted['glassEffectEnabled'], isTrue);
      expect(persisted['backgroundMode'], 'image');
    });
  });

  group('defaultBackgroundImageReadable', () {
    test('真实文件可读为 true，缺失/目录为 false', () async {
      final Directory dir = await Directory.systemTemp.createTemp('nexhub_bg_');
      try {
        final File file = File('${dir.path}${Platform.pathSeparator}bg.png');
        await file.writeAsBytes(<int>[1, 2, 3]);
        expect(defaultBackgroundImageReadable(file.path), isTrue);
        expect(
          defaultBackgroundImageReadable(
              '${dir.path}${Platform.pathSeparator}missing.png'),
          isFalse,
        );
        expect(defaultBackgroundImageReadable(dir.path), isFalse);
        expect(defaultBackgroundImageReadable(null), isFalse);
        expect(defaultBackgroundImageReadable(''), isFalse);
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });
}
