/// 搜索翻页能力判定（原生源与书源两种配置形态的统一入口）。
///
/// 搜索界面只有确认「该源支持翻页」才会滚动触底追加下一页；否则会对不支持
/// 分页的源重复拉同一页。两种源的声明位置不同：
/// - 原生源：`routes.<search>` 的 URL 模板里带 `{page}`；
/// - 书源（legado 格式）：路由 URL 恒为空，能力在
///   `selectors['xiaoshuo']['searchUrl']` 的 `{{page}}` 模板里（也支持
///   `{{page-1}}` 这类算术写法）。旧实现只看路由 URL，书源因此被恒定判为
///   不可翻页，搜索永远只取第 1 页。
library;

import '../models/plugin_config.dart';

/// 单/双花括号都认，允许 `page` 后跟算术表达式。
final RegExp _pagedPlaceholder = RegExp(
  r'\{\{?\s*page\b',
  caseSensitive: false,
);

bool _pagedUrl(String url) => _pagedPlaceholder.hasMatch(url);

/// 该源是否声明了搜索翻页占位符。
bool sourceSupportsSearchPaging(PluginConfig source) {
  for (final route in source.routes.entries) {
    if (route.key.toLowerCase().contains('search') &&
        _pagedUrl(route.value.url)) {
      return true;
    }
  }
  final xiaoshuo = source.selectors?['xiaoshuo'];
  if (xiaoshuo is Map) {
    final searchUrl = xiaoshuo['searchUrl'];
    if (searchUrl is String && _pagedUrl(searchUrl)) return true;
  }
  return false;
}
