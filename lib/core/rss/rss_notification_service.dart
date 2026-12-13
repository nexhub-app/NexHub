/// RSS 更新系统通知（OS 通知，-3）。
///
/// 封装 `flutter_local_notifications`：在支持的平台（Android / iOS / Linux / macOS）
/// 上发送 RSS 更新 OS 通知；**平台降级**——Web 与 Windows 无官方后端，跳过 OS 通知、
/// 仅保留应用内未读 badge（与 `RssUpdateChecker` 既有「不依赖 flutter_local_notifications」
/// 的设计一致，避免 Windows 上初始化崩溃）。
///
/// 通知只在这里经插件发出，前提是本 isolate 是界面所在的那个（应用在前台或
/// 进程仍存活）。应用未运行时由原生侧按同一份 [RssNotificationContent] 兜底发，
/// 见 rss_background.dart。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';

import '../../generated/app_localizations.dart';
import '../platform/platform_service.dart';
import '../settings/general_settings.dart';
import 'rss_notification_content.dart';
import 'rss_update_checker.dart';

/// RSS 更新系统通知服务（单例）。
class RssNotificationService {
  RssNotificationService._();
  static final RssNotificationService instance = RssNotificationService._();

  /// 通知渠道 id；后台检测的原生通知共用同一个渠道，用户只看到一个开关。
  static const String _channelId = 'rss_updates';

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  /// 界面语言文案的提供方，由 app 层在首帧后登记。
  static AppLocalizations Function()? l10nProvider;

  /// 点击通知后待处理的跳转目标（`rss` / `rss:<feedId>` /
  /// `rss-item:<feedId>|<url>`），取走即清空。
  static String? _pendingRoute;

  /// 上一次被消费的跳转目标及其时间：冷启动时插件可能把同一次点击先后
  /// 经「启动详情」和「点击回调」各送一遍，靠它去重。
  static String? _lastConsumedRoute;
  static DateTime? _lastConsumedAt;

  /// RSS 更新系统通知（OS 通知）。
  ///
  /// 封装 `flutter_local_notifications`：在支持的平台（Android / iOS / Linux /
  /// macOS）上发送 RSS 更新 OS 通知；**平台降级**——Web 与 Windows 无
  /// 官方后端，跳过 OS 通知、仅保留应用内未读 badge（与 `RssUpdateChecker`
  /// 既有「不依赖 flutter_local_notifications」的设计一致，避免 Windows 上
  /// 初始化崩溃）。
  bool get _supported => !kIsWeb && !PlatformService.instance.isWindows;

  /// 隐私「隐藏通知内容」开启时，通知不显示文章标题与条数。
  bool get hideContent =>
      GeneralSettingsStore.instance.settings.hideNotificationContent;

  /// 当前界面语言的通知文案。
  ///
  /// 优先级：app 层登记的界面语言 → 应用内语言设置（Hive `settings` 盒的
  /// `app_locale`，主 isolate 已打开；后台 isolate 按需打开）→ 系统语言。
  Future<AppLocalizations> l10n() async {
    try {
      final AppLocalizations? fromContext = l10nProvider?.call();
      if (fromContext != null) return fromContext;
    } on Object {
      // 界面还没就绪：继续按语言设置解析。
    }
    final Locale? override = await _localeOverride();
    return lookupAppLocalizations(
      supportedL10nLocale(override ?? PlatformDispatcher.instance.locale),
    );
  }

  Future<Locale?> _localeOverride() async {
    const String boxName = 'settings';
    try {
      if (!Hive.isBoxOpen(boxName)) {
        // 后台 isolate：与主 isolate 用同一份应用文档目录。
        final String dir = (await getApplicationDocumentsDirectory()).path;
        await Hive.initFlutter(dir);
        await Hive.openBox<dynamic>(boxName);
      }
      final Object? raw = Hive.box<dynamic>(boxName).get('app_locale');
      return switch (raw) {
        'zh' => const Locale('zh'),
        'en' => const Locale('en'),
        _ => null,
      };
    } on Object {
      return null;
    }
  }

  /// 初始化通知插件与 Android 通知渠道。无后端平台安全跳过。
  Future<void> init() async {
    if (!_supported || _initialized) return;
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(),
      macOS: DarwinInitializationSettings(),
      linux: LinuxInitializationSettings(defaultActionName: '打开'),
      // 鸿蒙：插件强制要求提供该平台设置，否则 initialize 抛参数错误。
      ohos: OhosInitializationSettings('app_icon'),
    );
    try {
      await _plugin.initialize(
        settings,
        onDidReceiveNotificationResponse: _onNotificationResponse,
      );
      final AndroidFlutterLocalNotificationsPlugin? android = _plugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      final l10n = await this.l10n();
      await android?.createNotificationChannel(
        AndroidNotificationChannel(
          _channelId,
          l10n.rssNotificationsTitle,
          description: l10n.rssNotificationChannelDesc,
          importance: Importance.defaultImportance,
        ),
      );
      _initialized = true;
      // 点通知冷启动：鸿蒙分支的插件不会补发点击回调，主动查一次启动详情。
      final NotificationAppLaunchDetails? launch =
          await _plugin.getNotificationAppLaunchDetails();
      if (launch != null && launch.didNotificationLaunchApp) {
        _queueRoute(launch.notificationResponse?.payload);
      }
    } catch (e, st) {
      debugPrint('RssNotificationService.init failed: $e\n$st');
    }
  }

  /// 请求通知权限（Android 13+ 显式请求；iOS/macOS 在初始化时已触发）。
  /// 返回是否获权；无后端平台返回 false。
  Future<bool> requestPermission() async {
    if (!_supported) return false;
    try {
      final android = _plugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      final granted = await android?.requestNotificationsPermission();
      if (granted != null) return granted;
      // 鸿蒙：插件同样是显式授权模型，未请求时通知不会弹出。
      final ohos = _plugin.resolvePlatformSpecificImplementation<
          OhosFlutterLocalNotificationsPlugin>();
      final bool? ohosGranted = await ohos?.requestNotificationsPermission();
      return ohosGranted ?? true;
    } catch (e, st) {
      debugPrint('RssNotificationService.requestPermission failed: $e\n$st');
      return false;
    }
  }

  /// 一轮检测的新条目：**每条文章一条通知**，点击直达该文章。
  ///
  /// 返回是否至少发出了一条——一条都没发出去时原生侧会按同一份内容兜底再发。
  /// 无后端 / 未初始化 / 没有新条目时返回 false。
  Future<bool> showNewItems(List<RssNewItem> items) async {
    if (!_supported || !_initialized || items.isEmpty) return false;
    final l10n = await this.l10n();
    final List<RssItemNotification> notifications = buildRssItemNotifications(
      items,
      l10n: l10n,
      hideContent: hideContent,
    );
    if (notifications.isEmpty) return false;
    bool shown = false;
    for (final RssItemNotification n in notifications) {
      if (await _showOne(n, l10n)) shown = true;
    }
    return shown;
  }

  Future<bool> _showOne(RssItemNotification n, AppLocalizations l10n) async {
    try {
      await _plugin.show(
        // 每篇文章一个 id（跨 isolate 稳定）：各占一行，重复检测覆盖自己那条。
        n.id,
        n.title,
        n.body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            l10n.rssNotificationsTitle,
            channelDescription: l10n.rssNotificationChannelDesc,
            importance: Importance.defaultImportance,
            // 单条通知：标题可能被系统截断，展开显示完整文案。
            styleInformation: BigTextStyleInformation(
              n.body,
              contentTitle: n.title,
            ),
          ),
          iOS: const DarwinNotificationDetails(),
          macOS: const DarwinNotificationDetails(),
          linux: const LinuxNotificationDetails(),
          // 鸿蒙：slotType 为必填位参数，缺失时原生侧拿不到通知槽位，
          // show 会失败（消息体也只带 platformSpecifics=null）。
          // 用「服务提醒」槽位（LEVEL_DEFAULT：状态栏图标 + 提示音）而不是
          // 「内容资讯」（LEVEL_MIN：无图标无音，等同于静默），与安卓 DEFAULT
          // 渠道同档；后台检测的原生通知也用同一个槽位。
          ohos: OhosNotificationDetails(
            OhosNotificationSlotType.SERVICE_INFORMATION,
            slotDesc: l10n.rssNotificationChannelDesc,
          ),
        ),
        payload: n.route,
      );
      return true;
    } catch (e, st) {
      debugPrint('RssNotificationService.showNewItems failed: $e\n$st');
      return false;
    }
  }

  static void _onNotificationResponse(NotificationResponse response) {
    _queueRoute(response.payload);
    onRouteQueued?.call();
  }

  /// 用户点了通知、跳转目标入队后的回调；app 层登记它以便应用在运行时
  /// 立刻打开目标页（冷启动的那一次不走这里，由首帧统一消费）。
  static void Function()? onRouteQueued;

  static void _queueRoute(String? route) {
    if (route == null || route.isEmpty) return;
    _pendingRoute = route;
  }

  /// 取走「点击了 RSS 通知」的跳转目标（一次性消费）。
  ///
  /// 与上一次消费相同、且相隔不足几秒的视为同一次点击的重复投递，返回 null。
  static String? takePendingRoute() {
    final String? route = _pendingRoute;
    _pendingRoute = null;
    if (route == null) return null;
    final DateTime? lastAt = _lastConsumedAt;
    if (route == _lastConsumedRoute &&
        lastAt != null &&
        DateTime.now().difference(lastAt).inSeconds < 10) {
      return null;
    }
    _lastConsumedRoute = route;
    _lastConsumedAt = DateTime.now();
    return route;
  }
}
