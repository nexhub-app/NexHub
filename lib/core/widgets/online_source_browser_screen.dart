/// 在线源浏览页 —— 在线 Tab 的入口。
///
/// 展示当前模块所有已配置的源列表（图标 + 名称 + 地址 + 状态），
/// 点击某个源后进入该源的分类/内容浏览页（[OnlineContentListScreen]）。
///
/// 书源（legado 格式）在此对齐 legado 发现页交互：点击源行就地展开，
/// 在源下方加载「选项栏」（分类 / 输入框 / 按钮 / 开关 / 下拉），
/// 点击分类直接进入对应分类列表；非书源维持原导航行为。
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';

import '../../../core/models/explore_kind.dart';
import '../../../core/models/plugin_config.dart';
import '../../../core/scraper/media_api_service.dart';
import '../../../core/utils/app_log.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/widgets/app_glass_bar.dart';
import '../../../core/widgets/app_narrow_content.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_search_field.dart';
import '../../../core/widgets/detail_action_utils.dart';
import '../../../core/widgets/explore_kinds_panel.dart';
import '../../../core/widgets/source_age_dot.dart';
import '../../../features/shuyuan/presentation/shuyuan_browser_screen.dart';
import '../../../core/services/config_loader.dart';
import '../../../core/services/source_repository.dart';
import '../../../core/services/source_group_store.dart';

class OnlineSourceBrowserScreen extends StatefulWidget {
  /// 当前模块过滤类型
  final SourceType sourceType;
  final IconData emptyIcon;

  /// 点击某个源时的回调（非书源 / 书源无 exploreUrl）
  final void Function(PluginConfig source) onSourceTap;

  /// 点击书源选项栏里的分类（未传时回退 [onSourceTap]）。
  final void Function(PluginConfig source, String categoryUrl, String title)?
      onCategoryTap;

  final VoidCallback? onAddSource;

  /// 列表顶部前置的媒体服务器入口行（每台服务器一个）。
  /// 未配置服务器时传空列表 / null → 完全隐藏（在线列表回到纯源列表）。
  /// 仅需要的模块传入（当前为影视模块）。
  final List<Widget>? mediaServerTiles;

  const OnlineSourceBrowserScreen({
    super.key,
    required this.sourceType,
    this.emptyIcon = Icons.language_rounded,
    required this.onSourceTap,
    this.onCategoryTap,
    this.onAddSource,
    this.mediaServerTiles,
  });

  @override
  State<OnlineSourceBrowserScreen> createState() =>
      _OnlineSourceBrowserScreenState();
}

class _OnlineSourceBrowserScreenState extends State<OnlineSourceBrowserScreen> {
  /// 当前展开的源 id（同时只展开一个，避免长列表被多个面板撑开）。
  String? _expandedId;

  /// 已解析的选项栏结果（按源缓存，折叠后不丢）。
  final Map<String, ExploreKindsResult> _kinds = <String, ExploreKindsResult>{};

  /// 正在加载选项栏的源 id。
  final Set<String> _loading = <String>{};

  /// 加载期间被合并的刷新请求（见 [_loadKinds]）。
  final Set<String> _reloadQueued = <String>{};

  /// 在线列表搜索（并入源列表滚动流、随列表滚走）：名称 / id / 站点地址
  /// 过滤，大小写不敏感；媒体服务器入口行不参与过滤。大库下快速定位要进的源。
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final repo = context.watch<SourceRepository>();
    final groupStore = context.watch<SourceGroupStore>();
    final sources = repo.byType(widget.sourceType);
    final tiles = widget.mediaServerTiles ?? const <Widget>[];

    // 在线列表搜索：名称 / id / 站点地址，大小写不敏感。仅过滤源行；
    // 媒体服务器入口行始终显示。搜索进行中且无匹配 → 列表末尾给提示行。
    final String q = _query.trim().toLowerCase();
    final List<PluginConfig> filtered = q.isEmpty
        ? sources
        : sources
            .where(
              (s) =>
                  s.name.toLowerCase().contains(q) ||
                  s.id.toLowerCase().contains(q) ||
                  s.site.baseUrl.toLowerCase().contains(q),
            )
            .toList(growable: false);
    final bool noMatch = q.isNotEmpty && filtered.isEmpty;

    // 搜索框单独抽成一个 sliver，两个分支共用同一父链位置：
    // 输入首字符会把下方内容从「分组卡」切成「拍平列表」，若搜索框跟着
    // 分支整体重建，TextField 的 element 被销毁 → 焦点丢失、键盘自动
    // 收起（用户侧表现：输入任何内容后输入法立刻隐藏）。父链类型一致
    // 时框架按位置复用 element，焦点与输入法连接都能保住。
    final Widget searchSliver = SliverPadding(
      padding: const EdgeInsets.fromLTRB(
        AppTokens.spaceMd,
        AppTokens.spaceXs,
        AppTokens.spaceMd,
        AppTokens.spaceXs,
      ),
      sliver: SliverToBoxAdapter(
        child: AppSearchField(
          controller: _searchController,
          hint: l10n.searchSourceHint,
          prefixIcon: const Icon(Icons.search_rounded, size: 20),
          onChanged: (String v) => setState(() => _query = v),
        ),
      ),
    );

    final Widget body;
    if (sources.isEmpty && tiles.isEmpty) {
      body = AppEmptyState(
        icon: widget.emptyIcon,
        message: l10n.emptySources,
        actionLabel: l10n.addSource,
        onAction: widget.onAddSource,
      );
    } else if (q.isEmpty) {
      // 分组视图（默认）：每组一张可折叠圆角卡（与源管理页同一套分组与
      // 折叠持久化），卡间 12px 分隔。卡按 sliver 拆段——卡头一个
      // SliverToBoxAdapter、行一个 SliverList.builder（行懒建，恢复大库
      // 虚拟化；此前整卡全量构建，上千源展开即冻结）；折叠/零源组只出卡头。
      final SourceType scope = widget.sourceType.mediaBucket;
      final List<
          ({String key, String name, List<PluginConfig> members})> sections =
          _onlineSections(l10n, groupStore, filtered, scope: scope);
      final List<Widget> slivers = <Widget>[
        // 搜索框并入同一条滚动流（不吸顶）：SliverToBoxAdapter 的子级
        // 常驻挂载、不随滚动销毁，输入状态不丢。
        searchSliver,
        // 媒体服务器入口行前置（每台服务器一个；未配置时不占位）。
        if (tiles.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              AppTokens.spaceMd,
              AppTokens.spaceXs,
              AppTokens.spaceMd,
              0,
            ),
            sliver: SliverList.builder(
              itemCount: tiles.length,
              itemBuilder: (context, i) => Padding(
                padding: const EdgeInsets.only(bottom: AppTokens.spaceSm),
                child: tiles[i],
              ),
            ),
          ),
      ];
      for (int gi = 0; gi < sections.length; gi++) {
        final section = sections[gi];
        final bool collapsed = groupStore.isCollapsed(section.key);
        final bool hasRows = !collapsed && section.members.isNotEmpty;
        // 卡头：折叠/零源组=完整圆角卡只含卡头；展开=段顶圆角+发丝分隔线。
        slivers.add(
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                AppTokens.spaceMd,
                gi == 0 ? AppTokens.spaceXs : 0,
                AppTokens.spaceMd,
                0,
              ),
              child: _buildOnlineGroupHeader(
                l10n,
                scheme,
                section,
                roundedBottom: collapsed || section.members.isEmpty,
                showDivider: hasRows,
              ),
            ),
          ),
        );
        if (hasRows) {
          final List<PluginConfig> members = section.members;
          slivers.add(
            SliverList.builder(
              itemCount: members.length,
              itemBuilder: (context, i) {
                final bool last = i == members.length - 1;
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppTokens.spaceMd,
                  ),
                  child: Material(
                    color: AppTheme.cardContainer(scheme),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.vertical(
                        bottom: last
                            ? const Radius.circular(AppTokens.radiusLg)
                            : Radius.zero,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: <Widget>[
                        if (i > 0)
                          const Divider(
                            height: 1,
                            thickness: 1,
                            indent: AppTokens.spaceLg,
                            endIndent: AppTokens.spaceLg,
                          ),
                        _sourceRowContent(
                            context, members[i], scheme, l10n),
                      ],
                    ),
                  ),
                );
              },
            ),
          );
        }
        // 卡间 12px 间隔；收尾留白与底栏避让量兜底。
        if (gi < sections.length - 1) {
          slivers.add(
            const SliverToBoxAdapter(child: SizedBox(height: AppTokens.spaceSm)),
          );
        }
      }
      slivers.add(
        SliverPadding(
          padding: const EdgeInsets.only(top: AppTokens.spaceMd) +
              context.glassBarInset,
          sliver: const SliverToBoxAdapter(child: SizedBox.shrink()),
        ),
      );
      // 与搜索中分支保持同一父链类型（ClipRRect > CustomScrollView），
      // 首字符切换分支时搜索框 element 原地复用，输入法不被断开。
      body = AppNarrowContent(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppTokens.radiusLg),
          child: CustomScrollView(slivers: slivers),
        ),
      );
    } else {
      // 搜索进行中：跨组拍平的单卡连体列表（原行为，禁用分组卡头）。
      final Widget list = CustomScrollView(
        slivers: <Widget>[
          searchSliver,
          SliverPadding(
            // 行首图标可点：移动端避让玻璃底栏。
            padding:
                const EdgeInsets.all(AppTokens.spaceMd) + context.glassBarInset,
            sliver: SliverList.builder(
              itemCount: tiles.length + filtered.length + (noMatch ? 1 : 0),
              itemBuilder: (context, i) {
                // 媒体服务器入口行前置（每台服务器一个；未配置时不占位）。
                if (i < tiles.length) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: AppTokens.spaceSm),
                    child: tiles[i],
                  );
                }
                final int idx = i - tiles.length;
                if (idx >= filtered.length) {
                  return Padding(
                    padding: const EdgeInsets.only(top: AppTokens.spaceLg),
                    child: Center(
                      child: Text(
                        l10n.noResults,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                      ),
                    ),
                  );
                }
                final source = filtered[idx];
                // 每行一段与面板同色的底色（常驻面板提供整体圆角，行段在此
                // 之上无缝相融），行间发丝分隔线。
                final bool first = idx == 0;
                final bool last = idx == filtered.length - 1;
                return Material(
                  color: AppTheme.cardContainer(scheme),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.vertical(
                      top: first
                          ? const Radius.circular(AppTokens.radiusLg)
                          : Radius.zero,
                      bottom: last
                          ? const Radius.circular(AppTokens.radiusLg)
                          : Radius.zero,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: <Widget>[
                      if (!first)
                        const Divider(
                          height: 1,
                          thickness: 1,
                          indent: AppTokens.spaceLg,
                          endIndent: AppTokens.spaceLg,
                        ),
                      _sourceRowContent(context, source, scheme, l10n),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      );
      // 视口圆角裁剪：滚动中屏幕边缘始终圆滑；卡底只由源行分段自绘——
      // 有源的地方铺色、没有的地方不铺（短列表贴合内容高度）。
      // 媒体服务器入口卡独立于源卡之外，不并入连体卡。
      body = AppNarrowContent(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppTokens.radiusLg),
          child: list,
        ),
      );
    }

    // 搜索框已并入列表滚动流（见上方 CustomScrollView 首个滑块，不再
    // 吸顶）；无源也无媒体服务器入口时无可搜，随空态省略。
    return body;
  }

  /// 在线列表分组切段：分组按 [scope] 模块取定义，只显示当前视图有成员
  /// 的组；未分组段殿后（key = [SourceGroupStore.ungroupedIdFor]）。
  /// 折叠状态与源管理页共用。
  List<({String key, String name, List<PluginConfig> members})>
      _onlineSections(
    AppLocalizations l10n,
    SourceGroupStore store,
    List<PluginConfig> filtered, {
    required SourceType scope,
  }) {
    final Map<String, List<PluginConfig>> byGroup =
        <String, List<PluginConfig>>{};
    for (final PluginConfig s in filtered) {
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
      }
    }
    // 指向已不存在分组的源按未分组兜底（同源管理页 [_groupSections]）。
    final Set<String> knownGroupIds =
        store.groupsFor(scope).map((g) => g.id).toSet();
    final List<PluginConfig> ungrouped = filtered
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

  /// 分组卡的卡头段：组名 + 计数 + 折叠箭头，点击折叠并持久化。
  /// [roundedBottom]（折叠/零源组）=完整圆角卡只含卡头；展开=段顶圆角。
  /// [showDivider] 展开且有行时卡头下的发丝分隔线。
  Widget _buildOnlineGroupHeader(
    AppLocalizations l10n,
    ColorScheme scheme,
    ({String key, String name, List<PluginConfig> members}) section, {
    required bool roundedBottom,
    required bool showDivider,
  }) {
    final SourceGroupStore store = context.read<SourceGroupStore>();
    final bool collapsed = store.isCollapsed(section.key);
    final ThemeData theme = Theme.of(context);
    final Widget header = InkWell(
      onTap: () => store.setCollapsed(section.key, !collapsed),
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
                style: theme.textTheme.titleSmall?.copyWith(
                  color: scheme.primary,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: AppTokens.spaceSm),
            Text(
              l10n.sourceGroupCount(section.members.length),
              style: theme.textTheme.labelMedium?.copyWith(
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
    return Material(
      color: AppTheme.cardContainer(scheme),
      shape: RoundedRectangleBorder(
        borderRadius: roundedBottom
            ? BorderRadius.circular(AppTokens.radiusLg)
            : const BorderRadius.vertical(
                top: Radius.circular(AppTokens.radiusLg),
              ),
      ),
      clipBehavior: Clip.antiAlias,
      child: showDivider
          ? Column(
              children: <Widget>[
                header,
                const Divider(
                  height: 1,
                  thickness: 1,
                  indent: AppTokens.spaceLg,
                  endIndent: AppTokens.spaceLg,
                ),
              ],
            )
          : header,
    );
  }

  /// 源行内容（无自带卡底，底色由外层 Material 提供）：拍平搜索行与
  /// 分组卡行共用。书源带 exploreUrl 时就地展开选项栏（单开，见
  /// [_openSource]）。
  Widget _sourceRowContent(
    BuildContext context,
    PluginConfig source,
    ColorScheme scheme,
    AppLocalizations l10n,
  ) {
    final bool expandable = _hasExplore(source);
    final bool expanded = expandable && _expandedId == source.id;
    final Widget? statusChip = _buildStatusChip(source, scheme, l10n);
    return Column(
      children: <Widget>[
        ListTile(
          onTap: () => _openSource(context, source),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: AppTokens.spaceLg,
            vertical: AppTokens.spaceXs,
          ),
          leading: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color:
                  _sourceColor(source.type, scheme).withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(AppTokens.radiusSm),
            ),
            child: Icon(
              _sourceIcon(source.type),
              color: _sourceColor(source.type, scheme),
              size: 22,
            ),
          ),
          title: Row(
            children: <Widget>[
              _buildAgeDot(source, l10n),
              const SizedBox(width: AppTokens.spaceSm),
              Expanded(
                child: Text(
                  source.name,
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
          subtitle: statusChip == null
              ? null
              : Padding(
                  padding:
                      const EdgeInsets.only(top: AppTokens.spaceXs),
                  child: statusChip,
                ),
          trailing: IconButton(
            icon: const Icon(Icons.open_in_new_rounded),
            tooltip: l10n.openSourceWebsite,
            // 打开的是源当前基址（激活镜像），而非声明主域。
            onPressed: () => openInAppBrowser(
                context, ConfigLoader.instance.getActiveMirror(source),
                source: source),
          ),
        ),
        if (expanded)
          ExploreKindsPanel(
            result: _kinds[source.id],
            loading: _loading.contains(source.id),
            onRefresh: () => _loadKinds(source, refresh: true),
            onOpenUrl: (kind) => _openKindUrl(source, kind),
            onValueChanged: (kind, value) =>
                _setKindValue(source, kind, value),
            onRunAction: (kind) => _runKindAction(source, kind),
          ),
      ],
    );
  }

  /// 书源是否声明了 exploreUrl（有发现页选项栏可展开）。
  bool _hasExplore(PluginConfig source) {
    final xiaoshuo = source.selectors?['xiaoshuo'];
    if (xiaoshuo is! Map) return false;
    final v = xiaoshuo['exploreUrl'];
    return v is String && v.trim().isNotEmpty;
  }

  void _openSource(BuildContext context, PluginConfig source) {
    if (!_hasExplore(source)) {
      widget.onSourceTap(source);
      return;
    }
    if (_expandedId == source.id) {
      setState(() => _expandedId = null);
      return;
    }
    setState(() => _expandedId = source.id);
    if (_kinds[source.id] == null && !_loading.contains(source.id)) {
      unawaited(_loadKinds(source));
    }
  }

  Future<void> _loadKinds(PluginConfig source, {bool refresh = false}) async {
    if (_loading.contains(source.id)) {
      // 加载期间到达的刷新请求不能丢：置位后由本次加载结束时补跑，
      // 否则「选择后紧接着再改」的第二次刷新被静默丢弃，界面停在旧值。
      if (refresh) _reloadQueued.add(source.id);
      return;
    }
    final service = context.read<MediaApiService>();
    // 发现页选项栏的**实际入口**：之前只在 OnlineContentListScreen 加了日志，
    // 而在线 tab 点开源走的是这里（先展开选项栏），所以真机上一行日志都没有。
    AppLog.instance.i('[发现页] 展开源选项栏 源=${source.name}(${source.id}) '
        'refresh=$refresh');
    setState(() {
      _loading.add(source.id);
      if (refresh) _kinds.remove(source.id);
    });
    try {
      final result =
          await service.resolveExploreKinds(source, refresh: refresh);
      AppLog.instance.i('[发现页] 选项栏结果 源=${source.name}(${source.id}) '
          '条目=${result.items.length} 错误=${result.error ?? '无'}');
      if (!mounted) return;
      setState(() => _kinds[source.id] = result);
    } on Object catch (e, st) {
      AppLog.instance.eWithStack(
          '[发现页] 选项栏加载异常 源=${source.name}(${source.id})', e, st);
      rethrow;
    } finally {
      if (mounted) {
        setState(() => _loading.remove(source.id));
        if (_reloadQueued.remove(source.id)) {
          unawaited(_loadKinds(source, refresh: true));
        }
      }
    }
  }

  void _openKindUrl(PluginConfig source, ExploreKind kind) {
    // 源把整个发现页声明成 `<useweb>` HTML（如书城导航布局）：url 字段
    // 承载完整 HTML，交源页面浏览器渲染，而不是当普通 URL 打开。
    if (kind.recognizedType == ExploreKindType.webview) {
      final html = kind.url ?? '';
      if (html.isEmpty) return;
      unawaited(ShuyuanBrowserScreen.openUsewebPage(
        context,
        source: source,
        html: html,
        title: kind.title,
      ));
      return;
    }
    final url = kind.url;
    if (url == null || url.isEmpty) return;
    final title = kind.title.isNotEmpty ? kind.title : url;
    final handler = widget.onCategoryTap;
    if (handler != null) {
      handler(source, url, title);
    } else {
      widget.onSourceTap(source);
    }
  }

  /// 选项值（text/toggle/select）落盘并同步本地快照，立即回显。
  Future<void> _setKindValue(
      PluginConfig source, ExploreKind kind, String value) async {
    final current = _kinds[source.id];
    if (current != null) {
      _kinds[source.id] = ExploreKindsResult(
        items: <ExploreKindItem>[
          for (final it in current.items)
            if (identical(it.kind, kind) || it.kind.title == kind.title)
              ExploreKindItem(
                kind: it.kind,
                displayName: it.displayName,
                value: value,
              )
            else
              it,
        ],
        infoMap: current.infoMap,
      );
      setState(() {});
    }
    // 必须等落盘完成再执行 action：脚本读的是持久化的 infoMap。
    await context
        .read<MediaApiService>()
        .setExploreKindValue(source, kind.title, value);
  }

  Future<void> _runKindAction(PluginConfig source, ExploreKind kind) async {
    final service = context.read<MediaApiService>();
    AppLog.instance.i('[发现页] 执行选项动作 源=${source.name}(${source.id}) '
        '标题=${kind.title} action=${kind.action ?? '-'}');
    final ExploreKindActionResult result;
    try {
      result = await service.executeExploreKindAction(source, kind);
    } catch (e, st) {
      // 对齐 legado evalButtonClick：action 脚本异常只记日志、不向界面抛出；
      // 这里静默返回，后续改选/展开等操作不受影响。**但日志必须留**——此前
      // catch (_) 把异常吞得一点痕迹都没有，报错完全无从定位。
      AppLog.instance.eWithStack(
          '[发现页] 选项动作失败 源=${source.name}(${source.id}) '
          '标题=${kind.title}', e, st);
      return;
    }
    if (!mounted) return;
    for (final open in result.openRequests) {
      if (open.url.isEmpty) continue;
      openInAppBrowser(context, open.url, source: source);
      if (!mounted) return;
    }
    if (result.copiedTexts.isNotEmpty) {
      // 按调用顺序提交全部复制（legado 逐次写剪贴板，审计 X18）。
      for (final text in result.copiedTexts) {
        await Clipboard.setData(ClipboardData(text: text));
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context).shareCopied)),
      );
    }
    if (result.refreshKinds) {
      await _loadKinds(source, refresh: true);
    }
  }

  /// 仅失效源显示徽章；健康源不再占位（状态由名称前的分级色点表达）。
  Widget? _buildStatusChip(
      PluginConfig source, ColorScheme scheme, AppLocalizations l10n) {
    if (!source.isEnabled || source.isDeprecated) {
      return Chip(
        label: Text(l10n.deprecated,
            style: TextStyle(fontSize: 11, color: scheme.error)),
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: EdgeInsets.zero,
      );
    }
    return null;
  }

  /// 年龄分级色点（替代原分级徽章）：general=中性灰 / teen=琥珀 / mature=红。
  Widget _buildAgeDot(PluginConfig source, AppLocalizations l10n) {
    final String label = switch (source.ageRating) {
      SourceAgeRating.general => l10n.ageRatingGeneral,
      SourceAgeRating.teen => l10n.ageRatingTeen,
      SourceAgeRating.mature => l10n.ageRatingMature,
    };
    return SourceAgeDot(rating: source.ageRating, label: label);
  }

  static Color _sourceColor(SourceType type, ColorScheme scheme) {
    if (type == SourceType.novelSource) return scheme.primary;
    if (type.isMediaFamily) return scheme.tertiary;
    return scheme.secondary; // mangaSource
  }

  static IconData _sourceIcon(SourceType type) {
    if (type == SourceType.novelSource) return Icons.menu_book_rounded;
    if (type == SourceType.videoSource) return Icons.movie_rounded;
    if (type == SourceType.audioSource) return Icons.headphones_rounded;
    if (type == SourceType.animeSource) return Icons.movie_rounded;
    return Icons.auto_stories_rounded; // mangaSource
  }
}
