/// GitHub Star 温和提醒（「使用一段时间后」在主页弹一次）。
///
/// 口径：
/// - 只累计「应用前台可见」的时长：[WidgetsBindingObserver] 在 resumed 起表、
///   离开前台结算入账；阅读器/播放器内的前台时长照常计入；
/// - 提醒档位逐次抬升：第 n 次提醒要求累计使用 ≥ `_stepMs` × n
///   （默认 1 小时 / 2 小时 / 3 小时各提醒一次），避免连弹骚扰；
/// - 点过「去点 Star」或「不再提醒」后永久静默；「下次再说」只关本次，
///   攒够下一档时长才再问；
/// - 老用户迁移：本功能上线前的存量安装没有时长累计，光靠上线后新攒
///   时长要再等满 1 小时才弹。启动时用「已有阅读/观看历史」（[noteVeteranData]）
///   识别存量安装，一次性把累计时长授到第 1 档——更新后首次进主页空闲即弹；
/// - 状态存 SharedPreferences，跨冷启动累计。
library;

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 项目仓库地址（Star 提醒与关于页共用）。
const String kNexhubRepositoryUrl = 'https://github.com/nexhub-app/nexhub';

/// 累计使用时长统计与提醒判定（全局单例 [instance]）。
class GithubStarPrompt with WidgetsBindingObserver {
  GithubStarPrompt._();

  static final GithubStarPrompt instance = GithubStarPrompt._();

  /// 每档提醒所需的累计前台使用时长（1 小时）。
  static const int _stepMs = 60 * 60 * 1000;

  /// 最多提醒次数，超过后不再打扰。
  static const int _maxPrompts = 3;

  static const String _kUsageMs = 'star_prompt_usage_ms';
  static const String _kCount = 'star_prompt_count';
  static const String _kNever = 'star_prompt_never';

  int _usageMs = 0;
  int _count = 0;
  bool _never = false;
  bool _loaded = false;
  bool _tracking = false;
  bool _veteranChecked = false;
  bool _veteranHasData = false;
  DateTime? _resumedAt;

  /// 启动时喂入「存量老用户」凭证（是否有任何阅读/观看历史）。
  ///
  /// 在 [ensureTracking] 首次执行前调用（splash 初始化历史管理器后）。
  void noteVeteranData(bool hasHistory) {
    _veteranHasData = hasHistory;
  }

  /// 读取持久化状态并注册生命周期监听（幂等，主页挂载时调用）。
  Future<void> ensureTracking() async {
    if (!_loaded) {
      final SharedPreferences p = await SharedPreferences.getInstance();
      _usageMs = p.getInt(_kUsageMs) ?? 0;
      _count = p.getInt(_kCount) ?? 0;
      _never = p.getBool(_kNever) ?? false;
      _loaded = true;
      _seedVeteranCredit(p);
    }
    if (_tracking) return;
    _tracking = true;
    WidgetsBinding.instance.addObserver(this);
    // 注册时应用正处前台，起表。
    _resumedAt = DateTime.now();
  }

  /// 老用户一次性授档：有历史记录（上线前就在用）且尚未弹过、尚未攒满
  /// 第 1 档时，把累计时长直接授到第 1 档并落盘。条件天然幂等，无需
  /// 额外的「已迁移」标记——授过档后 `_usageMs >= _stepMs` 即不再命中。
  Future<void> _seedVeteranCredit(SharedPreferences p) async {
    if (_veteranChecked) return;
    _veteranChecked = true;
    if (!_veteranHasData || _never || _count > 0 || _usageMs >= _stepMs) {
      return;
    }
    _usageMs = _stepMs;
    await p.setInt(_kUsageMs, _usageMs);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _resumedAt = DateTime.now();
      return;
    }
    _settleForegroundTime();
  }

  /// 把当前前台时段入账并落盘（重复的离前台事件自然空转）。
  Future<void> _settleForegroundTime() async {
    final DateTime? since = _resumedAt;
    if (since == null) return;
    _resumedAt = null;
    _usageMs += DateTime.now().difference(since).inMilliseconds;
    final SharedPreferences p = await SharedPreferences.getInstance();
    await p.setInt(_kUsageMs, _usageMs);
  }

  /// 当前是否满足弹窗条件（主页空闲时调用）。
  bool shouldPromptNow() {
    return _loaded &&
        !_never &&
        _count < _maxPrompts &&
        _usageMs >= _stepMs * (_count + 1);
  }

  /// 判定依据快照（日志诊断用）：累计分钟 / 已弹次数 / 是否永久静默。
  String get trace => '累计${_usageMs ~/ 60000}分钟 · 已弹$_count次'
      ' · 静默=$_never · 老用户凭证=$_veteranHasData';

  /// 记一次已弹（抬升下一档阈值）。
  Future<void> recordPrompted() async {
    _count += 1;
    final SharedPreferences p = await SharedPreferences.getInstance();
    await p.setInt(_kCount, _count);
  }

  /// 永久静默（点了 Star 或「不再提醒」）。
  Future<void> markNever() async {
    _never = true;
    final SharedPreferences p = await SharedPreferences.getInstance();
    await p.setBool(_kNever, true);
  }
}
