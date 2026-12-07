/// 关联推荐分组：一个模块（源 `ruleBookInfo.relatedBooks` 的一项）或一次兜底
/// 搜索产出的书籍列表。
///
/// 基准（legado）在 `BookInfoViewModel` 里保留 `RelatedBooks` 的 typed module
/// （`key` / `title` / `url` / `resolvedUrl` / `books`），详情页按模块标题分块
/// 展示。NexHub 的详情页此前把模块扁平成一个列表，模块标题与来源信息丢弃。
library;

import 'media_item.dart';

class RelatedGroup {
  const RelatedGroup({this.title = '', this.key = '', required this.items});

  /// 模块标题（源声明为空时由调用方决定是否显示默认标题）。
  final String title;

  /// 模块标识（源 `relatedBooks[].key`；兜底搜索为 `authorOtherWorks`）。
  final String key;

  /// 该模块解析出的书籍（已过滤当前书、已去重）。
  final List<MediaItem> items;

  /// 兼容旧调用方：无标题、无 key 的单组。
  static RelatedGroup flat(List<MediaItem> items) => RelatedGroup(items: items);

  bool get isEmpty => items.isEmpty;
}
