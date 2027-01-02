import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/widgets.dart';

import '../../features/sources/presentation/source_import_screen.dart';
import 'app_navigator.dart';
import 'app_page_route.dart';

/// 官网「导入」深链接收：`nexhub://import/source?url=<源 JSON 地址>`。
///
/// 仅接收 http/https 源地址，交给 [SourceImportScreen] 复用既有 URL 导入
/// 预览 / 勾选 / 保存流程；OAuth 回调 `nexhub://oauth/callback` 由 WebView
/// 自行截获，这里不处理。
class DeepLinkService {
  DeepLinkService._();

  static final DeepLinkService instance = DeepLinkService._();

  final AppLinks _appLinks = AppLinks();
  StreamSubscription<Uri?>? _subscription;
  Uri? _pending;

  void start() {
    if (_subscription != null) return;
    try {
      _subscription = _appLinks.uriLinkStream.listen(
        _handle,
        onError: (Object error) {
          // 不支持深链的平台（如鸿蒙当前无 app_links 实现）只记日志，
          // 不能影响应用启动。
        },
      );
      _appLinks.getInitialLink().then(_handle).catchError((Object _) {});
    } on Object {
      // 同上：平台未实现时静默降级。
    }
  }

  void dispose() {
    _subscription?.cancel();
    _subscription = null;
  }

  /// 首帧后或完成首次引导后调用：消费冷启动时暂存的深链。
  void flushPending() {
    final Uri? pending = _pending;
    if (pending == null) return;
    _pending = null;
    _handle(pending);
  }

  void _handle(Uri? uri) {
    if (uri == null || !_isImportLink(uri)) return;
    final String? url = uri.queryParameters['url'];
    if (url == null || url.trim().isEmpty) return;
    final Uri parsed;
    try {
      parsed = Uri.parse(url.trim());
    } on Object {
      return;
    }
    if (parsed.scheme != 'http' && parsed.scheme != 'https') return;
    final NavigatorState? navigator = AppNavigator.navigator;
    if (navigator == null) {
      _pending = uri;
      WidgetsBinding.instance.addPostFrameCallback((_) => flushPending());
      return;
    }
    navigator.push(
      AppPageRoute<void>(
        builder: (_) => SourceImportScreen(initialUrl: url.trim()),
      ),
    );
  }

  bool _isImportLink(Uri uri) {
    if (uri.scheme != 'nexhub') return false;
    return uri.host == 'import';
  }
}
