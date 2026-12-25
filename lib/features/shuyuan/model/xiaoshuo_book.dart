/// 书籍数据模型：承载书籍详情、目录 URL、变量等运行时状态。
library;

import 'dart:convert';
import 'json_lenient.dart';
import '../../../core/utils/utf16_sanitizer.dart';

class XiaoshuoBook {
  String bookUrl;
  String name;
  String author;
  String? coverUrl;
  String? intro;
  String? kind;
  int type;
  String? tocUrl;
  String? wordCount;
  String? lastChapter;
  String? bookInfoHtml;
  String? tocHtml;
  Map<String, String> variableMap = {};

  /// 变量表是否已从 `variable` JSON 回填过一次。回填只允许发生一次：
  /// 脚本删空变量表后，不能再从可能滞旧的 `variable` 把键「复活」。
  bool _variableHydrated = false;
  bool isFavorite;
  String? bookStatus;
  String? updateTime;
  List<String>? recommendations;

  /// 文件类书源（legado bookSourceType=3）的下载地址列表：
  /// `ruleBookInfo.downloadUrls` 按 isUrl 求值的结果（多个链接返回多条）。
  List<String>? downloadUrls;

  /// 目录反转标记（legado `Book.reverseToc`）：由书源 `reverseToc` 字段控制。
  bool reverseToc;

  // ── legado `Book` 实体字段（F2：书源脚本 `book.<field>` 的读写面）──
  /// 书源地址（legado `Book.origin`）；与 bookSourceUrl 同义但随书持久化。
  String? origin;

  /// 书源名称（legado `Book.originName`）。
  String? originName;

  /// 书源排序权重（legado `Book.originOrder`）。
  int originOrder;

  /// 变量 JSON 串（legado `Book.variable`）：variableMap 的序列化形态。
  String? variable;

  /// 书籍分类位掩码（legado `Book.fixedType`）：0 表示跟随书源类型。
  int fixedType;

  /// 目录章节总数（legado `Book.totalChapterNum`）。
  int totalChapterNum;

  /// 最新章节标题（legado `Book.latestChapterTitle`，与 lastChapter 同源）。
  String? latestChapterTitle;

  /// 最新章节时间戳（legado `Book.latestChapterTime`）。
  int latestChapterTime;

  /// 阅读进度：章节序号/标题/位置（legado `Book.durChapter*`）。
  int durChapterIndex;
  String durChapterTitle;
  int durChapterPos;

  /// 分组 / 自定义标签 / 自定义简介 / 自定义封面（legado `Book.group` 等）。
  String? group;
  String? customTag;
  String? customIntro;
  String? customCoverUrl;

  /// 是否允许更新（legado `Book.canUpdate`）。
  bool canUpdate;

  XiaoshuoBook({
    required this.bookUrl,
    required this.name,
    this.author = '',
    this.coverUrl,
    this.intro,
    this.kind,
    this.type = 0,
    this.tocUrl,
    this.wordCount,
    this.lastChapter,
    this.bookInfoHtml,
    this.tocHtml,
    this.isFavorite = false,
    this.bookStatus,
    this.updateTime,
    this.recommendations,
    this.downloadUrls,
    this.reverseToc = false,
    this.origin,
    this.originName,
    this.originOrder = 0,
    this.variable,
    this.fixedType = 0,
    this.totalChapterNum = 0,
    this.latestChapterTitle,
    this.latestChapterTime = 0,
    this.durChapterIndex = 0,
    this.durChapterTitle = '',
    this.durChapterPos = 0,
    this.group,
    this.customTag,
    this.customIntro,
    this.customCoverUrl,
    this.canUpdate = true,
  });

  factory XiaoshuoBook.fromJson(Map<String, dynamic> json) {
    final book = XiaoshuoBook(
      bookUrl: lenientString(json['bookUrl']) ?? '',
      name: lenientString(json['name']) ?? '',
      author: lenientString(json['author']) ?? '',
      coverUrl: lenientString(json['coverUrl']),
      intro: lenientString(json['intro']),
      kind: lenientString(json['kind']),
      type: lenientIntOr(json['type']),
      tocUrl: lenientString(json['tocUrl']),
      wordCount: lenientString(json['wordCount']),
      lastChapter: lenientString(json['lastChapter']),
      bookInfoHtml: lenientString(json['bookInfoHtml']),
      tocHtml: lenientString(json['tocHtml']),
      isFavorite: lenientBool(json['isFavorite']),
      bookStatus: lenientString(json['bookStatus']),
      updateTime: lenientString(json['updateTime']),
      recommendations: (json['recommendations'] as List<dynamic>?)
          ?.map((e) => e.toString())
          .toList(),
      downloadUrls: (json['downloadUrls'] as List<dynamic>?)
          ?.map((e) => e.toString())
          .toList(),
      reverseToc: lenientBool(json['reverseToc']),
      origin: lenientString(json['origin']),
      originName: lenientString(json['originName']),
      originOrder: lenientIntOr(json['originOrder']),
      variable: lenientString(json['variable']),
      fixedType: lenientIntOr(json['fixedType']),
      totalChapterNum: lenientIntOr(json['totalChapterNum']),
      latestChapterTitle: lenientString(json['latestChapterTitle']),
      latestChapterTime: lenientIntOr(json['latestChapterTime']),
      durChapterIndex: lenientIntOr(json['durChapterIndex']),
      durChapterTitle: lenientString(json['durChapterTitle']) ?? '',
      durChapterPos: lenientIntOr(json['durChapterPos']),
      group: lenientString(json['group']),
      customTag: lenientString(json['customTag']),
      customIntro: lenientString(json['customIntro']),
      customCoverUrl: lenientString(json['customCoverUrl']),
      canUpdate: lenientBool(json['canUpdate'], fallback: true),
    );
    // 只有 `variable` 串的旧存档：回填变量表，目录/正文期的 @get 才命中。
    // 只有 `variableMap` 的早期存档同样接受（variable 缺省时才用）。
    book._ensureVariableMap(json['variableMap']);
    // 旧存档中的显示字段可能带孤立代理项（书源数据历史残留），进入 Flutter
    // Text 会抛 `string is not well-formed UTF-16`，反序列化时统一净化。
    String? clean(String? value) =>
        value == null ? null : Utf16Sanitizer.sanitize(value);
    book.name = clean(book.name) ?? '';
    book.author = clean(book.author) ?? '';
    book.intro = clean(book.intro);
    book.kind = clean(book.kind);
    book.lastChapter = clean(book.lastChapter);
    book.latestChapterTitle = clean(book.latestChapterTitle);
    book.durChapterTitle = clean(book.durChapterTitle) ?? '';
    book.bookStatus = clean(book.bookStatus);
    book.group = clean(book.group);
    book.customTag = clean(book.customTag);
    book.customIntro = clean(book.customIntro);
    book.originName = clean(book.originName);
    if (book.recommendations != null) {
      book.recommendations = Utf16Sanitizer.sanitizeList(book.recommendations!);
    }
    if (book.downloadUrls != null) {
      book.downloadUrls = Utf16Sanitizer.sanitizeList(book.downloadUrls!);
    }
    return book;
  }

  Map<String, dynamic> toJson() {
    // 直接改 `variableMap` 的调用点（WebBook 的 putIfAbsent/addAll、BookInfo
    // 的变量回填）不走 putVariable；序列化前统一对齐，否则 JSON 里
    // `variable` 是旧值、`variableMap` 是新值，而 fromJson 以 `variable`
    // 为准 → 新写入的变量在往返后丢失。
    _syncVariableJson();
    return {
      'bookUrl': bookUrl,
      'name': name,
      'author': author,
      if (coverUrl != null) 'coverUrl': coverUrl,
      if (intro != null) 'intro': intro,
      if (kind != null) 'kind': kind,
      'type': type,
      if (tocUrl != null) 'tocUrl': tocUrl,
      if (wordCount != null) 'wordCount': wordCount,
      if (lastChapter != null) 'lastChapter': lastChapter,
      if (variableMap.isNotEmpty) 'variableMap': variableMap,
      'isFavorite': isFavorite,
      if (bookStatus != null) 'bookStatus': bookStatus,
      if (updateTime != null) 'updateTime': updateTime,
      if (recommendations != null) 'recommendations': recommendations,
      if (downloadUrls != null) 'downloadUrls': downloadUrls,
      if (reverseToc) 'reverseToc': reverseToc,
      if (origin != null) 'origin': origin,
      if (originName != null) 'originName': originName,
      if (originOrder != 0) 'originOrder': originOrder,
      if (variable != null) 'variable': variable,
      if (fixedType != 0) 'fixedType': fixedType,
      if (totalChapterNum != 0) 'totalChapterNum': totalChapterNum,
      if (latestChapterTitle != null) 'latestChapterTitle': latestChapterTitle,
      if (latestChapterTime != 0) 'latestChapterTime': latestChapterTime,
      if (durChapterIndex != 0) 'durChapterIndex': durChapterIndex,
      if (durChapterTitle.isNotEmpty) 'durChapterTitle': durChapterTitle,
      if (durChapterPos != 0) 'durChapterPos': durChapterPos,
      if (group != null) 'group': group,
      if (customTag != null) 'customTag': customTag,
      if (customIntro != null) 'customIntro': customIntro,
      if (customCoverUrl != null) 'customCoverUrl': customCoverUrl,
      if (!canUpdate) 'canUpdate': canUpdate,
    };
  }

  /// 写入变量（对齐 legado `RuleDataInterface.putVariable`）：
  /// - `null` = 删除该键（源用「置空即删除」写法时不再残留旧值）；
  /// - 其余写入内存表，并把 `variable`（legado 唯一入库字段）同步成 JSON
  ///   串，保证 variableMap 与序列化形态一致（旧实现只写 map，落盘后丢
  ///   目录期 `@put` 的签名参数）。
  ///
  /// 大变量（≥10000 字符）NexHub 仍驻内存：legado 转存文件是为了避开 JVM
  /// 单机长驻的内存压力，Flutter 侧同步文件 IO 会阻塞解析所在的 UI
  /// isolate（真机卡顿），取舍见审计文档。
  void putVariable(String key, String? value) {
    // legado `RuleDataInterface.putVariable` 的阈值分流：≥10000 字符的值
    // 转书级大变量（不进 [variableMap]，也就不会序列化进 `variable`）。
    if (value == null) {
      variableMap.remove(key);
      bigVariableMap.remove(key);
    } else if (value.length >= bigVariableThreshold) {
      variableMap.remove(key);
      bigVariableMap[key] = value;
    } else {
      bigVariableMap.remove(key);
      variableMap[key] = value;
    }
    _syncVariableJson();
  }

  /// 书级大变量（legado `RuleDataInterface.putBigVariable`）。
  ///
  /// 基准按书 URL 落文件；NexHub 驻内存：同步文件 IO 会阻塞解析所在的
  /// isolate，与章节级大变量保持同一取舍。只在进程内有效，不写 `variable`。
  final Map<String, String> bigVariableMap = {};

  static const int bigVariableThreshold = 10000;

  void putBigVariable(String key, String? value) {
    _ensureVariableMap();
    if (value == null) {
      bigVariableMap.remove(key);
    } else {
      bigVariableMap[key] = value;
      // 同章节模型：非空大变量写入须移除同名小变量并同步 `variable` JSON，
      // 否则 getVariable（小表优先）永远返回旧小值、旧值还会被持久化。
      if (variableMap.remove(key) != null) _syncVariableJson();
    }
  }

  String? getBigVariable(String key) => bigVariableMap[key];

  /// `variable` 与 `variableMap` 对齐（空表时清空 `variable`）。
  void _syncVariableJson() {
    variable = variableMap.isEmpty ? null : jsonEncode(variableMap);
  }

  /// 旧存档/备份只有 `variable` JSON：读取时回填内存表。
  ///
  /// [fallbackMap] 供同时/仅带 `variableMap` 的载荷使用：`variable` 是
  /// legado 的权威序列化字段，只在它缺失时采用 map 形态。
  void _ensureVariableMap([Object? fallbackMap]) {
    if (_variableHydrated) return;
    _variableHydrated = true;
    if (variableMap.isNotEmpty) return;
    final raw = variable;
    if (raw == null || raw.isEmpty) {
      if (fallbackMap is Map) {
        fallbackMap.forEach((k, v) {
          if (v != null) variableMap[k.toString()] = v.toString();
        });
      }
      return;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        decoded.forEach((k, v) {
          if (v != null) variableMap[k.toString()] = v.toString();
        });
      }
    } catch (_) {}
  }

  /// `variableMap` 优先，其次大变量（legado `getVariable` 的 `?:` 链）。
  String getVariable(String key) {
    _ensureVariableMap();
    return variableMap[key] ?? bigVariableMap[key] ?? '';
  }

  bool get isOnLineTxt => type == 0 && bookUrl.startsWith('http');

  // ── 类型判定（legado `BookType` 位掩码 vs 本应用 0..4 编号的兼容层）──
  //
  // 本应用的历史编号：0 文本 / 1 音频 / 2 图片 / 3 文件 / 4 视频；
  // legado 是位掩码：4 视频 / 8 文本 / 32 音频 / 64 图片 / 128 文件源。
  // 书源仍可能用 `bookSourceType` 编号落库，故两个口径都认。
  bool _hasBit(int bit) => (type & bit) == bit;

  /// 随书源变化的媒体类型位：4 视频 / 8 文本 / 32 音频 / 64 图片 / 128 文件源。
  static const int _mediaTypeBits = 4 | 8 | 32 | 64 | 128;

  /// 与书源无关的书籍状态位：16 更新失败 / 256 本地 / 512 压缩包 /
  /// 1024 未入书架的临时阅读。整值赋值会把这些标记一起清掉。
  static const int _stateTypeBits = 16 | 256 | 512 | 1024;

  /// 应用书源媒体类型（legado `BookSource.getBookType()`）：只替换媒体位，
  /// 保留 local/archive/updateError/notShelf 等状态位。
  void applySourceTypeMask(int mask) {
    type = (type & _stateTypeBits) | (mask & _mediaTypeBits);
  }

  /// 文件类书源（legado `Book.isWebFile`）。
  bool get isWebFileBook => type == 3 || _hasBit(128);

  /// 本地书来源标记（legado `BookType.localTag`）。
  static const String kLocalOriginTag = 'loc_book';

  /// WebDAV 本地来源前缀（legado `BookType.webDavTag`）。
  static const String kWebDavOriginTag = 'webDav::';

  /// 本地书（legado `Book.isLocal`）：type==0 看来源标记，其余看 local 位。
  bool get isLocalBook {
    final o = origin ?? '';
    if (type == 0) {
      return o == kLocalOriginTag || o.startsWith(kWebDavOriginTag);
    }
    return _hasBit(256);
  }

  /// 在线文本（legado `Book.isOnLineTxt`：text 位且**非本地**）。
  ///
  /// type==0 的历史库存在本地书里同样常见，只看 URL scheme 会把
  /// `loc_book`/`webDav::` 来源的书误判成在线文本走正文抓取。
  bool get isOnLineTxtBook =>
      !isLocalBook && (type == 0 ? bookUrl.startsWith('http') : _hasBit(8));

  /// 有声书（legado `Book.isAudio`）。
  bool get isAudioBook => type == 1 || _hasBit(32);

  /// 视频书（legado `Book.isVideo`）。
  bool get isVideoBook => type == 4 || _hasBit(4);
}
