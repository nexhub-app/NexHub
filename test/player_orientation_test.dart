// player_orientation_test：播放器方向解析纯函数 + 方向设置默认值/序列化。
//
// 完整播放页方向锁定依赖 media_kit 原生库与系统方向调用，测试环境不可用；
// 故将「模式 + 视频宽高 → 应锁方向」抽成纯函数单测，覆盖跟随视频判定与
// 尺寸未就绪时的暂缓语义。
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/comic/models/reader_preferences.dart';
import 'package:nexhub/core/player/player_orientation.dart';
import 'package:nexhub/core/settings/player_settings.dart';

void main() {
  // 旧版（无 schema）设置页整包落盘的形态：「跟随视频」出现前的构造默认
  // landscape 也被原样写入，从没碰过方向选项的设备存的就是它。
  Map<String, dynamic> legacyJson(PlayerLockOrientation o) =>
      <String, dynamic>{...PlayerSettings(lockOrientation: o).toJson()}
        ..remove('schema');

  group('resolvePlayerOrientations', () {
    const List<DeviceOrientation> landscape = <DeviceOrientation>[
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ];

    test('非手机端不锁方向', () {
      for (final PlayerLockOrientation mode in PlayerLockOrientation.values) {
        expect(
          resolvePlayerOrientations(
            mode: mode,
            isPhone: false,
            videoWidth: 1080,
            videoHeight: 1920,
          ),
          isEmpty,
          reason: 'desktop should never lock orientation (mode=$mode)',
        );
      }
    });

    test('auto 不锁方向（跟随系统）', () {
      expect(
        resolvePlayerOrientations(
          mode: PlayerLockOrientation.auto,
          isPhone: true,
          videoWidth: 1080,
          videoHeight: 1920,
        ),
        isEmpty,
      );
    });

    test('portrait 锁竖屏', () {
      expect(
        resolvePlayerOrientations(
          mode: PlayerLockOrientation.portrait,
          isPhone: true,
          videoWidth: 1920,
          videoHeight: 1080,
        ),
        <DeviceOrientation>[DeviceOrientation.portraitUp],
      );
    });

    test('landscape 锁横屏', () {
      expect(
        resolvePlayerOrientations(
          mode: PlayerLockOrientation.landscape,
          isPhone: true,
          videoWidth: 1080,
          videoHeight: 1920,
        ),
        landscape,
      );
    });

    test('followVideo：竖视频锁竖屏', () {
      expect(
        resolvePlayerOrientations(
          mode: PlayerLockOrientation.followVideo,
          isPhone: true,
          videoWidth: 1080,
          videoHeight: 1920,
        ),
        <DeviceOrientation>[DeviceOrientation.portraitUp],
      );
    });

    test('followVideo：横视频锁横屏', () {
      expect(
        resolvePlayerOrientations(
          mode: PlayerLockOrientation.followVideo,
          isPhone: true,
          videoWidth: 1920,
          videoHeight: 1080,
        ),
        landscape,
      );
    });

    test('followVideo：正方形按横屏处理', () {
      expect(
        resolvePlayerOrientations(
          mode: PlayerLockOrientation.followVideo,
          isPhone: true,
          videoWidth: 1080,
          videoHeight: 1080,
        ),
        landscape,
      );
    });

    test('followVideo：宽高未就绪返回 null（暂缓，不锁错方向）', () {
      expect(
        resolvePlayerOrientations(
          mode: PlayerLockOrientation.followVideo,
          isPhone: true,
        ),
        isNull,
      );
      expect(
        resolvePlayerOrientations(
          mode: PlayerLockOrientation.followVideo,
          isPhone: true,
          videoWidth: 0,
          videoHeight: 0,
        ),
        isNull,
      );
    });
  });

  group('PlayerSettings.lockOrientation', () {
    test('默认跟随视频', () {
      expect(
        const PlayerSettings().lockOrientation,
        PlayerLockOrientation.followVideo,
      );
    });

    test('JSON 往返保留跟随视频', () {
      const settings =
          PlayerSettings(lockOrientation: PlayerLockOrientation.followVideo);
      final restored = PlayerSettings.fromJson(settings.toJson());
      expect(restored.lockOrientation, PlayerLockOrientation.followVideo);
    });

    test('缺失 / 非法值回退到跟随视频', () {
      expect(
        PlayerSettings.fromJson(const <String, dynamic>{})
            .lockOrientation,
        PlayerLockOrientation.followVideo,
      );
      expect(
        PlayerSettings.fromJson(<String, dynamic>{
          'lockOrientation': 'not-a-mode',
        }).lockOrientation,
        PlayerLockOrientation.followVideo,
      );
    });
  });

  group('PlayerSettings.lockOrientation 旧默认值迁移', () {
    test('旧存档里的 landscape / auto 只是旧版默认或回退值，按跟随视频读取', () {
      for (final PlayerLockOrientation o in <PlayerLockOrientation>[
        PlayerLockOrientation.landscape,
        PlayerLockOrientation.auto,
      ]) {
        final restored = PlayerSettings.fromJson(legacyJson(o));
        expect(
          restored.lockOrientation,
          PlayerLockOrientation.followVideo,
          reason: 'legacy default must migrate (mode=$o)',
        );
      }
    });

    test('旧存档里明确选择的 portrait 保持不变', () {
      expect(
        PlayerSettings.fromJson(legacyJson(PlayerLockOrientation.portrait))
            .lockOrientation,
        PlayerLockOrientation.portrait,
      );
    });

    test('新版存档里主动选择的 auto（不锁方向）保持不变', () {
      final restored = PlayerSettings.fromJson(
        const PlayerSettings(lockOrientation: PlayerLockOrientation.auto)
            .toJson(),
      );
      expect(restored.lockOrientation, PlayerLockOrientation.auto);
    });

    test('迁移后以新版写回；用户再选回横屏则一直生效', () {
      final PlayerSettings migrated = PlayerSettings.fromJson(
        legacyJson(PlayerLockOrientation.landscape),
      );
      expect(migrated.toJson()['schema'], kPlayerSettingsSchema);

      final PlayerSettings rechosen = PlayerSettings.fromJson(
        migrated
            .copyWith(lockOrientation: PlayerLockOrientation.landscape)
            .toJson(),
      );
      expect(rechosen.lockOrientation, PlayerLockOrientation.landscape);
    });
  });

  group('PlayerSettingsStore 迁移落盘', () {
    test('读旧存档得到跟随视频，保存后带 schema 且不再被迁移', () async {
      final InMemoryBackend backend = InMemoryBackend();
      await backend.set(
        'player_settings_v1',
        jsonEncode(legacyJson(PlayerLockOrientation.landscape)),
      );
      final PlayerSettingsStore store = PlayerSettingsStore(backend: backend);

      final PlayerSettings loaded = await store.load();
      expect(loaded.lockOrientation, PlayerLockOrientation.followVideo);

      // 用户之后在设置页明确选回横屏并保存：读回仍是横屏。
      await store.save(
        loaded.copyWith(lockOrientation: PlayerLockOrientation.landscape),
      );
      expect(
        (await store.load()).lockOrientation,
        PlayerLockOrientation.landscape,
      );
    });
  });

  group('platformOrientations 平台适配', () {
    const List<DeviceOrientation> landscape = <DeviceOrientation>[
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ];

    test('非鸿蒙原样返回（双横屏允许左右随握持翻转）', () {
      expect(platformOrientations(landscape, isOHOS: false), landscape);
      expect(
        platformOrientations(
          const <DeviceOrientation>[DeviceOrientation.portraitUp],
          isOHOS: false,
        ),
        const <DeviceOrientation>[DeviceOrientation.portraitUp],
      );
    });

    test('鸿蒙双横屏收窄为固定 landscapeLeft，避免被解码成跟随传感器', () {
      expect(
        platformOrientations(landscape, isOHOS: true),
        const <DeviceOrientation>[DeviceOrientation.landscapeLeft],
      );
    });

    test('鸿蒙竖屏 / 不锁方向保持不动', () {
      expect(
        platformOrientations(
          const <DeviceOrientation>[DeviceOrientation.portraitUp],
          isOHOS: true,
        ),
        const <DeviceOrientation>[DeviceOrientation.portraitUp],
      );
      expect(
        platformOrientations(const <DeviceOrientation>[], isOHOS: true),
        isEmpty,
      );
    });
  });
}
