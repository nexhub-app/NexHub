/// 书源事件回调（legado `SourceCallBack`）的宿主侧效果消费。
///
/// 脚本里的 `java.open(name, url, title, origin)` / `java.copyText(text)`
/// 只产生请求；界面动作由本文件统一落地（对齐 md3 `RssJsExtensions.open`）：
/// - `login`：origin 指定源（缺省当前源）的登录入口；
/// - `search`：以 title 为关键字搜索，origin 限定搜索范围；
/// - `explore`：origin 指定源（缺省当前源）的发现页，url 为初始分类；
/// - `sort`/`rss`：RSS 专属，书源场景忽略。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/models/plugin_config.dart';
import '../../../core/navigation/app_navigator.dart';
import '../../../core/navigation/app_page_route.dart';
import '../../../core/services/source_repository.dart';
import '../../../core/utils/app_log.dart';
import '../../../core/widgets/module_source_search_screen.dart';
import '../model/rule_review.dart';
import '../../../generated/app_localizations.dart';
import '../../manga/presentation/manga_online_list_screen.dart';
import '../../media/presentation/media_online_list_screen.dart';
import '../../novel/presentation/novel_online_list_screen.dart';
import '../model/source_callback_result.dart';
import 'shuyuan_login_dialog.dart';

/// 已打开的登录路由（源 id）：`java.open('login')` 的重复调用去重依据。
final Set<String> _openLoginRoutes = <String>{};

/// 发现页选项 action / 源内嵌页面桥登记的界面跳转请求的执行器。
///
/// 这两类脚本没有 [SourceCallbackResult] 那样的调用方界面，`java.open` /
/// `java.searchBook` 请求由引擎在求值结束后经此钩子落地；默认复用事件回调
/// 的效果消费，测试可替换。
Future<void> Function(
  PluginConfig source,
  List<Map<String, String>> openRequests,
) shuyuanOpenRequestsHandler = defaultShuyuanOpenRequestsHandler;

Future<void> defaultShuyuanOpenRequestsHandler(
  PluginConfig source,
  List<Map<String, String>> openRequests,
) async {
  if (openRequests.isEmpty) return;
  // 导航器位于 Provider 之下：与验证码弹窗同一取法。
  final navigator = AppNavigator.navigator;
  final context = navigator?.overlay?.context ?? navigator?.context;
  if (context == null || !context.mounted) {
    AppLog.instance.w('[书源回调] 无可用界面上下文，丢弃 open 请求：'
        '${openRequests.map((r) => r['name'] ?? '').join(',')}');
    return;
  }
  await drainShuyuanCallbackEffects(
    context,
    source,
    SourceCallbackResult(runDefault: true, openRequests: openRequests),
  );
}

/// 消费一次回调产生的界面效果（剪贴板 + 打开的页面）。
Future<void> drainShuyuanCallbackEffects(
  BuildContext context,
  PluginConfig source,
  SourceCallbackResult result,
) async {
  if (result.copiedTexts.isNotEmpty) {
    // legado 每次 `java.copyText(...)` 立即写剪贴板：按调用顺序逐个提交，
    // 而不是只取最后一次（审计 X18）。最终值与最后一次一致。
    for (final text in result.copiedTexts) {
      await Clipboard.setData(ClipboardData(text: text));
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context).shareCopied)),
    );
  }
  if (result.openRequests.isEmpty || !context.mounted) return;
  final SourceRepository repo = context.read<SourceRepository>();
  // legado（审计 X19）：每次 `java.open` 在脚本线程立即 `launch(IO)`——
  // 各请求独立并发，登录等交互动作不阻塞后续 open/search/explore。
  // 旧实现顺序 await，一次 login 弹窗会把同脚本后续动作全部押后。
  for (final Map<String, String> req in result.openRequests) {
    if (!context.mounted) return;
    final String name = (req['name'] ?? '').trim();
    final String url = (req['url'] ?? '').trim();
    final String title = (req['title'] ?? '').trim();
    final String origin = (req['origin'] ?? '').trim();
    switch (name) {
      case 'login':
        final PluginConfig target = _findTarget(repo, source, origin);
        // legado `SourceLoginJsExtensions.open`：同一源的登录页只保留一个
        // 路由实例，重复 open 直接复用当前页（脚本常在一次求值里多次触发）。
        if (!_openLoginRoutes.add(target.id)) {
          AppLog.instance.d('[书源回调] 登录页已打开，忽略重复 open(login): ${target.id}');
          continue;
        }
        // 独立任务：弹窗生命周期不阻塞其余 open 动作。
        unawaited(() async {
          try {
            await showShuyuanLogin(context, target);
          } catch (e) {
            AppLog.instance.w('[书源回调] open(login) 失败: $e');
          } finally {
            _openLoginRoutes.remove(target.id);
          }
        }());
      case 'search':
        // md3：title 为空时 search 分支不执行。
        if (title.isEmpty) continue;
        // `java.searchBook(key, searchTitle)` 没有 origin：按 searchTitle
        // 解析搜索范围。
        final String scope =
            origin.isNotEmpty ? origin : originOfSearchTitle(repo, url);
        _openSearch(context, repo, source, scope, title);
      case 'explore':
        final PluginConfig target = _findTarget(repo, source, origin);
        _openExplore(context, target, url, title);
      case 'sort':
      case 'rss':
        AppLog.instance.i('[书源回调] 忽略 RSS 专属 open($name)');
      default:
        AppLog.instance.w('[书源回调] 未知 open 动作: $name');
    }
  }
}

/// md3：`origin?.let { getBookSource(o) } ?: 当前源`。
PluginConfig _findTarget(
  SourceRepository repo,
  PluginConfig current,
  String origin,
) {
  if (origin.isEmpty) return current;
  for (final PluginConfig c in repo.all) {
    if (_sameBaseUrl(c.site.baseUrl, origin)) return c;
  }
  return current;
}

bool _sameBaseUrl(String a, String b) =>
    a.replaceAll(RegExp(r'/+$'), '') == b.replaceAll(RegExp(r'/+$'), '');

/// legado `SourceHelp.searchBookSource`：`java.searchBook` 的 searchTitle 形如
/// `书源名::bookSourceUrl`，也可只有书源名或只有 `::bookSourceUrl`。返回
/// 命中源的 bookSourceUrl；解析不出返回空串（搜索页让用户自选源）。
@visibleForTesting
String originOfSearchTitle(SourceRepository repo, String searchTitle) {
  final raw = searchTitle.trim();
  if (raw.isEmpty) return '';
  final sep = raw.indexOf('::');
  final name = (sep < 0 ? raw : raw.substring(0, sep)).trim();
  final origin = sep < 0 ? '' : raw.substring(sep + 2).trim();
  if (origin.isNotEmpty) return origin;
  if (name.isEmpty) return '';
  for (final PluginConfig c in repo.all) {
    final Object? xiaoshuo = c.selectors?['xiaoshuo'];
    if (xiaoshuo is Map && '${xiaoshuo['bookSourceName'] ?? ''}' == name) {
      return c.site.baseUrl;
    }
  }
  return '';
}

/// 搜索页：origin 命中时只勾选该源（md3 searchScope），否则交给用户选择。
void _openSearch(
  BuildContext context,
  SourceRepository repo,
  PluginConfig current,
  String origin,
  String keyword,
) {
  PluginConfig? scope;
  if (origin.isNotEmpty) {
    for (final PluginConfig c in repo.all) {
      if (_sameBaseUrl(c.site.baseUrl, origin)) {
        scope = c;
        break;
      }
    }
  }
  final AppLocalizations l10n = AppLocalizations.of(context);
  Navigator.of(context).push(
    AppPageRoute<void>(
      builder: (_) => ModuleSourceSearchScreen(
        sourceType: (scope ?? current).type,
        title: l10n.search,
        initialQuery: keyword,
        startSingle: scope != null,
        initialSourceId: scope?.id,
        onItemTap: (item, heroTag) =>
            AppNavigator.openContentDetail(context, item: item, heroTag: heroTag),
      ),
    ),
  );
}

/// 发现页：按源类型路由到对应模块的在线列表；url 为空时落在源首页。
void _openExplore(
  BuildContext context,
  PluginConfig target,
  String url,
  String title,
) {
  final String? categoryUrl = url.isEmpty ? null : url;
  final String? categoryTitle = title.isEmpty ? null : title;
  final Widget page;
  switch (target.type) {
    case SourceType.mangaSource:
      page = MangaOnlineListScreen(
        initialSource: target,
        initialCategoryUrl: categoryUrl,
        initialCategoryTitle: categoryTitle,
      );
    case SourceType.novelSource:
      page = NovelOnlineListScreen(
        initialSource: target,
        initialCategoryUrl: categoryUrl,
        initialCategoryTitle: categoryTitle,
      );
    case SourceType.animeSource:
    case SourceType.videoSource:
    case SourceType.audioSource:
      page = MediaOnlineListScreen(
        initialSource: target,
        initialCategoryUrl: categoryUrl,
        initialCategoryTitle: categoryTitle,
      );
  }
  Navigator.of(context).push(AppPageRoute<void>(builder: (_) => page));
}

/// 书源是否声明了自定义按钮（md3 `BookSource.customButton`）。
bool shuyuanHasCustomButton(PluginConfig source) {
  final Object? xiaoshuo = source.selectors?['xiaoshuo'];
  return xiaoshuo is Map && xiaoshuo['customButton'] == true;
}

/// 书源声明的段评规则（`selectors['xiaoshuo'].ruleReview`），未声明返回 null。
///
/// 兼容对象与 JSON 字符串两种形态（部分源把整段规则存成字符串）。
ReviewRule? shuyuanReviewRule(PluginConfig source) {
  final Object? xiaoshuo = source.selectors?['xiaoshuo'];
  if (xiaoshuo is! Map) return null;
  final Object? raw = xiaoshuo['ruleReview'];
  try {
    if (raw is Map) {
      return ReviewRule.fromJson(Map<String, dynamic>.from(raw.cast<Object?, Object?>()));
    }
    if (raw is String && raw.trim().isNotEmpty) {
      final Object? decoded = jsonDecode(raw);
      if (decoded is Map) {
        return ReviewRule.fromJson(
            Map<String, dynamic>.from(decoded.cast<Object?, Object?>()));
      }
    }
  } catch (_) {}
  return null;
}

/// 书源是否可展示段评面板（声明了列表地址 + 内容规则）。
bool shuyuanHasReviewRule(PluginConfig source) =>
    shuyuanReviewRule(source)?.hasList ?? false;

/// 书源是否开启事件监听（md3 `BookSource.eventListener`）。
bool shuyuanHasEventListener(PluginConfig source) {
  final Object? xiaoshuo = source.selectors?['xiaoshuo'];
  return xiaoshuo is Map && xiaoshuo['eventListener'] == true;
}
