import 'package:material_ui/material_ui.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/services/github_star_prompt.dart';
import '../../../core/settings/general_settings.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/app_log.dart';
import '../../../core/widgets/app_alert_dialog.dart';
import '../../../core/widgets/app_nav_bar.dart';
import '../../../core/widgets/app_animations.dart';
import '../../../core/widgets/app_backdrop.dart';
import '../../../core/widgets/two_pane_detail.dart';
import '../../manga/presentation/comic_home_screen.dart';
import '../../media/presentation/media_home_screen.dart';
import '../../novel/presentation/novel_home_screen.dart';
import '../../settings/presentation/settings_screen.dart';
import 'browse_page.dart';

/// 底部导航顺序：浏览 → 小说 → 媒体 → 漫画 → 设置，默认浏览为首页。
///
/// 桌面端（≥ [AppTokens.desktopBreakpoint]）为原版 [Row] + 侧栏 +
/// [IndexedStack] 布局；移动端使用 [Scaffold] 玻璃底导（`extendBody`
/// 内容延伸到栏后，滚动时从玻璃底栏后穿透）+ [IndexedStack]。
/// [IndexedStack] 保持所有 Tab 页面状态，避免切换时重建。
///
/// 主框架最底层铺一层 [AppBackdrop]：默认纯色底（跟随莫奈取色），也可切到
/// 流动氛围底或自定义背景图；除滚动穿过的内容外，无内容处透出这层底色 /
/// 色晕 / 背景图，模糊后仍有层次。
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _index = 0;

  /// 悬浮底栏的滚动显隐状态：向下滚动收起、向上滚动弹出。
  final NavBarAutoHideState _navAutoHide = NavBarAutoHideState();

  /// 悬浮底栏被关闭（或用贴底样式）时复位收起状态，
  /// 避免之后重新开启悬浮时底栏还停留在上一次的收起态。
  void _onSettingsChanged() {
    if (!GeneralSettingsStore.instance.floatingBottomNav &&
        _navAutoHide.expand() &&
        mounted) {
      setState(() {});
    }
  }

  /// 承接 Tab 页内的滚动通知，驱动悬浮底栏收起 / 弹出。
  ///
  /// 仅悬浮底栏参与；贴底通栏或宽屏侧栏时不改状态直接放过通知。
  bool _onScroll(ScrollNotification notification) {
    if (!GeneralSettingsStore.instance.floatingBottomNav) {
      // 悬浮底栏关闭（或刚被关闭）：若曾收起，复位展开。
      if (_navAutoHide.expand()) setState(() {});
      return false;
    }
    if (_navAutoHide.handleScroll(notification)) setState(() {});
    return false;
  }

  /// 所有 Tab 页面一次性构建，由 [IndexedStack] 保留状态。
  late final List<Widget> _pages = <Widget>[
    const BrowsePage(),
    const NovelHomeScreen(),
    const MediaHomeScreen(),
    const ComicHomeScreen(),
    const SettingsScreen(),
  ];

  @override
  void initState() {
    super.initState();
    GeneralSettingsStore.instance.addListener(_onSettingsChanged);
    // 启动界面设置：默认打开用户指定的首页 Tab（枚举顺序与底部导航一致）。
    _index = GeneralSettingsStore.instance.settings.launchTab.index;
    // 若通用设置尚未加载完成，加载后回写，避免默认值覆盖用户选择。
    if (!GeneralSettingsStore.instance.loaded) {
      GeneralSettingsStore.instance.load().then((s) {
        if (mounted) setState(() => _index = s.launchTab.index);
      });
    }
    // GitHub Star 提醒：开始累计前台使用时长，稍后在主页空闲时判定弹窗。
    GithubStarPrompt.instance.ensureTracking();
    _maybePromptStar();
  }

  @override
  void dispose() {
    GeneralSettingsStore.instance.removeListener(_onSettingsChanged);
    super.dispose();
  }

  /// Star 提醒判定：进主页稍候片刻（避开启动转场），仅在主页路由位于
  /// 栈顶（用户没在阅读/播放等深层页面）时弹，一次启动至多判定一次。
  Future<void> _maybePromptStar() async {
    await Future<void>.delayed(const Duration(seconds: 8));
    await GithubStarPrompt.instance.ensureTracking();
    if (!mounted) return;
    // 判定快照进日志：没弹时可在日志页直接看到差在哪一项。
    AppLog.instance.i('[Star提醒] ${GithubStarPrompt.instance.trace}');
    if (!GithubStarPrompt.instance.shouldPromptNow()) {
      AppLog.instance.i('[Star提醒] 未达档位，跳过本次');
      return;
    }
    if (ModalRoute.of(context)?.isCurrent != true) {
      AppLog.instance.i('[Star提醒] 主页不在栈顶（正处其他页面），跳过');
      return;
    }
    GithubStarPrompt.instance.recordPrompted();
    final AppLocalizations l10n = AppLocalizations.of(context);
    showDialog<void>(
      context: context,
      builder: (BuildContext ctx) => AppAlertDialog(
        title: Text(l10n.starPromptTitle),
        content: Text(l10n.starPromptBody),
        actions: <Widget>[
          TextButton(
            onPressed: () {
              GithubStarPrompt.instance.markNever();
              Navigator.pop(ctx);
            },
            child: Text(l10n.starPromptNever),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.starPromptLater),
          ),
          FilledButton.icon(
            onPressed: () {
              GithubStarPrompt.instance.markNever();
              Navigator.pop(ctx);
              _openRepository();
            },
            icon: const Icon(Icons.star_rounded, size: 18),
            label: Text(l10n.sponsorGoStar),
          ),
        ],
      ),
    );
  }

  /// 用系统外部应用打开项目仓库；失败时静默。
  Future<void> _openRepository() async {
    final Uri uri = Uri.parse(kNexhubRepositoryUrl);
    try {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    } on Object {
      // 打开失败不影响页面。
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    final double width = MediaQuery.sizeOf(context).width;
    final List<NavigationDestination> destinations = <NavigationDestination>[
      NavigationDestination(
          icon: const Icon(Icons.explore_rounded), label: l10n.navBrowse),
      NavigationDestination(
          icon: const Icon(Icons.menu_book_rounded), label: l10n.navNovel),
      NavigationDestination(
          icon: const Icon(Icons.movie_rounded), label: l10n.navMedia),
      NavigationDestination(
          icon: const Icon(Icons.auto_stories_rounded), label: l10n.navComic),
      NavigationDestination(
          icon: const Icon(Icons.settings_rounded), label: l10n.navSettings),
    ];

    // 桌面端：侧栏为毛玻璃质感——模糊栏后的氛围底色（不穿透内容），
    // 布局保持原版并排（不再叠加分隔线，玻璃栏边缘即分界）。
    // 宽屏（≥ twoPaneBreakpoint）：详情入口改为在右侧详情栏打开
    // （列表 | 详情 同屏），列表区随栏打开自动收窄；系统返回先关栏。
    // 承载逻辑集中在 [TwoPaneDetailHost]（作用域 + 收窄 + 返回关栏）。
    if (width >= AppTokens.desktopBreakpoint) {
      return AppBackdrop(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: TwoPaneDetailHost(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                AppNavBar(
                  selectedIndex: _index,
                  onDestinationSelected: (int i) {
                    replayEntrances();
                    setState(() => _index = i);
                  },
                  destinations: destinations,
                ),
                Expanded(
                  child: _AnimatedTabView(index: _index, children: _pages),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // 移动端：玻璃底导 + IndexedStack。extendBody 让内容延伸到底栏后面
    // （底栏高度经 MediaQuery 注入 body），滚动时封面等内容从玻璃底栏后
    // 穿过，模糊透视；收尾条目靠各列表的底部避让滚出遮挡区。
    return AppBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        extendBody: true,
        body: NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: _AnimatedTabView(index: _index, children: _pages),
        ),
        bottomNavigationBar: AppNavBar(
          selectedIndex: _index,
          // 悬浮底栏：向下滚收起、向上滚弹出；贴底通栏忽略该值。
          hidden: _navAutoHide.hidden,
          onDestinationSelected: (int i) {
            replayEntrances();
            _navAutoHide.expand();
            setState(() => _index = i);
          },
          destinations: destinations,
        ),
      ),
    );
  }
}

/// 底栏 / 侧栏 Tab 内容滑动切换视图。
///
/// 所有 Tab 页面常驻 [Stack]（保留状态）；切换时新页滑入、旧页滑出：
/// - 底部导航（窄屏 < [AppTokens.desktopBreakpoint]）：左右滑动；
/// - 侧边导航（宽屏 ≥ 断点）：上下滑动。
/// 仅渲染当前页 + 上一切换页（[Offstage] 隐藏中间页，优化绘制性能）。
class _AnimatedTabView extends StatefulWidget {
  const _AnimatedTabView({required this.index, required this.children});

  final int index;
  final List<Widget> children;

  @override
  State<_AnimatedTabView> createState() => _AnimatedTabViewState();
}

class _AnimatedTabViewState extends State<_AnimatedTabView> {
  int? _oldIndex;

  @override
  void didUpdateWidget(covariant _AnimatedTabView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index) {
      _oldIndex = oldWidget.index;
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isWide =
        MediaQuery.sizeOf(context).width >= AppTokens.desktopBreakpoint;
    return Stack(
      fit: StackFit.expand,
      children: List<Widget>.generate(widget.children.length, (int i) {
        final bool active = i == widget.index;
        final bool render = active || i == _oldIndex;
        final Offset hidden = isWide
            ? Offset(0, i < widget.index ? -1 : 1)
            : Offset(i < widget.index ? -1 : 1, 0);
        return Offstage(
          offstage: !render,
          child: IgnorePointer(
            ignoring: !active,
            child: AnimatedSlide(
              offset: active ? Offset.zero : hidden,
              duration: AppTokens.durSpring,
              curve: AppCurves.smooth,
              child: widget.children[i],
            ),
          ),
        );
      }),
    );
  }
}

/// 为 StatelessWidget 场景提供统一的占位提示，避免重复代码。
class HomeScreenStateHelper {
  HomeScreenStateHelper._();

  static void showNotImplemented(BuildContext context, String label) {
    final AppLocalizations l10n = AppLocalizations.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$label — ${l10n.loading}')),
    );
  }
}
