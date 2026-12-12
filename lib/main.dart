import 'dart:async';
import 'dart:io' show HttpOverrides;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'core/player/player_runtime.dart';
import 'core/platform/platform_service.dart';
import 'core/platform/window_service.dart';
import 'core/platform/harmony_continuation.dart';
import 'core/network/runtime/nexhub_http_overrides.dart';
import 'core/debug/crash_log.dart';
import 'core/utils/app_log.dart';
import 'features/splash/splash_screen.dart';
import 'core/player/audio_playback_service.dart';
import 'core/rss/rss_background.dart';
import 'core/rss/rss_notification_service.dart';
import 'core/theme/app_tokens.dart';
import 'core/theme/system_wallpaper_color.dart';

/// Entry point: defers all initialization to [SplashScreen] so the user sees
/// a branded splash while Hive boxes, sources, and managers come online.
void main() {
  // 全局兜底：把「构建期 / 异步」未捕获异常显示到屏幕上，避免 release 下整屏黑屏
  // 却无任何提示。渲染错误时不再是纯黑，而是给出可读的错误详情，便于定位根因。
  runZonedGuarded<void>(() async {
    WidgetsFlutterBinding.ensureInitialized();

    // 鸿蒙需要原生 deviceType 才能区分手机 / PC；非鸿蒙立即返回。
    await PlatformService.instance.initializeFormFactor();

    // 鸿蒙跨设备接续：尽早注册原生回调，系统发起接续时才能拉到快照。
    HarmonyContinuation.initialize();

    // 内置开源字体许可（SIL OFL 1.1 要求随字体分发许可全文）。字体文件见
    // pubspec.yaml fonts 段，许可全文位于 assets/licenses/fonts/，注册进
    // 「关于 → 许可」页展示。读取失败时跳过对应条目，不影响其余许可。
    LicenseRegistry.addLicense(() async* {
      Future<String> readLicense(String asset) async {
        try {
          return await rootBundle.loadString(asset);
        } on Object {
          return '';
        }
      }

      final String smiley =
          await readLicense('assets/licenses/fonts/SmileySans-LICENSE.txt');
      if (smiley.isNotEmpty) {
        yield LicenseEntryWithLineBreaks(
          <String>['Smiley Sans (得意黑)'],
          smiley,
        );
      }
      final String lxgw =
          await readLicense('assets/licenses/fonts/LXGWWenKai-OFL.txt');
      if (lxgw.isNotEmpty) {
        yield LicenseEntryWithLineBreaks(
          <String>['LXGW WenKai Lite (霞鹜文楷)'],
          lxgw,
        );
      }
      final String sourceHan =
          await readLicense('assets/licenses/fonts/SourceHanSans-OFL.txt');
      if (sourceHan.isNotEmpty) {
        yield LicenseEntryWithLineBreaks(
          <String>['Source Han Sans CN (思源黑体)'],
          sourceHan,
        );
      }
    });

    // 全局统一 edge-to-edge（手势条区域透明）：与阅读器 / 播放器退出全屏后的
    // 还原状态保持一致，修复「退出全屏后底栏被系统手势条遮挡」。Android 15+
    // 强制 edge-to-edge，此处提前统一，避免进出全屏时系统 UI 模式跳变。
    // 仅移动形态调用：鸿蒙 PC / 传统桌面不触碰窗口与系统栏。
    if (PlatformService.instance.isMobile) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }

    // 全局网络覆盖：接管所有 dart:io HttpClient 派生流量（散落的独立
    // Dio/HttpClient、cached_network_image、下载器、云同步等）。此时用默认
    // 网络档案，真实配置在 splash 加载 NetworkConfigService 后即时生效。
    HttpOverrides.global = NexHubHttpOverrides();

    // 全局异常落盘：Flutter 框架错误（构建 / 布局 / 断言）写入崩溃日志，
    // 供「设置 → 高级 → 崩溃日志」查看。presentError 保留默认控制台输出。
    FlutterError.onError = (FlutterErrorDetails details) {
      // 顺序有依赖：先入运行日志，CrashLog 才能把本次错误之前的上下文
      // 写进「崩溃前日志」段落（段落会自动跳过与正文重复的这条错误）。
      AppLog.instance.e('Flutter 错误: ${details.exceptionAsString()}');
      unawaited(CrashLog.record(
        'Flutter 错误',
        details.exceptionAsString(),
        stack: details.stack,
      ));
      FlutterError.presentError(details);
    };

    // 构建期异常可视化：任何 widget build 抛错时，展示错误文本而非黑屏。
    ErrorWidget.builder = (FlutterErrorDetails details) {
      FlutterError.presentError(details);
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Container(
          color: const Color(0xFF141414),
          alignment: Alignment.center,
          padding: const EdgeInsets.all(AppTokens.spaceXl),
          child: SingleChildScrollView(
            child: Text(
              'UI 构建出错，请把下面这段发我：\n\n'
              '${details.exceptionAsString()}\n\n${details.stack}',
              style: const TextStyle(
                color: Color(0xFFFF6B6B),
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ),
        ),
      );
    };

    // 必须在创建任何 media_kit [Player] 之前初始化原生内核（libmpv）。
    // 该调用幂等，所有平台均可安全调用；缺失会导致 "MediaKit.ensureInitialized
    // must be called before using any API" 异常。
    // 兜底：若原生内核加载失败（如 Windows 桌面 mpv 原生库缺失或损坏，常见为
    // 构建时该原生库下载为 0 字节），绝不因此让整个应用崩溃黑屏——仅视频播放
    // 不可用，浏览 / 阅读等核心功能仍应正常启动。失败原因打到终端便于排查。
    // 播放内核初始化统一收口到 PlayerRuntime（幂等）：
    // 鸿蒙暂无内核时自动跳过；其余平台失败只打日志，不阻塞启动。
    PlayerRuntime.ensureInitialized();

    // 桌面端窗口控制（全屏 / F11）必须在 runApp 之前完成初始化——这是
    // window_manager 的硬性要求。若改到运行期（如阅读器 initState）再调
    // ensureInitialized，其原生侧会在已运行的消息循环中重挂窗口钩子，与 Flutter
    // 渲染管道相互等待，表现为「进入 / 退出阅读器画面完全冻结，只有手动 resize
    // 窗口才能恢复」，且此后 setFullScreen / isFullScreen 全部失效（F11、Esc 无反应）。
    // 传统桌面由此初始化 window_manager；鸿蒙 PC 走自建窗口通道，无需初始化。
    await WindowService.instance.initialize();

    // 后台播放 + 系统媒体通知（audio_service / audio_session）。
    // 幂等初始化：注册平台媒体会话与音频打断/拔耳机处理。失败不影响前台播放，
    // 仅无后台通知栏。必须在 runApp 之前完成平台侧注册。
    try {
      await AudioPlaybackService.instance.initialize();
    } on Object catch (e, st) {
      debugPrint('AudioPlaybackService.initialize failed: $e\n$st');
    }

    // RSS 更新 OS 系统通知（-3）。平台降级：Web/Windows 无后端，内部跳过。
    try {
      await RssNotificationService.instance.init();
    } on Object catch (e, st) {
      debugPrint('RssNotificationService.init failed: $e\n$st');
    }

    // 鸿蒙壁纸主色：dynamic_color 无 ohos 实现，在首帧渲染前解析壁纸主色，
    // 对齐 Android DynamicColorBuilder「先解析动态色再构建 MaterialApp」的
    // 行为，保证加载页首帧即用壁纸色、主题不再从默认色过渡。其他平台立即
    // 返回 null；取色失败也不阻塞启动（回退默认主题，回前台后由 app.dart 补读）。
    await SystemWallpaperColor.readSeed();

    runApp(const SplashScreen());
  }, (Object error, StackTrace stack) {
    // 与 FlutterError.onError 同理：先入运行日志，崩溃日志的「崩溃前日志」
    // 段落才有本次异常之前的上下文（段落会跳过与正文重复的这条）。
    AppLog.instance.eWithStack('未捕获异常', error, stack);
    unawaited(CrashLog.record('未捕获异常', error.toString(), stack: stack));
    debugPrint('Uncaught zone error: $error\n$stack');
  });
}

/// RSS 后台检测的 Dart 入口：应用未运行时，系统定时任务拉起一个无界面引擎，
/// 按名字执行本函数（安卓 `DartEntrypoint` / 鸿蒙 `DartExecutor` 都只认根库
/// `package:nexhub/main.dart` 里的顶层函数，所以必须写在这里）。
///
/// 必须保留 [pragma]：没有它 release 构建会把本函数裁掉，原生按名字找不到。
@pragma('vm:entry-point')
void rssBackgroundDispatcher() {
  installRssBackgroundDispatcher();
}
