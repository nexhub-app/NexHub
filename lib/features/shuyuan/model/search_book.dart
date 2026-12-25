/// 搜索结果书籍模型：搜索/发现列表中的单本书籍。
library;

import 'dart:convert';
import 'json_lenient.dart';

import 'xiaoshuo_book.dart';

class SearchBook {
  String bookUrl;
  String name;
  String author;
  String? coverUrl;
  String? kind;
  String? lastChapter;

  /// 最新章节标题全量值（legado `SearchBook.latestChapterTitle`：BookList
  /// 构造后直接赋值、不经构造器 200 截断；[lastChapter] 是截断别名）。
  String? latestChapterTitle;
  String? intro;
  String? tocUrl;
  String? wordCount;
  String? bookSourceUrl;
  String? bookSourceName;

  /// 来源书源地址/名称/自定义排序（legado `SearchBook.origin*`：列表阶段
  /// 由 BookList 写入，随 `toBook()` 进入 Book 实体，供排序与来源展示）。
  String? origin;
  String? originName;
  int originOrder;
  int type;

  /// 列表响应体（legado BookList 在「列表基址即书籍地址」时存入）：
  /// 详情阶段可直接复用，无需重复请求同一页面。legado 中为瞬态字段，
  /// 不参与序列化。
  String? infoHtml;

  /// 目录页响应体（legado `SearchBook.tocHtml`）：整页详情被判定为书籍时，
  /// 详情响应体同时是目录页，随书携带供目录阶段免二次请求。瞬态字段。
  String? tocHtml;

  /// 列表阶段写入的变量（legado `SearchBook.variableMap`）：`@put`/`java.put`
  /// 的签名参数随书走，详情/目录阶段 `@get`/`java.get` 才能读到。
  final Map<String, String> variableMap;

  SearchBook({
    required this.bookUrl,
    required this.name,
    this.author = '',
    this.coverUrl,
    this.kind,
    this.lastChapter,
    this.latestChapterTitle,
    this.intro,
    this.tocUrl,
    this.wordCount,
    this.bookSourceUrl,
    this.bookSourceName,
    this.origin,
    this.originName,
    this.originOrder = 0,
    this.type = 0,
    this.infoHtml,
    this.tocHtml,
    Map<String, String>? variableMap,
  }) : variableMap = variableMap ?? <String, String>{};

  factory SearchBook.fromJson(Map<String, dynamic> json) {
    return SearchBook(
      bookUrl: lenientString(json['bookUrl']) ?? '',
      name: lenientString(json['name']) ?? '',
      author: lenientString(json['author']) ?? '',
      coverUrl: lenientString(json['coverUrl']),
      kind: lenientString(json['kind']),
      lastChapter: lenientString(json['lastChapter']),
      latestChapterTitle: lenientString(json['latestChapterTitle']) ?? lenientString(json['lastChapter']),
      intro: lenientString(json['intro']),
      tocUrl: lenientString(json['tocUrl']),
      wordCount: lenientString(json['wordCount']),
      bookSourceUrl: lenientString(json['bookSourceUrl']),
      bookSourceName: lenientString(json['bookSourceName']),
      origin: lenientString(json['origin']) ?? lenientString(json['bookSourceUrl']),
      originName:
          lenientString(json['originName']) ?? lenientString(json['bookSourceName']),
      originOrder: lenientIntOr(json['originOrder']),
      type: lenientIntOr(json['type']),
      variableMap: _variableMapFromJson(json),
    );
  }

  /// 变量载荷解析：以 `variableMap` 为主，缺失/为空时回退 legado 唯一的
  /// 序列化字段 `variable`（JSON 串）——只带 `variable` 的存档此前解析成
  /// 空表，列表期 `@put` 的签名参数在详情阶段全部失效。
  static Map<String, String> _variableMapFromJson(Map<String, dynamic> json) {
    final out = <String, String>{};
    final rawMap = json['variableMap'];
    if (rawMap is Map && rawMap.isNotEmpty) {
      rawMap.forEach((k, v) => out[k.toString()] = v?.toString() ?? '');
      return out;
    }
    final variable = json['variable'];
    if (variable is String && variable.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(variable);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v != null) out[k.toString()] = v.toString();
          });
        }
      } catch (_) {}
    }
    return out;
  }

  Map<String, dynamic> toJson() => {
        'bookUrl': bookUrl,
        'name': name,
        'author': author,
        if (coverUrl != null) 'coverUrl': coverUrl,
        if (kind != null) 'kind': kind,
        if (lastChapter != null) 'lastChapter': lastChapter,
        if (latestChapterTitle != null) 'latestChapterTitle': latestChapterTitle,
        if (intro != null) 'intro': intro,
        if (tocUrl != null) 'tocUrl': tocUrl,
        if (wordCount != null) 'wordCount': wordCount,
        if (bookSourceUrl != null) 'bookSourceUrl': bookSourceUrl,
        if (bookSourceName != null) 'bookSourceName': bookSourceName,
        if (origin != null) 'origin': origin,
        if (originName != null) 'originName': originName,
        if (originOrder != 0) 'originOrder': originOrder,
        'type': type,
        if (variableMap.isNotEmpty) 'variableMap': variableMap,
      };

  /// 值相等：对齐 legado `SearchBook` 的自定义 equals——**仅按 bookUrl**
  /// 判定，列表去重（LinkedHashSet）保留首次出现的条目。
  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is SearchBook && bookUrl == other.bookUrl;

  @override
  int get hashCode => bookUrl.hashCode;

  XiaoshuoBook toBook() {
    return XiaoshuoBook(
      bookUrl: bookUrl,
      name: name,
      author: author,
      coverUrl: coverUrl,
      kind: kind,
      lastChapter: lastChapter,
      latestChapterTitle: latestChapterTitle ?? lastChapter,
      intro: intro,
      tocUrl: tocUrl,
      wordCount: wordCount,
      type: type,
      origin: origin ?? bookSourceUrl,
      originName: originName ?? bookSourceName,
      originOrder: originOrder,
      bookInfoHtml: infoHtml,
      tocHtml: tocHtml,
    )..variableMap.addAll(variableMap);
  }
}
