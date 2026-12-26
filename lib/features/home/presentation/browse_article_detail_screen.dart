/// RSS article detail reader (Browse -> RSS -> feed detail -> article).
///
/// Renders the article HTML body in-app via [flutter_html] instead of stripping
/// tags to plain text. Supports reading settings (font size / line height /
/// night mode / justify / paragraph spacing / content width) persisted through
/// [ArticleReadingPreferencesNotifier]. A top-bar button triggers on-demand
/// full-text fetch from the source website.
///
/// 订阅开着「自动抓取全文」时（[BrowseArticleDetailScreen.autoFetchFullText]），
/// 打开 / 翻到的文章本地还没有正文就自动抓一次，抓到直接显示出来。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/article/article_font_loader.dart';
import '../../../core/navigation/app_page_route.dart';
import '../../../core/article/article_reading_preferences.dart';
import '../../../core/settings/general_settings.dart';
import '../../../core/rss/rss_feed.dart';
import '../../../core/rss/rss_article_store.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/reader_tokens.dart';
import '../../../core/utils/app_haptics.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/scrolling_title.dart';
import '../../../core/widgets/translatable_text.dart';
import '../../../core/widgets/source_image.dart';
import '../../../features/rss/presentation/rss_image_actions.dart';
import '../../../features/rss/presentation/rss_image_gallery.dart';
import '../../../features/rss/presentation/rss_inline_video_player.dart';
import '../../../features/rss/presentation/rss_video_player.dart'
    show isDirectMediaUrl, RssVideoPlayer;
import '../../browser/presentation/http_browser_screen.dart';
import '../../rss/presentation/rss_podcast_player.dart';
import '../../../core/widgets/app_glass_bar.dart';

/// Single RSS article detail reader page.
class BrowseArticleDetailScreen extends StatefulWidget {
  final RssItem item;

  /// 订阅源 ID（按需拉取网站解析用）。来自搜索/收藏等非订阅入口时为 null，
  /// 此时顶栏隐藏「拉取网站解析」按钮。
  final String? feedId;

  /// 上下篇导航上下文：来源列表页的全部条目与当前条目下标。
  /// 列表长度 ≤ 1 时不显示底部「上一篇 / 下一篇」导航条。
  final List<RssItem> contextItems;
  final int contextIndex;

  /// 所在订阅是否开着「自动抓取全文」：打开 / 翻到的文章本地还没有正文时
  /// 自动抓一次并显示。收藏页等拿不到订阅设置的入口不传（只读缓存正文）。
  final bool autoFetchFullText;

  const BrowseArticleDetailScreen({
    super.key,
    required this.item,
    this.feedId,
    this.contextItems = const <RssItem>[],
    this.contextIndex = -1,
    this.autoFetchFullText = false,
  });

  @override
  State<BrowseArticleDetailScreen> createState() =>
      _BrowseArticleDetailScreenState();
}

class _BrowseArticleDetailScreenState extends State<BrowseArticleDetailScreen> {
  late RssItem _item;
  bool _fetching = false;
  late int _navIndex;

  /// 自动抓全文进行中（页面顶部细进度条）。
  bool _autoFetching = false;

  /// 最近一次自动抓全文的序号：翻篇后，上一篇那次抓完的结果不再往页面上贴。
  int _autoFetchJob = 0;

  /// 进度条最多显示这么久：慢站不让它一直转，正文晚点抓到仍会显示出来。
  static const Duration _kAutoFetchIndicatorMax = Duration(seconds: 15);
  Timer? _autoFetchHideTimer;

  /// 文章翻页控制器：一页一篇。
  ///
  /// 横向模式下 PageView 自己跟手——拖动时**当前页与相邻页同屏可见**，正是
  /// 「滑动时能同时看见这一章和上一章 / 下一章」的效果。纵向模式的页内还要
  /// 竖向滚动，PageView 不接管手势，改由越界拖动触发 [animateToPage]。
  late final PageController _pageCtrl =
      PageController(initialPage: _initialPage);

  int get _initialPage => widget.contextIndex >= 0 ? widget.contextIndex : 0;

  /// 可翻的页数：没有上下文列表时只有当前这一篇。
  int get _pageCount => widget.contextItems.isEmpty
      ? 1
      : widget.contextItems.length;

  RssItem _itemAt(int index) {
    final List<RssItem> items = widget.contextItems;
    if (items.isEmpty || index < 0 || index >= items.length) return _item;
    final RssItem raw = items[index];
    // 带上离线缓存 / 已抓取的正文：列表项本身只有摘要，正文在文章库里。
    final String? content =
        RssArticleStore.instance.getContent(_effectiveFeedId, raw) ??
            raw.content;
    return content == null ? raw : raw.copyWith(content: content);
  }

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    _navIndex = widget.contextIndex;
    // 一进页面就算读过（包括从通知直达、没经过列表的入口）。
    unawaited(RssArticleStore.instance.markRead(_effectiveFeedId, _item));
    unawaited(_autoFetchFullText());
  }

  @override
  void dispose() {
    _autoFetchHideTimer?.cancel();
    _pageCtrl.dispose();
    super.dispose();
  }

  /// 当前文章的缓存键 feedId（无订阅入口时用 adhoc，仅影响离线缓存归档）。
  String get _effectiveFeedId =>
      (widget.feedId == null || widget.feedId!.isEmpty)
          ? 'adhoc'
          : widget.feedId!;

  /// 翻到某一页（PageView 带动画，滑动过程中两页同时可见）。
  void _jumpToPage(int index) {
    if (index < 0 || index >= _pageCount) return;
    if (!_pageCtrl.hasClients) return;
    _pageCtrl.animateToPage(
      index,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  /// 翻页完成：更新当前文章，并把「刚读完的」与「新看到的」都标为已读。
  void _onPageChanged(int index) {
    final String feedId = _effectiveFeedId;
    unawaited(RssArticleStore.instance.markRead(feedId, _item));
    final RssItem next = _itemAt(index);
    unawaited(RssArticleStore.instance.markRead(feedId, next));
    if (!mounted) return;
    setState(() {
      _item = next;
      _navIndex = index;
    });
    unawaited(_autoFetchFullText());
  }

  /// 上一篇 / 下一篇（越界时不动）。
  void _goPrev() {
    if (_navIndex > 0) _jumpToPage(_navIndex - 1);
  }

  void _goNext() {
    if (_navIndex >= 0 && _navIndex < _pageCount - 1) {
      _jumpToPage(_navIndex + 1);
    }
  }

  String _formatDate(DateTime? dt) {
    if (dt == null) return '-';
    return GeneralSettingsStore.instance.settings.dateFormat.format(
      dt,
      withTime: true,
    );
  }

  Future<void> _openInBrowser(
      BuildContext context, AppLocalizations l10n) async {
    try {
      await launchUrl(Uri.parse(_item.url),
          mode: LaunchMode.externalApplication);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.loadFailed)),
        );
      }
    }
  }

  /// 按文章页地址把相对/协议相对地址绝对化（封面与画廊 rel 解析共用）。
  String _abs(String raw, String pageUrl) {
    final Uri? base = Uri.tryParse(pageUrl);
    if (base == null) return raw;
    return base.resolve(raw).toString();
  }

  /// 从 <img> 标签属性里挑出真图地址：优先懒加载属性（data-src /
  /// data-original / data-lazy-src），回退 src；跳过 data: 内联占位图。
  String? _pickImgUrl(Map<String, String> attrs) {
    for (final k in const [
      'data-src',
      'data-original',
      'data-lazy-src',
      'src',
    ]) {
      final v = attrs[k];
      if (v != null && v.isNotEmpty && !v.startsWith('data:')) return v;
    }
    return null;
  }

  /// 文章内链接点击：仅放行 http/https 外链，拦截 javascript:/data:/tel:/file:
  /// 等危险或不适配的 scheme。
  ///
  /// 此前两类写法会「点了没反应」（旧逻辑只看绝对地址，解析不出 scheme 就静默
  /// return，用户以为应用坏了）：
  /// - 协议相对地址 `//host/path` → 继承文章页协议补全；
  /// - 文档相对地址 `/path`、`./path` → 按文章页地址解析成绝对地址。
  /// 被拦截与打不开都给提示，不再静默吞掉。
  Future<void> _openLinkSafely(
      BuildContext context, String? url, String pageUrl) async {
    if (url == null || url.isEmpty) return;
    final Uri? resolved = _resolveUrl(url, pageUrl);
    final AppLocalizations l10n = AppLocalizations.of(context);
    if (resolved == null) {
      _toast(context, l10n.loadFailed);
      return;
    }
    final String scheme = resolved.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      _toast(context, l10n.rssLinkUnsupported);
      return;
    }
    try {
      await launchUrl(resolved, mode: LaunchMode.externalApplication);
    } on Object {
      _toast(context, l10n.loadFailed);
    }
  }

  /// 把 HTML 里的链接解析为绝对地址（协议相对与文档相对都覆盖）。
  Uri? _resolveUrl(String raw, String pageUrl) {
    final String s = raw.trim();
    if (s.isEmpty) return null;
    final Uri? base = Uri.tryParse(pageUrl);
    // 协议相对：//host/path → 继承文章页协议（缺省 https）。
    if (s.startsWith('//')) {
      return Uri.tryParse('${base?.scheme ?? 'https'}:$s');
    }
    final Uri? parsed = Uri.tryParse(s);
    if (parsed != null && parsed.hasScheme) return parsed;
    // 文档相对：必须参照文章页地址才解析得出绝对地址。
    if (base == null) return null;
    return base.resolve(s);
  }

  void _toast(BuildContext context, String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  /// 「更多操作」菜单里的一行。
  ///
  /// 不用 [ListTile]：弹出菜单给的是松散约束，ListTile 拿不到有限宽度会布局
  /// 报错；这里用最小宽度的 Row 就够。
  Widget _menuRow({required IconData icon, required String label}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Icon(icon, size: 20),
        const SizedBox(width: AppTokens.spaceMd),
        Text(label),
      ],
    );
  }

  /// 自动抓全文（按订阅开关 [BrowseArticleDetailScreen.autoFetchFullText]）。
  ///
  /// 本地已有正文（更新检测时已经抓好）就不抓。页面当前只有摘要的，抓到就
  /// 替换显示；feed 自带正文的不打断阅读——只后台缓存，供下次离线读。
  /// 失败不出声：摘要照常可读，要明确反馈用菜单里的「拉取网站解析」。
  Future<void> _autoFetchFullText() async {
    if (!widget.autoFetchFullText || _item.url.isEmpty) return;
    final RssArticleStore store = RssArticleStore.instance;
    try {
      await store.init();
    } on Object {
      return;
    }
    if (!mounted) return;
    final String feedId = _effectiveFeedId;
    final RssItem target = _item;
    final int job = ++_autoFetchJob;
    final bool summaryOnly = target.content == null;

    final String? cached = store.getContent(feedId, target);
    if (cached != null && cached.isNotEmpty) {
      _autoFetchHideTimer?.cancel();
      if (_autoFetching) setState(() => _autoFetching = false);
      if (summaryOnly) setState(() => _item = target.copyWith(content: cached));
      return;
    }

    // 只有「页面上现在是摘要」时才显示进度：feed 自带正文的抓取用户看不见。
    if (_autoFetching != summaryOnly) {
      setState(() => _autoFetching = summaryOnly);
    }
    _autoFetchHideTimer?.cancel();
    if (summaryOnly) {
      _autoFetchHideTimer = Timer(_kAutoFetchIndicatorMax, () {
        if (mounted && _autoFetchJob == job) {
          setState(() => _autoFetching = false);
        }
      });
    }

    bool ok = false;
    try {
      ok = await store.fetchFullText(feedId, target);
    } on Object {
      ok = false;
    }
    // 等待期间翻到别的文章了：这篇的结果已经进了文章库，翻回去自然会带上。
    if (!mounted || _autoFetchJob != job || !identical(_item, target)) return;
    _autoFetchHideTimer?.cancel();
    if (_autoFetching) setState(() => _autoFetching = false);
    if (!ok || !summaryOnly) return;
    final String? content = store.getContent(feedId, target);
    if (content == null || content.isEmpty) return;
    setState(() => _item = target.copyWith(content: content));
  }

  /// 按需拉取网站解析：抓取文章原站全文（启发式正文识别）并刷新正文。
  /// 成功/失败都有明确反馈（此前失败被静默吞掉，抓完还弹「正在抓取」）。
  Future<void> _fetchFull(BuildContext context, AppLocalizations l10n) async {
    if (_fetching) return;
    // 搜索/收藏等未带 feedId 的入口用伪 id 作缓存键（仅影响离线缓存归档，
    // 不影响本次展示），保证按钮在所有入口都可用。
    final String feedId = (widget.feedId == null || widget.feedId!.isEmpty)
        ? 'adhoc'
        : widget.feedId!;
    setState(() => _fetching = true);
    bool ok = false;
    try {
      ok = await RssArticleStore.instance.fetchFullText(feedId, _item);
      if (ok) {
        final String? content =
            RssArticleStore.instance.getContent(feedId, _item);
        if (content != null && mounted) {
          setState(() => _item = _item.copyWith(content: content));
        }
      }
    } finally {
      if (mounted) setState(() => _fetching = false);
    }
    if (!mounted || !context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(ok ? l10n.rssFetchSucceeded : l10n.loadFailed)),
      );
  }

  /// 纵向切换（上下滑动）的累计位移：正文滚到顶 / 底后继续拖动才生效。
  ///
  /// 用累计量而不是单次速度：`OverscrollNotification.overscroll` 每帧只报增量，
  /// 单帧值很小；累计到阈值才算「用户确实想翻篇」，也避免误触。
  static const double _kVerticalSwitchDistance = 96;
  double _overscroll = 0;

  bool _onScrollNotification(ScrollNotification n) {
    if (widget.contextItems.length <= 1 || _navIndex < 0) return false;
    if (n is OverscrollNotification) {
      // 只累计越界距离用于「要不要切篇」的判断，**不移动正文**：
      // 纵向平移会让下方/上方的内容露出来，看着像翻到了别的文章。
      _overscroll += n.overscroll;
      return false;
    }
    if (n is ScrollEndNotification) {
      final double pulled = _overscroll;
      _overscroll = 0;
      final bool canNext = _navIndex < widget.contextItems.length - 1;
      final bool canPrev = _navIndex > 0;
      // 延后到 layout 之后：这里切篇会 setState。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (pulled >= _kVerticalSwitchDistance && canNext) {
          _goNext();
        } else if (pulled <= -_kVerticalSwitchDistance && canPrev) {
          _goPrev();
        }
      });
    }
    return false;
  }

  /// 纵向模式：给一页包上越界检测。
  ///
  /// 页内列表要竖向滚动，所以 PageView 不接管手势；滚到顶 / 底后继续拖，
  /// 累计越界距离超阈值就翻到相邻页（翻页动画期间两页同屏可见）。
  Widget _withVerticalSwitch(Widget child) {
    if (_pageCount <= 1) return child;
    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: child,
    );
  }

  /// 文章附件区：音频（播客）走播放器，其余（视频/文件）以「打开附件」链接。
  Widget _buildEnclosureWidgets(
      BuildContext context, AppLocalizations l10n, RssItem item) {
    // 统一走 [RssEnclosure.isAudio]/[isVideo] 判定（含 MIME 缺失时按后缀归属），
    // 不再按 type 是否为 null 自造一套——否则 MIME 缺失的视频附件会被当音频。
    final audio = item.enclosures.where((e) => e.isAudio).toList();
    final video = item.enclosures.where((e) => e.isVideo).toList();
    final others =
        item.enclosures.where((e) => !e.isAudio && !e.isVideo).toList();

    final children = <Widget>[];
    if (audio.isNotEmpty) {
      children.add(RssPodcastPlayer(enclosures: audio, pageUrl: _item.url));
    }
    if (video.isNotEmpty) {
      children.add(
        Card(
          margin: const EdgeInsets.only(top: AppTokens.spaceMd),
          child: Padding(
            padding: const EdgeInsets.all(AppTokens.spaceMd),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const Icon(Icons.play_circle_rounded),
                    const SizedBox(width: AppTokens.spaceSm),
                    Text(l10n.rssAttachments,
                        style: Theme.of(context).textTheme.titleSmall),
                  ],
                ),
                const SizedBox(height: AppTokens.spaceSm),
                for (final enc in video)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.play_arrow_rounded),
                    title: Text(enc.title ?? enc.url),
                    subtitle: enc.type != null ? Text(enc.type!) : null,
                    onTap: () => _openVideo(context, enc.url),
                  ),
              ],
            ),
          ),
        ),
      );
    }
    if (others.isNotEmpty) {
      children.add(
        Card(
          margin: const EdgeInsets.only(top: AppTokens.spaceMd),
          child: Padding(
            padding: const EdgeInsets.all(AppTokens.spaceMd),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const Icon(Icons.attachment_rounded),
                    const SizedBox(width: AppTokens.spaceSm),
                    Text(l10n.rssAttachments,
                        style: Theme.of(context).textTheme.titleSmall),
                  ],
                ),
                const SizedBox(height: AppTokens.spaceSm),
                for (final enc in others)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.open_in_new_rounded),
                    title: Text(enc.title ?? enc.url),
                    subtitle: enc.type != null ? Text(enc.type!) : null,
                    onTap: () => _openAttachment(context, enc.url),
                  ),
              ],
            ),
          ),
        ),
      );
    }
    if (children.isEmpty) return const SizedBox.shrink();
    return Column(children: children);
  }

  Future<void> _openAttachment(BuildContext context, String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final AppLocalizations? l10n = AppLocalizations.of(context);
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (context.mounted && l10n != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.loadFailed)),
        );
      }
    }
  }

  /// 打开全屏图片画廊（图片查看器）。
  void _openGallery(
      BuildContext context, List<String> images, int index, String pageUrl) {
    if (images.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RssImageGallery(
          images: images,
          initialIndex: index,
          pageUrl: pageUrl,
        ),
      ),
    );
  }

  /// 打开视频：直链媒体走 media_kit 原生播放器；嵌入页（B站/YouTube
  /// 等 iframe 地址）走应用内置浏览器——内嵌 InAppWebView 在 Windows 桌面
  /// 极易白屏，且内置浏览器带外部回退、与应用浏览链路一致。
  void _openVideo(BuildContext context, String url) {
    if (isDirectMediaUrl(url)) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => RssVideoPlayer(
            url: url,
            title: _item.title,
            pageUrl: _item.url,
          ),
        ),
      );
    } else {
      Navigator.of(context).push(
        AppPageRoute<void>(
          builder: (_) => HttpBrowserScreen(initialUrl: url),
        ),
      );
    }
  }

  /// 从字体文件路径加载并注册字族（.ttf/.otf），渲染时经
  /// [ArticleReadingPreferences.customLoadedFontFamily] 间接引用。
  ///
  /// 加载逻辑与设置面板共用 [ensureArticleFontLoaded]：面板里刚换的字体，回到
  /// 文章页也能立刻生效（同一进程内只注册一次）。
  Future<void> _loadCustomFont(String path) => ensureArticleFontLoaded(path);

  /// 标题 h1-h6 样式：相对正文的倍数 × [ArticleReadingPreferences.titleFontScale]，
  /// 加粗 / 颜色 / 对齐可配（对齐小说阅读器标题排版）。
  Map<String, Style> _buildTitleStyles(
    ArticleReadingPreferences prefs,
    Color titleColor,
  ) {
    const List<double> scales = <double>[2.0, 1.5, 1.17, 1.0, 0.83, 0.67];
    final TextAlign? align = prefs.titleAlign == 1
        ? TextAlign.center
        : (prefs.titleAlign == 2 ? TextAlign.right : null);
    final Map<String, Style> out = <String, Style>{};
    for (var i = 0; i < scales.length; i++) {
      out['h${i + 1}'] = Style(
        fontSize: FontSize(prefs.fontSize * prefs.titleFontScale * scales[i]),
        fontWeight: prefs.titleBold ? FontWeight.bold : null,
        color: titleColor,
        textAlign: align,
      );
    }
    return out;
  }

  /// 从正文 HTML 提取所有图片地址（懒加载属性优先），按文章页地址绝对化
  /// （用于全屏画廊）。
  List<String> _extractImageUrls(String html, String pageUrl) {
    if (html.isEmpty) return const <String>[];
    final Uri? base = Uri.tryParse(pageUrl);
    final tags = RegExp(r'<img\b[^>]*>', caseSensitive: false).allMatches(html);
    final List<String> urls = <String>[];
    for (final t in tags) {
      final tag = t.group(0)!;
      String? best;
      for (final attr in const [
        'data-src',
        'data-original',
        'data-lazy-src',
        'src',
      ]) {
        final m = RegExp('$attr=["\']([^"\']+)["\']', caseSensitive: false)
            .firstMatch(tag);
        final v = m?.group(1);
        if (v != null && v.isNotEmpty && !v.startsWith('data:')) {
          best = v;
          break;
        }
      }
      if (best == null) continue;
      final abs = base != null ? base.resolve(best).toString() : best;
      // 视频地址不当图片：部分站点用 `<img src="xxx.mp4">` 承载视频帧，
      // 若放进图片画廊，点击只会打开图片查看器（视频被当图片、无法播放）。
      // 这类地址交给 [RssVideoPlayer] / 内置浏览器，而不是画廊。
      if (isDirectMediaUrl(abs)) continue;
      if (!urls.contains(abs)) urls.add(abs);
    }
    return urls;
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);

    return Consumer<ArticleReadingPreferencesNotifier>(
      builder: (BuildContext context,
          ArticleReadingPreferencesNotifier notifier, _) {
        final prefs = notifier.prefs;
        // 夜间模式同步应用的夜间模式：跟随应用主题（ThemeController），
        // 不再使用 RSS 独立的 isNightMode 开关。
        final bool isNight = Theme.of(context).brightness == Brightness.dark;
        // 背景：自定义背景色优先，否则背景预设；夜间向黑压暗（对齐小说）。
        final Color bgBase = prefs.customBgColor != null
            ? Color(prefs.customBgColor!)
            : ReaderTokens.bgPresets[prefs.bgPresetIndex
                .clamp(0, ReaderTokens.bgPresets.length - 1)];
        final Color bg = isNight
            ? Color.lerp(bgBase, Colors.black, ReaderTokens.nightDarkenFactor)!
            : bgBase;
        // 正文色：自定义文字色优先，否则按背景亮度自动黑/白。
        final Color textColor = prefs.customTextColor != null
            ? Color(prefs.customTextColor!)
            : (bg.computeLuminance() > 0.5 ? Colors.black87 : Colors.white);
        final Color metaColor = textColor.withValues(alpha: 0.7);
        final TextAlign? justify = prefs.justify ? TextAlign.justify : null;

        // 自定义字体文件：已选则 fire-and-forget 加载（幂等），渲染用注册字族。
        final String? fontPath = prefs.customFontPath;
        if (fontPath != null && fontPath.isNotEmpty) {
          unawaited(_loadCustomFont(fontPath));
        }

        final Color titleColor = prefs.titleColor != null
            ? Color(prefs.titleColor!)
            : (prefs.emphasisColor != null
                ? Color(prefs.emphasisColor!)
                : textColor);

        final Style baseStyle = Style(
          fontSize: FontSize(prefs.fontSize),
          lineHeight: LineHeight(prefs.lineHeight),
          color: textColor,
          textAlign: justify,
          fontFamily: prefs.fontFamily,
          letterSpacing: prefs.letterSpacing,
          fontWeight: prefs.fontBold ? FontWeight.bold : null,
          fontStyle: prefs.fontItalic ? FontStyle.italic : null,
          textDecoration: prefs.fontUnderline ? TextDecoration.underline : null,
          textDecorationColor: prefs.underlineColor != null
              ? Color(prefs.underlineColor!)
              : null,
          textDecorationStyle: prefs.underlineDashed
              ? TextDecorationStyle.dashed
              : TextDecorationStyle.solid,
          textDecorationThickness: prefs.underlineThickness,
          textShadow: prefs.shadow
              ? <Shadow>[
                  Shadow(
                    color: textColor.withValues(alpha: 0.5),
                    blurRadius: prefs.shadowBlur,
                    offset: Offset(prefs.shadowOffsetX, prefs.shadowOffsetY),
                  ),
                ]
              : null,
        );

        final Map<String, Style> htmlStyle = <String, Style>{
          'body': baseStyle.copyWith(
            margin: Margins.zero,
            padding: HtmlPaddings.only(
              inlineStart: prefs.margin,
              inlineEnd: prefs.margin,
            ),
          ),
          'p': baseStyle.copyWith(
            margin: Margins(bottom: Margin(prefs.paragraphSpacing)),
          ),
          // 标题 h1-h6：相对正文倍数 × titleFontScale，颜色/对齐/加粗可配。
          ..._buildTitleStyles(prefs, titleColor),
        };

        // 所有入口都可用：无 feedId 时以 adhoc 键抓取（不入订阅源离线缓存）。
        final bool canFetch = _item.url.isNotEmpty && !_fetching;

        return Scaffold(
          backgroundColor: bg,
          appBar: AppBar(
            // 长标题缓慢滚动显示，不再被省略号截断。
            title: ScrollingTitle(
              child: AutoTranslatedText(
                text: _item.title,
                kind: TranslatableTextKind.title,
                maxLines: 1,
                overflow: TextOverflow.visible,
              ),
            ),
            actions: <Widget>[
              // 阅读全文（打开原站）：最常用的操作，留在顶栏。
              AppIconButton(
                icon: Icons.open_in_browser_rounded,
                tooltip: l10n.articleDetailReadFull,
                compact: true,
                onPressed: () => _openInBrowser(context, l10n),
              ),
              // 不常用的收进「更多操作」：拉取网站解析、分享、复制链接。
              // 阅读设置已整体搬到「设置 → 阅读设置」，读文章时不再挂入口。
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert_rounded),
                tooltip: l10n.moreActions,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                iconSize: 22,
                onSelected: (String value) {
                  switch (value) {
                    case 'fetch':
                      _fetchFull(context, l10n);
                    case 'share':
                      unawaited(Share.share('${_item.title}\n${_item.url}'));
                    case 'copy':
                      unawaited(
                        Clipboard.setData(
                          ClipboardData(text: '${_item.title}\n${_item.url}'),
                        ),
                      );
                      _toast(context, l10n.copiedToClipboard);
                  }
                },
                itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                  if (canFetch || _fetching)
                    PopupMenuItem<String>(
                      value: 'fetch',
                      enabled: canFetch,
                      child: _menuRow(
                        icon: _fetching
                            ? Icons.hourglass_top_rounded
                            : Icons.cloud_download_rounded,
                        label: l10n.rssFetchWebsite,
                      ),
                    ),
                  PopupMenuItem<String>(
                    value: 'share',
                    child: _menuRow(
                      icon: Icons.share_rounded,
                      label: l10n.share,
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'copy',
                    child: _menuRow(
                      icon: Icons.link_rounded,
                      label: l10n.copyArticleLink,
                    ),
                  ),
                ],
              ),
            ],
          ),
          // 一页一篇：横向模式下 PageView 跟手拖动时，当前页与相邻页同时可见，
          // 这就是「滑动时能同时看见这一章和上一章 / 下一章」。
          body: Stack(
            children: <Widget>[
              PageView.builder(
                controller: _pageCtrl,
                scrollDirection:
                    prefs.verticalNav ? Axis.vertical : Axis.horizontal,
                // 纵向模式页内还要竖向滚动，PageView 不接管手势（越界翻页见
                // _withVerticalSwitch）。
                physics: prefs.verticalNav
                    ? const NeverScrollableScrollPhysics()
                    : const PageScrollPhysics(),
                itemCount: _pageCount,
                // 预建相邻页：滑动开始的那一刻邻页内容就已经在，才谈得上
                // 「同时看见这一章和上一章 / 下一章」。纵向模式不接管手势，无需预建。
                allowImplicitScrolling: !prefs.verticalNav,
                onPageChanged: _onPageChanged,
                itemBuilder: (BuildContext context, int index) =>
                    _buildArticlePage(
                      index,
                      context: context,
                      l10n: l10n,
                      prefs: prefs,
                      bg: bg,
                      metaColor: metaColor,
                      htmlStyle: htmlStyle,
                    ),
              ),
              // 自动抓全文进行中：顶部一条细进度条，不占布局，摘要照常可读。
              if (_autoFetching)
                const Align(
                  alignment: Alignment.topCenter,
                  child: LinearProgressIndicator(minHeight: 2),
                ),
            ],
          ),
        );
      },
    );
  }

  /// 一页 = 一篇文章。
  ///
  /// 相邻页由 PageView 一起构建：滑动过程中两页同时可见、各自独立滚动
  /// （`PageStorageKey` 记住每篇自己的位置）。
  Widget _buildArticlePage(
    int index, {
    required BuildContext context,
    required AppLocalizations l10n,
    required ArticleReadingPreferences prefs,
    required Color bg,
    required Color metaColor,
    required Map<String, Style> htmlStyle,
  }) {
    final RssItem item = _itemAt(index);
    final String html = item.content ?? item.description ?? '';
    final List<String> imgUrls = _extractImageUrls(html, item.url);
    // 每篇文章独立的滚动位置（PageStorageKey）：切回来还停在原处。
    final Widget list = ListView(
      key: PageStorageKey<String>('rss-article:${item.url}'),
      padding: context.contentPageInset(AppTokens.spaceLg),
      children: <Widget>[
              if (item.author != null || item.publishedAt != null)
                Row(
                  children: <Widget>[
                    if (item.author != null)
                      Expanded(
                        child: Text(
                            '${l10n.articleDetailAuthor}：${item.author}',
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(color: metaColor)),
                      ),
                    if (item.publishedAt != null)
                      AnimatedBuilder(
                        animation: GeneralSettingsStore.instance,
                        builder: (context, _) => Text(
                          '${l10n.articleDetailPublishedAt}：${_formatDate(item.publishedAt)}',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: metaColor),
                        ),
                      ),
                  ],
                ),
              if (item.author != null || item.publishedAt != null)
                const SizedBox(height: AppTokens.spaceMd),
              if (item.coverUrl != null)
                GestureDetector(
                  onTap: () =>
                      _openGallery(context,
                          <String>[_abs(item.coverUrl!, item.url)], 0, item.url),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                    // 封面同样走 SourceImage（带文章页 Referer + 重试）：
                    // AppCoverImage 无源配置时不注入 Referer，防盗链站点拿不到封面。
                    // 相对地址先按文章页地址绝对化，否则会被当成本地文件。
                    child: SourceImage(
                      url: _abs(item.coverUrl!, item.url),
                      fit: BoxFit.cover,
                      refererOverride: item.url.isNotEmpty ? item.url : null,
                    ),
                  ),
                ),
              if (item.coverUrl != null)
                const SizedBox(height: AppTokens.spaceMd),
              if (html.isNotEmpty)
                Center(
                  child: ConstrainedBox(
                    constraints:
                        BoxConstraints(maxWidth: prefs.contentMaxWidth),
                    child: Html(
                      data: html,
                      style: htmlStyle,
                      // 渲染时彻底丢弃危险/追踪标签（HTML 消毒）；
                      // iframe 不在此丢弃——改由下方 Extension 渲染为「播放视频」按钮，
                      // 否则嵌入视频（YouTube/B 站等）会被整段跳过无法播放。
                      doNotRenderTheseTags: const <String>{
                        'script',
                        'object',
                        'embed',
                        'form',
                      },
                      // 自定义标签渲染：正文图片改走 [SourceImage]，默认的
                      // `Image.network` 不带 Referer / UA，防盗链站点一律 403。
                      extensions: <HtmlExtension>[
                        TagExtension(
                          tagsToExtend: <String>{'img'},
                          builder: (ExtensionContext ext) => _HtmlImage(
                            src: _pickImgUrl(ext.attributes),
                            pageUrl: item.url,
                            images: imgUrls,
                          ),
                        ),
                        // <video> 标签：flutter_html 3.0 对 video 渲染支持有限，
                        // 直接改为「播放视频」按钮（取 src 或首个 <source src>），
                        // 点击走视频播放器 / 内置浏览器，避免被当作图片/空白跳过。
                        TagExtension(
                          tagsToExtend: <String>{'video'},
                          builder: (ExtensionContext ext) {
                            String src = ext.attributes['src'] ?? '';
                            if (src.isEmpty) {
                              for (final child in ext.elementChildren) {
                                if (child.localName == 'source') {
                                  final s = child.attributes['src'];
                                  if (s != null && s.isNotEmpty) {
                                    src = s;
                                    break;
                                  }
                                }
                              }
                            }
                            if (src.isEmpty) return const SizedBox.shrink();
                            final Uri? base = Uri.tryParse(item.url);
                            final String url = base != null
                                ? base.resolve(src).toString()
                                : src;
                            // 直链媒体直接内嵌播放（16:9，带控制条/全屏）；
                            // 非直链（页面型地址）退回「播放视频」按钮走浏览器。
                            if (isDirectMediaUrl(url)) {
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                    vertical: AppTokens.spaceSm),
                                child: RssInlineVideoPlayer(
                                  url: url,
                                  title: item.title,
                                  pageUrl: item.url,
                                ),
                              );
                            }
                            return Padding(
                              padding: const EdgeInsets.symmetric(
                                  vertical: AppTokens.spaceSm),
                              child: OutlinedButton.icon(
                                icon: const Icon(Icons.play_circle_rounded),
                                label: Text(l10n.rssVideoPlay),
                                onPressed: () => _openVideo(context, url),
                              ),
                            );
                          },
                        ),
                        // iframe 嵌入视频：不渲染原始 iframe（XSS/追踪风险），改为
                        // 「播放视频」按钮，点击用应用内 WebView 播放。
                        TagExtension(
                          tagsToExtend: <String>{'iframe'},
                          builder: (ExtensionContext ext) {
                            final src = ext.attributes['src'] ?? '';
                            if (src.isEmpty) return const SizedBox.shrink();
                            final Uri? base = Uri.tryParse(item.url);
                            final String url = base != null
                                ? base.resolve(src).toString()
                                : src;
                            return Padding(
                              padding: const EdgeInsets.symmetric(
                                  vertical: AppTokens.spaceSm),
                              child: OutlinedButton.icon(
                                icon: const Icon(Icons.play_circle_rounded),
                                label: Text(l10n.rssVideoPlay),
                                onPressed: () => _openVideo(context, url),
                              ),
                            );
                          },
                        ),
                      ],
                      onLinkTap:
                          (String? url, Map<String, String> attributes, _) {
                        _openLinkSafely(context, url, item.url);
                      },
                    ),
                  ),
                )
              else
                AppEmptyState(
                    icon: Icons.article_rounded,
                    message: l10n.articleDetailEmpty),
              _buildEnclosureWidgets(context, l10n, item),
            ],
          );
    // 纵向模式才需要越界翻页检测；横向交给 PageView 自己的手势。
    return ColoredBox(
      color: bg,
      child: prefs.verticalNav ? _withVerticalSwitch(list) : list,
    );
  }
}

/// 正文内嵌图片。
///
/// 走 [SourceImage] 而非 flutter_html 默认的 `Image.network`：后者既不发
/// Referer 也不发 UA，防盗链站点一律返回 403，用户只看到加载不出来。
/// [SourceImage] 会带上**文章页** Referer（防盗链校验的是「被哪个页面引用」，
/// 用图片自身域名当 Referer 反而无效），并在失败时按指数退避重试三次。
///
/// 另外把相对图片地址按文章页地址解析为绝对地址——feed 正文里
/// `src="/img/a.png"` 这类相对写法相当常见，不解析必然加载不出来。
class _HtmlImage extends StatelessWidget {
  final String? src;
  final String pageUrl;
  final List<String> images;

  const _HtmlImage({
    required this.src,
    required this.pageUrl,
    required this.images,
  });

  @override
  Widget build(BuildContext context) {
    if (src == null || src!.isEmpty) return const SizedBox.shrink();
    final Uri? base = Uri.tryParse(pageUrl);
    final String url = base != null ? base.resolve(src!).toString() : src!;
    // 部分站点用 `<img src="xxx.mp4">` 承载视频帧：直链视频直接内嵌播放，
    // 不再当图片渲染（点击只会打开图片查看器）也不再跳按钮页。
    if (isDirectMediaUrl(url)) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppTokens.spaceSm),
        child: RssInlineVideoPlayer(
          url: url,
          pageUrl: pageUrl,
        ),
      );
    }
    final int index = images.indexOf(url);
    return GestureDetector(
      // 长按：保存 / 复制 / 分享（对齐漫画阅读器图片功能）。
      // MD3「Thunk」：长按呼出正文图片操作菜单。
      onLongPress: () {
        AppHaptics.thunk();
        unawaited(showRssImageActions(context, url: url, pageUrl: pageUrl));
      },
      onTap: () {
        if (images.isEmpty) return;
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => RssImageGallery(
              images: images,
              initialIndex: index < 0 ? 0 : index,
              pageUrl: pageUrl,
            ),
          ),
        );
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppTokens.spaceSm),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppTokens.radiusSm),
          child: SourceImage(
            url: url,
            fit: BoxFit.fitWidth,
            refererOverride: pageUrl.isNotEmpty ? pageUrl : null,
          ),
        ),
      ),
    );
  }
}

