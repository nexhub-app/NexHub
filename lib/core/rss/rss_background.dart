/// RSS 后台检测：与原生调度器之间的通道，以及后台 isolate 的检测入口。
///
/// 「应用没打开也能按时查 RSS」必须由系统定时唤醒，安卓（WorkManager）与
/// 鸿蒙（延迟任务）各写一套原生实现，Dart 侧只面对两个通道：
///
/// - `nexhub/rss_background`：登记 / 取消定时任务、查询调度状态、取检测互斥锁；
/// - `nexhub/rss_background_task`：原生到点后下发 `runCheck`。
///
/// 到点后由谁检测，原生侧二选一，两条路最终跑的都是 [RssUpdateChecker]：
///
/// 1. **主 isolate 还在**（应用在前台或进程仍存活）——直接回调主 isolate，
///    由它检测并用通知插件发通知，与前台轮询完全同一条路；
/// 2. **应用未运行**——原生临时拉起一个无界面引擎，执行 main.dart 的
///    `rssBackgroundDispatcher`，走到本文件的 [runRssBackgroundCheck]，
///    结果交回原生，由原生发系统通知（通知插件在没有界面的后台 isolate 里
///    不可靠，原生发更稳）。
///
/// 互斥锁（[RssBackgroundPort.acquireLock]）是进程级的：应用冷启动撞上一次
/// 后台检测时，两个 isolate 会同时写同一份状态，锁保证同一时刻只有一方在写。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show WidgetsFlutterBinding;

import '../network/network_config_service.dart';
import '../platform/platform_service.dart';
import '../settings/general_settings.dart';
import 'rss_manager.dart';
import 'rss_notification_service.dart';
import 'rss_update_checker.dart';

/// 后台检测（应用未打开时由系统唤醒）的当前状态。
enum RssBackgroundState {
  /// 该平台没有接入系统级后台调度（桌面 / iOS / Web）。
  unsupported,

  /// 平台支持，但当前设置下不需要后台检测。
  off,

  /// 已交给系统调度。
  scheduled,

  /// 平台支持，但登记调度失败。
  failed,
}

/// RSS 后台检测与原生之间的通道。默认实现走 MethodChannel；单测替换掉即可
/// 在不碰平台通道的情况下验证调度决策。
abstract class RssBackgroundPort {
  /// 当前平台是否接入了系统级后台调度。
  bool get isSupported;

  /// 登记到点回调：原生定时任务触发、且主 isolate 还在时调用。
  ///
  /// 参数带 `budgetMs`（本次检测的时间预算），返回值原样交回原生。
  void setRunHandler(
    Future<Map<String, Object?>?> Function(Map<Object?, Object?> args)? handler,
  );

  /// 登记定时任务；[intervalMinutes] 小于平台下限时由原生抬到下限。
  Future<void> schedule({required int intervalMinutes});

  /// 取消定时任务（已取消时为空操作）。
  Future<void> cancel();

  /// 查询调度状态：`scheduled` / `intervalMinutes`（实际生效值）。
  Future<Map<String, Object?>?> status();

  /// 取检测互斥锁；超时拿不到返回 false。
  Future<bool> acquireLock({required String token, required int timeoutMs});

  /// 释放检测互斥锁（非持有者调用为空操作）。
  Future<void> releaseLock({required String token});
}

class MethodChannelRssBackgroundPort implements RssBackgroundPort {
  const MethodChannelRssBackgroundPort();

  static const MethodChannel _channel = MethodChannel('nexhub/rss_background');
  static const MethodChannel _taskChannel =
      MethodChannel('nexhub/rss_background_task');

  @override
  bool get isSupported {
    final PlatformService platform = PlatformService.instance;
    return platform.isAndroid || platform.isOHOS;
  }

  @override
  void setRunHandler(
    Future<Map<String, Object?>?> Function(Map<Object?, Object?> args)? handler,
  ) {
    _taskChannel.setMethodCallHandler((MethodCall call) async {
      if (call.method != 'runCheck') return null;
      return handler?.call(_asMap(call.arguments));
    });
  }

  @override
  Future<void> schedule({required int intervalMinutes}) async {
    await _channel.invokeMethod<void>('schedule', <String, Object?>{
      'intervalMinutes': intervalMinutes,
    });
  }

  @override
  Future<void> cancel() => _channel.invokeMethod<void>('cancel');

  @override
  Future<Map<String, Object?>?> status() async {
    // 不写 invokeMethod<Map<...>>：泛型实参里出现 `?>>` 时解析器会退回按
    // 比较运算符处理，这里统一按 Object? 取回再转。
    final Object? r = await _channel.invokeMethod<Object?>('status');
    return r is Map ? Map<String, Object?>.from(r) : null;
  }

  @override
  Future<bool> acquireLock({
    required String token,
    required int timeoutMs,
  }) async {
    final Object? r = await _channel.invokeMethod<Object?>('lock', <String, Object?>{
      'token': token,
      'timeoutMs': timeoutMs,
    });
    return r == true;
  }

  @override
  Future<void> releaseLock({required String token}) {
    return _channel.invokeMethod<void>('unlock', <String, Object?>{
      'token': token,
    });
  }
}

Map<Object?, Object?> _asMap(Object? arguments) =>
    arguments is Map ? arguments : const <Object?, Object?>{};

/// 后台 isolate 的通道入口：原生创建无界面引擎后，经
/// `nexhub/rss_background_task` 下发 `runCheck`。
///
/// 由 main.dart 的 `rssBackgroundDispatcher`（`@pragma('vm:entry-point')`）调用，
/// 那一层只负责保证本函数不参与 tree-shaking。
void installRssBackgroundDispatcher() {
  WidgetsFlutterBinding.ensureInitialized();
  const MethodChannel('nexhub/rss_background_task').setMethodCallHandler(
    (MethodCall call) async {
      if (call.method != 'runCheck') return null;
      debugPrint('RssBackgroundCheck: runCheck received');
      return runRssBackgroundCheck(
        _asMap(call.arguments),
        port: const MethodChannelRssBackgroundPort(),
      );
    },
  );
}

/// 后台检测主体（无界面 isolate 里跑）。
///
/// 订阅、检测状态、网络档案、隐私开关都是主 isolate 写在 SharedPreferences
/// 里的，这里重新读一遍即可，不需要跨 isolate 通信。返回值原样交回原生，
/// 结构见 [RssCheckResult.toNativeMap]。
@visibleForTesting
Future<Map<String, Object?>> runRssBackgroundCheck(
  Map<Object?, Object?> args, {
  RssBackgroundPort? port,
}) async {
  final int budgetMs = (args['budgetMs'] as num?)?.toInt() ?? 0;
  try {
    await NetworkConfigService.instance.load();
    await GeneralSettingsStore.instance.load();
    final RssManager rssManager = RssManager();
    await rssManager.init();
    final RssUpdateChecker checker = RssUpdateChecker(
      rssManager: rssManager,
      isBackgroundIsolate: true,
      backgroundPort: port ?? const MethodChannelRssBackgroundPort(),
    );
    await checker.init();
    if (!checker.shouldRunInBackground) {
      debugPrint('RssBackgroundCheck: skipped (disabled)');
      return <String, Object?>{'skipped': 'disabled'};
    }
    final RssCheckResult? result = await checker.checkAllFeeds(
      trigger: RssCheckTrigger.background,
      budget: budgetMs > 0 ? Duration(milliseconds: budgetMs) : null,
    );
    if (result == null) {
      debugPrint('RssBackgroundCheck: skipped (busy)');
      return <String, Object?>{'skipped': 'busy'};
    }
    debugPrint('RssBackgroundCheck: ${result.feedCount} feeds, '
        '${result.newCount} new, ${result.failedFeeds} failed, '
        '${result.elapsed.inMilliseconds}ms');
    // notificationShown 固定为 false：这里没有通知插件可用，由原生按内容发。
    return result.toNativeMap(
      l10n: await RssNotificationService.instance.l10n(),
      hideContent: GeneralSettingsStore.instance.settings.hideNotificationContent,
    );
  } on Object catch (e, st) {
    debugPrint('RssBackgroundCheck failed: $e\n$st');
    return <String, Object?>{'error': '$e'};
  }
}

/// 生成互斥锁的持有者标识（每个检测器实例一个，原生据此防止误解锁）。
String newRssLockToken() {
  final int r = math.Random.secure().nextInt(1 << 32);
  return 'rss-${DateTime.now().microsecondsSinceEpoch}-$r';
}
