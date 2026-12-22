/// 书源图片字节解码（legado ImageUtils.decode）：封面走
/// `BookSource.coverDecodeJs`，正文插图走 `ContentRule.imageDecode`。
///
/// core 图片缓存层不依赖 features 层：启动期由 splash 注入
/// [ShuyuanImageDecodeHooks]（[register]），图片下载完成后在此按源规则
/// 解码原始字节。脚本绑定对齐 legado：
/// - `result`：原始字节的 JS 数字数组（可下标读写、可 `.length`）；
/// - `src`：图片地址；
/// - `book`：书目对象（图片缓存层无书目上下文，legado 封面分支同样传 null）。
///
/// 返回值按 legado「脚本结果即 ByteArray」还原：走**结构化**求值通道
///（[JsEngine.evalStructuredChecked]），只接受真正的数组完成值，逐项校验
/// 是 [-128, 255] 的整数后转字节。返回字符串（含 `1,2,255` 这类数字串）、
/// 对象、越界值一律算解码失败（legado 的 `as ByteArray` 同样会失败），
/// 返回 null，由图片加载层按失败处理并进入重试/逐出路径（审计 F29-03）。
library;

import 'dart:typed_data';

import '../../../core/models/plugin_config.dart';
import '../../../core/utils/app_log.dart';
import '../model/book_source.dart';
import '../model/xiaoshuo_book.dart';
import '../shuyuan_adapter.dart';
import 'js_engine.dart';
import 'source_context.dart';

class ShuyuanImageDecoder {
  /// 注册到 core 层钩子（启动期调用一次）。
  static void register() {
    ShuyuanImageDecodeHooks.coverResolver = decodeCover;
    ShuyuanImageDecodeHooks.contentResolver = decodeContent;
    ShuyuanImageDecodeHooks.contentApplies = contentApplies;
    ShuyuanImageDecodeHooks.identityFor = identityFor;
  }

  /// 源是否声明 `ruleContent.imageDecode`（core 层缓冲/流式门控）。
  /// 直接读模型字段而不调 `getContentRule()`——后者会懒建规则对象，
  /// 把「未声明任何正文规则」的源误变成有规则。
  static bool contentApplies(PluginConfig config) {
    if (!config.isShuyuanSource) return false;
    final rule = _bookSourceFor(config)?.ruleContent?.imageDecode;
    return rule != null && rule.trim().isNotEmpty;
  }

  static final Map<String, (Object, XiaoshuoBookSource)> _cache = {};

  /// 源最近一次正文解析用的书目（legado `ImageUtils.decode` 的 `book` 绑定：
  /// 正文插图路径把当前 Book 传给脚本，脚本按 `book.name`/`book.variable`
  /// 等分支解密）。
  ///
  /// 图片解码发生在展示期，拿不到解析期的书目上下文，故按源记最近一本；
  /// 同源同时只读多本时可能取到最近打开的一本，仅脚本读 `book.*` 时可见
  /// （旧实现恒为 null，这类分支必然走错）。
  static final Map<String, XiaoshuoBook> _activeBooks = {};

  /// 与 [_activeBooks] 配套的当前章节地址（图片缓存键的身份之一）。
  static final Map<String, String> _activeChapterUrls = {};

  /// 记录某源当前解析的书目与章节（正文/漫画取图入口调用）。
  ///
  /// [book] 为 null 时清空该源的记录：宁可没有身份（按 URL 共享缓存，行为
  /// 等同旧版），也不能让上一本书的身份继续生效。章节地址缺省时沿用上一次
  ///（同一章的连续图片请求不会各清一次）。
  static void rememberActiveBook(String configId, XiaoshuoBook? book,
      {String? chapterUrl}) {
    if (book == null) {
      _activeBooks.remove(configId);
      _activeChapterUrls.remove(configId);
      return;
    }
    _activeBooks[configId] = book;
    if (chapterUrl != null && chapterUrl.isNotEmpty) {
      _activeChapterUrls[configId] = chapterUrl;
    }
    if (_activeBooks.length > 16) {
      _activeBooks.remove(_activeBooks.keys.first);
    }
  }

  /// 当前解码身份：`bookUrl\u0000chapterUrl`；没有书记录时返回 null。
  ///
  /// 只给 core 图片层做缓存键隔离用，不做安全边界判断（真正的 `book` 绑定
  /// 仍由 [_bookBinding] 取同一份快照）。
  static String? identityFor(PluginConfig config) {
    final book = _activeBooks[config.id];
    if (book == null || book.bookUrl.isEmpty) return null;
    final chapter = _activeChapterUrls[config.id] ?? '';
    return '${book.bookUrl}\u0000$chapter';
  }

  /// 供源页面桥接绑定 `book`：与图片解码共用同一份「当前书」快照。
  static Map<String, dynamic>? bookBindingFor(PluginConfig config) =>
      _bookBinding(config);

  /// 当前登记的「书目实体」与章节地址（页面桥/内嵌脚本动作取当前书、章
  /// 的完整对象用；审计 §178 R60-01/R60-03）。
  static XiaoshuoBook? activeBookFor(PluginConfig config) =>
      _activeBooks[config.id];

  /// 当前登记的书目对应章节地址（无登记返回 null）。
  static String? activeChapterUrlFor(PluginConfig config) =>
      _activeChapterUrls[config.id];

  /// `book` 绑定值：字段镜像对齐 legado Book 实体常用面；无记录返回 null。
  static Map<String, dynamic>? _bookBinding(PluginConfig config) {
    final book = _activeBooks[config.id];
    if (book == null) return null;
    return <String, dynamic>{
      'name': book.name,
      'author': book.author,
      'bookUrl': book.bookUrl,
      'intro': book.intro ?? '',
      'kind': book.kind ?? '',
      'coverUrl': book.coverUrl ?? '',
      'lastChapter': book.lastChapter ?? '',
      'tocUrl': book.tocUrl ?? '',
      'wordCount': book.wordCount ?? '',
      'origin': book.origin ?? '',
      'originName': book.originName ?? '',
      'type': book.type,
      'variable': book.variable ?? '',
    };
  }

  static XiaoshuoBookSource? _bookSourceFor(PluginConfig config) {
    final raw = config.selectors?['xiaoshuo'];
    if (raw is! Map<String, dynamic>) return null;
    final cached = _cache[config.id];
    if (cached != null && identical(cached.$1, raw)) return cached.$2;
    try {
      final source = ShuyuanAdapter.fromPluginConfig(config);
      if (source == null) return null;
      final bookSource = source.toBookSource();
      _cache[config.id] = (raw, bookSource);
      return bookSource;
    } catch (_) {
      return null;
    }
  }

  /// 封面字节解码：[bytes] 原样返回表示未声明规则；null 表示解码失败。
  static Uint8List? decodeCover(
    PluginConfig config,
    String url,
    Uint8List bytes,
  ) {
    if (!config.isShuyuanSource) return bytes;
    final source = _bookSourceFor(config);
    final rule = source?.coverDecodeJs;
    if (source == null || rule == null || rule.trim().isEmpty) return bytes;
    try {
      final engine = JsEngine.forSource(config.id);
      // 与 header 求值同款临时上下文：封面解码脚本可能读取 source 字段与
      // jsLib，也可能走 java.* 桥；登录覆盖层（Cookie + 登录头）按持久化注入。
      final ctx = ShuyuanSourceContext(config.id)..bindSource(source);
      ShuyuanSourceContext.seedPersistedAuth(ctx);
      final out = ShuyuanSourceContext.run(ctx, () {
        return engine.evalStructuredChecked(rule, bindings: <String, dynamic>{
          'result': <int>[for (final b in bytes) b],
          'src': url,
          'book': null,
        });
      });
      if (out.failed) {
        AppLog.instance.w('[书源封面] coverDecodeJs 执行异常: '
            '源=${source.bookSourceName} url=$url → ${out.error}');
        return null;
      }
      final decoded = bytesFromStructured(out.value);
      if (decoded == null) {
        AppLog.instance.w('[书源封面] coverDecodeJs 未返回字节数组: '
            '源=${source.bookSourceName} url=$url');
      }
      return decoded;
    } catch (e) {
      AppLog.instance.w('[书源封面] coverDecodeJs 执行异常: '
          '源=${source.bookSourceName} url=$url → $e');
      return null;
    }
  }

  /// 正文插图字节解码（legado `ContentRule.imageDecode`）：绑定
  /// `result`（原始字节的 JS 数字数组）/`src`/`book`（源最近一次正文解析
  /// 的书目快照，见 [rememberActiveBook]）；返回字节数组为解码结果，
  /// 未声明规则原样返回，其余/异常按解码失败返回 null。
  static Uint8List? decodeContent(
    PluginConfig config,
    String url,
    Uint8List bytes,
  ) {
    if (!config.isShuyuanSource) return bytes;
    final source = _bookSourceFor(config);
    final rule = source?.ruleContent?.imageDecode;
    if (source == null || rule == null || rule.trim().isEmpty) return bytes;
    try {
      final engine = JsEngine.forSource(config.id);
      final ctx = ShuyuanSourceContext(config.id)..bindSource(source);
      ShuyuanSourceContext.seedPersistedAuth(ctx);
      final out = ShuyuanSourceContext.run(ctx, () {
        return engine.evalStructuredChecked(rule, bindings: <String, dynamic>{
          'result': <int>[for (final b in bytes) b],
          'src': url,
          // legado 正文插图路径把当前 Book 传给脚本（封面分支恒 null）。
          'book': _bookBinding(config),
        });
      });
      if (out.failed) {
        AppLog.instance.w('[书源图片] imageDecode 执行异常: '
            '源=${source.bookSourceName} url=$url → ${out.error}');
        return null;
      }
      final decoded = bytesFromStructured(out.value);
      if (decoded == null) {
        AppLog.instance.w('[书源图片] imageDecode 未返回字节数组: '
            '源=${source.bookSourceName} url=$url');
      }
      return decoded;
    } catch (e) {
      AppLog.instance.w('[书源图片] imageDecode 执行异常: '
          '源=${source.bookSourceName} url=$url → $e');
      return null;
    }
  }

  /// 结构化完成值 → 图片字节（legado `ImageUtils.decode` 的 `as ByteArray`）。
  ///
  /// 只接受真正的数组：脚本返回字符串（含 `1,2,255` 这类数字串）、对象或
  /// null 都算解码失败。逐项校验落在 Java byte 的取值范围 [-128, 255]
  /// （ByteArray 有符号，负值按 `& 0xFF` 还原；越界或小数一律失败），不再
  /// 把任意数字文本当字节数组（审计 F29-03）。
  static Uint8List? bytesFromStructured(Object? value) {
    if (value is! List) return null;
    final out = Uint8List(value.length);
    for (var i = 0; i < value.length; i++) {
      final item = value[i];
      int v;
      if (item is int) {
        v = item;
      } else if (item is double && item == item.truncateToDouble()) {
        v = item.toInt();
      } else {
        return null;
      }
      if (v < -128 || v > 255) return null;
      out[i] = v & 0xFF;
    }
    return out;
  }
}
