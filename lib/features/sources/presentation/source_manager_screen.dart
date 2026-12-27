/// 源管理页 —— 新版设计：Tab 式布局（源列表 / 源库 / 网络导入 / 本地导入）。
///
/// 支持按类型过滤，不同模块的源管理不互通。
/// 「源库」Tab 负责订阅第三方源仓库（index.json），并可进入库内挑选单个源导入。
library;

import 'dart:io';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:path/path.dart' as p;
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import '../../../core/widgets/app_chrome.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';

import '../../../core/auth/source_auth_manager.dart';
import '../../../core/models/plugin_config.dart';
import '../../../core/settings/general_settings.dart';
import '../../../core/services/config_loader.dart';
import '../../../core/services/source_group_store.dart';
import '../../../core/services/source_library_subscription.dart';
import '../../../core/services/source_probe_service.dart';
import '../../../core/services/source_probe_store.dart';
import '../../../core/services/source_repository.dart';
import '../../../core/scraper/media_api_service.dart';
import '../../../core/utils/app_haptics.dart';
import '../../../core/local/folder_import.dart';
import '../../../core/local/local_content_manager.dart' show isAndroidSafUri;
import '../../../core/local/saf_bridge.dart'
    show listFolderSourceFilesSaf, readSourceText, safBaseName;
import '../../../core/utils/app_log.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/app_glass_bar.dart';
import '../../../core/widgets/app_segmented_tabs.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/app_search_field.dart';
import '../../../core/widgets/app_url_input_bar.dart';
import '../../../core/widgets/unified_source_tile.dart';
import 'source_import_preview_screen.dart';
import 'source_export_sheet.dart';
import 'source_probe_report_sheet.dart';
import 'source_mirror_screen.dart';
import 'source_network_override_screen.dart';
import 'source_login_screen.dart';
import 'source_edit_screen.dart';
import 'source_group_ui.dart';
import 'sliver_card_slab.dart';
import 'package:nexhub/core/navigation/app_page_route.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_variable_dialog.dart'
    show isShuyuanSourceConfig, showShuyuanVariableEditor;
import 'package:nexhub/features/shuyuan/presentation/shuyuan_login_dialog.dart'
    show shuyuanLoginUrl, showShuyuanLogin;
import 'package:nexhub/core/widgets/app_alert_dialog.dart';
import 'library_sources_screen.dart';
import 'collect_api_import_screen.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/platform/platform_service.dart';

enum _SourceTab { list, library, network, local }

/// 源的行内状态快照（[SourceRepository.rowStateOf] 的返回类型，按值相等）。
typedef _RowState = ({bool enabled, bool isHidden, bool enabledExplore});

/// 分组视图里的一个段（组，或殿后的「未分组」虚拟段）。
typedef _GroupSection = ({String key, String name, List<PluginConfig> members});

/// [_SourceRow] 向宿主页面要行内容的回调宿主（由 [_SourceManagerScreenState]
/// 实现：操作回调与文案都落在页面 State 上，行只负责按源订阅状态）。
abstract interface class _SourceRowHost {
  Widget buildSourceTile(
    BuildContext context,
    PluginConfig source, {
    required _RowState state,
    required bool showNotLoggedIn,
    SourceProbeResult? probe,
  });
}

/// 源管理主页面。
class SourceManagerScreen extends StatefulWidget {
  /// 可选的类型过滤（null = 显示全部类型，用于设置页总入口）。
  final SourceType? filterType;

  /// 嵌入模式：为 [true] 时不包裹 Scaffold/AppBar/FAB，
  /// 仅输出 Tab 栏 + 内容区 Column，供各模块首页的 sourcesBody 使用。
  final bool embedded;

  /// 源列表 tab 顶部前置区块（如影视模块的媒体服务器配置区块）。
  /// 仅 [filterType] 非空的模块内列表生效；null = 无（其他模块不受影响）。
  final Widget? mediaServerSection;

  const SourceManagerScreen({
    super.key,
    this.filterType,
    this.embedded = false,
    this.mediaServerSection,
  });

  @override
  State<SourceManagerScreen> createState() => _SourceManagerScreenState();
}

class _SourceManagerScreenState extends State<SourceManagerScreen>
    with SingleTickerProviderStateMixin
    implements _SourceRowHost {
  _SourceTab _tab = _SourceTab.list;
  // 源列表 3 分类分段当前选中下标（0 小说 / 1 媒体 / 2 漫画）。
  int _category = 0;
  // 行 1（页面模式）下划线页签的指示条控制器：滑动动画归它管，
  // 内容切换仍由 [_tab] 驱动（onTap 与 [_switchTab] 双向同步）。
  late final TabController _modeTabCtrl = TabController(
    length: _SourceTab.values.length,
    vsync: this,
  );
  final TextEditingController _urlController = TextEditingController();

  // ── 长按拖动排序的实时断口跟踪 ──
  // Flutter 拖动时被拖项在列表内是透明占位（SizedBox），其余行平移让位；
  // 断口位置（_insertIndex）是框架内部状态，这里用同一套落点规则镜像
  // 计算，让断口两侧的行圆角随拖动实时更新。落下/取消全部清空。
  final Map<String, GlobalKey> _dragItemKeys = <String, GlobalKey>{};
  List<PluginConfig>? _dragSources; // 拖拽中的源列表（起始顺序）
  // 拖拽断口状态（被拖项起始下标 + 当前断口下标）。用 ValueNotifier 控制
  // 重建范围：拖起与断口变化只重建列表子树，不做整页 setState。
  final ValueNotifier<({int start, int gap})?> _dragGap =
      ValueNotifier<({int start, int gap})?>(null);
  double _pointerY = 0; // 最近一次指针 Y（Listener 记录）
  double _dragRefPointerY = 0; // 拖起时刻指针 Y（位移基准）
  double _dragOriginTopY = 0; // 被拖项起始 top（全局坐标）
  double _dragExtent = 0; // 被拖项高度（即断口宽度）
  Widget? _proxyTile; // 拖起时缓存的浮卡行内容（避免随指针逐帧重建）
  bool _autoScrollQueued = false; // 自动滚动帧回调是否已排队

  // 是否显示隐藏源
  bool _showHidden = false;

  // ── 源可用性检测 ──
  // 批量检测进行中：进度条 + 计数文本（停止按钮可中止后续任务）。
  // 已完成数走 ValueNotifier：逐源推进只重建进度条，不触发整页重建
  // （大库里 20 次整页重建会明显掉帧）。
  bool _probing = false;
  int _probeTotal = 0;
  final ValueNotifier<int> _probeDone = ValueNotifier<int>(0);
  // 取消句柄：点「停止」后已在跑的探测立即作废（不再等当前批次跑完）。
  SourceProbeCancellation? _probeCancel;

  /// 源列表搜索（仅「源列表」页签）：按名称 / id / 站点地址过滤。
  /// 搜索进行中禁用长按拖拽排序——排序回调把**当前可见子集**的 id 顺序
  /// 写回全量排序，过滤状态下拖动会把未显示源的顺序冲掉。
  final TextEditingController _sourceSearchController = TextEditingController();
  String _sourceQuery = '';

  /// 分组卡内超过 [_virtualListThreshold] 行时先截断，点「显示全部」放行
  /// （会话级，不持久化；键为分组 key，含未分组段）。
  final Set<String> _fullyShownGroups = <String>{};

  /// 搜索框 GlobalKey：大库虚拟化路径（列表 header 滑块）与合并
  /// 滚动路径随过滤行数跨阈值实时切换结构，用 GlobalKey 平移重挂搜索框，
  /// 输入焦点不丢（状态随元素迁移，见 [_buildListTab]）。
  final GlobalKey _sourceSearchFieldKey = GlobalKey();

  /// 源列表虚拟化阈值：超过该行数时列表改用 itemBuilder 懒建行并关掉
  /// shrinkWrap。shrinkWrap（低配整卡/合并滚动路径默认开启）要求首帧量出
  /// 全部行高＝全量构建+布局每一行，上千源会在进入页面时冻结甚至 OOM 崩溃。
  static const int _virtualListThreshold = 100;

  // 网络导入状态
  bool _networkLoading = false;
  String? _networkError;
  PluginConfig? _networkPreview;
  List<String> _validationErrors = <String>[];
  final TextEditingController _collectApiUrlController =
      TextEditingController();

  // 因年龄限制被拦截（未进入导入预览）的 18+ 源数量，用于提示横幅。
  int _importAgeBlockedCount = 0;

  // 本地导入状态
  String? _pickedFileName;

  // 库（library）tab 状态
  final TextEditingController _libraryUrlController = TextEditingController();
  final TextEditingController _libraryNameController = TextEditingController();
  bool _librarySubscribing = false;

  @override
  void dispose() {
    _modeTabCtrl.dispose();
    _dragGap.dispose();
    _probeDone.dispose();
    // 离开页面即取消：在跑的探测结果已无处置，别让它们继续占网络。
    _probeCancel?.cancel();
    _sourceSearchController.dispose();
    _urlController.dispose();
    _libraryUrlController.dispose();
    _libraryNameController.dispose();
    _collectApiUrlController.dispose();
    super.dispose();
  }

  /// 程序化切换页面模式（空状态「去导入源」等入口）：同步内容 [_tab]
  /// 与页签指示条位置。
  void _switchTab(_SourceTab t) {
    setState(() => _tab = t);
    _modeTabCtrl.animateTo(t.index);
  }

  // ── 源列表 ──
  List<PluginConfig> _getFilteredSources(SourceRepository repo) {
    var sources = repo.all;
    if (widget.filterType != null) {
      sources = sources
          .where((c) => c.type.mediaBucket == widget.filterType!.mediaBucket)
          .toList();
    }
    // 隐藏源默认不显示，除非用户开启「显示隐藏源」
    if (!_showHidden) {
      sources = sources.where((c) => !c.isHidden).toList();
    }
    // 年龄限制开启时隐藏 18+ 源（无法管理 / 无法浏览）
    sources = sources.where((c) => !repo.isAgeBlocked(c)).toList();
    // 源列表搜索：名称 / id / 站点地址，大小写不敏感（搜索框见
    // [_buildSourceSearchField]，挂在「源列表」页签顶部）。
    final String q = _sourceQuery.trim().toLowerCase();
    if (q.isNotEmpty) {
      sources = sources
          .where(
            (c) =>
                c.name.toLowerCase().contains(q) ||
                c.id.toLowerCase().contains(q) ||
                c.site.baseUrl.toLowerCase().contains(q),
          )
          .toList();
    }
    return sources;
  }

  /// 分类页签 → 分组作用域（mediaBucket 桶）：0 小说 / 1 媒体 / 2 漫画。
  SourceType get _categoryScope => switch (_category) {
        0 => SourceType.novelSource,
        1 => SourceType.animeSource,
        _ => SourceType.mangaSource,
      };

  /// 排序方式菜单：自定义拖动顺序 / 按权重 / 按更新时间 / 按响应时间。
  ///
  /// 权重、更新时间、响应时间随书源导入持久化，此前只解析不消费（用户侧
  /// 没有排序入口）。选择结果写回仓库并持久化。
  Widget _buildSourceSortMenu(AppLocalizations l10n) {
    // 用 read 而不是 watch / select：本方法在分组视图的 ListenableBuilder 里
    // 调用，拿的是页面 State 的 context——整库 `watch` 会让仓库的任何通知
    // （包括切开关）把整张分组视图重建一遍；排序方式属结构变更（切换时
    // 递增 structureVersion），页面本来就整页重建，这里直接读即可。
    final SourceRepository repo = context.read<SourceRepository>();
    return PopupMenuButton<SourceSortMode>(
      icon: const Icon(Icons.sort_rounded),
      tooltip: l10n.sortBy,
      initialValue: repo.sortMode,
      onSelected: (SourceSortMode mode) {
        AppHaptics.selectionClick();
        repo.setSortMode(mode);
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<SourceSortMode>>[
        PopupMenuItem<SourceSortMode>(
          value: SourceSortMode.custom,
          child: Text(l10n.sourceSortCustom),
        ),
        PopupMenuItem<SourceSortMode>(
          value: SourceSortMode.weight,
          child: Text(l10n.sourceSortWeight),
        ),
        PopupMenuItem<SourceSortMode>(
          value: SourceSortMode.lastUpdateTime,
          child: Text(l10n.sourceSortUpdated),
        ),
        PopupMenuItem<SourceSortMode>(
          value: SourceSortMode.respondTime,
          child: Text(l10n.sourceSortRespond),
        ),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════════
  // 源可用性检测
  // ═══════════════════════════════════════════════════════════════════════

  /// 批量检测当前可见（已启用）的源：每源发一次真实搜索，按结果标记
  /// 可用 / 无结果 / 不可用。只出结论不改状态，是否禁用由用户决定。
  Future<void> _probeVisibleSources(
    AppLocalizations l10n,
    List<PluginConfig> sources,
  ) async {
    if (_probing) return;
    final List<PluginConfig> targets =
        sources.where((PluginConfig s) => s.isEnabled).toList(growable: false);
    if (targets.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.sourceProbeNoTarget)),
      );
      return;
    }
    final MediaApiService api = context.read<MediaApiService>();
    final SourceProbeStore store = context.read<SourceProbeStore>();
    // 大库先确认：每个源都会真的发一次搜索，几百上千个源是分钟级操作。
    if (targets.length >= 20) {
      final bool? ok = await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogCtx) => AppAlertDialog(
          icon: const Icon(Icons.network_check_rounded),
          title: Text(l10n.sourceProbe),
          content: Text(l10n.sourceProbeConfirmBody(targets.length)),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogCtx).pop(true),
              child: Text(l10n.sourceProbeConfirmStart),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    final SourceProbeCancellation cancellation = SourceProbeCancellation();
    setState(() {
      _probing = true;
      _probeDone.value = 0;
      _probeTotal = targets.length;
      _probeCancel = cancellation;
    });
    // 本轮结果单独留一份：取消后没测的源不应拿历史结论去禁用。
    final Map<String, SourceProbeResult> fresh =
        <String, SourceProbeResult>{};
    final SourceProbeSummary summary = await SourceProbeService(api).probeAll(
      targets,
      cancellation: cancellation,
      onResult: (PluginConfig source, SourceProbeResult result) {
        fresh[source.id] = result;
        store.record(source.id, result, silent: true);
      },
      onProgress: (int done, int total) {
        if (!mounted) return;
        // 每 5 个刷一次行徽章：逐源刷新会让整个列表重建，得不偿失。
        if (done % 5 == 0 || done == total) store.notifyChanged();
        _probeDone.value = done;
      },
    );
    if (!mounted) return;
    store.notifyChanged();
    setState(() => _probing = false);
    // 失败源按目标顺序整理（与源列表顺序一致，用户好对号入座）。
    final List<({PluginConfig source, SourceProbeResult result})> failures =
        <({PluginConfig source, SourceProbeResult result})>[
      for (final PluginConfig s in targets)
        if (fresh[s.id]?.isFailed ?? false)
          (source: s, result: fresh[s.id]!),
    ];
    // 一个源都没测完（极端：刚开跑就停止）→ 只回汇总，没有可看的明细。
    if (fresh.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            l10n.sourceProbeSummary(summary.ok, summary.empty, summary.failed),
          ),
        ),
      );
      return;
    }
    // 其余情况一律弹报告面板：失败源可批量禁用/删除；没有失败源时面板
    // 只显示汇总（用户点检测就是要看结果，不该被静默吞掉）。
    final SourceProbeReportAction? action = await showSourceProbeReportSheet(
      context,
      summary: summary,
      failures: failures,
      cancelled: cancellation.isCancelled,
    );
    if (action == null || action.ids.isEmpty || !mounted) return;
    if (action.action == SourceProbeAction.delete) {
      await _deleteSourcesConfirmed(l10n, action.ids);
    } else {
      await _disableSources(action.ids);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.sourceProbeDisableDone(action.ids.length))),
      );
    }
  }

  /// 单源检测（源行「更多」菜单入口）。
  Future<void> _probeSingleSource(
    AppLocalizations l10n,
    PluginConfig source,
  ) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final MediaApiService api = context.read<MediaApiService>();
    final SourceProbeStore store = context.read<SourceProbeStore>();
    messenger.showSnackBar(
      SnackBar(
        content: Text('${source.name} · ${l10n.sourceProbeChecking}'),
        duration: const Duration(seconds: 25),
      ),
    );
    final SourceProbeResult result = await SourceProbeService(api).probe(source);
    if (!mounted) return;
    store.record(source.id, result);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(content: Text(_probeResultText(l10n, result))),
    );
  }

  /// 批量禁用失败源（报告面板动作）。
  Future<void> _disableSources(List<String> ids) async {
    final SourceRepository repo = context.read<SourceRepository>();
    for (final String id in ids) {
      await repo.setEnabled(id, false);
    }
  }

  /// 批量删除失败源（报告面板动作）：不可恢复，先二次确认。
  Future<void> _deleteSourcesConfirmed(
    AppLocalizations l10n,
    List<String> ids,
  ) async {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogCtx) => AppAlertDialog(
        icon: Icon(Icons.delete_forever_rounded, color: scheme.error),
        title: Text(l10n.deleteConfirmTitle),
        content: Text(l10n.sourceProbeDeleteConfirm(ids.length)),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final SourceRepository repo = context.read<SourceRepository>();
    final SourceProbeStore store = context.read<SourceProbeStore>();
    for (final String id in ids) {
      repo.removeSource(id);
      store.forget(id);
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.sourceProbeDeleteDone(ids.length))),
    );
  }

  String _probeResultText(AppLocalizations l10n, SourceProbeResult result) {
    switch (result.status) {
      case SourceProbeStatus.ok:
        return l10n.sourceProbeSingleOk(result.latencyMs, result.sampleCount);
      case SourceProbeStatus.empty:
        return l10n.sourceProbeSingleEmpty;
      case SourceProbeStatus.failed:
        return l10n.sourceProbeSingleFailed(_probeReasonText(l10n, result));
    }
  }

  String _probeReasonText(AppLocalizations l10n, SourceProbeResult result) {
    switch (result.message) {
      case 'timeout':
        return l10n.sourceProbeReasonTimeout;
      case 'verification':
        return l10n.sourceProbeReasonVerification;
      default:
        final String? msg = result.message;
        return (msg == null || msg.isEmpty) ? l10n.sourceProbeFailed : msg;
    }
  }

  /// 检测结果徽章（标题下方，与年龄分级/未登录徽章同排）。
  Widget _probeBadge(AppLocalizations l10n, SourceProbeResult result) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final (Color tone, String label) = switch (result.status) {
      SourceProbeStatus.ok => (
          AppStatusColors.ok(scheme),
          l10n.sourceProbeMs(result.latencyMs),
        ),
      SourceProbeStatus.empty => (
          AppStatusColors.warn(scheme),
          l10n.sourceProbeEmpty,
        ),
      SourceProbeStatus.failed => (
          AppStatusColors.fail(scheme),
          l10n.sourceProbeFailed,
        ),
    };
    final String time = _formatProbeTime(result.checkedAt);
    final String detail = result.status == SourceProbeStatus.failed
        ? '${_probeReasonText(l10n, result)}\n${l10n.sourceProbeCheckedAt(time)}'
        : l10n.sourceProbeCheckedAt(time);
    return Tooltip(
      message: detail,
      child: Chip(
        label: Text(label),
        backgroundColor: AppStatusColors.containerOf(tone),
        labelStyle:
            Theme.of(context).textTheme.labelSmall?.copyWith(color: tone),
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        side: BorderSide.none,
      ),
    );
  }

  static String _formatProbeTime(DateTime time) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(time.month)}-${two(time.day)} ${two(time.hour)}:'
        '${two(time.minute)}';
  }

  /// 批量检测进度行（分组视图顶部，检测中才出现）。
  Widget _buildProbeProgress(AppLocalizations l10n) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<int>(
      valueListenable: _probeDone,
      builder: (BuildContext context, int done, Widget? _) {
        final double? value =
            _probeTotal == 0 ? null : (done / _probeTotal).clamp(0.0, 1.0);
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppTokens.spaceLg,
            0,
            AppTokens.spaceMd,
            AppTokens.spaceXs,
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    ClipRRect(
                      borderRadius:
                          BorderRadius.circular(AppTokens.radiusSm),
                      child: LinearProgressIndicator(value: value),
                    ),
                    const SizedBox(height: AppTokens.spaceXxs),
                    Text(
                      l10n.sourceProbeRunning(done, _probeTotal),
                      style: Theme.of(context)
                          .textTheme
                          .labelSmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: () => _probeCancel?.cancel(),
                child: Text(l10n.sourceProbeStop),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 源列表搜索框（仅「源列表」页签渲染）：设计规范沿用 [AppSearchField]
  /// （与换源弹窗同款），默认左右留白与连体卡（spaceMd）对齐。不吸顶：
  /// 由调用方并入列表同一条滚动流，随内容一起滚走。[padding] 供 header
  /// 落在低配连体卡内部时改用与行内容（spaceLg）对齐的内缩留白。
  Widget _buildSourceSearchField(AppLocalizations l10n, {EdgeInsets? padding}) {
    return Padding(
      padding: padding ??
          const EdgeInsets.fromLTRB(
            AppTokens.spaceMd,
            AppTokens.spaceXs,
            AppTokens.spaceMd,
            AppTokens.spaceXs,
          ),
      child: AppSearchField(
        key: _sourceSearchFieldKey,
        controller: _sourceSearchController,
        hint: l10n.searchSourceHint,
        prefixIcon: const Icon(Icons.search_rounded, size: 20),
        onChanged: (String v) => setState(() => _sourceQuery = v),
      ),
    );
  }

  /// header 场景的搜索框（ReorderableListView 原生 header 滑块内）。
  /// 低配（默认）：header 落在连体卡 Material 内部，改用与行内容
  /// （ListTile contentPadding spaceLg）对齐的内缩留白，上下收紧交给
  /// 卡顶留白与列表内边距；高配：卡外是页面底，沿用默认留白即可与
  /// 行段水平对齐。
  Widget _buildHeaderSearchField(AppLocalizations l10n, bool lowSpec) {
    return _buildSourceSearchField(
      l10n,
      padding: lowSpec
          ? const EdgeInsets.fromLTRB(
              AppTokens.spaceLg,
              AppTokens.spaceXs,
              AppTokens.spaceLg,
              0,
            )
          : null,
    );
  }

  /// 按分类 Tab 过滤源（项 7）。
  /// [category] 对应 Tab 索引：0=novel, 1=media, 2=comic。
  List<PluginConfig> _getCategorySources(
    List<PluginConfig> sources,
    int category,
  ) {
    switch (category) {
      case 0:
        return sources.where((c) => c.type == SourceType.novelSource).toList();
      case 1:
        // 媒体 Tab：影视源 + 视频/音频源（legado bookSourceType=4/1 共用媒体栏）。
        return sources
            .where((c) => c.type.mediaBucket == SourceType.animeSource)
            .toList();
      case 2:
        return sources.where((c) => c.type == SourceType.mangaSource).toList();
      default:
        return sources;
    }
  }

  // ── 网络导入逻辑 ──
  Future<void> _fetchFromUrl() async {
    final url = _urlController.text.trim();
    if (url.isEmpty) return;
    final repo = context.read<SourceRepository>();

    setState(() {
      _networkLoading = true;
      _networkError = null;
      _networkPreview = null;
      _validationErrors = <String>[];
      _importAgeBlockedCount = 0;
    });

    try {
      // 这里需要 HttpFetcher，但为避免循环依赖，用基础的 HttpClient。
      // 必须带超时：裸 HttpClient 无连接/读取时限，地址不可达或响应流
      // 停滞时 √（suffixIcon）会永久停在加载转圈，用户侧表现为「填完地址
      // 后 √ 变成加载符号再也不回来」。
      final httpClient = HttpClient()
        ..connectionTimeout = const Duration(seconds: 15);
      final String text;
      try {
        final request = await httpClient.getUrl(Uri.parse(url));
        final response = await request.close();
        text = await response
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 30));
      } finally {
        httpClient.close();
      }

      // 统一批量解析：URL 返回合并 JSON（小说+媒体+漫画）也能一次导入。
      // 后台 isolate 解析：大书源列表主线程解析会冻结 UI。
      final configs = await SourceRepository.parseMixedSourcesAsync(text);

      if (!mounted) return;
      if (configs.isEmpty) {
        setState(() {
          _networkError = AppLocalizations.of(context).sourceUnrecognized;
          _networkLoading = false;
        });
        return;
      }

      // 专属类型页：只保留匹配类型的源，其他类型直接忽略。
      final matched = widget.filterType == null
          ? configs
          : configs
              .where(
                  (c) => c.type.mediaBucket == widget.filterType!.mediaBucket)
              .toList();
      final skippedByType = configs.length - matched.length;

      // 年龄限制开启时，18+ 源不可导入
      final ageBlocked = matched.where((c) => repo.isAgeBlocked(c)).toList();
      final importable = matched.where((c) => !repo.isAgeBlocked(c)).toList();
      _importAgeBlockedCount = ageBlocked.length;

      if (importable.isEmpty) {
        final l10n = AppLocalizations.of(context);
        setState(() {
          _networkError = ageBlocked.isNotEmpty
              ? l10n.ageRestrictionImportMatureBlocked
              : (skippedByType > 0
                  ? l10n.importNoMatchingType(
                      importTypeLabel(widget.filterType!, l10n),
                      skippedByType,
                    )
                  : l10n.sourceUnrecognized);
          _networkLoading = false;
        });
        return;
      }

      if (importable.length == 1) {
        setState(() {
          _networkPreview = importable.first;
          _validationErrors = const <String>[];
          _networkLoading = false;
        });
      } else {
        // 多源：推入独立导入预览页批量勾选，确认后直接入库。
        final items = importable
            .map((c) => ImportPreviewItem(
                  path: '',
                  fileName: url,
                  config: c,
                  type: c.type,
                  isValid: true,
                ))
            .toList();
        if (!mounted) return;
        final selected =
            await Navigator.of(context).push<List<ImportPreviewItem>>(
          AppPageRoute<List<ImportPreviewItem>>(
            builder: (_) => SourceImportPreviewScreen(
              items: items,
              filterType: widget.filterType,
              skippedByTypeCount: skippedByType,
              ageBlockedCount: ageBlocked.length,
            ),
          ),
        );
        if (!mounted) return;
        setState(() => _networkLoading = false);
        if (selected == null || selected.isEmpty) return;
        _importSelected(selected);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _networkError = e.toString();
          _networkLoading = false;
        });
      }
    }
  }

  void _openCollectApiImport() {
    final url = _collectApiUrlController.text.trim();
    Navigator.of(context).push(
      AppPageRoute<void>(
        builder: (_) => CollectApiImportScreen(
          initialUrl: url.isEmpty ? null : url,
        ),
      ),
    );
  }

  void _saveNetworkSource() {
    if (_networkPreview == null || _validationErrors.isNotEmpty) return;
    context.read<SourceRepository>().addSource(_networkPreview!);
    setState(() {
      _urlController.clear();
      _networkPreview = null;
      _validationErrors = <String>[];
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context).sourceImportSaved)),
    );
  }

  // ── 本地导入逻辑（支持文件 + 文件夹 + 预览勾选）──
  Future<void> _pickLocalFile() async {
    // 支持选择单个文件或文件夹
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const <String>['json', 'txt', 'xml'],
      allowMultiple: true,
    );
    if (result == null || result.files.isEmpty) return;

    _processPickedPaths(
        result.files.map((f) => f.path).whereType<String>().toList());
  }

  /// 选择文件夹导入。
  Future<void> _pickLocalFolder() async {
    // Android 必须用 FolderImport.pick（内部走 saf.pickDirectory 拿 content:// tree URI）；
    // 鸿蒙 PC 走系统目录选择并复制进沙箱；其余平台为真实路径。
    final dirPath = await FolderImport.pick(context);
    if (dirPath == null) {
      AppLog.instance.i('[源导入] 未选择文件夹（picker 返回 null）');
      return;
    }
    // 记录原始路径前缀 + 是否 SAF，便于在「运行日志」定位（之前日志为空的根因：
    // 空结果分支从未打日志，导致静默误报「未找到源文件」）。
    AppLog.instance.i('[源导入] 选目录 raw='
        '${dirPath.length > 90 ? '${dirPath.substring(0, 90)}…' : dirPath} '
        'isSaf=${isAndroidSafUri(dirPath)}');

    // 扫描目录下的所有支持的源文件。
    // Android 上 getDirectoryPath 返回 content:// SAF tree URI，dart:io 的
    // Directory 无法列举/读取，必须走 SAF 枚举；桌面则走真实文件系统。
    List<String> files;
    try {
      if (isAndroidSafUri(dirPath)) {
        files = await listFolderSourceFilesSaf(dirPath);
        AppLog.instance.i('[源导入] SAF 枚举得到 ${files.length} 个源文件');
      } else {
        final dir = Directory(dirPath);
        final exists = await dir.exists();
        AppLog.instance.i('[源导入] 文件系统模式 dir.exists=$exists');
        if (!exists) {
          // 目录不存在/不可访问（安卓分区存储下真实路径常读不到）→ 如实上报，
          // 不再静默 return 造成「未找到源文件」误报。
          AppLog.instance.e('[源导入] 目录不存在或不可访问: $dirPath');
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                  content: Text(AppLocalizations.of(context).folderScanFailed)),
            );
          }
          return;
        }
        files = <String>[];
        await for (final entity
            in dir.list(recursive: true, followLinks: false)) {
          if (entity is File) {
            final ext =
                p.extension(entity.path).toLowerCase().replaceFirst('.', '');
            if (const ['json', 'txt', 'xml'].contains(ext)) {
              files.add(entity.path);
            }
          }
        }
        AppLog.instance.i('[源导入] 文件系统枚举得到 ${files.length} 个源文件');
      }
    } on Object catch (e, st) {
      // SAF 列举失败（权限不足 / URI 无效 / SecurityException）必须如实上报，
      // 不能静默当作「未找到源文件」。
      AppLog.instance.eWithStack('[源导入] 文件夹扫描失败 $dirPath', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(AppLocalizations.of(context).folderScanFailed)),
        );
      }
      return;
    }

    if (files.isEmpty) {
      AppLog.instance.w('[源导入] 扫描结果为空（未找到源文件）dirPath='
          '${dirPath.length > 90 ? '${dirPath.substring(0, 90)}…' : dirPath}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppLocalizations.of(context).noLocalSource)),
        );
      }
      return;
    }

    _processPickedPaths(files);
  }

  /// 处理选中的文件路径列表：解析预览 → 弹出勾选对话框 → 导入选中项。
  Future<void> _processPickedPaths(List<String> paths) async {
    final repo = context.read<SourceRepository>();
    final items = <ImportPreviewItem>[];
    _importAgeBlockedCount = 0;
    for (final path in paths) {
      final fileName =
          isAndroidSafUri(path) ? safBaseName(path) : p.basename(path);
      try {
        final text = await readSourceText(path);
        // 统一批量解析：单 PluginConfig / JSON 数组（小说+媒体+漫画混排）/
        // 通用书源格式 / XML 等，一个文件可解析出多个源。
        // 后台 isolate 解析：大文件主线程解析会冻结 UI。
        final configs = await SourceRepository.parseMixedSourcesAsync(text);
        if (configs.isEmpty) {
          items.add(ImportPreviewItem(
            path: path,
            fileName: fileName,
            config: null,
            type: widget.filterType,
            isValid: false,
            error: AppLocalizations.of(context).sourceUnrecognized,
          ));
        } else {
          for (final c in configs) {
            // 年龄限制开启时，18+ 源不可导入
            if (repo.isAgeBlocked(c)) {
              _importAgeBlockedCount++;
              continue;
            }
            items.add(ImportPreviewItem(
              path: path,
              fileName: fileName,
              config: c,
              type: c.type,
              isValid: true,
            ));
          }
        }
      } on Object catch (e) {
        AppLog.instance.e('[源导入] 读取/解析失败 $fileName: $e');
        items.add(ImportPreviewItem(
          path: path,
          fileName: fileName,
          config: null,
          type: null,
          isValid: false,
          error: e.toString(),
        ));
      }
    }

    // 专属类型页（filterType != null）：只保留该类型的源，其他类型直接忽略。
    int skippedByType = 0;
    List<ImportPreviewItem> shownItems = items;
    if (widget.filterType != null) {
      final kept = <ImportPreviewItem>[];
      for (final it in items) {
        if (it.config != null &&
            it.type?.mediaBucket != widget.filterType!.mediaBucket) {
          // 有效但类型不符 → 直接忽略，计入跳过数
          skippedByType++;
        } else {
          // 无效（解析失败，用于错误提示）或类型匹配 → 保留
          kept.add(it);
        }
      }
      shownItems = kept;
    }

    if (!mounted) return;

    // 年龄限制：所有可解析源均为 18+ → 直接提示，不进入预览
    if (_importAgeBlockedCount > 0 &&
        shownItems.where((e) => e.isValid).isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(AppLocalizations.of(context)
                .ageRestrictionImportMatureBlocked)),
      );
      return;
    }

    if (items.isEmpty) {
      final l10n = AppLocalizations.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.sourceUnrecognized)),
      );
      return;
    }

    // 专属类型页：过滤后没有任何可显示源（全部为其他类型）→ 提示并退出预览。
    if (widget.filterType != null && shownItems.isEmpty && skippedByType > 0) {
      final l10n = AppLocalizations.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(l10n.importNoMatchingType(
            importTypeLabel(widget.filterType!, l10n),
            skippedByType,
          )),
        ),
      );
      return;
    }

    // 推入独立预览页勾选，确认后回传选中项并入库。
    // 页面盖住整个屏幕，外层 FAB / 导航不再需要联动隐藏。
    setState(() => _pickedFileName = null);
    final selected = await Navigator.of(context).push<List<ImportPreviewItem>>(
      AppPageRoute<List<ImportPreviewItem>>(
        builder: (_) => SourceImportPreviewScreen(
          items: shownItems,
          filterType: widget.filterType,
          skippedByTypeCount: skippedByType,
          ageBlockedCount: _importAgeBlockedCount,
        ),
      ),
    );
    if (selected == null || selected.isEmpty || !mounted) return;
    _importSelected(selected);
  }

  /// 确认导入选中的预览项（由独立预览页回传）。
  void _importSelected(List<ImportPreviewItem> selected) {
    // 批量入库：整批一次持久化 + 一次通知（逐个 addSource 的写盘/通知
    // 风暴在大库导入时冻结主线程）。
    final configs = selected
        .where((item) => item.config != null)
        .map((item) => item.config!)
        .toList();
    final successCount = configs.isEmpty
        ? 0
        : context.read<SourceRepository>().addSources(configs);

    if (mounted) {
      final l10n = AppLocalizations.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(l10n.sourceImportResult(successCount, selected.length)),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    // 只订阅结构版本，不整库 `watch`：切开关 / 发现开关这类行内状态变化
    // 不改变「有哪些源、什么顺序」，整页不重建，由对应那一行按源精确订阅
    // 自行刷新（见 [_SourceRow]）。此前任何一次仓库通知都把挂载着的所有行
    // 重建一遍，是切开关卡顿的根因。
    final SourceRepository repo = context.read<SourceRepository>();
    context.select<SourceRepository, int>(
      (SourceRepository r) => r.structureVersion,
    );
    final List<PluginConfig> filteredSources = _getFilteredSources(repo);

    // 嵌入模式：直接返回 Tab 内容（由外层 LibraryShell 提供 Scaffold/FAB）。
    if (widget.embedded) return _buildBody(l10n, scheme, filteredSources);

    return Scaffold(
      appBar: AppTopBar(
        title: Text(l10n.sourceManagementTitle),
        actions: <Widget>[
          // 可用性检测只在总源管理页出现（模块内的源页签没有 AppBar）：
          // 目标 = 当前分类的启用源；只在「源列表」页签露出（其余页签看不到
          // 被检测的列表）。
          if (widget.filterType == null && _tab == _SourceTab.list)
            _probing
                ? const Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: AppTokens.spaceMd,
                    ),
                    child: Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2.4),
                      ),
                    ),
                  )
                : IconButton(
                    icon: const Icon(Icons.network_check_rounded),
                    tooltip: l10n.sourceProbe,
                    onPressed: () => _probeVisibleSources(
                      l10n,
                      _getCategorySources(
                        _getFilteredSources(context.read<SourceRepository>()),
                        _category,
                      ),
                    ),
                  ),
          IconButton(
            icon: const Icon(Icons.ios_share_rounded),
            tooltip: l10n.sourceExport,
            onPressed: () => showSourceExportSheet(context),
          ),
          IconButton(
            icon: Icon(
              _showHidden
                  ? Icons.visibility_rounded
                  : Icons.visibility_off_rounded,
            ),
            tooltip: l10n.sourceShowHidden,
            onPressed: () => setState(() => _showHidden = !_showHidden),
          ),
        ],
        toolbarHeight: Theme.of(context).appBarTheme.toolbarHeight,
        // 总管理的四个页签并入顶栏 bottom，与标题栏共用同一层玻璃；
        // 分模块嵌入模式无独立顶栏，由 _buildBody 内的 AppTopChromeBar 承载。
        bottom: widget.filterType == null ? _buildModeTabBar(l10n) : null,
      ),
      body: _buildBody(l10n, scheme, filteredSources),
    );
  }

  /// 总管理页顶栏底部的四页签（源列表 / 源库 / 网络导入 / 本地导入）。
  PreferredSizeWidget _buildModeTabBar(AppLocalizations l10n) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return PreferredSize(
      preferredSize: const Size.fromHeight(48),
      child: TabBar(
        controller: _modeTabCtrl,
        // 保持原下划线文字页签样式，不跟随全局 M3E 药丸页签主题。
        labelColor: scheme.primary,
        unselectedLabelColor: scheme.onSurfaceVariant,
        indicatorSize: TabBarIndicatorSize.label,
        indicator: UnderlineTabIndicator(
          borderSide: BorderSide(color: scheme.primary, width: 3),
        ),
        dividerColor: scheme.outlineVariant,
        onTap: (int i) {
          AppHaptics.selectionClick();
          if (_tab.index != i) {
            setState(() => _tab = _SourceTab.values[i]);
          }
        },
        tabs: <Widget>[
          Tab(text: l10n.sourceListTab),
          Tab(text: l10n.libraryBookmarks),
          Tab(text: l10n.networkImportTab),
          Tab(text: l10n.localImportTab),
        ],
      ),
    );
  }

  /// 构建主体内容（Tab 栏 + 内容区），供嵌入模式和完整模式共用。
  Widget _buildBody(AppLocalizations l10n, ColorScheme scheme,
      List<PluginConfig> filteredSources) {
    // 总管理的下划线页签已并入 AppTopBar.bottom；这里只处理分模块嵌入模式，
    // 其胶囊分段栏位于 LibraryShell 顶栏下方，用同源玻璃层承载。
    return Column(
      children: <Widget>[
        if (widget.filterType != null) ...<Widget>[
          AppTopChromeBar(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppTokens.spaceLg,
                vertical: AppTokens.spaceSm,
              ),
              child: AppSegmentedTabs<_SourceTab>(
                selected: <_SourceTab>{_tab},
                translucent: true,
                onSelectionChanged: (sel) {
                  if (sel.isNotEmpty) {
                    setState(() => _tab = sel.first);
                  }
                },
                segments: <ButtonSegment<_SourceTab>>[
                  ButtonSegment<_SourceTab>(
                    value: _SourceTab.list,
                    icon: const Icon(Icons.list_rounded),
                    label: Text(l10n.sourceListTab),
                  ),
                  ButtonSegment<_SourceTab>(
                    value: _SourceTab.library,
                    icon: const Icon(Icons.cloud_rounded),
                    label: Text(l10n.libraryBookmarks),
                  ),
                  ButtonSegment<_SourceTab>(
                    value: _SourceTab.network,
                    icon: const Icon(Icons.cloud_download_rounded),
                    label: Text(l10n.networkImportTab),
                  ),
                  ButtonSegment<_SourceTab>(
                    value: _SourceTab.local,
                    icon: const Icon(Icons.file_present_rounded),
                    label: Text(l10n.localImportTab),
                  ),
                ],
              ),
            ),
          ),
          const Divider(height: 1),
        ],

        // Tab 内容
        Expanded(
          child: <Widget>[
            _buildListTab(l10n, filteredSources, scheme),
            _buildLibraryTab(l10n, scheme),
            _buildNetworkImportTab(l10n, scheme),
            _buildLocalImportTab(l10n, scheme),
          ][_tab.index],
        ),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════════
  // Tab 1: 源列表
  // ═══════════════════════════════════════════════════════════════════════
  Widget _buildListTab(
    AppLocalizations l10n,
    List<PluginConfig> sources,
    ColorScheme scheme,
  ) {
    // 若指定了 filterType（从模块设置页进入），直接显示单列表，不加分类 Tab。
    if (widget.filterType != null) {
      final section = widget.mediaServerSection;
      final Widget searchField = _buildSourceSearchField(l10n);
      if (sources.isEmpty) {
        // 搜索进行中但当前过滤集为空 → 搜索框保留（可继续编辑关键词），
        // 内容区显示「暂无结果」。
        if (_sourceQuery.trim().isNotEmpty) {
          return Column(
            children: <Widget>[
              searchField,
              Expanded(
                child: AppEmptyState(
                  icon: Icons.search_off_rounded,
                  message: l10n.noResults,
                ),
              ),
            ],
          );
        }
        if (section == null) {
          return AppEmptyState(
            icon: Icons.extension_rounded,
            message: l10n.sourceListEmpty,
            actionLabel: l10n.addSource,
            onAction: () => _switchTab(_SourceTab.network),
          );
        }
        // 有前置区块（媒体服务器配置）时，空状态放在区块下方仍可达。
        return Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppTokens.spaceMd,
                AppTokens.spaceXs,
                AppTokens.spaceMd,
                0,
              ),
              child: section,
            ),
            Expanded(
              child: AppEmptyState(
                icon: Icons.extension_rounded,
                message: l10n.sourceListEmpty,
                actionLabel: l10n.addSource,
                onAction: () => _switchTab(_SourceTab.network),
              ),
            ),
          ],
        );
      }
      // 搜索进行中才走平铺列表（跨组拍平、禁拖拽）。大库列表必须脱离
      // 合并滚动：合并滚动要求列表 shrinkWrap 撑开全部行，首帧全量构建+
      // 布局，上千源会冻结/OOM 崩溃；前置区块（媒体服务器配置）维持固定
      // 在列表上方。搜索框不吸顶：挂在 ReorderableListView 原生 header
      // 滑块里（同一滚动视图内的 SliverToBoxAdapter，无额外视口层），随
      // 列表滚走，行下标/拖拽/虚拟化不受影响；合并滚动路径直接把搜索框
      // 放进外层滚动流首子项。两条路径随过滤行数跨阈值实时切换，搜索框
      // 经 GlobalKey 平移重挂，输入焦点不丢。
      if (_sourceQuery.trim().isNotEmpty) {
        Widget content;
        if (sources.length > _virtualListThreshold) {
          content = Column(
            children: <Widget>[
              if (section != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppTokens.spaceMd,
                    AppTokens.spaceXs,
                    AppTokens.spaceMd,
                    0,
                  ),
                  child: section,
                ),
              Expanded(
                child: _buildSourceListView(
                  l10n,
                  sources,
                  header: _buildHeaderSearchField(
                    l10n,
                    !GeneralSettingsStore
                        .instance.settings.sourceDragSplitEffect,
                  ),
                ),
              ),
            ],
          );
        } else {
          content = SingleChildScrollView(
            // 媒体服务器区块与源列表并入同一条滚动流：列表 shrinkWrap 撑开、
            // 滚动交给外层，区块不再固定在顶部，而是跟着列表一起滚走。
            // 搜索框同样并入这条滚动流（首子项），随内容一起滚走。
            child: Column(
              children: <Widget>[
                searchField,
                if (section != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppTokens.spaceMd,
                      AppTokens.spaceXs,
                      AppTokens.spaceMd,
                      0,
                    ),
                    child: section,
                  ),
                _buildSourceListView(l10n, sources, scrollsWithParent: true),
              ],
            ),
          );
        }
        return SizedBox.expand(child: content);
      }
      // 分组视图（默认）：每组一张圆角卡（卡头可折叠、组内拖拽重排），
      // 前置区块、搜索/管理栏与卡片并入同一条滚动流。
      return _buildGroupedSourceList(
        l10n,
        sources,
        leadingSection: section,
        scope: widget.filterType!.mediaBucket,
      );
    }

    // filterType == null（设置页总入口）：3 分类胶囊分段（与页面模式行的
    // 下划线页签互换后的格式），内容按下标直接切换（不再走 TabBarView，
    // 分类间不再支持横滑）。搜索框不吸顶：非空分类挂在列表 header 滑块里
    // 随内容滚走；分类无源（无可滚内容）时钉在空态上方供继续编辑关键词。
    final List<PluginConfig> categorySources =
        _getCategorySources(sources, _category);
    final String categoryLabel = switch (_category) {
      0 => l10n.sourceCategoryNovel,
      1 => l10n.sourceCategoryMedia,
      _ => l10n.sourceCategoryComic,
    };
    final Widget categoryView;
    if (categorySources.isEmpty) {
      categoryView = Column(
        children: <Widget>[
          _buildSourceSearchField(l10n),
          Expanded(
            child: _buildCategoryList(l10n, categorySources, categoryLabel),
          ),
        ],
      );
    } else if (_sourceQuery.trim().isNotEmpty) {
      // 搜索进行中：跨组拍平的平铺列表（禁拖拽），结构不变。
      categoryView = _buildCategoryList(
        l10n,
        categorySources,
        categoryLabel,
        header: _buildHeaderSearchField(
          l10n,
          !GeneralSettingsStore.instance.settings.sourceDragSplitEffect,
        ),
      );
    } else {
      // 分组视图（默认）：每组一张圆角卡（卡头可折叠、组内拖拽重排），
      // 作用域=当前分类对应的模块桶。
      categoryView = _buildGroupedSourceList(
        l10n,
        categorySources,
        scope: _categoryScope,
      );
    }
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppTokens.spaceLg,
            vertical: AppTokens.spaceSm,
          ),
          child: AppSegmentedTabs<int>(
            selected: <int>{_category},
            onSelectionChanged: (sel) {
              if (sel.isNotEmpty) {
                setState(() => _category = sel.first);
              }
            },
            segments: <ButtonSegment<int>>[
              ButtonSegment<int>(
                value: 0,
                icon: const Icon(Icons.book_rounded),
                label: Text(l10n.sourceCategoryNovel),
              ),
              ButtonSegment<int>(
                value: 1,
                icon: const Icon(Icons.movie_rounded),
                label: Text(l10n.sourceCategoryMedia),
              ),
              ButtonSegment<int>(
                value: 2,
                icon: const Icon(Icons.image_rounded),
                label: Text(l10n.sourceCategoryComic),
              ),
            ],
          ),
        ),
        Expanded(child: SizedBox.expand(child: categoryView)),
      ],
    );
  }

  /// 构建单个分类下的源列表（含空状态）。
  /// [header] 非空时（仅非空分类）并入列表 header 滑块，不吸顶。
  Widget _buildCategoryList(
    AppLocalizations l10n,
    List<PluginConfig> sources,
    String categoryLabel, {
    Widget? header,
  }) {
    if (sources.isEmpty) {
      // 搜索进行中该分类无匹配 → 显示「暂无结果」而非分类空态。
      if (_sourceQuery.trim().isNotEmpty) {
        return AppEmptyState(
          icon: Icons.search_off_rounded,
          message: l10n.noResults,
        );
      }
      return AppEmptyState(
        icon: Icons.extension_rounded,
        message: l10n.sourceCategoryEmpty(categoryLabel),
        actionLabel: l10n.addSource,
        onAction: () => _switchTab(_SourceTab.network),
      );
    }
    return _buildSourceListView(l10n, sources, header: header);
  }

  // ═══════════════════════════════════════════════════════════════════════
  // 分组视图：每组一张「设置分组同款」圆角卡，卡间 12px 分隔；
  // 卡头可折叠（状态持久化在 [SourceGroupStore]），组内长按拖拽重排。
  // 分组按模块隔离（scope = mediaBucket 桶）：分组与空组只出现在所属模块。
  // ═══════════════════════════════════════════════════════════════════════

  /// 当前过滤集 [sources]（须已按模块过滤）按分组切段。分组按 [scope]
  /// 模块取定义、按存储顺序；仅保留当前视图有成员的组 + 本模块内全库
  /// 尚无成员的组（新建组不消失，但不跨模块出现）。未分组段固定殿后。
  List<({String key, String name, List<PluginConfig> members})>
      _groupSections(
    AppLocalizations l10n,
    SourceGroupStore store,
    List<PluginConfig> sources, {
    required SourceType scope,
  }) {
    final Map<String, List<PluginConfig>> byGroup =
        <String, List<PluginConfig>>{};
    for (final PluginConfig s in sources) {
      final String? gid = store.groupIdOf(s.id);
      if (gid == null) continue;
      (byGroup[gid] ??= <PluginConfig>[]).add(s);
    }
    final List<({String key, String name, List<PluginConfig> members})>
        sections =
        <({String key, String name, List<PluginConfig> members})>[];
    for (final SourceGroup g in store.groupsFor(scope)) {
      final List<PluginConfig>? members = byGroup[g.id];
      if (members != null && members.isNotEmpty) {
        sections.add((key: g.id, name: g.name, members: members));
      } else if (store.hasNoMember(g.id)) {
        sections.add((
          key: g.id,
          name: g.name,
          members: const <PluginConfig>[],
        ));
      }
    }
    // 归属表里指向已不存在分组的源（如数据半写损坏）按未分组兜底，
    // 不允许任何源从视图里消失。
    final Set<String> knownGroupIds =
        store.groupsFor(scope).map((g) => g.id).toSet();
    final List<PluginConfig> ungrouped = sources
        .where((s) {
          final String? gid = store.groupIdOf(s.id);
          return gid == null || !knownGroupIds.contains(gid);
        })
        .toList(growable: false);
    if (ungrouped.isNotEmpty) {
      sections.add((
        key: SourceGroupStore.ungroupedIdFor(scope),
        name: l10n.groupUngrouped,
        members: ungrouped,
      ));
    }
    return sections;
  }

  /// 分组视图主体：前置区块、搜索/管理栏与分组卡并入同一条滚动流。
  /// 搜索进行中不走本方法（调用方回退平铺列表，跨组拍平、禁拖拽）。
  ///
  /// 卡沿用「设置分组同款强调色连体卡」的两档渲染：低配（默认）=整卡
  /// 静态底色；高配（断卡动效开）=行分段自绘，组内拖拽断口跟手。
  ///
  /// **卡按滑块拆段**：卡头、行、截断行各是外层滚动视图里的一个滑块，行是
  /// [SliverReorderableList] 的直接子项——只构建视口附近的行（懒建）。此前
  /// 每张卡是一个 `shrinkWrap` 的内嵌可拖拽列表，要求首帧量出全部行高，
  /// 等于进页面时把整组（上限百行）一次建完，滚动到下一张卡再建一整组；
  /// 点「显示全部」更是把整组上千行塞进一帧，是大库进页面 / 滚动卡顿的
  /// 根因。拆段后拖拽仍限定在组内，且直接落在外层滚动视图上：框架自带的
  /// 边缘自动滚动从此可用（内嵌列表不可滚时才由 [_maybeAutoScroll] 接管）。
  /// 组内行超过 [_virtualListThreshold] 时截断出「显示全部」行（形态不变）。
  Widget _buildGroupedSourceList(
    AppLocalizations l10n,
    List<PluginConfig> sources, {
    Widget? leadingSection,
    required SourceType scope,
  }) {
    final SourceGroupStore store = context.read<SourceGroupStore>();
    final List<_GroupSection> sections =
        _groupSections(l10n, store, sources, scope: scope);
    // 只订阅「结构版本 + 各组折叠态」（值本身不用，仅用于变化时重排滑块）：
    // 折叠切换只增删对应组的滑块，行懒建后重排的也只是挂载着的那几行。
    // 折叠态拼成 0/1 串按值比较（不用 hash：碰撞会让某次折叠不刷新）。
    context.select<SourceGroupStore, (int, String)>(
      (SourceGroupStore s) => (
        s.structureVersion,
        sections
            .map((_GroupSection sec) => s.isCollapsed(sec.key) ? '1' : '0')
            .join(),
      ),
    );
    // 低配开关即时生效：监听通用设置，切换断卡动效后无需重进页面。
    return ListenableBuilder(
      listenable: GeneralSettingsStore.instance,
      builder: (BuildContext context, Widget? _) {
        final bool lowSpec =
            !GeneralSettingsStore.instance.settings.sourceDragSplitEffect;
        final ColorScheme scheme = Theme.of(context).colorScheme;
        final List<Widget> slivers = <Widget>[
          if (leadingSection != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppTokens.spaceMd,
                  AppTokens.spaceXs,
                  AppTokens.spaceMd,
                  0,
                ),
                child: leadingSection,
              ),
            ),
          SliverToBoxAdapter(child: _buildGroupHeaderBar(l10n, scope)),
          if (_probing)
            SliverToBoxAdapter(child: _buildProbeProgress(l10n)),
        ];
        for (int i = 0; i < sections.length; i++) {
          final _GroupSection section = sections[i];
          final String k = section.key;
          final bool collapsed = store.isCollapsed(k);
          final bool hasRows = !collapsed && section.members.isNotEmpty;
          // 滑块带 key：展开 / 折叠会增删排在前面的滑块，按位置匹配会把后面
          // 各组的卡头拆掉重建（折叠箭头的旋转动画被重置、行被整段重建）。
          slivers.add(
            SliverToBoxAdapter(
              key: ValueKey<String>('source-group-header:$k'),
              child: _buildGroupHeader(
                l10n,
                scheme,
                section,
                collapsed: collapsed,
                hasRows: hasRows,
                lowSpec: lowSpec,
                first: i == 0,
              ),
            ),
          );
          if (hasRows) {
            final bool capped = section.members.length >
                    _virtualListThreshold &&
                !_fullyShownGroups.contains(k);
            slivers.add(
              _buildGroupRowsSliver(
                l10n,
                scheme,
                section,
                lowSpec: lowSpec,
                capped: capped,
              ),
            );
            if (capped) {
              slivers.add(
                SliverToBoxAdapter(
                  key: ValueKey<String>('source-group-more:$k'),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppTokens.spaceMd,
                    ),
                    child: _buildGroupShowAllRow(
                      l10n,
                      scheme,
                      section,
                      lowSpec: lowSpec,
                    ),
                  ),
                ),
              );
            }
          }
          if (i < sections.length - 1) {
            slivers.add(
              const SliverToBoxAdapter(
                child: SizedBox(height: AppTokens.spaceSm),
              ),
            );
          }
        }
        // 收尾：底栏 / 安全区避让量留在卡外，末行能完整滚出底栏遮挡区。
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.only(bottom: context.glassBarInset.bottom),
            sliver: const SliverToBoxAdapter(child: SizedBox.shrink()),
          ),
        );
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (PointerDownEvent e) => _pointerY = e.position.dy,
          onPointerMove: (PointerMoveEvent e) {
            _pointerY = e.position.dy;
            _updateLiveGap();
            _maybeAutoScroll();
          },
          // 框架取消拖拽（系统手势等）不走 onReorderEnd，这里兜底复位。
          onPointerCancel: (PointerCancelEvent e) => _endDrag(),
          child: NotificationListener<ScrollNotification>(
            onNotification: (ScrollNotification n) {
              // 框架内置自动滚动引起的滚动也要同步断口圆角。
              _updateLiveGap();
              return false;
            },
            child: SizedBox.expand(
              child: CustomScrollView(slivers: slivers),
            ),
          ),
        );
      },
    );
  }

  /// 分组视图顶栏：搜索框（自带左右 12px 留白）+ 右侧「源排序」菜单与
  /// 「管理分组」入口（两者并排），按钮右缘与分组卡对齐。分组管理面板只
  /// 操作 [scope] 模块内的分组。
  ///
  /// 可用性检测入口不在这里：它是总源管理页的操作，挂在 AppBar「导出源」旁。
  Widget _buildGroupHeaderBar(AppLocalizations l10n, SourceType scope) {
    return Row(
      children: <Widget>[
        Expanded(child: _buildSourceSearchField(l10n)),
        _buildSourceSortMenu(l10n),
        Padding(
          padding: const EdgeInsets.only(right: AppTokens.spaceMd),
          child: AppIconButton(
            icon: Icons.create_new_folder_rounded,
            tooltip: l10n.manageGroups,
            onPressed: () => showSourceGroupManageSheet(context, scope),
          ),
        ),
      ],
    );
  }

  /// 分组卡的卡头段（独立滑块）。折叠 / 无行的组 = 一张只含卡头的完整圆角
  /// 卡；展开且有行 = 段顶圆角 + 其下发丝分隔线，行段紧随其后拼成整卡。
  /// [collapsed] 由调用方传入（驱动折叠箭头朝向）。
  Widget _buildGroupHeader(
    AppLocalizations l10n,
    ColorScheme scheme,
    _GroupSection section, {
    required bool collapsed,
    required bool hasRows,
    required bool lowSpec,
    required bool first,
  }) {
    final BorderRadius radius = hasRows
        ? const BorderRadius.vertical(top: Radius.circular(AppTokens.radiusLg))
        : BorderRadius.circular(AppTokens.radiusLg);
    final Widget content = Column(
      children: <Widget>[
        _buildGroupHeaderContent(l10n, scheme, section, collapsed),
        if (hasRows)
          const Divider(
            height: 1,
            thickness: 1,
            indent: AppTokens.spaceLg,
            endIndent: AppTokens.spaceLg,
          ),
      ],
    );
    final Widget card = lowSpec
        // 低配：静态底色 Material（卡头点击涟漪需要它承接墨水）。
        ? Material(
            color: AppTheme.cardContainer(scheme),
            shape: RoundedRectangleBorder(borderRadius: radius),
            clipBehavior: Clip.antiAlias,
            child: content,
          )
        // 高配（断卡动效）：无外层 Material，卡头段自绘。
        : Container(
            decoration: BoxDecoration(
              color: AppTheme.cardContainer(scheme),
              borderRadius: radius,
            ),
            child: content,
          );
    return Padding(
      // 卡间横向 12px 与前置区块对齐；首张卡上方留 4px 与搜索栏分开。
      padding: EdgeInsets.fromLTRB(
        AppTokens.spaceMd,
        first ? AppTokens.spaceXs : 0,
        AppTokens.spaceMd,
        0,
      ),
      child: card,
    );
  }

  /// 卡头内容行：分组名（设置分组同款 titleSmall+primary）+ 源计数 +
  /// 折叠箭头；点击切换折叠（持久化，未分组段同样可折叠）。
  Widget _buildGroupHeaderContent(
    AppLocalizations l10n,
    ColorScheme scheme,
    _GroupSection section,
    bool collapsed,
  ) {
    return InkWell(
      onTap: () => context
          .read<SourceGroupStore>()
          .setCollapsed(section.key, !collapsed),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppTokens.spaceLg,
          AppTokens.spaceSm,
          AppTokens.spaceMd,
          AppTokens.spaceSm,
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                section.name,
                style: Theme.of(context)
                    .textTheme
                    .titleSmall
                    ?.copyWith(color: scheme.primary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: AppTokens.spaceSm),
            Text(
              l10n.sourceGroupCount(section.members.length),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
            ),
            const SizedBox(width: AppTokens.spaceSm),
            AnimatedRotation(
              turns: collapsed ? -0.25 : 0,
              duration: const Duration(milliseconds: 150),
              child: Icon(
                Icons.expand_more_rounded,
                size: 20,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 截断卡尾的「显示全部 N 个源」行（独立滑块）：点按放行本组剩余行
  /// （会话级）。低配=整卡底段的 Material（承担卡底圆角）；高配=自绘分段
  /// 并承担卡底圆角。
  Widget _buildGroupShowAllRow(
    AppLocalizations l10n,
    ColorScheme scheme,
    _GroupSection section, {
    required bool lowSpec,
  }) {
    final Widget row = Column(
      children: <Widget>[
        const Divider(
          height: 1,
          thickness: 1,
          indent: AppTokens.spaceLg,
          endIndent: AppTokens.spaceLg,
        ),
        InkWell(
          onTap: () => setState(() => _fullyShownGroups.add(section.key)),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppTokens.spaceMd),
            child: Center(
              child: Text(
                l10n.sourceGroupShowAll(section.members.length),
                style: Theme.of(context)
                    .textTheme
                    .labelLarge
                    ?.copyWith(color: scheme.primary),
              ),
            ),
          ),
        ),
      ],
    );
    if (lowSpec) {
      return Material(
        color: AppTheme.cardContainer(scheme),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            bottom: Radius.circular(AppTokens.radiusLg),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: row,
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.cardContainer(scheme),
        borderRadius: const BorderRadius.vertical(
          bottom: Radius.circular(AppTokens.radiusLg),
        ),
      ),
      child: row,
    );
  }

  /// 行段的横向内缩（与卡头、前置区块同一 12px）。
  static const EdgeInsets _groupRowPadding =
      EdgeInsets.symmetric(horizontal: AppTokens.spaceMd);

  /// 分组卡的行段（独立滑块）：组内长按拖拽重排，直接落在外层滚动视图上
  /// （只构建视口附近的行）。与平铺列表共用同一套断口跟手机制（[_dragGap]
  /// / [_dragItemKeys] 按源 id 复用，断口下标为组内局部下标）；落点只合并回
  /// 本组子集在原全表中的槽位。[capped] 为 true 时末行不承担卡底圆角
  /// （由紧随其后的「显示全部」行收口）。
  ///
  /// 低配：行本身透明，整段的卡底色由 [SliverCardSlab] 连续铺成——观感与
  /// 此前的整卡 Material 一致（行间无缝；拖拽时被拖行原位的透明占位仍是
  /// 卡底色，卡片不像被挖空）。高配：行分段自绘，拖拽断口把卡分成两段。
  Widget _buildGroupRowsSliver(
    AppLocalizations l10n,
    ColorScheme scheme,
    _GroupSection section, {
    required bool lowSpec,
    required bool capped,
  }) {
    final List<PluginConfig> members = section.members;
    final List<PluginConfig> shown = capped
        ? members.sublist(0, _virtualListThreshold)
        : members;
    final Widget list = SliverReorderableList(
      itemCount: shown.length,
      proxyDecorator: _buildDragProxyDecorator(scheme),
      onReorderStart: (int index) {
        AppHaptics.thunk();
        final Rect? r = _dragItemRect(shown[index].id);
        _proxyTile = _sourceRow(shown[index]);
        _dragSources = shown;
        _dragOriginTopY = r?.top ?? 0;
        _dragExtent = r?.height ?? 0;
        _dragRefPointerY = _pointerY;
        _dragGap.value = (start: index, gap: index);
      },
      onReorderEnd: (int index) => _endDrag(),
      onReorderItem: (int oldIndex, int newIndex) {
        final List<String> ids = shown.map((PluginConfig s) => s.id).toList();
        final String moved = ids.removeAt(oldIndex);
        ids.insert(newIndex, moved);
        // 组内拖动只重排本组子集在原全表中的槽位（与分类子集拖动一致）。
        context.read<SourceRepository>().setVisibleSourceOrder(ids);
      },
      itemBuilder: (BuildContext context, int i) {
        final PluginConfig s = shown[i];
        return KeyedSubtree(
          // GlobalKey 供拖拽中实时量取行矩形（镜像落点规则用）。
          key: _dragKey(s.id),
          // 断口圆角在行内用 ValueListenableBuilder 精确订阅：未命中断口
          // 的行返回缓存实例，拖拽逐帧只重建断口两侧的 ≤2 行（其余卡、
          // 其余行不动）。
          child: _GroupDragRow(
            index: i,
            rowCount: shown.length,
            source: s,
            host: this,
            lowSpec: lowSpec,
            capped: capped,
            dragGap: _dragGap,
          ),
        );
      },
    );
    final Key key = ValueKey<String>('source-group-rows:${section.key}');
    if (lowSpec) {
      // 卡底色块必须包在内缩滑块里面：SliverCardSlab 按自身约束的横向宽度铺底，
      // 包在内缩外面会铺满整个视口左右（卡片没有左右边界）。
      return SliverPadding(
        key: key,
        padding: _groupRowPadding,
        sliver: SliverCardSlab(
          color: AppTheme.cardContainer(scheme),
          // 截断时卡底圆角由「显示全部」行收口，行段只铺直角。
          borderRadius: capped
              ? BorderRadius.zero
              : const BorderRadius.vertical(
                  bottom: Radius.circular(AppTokens.radiusLg),
                ),
          sliver: list,
        ),
      );
    }
    return SliverPadding(key: key, padding: _groupRowPadding, sliver: list);
  }

  /// 构建源列表 ListView（复用于单列表与分类 Tab）。
  /// 「设置分组同款强调色连体卡」由各行**分段底色**拼成（首末行补圆角、
  /// 行间发丝分隔线），外层只做视口圆角裁剪——有源的地方铺色、没有的
  /// 地方不铺，滚动中屏幕边缘也始终圆滑。拖拽时连体卡在被拖行处**断开
  /// 成两个圆角卡**，断口随拖动实时跟手（见 [_updateLiveGap]），回落
  /// 融为一体。无拖拽手柄，行内**长按**启动拖动排序。
  ///
  /// [scrollsWithParent] 为 true 时（媒体服务器区块并入滚动流的场景）：
  /// 列表 `shrinkWrap` 撑开全部行 + `NeverScrollableScrollPhysics` 把滚动
  /// 让给外层 [SingleChildScrollView]，自身不再截留手势。
  /// [header] 为搜索框等非行元素头部：以 SDK 原生 header 滑块并入同一
  /// 滚动视图（不吸顶、随内容滚走），不占行下标、不影响拖拽。
  Widget _buildSourceListView(
    AppLocalizations l10n,
    List<PluginConfig> sources, {
    bool scrollsWithParent = false,
    Widget? header,
  }) {
    // 登录态徽章由各行自己按源订阅（[_SourceRow]）：源登录/登出后只有
    // 受影响的行刷新「未登录」徽章，不再整表重建（项 2）。
    final ColorScheme scheme = Theme.of(context).colorScheme;
    // 低配开关（默认低配）：关闭「断卡」动效时整表为一张静态强调色卡
    // （首次对话版式），无分段、无断开，仅浮起强调色浮卡。
    final bool lowSpec =
        !GeneralSettingsStore.instance.settings.sourceDragSplitEffect;
    // 断口状态用 ValueNotifier 控制重建范围：拖起与断口变化只重建列表
    // 子树（[_buildReorderableList]），不做整页 setState，长按拖动更顺滑。
    final Widget list = ValueListenableBuilder<({int start, int gap})?>(
      valueListenable: _dragGap,
      builder: (context, drag, _) => _buildReorderableList(
        l10n,
        scheme,
        sources,
        scrollsWithParent,
        lowSpec,
        drag,
        header,
      ),
    );
    // 视口处理：高配=透明圆角裁剪（滚动中边缘圆滑，卡底由行段自绘）；
    // 低配=整表一张静态强调色圆角卡（首次对话版式），左右 12px 与前置
    // 区块对齐。底栏/安全区避让量必须留在卡外：低配卡底由 Material 铺在
    // 整张列表（含其内边距）之下，避让量若算进列表 padding，最后一行到
    // 底栏之间的无源区域会被整体涂成强调色（鸿蒙等移动端 extendBody
    // 注入的避让高度可达整条底栏）。Listener 记录指针位置驱动断口重算与
    // 边缘自动滚动（[_maybeAutoScroll]）；滚动通知覆盖框架内置自动滚动
    // 场景的断口同步。开关即时生效：监听通用设置，切换后无需重进页面。
    return ListenableBuilder(
      listenable: GeneralSettingsStore.instance,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (PointerDownEvent e) => _pointerY = e.position.dy,
        onPointerMove: (PointerMoveEvent e) {
          _pointerY = e.position.dy;
          _updateLiveGap();
          _maybeAutoScroll();
        },
        // 框架取消拖拽（系统手势等）不走 onReorderEnd，这里兜底复位。
        onPointerCancel: (PointerCancelEvent e) => _endDrag(),
        child: NotificationListener<ScrollNotification>(
          onNotification: (ScrollNotification n) {
            // 框架内置自动滚动引起的滚动也要同步断口圆角。
            _updateLiveGap();
            return false;
          },
          child: lowSpec
              ? Align(
                  // 外层（Expanded/TabBarView）给的是「必须撑满视口」的紧约束，
                  // 会把 shrinkWrap 的收缩顶回去，导致整卡把末行以下的无源空白
                  // 也裹进卡底色。Align 把约束放松成「至多这么大」，卡即可按
                  // 内容收缩、靠顶对齐；行数超出视口时仍在卡内正常滚动。
                  alignment: Alignment.topCenter,
                  child: Padding(
                    // 顶部留 8px 与媒体服务器等前置区块分开：卡内的顶部留白
                    // 属于卡底色，不构成两张卡之间的间隔。底部避让量加在卡
                    // 外，卡底只包有源的行。
                    padding: const EdgeInsets.fromLTRB(
                          AppTokens.spaceMd,
                          AppTokens.spaceSm,
                          AppTokens.spaceMd,
                          0,
                        ) +
                        context.glassBarInset,
                    child: Material(
                      color: AppTheme.cardContainer(scheme),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: list,
                    ),
                  ),
                )
              : ClipRRect(
                  borderRadius: BorderRadius.circular(AppTokens.radiusLg),
                  child: list,
                ),
        ),
      ),
      builder: (context, child) => child!,
    );
  }

  /// ReorderableListView 本体。断口状态 [drag] 变化时仅此子树重建，
  /// 断口两侧行的圆角随拖动实时更新（平移映射见内注释）。
  /// [lowSpec] 为 true（默认，设置关闭「断卡」动效）：整表一张静态强调色
  /// 卡（首次对话版式），无分段、无断开，拖动中卡片完全不动。
  Widget _buildReorderableList(
    AppLocalizations l10n,
    ColorScheme scheme,
    List<PluginConfig> sources,
    bool scrollsWithParent,
    bool lowSpec,
    ({int start, int gap})? drag,
    Widget? header,
  ) {
    // 断口两侧行的下标（拖拽中由 [_updateLiveGap] 实时更新）。
    // SDK 平移规则：g<d 时 [g,d) 各行下移一格、g>d 时 (d,g) 各行上移一格，
    // 故视觉断口槽位 gapSlot = g<=d ? g : g-1；两侧行按平移映射还原。
    // 未拖拽时 d、g 置 -1（不与任何行下标匹配）。低配模式一律 -1（不动）。
    final int dd = drag?.start ?? -1;
    final int gg = drag?.gap ?? -1;
    final bool dragging = drag != null;
    final int gapSlot = dragging ? (gg <= dd ? gg : gg - 1) : 0;
    final int aboveGapItem =
        (!dragging || lowSpec) ? -1 : (gg > dd + 1 ? gapSlot : gapSlot - 1);
    final int belowGapItem = (!dragging || lowSpec)
        ? -1
        : (gg < dd && gapSlot + 1 <= dd ? gapSlot : gapSlot + 1);
    // 大库列表虚拟化：超过阈值后行必须懒建，且 shrinkWrap 必须关闭——
    // shrinkWrap 要求首帧量出全部行高，等于把每一行都构建+布局一遍，
    // 上千源会冻结主线程甚至 OOM（「导入太多书源后进源管理崩溃」的根因）。
    final bool virtual = sources.length > _virtualListThreshold;
    // 一律走 .builder：itemBuilder 懒建行（小列表行为与 children 版一致）。
    return ReorderableListView.builder(
      itemCount: sources.length,
      // 非行元素头部（源列表搜索框）：SDK 以同一滚动视图内的
      // SliverToBoxAdapter 承载，跟列表一起滚动，不占行下标、不影响拖拽。
      header: header,
      // 低配（默认）：整卡为一张静态强调色卡（首次对话版式），行内容平铺，
      // 卡自身左右 12px 与媒体服务器等前置区块对齐；底栏避让由外层卡片
      // Padding 承担（卡内只留设计留白，避免无源空白被涂成卡底色）。
      // 高配：分段底色在缩进区内拼成整卡，避让量留在列表内供滚动穿透。
      padding: lowSpec
          ? const EdgeInsets.fromLTRB(
              0,
              AppTokens.spaceSm,
              0,
              AppTokens.spaceMd,
            )
          : const EdgeInsets.fromLTRB(
                AppTokens.spaceMd,
                AppTokens.spaceSm,
                AppTokens.spaceMd,
                AppTokens.spaceMd,
              ) +
              context.glassBarInset,
      // 媒体服务器区块场景：列表全部行直接撑开，滚动交给外层容器。
      // 低配整卡模式同理收成内容高度：卡底只包住有源的行，末行以下的
      // 空白区不再被强调色卡裹住（高配行段自绘本就如此）。
      shrinkWrap: !virtual && (scrollsWithParent || lowSpec),
      physics: scrollsWithParent && !virtual
          ? const NeverScrollableScrollPhysics()
          : null,
      // 禁用默认拖动手柄：拖动改由行内长按接管，行首不再被把手占位。
      buildDefaultDragHandles: false,
      // 拖起浮卡：见 [_buildDragProxyDecorator]。
      proxyDecorator: _buildDragProxyDecorator(scheme),
      // 拖起：记录被拖项几何与指针基准，断口从起始位开始跟随；落下：
      // 清空，行圆角复位、融回连体卡。全程不整页 setState。
      onReorderStart: (int index) {
        // MD3「Thunk」：拖拽拿起。
        AppHaptics.thunk();
        final Rect? r = _dragItemRect(sources[index].id);
        _proxyTile = _sourceRow(sources[index]);
        _dragSources = sources;
        _dragOriginTopY = r?.top ?? 0;
        _dragExtent = r?.height ?? 0;
        _dragRefPointerY = _pointerY;
        _dragGap.value = (start: index, gap: index);
      },
      onReorderEnd: (int index) => _endDrag(),
      onReorderItem: (int oldIndex, int newIndex) {
        final ids = sources.map((s) => s.id).toList();
        final moved = ids.removeAt(oldIndex);
        ids.insert(newIndex, moved);
        // 子集拖动只重排可见项在原全表中的槽位：直接写全量顺序会把
        // 分类/模块/隐藏过滤掉的源统一推到末尾。
        context.read<SourceRepository>().setVisibleSourceOrder(ids);
      },
      // itemBuilder 懒建行（大库只构建可见行；小列表行为与逐条 children 一致）。
      itemBuilder: (BuildContext context, int i) {
        final s = sources[i];
        return KeyedSubtree(
          // GlobalKey 供拖拽中实时量取行矩形（镜像落点规则用）。
          key: _dragKey(s.id),
          child: lowSpec
              ? // 低配（默认）：行内容平铺在整卡上，无分段底色、无圆角。
              Column(
                  children: <Widget>[
                    if (i > 0)
                      const Divider(
                        height: 1,
                        thickness: 1,
                        indent: AppTokens.spaceLg,
                        endIndent: AppTokens.spaceLg,
                      ),
                    // 搜索进行中不挂拖拽监听：过滤子集排序会冲掉未显示源的顺序。
                    _sourceQuery.isEmpty
                        ? ReorderableDelayedDragStartListener(
                            index: i,
                            child: _sourceRow(s),
                          )
                        : _sourceRow(s),
                  ],
                )
              : Container(
                  key: Key(s.id),
                  decoration: BoxDecoration(
                    // 分段底色拼出连体卡；列表内被拖项由框架隐藏为透明占位。
                    color: AppTheme.cardContainer(scheme),
                    borderRadius: BorderRadius.vertical(
                      top: (i == 0 || i == belowGapItem)
                          ? const Radius.circular(AppTokens.radiusLg)
                          : Radius.zero,
                      bottom: (i == sources.length - 1 || i == aboveGapItem)
                          ? const Radius.circular(AppTokens.radiusLg)
                          : Radius.zero,
                    ),
                  ),
                  child: Column(
                    children: <Widget>[
                      // 发丝分隔线随行携带（与设置分组一致），首行无线。
                      if (i > 0)
                        const Divider(
                          height: 1,
                          thickness: 1,
                          indent: AppTokens.spaceLg,
                          endIndent: AppTokens.spaceLg,
                        ),
                      // 长按整行启动拖动；开关/「更多」菜单等控件自身手势
                      // 优先，点击行为不受影响。搜索进行中不挂拖拽监听
                      // （过滤子集排序会冲掉未显示源的顺序）。
                      _sourceQuery.isEmpty
                          ? ReorderableDelayedDragStartListener(
                              index: i,
                              child: _sourceRow(s),
                            )
                        : _sourceRow(s),
                    ],
                  ),
                ),
        );
      },
    );
  }

  /// 拖起浮卡外观：强调色底 + 圆角 + 单层投影（无缩放/位移/描边），平铺与
  /// 分组两处列表共用。不用传入的 child：它在拖拽态重建前就被捕获，自带
  /// 方角行底，会盖住浮卡样式；这里换成拖起时缓存的无底色行内容
  /// （[_proxyTile]，代理随指针每帧重建、行内容只建一次）。
  Widget Function(Widget child, int index, Animation<double> animation)
      _buildDragProxyDecorator(ColorScheme scheme) {
    final Color dragBg = Color.alphaBlend(
      scheme.primaryContainer.withValues(alpha: 0.5),
      AppTheme.cardContainer(scheme),
    );
    return (Widget child, int index, Animation<double> animation) {
      return AnimatedBuilder(
        animation: animation,
        builder: (BuildContext context, Widget? _) {
          final double t = Curves.easeOut.transform(animation.value);
          return DecoratedBox(
            decoration: BoxDecoration(
              color: dragBg,
              borderRadius: BorderRadius.circular(AppTokens.radiusLg),
              boxShadow: <BoxShadow>[
                // 阴影随拖拽进度渐入，先快后缓。
                BoxShadow(
                  color: scheme.shadow.withValues(alpha: 0.26 * t),
                  blurRadius: 16 * t + 4,
                  offset: Offset(0, 7 * t + 2),
                ),
              ],
            ),
            // 松手后的回落动画每帧仍会走到这里（_dragGap 已空），故不判空。
            child: _proxyTile ?? child,
          );
        },
      );
    };
  }

  /// 源管理页的一行（列表行与拖拽浮卡共用）：无自带卡底，底色由外层提供；
  /// 开关 / 发现 / 隐藏状态、登录态与检测结果由 [_SourceRow] 按源精确订阅。
  Widget _sourceRow(PluginConfig s) => _SourceRow(source: s, host: this);

  /// 行内容本体（[_SourceRowHost]）：[state] 是该源的行内状态生效值，
  /// [probe] 为最近一次检测结果（null = 未检测过）。
  @override
  Widget buildSourceTile(
    BuildContext context,
    PluginConfig s, {
    required _RowState state,
    required bool showNotLoggedIn,
    SourceProbeResult? probe,
  }) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    return UnifiedSourceTile(
      name: s.name,
      url: s.site.baseUrl,
      enabled: state.enabled,
      deprecated: s.isDeprecated,
      ageRating: s.ageRating,
      isHidden: state.isHidden,
      // 项 2：仅对声明了登录入口、且当前未登录的源显示「未登录」
      // （由 [_SourceRow] 按源订阅登录态后传入）。
      showNotLoggedIn: showNotLoggedIn,
      deprecatedLabel: l10n.deprecated,
      mirrorSettingsTooltip: l10n.mirrorSettings,
      hideTooltip: l10n.sourceHide,
      unhideTooltip: l10n.sourceShowHidden,
      deleteTooltip: l10n.sourceDelete,
      migrateTooltip: l10n.sourceMigrate,
      networkOverrideTooltip: l10n.sourceNetworkOverride,
      loginTooltip:
          isShuyuanSourceConfig(s) ? l10n.bookSourceLogin : l10n.sourceLogin,
      // legado 书源同样复用全字段编辑页；其变量键值编辑独立为「源变量」项。
      editTooltip: l10n.sourceEdit,
      varsTooltip: l10n.bookSourceVarEdit,
      // 源管理页：操作收进「更多」菜单，更清爽
      useMoreMenu: true,
      moreMenuTooltip: l10n.moreActions,
      groupTooltip: l10n.sourceGroupAssignTitle,
      onGroup: () => showSourceGroupAssignDialog(context, s),
      isIncognito: ConfigLoader.instance.isIncognito(s),
      incognitoTooltip: l10n.incognitoMode,
      incognitoOnLabel: l10n.incognitoModeOn,
      onIncognitoToggle: (bool value) async {
        await ConfigLoader.instance.setIncognito(s.id, value);
        if (mounted) {
          setState(() {});
          // 明确回显切换结果：无痕开启/关闭后源行外观不变，仅靠菜单项
          // 状态难以确认是否生效。异步间隙之后用页面自己的 context
          // （已由 mounted 守卫），不用行构建时传入的那个。
          ScaffoldMessenger.of(this.context).showSnackBar(
            SnackBar(
              content:
                  Text(value ? l10n.incognitoOnToast : l10n.incognitoOffToast),
            ),
          );
        }
      },
      onToggle: (bool value) =>
          context.read<SourceRepository>().setEnabled(s.id, value),
      enabledExplore: state.enabledExplore,
      exploreOnLabel: l10n.sourceExploreOn,
      exploreOffLabel: l10n.sourceExploreOff,
      onExploreToggle: (bool value) => context
          .read<SourceRepository>()
          .setEnabledExplore(s.id, value),
      onMirrorSettings: () => Navigator.of(context).push(
        AppPageRoute<void>(
          builder: (_) => SourceMirrorScreen(source: s),
        ),
      ),
      onNetworkOverride: () => Navigator.of(context).push(
        AppPageRoute<void>(
          builder: (_) => SourceNetworkOverrideScreen(source: s),
        ),
      ),
      onLogin: isShuyuanSourceConfig(s) && shuyuanLoginUrl(s) != null
          ? () => showShuyuanLogin(context, s)
          : () => Navigator.of(context).push(
                AppPageRoute<void>(
                  builder: (_) => SourceLoginScreen(source: s),
                ),
              ),
      onHide: () => context
          .read<SourceRepository>()
          .setHidden(s.id, !state.isHidden),
      onEdit: () => _showEditDialog(s),
      onVars: isShuyuanSourceConfig(s)
          ? () => showShuyuanVariableEditor(context, s)
          : null,
      onDelete: () => _showDeleteConfirm(s),
      onMigrate:
          s.migrationMessage != null ? () => _showMigrateDialog(s) : null,
      extraBadge: probe == null ? null : _probeBadge(l10n, probe),
      onProbe: () => _probeSingleSource(l10n, s),
      probeTooltip: l10n.sourceProbe,
    );
  }

  GlobalKey _dragKey(String id) => _dragItemKeys.putIfAbsent(id, GlobalKey.new);

  Rect? _dragItemRect(String id) {
    final BuildContext? ctx = _dragItemKeys[id]?.currentContext;
    if (ctx == null) return null;
    final RenderObject? ro = ctx.findRenderObject();
    if (ro is! RenderBox || !ro.attached) return null;
    return ro.localToGlobal(Offset.zero) & ro.size;
  }

  void _endDrag() {
    if (_dragGap.value == null) return;
    _dragSources = null;
    // _proxyTile 不清空：松手后浮卡还有约 250ms 回落动画，期间代理每帧
    // 仍会重建（此时 _dragGap 已空），清空会触发「Null check operator」
    // 崩溃；缓存会在下一次拖起时整体覆盖。
    _dragGap.value = null;
  }

  /// 镜像 SliverReorderableList._dragUpdateItems 的落点规则
  /// （vertical / 非 reverse）：以「浮卡起止边 vs 各行实时矩形」求出
  /// 断口下标，驱动断口两侧行圆角随拖动更新。由拖拽期间的逐帧核对
  /// （[_queueGapCheck]）触发，指针移动与列表自动滚动都覆盖。
  void _updateLiveGap() {
    // 低配模式：不做实时断口（卡片不动，仅拖起/松手时变化）。
    if (!GeneralSettingsStore.instance.settings.sourceDragSplitEffect) {
      return;
    }
    final List<PluginConfig>? sources = _dragSources;
    final ({int start, int gap})? drag = _dragGap.value;
    if (sources == null || drag == null) return;
    final double proxyStart = _dragOriginTopY + (_pointerY - _dragRefPointerY);
    final double proxyEnd = proxyStart + _dragExtent;
    int newIndex = drag.gap;
    for (int i = 0; i < sources.length; i++) {
      if (i == drag.start) {
        // 被拖项的 GlobalKey 已随浮卡重挂载到 Overlay，量不到原始槽位，
        // 直接用拖起时捕获的几何：浮卡末边回到原槽位后半段时断口回起点。
        final double itemMiddle = _dragOriginTopY + _dragExtent / 2;
        final double itemEnd = _dragOriginTopY + _dragExtent;
        if (itemMiddle <= proxyEnd && proxyEnd <= itemEnd) newIndex = i;
        continue;
      }
      final Rect? r = _dragItemRect(sources[i].id);
      if (r == null) continue;
      final double itemStart = r.top;
      final double itemEnd = r.bottom;
      final double itemMiddle = r.top + r.height / 2;
      if (itemStart <= proxyStart && proxyStart <= itemMiddle) {
        // 浮卡起边进入该行前半段：断口换到该行之前。
        newIndex = i;
        break;
      }
      if (itemMiddle <= proxyEnd && proxyEnd <= itemEnd) {
        // 浮卡末边进入该行后半段：断口换到该行之后。
        newIndex = i + 1;
        break;
      }
      if (itemEnd < proxyStart && newIndex < i + 1) {
        newIndex = i + 1;
      } else if (proxyEnd < itemStart && newIndex > i) {
        newIndex = i;
      }
    }
    if (newIndex != drag.gap) {
      _dragGap.value = (start: drag.start, gap: newIndex);
    }
  }

  /// 拖拽自动滚动。正常流程由框架内置的 EdgeDraggingAutoScroller 负责，
  /// 这里只在它失效时接管：内层列表为 NeverScrollable（shrinkWrap 并入
  /// 外层滚动流）时，内置滚动被 physics 门禁停用，改为滚动外层容器。
  /// 指针贴近视口上下边缘时逐帧步进滚动，离开边缘或拖拽结束自动停止。
  void _maybeAutoScroll() {
    if (_autoScrollQueued) return;
    _autoScrollQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _autoScrollQueued = false;
      if (!mounted || _dragGap.value == null) return;
      // 先用上一帧滚动后的新矩形重算断口，再滚下一步（jumpTo 当帧不重排）。
      _updateLiveGap();
      if (_scrollTowardEdge()) {
        _maybeAutoScroll();
      }
    });
  }

  /// 向指针所在的边缘滚动一步；返回指针是否仍在边缘触发区内。
  bool _scrollTowardEdge() {
    final List<PluginConfig>? sources = _dragSources;
    final int? d = _dragGap.value?.start;
    if (sources == null || d == null || d >= sources.length) return false;
    // 锚点取一个仍在列表内的行：被拖项的 GlobalKey 已随浮卡挂到 Overlay，
    // 那条链上没有滚动容器。
    BuildContext? anchorCtx;
    for (final PluginConfig s in sources) {
      if (s.id == sources[d].id) continue;
      final BuildContext? c = _dragItemKeys[s.id]?.currentContext;
      if (c != null && c.mounted) {
        anchorCtx = c;
        break;
      }
    }
    if (anchorCtx == null) return false;
    ScrollableState? s = Scrollable.maybeOf(anchorCtx);
    // 框架内置自动滚动可用时交给框架（避免双重滚动）。
    if (s != null &&
        (s.resolvedPhysics?.shouldAcceptUserOffset(s.position) ?? true)) {
      return false;
    }
    // 内层不可滚（NeverScrollable）：向外找第一个有可滚行程的容器。
    while (
        s != null && s.position.maxScrollExtent <= s.position.minScrollExtent) {
      s = Scrollable.maybeOf(s.context);
    }
    if (s == null) return false;
    final RenderBox box = s.context.findRenderObject()! as RenderBox;
    final Rect viewport = box.localToGlobal(Offset.zero) & box.size;
    const double edgeZone = 80;
    const double maxStep = 14;
    final double y = _pointerY;
    final double pixels = s.position.pixels;
    double? target;
    if (y < viewport.top + edgeZone && pixels > s.position.minScrollExtent) {
      final double t =
          ((viewport.top + edgeZone - y) / edgeZone).clamp(0.0, 1.0);
      target = pixels - maxStep * t;
    } else if (y > viewport.bottom - edgeZone &&
        pixels < s.position.maxScrollExtent) {
      final double t =
          ((y - (viewport.bottom - edgeZone)) / edgeZone).clamp(0.0, 1.0);
      target = pixels + maxStep * t;
    }
    if (target == null) return false;
    target = target.clamp(
      s.position.minScrollExtent,
      s.position.maxScrollExtent,
    );
    if ((target - pixels).abs() < 0.5) return false;
    s.position.jumpTo(target);
    return true;
  }

  // ═══════════════════════════════════════════════════════════════════════
  // Tab 4: 库（源库订阅 + 查看库内源 + 自定义导入）
  // ═══════════════════════════════════════════════════════════════════════

  /// 从 URL 推导默认名称（取 host，去掉 www.）。
  String _deriveNameFromUrl(String url) {
    final host = Uri.tryParse(url)?.host ?? url;
    return host.startsWith('www.') ? host.substring(4) : host;
  }

  /// 订阅一个新源库（按 url 去重），订阅后立即打开「查看源」让用户选择要导入的源。
  Future<void> _subscribeLibrary() async {
    final url = _libraryUrlController.text.trim();
    if (url.isEmpty) return;
    final name = _libraryNameController.text.trim().isNotEmpty
        ? _libraryNameController.text.trim()
        : _deriveNameFromUrl(url);
    final lib = SourceLibrary(
      id: url,
      name: name,
      url: url,
      addedAt: DateTime.now().millisecondsSinceEpoch,
    );
    setState(() => _librarySubscribing = true);
    try {
      await context.read<SourceLibrarySubscription>().add(lib);
      _libraryUrlController.clear();
      _libraryNameController.clear();
      if (!mounted) return;
      // 订阅成功后自动跳转到「查看源」页，方便用户立即选源导入。
      await Navigator.of(context).push(
        AppPageRoute<void>(
          builder: (_) => LibrarySourcesScreen(library: lib),
        ),
      );
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context).librarySubscribeFailed),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _librarySubscribing = false);
    }
  }

  /// 外链打开源库主页（如 GitHub 仓库）。失败时弹出可复制的 URL 对话框。
  Future<void> _openLibraryHomepage(String? url) async {
    if (url == null || url.isEmpty) return;
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.scheme.startsWith('http')) return;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AppAlertDialog(
          title: Text(uri.host),
          content: SelectableText(url),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(AppLocalizations.of(ctx).ok),
            ),
          ],
        ),
      );
    }
  }

  /// 取消订阅（非官方库）。
  Future<void> _unsubscribeLibrary(SourceLibrary lib) async {
    final l10n = AppLocalizations.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppAlertDialog(
        title: Text(l10n.unsubscribeLibrary),
        content: Text(l10n.unsubscribeLibraryConfirm(lib.name)),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.unsubscribeLibrary),
          ),
        ],
      ),
    );
    if (ok == true) {
      await context.read<SourceLibrarySubscription>().remove(lib.id);
    }
  }

  Widget _buildLibraryTab(AppLocalizations l10n, ColorScheme scheme) {
    final subs = context.watch<SourceLibrarySubscription>();
    final libs = subs.all();
    return ListView(
      // 文字列表：移动端避让玻璃底栏。
      padding: const EdgeInsets.all(AppTokens.spaceLg) + context.glassBarInset,
      children: <Widget>[
        // 已订阅源库列表
        Text(l10n.libraryBookmarks,
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: AppTokens.spaceSm),
        if (libs.isEmpty)
          AppCard(
            child: Padding(
              padding: const EdgeInsets.all(AppTokens.spaceMd),
              child: Text(
                l10n.libraryEmpty,
                style: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          )
        else
          ...libs.map((lib) => Padding(
                padding: const EdgeInsets.only(bottom: AppTokens.spaceSm),
                child: AppCard(
                  padding: const EdgeInsets.all(AppTokens.spaceMd),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(lib.name,
                                style: Theme.of(context).textTheme.titleSmall),
                          ),
                          if (lib.isOfficial)
                            Chip(
                              label: Text(l10n.official),
                              visualDensity: VisualDensity.compact,
                            ),
                        ],
                      ),
                      const SizedBox(height: AppTokens.spaceXxs),
                      Text(
                        lib.url,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: AppTokens.spaceSm),
                      Wrap(
                        spacing: AppTokens.spaceSm,
                        runSpacing: AppTokens.spaceXs,
                        children: <Widget>[
                          // 主要操作：查看源 → 进入自定义导入页（可勾选）
                          FilledButton.icon(
                            onPressed: () => Navigator.of(context).push(
                              AppPageRoute<void>(
                                builder: (_) =>
                                    LibrarySourcesScreen(library: lib),
                              ),
                            ),
                            icon: const Icon(Icons.list_alt_rounded, size: 18),
                            label: Text(l10n.viewLibrarySources),
                          ),
                          if (lib.homepage != null)
                            OutlinedButton.icon(
                              onPressed: () =>
                                  _openLibraryHomepage(lib.homepage),
                              icon: const Icon(Icons.open_in_new_rounded,
                                  size: 18),
                              label: Text(l10n.openHomepage),
                            ),
                          if (!lib.isOfficial)
                            OutlinedButton.icon(
                              onPressed: () => _unsubscribeLibrary(lib),
                              icon: const Icon(
                                Icons.bookmark_remove_rounded,
                                size: 18,
                              ),
                              label: Text(l10n.unsubscribeLibrary),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              )),
        const SizedBox(height: AppTokens.spaceLg),

        // 添加新源库订阅
        AppCard(
          child: Padding(
            padding: const EdgeInsets.all(AppTokens.spaceMd),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(l10n.addLibraryTitle,
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: AppTokens.spaceSm),
                TextField(
                  controller: _libraryNameController,
                  decoration: InputDecoration(
                    labelText: l10n.libraryNameHint,
                    hintText: l10n.libraryNameHint,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                    ),
                  ),
                ),
                const SizedBox(height: AppTokens.spaceSm),
                AppUrlInputBar(
                  controller: _libraryUrlController,
                  hintText: l10n.libraryUrlHint,
                  submitLabel: l10n.subscribeLibrary,
                  isLoading: _librarySubscribing,
                  onSubmit: (_) => _subscribeLibrary(),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════════
  // Tab 2: 网络导入
  // ═══════════════════════════════════════════════════════════════════════
  Widget _buildNetworkImportTab(AppLocalizations l10n, ColorScheme scheme) {
    return ListView(
      // 文字列表：移动端避让玻璃底栏。
      padding: const EdgeInsets.all(AppTokens.spaceLg) + context.glassBarInset,
      children: <Widget>[
        Text(
          l10n.networkImportHint,
          style: Theme.of(context)
              .textTheme
              .bodyMedium
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: AppTokens.spaceMd),

        TextField(
          controller: _urlController,
          decoration: InputDecoration(
            hintText: l10n.networkImportPasteHint,
            prefixIcon: const Icon(Icons.link_rounded),
            border: const OutlineInputBorder(),
            // √ 恒定不变（用户要求 2026-11-21）：加载态不再把 suffixIcon
            // 替换成转圈符号；加载提示由下方整块加载指示区承担，√ 仅在
            // 加载中置灰以防重复提交。
            suffixIcon: IconButton(
              icon: const Icon(Icons.check_rounded),
              onPressed: _networkLoading ? null : _fetchFromUrl,
            ),
          ),
          keyboardType: TextInputType.url,
          onSubmitted: (_) => _fetchFromUrl(),
        ),

        const SizedBox(height: AppTokens.spaceLg),
        Text(
          l10n.collectApiImportTitle,
          style: Theme.of(context)
              .textTheme
              .bodyMedium
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: AppTokens.spaceMd),
        TextField(
          controller: _collectApiUrlController,
          decoration: InputDecoration(
            hintText: l10n.collectApiUrlHint,
            prefixIcon: const Icon(Icons.cloud_upload_rounded),
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              icon: const Icon(Icons.arrow_forward_rounded),
              tooltip: l10n.collectApiImportTitle,
              onPressed: _openCollectApiImport,
            ),
          ),
          keyboardType: TextInputType.url,
          onSubmitted: (_) => _openCollectApiImport(),
        ),

        // 预览区域
        const SizedBox(height: AppTokens.spaceLg),
        if (_networkLoading)
          Center(
            child: Padding(
              padding: const EdgeInsets.all(AppTokens.spaceXl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const CircularProgressIndicator(),
                  const SizedBox(height: AppTokens.spaceMd),
                  Text(l10n.networkImportPasteHint),
                ],
              ),
            ),
          )
        else if (_networkError != null)
          Center(
            child: Padding(
              padding: const EdgeInsets.all(AppTokens.spaceXl),
              child: Text(
                _networkError!,
                style: TextStyle(color: scheme.error),
                textAlign: TextAlign.center,
              ),
            ),
          )
        else if (_networkPreview != null)
          _buildNetworkPreview(l10n, scheme)
        else
          Center(
            child: Padding(
              padding: const EdgeInsets.all(AppTokens.spaceXl),
              child: Text(
                l10n.networkImportPasteHint,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                textAlign: TextAlign.center,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildNetworkPreview(AppLocalizations l10n, ColorScheme scheme) {
    final config = _networkPreview!;
    final isValid = _validationErrors.isEmpty;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(config.name, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppTokens.spaceSm),
          if (isValid)
            Row(
              children: <Widget>[
                Icon(Icons.check_circle_rounded,
                    color: scheme.primary, size: 18),
                const SizedBox(width: AppTokens.spaceXs),
                Text(l10n.sourceImportValid),
              ],
            )
          else ...<Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.error_rounded, color: scheme.error, size: 18),
                const SizedBox(width: AppTokens.spaceXs),
                Text(l10n.sourceImportInvalid,
                    style: TextStyle(color: scheme.error)),
              ],
            ),
            ..._validationErrors.map(
              (e) => Padding(
                padding: EdgeInsets.only(left: AppTokens.spaceMd, top: 2),
                child: Text('• $e',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.error,
                        )),
              ),
            ),
          ],
          const SizedBox(height: AppTokens.spaceLg),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: isValid ? _saveNetworkSource : null,
              child: Text(l10n.save),
            ),
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════
  // Tab 3: 本地导入（文件/文件夹，扫描后推入独立预览页勾选）
  // ═══════════════════════════════════════════════════════════════════════
  Widget _buildLocalImportTab(AppLocalizations l10n, ColorScheme scheme) {
    // 默认模式：选择文件或文件夹
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppTokens.spaceXl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.description_rounded,
              size: 64,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
            ),
            const SizedBox(height: AppTokens.spaceLg),
            Text(
              l10n.localImportTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: AppTokens.spaceXs),
            Text(
              l10n.localImportFormats,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: AppTokens.spaceLg),

            // 导入方式：单文件 / 多文件 / 文件夹。
            // 窄屏兜底：两按钮 + 文案在部分手机（小屏/大字体）会横向溢出，
            // 改用 Wrap + Flexible 自动换行，不再固定 Row 单行（修复 130）。
            Wrap(
              alignment: WrapAlignment.center,
              spacing: AppTokens.spaceMd,
              runSpacing: AppTokens.spaceSm,
              children: <Widget>[
                FilledButton.icon(
                  onPressed: _pickLocalFile,
                  icon: const Icon(Icons.file_open_rounded, size: 18),
                  label: Text(l10n.selectFile),
                ),
                // 鸿蒙手机：目录选择接口不可用（已知缺陷 U2），隐藏文件夹导入
                // 入口，源 JSON 走「选择文件」逐个导入；鸿蒙 PC 已支持目录导入。
                if (!PlatformService.instance.isOHOSPhone)
                  OutlinedButton.icon(
                    onPressed: _pickLocalFolder,
                    icon: const Icon(Icons.folder_rounded, size: 18),
                    label: Text(l10n.selectFolder),
                  ),
              ],
            ),

            if (_pickedFileName != null) ...<Widget>[
              const SizedBox(height: AppTokens.spaceMd),
              Text(
                _pickedFileName!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.primary,
                    ),
              ),
            ],

            const SizedBox(height: AppTokens.spaceXl),
            Text(
              l10n.localImportHint,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  // ─────────────────────── 编辑/删除/迁移 ───────────────────────

  /// 编辑源：打开独立的全字段编辑页（JSON 编辑，可设置所有模块的所有字段）。
  Future<void> _showEditDialog(PluginConfig source) async {
    if (!mounted) return;
    await Navigator.of(context).push(
      AppPageRoute<void>(
        builder: (_) => SourceEditScreen(source: source),
      ),
    );
  }

  /// 删除源确认对话框。
  Future<void> _showDeleteConfirm(PluginConfig source) async {
    final l10n = AppLocalizations.of(context);
    final repo = context.read<SourceRepository>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppAlertDialog(
        title: Text(l10n.deleteConfirmTitle),
        content: Text(l10n.deleteConfirmContent(source.name)),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final ok = repo.removeSource(source.id);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(ok ? l10n.sourceDeleted : l10n.sourceDeleteFailed)),
      );
    }
  }

  /// 弃用源迁移提示对话框。
  Future<void> _showMigrateDialog(PluginConfig source) async {
    final l10n = AppLocalizations.of(context);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AppAlertDialog(
        title: Text(l10n.sourceMigrate),
        content: Text(source.migrationMessage ?? l10n.sourceDeprecatedHint),
        actions: <Widget>[
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n.ok),
          ),
        ],
      ),
    );
  }
}

/// 源管理页的一行（行级精确订阅）。
///
/// 行自己的启用 / 隐藏 / 发现状态、登录态徽章与检测结果都在这里 `select`：
/// 切一个源的开关只有这一行重建，整页与其余行不动。此前页面整库 `watch`，
/// 仓库任何一次通知都把挂载着的所有行重建一遍——上千源的库里切一次开关
/// 就是长长的一帧。状态未变时返回缓存的 widget 实例（元素短路），页面因
/// 别的原因重建时行的子树完全不参与。
class _SourceRow extends StatefulWidget {
  const _SourceRow({required this.source, required this.host});

  /// 页面构建时捕获的配置快照：名称 / 地址 / 分级等静态字段取自它；
  /// 会变的三个状态字段走 [SourceRepository.rowStateOf]。
  final PluginConfig source;

  /// 行内容的构造宿主（源管理页 State：回调与文案都落在它那里）。
  final _SourceRowHost host;

  @override
  State<_SourceRow> createState() => _SourceRowState();
}

class _SourceRowState extends State<_SourceRow> {
  Widget? _cached;
  Object? _sig;

  @override
  void didUpdateWidget(_SourceRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source)) {
      _cached = null;
      _sig = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final PluginConfig s = widget.source;
    final _RowState state =
        context.select<SourceRepository, _RowState?>(
              (SourceRepository repo) => repo.rowStateOf(s.id),
            ) ??
            (
              enabled: s.isEnabled,
              isHidden: s.isHidden,
              enabledExplore: s.enabledExplore,
            );
    final bool notLoggedIn = context.select<SourceAuthManager, bool>(
      (SourceAuthManager auth) =>
          s.comments?.supportsLogin == true && auth.isLoggedIn(s),
    );
    final SourceProbeResult? probe =
        context.select<SourceProbeStore, SourceProbeResult?>(
      (SourceProbeStore store) => store.resultFor(s.id),
    );
    final Object sig = (state, notLoggedIn, probe);
    if (sig == _sig && _cached != null) return _cached!;
    _cached = widget.host.buildSourceTile(
      context,
      s,
      state: state,
      showNotLoggedIn: notLoggedIn,
      probe: probe,
    );
    _sig = sig;
    return _cached!;
  }
}

/// 分组卡内的一行：行内容（[_SourceRow]，按源自行订阅状态）+ 断口圆角的
/// **行内门控订阅**。
///
/// 高配（断卡动效开）时逐帧监听 [dragGap]：未命中断口的行按
/// 「上/下承担圆角」签名返回缓存实例（元素短路，不重建子树），拖拽每帧
/// 只重建断口两侧的 ≤2 行；低配不订阅（卡片动也不动）。
class _GroupDragRow extends StatefulWidget {
  final int index;
  final int rowCount;

  /// 该行的源（页面构建时捕获的配置快照）。
  final PluginConfig source;
  final _SourceRowHost host;
  final bool lowSpec;

  /// true=末行不承担卡底圆角（「显示全部」行收口）。
  final bool capped;
  final ValueListenable<({int start, int gap})?> dragGap;

  const _GroupDragRow({
    required this.index,
    required this.rowCount,
    required this.source,
    required this.host,
    required this.lowSpec,
    required this.capped,
    required this.dragGap,
  });

  @override
  State<_GroupDragRow> createState() => _GroupDragRowState();
}

class _GroupDragRowState extends State<_GroupDragRow> {
  Widget? _cached;
  String _sig = '';

  @override
  void didUpdateWidget(_GroupDragRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 行内容 / 几何参数随卡重建而变：清缓存，确保下帧带新内容重建。
    if (oldWidget.index != widget.index ||
        oldWidget.rowCount != widget.rowCount ||
        oldWidget.capped != widget.capped ||
        !identical(oldWidget.source, widget.source)) {
      _cached = null;
      _sig = '';
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.lowSpec) {
      // 低配：无分段底色、无断口动效，静态平铺（底色由 SliverCardSlab 提供）。
      return _row(false, false);
    }
    return ValueListenableBuilder<({int start, int gap})?>(
      valueListenable: widget.dragGap,
      builder:
          (BuildContext context, ({int start, int gap})? drag, Widget? _) {
        // 镜像 SDK 平移规则求断口两侧行下标（同 [_buildReorderableList]）。
        final bool dragging = drag != null;
        final int dd = drag?.start ?? -1;
        final int gg = drag?.gap ?? -1;
        final int gapSlot = dragging ? (gg <= dd ? gg : gg - 1) : 0;
        final int aboveGapItem =
            !dragging ? -1 : (gg > dd + 1 ? gapSlot : gapSlot - 1);
        final int belowGapItem = !dragging
            ? -1
            : (gg < dd && gapSlot + 1 <= dd ? gapSlot : gapSlot + 1);
        return _row(widget.index == belowGapItem,
            (widget.index == widget.rowCount - 1 && !widget.capped) ||
                widget.index == aboveGapItem);
      },
    );
  }

  /// 行的几何（分隔线 / 拖拽下标 / 圆角）不变就复用同一实例：元素短路，
  /// 页面重建时本行子树（含 [_SourceRow]）完全不参与。
  Widget _row(bool topRadius, bool bottomRadius) {
    final String sig = '${widget.index}|$topRadius|$bottomRadius';
    if (sig == _sig && _cached != null) return _cached!;
    _sig = sig;
    return _cached = _buildRow(topRadius, bottomRadius);
  }

  Widget _buildRow(bool topRadius, bool bottomRadius) {
    final Widget content = Column(
      children: <Widget>[
        if (widget.index > 0)
          const Divider(
            height: 1,
            thickness: 1,
            indent: AppTokens.spaceLg,
            endIndent: AppTokens.spaceLg,
          ),
        // 长按整行启动拖动；开关/「更多」菜单等控件自身手势优先。
        ReorderableDelayedDragStartListener(
          index: widget.index,
          child: _SourceRow(source: widget.source, host: widget.host),
        ),
      ],
    );
    if (widget.lowSpec) return content;
    // 分段底色拼出组内连体卡；被拖项由框架隐藏为透明占位。
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.cardContainer(Theme.of(context).colorScheme),
        borderRadius: BorderRadius.vertical(
          top: topRadius
              ? const Radius.circular(AppTokens.radiusLg)
              : Radius.zero,
          bottom: bottomRadius
              ? const Radius.circular(AppTokens.radiusLg)
              : Radius.zero,
        ),
      ),
      child: content,
    );
  }
}
