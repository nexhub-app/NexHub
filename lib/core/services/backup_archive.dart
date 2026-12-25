/// 统一备份归档模块 —— 本地文件导入/导出与云同步共用的底层能力。
///
/// 之前两套机制不一致：本地导入/导出只处理 plugins/favorites/history 三类
/// （[SourceRepository]/[FavoritesManager]/[HistoryManager] 各自 exportToJson），
/// 而云同步导出的是全部 Hive box（[kStorageBoxNames]）+ SharedPreferences 的 ZIP。
/// 这导致「本地备份」和「云备份」互不兼容、且本地备份丢了大量数据。
///
/// 本模块把归档逻辑统一为单一 bundle 结构：
/// ```json
/// {
/// "format": "nexhub-backup",
/// "version": 1,
/// "createdAt": 1700000000000,
/// "boxes": { "<boxName>": { "<key>": <value>, ... }, ... },
/// "preferences": { "<prefKey>": <value>, ... } // 仅当选中「设置与偏好」
/// }
/// ```
/// 本地导出保存为单个 JSON 文件；云同步在 [CloudSyncService] 中把它再压成 ZIP。
/// 二者可互相导入。
library;

import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:hive/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../storage/file_prefs_backend.dart';
import '../storage/platform_path_compat.dart';
import '../storage/storage_boxes.dart';
import '../utils/app_log.dart';

/// 备份内容分类（用户可见粒度）。
enum BackupCategory {
  /// 源与订阅：书源 / 媒体源 / RSS / 文章源 / 镜像 / 章节抓取时间 / 库订阅书签。
  source,

  /// 收藏与书签：收藏 / 漫画书签 / 小说书签 / Bangumi 条目绑定。
  bookmark,

  /// 进度与历史：阅读 / 播放 / 观看进度与历史。
  progress,

  /// 设置与偏好：settings Hive box + 全部 SharedPreferences（播放器 / 阅读器 / 弹幕等）。
  settings,

  /// 下载任务。
  download,

  /// 弹幕缓存。
  danmaku,

  /// 其它未归类 box。
  other,
}

/// 可在 UI 中勾选的全部分类（other 留给未来扩展，不单独显示）。
///
/// 本地自动备份（[LocalAutoBackupService]）也以它为「全部数据」的范围。
const List<BackupCategory> kSelectableBackupCategories = <BackupCategory>[
  BackupCategory.source,
  BackupCategory.bookmark,
  BackupCategory.progress,
  BackupCategory.settings,
  BackupCategory.download,
  BackupCategory.danmaku,
];

/// 各分类包含的 Hive box（[kStorageBoxNames] 的子集分组，单一事实源）。
const Map<BackupCategory, List<String>> kBackupCategoryBoxes =
    <BackupCategory, List<String>>{
  BackupCategory.source: <String>[
    'sources',
    'book_sources',
    'rss_feeds',
    'article_feeds',
    'source_mirrors',
    'chapter_fetch_times',
    'source_library_bookmarks',
    'source_library_subs',
    // 按源隔离的手动密钥（受保护请求鉴权）：不带就走不了需要鉴权的源。
    'source_keys',
  ],
  BackupCategory.bookmark: <String>[
    'favorites',
    'comic_bookmarks',
    'novel_bookmarks',
    'bangumi_subject_links',
    // 漫画阅读器收藏的图片、小说划线笔记、读者编辑过的正文：都是用户产生
    // 的内容，不能因为「没归类」就永远进不了备份。
    'image_favorites',
    'novel_highlights',
    'novel_content_edits',
  ],
  BackupCategory.progress: <String>[
    'media_progress',
    'comic_progress',
    'novel_progress',
    'media_watched',
    'media_playback_position',
    // 阅读 / 观看统计（按作品 + 按天）
    'reading_stats_v1',
    'reading_daily_v1',
  ],
  BackupCategory.settings: <String>[
    'settings',
    // 媒体服务器档案、字幕记忆、各类翻译缓存：都属于「配置产物」，
    // 与设置一起走，避免默认分类勾选时被静默丢弃。
    'media_servers',
    'subtitle_memory',
    'novel_translations',
    'comic_translations',
    'subtitle_translations',
    'text_translations',
  ],
  BackupCategory.download: <String>[
    'download_tasks',
  ],
  BackupCategory.danmaku: <String>[
    'danmaku_cache',
  ],
  BackupCategory.other: <String>[
    // 空表：勾选「其它」时由 [resolveBoxNames] 动态并入未归类的 box。
  ],
};

/// 各分类包含的「SharedPreferences 键」（精确名或 `prefix*` 通配）。
///
/// 历史包袱：进度/收藏/下载任务等数据实际写在了 `SharedPreferences` 而非 Hive，
/// 而旧版 [kBackupCategoryBoxes] 仅按 Hive box 归类，导致「收藏/进度历史」勾选后
/// 几乎什么都没有打包。本表把这些 prefs 键显式分桶，与 box 路径并存互补——
/// 备份 bundle 里以「prefs_by_category」子段承载，恢复时各分类按各自键写入。
///
/// 末位的 `*` 为通配，把所有以此前缀开头的键一起打包（如 `comic_progress_*`）。
const Map<BackupCategory, List<String>> kBackupExtraPrefsKeys =
    <BackupCategory, List<String>>{
  BackupCategory.source: <String>[
    'source_builtin_overrides_v1', // 内置源用户修改 / 屏蔽
    'browse_article_feeds_v1', // 文章型源
    'rss_feeds_v1', // RSS 订阅（与 box rss_feeds 分开存的旧式数据）
    'rss_groups_v1', // RSS 独立分组注册表
    // RSS 条目缓存与「已读 / 收藏 / 全文」状态（SharedPreferences，不是 Hive box）
    'rss_feed_cache_v1',
    'rss_article_state_v1',
    // 用户导入的源与源状态/排序：真实数据都在 SharedPreferences，
    // 不列入本分类时「只勾源与订阅」备份会丢掉全部导入源。
    'imported_sources_v1',
    'source_state_overrides_v1',
    'source_order_v1',
    // 登录态与网络覆盖：源能不能用高度依赖这些（hosts/SNI/DNS/代理、Cookie、
    // 无痕开关、自定义镜像），放「其它」等于默认勾选时全部丢失。
    'http_cookies',
    'source_network_overrides',
    'source_custom_mirrors',
    'source_stealth',
  ],
  BackupCategory.bookmark: <String>[
    'favorites_v1', // 用户收藏（旧 SharedPreferences 实现）
    'favorite_groups_v1', // 收藏分组
  ],
  BackupCategory.progress: <String>[
    'history_v1', // 浏览历史
    'media_progress_*', // 影视进度主键
    'comic_progress_*', // 漫画进度主键
    'novel_progress_*', // 小说进度主键
    // 按剧集记忆的播放设置覆盖与手动选线路：整映射重写的大值，现已改存
    // prefs_files（鸿蒙账 A10），列入「进度」随观看记录一起迁移。
    'episode_player_settings_v1',
    'episode_line_selection_v1',
  ],
  BackupCategory.download: <String>[
    'download_tasks', // 下载任务
  ],
  BackupCategory.danmaku: <String>[
    // 弹幕缓存目前全在 danmaku_cache box；此处保留空表便于未来扩展。
  ],
  BackupCategory.settings: <String>[
    // 全量 SharedPreferences 由 `preferences` 字段承载，本分类不再额外打包。
  ],
  BackupCategory.other: <String>[
    // 登录态与网络覆盖已归入「源与订阅」（见上）；此处保留空表，
    // 未来新增的未归类 prefs 按需补进来。
  ],
};

/// bundle 结构标识。
const String kBackupFormat = 'nexhub-backup';
const int kBackupVersion = 1;

/// 把分类集合解析为需要导出的 box 名集合。
///
/// 勾选「其它」时自动并入 [kStorageBoxNames] 里尚未归类的新 box —— 未来新增
/// 的 box 不必同时改分类表就能被「其它」兜住，杜绝「加了 box 备份却漏了它」。
Set<String> resolveBoxNames(Set<BackupCategory> categories) {
  final names = <String>{};
  for (final c in categories) {
    names.addAll(kBackupCategoryBoxes[c] ?? const <String>[]);
  }
  if (categories.contains(BackupCategory.other)) {
    final categorized = <String>{
      for (final list in kBackupCategoryBoxes.values) ...list,
    };
    names.addAll(
      kStorageBoxNames.where((b) => !categorized.contains(b)),
    );
  }
  return names;
}

/// 选中「设置与偏好」时一并导出 SharedPreferences。
bool _includesPreferences(Set<BackupCategory> categories) =>
    categories.contains(BackupCategory.settings);

dynamic _encodeHiveValue(dynamic v) {
  if (v == null) return null;
  if (v is String || v is num || v is bool) return v;
  if (v is List) return v.map(_encodeHiveValue).toList();
  if (v is Map) {
    return v.map((k, v) => MapEntry(k.toString(), _encodeHiveValue(v)));
  }
  try {
    final toJson = (v as dynamic).toJson;
    if (toJson != null) return toJson.call();
  } on Object {
    // 忽略：非自定义对象
  }
  return v.toString();
}

dynamic _decodeHiveValue(dynamic v) {
  if (v == null) return null;
  if (v is String || v is num || v is bool) return v;
  if (v is List) return v.map(_decodeHiveValue).toList();
  if (v is Map) {
    return v.map((k, v) => MapEntry(k, _decodeHiveValue(v)));
  }
  return v;
}

/// 把任意 SharedPreferences 值打包/恢复。`List<dynamic>` 全部以 StringList 处理
/// （与本地历史实现一致：未来如需支持更多类型只需在此扩展）。
Future<void> _setSharedPrefValue(SharedPreferences prefs, String key, dynamic raw) async {
  try {
    // 跨平台备份：外来平台的路径型偏好（content:// / ohosdoc:// / 盘符 …）
    // 写进本机就会在下次启动按错平台初始化（详见 platform_path_compat）。
    final dynamic v = normalizeImportedPrefValue(key, raw);
    if (v == null) return;
    if (v is String) {
      await prefs.setString(key, v);
    } else if (v is int) {
      await prefs.setInt(key, v);
    } else if (v is double) {
      await prefs.setDouble(key, v);
    } else if (v is bool) {
      await prefs.setBool(key, v);
    } else if (v is List) {
      await prefs.setStringList(
        key,
        v.map((e) => e.toString()).toList(),
      );
    }
  } on Object {
    // 跳过无法写入的条目
  }
}

/// 把当前 SharedPreferences 按分类打包为子 Map。
///
/// 命中规则：[kBackupExtraPrefsKeys] 中精确字符串原样匹配；末尾为 `*` 则视为
/// 前缀通配（匹配所有 `startsWith(prefix)` 的键）。
///
/// 云同步也用它：ZIP 里以 `prefs_by_category.json` 承载，未勾选「设置与偏好」
/// 时也能带走源 / 收藏 / 进度各自的偏好。
Future<Map<String, Map<String, dynamic>>> collectPrefsByCategory(
  Set<BackupCategory> categories,
  SharedPreferences prefs,
) async {
  final out = <String, Map<String, dynamic>>{};
  for (final cat in categories) {
    final keys = kBackupExtraPrefsKeys[cat];
    if (keys == null || keys.isEmpty) continue;
    final part = <String, dynamic>{};
    for (final key in keys) {
      if (key.endsWith('*')) {
        final prefix = key.substring(0, key.length - 1);
        for (final k in prefs.getKeys()) {
          if (!k.startsWith(prefix)) continue;
          final v = prefs.get(k);
          if (v != null) part[k] = v;
        }
      } else {
        final v = prefs.get(key);
        if (v != null) part[key] = v;
      }
    }
    if (part.isNotEmpty) out[cat.name] = part;
  }
  return out;
}

/// 判断某个偏好键归属哪个分类（精确名或末尾 `*` 通配）。
BackupCategory? backupCategoryForPrefKey(String key) {
  for (final entry in kBackupExtraPrefsKeys.entries) {
    for (final pattern in entry.value) {
      if (pattern.endsWith('*')) {
        final prefix = pattern.substring(0, pattern.length - 1);
        if (key.startsWith(prefix)) return entry.key;
      } else if (pattern == key) {
        return entry.key;
      }
    }
  }
  return null;
}

/// 收集走 [FilePrefsBackend] 的偏好（原样 JSON 字符串）。
///
/// 收藏 / 收藏分组 / 历史 / 下载任务存放在应用目录 `prefs_files/` 下的独立
/// JSON 文件里，既不在 Hive box 也不在 SharedPreferences —— 早期备份只打包
/// 这两处，这批数据从未进过备份（换机恢复后收藏、历史、下载记录全空）。
///
/// [categories] 为 null 表示全部；未登记分类的键只在 `other` 中打包。
Future<Map<String, String>> collectFilePrefs(
  Set<BackupCategory>? categories,
) async {
  final out = <String, String>{};
  final backend = FilePrefsBackend();
  final keys = await backend.keys();
  for (final key in keys) {
    final cat = backupCategoryForPrefKey(key) ?? BackupCategory.other;
    if (categories != null && !categories.contains(cat)) continue;
    try {
      final raw = await backend.get(key);
      if (raw != null) out[key] = raw;
    } on Object catch (e) {
      AppLog.instance.w('[备份] 读取文件偏好 $key 失败: $e');
    }
  }
  return out;
}

/// 把 bundle 中的文件型偏好写回磁盘（[categories] 非空时只写对应分类）。
///
/// 每个键的值就是该类数据的完整快照（整列表 JSON），因此"覆盖"语义天然
/// 成立：写入即整体替换，不会留下旧条目。
///
/// 写前统一走 [normalizeImportedPrefValue]：下载任务里指向外来平台的
/// `localPath` 会在本机成为死条目（打开即失败），必须按跨平台规则剔除/修正。
Future<void> applyFilePrefs(
  dynamic raw, {
  Set<BackupCategory>? categories,
}) async {
  if (raw is! Map) return;
  final backend = FilePrefsBackend();
  for (final entry in raw.entries) {
    final key = entry.key.toString();
    final value = entry.value;
    if (value is! String) continue;
    final cat = backupCategoryForPrefKey(key) ?? BackupCategory.other;
    if (categories != null && !categories.contains(cat)) continue;
    final dynamic normalized = normalizeImportedPrefValue(key, value);
    if (normalized is! String) continue;
    try {
      await backend.set(key, normalized);
    } on Object catch (e) {
      AppLog.instance.w('[备份] 写入文件偏好 $key 失败: $e');
    }
  }
}

/// 把 bundle 中按分类打包的额外偏好写回（[categories] 非空时只写对应分类）。
Future<void> applyPrefsByCategory(
  dynamic raw, {
  Set<BackupCategory>? categories,
}) async {
  if (raw is! Map) return;
  final prefs = await SharedPreferences.getInstance();
  for (final entry in raw.entries) {
    final catName = entry.key.toString();
    BackupCategory? cat;
    for (final c in BackupCategory.values) {
      if (c.name == catName) {
        cat = c;
        break;
      }
    }
    if (cat == null) continue;
    if (categories != null && !categories.contains(cat)) continue;
    final data = entry.value;
    if (data is! Map) continue;
    for (final kv in data.entries) {
      await _setSharedPrefValue(prefs, kv.key.toString(), kv.value);
    }
  }
}

/// 统计文件型偏好里的实际条目数（值是 JSON 列表按长度累加）。
int countFilePrefEntries(dynamic raw) {
  if (raw is! Map) return 0;
  var total = 0;
  for (final value in raw.values) {
    if (value is String) {
      try {
        final parsed = jsonDecode(value);
        if (parsed is List) {
          total += parsed.length;
          continue;
        }
      } on Object {
        // 非 JSON：按单条计
      }
    }
    total += 1;
  }
  return total;
}

/// 构建备份 bundle（仅含选中分类的 box；选中设置时含 SharedPreferences）。
///
/// [categories] 为空集合时返回空 bundle（调用方应先校验非空）。
///
/// bundle 结构：
/// ```json
/// {
/// "format": "nexhub-backup",
/// "version": 1,
/// "createdAt": ...,
/// "boxes": { "<boxName>": { ... }, ... },
/// "preferences": { ... }, // 仅 settings 分类
/// "prefs_by_category": { // 每分类下的额外 prefs 键
/// "<category>": { "<prefKey>": <value>, ... },
/// ...
/// },
/// "file_prefs": { "<prefKey>": "<整份 JSON 字符串>", ... } // 文件型偏好
/// }
/// ```
Future<Map<String, dynamic>> buildBackupBundle({
  required Set<BackupCategory> categories,
}) async {
  final boxNames = resolveBoxNames(categories);
  final hiveData = <String, dynamic>{};
  for (final name in boxNames) {
    if (!Hive.isBoxOpen(name)) continue;
    final box = Hive.box(name);
    hiveData[name] = box
        .toMap()
        .map((k, v) => MapEntry(k.toString(), _encodeHiveValue(v)));
  }
  final prefs = await SharedPreferences.getInstance();
  final bundle = <String, dynamic>{
    'format': kBackupFormat,
    'version': kBackupVersion,
    'createdAt': DateTime.now().millisecondsSinceEpoch,
    'boxes': hiveData,
  };
  if (_includesPreferences(categories)) {
    final prefsData = <String, dynamic>{};
    for (final key in prefs.getKeys()) {
      final v = prefs.get(key);
      if (v != null) prefsData[key] = v;
    }
    bundle['preferences'] = prefsData;
  }
  bundle['prefs_by_category'] =
      await collectPrefsByCategory(categories, prefs);
  final filePrefs = await collectFilePrefs(categories);
  if (filePrefs.isNotEmpty) bundle['file_prefs'] = filePrefs;
  return bundle;
}

/// 统计 bundle 中待恢复的数据条数（各 box 条目数 + 偏好条目数）。
int countBundleEntries(Map<String, dynamic> bundle) {
  var total = 0;
  final boxes = bundle['boxes'];
  if (boxes is Map) {
    for (final entry in (boxes as Map<String, dynamic>).entries) {
      final data = entry.value;
      if (data is Map) total += data.length;
    }
  }
  final prefs = bundle['preferences'];
  if (prefs is Map) total += prefs.length;
  final byCat = bundle['prefs_by_category'];
  if (byCat is Map) {
    for (final v in byCat.values) {
      if (v is Map) total += v.length;
    }
  }
  total += countFilePrefEntries(bundle['file_prefs']);
  return total;
}

/// 将 bundle 应用到本地。
///
/// - [merge] = true：逐键写入（同名键以 bundle 为准，last-write-wins），保留本地其它键。
/// - [merge] = false：**覆盖**——先清空目标 box 再写入（SharedPreferences 仅写入备份中的键，不删其它）。
/// - [categories] 非空时只应用这些分类下的 box（其余 box 不受影响）。
Future<void> applyBackupBundle(
  Map<String, dynamic> bundle, {
  required bool merge,
  Set<BackupCategory>? categories,
}) async {
  final boxesRaw = bundle['boxes'];
  if (boxesRaw is Map<String, dynamic>) {
    final allowedBoxes =
        categories == null ? null : resolveBoxNames(categories);
    for (final entry in boxesRaw.entries) {
      final name = entry.key;
      if (allowedBoxes != null && !allowedBoxes.contains(name)) continue;
      final data = entry.value;
      if (data is! Map) continue;
      if (!Hive.isBoxOpen(name)) continue;
      final box = Hive.box(name);
      if (!merge) {
        try {
          await box.clear();
        } on Object {
          // 忽略清空失败（继续写入）
        }
      }
      for (final kv in data.entries) {
        try {
          await box.put(kv.key, _decodeHiveValue(kv.value));
        } on Object {
          // 跳过无法写入的条目
        }
      }
    }
  }

  final prefsRaw = bundle['preferences'];
  final prefsAllowed =
      categories == null || categories.contains(BackupCategory.settings);
  if (prefsRaw is Map<String, dynamic> && prefsAllowed) {
    final prefs = await SharedPreferences.getInstance();
    for (final entry in prefsRaw.entries) {
      final dynamic v = normalizeImportedPrefValue(entry.key, entry.value);
      if (v == null) continue;
      try {
        if (v is String) {
          await prefs.setString(entry.key, v);
        } else if (v is int) {
          await prefs.setInt(entry.key, v);
        } else if (v is double) {
          await prefs.setDouble(entry.key, v);
        } else if (v is bool) {
          await prefs.setBool(entry.key, v);
        } else if (v is List) {
          await prefs.setStringList(
            entry.key,
            v.map((e) => e.toString()).toList(),
          );
        }
      } on Object {
        // 跳过无法写入的条目
      }
    }
  }

  final prefsByCatRaw = bundle['prefs_by_category'];
  await applyPrefsByCategory(prefsByCatRaw, categories: categories);

  // 文件型偏好（收藏 / 历史 / 下载任务）：与 Hive box、SharedPreferences
  // 完全分开的一套存储，必须单独写回。
  await applyFilePrefs(bundle['file_prefs'], categories: categories);
}

/// 校验 bundle 是否为本应用备份格式。
bool isValidBackupBundle(Map<String, dynamic>? bundle) {
  if (bundle == null) return false;
  return bundle['format'] == kBackupFormat && bundle['boxes'] is Map;
}

/// 把 bundle 序列化为带缩进的 JSON 字符串。
String encodeBackupBundle(Map<String, dynamic> bundle) =>
    const JsonEncoder.withIndent('  ').convert(bundle);

/// 解析备份 JSON 字符串；非 Map / 非本格式返回 null。
Map<String, dynamic>? decodeBackupBundle(String text) {
  try {
    final data = jsonDecode(text);
    if (data is Map<String, dynamic>) return data;
  } on Object {
    // 解析失败
  }
  return null;
}

/// 云端备份 ZIP 的内部条目名（由 [CloudSyncService] 打包，见其导出实现）。
const String kCloudHiveEntry = 'hive_boxes.json';
const String kCloudPrefsEntry = 'preferences.json';
const String kCloudFilePrefsEntry = 'file_prefs.json';
const String kCloudPrefsByCategoryEntry = 'prefs_by_category.json';

/// 字节流是否为 ZIP（`PK\x03\x04` 魔数）。
bool isZipBytes(List<int> bytes) =>
    bytes.length >= 4 &&
    bytes[0] == 0x50 &&
    bytes[1] == 0x4B &&
    bytes[2] == 0x03 &&
    bytes[3] == 0x04;

/// 把 ZIP 归档转换为 bundle，兼容两种打包方式：
/// - 本地导出 bundle JSON 被压进 ZIP（任意 `.json` 条目，`format` = [kBackupFormat]）；
/// - 云端备份 ZIP（`hive_boxes.json` + 可选 `preferences.json`，无 format 字段）。
///
/// 无法识别时返回 null。
Map<String, dynamic>? bundleFromArchive(Archive archive) {
  // 1. ZIP 内直接带本地 bundle JSON：按原样返回（保留分类内 prefs 等字段）。
  for (final file in archive.files) {
    if (!file.isFile) continue;
    final name = file.name.toLowerCase();
    if (!name.endsWith('.json')) continue;
    if (name.endsWith(kCloudHiveEntry) ||
        name.endsWith(kCloudPrefsEntry) ||
        name.endsWith(kCloudFilePrefsEntry) ||
        name.endsWith(kCloudPrefsByCategoryEntry)) {
      continue;
    }
    final content = file.content;
    if (content is! List<int>) continue;
    final bundle =
        decodeBackupBundle(utf8.decode(content, allowMalformed: true));
    if (isValidBackupBundle(bundle)) return bundle;
  }
  // 2. 云端备份 ZIP：box 数据在 hive_boxes.json，偏好单独一份。
  final hiveFile = archive.findFile(kCloudHiveEntry);
  if (hiveFile == null) return null;
  final hiveContent = hiveFile.content;
  if (hiveContent is! List<int>) return null;
  final boxes = jsonDecode(utf8.decode(hiveContent, allowMalformed: true));
  if (boxes is! Map<String, dynamic>) return null;
  // archive 3.x 的 lastModTime 是「秒」级时间戳。
  final bundle = <String, dynamic>{
    'format': kBackupFormat,
    'version': kBackupVersion,
    'createdAt': hiveFile.lastModTime * 1000,
    'boxes': boxes,
  };
  final prefsFile = archive.findFile(kCloudPrefsEntry);
  final prefsContent = prefsFile?.content;
  if (prefsContent is List<int>) {
    final prefs = jsonDecode(utf8.decode(prefsContent, allowMalformed: true));
    if (prefs is Map<String, dynamic>) bundle['preferences'] = prefs;
  }
  final filePrefsContent = archive.findFile(kCloudFilePrefsEntry)?.content;
  if (filePrefsContent is List<int>) {
    final filePrefs =
        jsonDecode(utf8.decode(filePrefsContent, allowMalformed: true));
    if (filePrefs is Map<String, dynamic>) bundle['file_prefs'] = filePrefs;
  }
  final prefsByCatContent =
      archive.findFile(kCloudPrefsByCategoryEntry)?.content;
  if (prefsByCatContent is List<int>) {
    final byCat =
        jsonDecode(utf8.decode(prefsByCatContent, allowMalformed: true));
    if (byCat is Map<String, dynamic>) bundle['prefs_by_category'] = byCat;
  }
  return bundle;
}

/// 从备份文件原始字节解析 bundle。
///
/// 同时接受本地导出的 JSON 与云端备份 ZIP（用户从 WebDAV 下载后手动导入）。
Map<String, dynamic>? decodeBackupBytes(List<int> bytes) {
  if (bytes.isEmpty) return null;
  if (isZipBytes(bytes)) {
    try {
      return bundleFromArchive(ZipDecoder().decodeBytes(bytes));
    } on Object {
      return null;
    }
  }
  return decodeBackupBundle(utf8.decode(bytes, allowMalformed: true));
}
