/// 搜索结果跨页 / 跨源合并（对齐 legado `SearchResultMerger`）。
///
/// 搜索界面按「源完成即并入」的节奏增量收结果，需要一层合并器承担：
/// - **主身份去重**：条目 id（详情地址）相同只保留首条，重复来源并入
///   `origins`（跨页重复、同 URL 多源都靠它收敛）；
/// - **稳定优先级排序**：本地内容（NexHub 超集，恒置顶）> 完全匹配
///   （标题/作者等于关键词）> 标签命中 > 标题/作者包含 > 其他；
///   桶内按来源数降序、插入序升序，追加新页不会打乱既有相对顺序；
/// - **上限**：默认 1000 条，超限按「其他 → 标签 → 包含/完全匹配中来源最少者」
///   淘汰（与基准淘汰顺序一致），并置 [limitReached] 供调用方停止翻页。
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

/// 结果分桶：数值即优先级，越小越靠前。
enum _Bucket { local, equal, tags, contains, other }

class _Entry {
  _Entry(this.item, this.bucket, this.seq);

  final MediaItem item;
  final _Bucket bucket;
  final int seq;
  final List<SearchOrigin> origins = <SearchOrigin>[];
}

class SearchResultMerger {
  SearchResultMerger({required this.keyword, this.maxResults = 1000})
      : _kw = keyword.trim().toLowerCase();

  /// 本次搜索关键词（用于分桶判定）。
  final String keyword;

  /// 结果上限（legado `MAX_RETAINED_SEARCH_RESULTS`）。
  final int maxResults;

  final String _kw;
  final Map<String, _Entry> _entries = <String, _Entry>{};
  int _seq = 0;
  bool _limitReached = false;

  /// 是否因上限淘汰过结果（调用方据此停止继续翻页）。
  bool get limitReached => _limitReached;

  int get count => _entries.length;

  bool contains(String id) => _entries.containsKey(id);

  /// 某条目当前的来源 id 列表（按并入顺序去重）。
  List<String> originsOf(String id) =>
      <String>[for (final o in _entries[id]?.origins ?? const <SearchOrigin>[]) o.id];

  /// 并入一批条目，返回**此前不存在**的条目（按并入顺序）。
  ///
  /// [originId] 是来源身份（源 id；本地结果是内部标记）；[local] 为 true 的
  /// 条目进「本地」桶，恒排最前。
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
        if (!existing.origins.contains(origin)) existing.origins.add(origin);
        continue;
      }
      final entry = _Entry(
        item,
        local ? _Bucket.local : _bucketOf(item),
        _seq++,
      )..origins.add(origin);
      _entries[item.id] = entry;
      fresh.add(item);
      _trim();
    }
    return fresh;
  }

  /// 当前全部结果（合并器顺序）。
  List<MediaItem> ordered() {
    final list = _entries.values.toList()
      ..sort((a, b) {
        final byBucket = a.bucket.index.compareTo(b.bucket.index);
        if (byBucket != 0) return byBucket;
        final byOrigins = b.origins.length.compareTo(a.origins.length);
        if (byOrigins != 0) return byOrigins;
        return a.seq.compareTo(b.seq);
      });
    return <MediaItem>[for (final e in list) e.item];
  }

  _Bucket _bucketOf(MediaItem item) {
    if (_kw.isEmpty) return _Bucket.other;
    final title = item.title.trim().toLowerCase();
    final author = (item.author ?? '').trim().toLowerCase();
    if (title == _kw || (author.isNotEmpty && author == _kw)) {
      return _Bucket.equal;
    }
    for (final tag in item.tags ?? const <String>[]) {
      if (tag.trim().toLowerCase().contains(_kw)) return _Bucket.tags;
    }
    if (title.contains(_kw) || (author.isNotEmpty && author.contains(_kw))) {
      return _Bucket.contains;
    }
    return _Bucket.other;
  }

  /// 超限淘汰：其他（末位）→ 标签（末位）→ 包含/完全匹配里来源最少者。
  /// 本地条目（超集）不参与淘汰。
  void _trim() {
    while (_entries.length > maxResults) {
      final removed = _removeLast(_Bucket.other) ??
          _removeLast(_Bucket.tags) ??
          _removeLowestOrigin(_Bucket.contains) ??
          _removeLowestOrigin(_Bucket.equal);
      if (removed == null) return; // 只剩本地条目：不再淘汰
      _limitReached = true;
    }
  }

  String? _removeLast(_Bucket bucket) {
    _Entry? victim;
    for (final e in _entries.values) {
      if (e.bucket != bucket) continue;
      if (victim == null || e.seq > victim.seq) victim = e;
    }
    if (victim == null) return null;
    _entries.remove(victim.item.id);
    return victim.item.id;
  }

  String? _removeLowestOrigin(_Bucket bucket) {
    _Entry? victim;
    for (final e in _entries.values) {
      if (e.bucket != bucket) continue;
      if (victim == null ||
          e.origins.length < victim.origins.length ||
          (e.origins.length == victim.origins.length && e.seq > victim.seq)) {
        victim = e;
      }
    }
    if (victim == null) return null;
    _entries.remove(victim.item.id);
    return victim.item.id;
  }
}
