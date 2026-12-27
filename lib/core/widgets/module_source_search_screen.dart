/// 模块源搜索页（文档 搜索统一）。
///
/// 搜索不区分「聚合/单源」两种模式：以勾选源为准，勾选了哪些源就搜哪些源
/// （详情页跳转默认只勾选当前源；常规进入默认全选）。各勾选源并发检索，
/// 结果逐源到达即展示，不再等全部源搜完才显示。
/// 影视模块的媒体服务器作为一种可选源与普通源并列在源选择弹层里，勾选才参与搜索。
/// 源勾选入口为字段分类左侧的源下拉（点击弹出 M3E 风格多选弹层），不再单占一行。
/// 小说/媒体/漫画三模块共用，布局偏好与书架/设置页共用 [LayoutSettingsStore] 单例。
/// 输入过程不触发检索，回车/搜索键提交后才跨源搜索。
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';

import '../../../core/download/download_manager.dart';
import '../../../core/download/download_task.dart';
import '../../../core/local/local_content_manager.dart';
import '../../../core/models/media_item.dart';
import '../../../core/models/plugin_config.dart';
import '../../../core/platform/platform_service.dart';
import '../../../core/scraper/media_api_service.dart';
import '../../../core/scraper/search_paging.dart';
import '../../../core/scraper/search_result_merger.dart';
import '../../../core/scraper/verification_navigator.dart';
import '../../../core/services/config_loader.dart';
import '../../../core/settings/general_settings.dart';
import '../../../core/settings/layout_settings.dart';
import '../../../core/utils/concurrency_limiter.dart';
import '../../../core/widgets/layout_picker_button.dart';
import '../../../core/services/source_repository.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/app_haptics.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_nav_bar.dart';
import '../../../core/widgets/source_failure_report.dart';
import '../../features/media_server/media_server_search_section.dart';
import '../../features/shuyuan/analyze/load_cancel.dart';
import '../../../core/comic/comic_progress_manager.dart';
import '../../../core/history/media_watched_manager.dart';
import '../../../core/novel/novel_chinese_converter.dart';
import '../../../core/novel/novel_progress_manager.dart';
import '../../../core/settings/reader_default_settings.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/app_cover_image.dart';
import '../../../core/widgets/content_card.dart';
import '../../../core/widgets/content_grid.dart';
import '../../../core/widgets/highlight_text.dart';
import '../../../core/widgets/module_search_screen.dart';
import '../../features/verification/presentation/verification_handler.dart';
import 'package:nexhub/core/widgets/app_filter_chip.dart';
import 'package:nexhub/core/widgets/search_source_picker_sheet.dart';

/// 搜索范围枚举已移除：搜索一律按源勾选集执行，不再区分聚合/单源。

class ModuleSourceSearchScreen extends StatefulWidget {
  final SourceType sourceType;
  final String title;
  final String? initialQuery;

  /// 定向搜索字段（author/tag/actor/director）；null 表示通用关键词搜索。
  final String? searchField;

  /// 直达地址：调用方已取得的真实页面链接（如详情页抓取到的作者/标签落地页），
  /// 非空时进入直达模式，直接用它检索并信任返回结果。
  final String? extractedUrl;

  /// 进入时默认只勾选该源（如从详情页跳转搜索，默认只搜当前这个源）。
  final bool startSingle;

  /// 配合 [startSingle] 预勾选的源 id。
  final String? initialSourceId;
  final void Function(MediaItem item, String? heroTag) onItemTap;

  const ModuleSourceSearchScreen({
    super.key,
    required this.sourceType,
    required this.title,
    this.initialQuery,
    this.searchField,
    this.extractedUrl,
    this.startSingle = false,
    this.initialSourceId,
    required this.onItemTap,
  });

  @override
  State<ModuleSourceSearchScreen> createState() =>
      _ModuleSourceSearchScreenState();
}

class _ModuleSourceSearchScreenState extends State<ModuleSourceSearchScreen>
    with SingleTickerProviderStateMixin {
  final TextEditingController _controller = TextEditingController();
  bool _grid = true;

  /// 网络源搜索进行中：结果逐源到达即插入列表，全部源落定后置 false。
  bool _loading = false;
  List<MediaItem> _results = const <MediaItem>[];

  /// 本轮搜索的跨页/跨源合并器（新搜索重建；负责去重、优先级排序与上限）。
  SearchResultMerger? _merger;

  /// 本地内容结果的来源标记（合并器里恒排最前）。
  static const String _localOriginId = '__local__';

  /// 勾选参与搜索的源 id 集合（多选；空集=不搜网络源）。
  final Set<String> _checkedSourceIds = <String>{};

  /// 勾选集是否已按入口初始化（详情页单源 / 常规全选），只初始化一次。
  bool _selectionInitialized = false;

  /// 媒体服务器是否参与本次搜索（仅影视模块；作为可选源与普通源并列勾选）。
  bool _mediaServerChecked = false;

  /// 进度计算缓存（按 "id#list" / "id#showProgress" 维度），避免列表/网格重复计算。
  final Map<String, Future<double?>> _progressFutures =
      <String, Future<double?>>{};

  /// 当前字段筛选（null=关键词；tags/author/director/actors/title）。
  String? _searchField;

  /// 字段分类胶囊行的滚动控制器：桌面端支持鼠标拖动与滚轮横向滚动。
  final ScrollController _fieldScrollController = ScrollController();

  /// 未勾选任何源时的提示标记。
  bool _needSource = false;

  /// 已加载页码（从 1 开始）。源路由声明了 `{page}` 时滚动触底自动翻页，
  /// 修复「搜索不全（还有下一页）」——此前搜索恒定只取第 1 页。
  int _page = 1;

  /// 仍可能有下一页的源 id 集合（非空才展示/触发「加载更多」）。
  final Set<String> _sourcesWithMore = <String>{};

  /// 追加加载中标记（避免滚动回调重复触发）。
  bool _loadingMore = false;

  /// 搜索代际：每次新搜索递增；过期搜索的迟到结果按代际丢弃，防止串台。
  int _searchGen = 0;

  /// 本轮搜索的协作取消令牌（审计 U32）：换关键词/退出页面时取消在飞请求，
  /// 不再让旧关键词继续打源站。
  int _cancelToken = 0;

  /// 本轮搜索的并发闸门：勾选的源可能几十个，一次性全量并发会同时拉起几十套
  /// JS 运行时 / WebView，CPU 与内存瞬时打满导致界面卡顿。闸门把同时在检索的
  /// 源压到 [_sourceConcurrency]，其余排队，结果仍逐源到达即显示。
  ConcurrencyLimiter? _searchLimiter;

  /// 结果刷新节流定时器：多个源几乎同时落定时合并成一次重排 + 一次重建，
  /// 避免「每来一个源就全表排序 + 整列表重建」的抖动。
  Timer? _resultsFlushTimer;

  /// 结果刷新节流间隔（约 8 次/秒，肉眼仍觉是逐源即时出现）。
  static const Duration _resultsFlushInterval = Duration(milliseconds: 120);

  /// 小说模块繁简转换：按全局阅读偏好的转换方向，仅作用于
  /// 搜索结果的标题/作者展示与本地匹配归一，不改写入库/收藏的原始数据。
  ChineseConvertMode _novelConvertMode = ChineseConvertMode.none;

  /// 单源搜索简繁兜底（扩展）：首搜为空、用简↔繁互转关键词命中后，
  /// 记录实际生效关键词，后续翻页沿用，避免「下一页又回到原词导致结果错位」。
  String? _networkKeyword;

  /// 验证弹窗串行链：并发多源搜索同时命中验证时排队逐个处理，避免弹窗叠加。
  Future<void> _verificationChain = Future<void>.value();

  /// 本次搜索中失败的源（按到达顺序；名称与原因分开存，详情弹层需要）。
  ///
  /// 单个源失败一直是静默跳过；但全部源都失败时列表也是空的，界面上就和
  /// 「真的没有这本书」完全一样。留痕后空态与结果页都能说明「是源挂了」，
  /// 点开提示条还能看到每个源的完整原因。
  final List<SourceFailure> _failedSources = <SourceFailure>[];

  /// 搜索页条件栏（源选择 + 字段分类）显示方式：跟随滑动（默认，嵌在结果
  /// 列表顶部随内容滚走）/ 自动隐显（固定条 + 高度动画，可能卡顿）。
  SearchConditionDisplayMode _conditionDisplay =
      SearchConditionDisplayMode.followScroll;

  /// 当前是否为「跟随滑动」显示方式。
  bool get _followScroll =>
      _conditionDisplay == SearchConditionDisplayMode.followScroll;

  /// 头部（字段分类行）的滚动显隐状态：
  /// 向下浏览结果累计超过阈值 → 收起；向上回看或回到顶部 → 显现。
  /// 与悬浮底栏共用同一套判定，手势语义保持一致。
  final NavBarAutoHideState _chromeAutoHide = NavBarAutoHideState();

  /// 收起动画控制器：0 = 完全显现（初始值），1 = 完全收起。
  /// 用 SizeTransition 裁切高度（不压缩子节点约束，避免溢出）。
  /// 时长比 durBase 略长、配 easeInOutCubic 匀速感：头部高度变化会带动结果区
  /// 顶部一起移动，起步太陡的曲线会让列表「一瞬间猛跳一大截」。
  late final AnimationController _chromeHideController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
  );

  bool _chromeHidden = false;

  /// 承接结果区（含建议面板）的垂直滚动通知，驱动头部显隐。
  /// 返回 false 让通知继续冒泡，不影响结果区的「加载更多」监听。
  bool _onChromeScroll(ScrollNotification n) {
    // 跟随滑动模式不使用高度动画显隐，滚动不驱动头部状态。
    if (_followScroll) return false;
    if (!_chromeAutoHide.handleScroll(n)) return false;
    if (!mounted) return false;
    final bool hidden = _chromeAutoHide.hidden;
    setState(() => _chromeHidden = hidden);
    if (hidden) {
      _chromeHideController.forward();
    } else {
      _chromeHideController.reverse();
    }
    return false;
  }

  /// 新一轮搜索 / 清空输入时强制显现头部（不单独触发重建，由调用方的 setState 统一刷新）。
  void _resetChrome() {
    _chromeAutoHide.expand();
    _chromeHidden = false;
    _chromeHideController.reverse();
  }

  /// 滚动收起的头部容器：收起后不占高度、不响应点击，子节点始终保留状态与滚动位置。
  Widget _collapsibleChrome(Widget child) => SizeTransition(
        sizeFactor: Tween<double>(begin: 1, end: 0).animate(
          CurvedAnimation(
            parent: _chromeHideController,
            curve: Curves.easeInOutCubic,
          ),
        ),
        alignment: Alignment.topCenter,
        child: IgnorePointer(ignoring: _chromeHidden, child: child),
      );

  @override
  void initState() {
    super.initState();
    // 与书架/设置页共用同一 LayoutSettingsStore 单例，布局全局统一。
    _grid = LayoutSettingsStore.instance.settings.layoutMode == LayoutMode.grid;
    LayoutSettingsStore.instance.addListener(_onLayoutStoreChanged);
    // 条件栏显示方式：设置页切换后即时生效（默认跟随滑动）。
    _conditionDisplay =
        GeneralSettingsStore.instance.settings.searchConditionDisplay;
    GeneralSettingsStore.instance.addListener(_onGeneralStoreChanged);
    if (!GeneralSettingsStore.instance.loaded) {
      GeneralSettingsStore.instance.load().then((GeneralSettings s) {
        if (!mounted) return;
        if (s.searchConditionDisplay != _conditionDisplay) {
          setState(() => _conditionDisplay = s.searchConditionDisplay);
        }
      });
    }
    _searchField = widget.searchField;
    // 小说模块读取全局繁简转换偏好，用于结果标题/作者展示转换。
    if (widget.sourceType == SourceType.novelSource) {
      ReaderDefaultSettingsStore().load().then((ReaderDefaultSettings s) {
        if (!mounted) return;
        setState(() {
          _novelConvertMode = switch (s.novelChineseConversion) {
            NovelChineseConversion.traditionalToSimplified =>
              ChineseConvertMode.traditionalToSimplified,
            NovelChineseConversion.simplifiedToTraditional =>
              ChineseConvertMode.simplifiedToTraditional,
            NovelChineseConversion.none => ChineseConvertMode.none,
          };
        });
      });
    }
    // 直达模式：调用方已提供真实页面地址（如详情页抓取到的作者/标签落地页），
    // 直接带入搜索，跳过关键词输入与客户端收窄（服务端已按该页过滤；
    // 见 _fetchSourcePage 内对 widget.extractedUrl 的使用）。
    // 详情页跳转搜索：默认只勾选当前源（勾选集初始化见 _ensureSelectionInit）。
    final String? q = widget.initialQuery;
    if (q != null && q.isNotEmpty) {
      _controller.text = q;
      _doSearch(q);
    }
  }

  /// 订阅全局布局单例：书架/设置页或本页弹窗改动布局时，即时刷新网格/列表。
  void _onLayoutStoreChanged() {
    if (mounted) {
      setState(() {
        _grid =
            LayoutSettingsStore.instance.settings.layoutMode == LayoutMode.grid;
      });
    }
  }

  /// 设置页切换「搜索条件显示」后即时切换本页条件栏显示方式。
  void _onGeneralStoreChanged() {
    if (!mounted) return;
    final SearchConditionDisplayMode next =
        GeneralSettingsStore.instance.settings.searchConditionDisplay;
    if (next == _conditionDisplay) return;
    setState(() {
      _conditionDisplay = next;
      if (next == SearchConditionDisplayMode.followScroll) {
        // 切回跟随滑动：清掉自动隐显遗留的收起态。
        _resetChrome();
      }
    });
  }

  /// 按全局小说转换偏好转换展示文本（标题/作者/高亮关键词）。
  String _convText(String? text) {
    if (text == null ||
        text.isEmpty ||
        _novelConvertMode == ChineseConvertMode.none) {
      return text ?? '';
    }
    return convertChinese(text, _novelConvertMode);
  }

  @override
  void dispose() {
    // 退出搜索页：取消所有在飞请求（代际 +1，探针立刻返回 true）。
    ShuyuanLoadCancel.cancel('search_session');
    LayoutSettingsStore.instance.removeListener(_onLayoutStoreChanged);
    GeneralSettingsStore.instance.removeListener(_onGeneralStoreChanged);
    _cancelResultsFlush();
    _controller.dispose();
    _fieldScrollController.dispose();
    _chromeHideController.dispose();
    super.dispose();
  }

  /// 同时检索的源数量上限：移动端（含鸿蒙手机）4 路，桌面 6 路。
  ///
  /// 脚本源每次检索都要新建一套 JS 运行时，声明式源可能触发 WebView，单源
  /// 解析本身就吃 CPU；并行度过高收益有限（瓶颈常在网络与引擎初始化），
  /// 却会直接把界面拖卡。
  int get _sourceConcurrency => PlatformService.instance.isMobile ? 4 : 6;

  /// 预约一次结果刷新：节流窗口内多次调用只触发一次重排 + 重建。
  void _scheduleResultsFlush() {
    if (!mounted) return;
    if (_resultsFlushTimer != null) return;
    _resultsFlushTimer = Timer(_resultsFlushInterval, () {
      _resultsFlushTimer = null;
      if (!mounted) return;
      final merger = _merger;
      if (merger == null) return;
      setState(() => _results = merger.ordered());
    });
  }

  /// 取消防抖中的刷新（新搜索/清空/落定时立即刷新，避免迟到刷新覆盖新状态）。
  void _cancelResultsFlush() {
    _resultsFlushTimer?.cancel();
    _resultsFlushTimer = null;
  }

  /// 按入口初始化源勾选集（只执行一次）：
  /// - 详情页跳转（[ModuleSourceSearchScreen.startSingle]）：仅勾选预选源，
  ///   媒体服务器不参与——修复「单源搜索也弹媒体服务器」；
  /// - 常规进入：默认全选（等价原聚合搜索口径），影视模块媒体服务器默认参与，
  ///   用户可随时取消勾选。
  void _ensureSelectionInit(List<PluginConfig> sources) {
    if (_selectionInitialized) return;
    _selectionInitialized = true;
    if (widget.startSingle && widget.initialSourceId != null) {
      _checkedSourceIds
        ..clear()
        ..add(widget.initialSourceId!);
      _mediaServerChecked = false;
      return;
    }
    _checkedSourceIds
      ..clear()
      ..addAll(sources.map((s) => s.id));
    _mediaServerChecked = widget.sourceType.isMediaFamily;
  }

  Future<void> _doSearch(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      _cancelResultsFlush();
      _searchLimiter = null;
      if (mounted) {
        _resetChrome();
        setState(() {
          _results = const <MediaItem>[];
          _merger = null;
          _loading = false;
          _needSource = false;
          _sourcesWithMore.clear();
          _failedSources.clear();
        });
      }
      return;
    }

    final sourceRepo = context.read<SourceRepository>();
    final sources = sourceRepo.byType(widget.sourceType);
    _ensureSelectionInit(sources);
    final checked =
        sources.where((s) => _checkedSourceIds.contains(s.id)).toList();
    final bool mediaServerActive =
        widget.sourceType.isMediaFamily && _mediaServerChecked;
    // 一个源都没勾选（且媒体服务器未勾选）：提示先勾选，不发起请求。
    if (checked.isEmpty && !mediaServerActive) {
      _cancelResultsFlush();
      _searchLimiter = null;
      if (mounted) {
        setState(() {
          _results = const <MediaItem>[];
          _merger = null;
          _loading = false;
          _needSource = true;
          _sourcesWithMore.clear();
        });
      }
      return;
    }
    final int gen = ++_searchGen;
    // 新一轮搜索：代际 +1 会顺带取消上一轮还在飞的请求。
    _cancelToken = ShuyuanLoadCancel.begin('search_session');
    // 本轮并发闸门与节流刷新都重置：旧代际的排队任务/待刷新一律作废。
    _cancelResultsFlush();
    _searchLimiter = ConcurrencyLimiter(_sourceConcurrency);
    // 本地内容（导入 + 已下载）即时匹配，先入列表；网络结果由各源
    // 并发检索、先完成先并入（_runSourceSearch）。
    final localResults = _searchLocalContent(trimmed);
    _resetChrome();
    setState(() {
      _loading = checked.isNotEmpty;
      _needSource = false;
      _page = 1;
      // 新一轮搜索要清掉上一轮的追加态：旧实现在这里漏了 _loadingMore，
      // 若上一轮「加载更多」还在飞（随后因代际不符被丢弃），标记永久为真，
      // 本轮再也不会触发翻页。
      _loadingMore = false;
      _networkKeyword = null;
      _sourcesWithMore.clear();
      _failedSources.clear();
      // 上一轮的进度缓存按 id 键控，跨轮会残留无效项，直接清掉。
      _progressFutures.clear();
      // 新搜索重建合并器：本地内容先入本地桶（置顶），网络结果随后并入。
      // 带上当前字段筛选，让「按谁搜就先排谁」的加权生效。
      _merger = SearchResultMerger(keyword: trimmed, field: _searchField)
        ..addAll(localResults, originId: _localOriginId, local: true);
      _results = _merger!.ordered();
    });
    if (checked.isEmpty) return;
    // 简繁兜底仅在勾选单个源时启用（与原单源搜索口径一致）。
    final bool cnFallback = checked.length == 1;
    await Future.wait(<Future<int>>[
      for (final source in checked)
        _runSourceSearch(
          source,
          trimmed,
          gen,
          page: 1,
          cnFallback: cnFallback,
        ),
    ]);
    if (!mounted || gen != _searchGen) return;
    // 全部源落定：取消待刷新，立即用最终顺序刷一次，进度条同步收起。
    _cancelResultsFlush();
    final merger = _merger;
    setState(() {
      _loading = false;
      if (merger != null) _results = merger.ordered();
    });
  }

  /// 单个源的一次检索（第 [page] 页）：完成后立即把结果并入列表并刷新，
  /// 实现多源结果「逐源同步展示」而非全部搜完才显示。返回本次新增条数。
  ///
  /// 过期搜索（代际不符）的结果直接丢弃，不污染当前列表。
  ///
  /// 实际执行前先过并发闸门（见 [_searchLimiter]）：闸门实例在此处快照，
  /// 即使期间换了搜索（闸门被替换），本次任务仍释放到自己的闸门，不串账。
  Future<int> _runSourceSearch(
    PluginConfig source,
    String keyword,
    int gen, {
    required int page,
    bool cnFallback = false,
  }) {
    final ConcurrencyLimiter? gate = _searchLimiter;
    if (gate == null) {
      return _fetchAndMergeSource(
        source,
        keyword,
        gen,
        page: page,
        cnFallback: cnFallback,
      );
    }
    return gate.run(() => _fetchAndMergeSource(
          source,
          keyword,
          gen,
          page: page,
          cnFallback: cnFallback,
        ));
  }

  /// 单源检索执行体（已获并发名额）：取数 → 简繁兜底 → 并入合并器 → 预约刷新。
  Future<int> _fetchAndMergeSource(
    PluginConfig source,
    String keyword,
    int gen, {
    required int page,
    bool cnFallback = false,
  }) async {
    // 等名额期间可能已经换了搜索：轮到自己时先校验代际，过期任务直接退出，
    // 不再白占一个名额去发无用的请求。
    if (!mounted || gen != _searchGen) return 0;
    try {
      List<MediaItem> items =
          await _fetchSourcePage(source, keyword, page, gen: gen);
      // 简繁兜底：单源首搜为空时，用简↔繁互转关键词再试一次；命中则后续
      // 翻页沿用转换后关键词（_networkKeyword），避免翻页与首搜错位。
      if (cnFallback && page == 1 && items.isEmpty) {
        final alt = _alternativeChineseKeyword(keyword);
        if (alt != null && alt != keyword) {
          final retried = await _fetchSourcePage(source, alt, page, gen: gen);
          if (retried.isNotEmpty) {
            items = retried;
            if (gen == _searchGen) _networkKeyword = alt;
          }
        }
      }
      if (!mounted || gen != _searchGen) return 0;
      final merger = _merger;
      if (merger == null) return 0;
      // 合并器负责跨页/跨源去重与优先级排序；返回的 fresh 只含真正新增的条目。
      final fresh = merger.addAll(
        items,
        originId: source.id,
        originName: source.name,
      );
      // 翻页能力标记不参与界面绘制，就地改字段即可，不必为它重建整页。
      if (page == 1) {
        if (items.isNotEmpty && _sourcePaged(source)) {
          _sourcesWithMore.add(source.id);
        }
      } else if (items.isEmpty || fresh.isEmpty) {
        // 空页或「非空但全是重复项」：该源后续页只会重复，视为已到底
        // （否则触底会反复拉同一页）。
        _sourcesWithMore.remove(source.id);
      }
      // 触达 1000 条上限后不再翻页（基准 `resultLimitReached` → hasMore=false）。
      if (merger.limitReached) _sourcesWithMore.clear();
      // 结果刷新走节流：多个源同一时刻落定时合并成一次重排 + 一次重建，
      // 避免「每来一个源就全表排序 + 整列表重建」造成的掉帧。
      _scheduleResultsFlush();
      return fresh.length;
    } on Object catch (e) {
      // 单个源失败不影响其他源，但要留痕：全部源都失败时如果仍显示
      // 「没有找到结果」，用户会误判成「这个源搜不到这本书」。
      _recordFailure(source, e, gen);
      return 0;
    }
  }

  /// 记录一个失败源（同源只记首条原因；过期搜索按代际丢弃）。
  ///
  /// 失败清单只驱动顶部提示条，同样走节流刷新：多源集中失败（如断网）时
  /// 不会每失败一个就重建整页一次。
  void _recordFailure(PluginConfig source, Object error, int gen) {
    if (!mounted || gen != _searchGen) return;
    if (_failedSources.any((f) => f.id == source.id)) return;
    _failedSources.add(
      SourceFailure(
        id: source.id,
        name: source.name,
        reason: shortErrorMessage(error),
      ),
    );
    _scheduleResultsFlush();
  }

  /// 该源是否支持搜索翻页（判定规则见 [sourceSupportsSearchPaging]）。
  bool _sourcePaged(PluginConfig source) => sourceSupportsSearchPaging(source);

  /// 滚动触底追加下一页：仍可能有下一页的源并发拉取，结果逐源并入。
  Future<void> _loadMore() async {
    if (_loadingMore || _loading || _sourcesWithMore.isEmpty) return;
    final sourceRepo = context.read<SourceRepository>();
    final targets = sourceRepo
        .byType(widget.sourceType)
        .where((s) =>
            _checkedSourceIds.contains(s.id) && _sourcesWithMore.contains(s.id))
        .toList();
    if (targets.isEmpty) return;
    // 简繁兜底命中后，后续翻页沿用转换后的关键词（见首搜处的 _networkKeyword 赋值）。
    final keyword = _networkKeyword ?? _controller.text.trim();
    if (keyword.isEmpty) return;
    setState(() => _loadingMore = true);
    final int gen = _searchGen;
    final int next = _page + 1;
    final counts = await Future.wait(<Future<int>>[
      for (final source in targets)
        _runSourceSearch(source, keyword, gen, page: next),
    ]);
    if (!mounted) return;
    if (gen != _searchGen) {
      // 期间换了搜索词：结果已被代际丢弃，追加态必须复位，否则本轮
      // 永远停在「加载中」。
      setState(() => _loadingMore = false);
      return;
    }
    setState(() {
      _loadingMore = false;
      // 各源第 next 页都为空（无新增）→ 停止翻页；否则记录页码继续。
      if (counts.fold<int>(0, (a, b) => a + b) > 0) _page = next;
      // 追加结果已并入合并器，这里同步刷新一次最终顺序。
      final merger = _merger;
      if (merger != null) _results = merger.ordered();
    });
  }

  /// 单源搜索简繁兜底：返回 [kw] 的简↔繁互转变体；若与原文相同（纯 ASCII/
  /// 已统一）则返回 null（无需再搜一次，避免无谓加压）。
  String? _alternativeChineseKeyword(String kw) {
    if (kw.isEmpty) return null;
    final trad = convertChinese(kw, ChineseConvertMode.simplifiedToTraditional);
    if (trad != kw) return trad;
    final simp = convertChinese(kw, ChineseConvertMode.traditionalToSimplified);
    if (simp != kw) return simp;
    return null;
  }

  /// 拉取单个源第 [page] 页的搜索结果。
  ///
  /// 只负责一个源，由 [_runSourceSearch] 并发调度并逐源展示。字段路由、
  /// 直达地址、验证重试等口径与原跨源循环实现一致；直达地址与验证抽取
  /// 到的真实地址只在该源内部流转，不外溢到其他源。
  Future<List<MediaItem>> _fetchSourcePage(
    PluginConfig source,
    String keyword,
    int page, {
    required int gen,
  }) async {
    // 翻页请求：未声明 {page} 的源第 2 页起跳过（重复拉第 1 页毫无意义）。
    if (page > 1 && !_sourcePaged(source)) return const <MediaItem>[];
    final mediaService = context.read<MediaApiService>();
    String? extractedUrl = widget.extractedUrl;
    String? renderedHtml;
    String? renderedUrl;
    // 字段路由选择：选了字段时，按候选路由名依次探测该源声明了哪个源端字段
    // 路由（同时兼容两套命名：searchByAuthor / authorSearch 等，方便社区源自由
    // 命名而无需改应用）。命中则走源端字段检索（服务端已按字段过滤，直接采用）；
    // 都未命中则回退通用 search，并在下方做客户端按字段收窄。
    final String? searchField = _searchField;
    final List<String> routeCandidates = searchField == null
        ? const <String>['search']
        : _routeKeysForField(searchField);
    String routeKey = 'search';
    bool usedFieldRoute = false;
    if (searchField != null) {
      for (final cand in routeCandidates) {
        if (source.routes.containsKey(cand)) {
          routeKey = cand;
          usedFieldRoute = cand != 'search';
          break;
        }
      }
    }
    // 直达模式：调用方已给真实页面地址，强制走该源的字段路由（如
    // authorSearch / tagSearch），并信任其返回结果、跳过客户端收窄。
    if (extractedUrl != null && extractedUrl.isNotEmpty) {
      final fieldRouteCandidates = searchField != null
          ? _routeKeysForField(searchField)
          : const <String>['search'];
      for (final cand in fieldRouteCandidates) {
        if (source.routes.containsKey(cand)) {
          routeKey = cand;
          break;
        }
      }
      usedFieldRoute = true;
    }
    List<MediaItem> narrow(List<MediaItem> items) {
      // 走了源端字段路由（如 authorSearch / tagSearch）时，服务端已按字段
      // 检索，直接采用返回结果；仅当回退到通用 search 时才在客户端按字段收窄，
      // 且收窄为空则回退原关键词结果（非破坏性），避免"检索无结果"的错觉。
      if (searchField != null && !usedFieldRoute) {
        final filtered = items
            .where((it) => it.matchesQuery(keyword, field: searchField))
            .toList();
        return filtered.isEmpty ? items : filtered;
      }
      return items;
    }

    try {
      final items = await mediaService.fetchApiResults(
        source,
        routeKey,
        extractedUrl: extractedUrl,
        renderedHtml: renderedHtml,
        vars: <String, String>{
          'keyword': keyword,
          'page': '$page',
          // 特殊键（非占位符）：解析器据此设取消探针，见 load_cancel.dart。
          '__cancelToken': 'search_session|$_cancelToken',
        },
      );
      return narrow(items);
    } catch (e) {
      if (!VerificationNavigator.isVerificationError(e)) {
        // 单源失败上抛：由 [_runSourceSearch] 统一留痕并跳过。在这里吞掉
        // 会让「全部源失败」伪装成「没有结果」——用户会误判源搜不到这本书。
        rethrow;
      }
      if (!mounted) return const <MediaItem>[];
      // 验证异常：跳验证后重试该源（验证弹窗经串行链排队，避免并发多源
      // 同时命中验证时弹窗叠加）。
      List<MediaItem> retryItems = const <MediaItem>[];
      // URL 阶段变量快照（搜索 URL 里 `@put` 的签名参数）：回灌列表规则 `@get` 用。
      final retryRuleData = VerificationNavigator.urlVariablesOf(e);
      final bool handled = await _serializeVerification<bool>(() {
        return VerificationNavigator.handleVerificationAndRetry(
          context,
          e,
          () async {
            final retried = await mediaService.fetchApiResults(
              source,
              routeKey,
              extractedUrl: extractedUrl,
              renderedHtml: renderedHtml,
              renderedUrl: renderedUrl,
              ruleData: retryRuleData,
              vars: <String, String>{
                'keyword': keyword,
                'page': '$page',
              },
            );
            retryItems = narrow(retried);
          },
          verifyHandler: handleVerificationRequest,
          onExtracted: (url) => extractedUrl = url,
          onRenderedHtml: (html) => renderedHtml = html,
          onRenderedUrl: (url) => renderedUrl = url,
        );
      });
      // 验证未通过：该源无结果，但同样留痕——要让用户看到「没验证」，
      // 而不是当成真空结果。
      if (!handled && mounted) {
        _recordFailure(
          source,
          AppLocalizations.of(context).searchSourceVerifyPending,
          gen,
        );
      }
      return handled ? retryItems : const <MediaItem>[];
    }
  }

  /// 验证弹窗串行链：同一时刻只处理一个验证弹窗，处理完再放行下一个。
  Future<T> _serializeVerification<T>(Future<T> Function() action) {
    final Future<void> prev = _verificationChain;
    final Completer<void> gate = Completer<void>();
    _verificationChain = gate.future;
    return prev.then((_) => action()).whenComplete(() => gate.complete());
  }

  /// 搜索字段 → 源端路由键映射。
  ///
  /// 源若声明了对应 `searchByXxx` 路由，搜索页/详情页就会直接调用它，
  /// 实现真正的源端按字段检索（而非仅客户端过滤）。未知字段回退通用 `search`。
  // 每个字段返回一组候选源端路由名（按优先级）。同时兼容两套命名习惯：
  // 规范名 searchByXxx 与社区常见的 xxxSearch，方便不同来源的源无需改应用即可命中。
  static List<String> _routeKeysForField(String field) {
    switch (field) {
      case 'author':
        return const <String>['searchByAuthor', 'authorSearch'];
      case 'tags':
        return const <String>['searchByTag', 'tagSearch'];
      case 'director':
        return const <String>['searchByDirector', 'directorSearch'];
      case 'actors':
        return const <String>['searchByActor', 'actorSearch'];
      case 'title':
        return const <String>['searchByWork', 'workSearch'];
      default:
        return const <String>['search'];
    }
  }

  /// 本地内容搜索：导入记录 + 已下载作品，按标题/作者匹配关键词，
  /// 转成与网络结果同构的 [MediaItem]（extra 携带 localPath/filePaths，
  /// 供调用方本地打开）。与网络搜索的匹配语义一致（忽略大小写与空白）。
  /// 小说模块额外做繁简双向归一：关键词与标题统一转简体后比对，
  /// 繁体关键词也能命中简体书名，反之亦然。
  List<MediaItem> _searchLocalContent(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const <MediaItem>[];
    final qNorm = q.replaceAll(RegExp(r'\s+'), '');
    final bool isNovel = widget.sourceType == SourceType.novelSource;
    // 双向归一基准：查询转简体后的规范化形式（仅小说模块使用）。
    final String? qSimp = isNovel
        ? convertChinese(q, ChineseConvertMode.traditionalToSimplified)
            .toLowerCase()
            .replaceAll(RegExp(r'\s+'), '')
        : null;

    bool titleMatches(String title) {
      final normTitle = title.toLowerCase().replaceAll(RegExp(r'\s+'), '');
      if (normTitle.contains(qNorm)) return true;
      if (qSimp == null || qSimp.isEmpty || qSimp == qNorm) return false;
      final titleSimp =
          convertChinese(title, ChineseConvertMode.traditionalToSimplified)
              .toLowerCase()
              .replaceAll(RegExp(r'\s+'), '');
      return titleSimp.contains(qSimp);
    }

    final results = <MediaItem>[];

    // 1. 导入的本地内容（按模块映射可搜 kind；漫画含 images 与 pdf）。
    final kinds = _kindsForSourceType(widget.sourceType);
    final localManager = context.read<LocalContentManager>();
    for (final e in localManager.items) {
      if (!kinds.contains(e.kind)) continue;
      if (!titleMatches(e.title)) continue;
      results.add(MediaItem(
        id: e.id,
        title: e.title,
        author: e.author,
        coverUrl: e.coverUrl,
        sourceId: '',
        sourceType: widget.sourceType,
        extra: <String, dynamic>{
          'isLocal': true,
          'localPath': e.path,
          'localKind': e.kind.name,
          'filePaths': e.filePaths,
        },
      ));
    }

    // 2. 已下载作品（同源同内容合并取最新批次，与书架「本地」段一致）。
    final downloadManager = context.read<DownloadManager>();
    final byContent = <String, DownloadTask>{};
    for (final t in downloadManager.completedTasks) {
      if (t.sourceType != widget.sourceType) continue;
      if (!titleMatches(t.title)) continue;
      final key = '${t.sourceId ?? ''}|${t.contentId}';
      final prev = byContent[key];
      if (prev == null || t.createdAt >= prev.createdAt) byContent[key] = t;
    }
    for (final t in byContent.values) {
      results.add(MediaItem(
        id: t.contentId,
        title: t.title,
        coverUrl: t.localCoverPath ?? t.coverUrl,
        sourceId: t.sourceId,
        sourceType: widget.sourceType,
        extra: <String, dynamic>{
          'isLocal': true,
          if (t.localPath != null && t.localPath!.isNotEmpty)
            'localPath': t.localPath,
          'localKind': _kindForFormat(t.format)?.name,
          if (t.chapterFilePaths != null && t.chapterFilePaths!.isNotEmpty)
            'filePaths': t.chapterFilePaths!,
        },
      ));
    }
    return results;
  }

  /// 模块类型 → 可搜索的本地媒体 kind（与书架「本地」段口径一致）。
  static List<LocalMediaKind> _kindsForSourceType(SourceType type) =>
      switch (type) {
        SourceType.mangaSource => [LocalMediaKind.images, LocalMediaKind.pdf],
        SourceType.novelSource => [LocalMediaKind.text],
        SourceType.animeSource ||
        SourceType.videoSource ||
        SourceType.audioSource =>
          [LocalMediaKind.video],
      };

  /// 下载格式 → 本地媒体 kind（null 表示该格式无本地阅读路径）。
  static LocalMediaKind? _kindForFormat(DownloadFormat f) => switch (f) {
        DownloadFormat.cbz => LocalMediaKind.images,
        DownloadFormat.folder => LocalMediaKind.images,
        DownloadFormat.jpg => LocalMediaKind.images,
        DownloadFormat.png => LocalMediaKind.images,
        DownloadFormat.epub => LocalMediaKind.text,
        DownloadFormat.txt => LocalMediaKind.text,
        DownloadFormat.video => LocalMediaKind.video,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    // 布局切换已移入 header 区域（显眼分段按钮），AppBar 不再放图标。
    // 外层监听垂直滚动：自动隐显模式下头部（源下拉 + 字段分类）/ 失败原因条
    // 向下浏览时收起、向上回看时显现；跟随滑动模式改为嵌进结果滚动区。
    // 跟随滑动且已提交关键词：条件栏作为结果列表首项随列表滚走（无高度动画，
    // 不卡顿）；未输入关键词时建议面板无结果列表可随滚，仍固定在建议上方。
    final bool embedHeader = _followScroll && _controller.text.isNotEmpty;
    return NotificationListener<ScrollNotification>(
      onNotification: _onChromeScroll,
      child: ModuleSearchScreen(
        title: widget.title,
        searchController: _controller,
        onQueryChanged: _doSearch,
        hint: l10n.search,
        isGrid: _grid,
        onLayoutChanged: (v) {
          setState(() => _grid = v);
        },
        gridTooltip: l10n.gridView,
        listTooltip: l10n.listView,
        layoutButton: const LayoutPickerButton(),
        results: _buildResults(context, l10n, embedHeader: embedHeader),
        sourceType: widget.sourceType,
        header: embedHeader
            ? null
            : (_followScroll
                ? _buildHeader(context, l10n)
                : _collapsibleChrome(_buildHeader(context, l10n))),
        // 无痕模式：仅勾选单个源且该源已开启无痕时跳过搜索历史记录；
        // 多源/媒体服务器搜索恒记录。
        shouldRecordSearch: () {
          final checked = context
              .read<SourceRepository>()
              .byType(widget.sourceType)
              .where((s) => _checkedSourceIds.contains(s.id))
              .toList();
          if (checked.length == 1 &&
              ConfigLoader.instance.isIncognito(checked.first)) {
            return false;
          }
          return true;
        },
      ),
    );
  }

  /// 搜索页头部控件（与搜索框 padding 一致）。
  ///
  /// 单行横向滚动：源下拉（点击弹出源选择弹层，快速勾选参与搜索的源）
  /// 与字段筛选胶囊(全部/标签/作者/导演/主演/作品)同处一条横向列表，
  /// 左右滚动时一起移动（源下拉不钉死在左侧）；源选择不再单独占据一行。
  /// 桌面端允许鼠标拖动与滚轮横向滚动，避免只能靠触摸横滑。
  ///
  /// [inline] 为 true 时用于嵌入结果列表首项（跟随滑动）：不再自带左右内边距，
  /// 由列表的统一内边距提供，保持与搜索框对齐。
  Widget _buildHeader(BuildContext context, AppLocalizations l10n,
      {bool inline = false}) {
    final sourceRepo = context.read<SourceRepository>();
    final sources = sourceRepo.byType(widget.sourceType);
    _ensureSelectionInit(sources);
    final List<(String, String?)> fields = _fieldEntries(l10n);

    return Padding(
      // 与搜索框的 EdgeInsets.symmetric(horizontal: spaceLg) 完全对齐
      padding: EdgeInsets.symmetric(
          horizontal: inline ? 0 : AppTokens.spaceLg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: 40,
            child: Listener(
              onPointerSignal: _onFieldPointerSignal,
              child: ScrollConfiguration(
                behavior: ScrollConfiguration.of(context).copyWith(
                  dragDevices: <PointerDeviceKind>{
                    PointerDeviceKind.touch,
                    PointerDeviceKind.mouse,
                    PointerDeviceKind.trackpad,
                    PointerDeviceKind.stylus,
                  },
                ),
                child: ListView.separated(
                  controller: _fieldScrollController,
                  scrollDirection: Axis.horizontal,
                  // 首项为源下拉，其余为字段筛选胶囊（按模块类型显示对应字段）：
                  // 小说/漫画：标签 + 作者（无导演/主演概念）
                  // 媒体（影视）：标签 + 导演 + 主演（无"作者"概念）
                  itemCount: fields.length + 1,
                  separatorBuilder: (_, __) =>
                      const SizedBox(width: AppTokens.spaceXs),
                  itemBuilder: (_, i) {
                    if (i == 0) return _sourceDropdown(l10n, sources);
                    final entry = fields[i - 1];
                    return _fieldPill(entry.$1, entry.$2);
                  },
                ),
              ),
            ),
          ),
          const SizedBox(height: AppTokens.spaceSm),
        ],
      ),
    );
  }

  /// 字段分类行滚轮横向滚动（触控板左右滑）：只处理横向分量，
  /// 纵向滚轮仍交给页面滚动，避免同时滚动列表与页面。
  void _onFieldPointerSignal(PointerSignalEvent signal) {
    if (signal is! PointerScrollEvent || !_fieldScrollController.hasClients) {
      return;
    }
    final double dx = signal.scrollDelta.dx;
    if (dx == 0) return;
    final ScrollPosition position = _fieldScrollController.position;
    final double target = (_fieldScrollController.offset - dx)
        .clamp(0.0, position.maxScrollExtent);
    if (target != _fieldScrollController.offset) {
      _fieldScrollController.jumpTo(target);
    }
  }

  /// 是否勾选了全部源（影视模块还要求媒体服务器一并勾选）。
  bool _allSourcesSelected(List<PluginConfig> sources) =>
      sources.every((s) => _checkedSourceIds.contains(s.id)) &&
      (!widget.sourceType.isMediaFamily || _mediaServerChecked);

  /// 源下拉触发器（M3E 药丸）：显示当前勾选概况，点击弹出源选择弹层。
  ///
  /// 文案：全选 →「全部源」；未选 →「选择源」；仅勾选一个源 → 该源名；
  /// 其余 →「N 个源」。未全选时着色高亮，提示当前源范围已被收窄。
  Widget _sourceDropdown(AppLocalizations l10n, List<PluginConfig> sources) {
    final bool allSelected = _allSourcesSelected(sources);
    final int count = _checkedSourceIds.length + (_mediaServerChecked ? 1 : 0);
    final String label;
    if (allSelected) {
      label = l10n.sourceExportScopeAll;
    } else if (count == 0) {
      label = l10n.sourceExportScopePick;
    } else if (count == 1 && _checkedSourceIds.length == 1) {
      final id = _checkedSourceIds.first;
      final idx = sources.indexWhere((s) => s.id == id);
      label = idx >= 0 ? sources[idx].name : l10n.sourceGroupCount(count);
    } else {
      label = l10n.sourceGroupCount(count);
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 152),
      child: AppFilterChip(
        selected: !allSelected,
        label: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 2),
            const Icon(Icons.arrow_drop_down_rounded, size: 18),
          ],
        ),
        tooltip: l10n.switchSource,
        onSelected: (_) => _openSourcePicker(sources),
      ),
    );
  }

  /// 打开源选择弹层，确认后更新勾选集并立即按新范围重搜。
  Future<void> _openSourcePicker(List<PluginConfig> sources) async {
    AppHaptics.selectionClick();
    final SearchSourceSelection? picked = await showSearchSourcePicker(
      context,
      sources: sources,
      selectedIds: _checkedSourceIds,
      mediaServerSelected: _mediaServerChecked,
      showMediaServer: widget.sourceType.isMediaFamily,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _checkedSourceIds
        ..clear()
        ..addAll(picked.sourceIds);
      _mediaServerChecked = picked.mediaServer;
    });
    _doSearch(_controller.text);
  }

  Widget _fieldPill(String label, String? field) {
    final selected = _searchField == field;
    return AppFilterChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) {
        AppHaptics.selectionClick();
        setState(() => _searchField = field);
        _doSearch(_controller.text);
      },
    );
  }

  /// 按模块类型返回字段筛选胶囊列表。
  ///
  /// - 小说/漫画：全部 / 标签 / 作者 / 作品（无导演/主演概念）
  /// - 媒体（影视）：全部 / 标签 / 导演 / 主演 / 作品（无"作者"概念）
  List<(String, String?)> _fieldEntries(AppLocalizations l10n) {
    // 基础项：全部 + 标签 + 作品
    final base = <(String, String?)>[
      (l10n.allLabel, null),
      (l10n.tagLabel, 'tags'),
    ];
    switch (widget.sourceType) {
      case SourceType.novelSource:
      case SourceType.mangaSource:
        return <(String, String?)>[
          ...base,
          (l10n.searchFieldAuthor, 'author'),
          (l10n.searchFieldWork, 'title'),
        ];
      case SourceType.animeSource:
      case SourceType.videoSource:
      case SourceType.audioSource:
        return <(String, String?)>[
          ...base,
          (l10n.searchFieldDirector, 'director'),
          (l10n.searchFieldActor, 'actors'),
          (l10n.searchFieldWork, 'title'),
        ];
    }
  }

  /// 部分源失败时的顶部提示条：结果照常展示，只提醒「还有源没搜成」；
  /// 点开可查看每个失败源的完整原因（与发现页共用同一组件）。
  Widget _buildFailedSourcesBar(BuildContext context, AppLocalizations l10n) =>
      SourceFailureBar(failures: _failedSources);

  /// 失败源详情弹层：逐源列出完整原因（可长按选择复制）。
  void _showFailedSourcesSheet() =>
      showSourceFailureSheet(context, List<SourceFailure>.of(_failedSources));

  Widget _buildResults(
    BuildContext context,
    AppLocalizations l10n, {
    bool embedHeader = false,
  }) {
    if (_needSource) {
      final Widget empty = AppEmptyState(
          icon: Icons.source_rounded, message: l10n.searchSelectSource);
      if (!embedHeader) return empty;
      // 跟随滑动但无结果列表可随滚：条件栏仍固定展示（用于重新选源）。
      return Column(
        children: <Widget>[
          _buildHeader(context, l10n),
          Expanded(child: empty),
        ],
      );
    }

    Widget mainBody;
    if (_results.isEmpty) {
      // 搜索中且尚无任何结果 → 全屏加载；全部源落定仍为空 → 空态。
      if (_loading) {
        mainBody = const Center(child: AppLoadingIndicator());
      } else if (_failedSources.isEmpty) {
        mainBody = AppEmptyState(
            icon: Icons.search_rounded, message: l10n.emptySearch);
      } else {
        // 全部源都失败：不能显示「没有找到结果」，否则故障会被当成真空结果。
        mainBody = AppEmptyState(
          icon: Icons.cloud_off_rounded,
          message: '${l10n.searchAllSourcesFailed(_failedSources.length)}\n'
              '${l10n.searchSourcesFailedFirst(_failedSources.first.summary)}',
          actionLabel: l10n.retry,
          onAction: () => _doSearch(_controller.text),
          secondaryActionLabel: l10n.searchFailedDetail,
          onSecondaryAction: _showFailedSourcesSheet,
        );
      }
      if (embedHeader) {
        // 跟随滑动：结果列表尚未出现（加载中/空态/全失败），条件栏先固定在
        // 内容上方；等结果列表出现后再并入列表首项随内容滚动。
        mainBody = Column(
          children: <Widget>[
            _buildHeader(context, l10n),
            Expanded(child: mainBody),
          ],
        );
      }
    } else {
      // 跟随滑动：条件栏（含失败原因条）作为滚动首项，随结果列表一起滚走。
      final Widget? leading = embedHeader
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _buildHeader(context, l10n, inline: true),
                if (_failedSources.isNotEmpty)
                  _buildFailedSourcesBar(context, l10n),
              ],
            )
          : null;
      // 结果逐源到达即插入列表；仍有源在搜/翻页追加时底部细进度条提示。
      mainBody = NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (_sourcesWithMore.isNotEmpty &&
              !_loading &&
              !_loadingMore &&
              n.metrics.extentAfter < 400 &&
              n.metrics.maxScrollExtent > 0) {
            _loadMore();
          }
          return false;
        },
        child: Column(
          children: <Widget>[
            // 自动隐显模式保留折叠动画；跟随滑动模式已并入列表首项。
            if (!embedHeader && _failedSources.isNotEmpty)
              _collapsibleChrome(_buildFailedSourcesBar(context, l10n)),
            Expanded(
              child: KeyedSubtree(
                // 跟随滑动：条件栏在列表首项，新一轮搜索从顶部开始，避免列表
                // 停在旧位置导致条件栏留在屏幕外。
                key: ValueKey<int>(embedHeader ? _searchGen : 0),
                child: _grid
                    ? _buildGrid(context, leading: leading)
                    : _buildList(context, leading: leading),
              ),
            ),
            if (_loading || _loadingMore)
              const LinearProgressIndicator(minHeight: 2),
          ],
        ),
      );
    }

    // 影视模块：媒体服务器作为可选源参与搜索——勾选才在结果顶部展示该段。
    if (widget.sourceType != SourceType.animeSource || !_mediaServerChecked) {
      return mainBody;
    }
    final query = _convText(_controller.text).trim();
    if (query.isEmpty) return mainBody;
    return Column(
      children: <Widget>[
        MediaServerSearchSection(query: query),
        Expanded(child: mainBody),
      ],
    );
  }

  Widget _buildGrid(BuildContext context, {Widget? leading}) {
    final layout = LayoutSettingsStore.instance.settings;
    final l10n = AppLocalizations.of(context);

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final CoverGridGeometry geo = resolveCoverGrid(
          availableWidth: c.maxWidth,
          layout: layout,
          horizontalPadding: AppTokens.spaceLg,
          hasMeta: true, // 来源名/「本地」meta 槽位
        );
        final int placeholders = geo.placeholderCountFor(_results.length);
        return CoverGrid(
          geometry: geo,
          titles: <String>[for (final item in _results) _convText(item.title)],
          cellCount: _results.length + placeholders,
          hasMeta: true, // 来源名/「本地」meta 槽位
          titleStyle: Theme.of(context).textTheme.bodyMedium,
          // 有前导条件栏时顶部内边距交给列表首项（条件栏紧贴搜索框），
          // 无前导时保持原顶部留白。
          padding: EdgeInsets.only(
            top: leading == null ? AppTokens.spaceLg : 0,
            bottom: AppTokens.spaceLg,
          ),
          leading: leading,
          cellBuilder: (BuildContext context, int i, int rowTitleLines) {
            if (i >= _results.length) return const SizedBox.shrink();
            final item = _results[i];
            final source =
                context.read<SourceRepository>().getById(item.sourceId ?? '');
            final String progKey = '${item.id}#${layout.showProgress}';
            final future = _progressFutures.putIfAbsent(
              progKey,
              () => layout.showProgress
                  ? _computeProgress(item)
                  : Future<double?>.value(null),
            );
            // 本地结果（导入/下载）无在线源，meta 显示「本地」标识。
            final bool isLocal = item.extra?['isLocal'] == true;
            return FutureBuilder<double?>(
              future: future,
              builder: (ctx, snap) => ContentCard(
                coverUrl: item.coverUrl,
                source: source,
                title: _convText(item.title),
                subtitle: _convText(item.author),
                meta: isLocal ? l10n.subTabLocal : source?.name,
                progress: snap.data,
                width: geo.itemWidth,
                titleLines: rowTitleLines,
                heroTag: 'search-${item.heroKey()}',
                highlightQuery: _convText(_controller.text),
                onTap: () => widget.onItemTap(item, 'search-${item.heroKey()}'),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildList(BuildContext context, {Widget? leading}) {
    final layout = LayoutSettingsStore.instance.settings;
    final l10n = AppLocalizations.of(context);
    final isCompact = layout.listStyle == ListLayoutStyle.compact;
    final bool hasLeading = leading != null;
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(
        AppTokens.spaceLg,
        hasLeading ? 0 : AppTokens.spaceLg,
        AppTokens.spaceLg,
        AppTokens.spaceLg,
      ),
      itemCount: _results.length + (hasLeading ? 1 : 0),
      separatorBuilder: (_, __) => const SizedBox(height: AppTokens.spaceMd),
      itemBuilder: (_, int index) {
        if (hasLeading && index == 0) return leading;
        final int i = hasLeading ? index - 1 : index;
        final item = _results[i];
        final source =
            context.read<SourceRepository>().getById(item.sourceId ?? '');
        final bool isLocal = item.extra?['isLocal'] == true;
        return AppCard(
          onTap: () => widget.onItemTap(item, 'search-${item.heroKey()}-list'),
          padding: EdgeInsets.zero,
          child: ListTile(
            contentPadding: EdgeInsets.symmetric(
              horizontal: AppTokens.spaceMd,
              vertical: isCompact ? AppTokens.spaceXs : AppTokens.spaceSm,
            ),
            leading: ClipRRect(
              borderRadius:
                  BorderRadius.circular(layout.coverRadius.toDouble()),
              child: SizedBox(
                width: isCompact ? 40 : 56,
                height: isCompact ? 56 : 78,
                child: AppCoverImage(
                  coverUrl: item.coverUrl,
                  source: source,
                  title: item.title,
                  width: isCompact ? 40 : 56,
                  height: isCompact ? 56 : 78,
                  heroTag: 'search-${item.heroKey()}-list',
                  radius: layout.coverRadius,
                ),
              ),
            ),
            title: layout.showTitle
                ? HighlightText(
                    text: _convText(item.title),
                    query: _convText(_controller.text),
                    style: Theme.of(context)
                        .textTheme
                        .bodyLarge
                        ?.copyWith(fontSize: layout.titleFontSize),
                    maxLines: layout.titleMaxLines,
                    overflow: TextOverflow.ellipsis,
                  )
                : null,
            subtitle: layout.showAuthor
                ? Text(
                    <String?>[
                      _convText(item.author),
                      if (isLocal) l10n.subTabLocal else source?.name,
                    ].where((s) => s != null && s.isNotEmpty).join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  )
                : null,
            trailing: layout.showProgress
                ? FutureBuilder<double?>(
                    future: _progressFutures.putIfAbsent(
                      '${item.id}#list',
                      () => _computeProgress(item),
                    ),
                    builder: (ctx, snap) {
                      final double? p = snap.data;
                      if (p == null || p <= 0) {
                        return const SizedBox.shrink();
                      }
                      return Text(
                        '${(p * 100).round()}%',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: Theme.of(context).colorScheme.primary,
                            ),
                      );
                    },
                  )
                : const Icon(Icons.chevron_right_rounded),
            onTap: () =>
                widget.onItemTap(item, 'search-${item.heroKey()}-list'),
          ),
        );
      },
    );
  }

  /// 计算某内容的进度值（0.0..1.0），供列表/网格「显示进度」开关使用。
  ///
  /// 与 online_content_list_screen 逻辑一致：影视用已看集数比例，小说/漫画用
  /// 已读章节占比；未缓存总章数时以极小进度标记「已开始」。
  Future<double?> _computeProgress(MediaItem item) async {
    final SourceType? type = item.sourceType;
    if (type?.isMediaFamily == true) {
      try {
        final watchedMgr = context.read<MediaWatchedManager>();
        final watched = watchedMgr.watchedCount(item.id);
        if (watched > 0 &&
            item.episodeCount != null &&
            item.episodeCount! > 0) {
          return (watched / item.episodeCount!).clamp(0.0, 1.0);
        }
      } on Object {/* 忽略 */}
    }
    if (type == SourceType.novelSource) {
      try {
        final p = await NovelProgressManager().get(item.id);
        if (p != null) {
          if (p.totalChapters != null && p.totalChapters! > 0) {
            return ((p.chapterIndex + 1) / p.totalChapters!).clamp(0.0, 1.0);
          }
          if (p.chapterIndex > 0) return 0.02;
        }
      } on Object {/* 忽略 */}
    }
    if (type == SourceType.mangaSource) {
      try {
        final p = await ComicProgressManager().get(item.id);
        if (p != null) {
          if (p.totalChapters != null && p.totalChapters! > 0) {
            return ((p.chapterIndex + 1) / p.totalChapters!).clamp(0.0, 1.0);
          }
          if (p.chapterIndex > 0) return 0.02;
        }
      } on Object {/* 忽略 */}
    }
    return null;
  }
}
