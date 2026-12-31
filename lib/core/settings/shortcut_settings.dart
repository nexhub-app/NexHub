/// 全局快捷键配置：动作定义、按键组合模型、持久化与冲突检测。
///
/// 覆盖视频播放器 / 漫画阅读器 / 小说阅读器三处（按 [ShortcutScope] 隔离，
/// 同一个组合可以在不同页面复用）。持久化到 SharedPreferences
/// （key: `shortcut_settings_v1`），仅存用户改过的动作（覆盖项），
/// 缺省走 [ShortcutAction.defaultCombos]，后续新增动作自动带默认键位。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../comic/models/reader_preferences.dart'
    show PrefsBackend, SharedPrefsBackend;
import '../platform/platform_service.dart';

/// 快捷键作用域：不同页面各自一套键位，互不冲突。
enum ShortcutScope {
  /// 视频播放器。
  player,

  /// 漫画阅读器。
  comic,

  /// 小说阅读器。
  novel,
}

/// 可自定义的快捷键动作。
///
/// [id] 是持久化用的稳定字符串（勿改，改了老用户的覆盖会失效）；
/// [defaultCombos] 是出厂键位（可多个，作为别名；用户改键后只保留新键）。
enum ShortcutAction {
  // ── 视频播放器 ──
  playerPlayPause(
    ShortcutScope.player,
    'player.playPause',
    <KeyCombo>[KeyCombo(LogicalKeyboardKey.space)],
  ),
  playerSeekBackward(
    ShortcutScope.player,
    'player.seekBackward',
    <KeyCombo>[KeyCombo(LogicalKeyboardKey.arrowLeft)],
  ),
  playerSeekForward(
    ShortcutScope.player,
    'player.seekForward',
    <KeyCombo>[KeyCombo(LogicalKeyboardKey.arrowRight)],
  ),
  playerFrameBackward(
    ShortcutScope.player,
    'player.frameBackward',
    <KeyCombo>[KeyCombo(LogicalKeyboardKey.comma)],
  ),
  playerFrameForward(
    ShortcutScope.player,
    'player.frameForward',
    <KeyCombo>[KeyCombo(LogicalKeyboardKey.period)],
  ),
  playerToggleFullscreen(
    ShortcutScope.player,
    'player.toggleFullscreen',
    <KeyCombo>[KeyCombo(LogicalKeyboardKey.keyF)],
  ),
  playerToggleMute(
    ShortcutScope.player,
    'player.toggleMute',
    <KeyCombo>[KeyCombo(LogicalKeyboardKey.keyM)],
  ),

  // ── 漫画阅读器 ──
  comicPrevPage(
    ShortcutScope.comic,
    'comic.prevPage',
    <KeyCombo>[
      KeyCombo(LogicalKeyboardKey.arrowUp),
      KeyCombo(LogicalKeyboardKey.keyW),
      KeyCombo(LogicalKeyboardKey.numpad8),
      KeyCombo(LogicalKeyboardKey.pageUp),
    ],
  ),
  comicNextPage(
    ShortcutScope.comic,
    'comic.nextPage',
    <KeyCombo>[
      KeyCombo(LogicalKeyboardKey.arrowDown),
      KeyCombo(LogicalKeyboardKey.keyS),
      KeyCombo(LogicalKeyboardKey.numpad2),
      KeyCombo(LogicalKeyboardKey.pageDown),
    ],
  ),
  comicPrevPageHorizontal(
    ShortcutScope.comic,
    'comic.prevPageHorizontal',
    <KeyCombo>[
      KeyCombo(LogicalKeyboardKey.arrowLeft),
      KeyCombo(LogicalKeyboardKey.keyA),
      KeyCombo(LogicalKeyboardKey.numpad4),
    ],
  ),
  comicNextPageHorizontal(
    ShortcutScope.comic,
    'comic.nextPageHorizontal',
    <KeyCombo>[
      KeyCombo(LogicalKeyboardKey.arrowRight),
      KeyCombo(LogicalKeyboardKey.keyD),
      KeyCombo(LogicalKeyboardKey.numpad6),
    ],
  ),
  comicPrevChapter(
    ShortcutScope.comic,
    'comic.prevChapter',
    <KeyCombo>[
      KeyCombo(LogicalKeyboardKey.keyP),
      KeyCombo(LogicalKeyboardKey.arrowUp, ctrl: true),
      KeyCombo(LogicalKeyboardKey.arrowLeft, ctrl: true),
    ],
  ),
  comicNextChapter(
    ShortcutScope.comic,
    'comic.nextChapter',
    <KeyCombo>[
      KeyCombo(LogicalKeyboardKey.keyN),
      KeyCombo(LogicalKeyboardKey.arrowDown, ctrl: true),
      KeyCombo(LogicalKeyboardKey.arrowRight, ctrl: true),
    ],
  ),
  comicZoomIn(
    ShortcutScope.comic,
    'comic.zoomIn',
    <KeyCombo>[
      KeyCombo(LogicalKeyboardKey.equal),
      KeyCombo(LogicalKeyboardKey.numpadAdd),
    ],
  ),
  comicZoomOut(
    ShortcutScope.comic,
    'comic.zoomOut',
    <KeyCombo>[
      KeyCombo(LogicalKeyboardKey.minus),
      KeyCombo(LogicalKeyboardKey.numpadSubtract),
    ],
  ),
  comicToggleFullscreen(
    ShortcutScope.comic,
    'comic.toggleFullscreen',
    <KeyCombo>[KeyCombo(LogicalKeyboardKey.f11)],
  ),
  comicToggleUi(
    ShortcutScope.comic,
    'comic.toggleUi',
    <KeyCombo>[KeyCombo(LogicalKeyboardKey.space)],
  ),

  // ── 小说阅读器 ──
  novelPrevPage(
    ShortcutScope.novel,
    'novel.prevPage',
    <KeyCombo>[
      KeyCombo(LogicalKeyboardKey.arrowLeft),
      KeyCombo(LogicalKeyboardKey.pageUp),
    ],
  ),
  novelNextPage(
    ShortcutScope.novel,
    'novel.nextPage',
    <KeyCombo>[
      KeyCombo(LogicalKeyboardKey.arrowRight),
      KeyCombo(LogicalKeyboardKey.pageDown),
    ],
  ),
  novelPrevChapter(
    ShortcutScope.novel,
    'novel.prevChapter',
    <KeyCombo>[KeyCombo(LogicalKeyboardKey.keyP)],
  ),
  novelNextChapter(
    ShortcutScope.novel,
    'novel.nextChapter',
    <KeyCombo>[KeyCombo(LogicalKeyboardKey.keyN)],
  ),
  novelToggleUi(
    ShortcutScope.novel,
    'novel.toggleUi',
    <KeyCombo>[KeyCombo(LogicalKeyboardKey.space)],
  );

  const ShortcutAction(this.scope, this.id, this.defaultCombos);

  /// 所属页面。
  final ShortcutScope scope;

  /// 持久化用的稳定标识。
  final String id;

  /// 出厂默认键位。
  final List<KeyCombo> defaultCombos;

  /// 按稳定标识找回动作；未知（旧版本残留 / 脏数据）返回 null。
  static ShortcutAction? byId(String id) {
    for (final ShortcutAction action in ShortcutAction.values) {
      if (action.id == id) return action;
    }
    return null;
  }
}

/// 一个按键组合：主键 + 四个修饰键（精确匹配，多按/少按修饰键都不触发）。
@immutable
class KeyCombo {
  const KeyCombo(
    this.key, {
    this.ctrl = false,
    this.alt = false,
    this.shift = false,
    this.meta = false,
  });

  /// 主键。
  final LogicalKeyboardKey key;

  /// Ctrl（macOS 上也是 Control 键）。
  final bool ctrl;

  /// Alt / Option。
  final bool alt;

  /// Shift。
  final bool shift;

  /// Win / Command。
  final bool meta;

  /// 是否匹配当前键盘状态。
  bool matches(
    LogicalKeyboardKey pressedKey, {
    required bool ctrl,
    required bool alt,
    required bool shift,
    required bool meta,
  }) {
    return key == pressedKey &&
        this.ctrl == ctrl &&
        this.alt == alt &&
        this.shift == shift &&
        this.meta == meta;
  }

  /// 是否匹配本次按键事件（修饰键状态取自 [HardwareKeyboard]）。
  bool matchesEvent(KeyEvent event) {
    final HardwareKeyboard kb = HardwareKeyboard.instance;
    return matches(
      event.logicalKey,
      ctrl: kb.isControlPressed,
      alt: kb.isAltPressed,
      shift: kb.isShiftPressed,
      meta: kb.isMetaPressed,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'keyId': key.keyId,
        'ctrl': ctrl,
        'alt': alt,
        'shift': shift,
        'meta': meta,
      };

  /// 反序列化；字段缺失或主键不可识别返回 null。
  static KeyCombo? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? rawId = raw['keyId'];
    if (rawId is! int) return null;
    final LogicalKeyboardKey? key = LogicalKeyboardKey.findKeyByKeyId(rawId);
    if (key == null) return null;
    return KeyCombo(
      key,
      ctrl: raw['ctrl'] == true,
      alt: raw['alt'] == true,
      shift: raw['shift'] == true,
      meta: raw['meta'] == true,
    );
  }

  /// 界面展示文本，例如 `Ctrl + Shift + K`、`↑`、`Space`。
  String get label {
    final List<String> parts = <String>[];
    if (ctrl) parts.add('Ctrl');
    if (alt) parts.add('Alt');
    if (shift) parts.add('Shift');
    if (meta) parts.add(PlatformService.instance.isMacOS ? 'Cmd' : 'Win');
    parts.add(shortcutKeyLabel(key));
    return parts.join(' + ');
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is KeyCombo &&
            other.key == key &&
            other.ctrl == ctrl &&
            other.alt == alt &&
            other.shift == shift &&
            other.meta == meta;
  }

  @override
  int get hashCode => Object.hash(key, ctrl, alt, shift, meta);

  @override
  String toString() => 'KeyCombo($label)';
}

/// 是否为单独的修饰键（录制时忽略，不应当作主键绑定）。
bool isModifierOnlyKey(LogicalKeyboardKey key) {
  return key == LogicalKeyboardKey.shiftLeft ||
      key == LogicalKeyboardKey.shiftRight ||
      key == LogicalKeyboardKey.controlLeft ||
      key == LogicalKeyboardKey.controlRight ||
      key == LogicalKeyboardKey.altLeft ||
      key == LogicalKeyboardKey.altRight ||
      key == LogicalKeyboardKey.metaLeft ||
      key == LogicalKeyboardKey.metaRight ||
      key == LogicalKeyboardKey.capsLock ||
      key == LogicalKeyboardKey.numLock ||
      key == LogicalKeyboardKey.scrollLock ||
      key == LogicalKeyboardKey.fn ||
      key == LogicalKeyboardKey.fnLock;
}

/// 主键在界面上的短标签。
String shortcutKeyLabel(LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.space) return 'Space';
  if (key == LogicalKeyboardKey.arrowUp) return '↑';
  if (key == LogicalKeyboardKey.arrowDown) return '↓';
  if (key == LogicalKeyboardKey.arrowLeft) return '←';
  if (key == LogicalKeyboardKey.arrowRight) return '→';
  if (key == LogicalKeyboardKey.pageUp) return 'Page Up';
  if (key == LogicalKeyboardKey.pageDown) return 'Page Down';
  if (key == LogicalKeyboardKey.escape) return 'Esc';
  if (key == LogicalKeyboardKey.enter) return 'Enter';
  if (key == LogicalKeyboardKey.numpadEnter) return 'Num Enter';
  if (key == LogicalKeyboardKey.tab) return 'Tab';
  if (key == LogicalKeyboardKey.backspace) return 'Backspace';
  if (key == LogicalKeyboardKey.delete) return 'Delete';
  if (key == LogicalKeyboardKey.insert) return 'Insert';
  if (key == LogicalKeyboardKey.home) return 'Home';
  if (key == LogicalKeyboardKey.end) return 'End';
  if (key == LogicalKeyboardKey.comma) return ',';
  if (key == LogicalKeyboardKey.period) return '.';
  if (key == LogicalKeyboardKey.equal) return '=';
  if (key == LogicalKeyboardKey.minus) return '-';
  if (key == LogicalKeyboardKey.numpadAdd) return 'Num +';
  if (key == LogicalKeyboardKey.numpadSubtract) return 'Num -';
  if (key == LogicalKeyboardKey.numpadMultiply) return 'Num *';
  if (key == LogicalKeyboardKey.numpadDivide) return 'Num /';
  if (key == LogicalKeyboardKey.numpadDecimal) return 'Num .';
  final String label = key.keyLabel;
  if (label.isNotEmpty) return label.toUpperCase();
  return key.debugName ?? 'Key';
}

/// 快捷键设置存储 + 变更广播（key: `shortcut_settings_v1`）。
///
/// 只持久化用户改过的动作：出厂/恢复默认的动作不在 JSON 里出现。
class ShortcutSettingsStore extends ChangeNotifier {
  static const String _key = 'shortcut_settings_v1';

  final PrefsBackend _backend;
  final Map<ShortcutAction, List<KeyCombo>> _overrides =
      <ShortcutAction, List<KeyCombo>>{};
  bool _loaded = false;
  bool _loading = false;

  ShortcutSettingsStore({PrefsBackend? backend})
      : _backend = backend ?? const SharedPrefsBackend();

  /// 全局共享单例；首次访问自动异步加载（失败静默走默认键位）。
  static ShortcutSettingsStore? _instance;
  static ShortcutSettingsStore get instance {
    _instance ??= ShortcutSettingsStore();
    if (!_instance!._loaded) {
      unawaited(_instance!.load());
    }
    return _instance!;
  }

  /// 是否已完成加载。
  bool get loaded => _loaded;

  /// 某条动作当前生效的键位（覆盖优先，否则出厂默认）。
  List<KeyCombo> combosFor(ShortcutAction action) {
    return _overrides[action] ?? action.defaultCombos;
  }

  /// 某条动作是否被用户改过。
  bool isCustomized(ShortcutAction action) => _overrides.containsKey(action);

  /// 是否有任意动作被改过。
  bool get hasAnyCustomization => _overrides.isNotEmpty;

  /// 同作用域内是否冲突：返回占用该组合的其它动作，无冲突返回 null。
  ///
  /// 只看同一 [ShortcutScope]（不同页面互不影响）；跳过 [action] 自己。
  ShortcutAction? conflictFor(ShortcutAction action, KeyCombo combo) {
    for (final ShortcutAction other in ShortcutAction.values) {
      if (other == action || other.scope != action.scope) continue;
      if (combosFor(other).contains(combo)) return other;
    }
    return null;
  }

  /// 设置某条动作的新键位；与同作用域其它动作冲突时拒绝并返回 false。
  Future<bool> setCombo(ShortcutAction action, KeyCombo combo) async {
    if (conflictFor(action, combo) != null) return false;
    _overrides[action] = <KeyCombo>[combo];
    await _persist();
    return true;
  }

  /// 恢复某条动作为默认键位。
  Future<void> resetAction(ShortcutAction action) async {
    if (!_overrides.containsKey(action)) return;
    _overrides.remove(action);
    await _persist();
  }

  /// 全部恢复默认。
  Future<void> resetAll() async {
    if (_overrides.isEmpty) return;
    _overrides.clear();
    await _persist();
  }

  /// 解析本次按键命中的动作；未命中返回 null。
  ShortcutAction? actionFor(ShortcutScope scope, KeyEvent event) {
    for (final ShortcutAction action in ShortcutAction.values) {
      if (action.scope != scope) continue;
      for (final KeyCombo combo in combosFor(action)) {
        if (combo.matchesEvent(event)) return action;
      }
    }
    return null;
  }

  /// 加载持久化的覆盖项（幂等；异常静默走默认）。
  Future<void> load() async {
    if (_loaded || _loading) return;
    _loading = true;
    try {
      final String? raw = await _backend.get(_key);
      if (!_loaded && raw != null && raw.isNotEmpty) {
        final Object? decoded = jsonDecode(raw);
        if (decoded is Map) {
          final Object? rawOverrides = decoded['overrides'];
          if (rawOverrides is Map) {
            rawOverrides.forEach((Object? key, Object? value) {
              final ShortcutAction? action = key is String
                  ? ShortcutAction.byId(key)
                  : null;
              if (action == null || value is! List) return;
              final List<KeyCombo> combos = <KeyCombo>[];
              for (final Object? item in value) {
                final KeyCombo? combo = KeyCombo.fromJson(item);
                if (combo != null) combos.add(combo);
              }
              if (combos.isNotEmpty) {
                // 丢弃与其它动作冲突的脏数据，避免同一按键触发两个动作。
                final List<KeyCombo> valid = combos
                    .where((KeyCombo c) => conflictFor(action, c) == null)
                    .toList();
                if (valid.isNotEmpty) _overrides[action] = valid;
              }
            });
          }
        }
      }
      _loaded = true;
    } on Object {
      _loaded = true;
    } finally {
      _loading = false;
    }
    notifyListeners();
  }

  Future<void> _persist() async {
    _loaded = true;
    final Map<String, dynamic> overridesJson = <String, dynamic>{};
    _overrides.forEach((ShortcutAction action, List<KeyCombo> combos) {
      overridesJson[action.id] =
          combos.map((KeyCombo c) => c.toJson()).toList();
    });
    final String encoded = jsonEncode(<String, dynamic>{
      'version': 1,
      'overrides': overridesJson,
    });
    try {
      await _backend.set(_key, encoded);
    } on Object {
      // 持久化失败不阻塞界面（本次会话仍生效，下次启动回退默认）。
    }
    notifyListeners();
  }
}

/// 从一次按键事件构造组合；纯修饰键 / Esc 返回 null 由调用方忽略或取消。
KeyCombo? comboFromKeyEvent(KeyEvent event) {
  final LogicalKeyboardKey key = event.logicalKey;
  if (isModifierOnlyKey(key)) return null;
  if (key == LogicalKeyboardKey.escape) return null;
  final HardwareKeyboard kb = HardwareKeyboard.instance;
  return KeyCombo(
    key,
    ctrl: kb.isControlPressed,
    alt: kb.isAltPressed,
    shift: kb.isShiftPressed,
    meta: kb.isMetaPressed,
  );
}
