/// 搜索结果跨页 / 跨源合并（对齐 legado `SearchResultMerger`，排序按命中精度分档）。
///
/// 搜索界面按「源完成即并入」的节奏增量收结果，需要一层合并器承担：
/// - **主身份去重**：条目 id（详情地址）相同只保留首条，重复来源并入
///   `origins`（跨页重复、同 URL 多源都靠它收敛）；
/// - **准确率优先排序**：按「命中字段 × 命中精度」打分，分档为
///   作品名 > 作者/导演/主演 > 标签（字段优先级由产品口径确定）：
///   | 档位 | 分值 |
///   | --- | --- |
///   | 作品名完全匹配 | 1000 |
///   | 作品名开头匹配 | 900 |
///   | 作品名包含 | 800 |
///   | 作者/导演/主演完全匹配 | 700 |
///   | 作者/导演/主演开头匹配 | 650 |
///   | 作者/导演/主演包含 | 600 |
///   | 标签整项匹配 | 500 |
///   | 标签包含 | 400 |
///   | 未命中 | 0 |
///   搜索页选中了字段筛选（标签 / 作者 / 作品）时，该字段命中的条目额外加
///   [fieldBoost]，整体提到其他字段命中之前——「按作者搜」就该先看到作者命中的书；
/// - **同分兜底**：来源数降序（多源共识更可信）→ 插入序升序，追加新页不会打乱
///   既有相对顺序；
/// - **上限**：默认 1000 条，超限按「分值最低 → 来源最少 → 最晚并入」淘汰，
///   本地条目（NexHub 超集）不参与淘汰，并置 [limitReached] 供调用方停止翻页。
library;

import '../models/media_item.dart';

/// 一条来源记录（哪个源贡献了这个结果）。
class SearchOrigin {
  const SearchOrigin({required this.id, this.name = ''});

  final String id;
  final String name;

  @override
  bool operator ==(Object other) => other is SearchOrigin && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

class _Entry {
  _Entry(this.item, this.score, this.seq, {required this.local});

  final MediaItem item;

  /// 命中分值（越大越准，见合并器文档表格）。
  final int score;

  /// 并入序号（同分兜底用）。
  final int seq;

  /// 本地内容（导入 / 已下载）：恒置顶且不被上限淘汰。
  final bool local;

  final List<SearchOrigin> origins = <SearchOrigin>[];
}

class SearchResultMerger {
  SearchResultMerger({
    required this.keyword,
    this.maxResults = 1000,
    this.field,
  }) : _kw = _normalize(keyword);

  /// 本次搜索关键词（用于分档判定）。
  final String keyword;

  /// 结果上限（legado `MAX_RETAINED_SEARCH_RESULTS`）。
  final int maxResults;

  /// 当前字段筛选（`title` / `author` / `director` / `actors` / `tags` / null）。
  /// 对应字段的命中额外加权，实现「选哪个字段就先把该字段命中的结果排前面」。
  final String? field;

  // ── 分档分值（作品 > 作者等创作者 > 标签）──
  static const int _titleEqual = 1000;
  static const int _titleStarts = 900;
  static const int _titleContains = 800;
  static const int _creatorEqual = 700;
  static const int _creatorStarts = 650;
  static const int _creatorContains = 600;
  static const int _tagEqual = 500;
  static const int _tagContains = 400;
  static const int _noMatch = 0;

  /// 字段筛选命中的加成：需大于最高档（[_titleEqual]）才能整体置顶。
  static const int fieldBoost = 2000;

  /// 标签多值分隔符（与 [MediaItem.matchesQuery] 口径一致）。
  static final RegExp _tagSeparator = RegExp(r'[,，、/|]');
  static final RegExp _spaces = RegExp(r'\s+');

  final String _kw;
  final Map<String, _Entry> _entries = <String, _Entry>{};
  /// 排序结果缓存：同一批并入只排一次（UI 每帧/每次刷新都会取 ordered()）。
  List<MediaItem>? _orderedCache;
  int _seq = 0;
  bool _limitReached = false;

  /// 是否因上限淘汰过结果（调用方据此停止继续翻页）。
  bool get limitReached => _limitReached;

  int get count => _entries.length;

  bool contains(String id) => _entries.containsKey(id);

  /// 某条目当前的来源 id 列表（按并入顺序去重）。
  List<String> originsOf(String id) =>
      <String>[for (final o in _entries[id]?.origins ?? const <SearchOrigin>[]) o.id];

  /// 某条目的命中分值（0 表示关键词未命中任何字段）。
  int relevanceOf(String id) => _entries[id]?.score ?? 0;

  /// 并入一批条目，返回**此前不存在**的条目（按并入顺序）。
  ///
  /// [originId] 是来源身份（源 id；本地结果是内部标记）；[local] 为 true 的
  /// 条目进「本地」档，恒排最前。
  List<MediaItem> addAll(
    Iterable<MediaItem> items, {
    required String originId,
    String? originName,
    bool local = false,
  }) {
    final fresh = <MediaItem>[];
    final origin = SearchOrigin(id: originId, name: originName ?? '');
    for (final item in items) {
      final existing = _entries[item.id];
      if (existing != null) {
        if (!existing.origins.contains(origin)) {
          existing.origins.add(origin);
          // 来源数变化会改变同分兜底顺序，缓存作废。
          _orderedCache = null;
        }
        continue;
      }
      _entries[item.id] = _Entry(
        item,
        local ? fieldBoost * 2 : _scoreOf(item),
        _seq++,
        local: local,
      )..origins.add(origin);
      fresh.add(item);
      _trim();
    }
    if (fresh.isNotEmpty) _orderedCache = null;
    return fresh;
  }

  /// 当前全部结果（合并器顺序）。同一批并入后重复调用命中缓存。
  List<MediaItem> ordered() {
    final cached = _orderedCache;
    if (cached != null) return cached;
    final list = _entries.values.toList()
      ..sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        if (byScore != 0) return byScore;
        final byOrigins = b.origins.length.compareTo(a.origins.length);
        if (byOrigins != 0) return byOrigins;
        return a.seq.compareTo(b.seq);
      });
    final result = <MediaItem>[for (final e in list) e.item];
    _orderedCache = result;
    return result;
  }

  /// 单条命中打分（字段优先级：作品 > 作者/导演/主演 > 标签）。
  int _scoreOf(MediaItem item) {
    if (_kw.isEmpty) return _noMatch;
    final titleScore = _matchScore(
      _normalize(item.title),
      _titleEqual,
      _titleStarts,
      _titleContains,
    );
    var creatorScore = _noMatch;
    for (final creator in <String?>[item.author, item.director, item.actors]) {
      final score = _matchScore(
        _normalize(creator ?? ''),
        _creatorEqual,
        _creatorStarts,
        _creatorContains,
      );
      if (score > creatorScore) creatorScore = score;
    }
    var tagScore = _noMatch;
    for (final tag in (item.tags ?? const <String>[]).expand(
      (t) => t.split(_tagSeparator),
    )) {
      // 标签是「整项相等 / 包含」两档：标签本身常是词组，前缀档意义不大。
      final score = _matchScore(_normalize(tag), _tagEqual, _noMatch, _tagContains);
      if (score > tagScore) tagScore = score;
    }
    final best = titleScore > creatorScore
        ? (titleScore > tagScore ? titleScore : tagScore)
        : (creatorScore > tagScore ? creatorScore : tagScore);
    if (best == _noMatch) return _noMatch;
    return _applyFieldBoost(best, titleScore, creatorScore, tagScore);
  }

  /// 字段筛选加权：选中字段命中的结果整体提前。
  int _applyFieldBoost(
    int best,
    int titleScore,
    int creatorScore,
    int tagScore,
  ) {
    final bool boosted = switch (field) {
      'title' => titleScore > _noMatch,
      'author' || 'director' || 'actors' => creatorScore > _noMatch,
      'tags' => tagScore > _noMatch,
      _ => false,
    };
    return boosted ? best + fieldBoost : best;
  }

  /// 按命中精度打分：[equal] 整项相等、[starts] 开头匹配、[contains] 包含。
  ///
  /// 传入 `_noMatch` 的档位视为不启用（如标签的前缀档）。
  int _matchScore(String haystack, int equal, int starts, int contains) {
    if (haystack.isEmpty || _kw.isEmpty) return 0;
    if (haystack == _kw) return equal;
    if (haystack.startsWith(_kw)) return starts > 0 ? starts : contains;
    if (haystack.contains(_kw)) return contains;
    return 0;
  }

  /// 归一化：小写并抹掉空白（「金庸 著」能匹配「金庸」）。
  static String _normalize(String text) =>
      text.trim().toLowerCase().replaceAll(_spaces, '');

  /// 超限淘汰：分值最低 → 来源最少 → 最晚并入；本地条目不参与。
  void _trim() {
    while (_entries.length > maxResults) {
      _Entry? victim;
      for (final e in _entries.values) {
        if (e.local) continue;
        if (victim == null ||
            e.score < victim.score ||
            (e.score == victim.score &&
                (e.origins.length < victim.origins.length ||
                    (e.origins.length == victim.origins.length &&
                        e.seq > victim.seq)))) {
          victim = e;
        }
      }
      if (victim == null) return; // 只剩本地条目：不再淘汰
      _entries.remove(victim.item.id);
      _orderedCache = null;
      _limitReached = true;
    }
  }
}
