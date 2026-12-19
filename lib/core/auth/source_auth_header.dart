/// 根据源 `comments.login` 声明，构建受保护请求应附加的 Authorization 头。
///
/// 返回 null 表示无需附加（仅靠 HttpFetcher 自动注入的 Cookie，如 sessionid）。
/// 完全由源配置驱动，不写死任何站点逻辑：
/// - `sendTokenAs: "bearer"` → `Authorization: Bearer <checkCookie 对应 Cookie 值>`。
/// - `sendTokenAs: "key"` → `Authorization: <authScheme 默认 Key> <SourceKeyStore 中手动填写的 apiKey>`。
///
/// [SourceAuthManager]（登录态探测）与 [ScriptResolver]（meta 协议预取）共用本函数，
/// 避免鉴权头拼接逻辑在两处漂移。
library;

import '../models/plugin_config.dart';
import '../scraper/http_fetcher.dart';
import '../services/config_loader.dart';
import 'source_key_store.dart';

Map<String, String>? sourceAuthHeader(PluginConfig source) {
  final login = source.comments?.login;
  if (login == null) return null;
  final mode = login.sendTokenAs;
  if (mode == 'bearer') {
    final ck = login.checkCookie;
    if (ck == null || ck.isEmpty) return null;
    // 网页登录可能落在当前激活镜像域（切镜像后登录页在镜像 host）：声明域取
    // 不到时回退镜像 host，与 SourceAuthManager 判定登录态的 host 集合一致。
    final mirrorHost =
        Uri.tryParse(ConfigLoader.instance.getActiveMirror(source))?.host ??
            '';
    final token = HttpFetcher.instance.cookieValue(source.site.domain, ck) ??
        (mirrorHost.isEmpty
            ? null
            : HttpFetcher.instance.cookieValue(mirrorHost, ck));
    if (token == null || token.isEmpty) return null;
    return <String, String>{'Authorization': 'Bearer $token'};
  } else if (mode == 'key') {
    final param = login.apiKeyParam ?? 'apiKey';
    final apiKey = SourceKeyStore.get(source.id, param);
    if (apiKey == null || apiKey.isEmpty) return null;
    final scheme = login.authScheme ?? 'Key';
    return <String, String>{'Authorization': '$scheme $apiKey'};
  }
  return null;
}
