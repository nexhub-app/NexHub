/// legado 注入对象（cookie/source/book/cache）的宿主上下文。
///
/// 同步沙箱约定（与 java.* 桥一致）：读走种子——eval 前把上下文快照经
/// `__shuyuanCtx` 绑定注入；写走排空——eval 后统一回写本对象并持久化。
///
/// - `cookie`：per-source cookie **覆盖层**（书源命名空间隔离，见登录三通道
///   设计）；请求时由 AnalyzeUrl 按 host 匹配合并进 Cookie 头，不写全局罐。
/// - `source`：书源标识（getKey=bookSourceUrl）、源变量、登录信息/头。
/// - `book`：书目变量（XiaoshuoBook.variableMap 的 JS 通道）与书目字段快照。
/// - `cache`：CacheManager 等效物，会话级（进程内存），get/put/delete。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:koni_archive/io.dart';
import 'package:meta/meta.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/download/download_settings.dart';
import '../../../core/novel/reader_config_bridge.dart';
import '../../../core/scraper/http_fetcher.dart';
import '../../../core/utils/app_log.dart';
import 'analyze_url.dart';
import 'analyze_rule.dart';
import 'charset_registry.dart';
import 'concurrent_rate_limiter.dart';
import 'java_extensions.dart';
import 'js_engine.dart';
import '../model/xiaoshuo_book.dart';
import 'webview_fetcher.dart';
import '../model/book_source.dart';
import '../source_prefs_shard.dart';
import '../shuyuan_variable_store.dart';
import '../shuyuan_explore_kinds_store.dart';

/// 一次待结算的重放调用（RJ02）：脚本里第 [seq] 次宿主调用，属于
/// [kind]（`ajax` / `webview`），键为 [key]（与对应 pending 队列同一口径）。
class ShuyuanReplayStep {
  const ShuyuanReplayStep(this.seq, this.kind, this.key);

  final int seq;
  final String kind;
  final String key;
}

/// 一段同类重放待办（RJ02）：[kind] 为 `ajax` 或 `webview`，[keys] 是本段
/// 要结算的键，交给对应的 settle 一次性处理（段内保留原有批量语义）。
class ShuyuanReplaySegment {
  ShuyuanReplaySegment(this.kind, this.keys);

  final String kind;
  final Set<String> keys;
}

/// 登录表单脚本回传事件：按脚本调用顺序保存 `java.upLoginData` 的
/// reset（`null` → 重置为行默认值）与增量（键值表），避免两类载荷分开
/// 存放后丢失先后次序（§156 R40-05）。
class ShuyuanLoginFormPush {
  const ShuyuanLoginFormPush.reset() : delta = null;
  const ShuyuanLoginFormPush.delta(Map<String, String> this.delta);

  /// null = 整表重置；非 null = 增量。
  final Map<String, String>? delta;

  bool get isReset => delta == null;
}

class ShuyuanSourceContext {
  ShuyuanSourceContext(this.sourceId) {
    // 宿主实时阅读/主题配置：由阅读器写入 [ReaderConfigBridge]，新建上下文
    // 自动继承（java.getReadBookConfig 等的数据源）。
    final read = ReaderConfigBridge.readConfigJson;
    if (read.isNotEmpty) readConfigJson = read;
    final theme = ReaderConfigBridge.themeConfigJson;
    if (theme.isNotEmpty) themeConfigJson = theme;
    final mode = ReaderConfigBridge.themeMode;
    if (mode.isNotEmpty) themeMode = mode;
  }

  final String sourceId;

  /// 书源地址（legado `source.key` / `BookSource.getKey`）。
  /// `sourceId` 是本应用的内部主键，脚本里 `source.key` 需要的是书源 URL。
  String bookSourceUrl = '';

  /// legado `source.<field>` 只读属性快照（bookSourceName/Comment/Type/
  /// header/loginUrl 等）。脚本里 `source.bookSourceComment`（共享签名代
  /// 码）、`source.loginUrl` 等用法直接读配置字段。
  final Map<String, dynamic> sourceMeta = {};

  /// 装填源上下文：源 URL + jsLib + `source.<field>` 属性快照。
  void bindSource(XiaoshuoBookSource bs) {
    bookSourceUrl = bs.bookSourceUrl;
    jsLib = bs.jsLib ?? '';
    cookieJarEnabled = bs.enabledCookieJar;
    // 源 header 助手 `source.getHeaderMap()` 未传 userAgent 时的默认 UA
    //（legado 由调用方传 currentSettings.userAgent；审计 §127.3.5）。
    String defaultUserAgent = '';
    try {
      defaultUserAgent = HttpFetcher.instance.userAgentForUrl(bs.bookSourceUrl);
    } catch (_) {}
    sourceMeta
      ..clear()
      ..addAll(<String, dynamic>{
        'bookSourceUrl': bs.bookSourceUrl,
        'bookSourceName': bs.bookSourceName,
        'defaultUserAgent': defaultUserAgent,
        'bookSourceGroup': bs.bookSourceGroup ?? '',
        'bookSourceType': bs.bookSourceType,
        'bookSourceComment': bs.bookSourceComment ?? '',
        'header': bs.header ?? '',
        'loginUrl': bs.loginUrl ?? '',
        'jsLib': bs.jsLib ?? '',
        'customOrder': bs.customOrder,
        'lastUpdateTime': bs.lastUpdateTime,
        'weight': bs.weight,
        // E7：脚本可读的其余源字段（封面解密 JS、并发率、搜索/发现/详情
        // 规则串、段评规则等）。缺失字段在 JS 侧回落空串。
        'coverDecodeJs': bs.coverDecodeJs ?? '',
        'concurrentRate': bs.concurrentRate ?? '',
        'searchUrl': bs.searchUrl ?? '',
        'exploreUrl': bs.exploreUrl ?? '',
        'bookUrlPattern': bs.bookUrlPattern ?? '',
        'enabledCookieJar': bs.enabledCookieJar,
        'ruleReview': bs.ruleReview == null ? '' : jsonEncode(bs.ruleReview),
      });
    // 页面宿主回取要按同一份源配置另建内层实例，留一份引用。
    boundSource = bs;
    // 无保存登录值时按 loginUi 默认值自举（legado BaseSource.getLoginInfoMap）：
    // 纯 JSON 形态在这里同步完成，脚本形态由 ensureLoginInfoBootstrapped 异步求值。
    _bootstrapLoginInfoFromPureUi();
  }

  /// 最近一次 [bindSource] 装填的源配置。
  XiaoshuoBookSource? boundSource;

  /// 解析当下生效的缺省 UA（§190 R69-01）。
  ///
  /// 对齐 legado 在调用期传 `cacheSettingsGateway.currentSettings.userAgent`，
  /// 而非 bindSource 时按源主页固化的种子：每次 JS 求值 / WebView 重放都
  /// 按目标 URL 实时取 `userAgentForUrl`（全局默认 UA → 宿主级覆盖 → 该
  /// host 的指纹档案 UA）。[url] 为空时回退源主页；再为空返回空串。
  String resolveDefaultUserAgent({String? url}) {
    final target = (url != null && url.isNotEmpty) ? url : bookSourceUrl;
    if (target.isEmpty) return '';
    try {
      return HttpFetcher.instance.userAgentForUrl(target);
    } catch (_) {
      return '';
    }
  }

  /// 登录信息默认值自举是否已尝试（避免每次读取重复求值 loginUi）。
  bool _loginBootstrapTried = false;

  /// 纯 JSON / 数组形态 loginUi 的同步自举（脚本形态跳过）。
  void _bootstrapLoginInfoFromPureUi() {
    if (loginInfo.isNotEmpty || _loginBootstrapTried) return;
    final rawUi = boundSource?.loginUi;
    if (rawUi == null) return;
    final text = rawUi.trim();
    if (text.isEmpty) return;
    final lower = text.toLowerCase();
    if (text.startsWith('@js:') || lower.startsWith('<js>')) return;
    _loginBootstrapTried = true;
    _applyLoginUiDefaults(rawUi);
  }

  /// legado `BaseSource.getLoginInfoMap` 自举（§153 R38-05）：无已保存登录
  /// 信息且源声明了 loginUi 时，按 loginUi 的 `@js:`/`<js>` 脚本（以 loginJs
  /// 为前缀）或纯 JSON 求值出 RowUi 数组，过滤 `button` 行后取
  /// `{name: default ?: ""}`，非空则写入并落库。
  ///
  /// 调用点：解析入口 / 页面脚本桥 / `loginCheckJs` 求值前 / 登录对话框打开时。
  Future<void> ensureLoginInfoBootstrapped() async {
    if (loginInfo.isNotEmpty || _loginBootstrapTried) return;
    final bs = boundSource;
    final rawUi = bs?.loginUi;
    if (bs == null || rawUi == null || rawUi.trim().isEmpty) return;
    final text = rawUi.trim();
    final lower = text.toLowerCase();
    if (!text.startsWith('@js:') && !lower.startsWith('<js>')) {
      _loginBootstrapTried = true;
      _applyLoginUiDefaults(rawUi);
      return;
    }
    _loginBootstrapTried = true;
    try {
      final jsRaw = bs.loginUrl ?? '';
      final jsLower = jsRaw.toLowerCase();
      var loginJs = jsRaw;
      if (jsRaw.startsWith('@js:')) {
        loginJs = jsRaw.substring(4);
      } else if (jsLower.startsWith('<js>')) {
        final end = jsRaw.lastIndexOf('<');
        loginJs = end > 4 ? jsRaw.substring(4, end) : jsRaw.substring(4);
      }
      final code = text.startsWith('@js:')
          ? text.substring(4)
          : (() {
              final end = text.lastIndexOf('<');
              return end > 4 ? text.substring(4, end) : text.substring(4);
            })();
      final engine = JsEngine.forSource(sourceId);
      final out = run(
        this,
        () => engine.eval(
          loginJs.trim().isEmpty ? code : '$loginJs\n$code',
          bindings: <String, dynamic>{'result': <String, String>{}},
        ),
      );
      _applyLoginUiDefaults(out);
    } catch (_) {
      // loginUi 脚本求值失败按无默认值处理（不阻断主流程）。
    }
  }

  /// 把 loginUi 求值结果（JSON 字符串或数组）按基准口径转成默认登录信息。
  void _applyLoginUiDefaults(Object? ui) {
    Object? decoded = ui;
    if (decoded is String) {
      final t = decoded.trim();
      if (t.isEmpty) return;
      try {
        decoded = jsonDecode(t);
      } catch (_) {
        return;
      }
    }
    if (decoded is! List) return;
    final defaults = <String, String>{};
    for (final item in decoded) {
      if (item is! Map) continue;
      final type = '${item['type'] ?? 'text'}'.trim().toLowerCase();
      if (type == 'button') continue;
      final name = '${item['name'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      defaults[name] = item['default'] == null ? '' : '${item['default']}';
    }
    if (defaults.isEmpty) return;
    loginInfo
      ..clear()
      ..addAll(defaults);
    loginDirty = true;
  }

  /// per-source cookie 覆盖层：键 = `host\u0001path\u0001name`（RFC 6265 的
  /// 身份三元组），值 = {value, host, name, path?, secure?, expires?, s?}。
  /// setCookie/removeCookie 写这里；AnalyzeUrl 按 host 后缀匹配合并进
  /// Cookie 请求头（读合并不写回全局罐——三通道隔离红线）。
  ///
  /// 旧实现只按 name 定键：同一源同时访问两个 host 且都用同名会话时，后写的
  /// 覆盖前一个，请求 A 站会带上 B 站的会话（审计 §85）。
  final Map<String, Map<String, String>> cookies = {};

  /// Cookie 覆盖层键：域名 + 路径 + 名字。
  static String cookieKeyOf(String host, String path, String name) =>
      '${host.toLowerCase().trim()}\u0001${path.trim()}\u0001${name.trim()}';

  /// 条目名（新增条目写 `name` 字段；旧条目从 `name\u0001path\u0001name`
  /// 之外的 name-only 键回退，兼容未迁移的落盘数据）。
  static String cookieNameOf(String key, Map<String, String> meta) {
    final stored = meta['name'];
    if (stored != null && stored.isNotEmpty) return stored;
    final parts = key.split('\u0001');
    return parts.length >= 3 ? parts[2] : key;
  }

  /// 找同 (host, name) 的已有条目键（脚本只给 `name=value`，路径未知时沿用
  /// 既有条目的属性，不新造一条重复 cookie）。
  String? _findCookieKey(String host, String name) {
    for (final e in cookies.entries) {
      if ((e.value['host'] ?? '') == host &&
          cookieNameOf(e.key, e.value) == name) {
        return e.key;
      }
    }
    return null;
  }

  /// 按 (host, name) 取条目元数据（键是三元组，测试与诊断用，不参与主链路）。
  @visibleForTesting
  Map<String, String>? cookieEntryOf(String host, String name) {
    final key = _findCookieKey(host.toLowerCase().trim(), name);
    return key == null ? null : cookies[key];
  }

  /// 先精确 host，再按域后缀兼容：WebView / 登录头报的 host 是请求域，条目
  /// 记的可能是响应声明的父域，不兼容会留下两条同名 cookie。
  String? _findCookieKeyForHost(String host, String name) {
    final exact = _findCookieKey(host, name);
    if (exact != null) return exact;
    for (final e in cookies.entries) {
      if (cookieNameOf(e.key, e.value) != name) continue;
      final stored = (e.value['host'] ?? '').toLowerCase().trim();
      if (stored.isEmpty) continue;
      if (hostMatches(stored, host) || hostMatches(host, stored)) return e.key;
    }
    return null;
  }

  /// 已做过 412 根域种子 Cookie 预处理的站点根（URL 形态，按上下文去重）。
  /// 不随阶段缓存清空：Cookie 已落库，后续阶段不会再次触发 412。
  final Set<String> cookiePrimedRoots = <String>{};

  /// source.putLoginInfo/getLoginInfoMap。
  ///
  /// 与 legado `BaseSource.putLoginInfo` 对齐：**持久化**。旧实现只驻内存，
  /// 进程重启后登录表单值清空、`loginCheckJs` 判未登录，用户被迫重填。
  final Map<String, String> loginInfo = {};

  /// source.putLoginHeader/getLoginHeaderMap（登录请求头，随请求合并）。
  /// 同样持久化（非 Cookie 的 `Authorization`/token 靠它跨重启生效）。
  final Map<String, String> loginHeader = {};

  /// legado `getLoginHeader()` 的原样字符串（书源可写入非 JSON 私有格式，
  /// 例如以 `#` 前缀区分命名空间，由脚本自行解析）。
  String loginHeaderRaw = '';

  /// 登录信息/登录头有写（需持久化）。
  bool loginDirty = false;

  /// source 变量（ShuyuanVariableStore 的内存镜像，排空时持久化）。
  final Map<String, String> sourceVars = {};

  /// 请求级临时源变量（legado `BaseSource.setTemporaryVariable`，审计 M18）：
  /// 首页模块 args 在进入发现请求前覆盖到这层、`getVariable()` 优先读它、
  /// 请求结束由宿主恢复——不落持久源变量存储。键为 null 值的条目表示
  /// 「屏蔽持久值」（legado 临时值为空串时 getVariable 返回空串）。
  final Map<String, String> temporaryVars = {};
  Map<String, String>? _temporaryVarsBackup;

  /// book 变量（XiaoshuoBook.variableMap 的镜像，按当前书回写）。
  final Map<String, String> bookVars = {};

  /// 当前解析阶段的截止时间（由 resolver 在每阶段开头登记）。
  ///
  /// 用途：loginCheck 的安全阀与规则 JS 的求值中断都要和「所在阶段还剩多少
  /// 预算」共享同一截止语义，而不是各自拍一个独立超时（审计 U29-18/R29-12）。
  DateTime? phaseDeadline;

  /// 协作取消探针（审计 U32）：解析入口在「可取消的调用」（如跨源搜索）
  /// 上设置，[AnalyzeUrl] 在等待响应期间轮询它，返回 true 即取消在飞请求。
  /// 放在上下文里是因为 ctx 随 Zone 传到最底层的 AnalyzeUrl，不必逐层传参。
  bool Function()? cancelProbe;

  /// 确定性重放的时间锚点（毫秒时间戳）。
  ///
  /// 同一阶段的重放轮里，脚本里的 `Date.now()` 必须返回同一个值：否则
  /// 以时间戳拼请求头/签名的源每轮都会生成新请求键，缓存永不命中，
  /// 重放跑到轮次上限也收敛不了（实测正文反复发起同类请求）。
  /// legado 的 `java.ajax` 是同步桥，一次求值只发一次请求，不存在这个问题。
  ///
  /// 由 [beginReplayAnchor] 在每阶段开头登记；[clearStageCaches] 会清空，
  /// 保证跨阶段仍用真实时间（token 过期等判断不受影响）。
  int? replayAnchorMs;

  /// 阶段开始：登记本轮重放的时间锚点（取真实当前时间）。
  void beginReplayAnchor() {
    replayAnchorMs = DateTime.now().millisecondsSinceEpoch;
  }

  /// 本轮 `book.putVariable(k, null)` / `book.variable = {...}` 删除的键
  /// （宿主回写时按此集合真删，不能只按现存键补写）。
  final Set<String> bookVarsDeleted = <String>{};

  /// 取走并清空书变量删除集。
  Set<String> takeBookVarsDeleted() {
    if (bookVarsDeleted.isEmpty) return const {};
    final taken = Set<String>.from(bookVarsDeleted);
    bookVarsDeleted.clear();
    return taken;
  }

  /// 书级大变量快照（legado `putBigVariable`：≥10000 字符不进 variableMap）。
  final Map<String, String> bookBigVars = {};

  /// 本轮 `book.putBigVariable(k, null)` 删除的键。
  final Set<String> bookBigVarsDeleted = <String>{};

  /// 书目字段快照（book.name/author/bookUrl 等直读）。
  final Map<String, String> bookInfo = {};

  /// 本轮脚本显式写过的书字段（legado：回写按「字段是否被 setter 触碰」判定，
  /// 不是按值是否非空——脚本把字段显式清空也必须落到实体上）。
  final Set<String> bookInfoTouched = <String>{};

  /// 本阶段由调用方（阅读器）经 vars 显式传入的阅读进度字段
  /// （`durChapterIndex`/`durChapterTitle`）。
  ///
  /// 书实体只保存目录/详情阶段的值，规则求值每轮都拿实体快照重播种，
  /// 会把 vars 传入的当前进度覆盖成 0/空串——脚本读 `book.durChapterIndex`
  /// 永远读不到阅读器所处章节。这两个键以 vars 为准，实体快照不覆盖。
  final Set<String> readerProgressKeys = <String>{};

  /// legado `AnalyzeRule` 的 book 绑定种子：把书目实体字段写入 [bookInfo]
  /// （字段面与 `java_extensions` 的 `__syBookProxy` 一致，脚本可读写）。
  ///
  /// 阅读进度以 [readerProgressKeys] 标记的调用方值为准——书实体只保存
  /// 目录/详情阶段的值，无条件回写会把当前章节覆盖成 0/空串。
  /// 规则求值与页面桥/内嵌脚本动作共用（审计 §178 R60-01/R60-03）。
  void seedBookInfo(XiaoshuoBook target) {
    final durIndex = readerProgressKeys.contains('durChapterIndex')
        ? bookInfo['durChapterIndex'] ?? '0'
        : '${target.durChapterIndex}';
    final durTitle = readerProgressKeys.contains('durChapterTitle')
        ? bookInfo['durChapterTitle'] ?? ''
        : target.durChapterTitle;
    bookInfo
      ..['name'] = target.name
      ..['author'] = target.author
      ..['bookUrl'] = target.bookUrl
      ..['intro'] = target.intro ?? ''
      ..['kind'] = target.kind ?? ''
      ..['coverUrl'] = target.coverUrl ?? ''
      ..['lastChapter'] = target.lastChapter ?? ''
      ..['tocUrl'] = target.tocUrl ?? ''
      ..['wordCount'] = target.wordCount ?? ''
      ..['type'] = '${target.type}'
      ..['origin'] = bookSourceUrl
      // legado Book 实体其余可读写字段（脚本按章修正进度、读 originName
      // 分支、写 latestChapterTitle 等都依赖它们）。
      ..['originName'] =
          '${sourceMeta['bookSourceName'] ?? target.originName ?? ''}'
      ..['originOrder'] = '${target.originOrder}'
      ..['fixedType'] = '${target.fixedType}'
      ..['totalChapterNum'] = '${target.totalChapterNum}'
      ..['latestChapterTitle'] =
          target.latestChapterTitle ?? target.lastChapter ?? ''
      ..['latestChapterTime'] = '${target.latestChapterTime}'
      ..['durChapterIndex'] = durIndex
      ..['durChapterTitle'] = durTitle
      ..['durChapterPos'] = '${target.durChapterPos}'
      ..['infoHtml'] = target.bookInfoHtml ?? ''
      ..['tocHtml'] = target.tocHtml ?? ''
      ..['group'] = target.group ?? ''
      ..['customTag'] = target.customTag ?? ''
      ..['customIntro'] = target.customIntro ?? ''
      ..['customCoverUrl'] = target.customCoverUrl ?? ''
      ..['reverseToc'] = '${target.reverseToc}'
      ..['canUpdate'] = '${target.canUpdate}';
  }

  /// cache 持久层（legado `CacheManager` 的数据库/ACache 层）：`put` 写入并
  /// 按源落盘，`deleteMemory` 不碰这一层。
  final Map<String, String> cache = {};

  /// cache 内存层（legado `CacheManager.memoryLruCache` 对等）：`put` 与
  /// `putMemory` 写入、`deleteMemory` 只清这层；不落盘、重启即空。按源分桶、
  /// 同进程内跨上下文共享（legado 是进程级内存缓存，这里不跨源共享，也不做
  /// 容量淘汰）。
  late final Map<String, String> cacheMemory =
      _cacheMemoryStore.putIfAbsent(sourceId, () => <String, String>{});

  /// `cache.put(key, byte[])` 的二进制条目（base64）：legado CacheManager
  /// 把 byte[] 与文本分表存储，`getByteArray` 读这里、`get` 读不到。
  final Map<String, String> cacheBytes = {};

  /// cache 条目到期时间（毫秒时间戳；无条目 = 永久）。legado `saveTime`
  /// 语义：0 → 永久，N 秒 → now + N*1000。
  final Map<String, int> cacheDeadlines = {};

  /// 排空时标记：cache 有写（需持久化）。
  bool cacheDirty = false;

  /// jsLib 预执行内容（书源 source.jsLib）——每引擎实例首次 eval 前执行，
  /// 定义的函数/变量对该源所有后续脚本可见（legado SharedJsScope 等效）。
  String jsLib = '';

  /// `source.refreshJSLib()` 请求（legado `SharedJsScope.remove(jsLib)`）：
  /// 下一轮 eval 前清除已应用标记、重新执行 jsLib。
  bool jsLibRefreshRequested = false;

  /// legado `BookSource.enabledCookieJar`：Cookie 罐总闸。关闭时覆盖层
  /// 不随请求发送，响应/WebView 回写的 Cookie 不落覆盖层。
  bool cookieJarEnabled = true;

  /// `java.getReadBookConfig()` / `getThemeConfig()` / `getThemeMode()` 的
  /// 实时值（JSON 串 / 模式名）。宿主无对应设置源时留空，预置脚本回落到
  /// legado 默认值（E9：能力通道已具备，当前无实时数据源）。
  String readConfigJson = '';
  String themeConfigJson = '';
  String themeMode = '';

  /// java.ajax 确定性重放缓存：完整 ajax URL（含 AnalyzeUrl 选项串）→
  /// 响应体。settle 循环抓取后写入，重放时脚本内 ajax 直出真数据。
  final Map<String, String> ajaxCache = {};

  /// 搜索条目上下文：bookUrl → 搜索响应条目（JSON Map）或 HTML 元素
  /// （API 返回的 URL 字段含 {{\$.field}} 模板时，详情/目录阶段
  /// AnalyzeUrl 求值的根）。
  final Map<String, Object> bookItemContext = {};

  /// 搜索/发现阶段 `@put:{k:rule}`、java.put 写入的变量：bookUrl → {k: v}。
  /// legado 这些变量存在书对象的 variableMap 上随书走；NexHub 各阶段只传
  /// bookUrl，故按书暂存，详情/目录/正文阶段注入书的 variableMap 后
  /// `@get:{k}` / java.get 才能取到（如宜搜的 gid/nid 签名参数）。
  final Map<String, Map<String, String>> bookItemVars = {};

  /// 本轮 eval 中脚本发起、尚未满足的 ajax 请求（settle 循环抓取队列）。
  final List<String> ajaxPending = <String>[];

  /// 本轮重放的调用顺序：按 JS 侧 op 的跨类别单调序号登记，
  /// 收 ajax / webview / interactive（浏览器 await 与验证码）三类。
  /// settle 据此**分段**结算，避免「脚本先 webView 后 ajax、宿主却先抓
  /// ajax」的跨类别重排；段内仍是原有批量语义（同批并发、逐条串行）。
  final List<ShuyuanReplayStep> replayOrder = <ShuyuanReplayStep>[];

  /// 登记一次重放待办：同一 [kind]+[key] 只保留首次出现位置（ajax 与
  /// ajaxBytes 同键按并集抓一次），并按 [seq] 保持有序（缺序号时追加）。
  ///
  /// `startBrowser`（`kindBrowserOpens`）不登记：它只在事件回调阶段执行、
  /// 且没有稳定的键，仍统一放在最后处理（见 [replaySegments]）。
  void _markReplayOrder(int? seq, String kind, String key) {
    if (key.isEmpty) return;
    for (final e in replayOrder) {
      if (e.kind == kind && e.key == key) return;
    }
    final step = ShuyuanReplayStep(seq ?? 0, kind, key);
    if (seq == null ||
        replayOrder.isEmpty ||
        replayOrder.last.seq <= step.seq) {
      replayOrder.add(step);
      return;
    }
    var i = replayOrder.length;
    while (i > 0 && replayOrder[i - 1].seq > step.seq) {
      i--;
    }
    replayOrder.insert(i, step);
  }

  /// op 记录里的跨类别单调序号（JS 预置脚本写入，见 `syNextOpSeq`）。
  static int? _opSeqOf(Map<dynamic, dynamic> op) {
    final n = op['n'];
    if (n is int) return n;
    if (n is num) return n.toInt();
    return int.tryParse(n?.toString() ?? '');
  }

  /// 把本轮待办按「脚本调用顺序」切成同类相邻段。
  ///
  /// 顺序来源是 [replayOrder]；同一 key 的 ajax / ajaxBytes 已合并。
  /// 序列里没有的待办键按「ajax → webview → interactive」追加在末尾，
  /// 等价于改造前行为，保证任何情况下都不会漏抓。
  List<ShuyuanReplaySegment> replaySegments() {
    final ajaxKeys = <String>{
      ...ajaxPending,
      ...ajaxBytesPending,
    };
    final webviewKeys = webviewPending.toSet();
    final fileOpKeys = fileOpPending.toSet();
    final interactiveKeys = <String>{
      ...browserAwaitPending,
      ...verificationPending,
    };
    final segs = <ShuyuanReplaySegment>[];
    final covered = <String>{};
    for (final step in replayOrder) {
      final live = switch (step.kind) {
        'webview' => webviewKeys.contains(step.key),
        'fileOp' => fileOpKeys.contains(step.key),
        'interactive' => interactiveKeys.contains(step.key),
        _ => ajaxKeys.contains(step.key),
      };
      if (!live) continue;
      final id = '${step.kind}\u0000${step.key}';
      if (!covered.add(id)) continue;
      if (segs.isNotEmpty && segs.last.kind == step.kind) {
        segs.last.keys.add(step.key);
      } else {
        segs.add(ShuyuanReplaySegment(step.kind, <String>{step.key}));
      }
    }
    final restAjax = [
      for (final k in ajaxKeys)
        if (!covered.contains('ajax\u0000$k')) k,
    ];
    if (restAjax.isNotEmpty) {
      segs.add(ShuyuanReplaySegment('ajax', restAjax.toSet()));
    }
    // fileOp 未登记序号时（历史队列残留）按本地同步运算补一段。
    final restFileOp = [
      for (final k in fileOpKeys)
        if (!covered.contains('fileOp\u0000$k')) k,
    ];
    if (restFileOp.isNotEmpty) {
      segs.add(ShuyuanReplaySegment('fileOp', restFileOp.toSet()));
    }
    final restWebview = [
      for (final k in webviewKeys)
        if (!covered.contains('webview\u0000$k')) k,
    ];
    if (restWebview.isNotEmpty) {
      segs.add(ShuyuanReplaySegment('webview', restWebview.toSet()));
    }
    final restInteractive = [
      for (final k in interactiveKeys)
        if (!covered.contains('interactive\u0000$k')) k,
    ];
    if (restInteractive.isNotEmpty) {
      segs.add(ShuyuanReplaySegment('interactive', restInteractive.toSet()));
    }
    return segs;
  }

  /// `java.ajax/connect/get/post/head` 的显式超时（毫秒）：请求键 → ms。
  /// settle 对该键发起真实请求时优先用脚本传入的 callTimeout/timeout；
  /// 未指定（ajax/connect 的 null）时用宿主默认。
  final Map<String, int> ajaxTimeouts = <String, int>{};

  /// 脚本 `Thread.sleep(ms)` 累积的等待：请求键 → ms。settle 在真正发起该
  /// 请求前等待这段时长（legado 是阻塞脚本线程，沙箱不能阻塞 isolate）。
  /// 覆盖 ajax 与 ajaxBytes（downloadFile/zip 读取的二进制请求同键）。
  final Map<String, int> ajaxDelays = <String, int>{};

  /// WebView 族（java.webView/webViewGetSource/webViewGetOverrideUrl）重放键
  /// → 脚本 sleep 毫秒（审计 R78-02）：settleWebview 真正加载前等待。
  final Map<String, int> webviewDelays = <String, int>{};

  /// 交互桥（verificationCode / browserAwait）重放键 → 脚本 sleep 毫秒
  /// （审计 R78-02）：对应的交互真正开始前等待。
  final Map<String, int> interactiveDelays = <String, int>{};

  /// fileOp（readTxtFile/getZip*Content/unArchiveFile 的解码/取条目）重放键
  /// → 脚本 sleep 毫秒（审计 R78-02）：宿主真正执行前等待。
  final Map<String, int> fileDelays = <String, int>{};

  /// 本次 settle 已等待的 sleep 累计（毫秒）：等待期间不计入重放截止预算，
  /// settleShuyuanReplay 结束时把该值计入 waited 归还（审计 R78-02）。
  int sleepWaitedMs = 0;

  /// 丢弃所有尚未被 settle 消费的 sleep 等待登记（每轮重放重置前调用）。
  void clearScriptDelays() {
    ajaxDelays.clear();
    webviewDelays.clear();
    interactiveDelays.clear();
    fileDelays.clear();
    sleepWaitedMs = 0;
  }

  /// 取走某键登记的等待时长（取后即清，重放/缓存命中不重复等待）。
  static int takeDelay(Map<String, int> delays, String key) =>
      delays.remove(key) ?? 0;

  /// 宿主侧落地脚本的阻塞等待：累加 [sleepWaitedMs] 供预算扣除，再真正等待。
  static Future<void> waitScriptDelay(
      ShuyuanSourceContext ctx, int ms) async {
    if (ms <= 0) return;
    ctx.sleepWaitedMs += ms;
    await Future<void>.delayed(Duration(milliseconds: ms));
  }

  /// 交互桥（验证码/浏览器/startBrowser）之前的等待：交互结算的 waited 已按
  /// 墙钟计时，这里不再累加 [sleepWaitedMs]（避免重复归还预算）。
  static Future<void> waitInteractiveDelay(int ms) async {
    if (ms <= 0) return;
    await Future<void>.delayed(Duration(milliseconds: ms));
  }

  /// 把「本次 settle 已等待的 sleep」从截止判断中扣除后的有效截止时间。
  DateTime? effectiveDeadline(DateTime? deadline) {
    if (deadline == null) return null;
    if (sleepWaitedMs <= 0) return deadline;
    return deadline.add(Duration(milliseconds: sleepWaitedMs));
  }

  /// `java.ajaxAll` 批请求的限流豁免集合：settle 发请求时跳过
  /// concurrentRate 门（legado 逐键透传 getStrResponseAwait(skipRateLimit)）。
  final Set<String> ajaxSkipRateLimit = <String>{};

  /// `java.ajaxAll` 批请求集合：settle 对这些键做有界并发（保序），
  /// 其余 `java.ajax` 保持注册顺序串行（同步桥语义）。
  final Set<String> ajaxBatch = <String>{};

  /// 批请求编号：请求键 → `ajaxAll/ajaxTestAll` 调用序号。legado 每次
  /// 批量调用是一次独立的 `mapAsync(threadCount)` 批次，批与批之间串行；
  /// 只有同编号的连续键才合并到同一个并发窗口。
  final Map<String, String> ajaxBatchIds = <String, String>{};

  /// `java.ajaxTestAll` 的测速键：失败项按 isTest 口径返回负 callTime，
  /// 不像普通批请求那样整批抛错。
  final Set<String> ajaxTestKeys = <String>{};

  /// `org.jsoup.Jsoup.connect(...).execute().bodyAsBytes()` 的重放缓存：
  /// 完整请求键 → 原始响应的 base64（不按文本解码，保留二进制密文）。
  /// 与 [ajaxCache] 同款增量推送（不进种子，防长目录 O(n²)）。
  final Map<String, String> ajaxBytesCache = <String, String>{};
  final List<String> ajaxBytesPending = <String>[];

  /// 响应元数据重放缓存：请求键 → `{code, url, headers}`（JSON）。
  /// `java.connect/get/post/head` 返回对象的 `code()/headers()/header()`/
  /// `cookies()`/`url()` 及 `.raw().request().url()` 都从它取值；与
  /// [ajaxCache] 同款增量推送，不进种子。
  final Map<String, String> ajaxMetaCache = <String, String>{};

  /// 发现页选项 action 请求宿主打开浏览器（java.startBrowser/openUrl）。
  final List<Map<String, String>> kindBrowserOpens = <Map<String, String>>[];

  /// java.open(name,url,title,origin) 请求队列（事件回调的登录/搜索/发现
  /// 入口）。由回调执行方在求值结束后排空并交给对应 UI 宿主。
  final List<Map<String, String>> openRequests = <Map<String, String>>[];

  /// `java.searchBook(key, searchTitle)` 请求（legado SourceLoginJsExtensions）：
  /// `key` = 关键字，`title` = 搜索范围（`书源名::bookSourceUrl`）。与
  /// [openRequests] 同生命周期，由调用方在求值结束后一并排空。
  final List<Map<String, String>> searchRequests = <Map<String, String>>[];

  /// `java.startBrowserAwait` 的确定性重放：键 → [url,title,refetch,html]；
  /// 宿主 settle 弹浏览器后把响应写入 [browserAwaitCache]（JSON 载荷）。
  final Map<String, List<String>> browserAwaitArgs = <String, List<String>>{};
  final List<String> browserAwaitPending = <String>[];
  final Map<String, String> browserAwaitCache = <String, String>{};

  /// `java.getVerificationCode`：键 → 图片 URL；输入值 → 缓存。
  final Map<String, String> verificationArgs = <String, String>{};
  final List<String> verificationPending = <String>[];
  final Map<String, String> verificationCodeCache = <String, String>{};

  /// 文件/归档族（unzipFile / getZipStringContent / readTxtFile 文本解码）
  /// 的本地运算待办与结果：运算键 → JSON 载荷/结果。settle 时同步执行
  /// （package:archive + fast_gbk），不占网络预算，结果供下一轮重放命中。
  final Map<String, String> fileOpArgs = <String, String>{};
  final List<String> fileOpPending = <String>[];
  final Map<String, String> fileOpResults = <String, String>{};

  /// 本阶段已打开过的 startBrowser 动作（url\ttitle\thtml），跨重放轮去重。
  final Set<String> browserOpened = <String>{};

  /// 发现页选项 action 请求刷新选项栏（java.refreshExplore/reLoginView）。
  bool kindRefreshRequested = false;

  /// 目录抓取前的 preUpdateJs 请求重新解析详情页以更新 tocUrl
  /// （legado AnalyzeRule.refreshTocUrl；目录地址定期更新的源依赖）。
  bool bookInfoRefreshRequested = false;

  /// `java.reGetBook()`（审计 T3）：preUpdateJs 内按书名/作者重新精确搜索
  /// 并改写 bookUrl 后重取详情。payload 携带脚本视角的书名/作者。
  bool reGetBookRequested = false;
  Map<String, dynamic>? reGetBookArgs;

  /// 发现页选项 action 请求复制文本（java.copyText）。
  final List<String> copiedTexts = <String>[];

  /// 补数回放期间的 toast 暂存。首轮 `java.ajax` 返回占位符会让脚本
  /// 走 catch 提示分支；legado 的 ajax 是阻塞真实请求，不存在这种中间
  /// 态，故中间轮提示不弹给用户，最终轮再统一放行。
  bool deferFeedback = false;
  final List<({String msg, bool long})> deferredToasts =
      <({String msg, bool long})>[];

  /// 结束暂存并送达最后一轮产生的 toast（中间轮的已在下一轮开始前清掉）。
  void flushDeferredToasts() {
    deferFeedback = false;
    if (deferredToasts.isEmpty) return;
    final sink = JavaFeedback.onToast;
    for (final t in deferredToasts) {
      if (sink != null) {
        sink(t.msg, long: t.long);
      } else {
        AppLog.instance.i('[书源toast] ${t.msg}');
      }
    }
    deferredToasts.clear();
  }

  /// 阶段级页面响应缓存：settle 重放会整段重跑 `_dispatch`，若不缓存，
  /// 同一页会被真实重复抓取 2–4 次（长目录尤其明显）。
  /// key = method|url|body|js|regex；每个解析阶段开始时 [clearStageCaches]。
  final Map<String, String> pageCache = <String, String>{};

  /// 页面缓存对应的最终 URL（重定向/WebView 渲染后地址）：settle 重放命中
  /// 缓存时恢复 `AnalyzeUrl.lastFinalUrl`，legado 的 `res.url`（列表解析基址、
  /// 相对链接解析、bookUrlPattern 匹配都依赖它）在重放中保持稳定。
  final Map<String, String> pageCacheFinalUrl = <String, String>{};

  /// 缓存响应的状态码/原因短语/响应头/原始字节。
  ///
  /// 命中缓存时只恢复正文会让 `lastStatusCode`/`lastResponseHeaders`/
  /// `lastResponseBytes` 沿用上一次请求的残留值——loginCheck 的
  /// `result.code()`、字节消费者（图片解密、`java.bytesToStr`）会读到别人的
  /// 响应。legado 的重放是「重跑」，这里按整份快照恢复。
  final Map<String, int> pageCacheStatus = <String, int>{};
  final Map<String, String> pageCacheMessage = <String, String>{};
  final Map<String, Map<String, List<String>>> pageCacheHeaders =
      <String, Map<String, List<String>>>{};
  final Map<String, Uint8List> pageCacheBytes = <String, Uint8List>{};

  /// 该响应是否由 30x 跟随而来（`Dio Response.isRedirect`）。
  ///
  /// 重放命中缓存时若不恢复，发生过重定向的响应会被当成直连响应，
  /// `bookUrlPattern` 与相对基址分支走错（legado 由 `priorResponse` 还原，
  /// 重放等价于重跑）。
  final Map<String, bool> pageCacheRedirect = <String, bool>{};

  /// 缓存容量按字符数封顶（UTF-16 下约 8MB），超限按插入序淘汰最旧，
  /// 避免长目录（200 页 × 每页几十 KB）把内存顶穿。
  static const int _pageCacheMaxChars = 4 * 1024 * 1024;
  int _pageCacheChars = 0;

  /// 写入页面缓存（单页过大不缓存；超容量淘汰最旧）。
  void pageCachePut(
    String key,
    String body, {
    String? finalUrl,
    int? statusCode,
    String? statusMessage,
    Map<String, List<String>>? headers,
    Uint8List? bytes,
    bool redirected = false,
  }) {
    if (body.length > _pageCacheMaxChars) return;
    final prev = pageCache.remove(key);
    if (prev != null) _pageCacheChars -= prev.length;
    pageCache[key] = body;
    _pageCacheChars += body.length;
    if (finalUrl != null && finalUrl.isNotEmpty) {
      pageCacheFinalUrl[key] = finalUrl;
    } else {
      pageCacheFinalUrl.remove(key);
    }
    if (statusCode != null) {
      pageCacheStatus[key] = statusCode;
    } else {
      pageCacheStatus.remove(key);
    }
    if (statusMessage != null && statusMessage.isNotEmpty) {
      pageCacheMessage[key] = statusMessage;
    } else {
      pageCacheMessage.remove(key);
    }
    if (headers != null && headers.isNotEmpty) {
      pageCacheHeaders[key] = headers;
    } else {
      pageCacheHeaders.remove(key);
    }
    if (bytes != null) {
      pageCacheBytes[key] = bytes;
    } else {
      pageCacheBytes.remove(key);
    }
    if (redirected) {
      pageCacheRedirect[key] = true;
    } else {
      pageCacheRedirect.remove(key);
    }
    while (_pageCacheChars > _pageCacheMaxChars && pageCache.isNotEmpty) {
      final oldest = pageCache.keys.first;
      _pageCacheChars -= pageCache[oldest]!.length;
      _dropPageCacheEntry(oldest);
    }
  }

  /// 移除单个页面缓存条目（loginCheck 重取同一地址前调用：legado 的
  /// `java.getStrResponse()` 是真实请求，不能被本阶段首取的缓存顶掉）。
  void pageCacheRemove(String key) {
    final prev = pageCache.remove(key);
    if (prev != null) _pageCacheChars -= prev.length;
    _dropPageCacheEntry(key);
  }

  /// 清掉一个键在各快照表里的全部副本身份。
  void _dropPageCacheEntry(String key) {
    // 条目本体也要移除：旧实现只清副表，超容量循环里每轮都拿 keys.first
    // 当「最旧」重复扣同一页的字符数，被淘汰页仍留在 pageCache 里（R62-01）。
    pageCache.remove(key);
    pageCacheFinalUrl.remove(key);
    pageCacheStatus.remove(key);
    pageCacheMessage.remove(key);
    pageCacheHeaders.remove(key);
    pageCacheBytes.remove(key);
    pageCacheRedirect.remove(key);
  }

  /// 阶段开始：清空重放相关的全部瞬态缓存（页面 / ajax / webview / 待抓取队列）。
  void clearStageCaches() {
    // 新阶段用新的时间锚点：上一阶段冻结的时刻不再适用。
    beginReplayAnchor();
    // 登录界面回传通道随阶段清理（一次登录流程的瞬态状态）。
    pendingLoginPushes.clear();
    loginViewReloadRequested = false;
    pageCache.clear();
    pageCacheFinalUrl.clear();
    pageCacheStatus.clear();
    pageCacheMessage.clear();
    pageCacheHeaders.clear();
    pageCacheBytes.clear();
    pageCacheRedirect.clear();
    _pageCacheChars = 0;
    ajaxCache.clear();
    ajaxPending.clear();
    replayOrder.clear();
    ajaxTimeouts.clear();
    ajaxDelays.clear();
    webviewDelays.clear();
    interactiveDelays.clear();
    fileDelays.clear();
    sleepWaitedMs = 0;
    ajaxSkipRateLimit.clear();
    ajaxBatch.clear();
    ajaxBatchIds.clear();
    ajaxTestKeys.clear();
    ajaxBytesCache.clear();
    ajaxBytesPending.clear();
    ajaxMetaCache.clear();
    webviewCache.clear();
    webviewPending.clear();
    webviewArgs.clear();
    browserAwaitCache.clear();
    browserAwaitPending.clear();
    browserAwaitArgs.clear();
    verificationCodeCache.clear();
    verificationPending.clear();
    verificationArgs.clear();
    fileOpResults.clear();
    fileOpPending.clear();
    fileOpArgs.clear();
    browserOpened.clear();
    initUrlRequested = false;
    ajaxAfterInitUrl.clear();
    bookInfoTouched.clear();
  }

  // ── java.webView 的确定性重放（与 java.ajax 同款，只是宿主换成无头 WebView）──

  /// 待取源队列：key → [html, url, js]。
  final Map<String, List<String>> webviewArgs = <String, List<String>>{};
  final List<String> webviewPending = <String>[];
  final Map<String, String> webviewCache = <String, String>{};

  /// loginCheckJs 里 `java.initUrl()` 在**调用点**记的 op：宿主在求值结束后
  /// 重解析 URL 模板并重放本轮脚本（legado 在调用点同步执行，不从脚本文本
  /// 预扫描——注释或未执行分支里的调用不会误触发）。
  bool initUrlRequested = false;

  /// loginCheckJs 中在 `java.initUrl()` **之后**才记录进 [ajaxPending] /
  /// [ajaxBytesPending] 的请求键。它们按旧模板 URL 排队，而同步基准里
  /// initUrl 已在调用点重解析模板、之后的请求用新 URL；宿主首次应用
  /// initUrl 时丢弃这些旧键，让重放轮按新模板重新发起（initUrl 之前已
  /// 排队的请求不受影响，照常先在旧 URL 上结算）。
  final Set<String> ajaxAfterInitUrl = <String>{};

  /// 丢弃 [ajaxAfterInitUrl] 记录的旧模板请求键及其批处理/延时标记；
  /// 重放轮按新模板重新发起这些请求。
  void dropAjaxAfterInitUrl() {
    if (ajaxAfterInitUrl.isEmpty) return;
    ajaxPending.removeWhere(ajaxAfterInitUrl.contains);
    ajaxBytesPending.removeWhere(ajaxAfterInitUrl.contains);
    ajaxTimeouts.removeWhere((k, _) => ajaxAfterInitUrl.contains(k));
    ajaxDelays.removeWhere((k, _) => ajaxAfterInitUrl.contains(k));
    ajaxSkipRateLimit.removeAll(ajaxAfterInitUrl);
    ajaxBatch.removeAll(ajaxAfterInitUrl);
    ajaxBatchIds.removeWhere((k, _) => ajaxAfterInitUrl.contains(k));
    ajaxTestKeys.removeAll(ajaxAfterInitUrl);
    ajaxAfterInitUrl.clear();
  }

  /// 抓取 webviewPending 中的页面，写入 [webviewCache]；失败同样缓存空串，
  /// 让占位符就地解析为 `''`（非 null 即命中），不会重复排队。
  ///
  /// 返回**本次真正发起**的取源次数（与 [settleAjax] 同口径，无论成功与否，
  /// 缓存命中不算）：调用方据此判断这一轮是否有进展。抓取失败也已把空串写进
  /// 缓存、占位符就此消解，必须算作进展——若只计成功数，全失败的一轮会被当成
  /// 零进展提前退出，把占位符轮次的 `out`（含 `__WEBVIEW_n__` 或空页）当结果。
  ///
  /// [deadline] 非空时是整轮 settle 的硬预算：耗尽后剩余取源直接按失败缓存
  /// （空串），不再逐个发起——否则 N 个慢页串行 × 45s 超时会把阅读器转圈
  /// 拖到分钟级，且调用方在 settle 期间没有任何中断点。
  /// 普通 WebView 取源预算（既有 45s 上限）。
  static const Duration webviewTimeout = Duration(seconds: 45);

  /// 规则 WebJS（`@webjs:`）独立预算：legado `getWebJsResult` 固定 10s。
  static const Duration ruleWebJsTimeout = Duration(seconds: 10);

  static Future<int> settleWebview(
    ShuyuanSourceContext ctx, {
    DateTime? deadline,
    Set<String>? onlyKeys,
  }) async {
    if (ctx.webviewPending.isEmpty) return 0;
    // [onlyKeys] 非空时只处理这一段（RJ02 分段结算），其余留在队列。
    final keys = ctx.webviewPending
        .where((k) => onlyKeys == null || onlyKeys.contains(k))
        .toList();
    if (keys.isEmpty) return 0;
    if (onlyKeys == null) {
      ctx.webviewPending.clear();
    } else {
      ctx.webviewPending.removeWhere(onlyKeys.contains);
    }
    var fetched = 0;
    for (final key in keys) {
      // 审计 R78-02：该键挂着的脚本 sleep 在真正加载前等待；等待时长从重放
      // 预算里剔除（effectiveDeadline），不因脚本自身 sleep 判超时。
      final sleepMs = takeDelay(ctx.webviewDelays, key);
      if (sleepMs > 0) await waitScriptDelay(ctx, sleepMs);
      final deadlineNow = ctx.effectiveDeadline(deadline);
      if (deadlineNow != null && !DateTime.now().isBefore(deadlineNow)) {
        ctx.webviewCache[key] = '';
        fetched++;
        continue;
      }
      final args = ctx.webviewArgs[key] ?? const <String>[];
      final html = args.isNotEmpty ? args[0] : '';
      final url = args.length > 1 ? args[1] : '';
      final js = args.length > 2 ? args[2] : '';
      final delayMs = args.length > 3 ? int.tryParse(args[3]) ?? 0 : 0;
      final resultJson = args.length > 4 ? args[4] : '';
      final sourceRegex = args.length > 5 ? args[5] : '';
      final overrideUrlRegex = args.length > 6 ? args[6] : '';
      // 第 8 位：`@webjs:` 规则片（legado `BackstageWebView(isRule=true)`），
      // 需要注入 cache/source/java 原生别名。
      final ruleMode = args.length > 7 && args[7] == '1';
      // 第 9 位：legado `cacheFirst`（`@webjs:` 恒为 1；java.webView* 按调用
      // 参数透传），映射为 WebView 的 LOAD_CACHE_ELSE_NETWORK / LOAD_DEFAULT。
      final cacheFirst = args.length > 8 && args[8] == '1';
      final headers = <String, String>{};
      final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
      // 第 10 位：调用时的源请求头快照（源 header + 显式 UA + 登录头；
      // 缺省 UA 由下方按目标 URL 实时补齐，§190 R69-01，
      // legado `BackstageWebView(headerMap = getSource()?.getHeaderMap(
      // userAgent, true))` 等效）。旧实现只有宿主 UA + Cookie 覆盖层，
      // 源声明的 UA/Referer 与登录头在 WebView 加载页面时全部缺失。
      final snapshotJson = args.length > 9 ? args[9] : '';
      if (snapshotJson.isNotEmpty) {
        try {
          final decoded = jsonDecode(snapshotJson);
          if (decoded is Map) {
            decoded.forEach((k, v) {
              headers[k.toString()] = v?.toString() ?? '';
            });
          }
        } catch (_) {}
      }
      // §190 R69-01：快照不再固化缺省 UA（源显式 UA 已随 headers 传入）。
      // 缺 UA 时按目标 URL 实时取宿主解析结果；url 无 host 时
      // userAgentForUrl 返回默认档案 UA，仍可用，故不绑在 host 非空分支。
      final hasUa =
          headers.keys.any((k) => k.toLowerCase() == 'user-agent');
      if (!hasUa) {
        try {
          final ua = HttpFetcher.instance.userAgentForUrl(url);
          if (ua.isNotEmpty) headers['User-Agent'] = ua;
        } catch (_) {}
      }
      if (host.isNotEmpty) {
        final overlay = ctx.cookieJarEnabled ? ctx.cookiesForHost(host) : null;
        if (overlay != null && overlay.isNotEmpty) {
          final overlayStr =
              overlay.entries.map((e) => '${e.key}=${e.value}').join('; ');
          final cookieKeys = headers.keys
              .where((k) => k.toLowerCase() == 'cookie')
              .toList();
          final existingCookie =
              cookieKeys.isEmpty ? null : headers[cookieKeys.first];
          headers.removeWhere((k, _) => k.toLowerCase() == 'cookie');
          headers['Cookie'] = _mergeCookieHeader(existingCookie, overlayStr);
        }
      }
      // 与 settleAjax 一致：先计尝试再抓取，失败也必须算这一轮有进展。
      fetched++;
      // legado BackstageWebView 在 onPageFinished 里先把上一段结果写进
      // window.result，再执行规则 JS；重放宿主用同一次求值等效实现。
      final jsCode =
          resultJson.isEmpty ? js : 'window.result = $resultJson;\n$js';
      // 规则模式：页面里的 java.ajax/getString 经 prompt 桥回宿主执行（UN28）。
      // 宿主回取与外层阶段用的是独立上下文，见 [evalPageHostCall]。
      final pageHostCall =
          ruleMode && ShuyuanWebviewFetcher.promptChannelSupported
              ? (String method, List<Object?> args) =>
                  ctx.evalPageHostCall(method, args)
              : null;
      try {
        // legado `AnalyzeRule.getWebJsResult`：`@webjs:` 规则片独立 10s 预算
        // （普通取源用默认 60s，本 fetcher 上限 45s）；超时按失败写入空缓存
        // 走规则层重放（审计 §112.3.1）。cacheFirst 由 fetcher 映射为 WebView
        // cacheMode（LOAD_CACHE_ELSE_NETWORK / LOAD_DEFAULT）。
        final webviewTimeout = ruleMode
            ? ShuyuanSourceContext.ruleWebJsTimeout
            : ShuyuanSourceContext.webviewTimeout;
        final result = await ShuyuanWebviewFetcher.fetch(
          html: html,
          url: url,
          js: jsCode,
          delayMs: delayMs,
          headers: headers,
          sourceRegex: sourceRegex.isEmpty ? null : sourceRegex,
          overrideUrlRegex: overrideUrlRegex.isEmpty ? null : overrideUrlRegex,
          cacheFirst: cacheFirst,
          rulePrelude: ruleMode
              ? ctx.buildRuleWebJsPrelude(hostCall: pageHostCall != null)
              : null,
          hostCall: pageHostCall,
        ).timeout(webviewTimeout);
        ctx.webviewCache[key] = result?.html ?? '';
        if (result != null) {
          // 页面上下文里对 source/cache 的写先缓存在 window 上，取回后
          // 回写上下文并标脏（脚本语义与 Rhino 侧一致）。
          ctx.applyRuleWebJsWrites(result.ruleWrites);
          if (ctx.cookieJarEnabled) {
            for (final e in result.cookieHeaders.entries) {
              ctx.syncCookies(e.key, e.value);
            }
          }
        }
      } catch (_) {
        ctx.webviewCache[key] = '';
      }
    }
    // 捕获的 Cookie 必须落盘：仅留在内存时，另一个实例（解析器缓存 ctx /
    // 登录窗）既读不到，且本实例 cookiesDirty 期间 refreshCookiesFromStore
    // 是 no-op，后续排空会把陈旧快照写回存储覆盖别处写入的登录态。
    // persistIfNeeded 在无写时为 no-op，无需条件保护。
    await ctx.persistIfNeeded();
    return fetched;
  }

  /// 排空时标记：本次 eval 是否有 cookie 写（需持久化）。
  bool cookiesDirty = false;

  /// `java.upLoginData(delta)` / `java.reLoginView(delta)` 的界面回传载荷：
  /// reset 与增量按脚本调用顺序入队（§156 R40-05），求值结束后由登录
  /// 对话框按序写回输入框；`reLoginView` 置位后对话框按 `loginInfo` 重载。
  final List<ShuyuanLoginFormPush> pendingLoginPushes =
      <ShuyuanLoginFormPush>[];
  bool loginViewReloadRequested = false;

  /// 当前求值是否发生在登录脚本上下文（区分 `reLoginView` 的两种语义：
  /// 登录＝重载表单，发现页＝重取分类）。
  bool inLoginScript = false;

  /// 排空时标记：源变量有写（需持久化）。
  bool sourceVarsDirty = false;

  /// `@webjs` 规则模式（legado `BackstageWebView(isRule=true)`）的页面预置。
  ///
  /// 基准会在执行规则 JS 前拼上
  /// `var cache=...,source=...,java=...` 三个原生别名。NexHub 的规则求值在
  /// 页面上下文里，没有 Java 反射桥，这里给出**同步、可写**的等价别名：
  /// - `source`：getKey/getName/getVariable/setVariable/putVariable，
  ///   get/put（`__v:` 键值对），getLoginInfo/putLoginInfo/removeLoginInfo，
  ///   getLoginHeader（对齐 `BaseSource` 的 `@JavascriptInterface` 面）
  /// - `cache`：put/get/remove/delete、putMemory/getFromMemory/deleteMemory、
  ///   putFile/getFile（对齐 `WebCacheManager`，缺省返回 null）
  /// - `java`：纯字符串工具（base64/hex/bytes/encodeURI/log/toast）
  ///
  /// 写入先进 `window.__syRuleWrites`，抓取结束后由
  /// [applyRuleWebJsWrites] 回写上下文。
  ///
  /// [hostCall] 为 true（平台有 JS 对话框通道）时，`java` 追加宿主回取面
  /// （[pageHostMethods]，即基准 `WebJsExtensions` 的 `@JavascriptInterface`
  /// 同步方法）：页面脚本同步调用，经 prompt 桥回到宿主执行，见
  /// [evalPageHostCall]。`getElement` 这类要回传可调用对象的仍不提供。
  String buildRuleWebJsPrelude({bool hostCall = false}) {
    // 快照限额：cache 可能装着整章正文，全量注入会拖慢页面初始化。
    final snapshot = <String, String>{};
    var budget = 256 * 1024;
    for (final e in cache.entries) {
      if (snapshot.length >= 200 || budget <= 0) break;
      if (_cacheExpired(e.key)) continue;
      snapshot[e.key] = e.value;
      budget -= e.value.length;
    }
    // 内存层快照与持久层同口径限额：内存层无过期时间（legado 的 LRU 也不看
    // deadline），只受条目数 / 字符预算约束。
    final memSnapshot = <String, String>{};
    var memBudget = 256 * 1024;
    for (final e in cacheMemory.entries) {
      if (memSnapshot.length >= 200 || memBudget <= 0) break;
      memSnapshot[e.key] = e.value;
      memBudget -= e.value.length;
    }
    final payload = jsonEncode(<String, dynamic>{
      'key': bookSourceUrl.isNotEmpty ? bookSourceUrl : sourceId,
      'name': sourceMeta['bookSourceName'] ?? '',
      'variable': sourceVars['__variable'] ?? '',
      'vars': sourceVars,
      'login': loginInfo,
      'loginHeader': loginHeaderRaw,
      'cache': snapshot,
      'cacheMemory': memSnapshot,
      'host': hostCall,
    });
    return '''
(function () {
  var S = $payload;
  var W = window.__syRuleWrites = { vars: {}, cache: {}, cacheDel: [], cacheMem: {}, cacheMemDel: [] };
  function str(v) { return v === null || v === undefined ? '' : String(v); }
  function has(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
  // Java `new String(bytes, UTF_8)`：非法/截断序列替换 U+FFFD（与主预置
  // utf8DecodeLossy 同口径；页面预置的字节解码副本同源）。
  function bytesToUtf8(bytes) {
    var out = '';
    var n = bytes.length;
    var i = 0;
    while (i < n) {
      var b = bytes[i] & 255;
      if (b < 128) { out += String.fromCharCode(b); i++; continue; }
      var need = (b >= 194 && b <= 223) ? 1
          : (b >= 224 && b <= 239) ? 2
          : (b >= 240 && b <= 244) ? 3 : -1;
      if (need < 0) { out += String.fromCharCode(65533); i++; continue; }
      if (i + need >= n) { out += String.fromCharCode(65533); break; }
      var cp = b & (127 >> need);
      var ok = true;
      for (var k = 1; k <= need; k++) {
        var cb = bytes[i + k] & 255;
        if ((cb & 192) !== 128) { ok = false; break; }
        cp = (cp << 6) | (cb & 63);
      }
      var min = need === 1 ? 128 : (need === 2 ? 2048 : 65536);
      if (!ok || cp < min || cp > 1114111 || (cp >= 55296 && cp <= 57343)) {
        out += String.fromCharCode(65533);
        i++;
        continue;
      }
      i += need + 1;
      if (cp > 65535) {
        var v = cp - 65536;
        out += String.fromCharCode(55296 + (v >> 10), 56320 + (v & 1023));
      } else {
        out += String.fromCharCode(cp);
      }
    }
    return out;
  }
  function varMap() {
    var m = {};
    for (var k in S.vars) if (has(S.vars, k)) m[k] = S.vars[k];
    for (var k2 in W.vars) if (has(W.vars, k2)) m[k2] = W.vars[k2];
    return m;
  }
  // 整段写入后按 JSON 键重建页内镜像（与主预置 sySourceVarRebuildMirror
  // 同口径，PE201）：新增/改值的键写入 W.vars，消失的非内部键从 W/S 快照
  // 删除；整段不是 JSON 对象时保持「只整段」口径不变。
  function rebuildVarMirror(whole) {
    var obj = null;
    if (whole) {
      try {
        var p = JSON.parse(whole);
        if (p && typeof p === 'object' && Object.prototype.toString.call(p) !== '[object Array]') obj = p;
      } catch (e) {}
    }
    if (!obj) return;
    var keep = {};
    for (var k in obj) {
      if (!has(obj, k)) continue;
      keep[k] = true;
      W.vars[k] = str(obj[k] == null ? '' : obj[k]);
    }
    var stale = [];
    for (var a in W.vars) {
      if (has(W.vars, a) && a !== '__variable' && a.indexOf('__') !== 0 && !has(keep, a)) stale.push(a);
    }
    for (var b in S.vars) {
      if (has(S.vars, b) && b !== '__variable' && b.indexOf('__') !== 0 && !has(keep, b)) stale.push(b);
    }
    for (var i = 0; i < stale.length; i++) {
      delete W.vars[stale[i]];
      delete S.vars[stale[i]];
    }
  }
  function loginMap() {
    var m = {};
    var base = (W.login != null && typeof W.login === 'object') ? W.login : S.login;
    if (base) for (var k in base) if (has(base, k)) m[k] = base[k];
    if (W.loginDel) {
      for (var i = 0; i < W.loginDel.length; i++) {
        var dk = str(W.loginDel[i]);
        if (dk === '') {
          for (var x in m) if (has(m, x)) delete m[x];
        } else {
          delete m[dk];
        }
      }
    }
    return m;
  }
  // 页内写缓冲覆盖层（审计 §177 R59J-01）：java.getString/getStringList 的
  // 规则在宿主独立实例里求值，必须把本页未回写的变量 / 登录 / 缓存一并带上，
  // 规则里的 source.getVariable / getLoginInfo / cache.get 才与本页同视图
  // （legado 页面与 WebJsExtensions 共用同一个 BaseSource / CacheManager）。
  function overlayPayload() {
    var o = {
      vars: W.vars, login: W.login, loginDel: W.loginDel,
      cache: W.cache, cacheDel: W.cacheDel, cacheTtl: W.cacheTtl,
      cacheMem: W.cacheMem, cacheMemDel: W.cacheMemDel
    };
    if (W.loginHeader !== undefined) o.loginHeader = W.loginHeader;
    return o;
  }
  function unmark(list, key) {
    if (!list || !list.length) return list || [];
    var out = [];
    for (var i = 0; i < list.length; i++) if (list[i] !== key) out.push(list[i]);
    return out;
  }
  // 宿主回传状态并入本页写缓冲（R59J-01 规则回取 / R59J-02 login() 共用）：
  // vars 为全量（含删除，重建页内镜像）、login 为全量、loginHeader 为字符串、
  // cache/cacheMem 为相对调用前的增量键、cacheDel/cacheMemDel 为删除键。
  function mergeHostState(st) {
    if (!st || typeof st !== 'object') return;
    if (st.vars && typeof st.vars === 'object') {
      var keep = {};
      var hasWhole = false;
      for (var k in st.vars) if (has(st.vars, k)) {
        keep[k] = true;
        if (k === '__variable') hasWhole = true;
        W.vars[k] = str(st.vars[k]);
      }
      // 宿主回传的 vars 是全量：宿主侧已无整段 __variable 时，页内旧的整段
      // 镜像不能继续压住按键镜像（source.getVariable(k) 会先读整段）。
      if (!hasWhole && W.vars['__variable'] !== undefined) delete W.vars['__variable'];
      var stale = [];
      for (var a in W.vars) {
        if (has(W.vars, a) && a !== '__variable' && a.indexOf('__') !== 0 && !has(keep, a)) stale.push(a);
      }
      for (var b in S.vars) {
        if (has(S.vars, b) && b !== '__variable' && b.indexOf('__') !== 0 && !has(keep, b)) stale.push(b);
      }
      for (var i = 0; i < stale.length; i++) { delete W.vars[stale[i]]; delete S.vars[stale[i]]; }
    }
    if (has(st, 'login') && st.login && typeof st.login === 'object') {
      var nl = {};
      for (var lk in st.login) if (has(st.login, lk)) nl[lk] = str(st.login[lk]);
      W.login = nl;
      W.loginDel = [];
    }
    if (typeof st.loginHeader === 'string') W.loginHeader = st.loginHeader;
    if (st.cache && typeof st.cache === 'object') {
      for (var ck in st.cache) if (has(st.cache, ck)) {
        W.cache[ck] = str(st.cache[ck]);
        W.cacheDel = unmark(W.cacheDel, ck);
      }
    }
    if (st.cacheDel && st.cacheDel.length) {
      for (var ci = 0; ci < st.cacheDel.length; ci++) {
        var cdk = str(st.cacheDel[ci]);
        delete W.cache[cdk];
        W.cacheDel = unmark(W.cacheDel, cdk);
        W.cacheDel.push(cdk);
      }
    }
    if (st.cacheMem && typeof st.cacheMem === 'object') {
      for (var mk in st.cacheMem) if (has(st.cacheMem, mk)) {
        W.cacheMem[mk] = str(st.cacheMem[mk]);
        W.cacheMemDel = unmark(W.cacheMemDel, mk);
      }
    }
    if (st.cacheMemDel && st.cacheMemDel.length) {
      for (var mi = 0; mi < st.cacheMemDel.length; mi++) {
        var mdk = str(st.cacheMemDel[mi]);
        delete W.cacheMem[mdk];
        W.cacheMemDel = unmark(W.cacheMemDel, mdk);
        W.cacheMemDel.push(mdk);
      }
    }
  }
  // 宿主回取入口（仅 S.host 且 prompt 探针通过后可用）；source.login() 用它
  // 把登录脚本交回规则引擎执行。
  var syHostCall = null;
  var source = {
    getKey: function () { return S.key; },
    getName: function () { return S.name; },
    getVariable: function (k) {
      if (arguments.length === 0) {
        return W.vars['__variable'] !== undefined ? W.vars['__variable'] : S.variable;
      }
      var key = str(k);
      // 本次页内有整段写入且整段是 JSON 对象：以整段键为准（主预置 PE201
      // 同口径），避免旧镜像键先命中。
      if (W.vars['__variable'] !== undefined) {
        var wo = null;
        try {
          var wp = JSON.parse(W.vars['__variable']);
          if (wp && typeof wp === 'object' && Object.prototype.toString.call(wp) !== '[object Array]') wo = wp;
        } catch (eW) {}
        if (wo) return wo[key] != null ? String(wo[key]) : '';
      }
      var m = varMap();
      if (m[key] !== undefined) return m[key];
      // 与主预置同口径：键值镜像未命中时回落整段 JSON 的键。
      var whole = m['__variable'] !== undefined ? m['__variable'] : S.variable;
      if (whole) {
        try {
          var obj = JSON.parse(whole);
          if (obj && typeof obj === 'object' && obj[key] != null) return String(obj[key]);
        } catch (e) {}
      }
      return '';
    },
    setVariable: function (v) {
      var whole = str(v);
      W.vars['__variable'] = whole;
      rebuildVarMirror(whole);
    },
    putVariable: function (k, v) {
      if (arguments.length < 2) {
        var whole = str(k);
        W.vars['__variable'] = whole;
        rebuildVarMirror(whole);
        return;
      }
      var key = str(k), val = str(v);
      W.vars[key] = val;
      // 两参写法（NexHub 扩展）：整段是 JSON 对象时同步合并，getVariable()
      // 与主预置一致（审计 PE201）。
      var whole = W.vars['__variable'] !== undefined ? W.vars['__variable'] : S.variable;
      var obj = null;
      if (!whole) {
        obj = {};
      } else {
        try {
          var p = JSON.parse(whole);
          if (p && typeof p === 'object' && Object.prototype.toString.call(p) !== '[object Array]') obj = p;
        } catch (e) {}
      }
      if (obj) {
        obj[key] = val;
        W.vars['__variable'] = JSON.stringify(obj);
      }
    },
    // legado BaseSource.get/put（@JavascriptInterface）：CacheManager 的
    // `v_<getKey()>_<key>` 键值对，本实现落在源变量内部命名空间 `__v:`。
    get: function (k) {
      var v = varMap()['__v:' + str(k)];
      return v === undefined ? '' : v;
    },
    put: function (k, v) {
      var s = str(v);
      W.vars['__v:' + str(k)] = s;
      return s;
    },
    // legado BaseSource.getLoginInfo()（无参）：登录信息整段 JSON 字符串，
    // 无信息 null；带 key 的取值写法是 NexHub 兼容扩展。
    getLoginInfo: function (k) {
      var m = loginMap();
      if (arguments.length === 0) {
        var hasAny = false, o = {};
        for (var x in m) if (has(m, x)) { o[x] = m[x]; hasAny = true; }
        return hasAny ? JSON.stringify(o) : null;
      }
      var v = m[str(k)];
      return v === undefined ? '' : v;
    },
    // legado BaseSource.putLoginInfo(String)：写入整段登录信息（JSON 对象）。
    putLoginInfo: function (info) {
      var obj = info;
      if (typeof obj === 'string') {
        try { obj = JSON.parse(obj); } catch (e) { obj = null; }
      }
      if (obj != null && typeof obj === 'object') {
        var next = {};
        for (var k in obj) if (has(obj, k)) next[k] = str(obj[k]);
        W.login = next;
        W.loginDel = [];
      }
      return true;
    },
    // legado BaseSource.removeLoginInfo()：无参清空；带 key 为兼容扩展。
    removeLoginInfo: function (k) {
      if (arguments.length === 0 || k == null || k === '') {
        W.login = null;
        W.loginDel = [''];
      } else {
        if (!W.loginDel) W.loginDel = [];
        W.loginDel.push(str(k));
      }
      return null;
    },
    // legado BaseSource.getLoginHeader()：原样返回最近一次登录头字符串。
    getLoginHeader: function () {
      return W.loginHeader !== undefined ? W.loginHeader : (S.loginHeader || '');
    },
    // legado BaseSource.putLoginHeader(String)：写入登录请求头（页内写缓冲，
    // login()/java.getString 回取时随负载交给宿主；审计 §177 R59J-02）。
    putLoginHeader: function (h) {
      W.loginHeader = str(h);
      return null;
    },
    // legado BaseSource.login()：loginUrl 是 `@js:`/`<js>` 登录脚本时执行其中
    // 的 `login()` 函数。页面模式经宿主回取（`__sourceLogin` → 规则引擎重放）；
    // 调用前本页写下的变量/登录信息随负载交给宿主（基准同实例可见），调用后
    // 宿主回传的最新源变量/登录信息并入本页写缓冲，同页后续读取立即可见。
    login: function () {
      if (typeof syHostCall !== 'function') return;
      var payload = {
        vars: W.vars, login: W.login, loginDel: W.loginDel,
        cache: W.cache, cacheDel: W.cacheDel, cacheTtl: W.cacheTtl,
        cacheMem: W.cacheMem, cacheMemDel: W.cacheMemDel
      };
      if (W.loginHeader !== undefined) payload.loginHeader = W.loginHeader;
      var res = syHostCall('__sourceLogin', [JSON.stringify(payload)]);
      if (!res || typeof res !== 'object') return;
      mergeHostState(res);
    }
  };
  // 立刻发布到页面全局：下面是 cache / java 与写缓冲接线，任一环节抛错
  // 都不能让页面里的规则脚本读到「source 未定义」（用户反馈的实际报错）。
  try { window.source = source; } catch (eSource) {}
  var cache = {
    put: function (k, v, saveTime) {
      var key = str(k), s = str(v);
      W.cache[key] = s;
      // legado CacheManager.put：文本同时写内存层与持久层（putMemory + 落库）。
      W.cacheMem[key] = s;
      if (W.cacheMemDel.length) {
        var mrest = [];
        for (var mi = 0; mi < W.cacheMemDel.length; mi++) {
          if (W.cacheMemDel[mi] !== key) mrest.push(W.cacheMemDel[mi]);
        }
        W.cacheMemDel = mrest;
      }
      if (W.cacheDel.length) {
        var rest = [];
        for (var di = 0; di < W.cacheDel.length; di++) {
          if (W.cacheDel[di] !== key) rest.push(W.cacheDel[di]);
        }
        W.cacheDel = rest;
      }
      var ttl = Number(saveTime);
      if (isFinite(ttl) && ttl > 0) {
        if (!W.cacheTtl) W.cacheTtl = {};
        W.cacheTtl[key] = Math.floor(ttl);
      } else if (W.cacheTtl) {
        delete W.cacheTtl[key];
      }
      return null;
    },
    get: function (k, onlyDisk) {
      var key = str(k);
      if (!onlyDisk) {
        if (has(W.cacheMem, key)) return W.cacheMem[key];
        if (W.cacheMemDel.indexOf(key) < 0 && has(S.cacheMemory, key)) {
          // 内存层命中（legado getFromMemory 优先于磁盘）。
          return S.cacheMemory[key];
        }
      }
      if (has(W.cache, key)) return W.cache[key];
      if (W.cacheDel.indexOf(key) >= 0) return null;
      if (!has(S.cache, key)) return null;
      var dv = S.cache[key];
      // legado CacheManager.get：磁盘命中后回填内存层（putMemory）。
      if (!onlyDisk) W.cacheMem[key] = dv;
      return dv;
    },
    remove: function (k) { return cache.delete(k); },
    delete: function (k) {
      var key = str(k);
      if (has(W.cache, key)) delete W.cache[key];
      if (W.cacheTtl && has(W.cacheTtl, key)) delete W.cacheTtl[key];
      if (W.cacheDel.indexOf(key) < 0) W.cacheDel.push(key);
      if (has(W.cacheMem, key)) delete W.cacheMem[key];
      if (W.cacheMemDel.indexOf(key) < 0) W.cacheMemDel.push(key);
      return null;
    },
    // legado WebCacheManager 的内存/文件别名（@JavascriptInterface）。
    // 内存层独立于持久层：putMemory 只写内存层，deleteMemory 只清内存层，
    // get(k, true) 跳过内存层只读持久层（CacheManager 同口径）。
    putMemory: function (k, v) {
      var key = str(k), s = str(v);
      W.cacheMem[key] = s;
      if (W.cacheMemDel.length) {
        var rest = [];
        for (var i = 0; i < W.cacheMemDel.length; i++) {
          if (W.cacheMemDel[i] !== key) rest.push(W.cacheMemDel[i]);
        }
        W.cacheMemDel = rest;
      }
      return null;
    },
    getFromMemory: function (k) {
      var key = str(k);
      if (has(W.cacheMem, key)) return W.cacheMem[key];
      if (W.cacheMemDel.indexOf(key) >= 0) return null;
      return has(S.cacheMemory, key) ? S.cacheMemory[key] : null;
    },
    deleteMemory: function (k) {
      var key = str(k);
      if (has(W.cacheMem, key)) delete W.cacheMem[key];
      if (W.cacheMemDel.indexOf(key) < 0) W.cacheMemDel.push(key);
      return null;
    },
    putFile: function (k, v, saveTime) { return cache.put(k, v, saveTime); },
    getFile: function (k) { return cache.get(k); }
  };
  var java = {
    log: function (v) { if (window.console && console.log) console.log(str(v)); },
    toast: function () {},
    base64Encode: function (v) {
      var b = java.strToBytes(str(v)), s = '';
      for (var i = 0; i < b.length; i += 3) {
        var n = (b[i] & 255) << 16 | ((b[i + 1] || 0) & 255) << 8 | ((b[i + 2] || 0) & 255);
        s += 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'[(n >> 18) & 63]
          + 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'[(n >> 12) & 63]
          + (i + 1 < b.length ? 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'[(n >> 6) & 63] : '=')
          + (i + 2 < b.length ? 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'[n & 63] : '=');
      }
      return s;
    },
    base64Decode: function (v) {
      var s = str(v).replace(/-/g, '+').replace(/_/g, '/')
          .replace(/[^A-Za-z0-9+/=]/g, ''), out = [], buf = 0, bits = 0;
      for (var i = 0; i < s.length; i++) {
        var c = s.charAt(i);
        if (c === '=') break;
        var idx = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'.indexOf(c);
        if (idx < 0) continue;
        buf = (buf << 6) | idx; bits += 6;
        if (bits >= 8) { bits -= 8; out.push((buf >> bits) & 255); }
      }
      return java.bytesToStr(out);
    },
    strToBytes: function (v) {
      var s = unescape(encodeURIComponent(str(v))), out = [];
      for (var i = 0; i < s.length; i++) {
        var b = s.charCodeAt(i) & 255;
        out.push(b > 127 ? b - 256 : b);
      }
      return out;
    },
    bytesToStr: function (arr) {
      var out = [];
      for (var i = 0; i < arr.length; i++) out.push(arr[i] & 255);
      return bytesToUtf8(out);
    },
    hexEncodeToString: function (arr) {
      var s = '';
      for (var i = 0; i < arr.length; i++) s += ('0' + ((arr[i] & 255).toString(16))).slice(-2);
      return s;
    },
    hexDecodeToString: function (h) {
      var t = str(h), out = [];
      for (var i = 0; i + 1 < t.length; i += 2) out.push(parseInt(t.substring(i, i + 2), 16));
      return java.bytesToStr(out);
    },
    // legado JsExtensions.encodeURI：Java URLEncoder 口径（空格→+，保留
    // `.-*_` 与字母数字，`! ' ( ) ~` 按 UTF-8 百分号编码）。
    encodeURI: function (v) {
      return encodeURIComponent(str(v))
          .replace(/%20/g, '+')
          .replace(/[!'()]/g, function (c) {
            return '%' + c.charCodeAt(0).toString(16).toUpperCase();
          })
          .replace(/~/g, '%7E');
    }
  };
  // 宿主回取面（legado `WebJsExtensions` 的同步 JavascriptInterface）：
  // 页面脚本同步调用，JS 停在 `prompt()` 上等宿主把网络请求做完再继续。
  // 双向都分块：上行请求（如 getString 的整页 HTML）与下行结果都可能远超
  // 单条 prompt 的长度上限（ArkWeb 会截断）。
  if (S.host && window.prompt) {
    var probeOk = false;
    try { probeOk = window.prompt('${ShuyuanWebviewFetcher.hostProbe}', '') === 'nexhub-ok'; } catch (eProbe) {}
    if (probeOk) {
      var CHUNK = ${ShuyuanWebviewFetcher.hostChunk};
      function hostText(payload) {
        window.prompt('${ShuyuanWebviewFetcher.hostBegin}' + payload.length);
        for (var i = 0; i * CHUNK < payload.length; i++) {
          window.prompt('${ShuyuanWebviewFetcher.hostPut}' + i + ':' + payload.substring(i * CHUNK, (i + 1) * CHUNK));
        }
        var total = parseInt(window.prompt('${ShuyuanWebviewFetcher.hostLen}'), 10);
        if (isNaN(total) || total < 0) return null;
        var parts = [];
        for (var j = 0; j * CHUNK < total; j++) {
          var part = window.prompt('${ShuyuanWebviewFetcher.hostPart}' + j);
          parts.push(part == null ? '' : String(part));
        }
        return parts.join('');
      }
      function hostCall(name, args) {
        var text = hostText(JSON.stringify({ m: name, a: args }));
        var envelope = null;
        try { envelope = text == null ? null : JSON.parse(text); } catch (eParse) {}
        if (!envelope || envelope.ok !== true) {
          throw new Error((envelope && envelope.e) || 'java.' + name + ' 宿主回取失败');
        }
        window.__syLastHostState = (envelope.st && typeof envelope.st === 'object') ? envelope.st : null;
        return envelope.v;
      }
      syHostCall = hostCall;
      var HOST = ${jsonEncode(pageHostMethods.toList())};
      for (var hi = 0; hi < HOST.length; hi++) {
        (function (name) {
          java[name] = function () {
            var args = [];
            for (var ai = 0; ai < arguments.length; ai++) {
              args.push(arguments[ai] === undefined ? null : arguments[ai]);
            }
            var isRule = name === 'getString' || name === 'getStringList';
            if (isRule) {
              window.__syLastHostState = null;
              // 宿主 `evalPageHostCall` 固定从 args[3] 读页内写覆盖层
              // （R59J-01）：先把 (rule, content, isUrl) 补齐到 3 位，再追加。
              while (args.length < 3) args.push(null);
              args.push(JSON.stringify(overlayPayload()));
            }
            var r = hostCall(name, args);
            if (isRule) {
              try { mergeHostState(window.__syLastHostState); } catch (eMerge) {}
              window.__syLastHostState = null;
            }
            return r;
          };
        })(HOST[hi]);
      }
    }
  }
  try { window.source = source; window.cache = cache; window.java = java; } catch (e) {}
})();
''';
  }

  /// 回写 `@webjs` 规则模式在页面上下文里写下的变量、登录信息与缓存。
  void applyRuleWebJsWrites(Map<String, dynamic>? writes) {
    if (writes == null || writes.isEmpty) return;
    final vars = writes['vars'];
    if (vars is Map) {
      String? wholeValue;
      vars.forEach((k, v) {
        final key = k.toString();
        final value = v?.toString() ?? '';
        if (key == '__variable') {
          // 整段写入放在普通键之后处理：整段是 JSON 对象时以它为准重建
          // 按键镜像（与 normalizeSourceVariables 同口径）。
          wholeValue = value;
          return;
        }
        sourceVars[key] = value;
        markSourceVarsDirty();
      });
      final whole = wholeValue;
      if (whole != null) {
        sourceVars['__variable'] = whole;
        markSourceVarsDirty();
        Object? decoded;
        try {
          decoded = jsonDecode(whole);
        } catch (_) {}
        if (decoded is Map) {
          final keep = <String>{};
          decoded.forEach((k, v) {
            final key = k.toString();
            if (key.isEmpty || key.startsWith('__')) return;
            keep.add(key);
            sourceVars[key] = v == null ? '' : '$v';
          });
          final stale = <String>[];
          sourceVars.forEach((k, _) {
            if (k == '__variable' || k.startsWith('__')) return;
            if (!keep.contains(k)) stale.add(k);
          });
          for (final k in stale) {
            sourceVars.remove(k);
          }
        }
      }
    }
    final login = writes['login'];
    if (login is Map) {
      loginInfo
        ..clear()
        ..addAll(<String, String>{
          for (final e in login.entries)
            e.key.toString(): e.value?.toString() ?? '',
        });
      loginDirty = true;
    }
    final loginDel = writes['loginDel'];
    if (loginDel is List) {
      for (final k in loginDel) {
        final key = k?.toString() ?? '';
        if (key.isEmpty) {
          loginInfo.clear();
        } else {
          loginInfo.remove(key);
        }
        loginDirty = true;
      }
    }
    final ttls = writes['cacheTtl'];
    final puts = writes['cache'];
    if (puts is Map) {
      puts.forEach((k, v) {
        final key = k.toString();
        cache[key] = v?.toString() ?? '';
        cacheBytes.remove(key);
        final ttl = ttls is Map ? int.tryParse('${ttls[k] ?? ''}') ?? 0 : 0;
        if (ttl > 0) {
          cacheDeadlines[key] =
              DateTime.now().millisecondsSinceEpoch + ttl * 1000;
        } else {
          cacheDeadlines.remove(key);
        }
        cacheDirty = true;
      });
    }
    final dels = writes['cacheDel'];
    if (dels is List) {
      for (final k in dels) {
        final key = k?.toString() ?? '';
        if (key.isEmpty) continue;
        cache.remove(key);
        cacheBytes.remove(key);
        cacheDeadlines.remove(key);
        cacheDirty = true;
      }
    }
    // 页面 cache 内存层写回（putMemory / deleteMemory；不落盘）。
    final memPuts = writes['cacheMem'];
    if (memPuts is Map) {
      memPuts.forEach((k, v) {
        final key = k.toString();
        if (key.isNotEmpty) cacheMemory[key] = v?.toString() ?? '';
      });
    }
    final memDels = writes['cacheMemDel'];
    if (memDels is List) {
      for (final k in memDels) {
        final key = k?.toString() ?? '';
        if (key.isNotEmpty) cacheMemory.remove(key);
      }
    }
    if (puts is Map && puts.isNotEmpty) _trimCache();
  }

  /// `@webjs` 规则模式页面里可经宿主回取的 `java` 方法。
  ///
  /// 即基准 `WebJsExtensions` 与 `JsExtensions` 上返回原始值、无界面副作用的
  /// 同步 `@JavascriptInterface`：网络族与规则求值族，以及字符串 / 编码 /
  /// 时间 / 设备 / 文件归档 / 配置读取族（§142）。返回可调用对象（`getElement`
  /// 等）、需要界面或向宿主派发副作用（`startBrowser`、验证码、`toast` /
  /// `longToast`、`openUrl`）的不在列。
  static const List<String> pageHostMethods = <String>[
    'ajax',
    'ajaxAll',
    'get',
    'post',
    'head',
    'connect',
    'getString',
    'getStringList',
    // 脚本 / 缓存 / Cookie / 下载
    'importScript',
    'cacheFile',
    'getCookie',
    'downloadFile',
    // 字符串 / 编码
    'base64Decode',
    'base64Encode',
    'hexDecodeToString',
    'hexEncodeToString',
    'encodeURI',
    'htmlFormat',
    't2s',
    's2t',
    'toNumChapter',
    // 时间
    'timeFormat',
    'timeFormatUTC',
    // 设备 / 配置
    'getWebViewUA',
    'randomUUID',
    'androidId',
    'getReadBookConfig',
    'getThemeMode',
    'getThemeConfig',
    // 文件 / 归档
    'readTxtFile',
    'deleteFile',
    'unzipFile',
    'un7zFile',
    'unrarFile',
    'unArchiveFile',
    'getTxtInFolder',
    'getZipStringContent',
    'getRarStringContent',
    'get7zStringContent',
  ];

  /// 单次宿主回取的重放轮次与时间预算（无头渲染整体另有 45s 上限）。
  ///
  /// 取数类方法首轮只登记请求、返回占位值，宿主结算后下一轮才拿到真实响应。
  static const int _pageHostMaxPasses = 6;
  static const Duration _pageHostBudget = Duration(seconds: 30);

  static bool _pageHostSettled(ShuyuanSourceContext inner) =>
      inner.ajaxPending.isEmpty &&
      inner.ajaxBytesPending.isEmpty &&
      inner.fileOpPending.isEmpty;

  /// 页面回取里的规则求值：直接走宿主规则引擎（基准 `WebJsExtensions.getString`
  /// 即 `AnalyzeRule.getString`）。规则里的 `@js` 若发请求，交给外层重放循环。
  Future<Object?> _evalPageRule(String method, List<Object?> args) async {
    final rule = args.isEmpty ? '' : args[0]?.toString() ?? '';
    final content = args.length > 1 ? args[1] : null;
    final isUrl = args.length > 2 && args[2] == true;
    final analyzer = AnalyzeRule();
    if (method == 'getStringList') {
      return analyzer.getStringList(rule, isUrl: isUrl, mContent: content);
    }
    return analyzer.getString(rule, isUrl: isUrl, mContent: content);
  }

  /// 宿主回取的沙箱脚本：网络 / 规则求值族返回口径对齐基准页面桥
  /// `WebJsExtensions`——头参数是 JSON 串，get / post / connect 回正文、head
  /// 回头的 JSON 串；其余方法按规则作用域 `JsExtensions` 的同名实现调用（与
  /// 规则上下文共用已对齐的口径，§142）。结果在 JS 侧就封成 JSON，字符串、
  /// 列表、布尔、头对象都保持原类型回给页面。请求失败时正文是异常栈文本
  /// （legado 同口径）。
  static String _pageHostCallJs(String method, List<Object?> args) => '''
(function () {
  var a = ${jsonEncode(args)};
  function hdr(h) {
    if (typeof h !== 'string') return h;
    try { return JSON.parse(h); } catch (e) { return h; }
  }
  function bodyOf(r) { return r && typeof r.body === 'function' ? r.body() : r; }
  var v;
  switch (${jsonEncode(method)}) {
    case 'ajax': v = java.ajax(a[0]); break;
    case 'ajaxAll':
      v = java.ajaxAll(a[0]);
      if (v && typeof v.map === 'function') {
        v = v.map(function (r) { return bodyOf(r); });
      }
      break;
    case 'get': v = bodyOf(java.get(a[0], hdr(a[1]), a[2])); break;
    case 'post': v = bodyOf(java.post(a[0], a[1], hdr(a[2]), a[3])); break;
    case 'head': v = JSON.stringify(java.head(a[0], hdr(a[1]), a[2]).headers()); break;
    case 'connect': v = bodyOf(java.connect(a[0], hdr(a[1]), a[2])); break;
    default: v = java[${jsonEncode(method)}].apply(java, a); break;
  }
  return JSON.stringify({ ok: true, v: v === undefined ? null : v });
})()''';

  /// 页面 `source.login()` 的宿主伪方法名：不走 `pageHostMethods` 白名单，
  /// 由 [evalPageHostCall] 在规则引擎里执行 `loginUrl` 的登录脚本。
  static const String _pageSourceLoginMethod = '__sourceLogin';

  /// 与登录弹窗的 `kShuyuanLoginCallJs` 同文：求值登录脚本后显式调用其中
  /// 的 `login()` 函数，缺失时按 legado 原文抛错（规则预置的 `login` 兜底
  /// 带 `__syFallback` 标记，不算实现）。
  static const String _pageLoginCallJs =
      "if (typeof login == 'function' && !login.__syFallback) {"
      " login.apply(this); } else {"
      " throw new Error('Function login not implements!!!'); }";

  /// legado `BaseSource.getLoginJs()`：null → null；`@js:` 去前缀；`<js>`
  /// 取标签内；其余原样返回。
  static String? _sourceLoginJs(XiaoshuoBookSource source) {
    final loginUrl = source.loginUrl;
    if (loginUrl == null) return null;
    if (loginUrl.startsWith('@js:')) return loginUrl.substring(4);
    if (loginUrl.startsWith('<js>')) {
      final end = loginUrl.lastIndexOf('<');
      return end <= 4 ? '' : loginUrl.substring(4, end);
    }
    return loginUrl;
  }

  /// 登录脚本 / 页面规则宿主求值后回传给页面的状态快照（页面侧经
  /// `mergeHostState` 并入 `W` 写缓冲；审计 §177 R59J-01/R59J-02）。
  ///
  /// `vars`/`login` 是全量（页面按它重建镜像，宿主侧删除也能生效）；
  /// `cache`/`cacheMem` 只带相对调用前快照的新增与改值，`cacheDel`/
  /// `cacheMemDel` 带被删键；`loginHeader` 总是带上当前值。
  static Map<String, Object?> _pageSourceState(
    ShuyuanSourceContext inner, {
    Map<String, String>? baseCache,
    Map<String, String>? baseCacheMem,
  }) {
    final state = <String, Object?>{
      'vars': Map<String, String>.from(inner.sourceVars),
      'login': Map<String, String>.from(inner.loginInfo),
      'loginHeader': inner.loginHeaderRaw,
    };
    final base = baseCache ?? const <String, String>{};
    final baseMem = baseCacheMem ?? const <String, String>{};
    final cachePut = <String, String>{};
    for (final e in inner.cache.entries) {
      if (base[e.key] != e.value) cachePut[e.key] = e.value;
    }
    final cacheDel = <String>[];
    for (final k in base.keys) {
      if (!inner.cache.containsKey(k)) cacheDel.add(k);
    }
    if (cachePut.isNotEmpty) state['cache'] = cachePut;
    if (cacheDel.isNotEmpty) state['cacheDel'] = cacheDel;
    final memPut = <String, String>{};
    for (final e in inner.cacheMemory.entries) {
      if (baseMem[e.key] != e.value) memPut[e.key] = e.value;
    }
    final memDel = <String>[];
    for (final k in baseMem.keys) {
      if (!inner.cacheMemory.containsKey(k)) memDel.add(k);
    }
    if (memPut.isNotEmpty) state['cacheMem'] = memPut;
    if (memDel.isNotEmpty) state['cacheMemDel'] = memDel;
    return state;
  }

  /// 登录脚本执行后回传给页面的状态快照（页面侧并入 `W` 写缓冲）。
  static Map<String, Object?> _pageSourceLoginState(ShuyuanSourceContext inner,
          {Map<String, String>? baseCache,
          Map<String, String>? baseCacheMem}) =>
      _pageSourceState(inner, baseCache: baseCache, baseCacheMem: baseCacheMem);

  /// 页面 `java.getString/getStringList` 宿主求值后的净变化（相对调用前
  /// 快照）：`vars` 全量，`login`/`loginHeader`/`cache`/`cacheMem` 仅变化项。
  static Map<String, Object?> _pageRuleHostDelta(
    ShuyuanSourceContext inner, {
    required Map<String, String> baseVars,
    required Map<String, String> baseLogin,
    required String baseLoginHeader,
    required Map<String, String> baseCache,
    required Map<String, String> baseCacheMem,
  }) {
    final st = <String, Object?>{};
    st['vars'] = Map<String, String>.from(inner.sourceVars);
    var loginChanged = baseLogin.length != inner.loginInfo.length;
    if (!loginChanged) {
      for (final e in inner.loginInfo.entries) {
        if (baseLogin[e.key] != e.value) {
          loginChanged = true;
          break;
        }
      }
    }
    if (loginChanged) st['login'] = Map<String, String>.from(inner.loginInfo);
    if (baseLoginHeader != inner.loginHeaderRaw) {
      st['loginHeader'] = inner.loginHeaderRaw;
    }
    final cachePut = <String, String>{};
    for (final e in inner.cache.entries) {
      if (baseCache[e.key] != e.value) cachePut[e.key] = e.value;
    }
    final cacheDel = <String>[];
    for (final k in baseCache.keys) {
      if (!inner.cache.containsKey(k)) cacheDel.add(k);
    }
    if (cachePut.isNotEmpty) st['cache'] = cachePut;
    if (cacheDel.isNotEmpty) st['cacheDel'] = cacheDel;
    final memPut = <String, String>{};
    for (final e in inner.cacheMemory.entries) {
      if (baseCacheMem[e.key] != e.value) memPut[e.key] = e.value;
    }
    final memDel = <String>[];
    for (final k in baseCacheMem.keys) {
      if (!inner.cacheMemory.containsKey(k)) memDel.add(k);
    }
    if (memPut.isNotEmpty) st['cacheMem'] = memPut;
    if (memDel.isNotEmpty) st['cacheMemDel'] = memDel;
    return st;
  }

  /// 规则模式页面的宿主回取（UN28）：执行 `java.<method>(…)`，返回给页面的
  /// JSON 封装串（`{"ok":true,"v":…}` / `{"ok":false,"e":…}`）。
  ///
  /// 取数类刻意用**独立上下文与独立运行时**，不复用当前实例：外层阶段的重放
  /// 可能正停在无头渲染这一段，内层重放会清掉它还没结算的待办队列。登录态
  /// 与源变量经持久化存储在两个实例间同步（回取前先落盘本实例的写，回取后
  /// 把内实例的 Cookie 变更读回）。内层只结算网络与文件类重放，不弹交互界面。
  Future<String> evalPageHostCall(String method, List<Object?> args) async {
    String fail(String message) =>
        jsonEncode(<String, Object?>{'ok': false, 'e': message});
    final isLogin = method == _pageSourceLoginMethod;
    if (!isLogin && !pageHostMethods.contains(method)) {
      return fail('java.$method 在页面上下文不可用');
    }
    final source = boundSource;
    if (source == null) return fail('书源上下文尚未装填源配置');
    final isRule = method == 'getString' || method == 'getStringList';
    // 让内层实例读到本阶段的最新登录态：未落盘的写先持久化。
    try {
      await persistIfNeeded();
    } on Object catch (e) {
      AppLog.instance.w('[书源webView] 宿主回取前落盘失败: $e');
    }
    final inner = await ShuyuanSourceContext.forSource(sourceId);
    inner.bindSource(source);
    Map<String, String>? baseCache;
    Map<String, String>? baseCacheMem;
    if (isLogin) {
      // 页面在调用 login() 之前于本页写下的变量 / 登录信息 / 缓存（W 覆盖层）：
      // 基准页面与登录脚本共用同一个 BaseSource 实例，登录脚本必须能看到它们。
      if (args.isNotEmpty && args[0] is String) {
        try {
          final overlay = jsonDecode(args[0] as String);
          if (overlay is Map) {
            inner.applyRuleWebJsWrites(Map<String, dynamic>.from(overlay));
          }
        } catch (_) {}
      }
      baseCache = Map<String, String>.from(inner.cache);
      baseCacheMem = Map<String, String>.from(inner.cacheMemory);
      final loginJs = _sourceLoginJs(source);
      if (loginJs == null || loginJs.trim().isEmpty) {
        // legado `BaseSource.login()`：loginJs 为空直接返回（不报错）。
        return jsonEncode(<String, Object?>{
          'ok': true,
          'v': _pageSourceLoginState(inner,
              baseCache: baseCache, baseCacheMem: baseCacheMem),
        });
      }
    }
    Map<String, String>? baseVars;
    Map<String, String>? baseLogin;
    var baseLoginHeader = '';
    if (isRule) {
      // 页面在调用 java.getString/getStringList 之前写下的变量 / 登录信息 /
      // 缓存（W 覆盖层，页面侧追加在 args[3]）：基准页面与 WebJsExtensions
      // 共用同一个 BaseSource / CacheManager，规则求值必须能看到它们
      // （审计 §177 R59J-01）。
      if (args.length > 3 && args[3] is String) {
        try {
          final overlay = jsonDecode(args[3] as String);
          if (overlay is Map) {
            inner.applyRuleWebJsWrites(Map<String, dynamic>.from(overlay));
          }
        } catch (_) {}
      }
      baseVars = Map<String, String>.from(inner.sourceVars);
      baseLogin = Map<String, String>.from(inner.loginInfo);
      baseLoginHeader = inner.loginHeaderRaw;
      baseCache = Map<String, String>.from(inner.cache);
      baseCacheMem = Map<String, String>.from(inner.cacheMemory);
    }
    final engine = isRule ? null : JsEngine();
    final script = isLogin
        ? 'globalThis.__syInLoginScript = true;\n'
            '${_sourceLoginJs(source)}\n$_pageLoginCallJs'
        : _pageHostCallJs(method, args);
    final vfsText = engine == null
        ? null
        : (_pageVfsText ??= <String, Map<String, String>>{})
            .putIfAbsent(sourceId, () => <String, String>{});
    final vfsBytes = engine == null
        ? null
        : (_pageVfsBytes ??= <String, Map<String, String>>{})
            .putIfAbsent(sourceId, () => <String, String>{});
    try {
      return await ShuyuanSourceContext.run(inner, () async {
        inner.beginReplayAnchor();
        final deadline = DateTime.now().add(_pageHostBudget);
        inner.phaseDeadline = deadline;
        inner.deferFeedback = true;
        if (isLogin) inner.inLoginScript = true;
        if (engine != null) {
          // 虚拟文件表按源跨调用存活（见 `_pageVfsText` 注释，§142）。
          engine.evalChecked('(function () {'
              ' var t = ${jsonEncode(vfsText)};'
              ' var b = ${jsonEncode(vfsBytes)};'
              ' globalThis.__cacheFiles = Object.assign(Object.create(null), t);'
              ' globalThis.__fsBytes = Object.assign(Object.create(null), b);'
              '})()');
        }
        for (var pass = 0; pass < _pageHostMaxPasses; pass++) {
          if (isRule) {
            final value = await _evalPageRule(method, args);
            if (_pageHostSettled(inner)) {
              return jsonEncode(<String, Object?>{
                'ok': true,
                'v': value,
                'st': _pageRuleHostDelta(inner,
                    baseVars: baseVars!,
                    baseLogin: baseLogin!,
                    baseLoginHeader: baseLoginHeader,
                    baseCache: baseCache ?? const <String, String>{},
                    baseCacheMem: baseCacheMem ?? const <String, String>{}),
              });
            }
          } else {
            final result = engine!.evalChecked(script);
            final error = result.error ?? '';
            // 没有待结算的请求：结果已是最终值；脚本报错且不缺数据则带回真实错误。
            if (_pageHostSettled(inner)) {
              if (isLogin) {
                return error.isEmpty
                    ? jsonEncode(<String, Object?>{
                        'ok': true,
                        'v': _pageSourceLoginState(inner,
                            baseCache: baseCache, baseCacheMem: baseCacheMem),
                      })
                    : fail(error);
              }
              return error.isEmpty ? result.value : fail(error);
            }
          }
          if (!DateTime.now().isBefore(deadline)) break;
          await ShuyuanSourceContext.settleAjax(inner, source,
              deadline: deadline);
          await ShuyuanSourceContext.settleFileOps(inner);
        }
        return fail('${isLogin ? 'source.login' : 'java.$method'} '
            '宿主回取未在限定轮次或预算内收敛');
      });
    } on Object catch (e) {
      return fail('$e');
    } finally {
      if (engine != null) {
        try {
          final harvested =
              engine.evalChecked('(function () { return JSON.stringify({'
                  ' t: globalThis.__cacheFiles || {},'
                  ' b: globalThis.__fsBytes || {}'
                  '}); })()');
          if ((harvested.error ?? '').isEmpty && harvested.value.isNotEmpty) {
            final o = jsonDecode(harvested.value);
            if (o is Map) {
              final t = o['t'];
              if (t is Map) {
                vfsText!.clear();
                t.forEach((k, v) => vfsText['$k'] = '$v');
              }
              final b = o['b'];
              if (b is Map) {
                vfsBytes!.clear();
                b.forEach((k, v) => vfsBytes['$k'] = '$v');
              }
            }
          }
        } on Object catch (e) {
          AppLog.instance.w('[书源webView] 宿主回取后回收虚拟文件表失败: $e');
        }
      }
      engine?.dispose();
      try {
        // 内层的 Cookie / 变量 / 登录态 / cache 写入落盘后，外层实例再读回。
        await inner.persistIfNeeded();
        await refreshCookiesFromStore();
        await refreshLoginFromStore();
        await refreshSourceVarsFromStore();
        await refreshCacheFromStore();
      } on Object catch (e) {
        AppLog.instance.w('[书源webView] 宿主回取后同步登录态失败: $e');
      }
    }
  }

  // ── 作用域：Zone 传递（异步安全 / 并发隔离） ──
  //
  // 旧实现用静态 List 当栈：`run(ctx, () async {...})` 在 body 返回 Future
  // 的瞬间就 finally pop，第一个 await 之后 current 恒为 null —— JS 种子、
  // 排空回写、cookie 覆盖层、登录头、bookItemContext 全部静默失效；且静态
  // 栈在多源并发时会串上下文。Zone 随异步续体自动传播，两个问题一起解决。
  static const Object _zoneKey = #shuyuanSourceContext;

  static ShuyuanSourceContext? get current =>
      Zone.current[_zoneKey] as ShuyuanSourceContext?;

  /// 在上下文作用域内执行（空上下文直接执行，零开销）。
  static R run<R>(ShuyuanSourceContext? context, R Function() body) {
    if (context == null) return body();
    return runZoned(body, zoneValues: <Object, Object>{_zoneKey: context});
  }

  // ── 种子：注入 JS 的快照（必须深拷贝——若传活引用，JS 直改原表，
  // 排空 diff 恒为零差异，dirty/持久化标志永不触发） ──
  /// 进入作用域：备份并覆盖临时源变量（审计 M18 的「进入请求前设置」）。
  void beginTemporaryVars(Map<String, String> vars) {
    _temporaryVarsBackup ??= Map<String, String>.from(temporaryVars);
    temporaryVars
      ..clear()
      ..addAll(vars);
  }

  /// 离开作用域：恢复进入前的临时源变量（finally 恢复，不写持久存储）。
  void endTemporaryVars() {
    final backup = _temporaryVarsBackup;
    if (backup == null) return;
    temporaryVars
      ..clear()
      ..addAll(backup);
    _temporaryVarsBackup = null;
  }

  /// 暂时隐藏临时源变量后执行：发现分类脚本（legado `exploreKinds()`）的
  /// 源对象不带发现请求的临时变量，`source.getVariable()` 应读持久源变量
  /// （审计 §177 R59-01）。执行结束恢复，不写持久存储。
  Future<T> runWithoutTemporaryVars<T>(Future<T> Function() body) async {
    if (temporaryVars.isEmpty) return body();
    final saved = Map<String, String>.from(temporaryVars);
    temporaryVars.clear();
    try {
      return await body();
    } finally {
      temporaryVars
        ..clear()
        ..addAll(saved);
    }
  }

  Map<String, dynamic> toSeed() {
    // §190 R69-01：缺省 UA 在每次求值当下按实时 UA 解析（全局默认 UA /
    // 宿主级覆盖可能在两次 eval 间变化），不能沿用 bindSource 时的静态种子。
    final metaSeed = Map<String, dynamic>.from(sourceMeta);
    final liveUa = resolveDefaultUserAgent();
    if (liveUa.isNotEmpty) metaSeed['defaultUserAgent'] = liveUa;
    return <String, dynamic>{
        'sourceId': sourceId,
        'sourceKey': bookSourceUrl.isNotEmpty ? bookSourceUrl : sourceId,
        'sourceVars': Map<String, String>.from(sourceVars),
        'temporaryVars': Map<String, String>.from(temporaryVars),
        'sourceMeta': metaSeed,
        'bookVars': Map<String, String>.from(bookVars),
        'bookBigVars': Map<String, String>.from(bookBigVars),
        'bookInfo': Map<String, String>.from(bookInfo),
        'cookies': {
          for (final e in cookies.entries)
            e.key: Map<String, String>.from(e.value),
        },
        'loginInfo': Map<String, String>.from(loginInfo),
        'loginHeader': Map<String, String>.from(loginHeader),
        'loginHeaderRaw': loginHeaderRaw,
        'readConfigJson': readConfigJson,
        'themeConfigJson': themeConfigJson,
        'themeMode': themeMode,
        'cache': <String, String>{
          for (final e in cache.entries)
            if (!_cacheExpired(e.key)) e.key: e.value,
        },
        // 内存层：不落盘、无 TTL，随种子下发（legado getFromMemory 先于磁盘）。
        'cacheMemory': Map<String, String>.from(cacheMemory),
        // 二进制缓存条目：量小（零语料按图片/字体/密钥的用法），随种子下发；
        // 文本表已是增量通道，这里不做额外推送。
        'cacheBytes': Map<String, String>.from(cacheBytes),
        // ajaxCache 不进种子：它随 settle 轮次单调增长，若每轮都序列化整个
        // 缓存进 JS 源码，长目录会退化成 O(n²)（几十页正文 = 每次 eval
        // 重建数 MB 字符串）。改由 JsEngine 增量推送进 JS 全局 __ajaxCache。
      };
  }

  // ── 排空：JS 写操作日志回放（ops 与 toasts 同款 splice 模式——显式操作
  // 序列，删除/覆盖不依赖状态 diff，规避共享引用与墓碑不可见问题） ──
  void applyOps(List<dynamic> ops) {
    for (final op in ops) {
      if (op is! Map) continue;
      final type = op['op']?.toString() ?? '';
      final a = op['a']?.toString() ?? '';
      final b = op['b']?.toString() ?? '';
      switch (type) {
        case 'setCookie':
          // legado `CookieStore.setCookie(url, cookie)`：按域名整串覆盖写入
          //（旧串里没有的键必须消失——同名保留其余键是 replaceCookie 语义）。
          // 旧实现只解析单个 name=value 并 upsert，旧 cookie 永不消失。
          final ckHost = _hostOf(a);
          cookies.removeWhere(
              (_, meta) => (meta['host'] ?? '').toLowerCase().trim() == ckHost);
          for (final part in b.split(';')) {
            final i = part.indexOf('=');
            if (i <= 0) continue;
            final ckName = part.substring(0, i).trim();
            final ckValue = part.substring(i + 1).trim();
            if (ckName.isEmpty) continue;
            // legado cookieToMap：值非空或字面量 "null" 才收录。
            if (ckValue.isEmpty && ckValue != 'null') continue;
            cookies[cookieKeyOf(ckHost, '', ckName)] = {
              'value': ckValue,
              'host': ckHost,
              'name': ckName,
            };
          }
          cookiesDirty = true;
        case 'clearCookie':
          // legado CookieStore.clear() 只清 OkHttp 出站会话罐；本应用无该罐，
          // 保留「清空本源覆盖层」为已登记超集，改用独立 op，不再借空 host
          // 的 removeCookie 表达。
          cookies.clear();
          cookiesDirty = true;
        case 'removeCookie':
          final host = _hostOf(a);
          // 空地址定位不到域：legado removeCookie('') 不会整库清空。旧实现
          // 经 hostMatches('', '')==true 全清（清空走 clearCookie）。
          if (host.isNotEmpty) {
            cookies.removeWhere((_, meta) =>
                _hostMatch((meta['host'] ?? '').toLowerCase().trim(), host));
            cookiesDirty = true;
          }
        case 'sourceVar':
          if (sourceVars[a] != b) {
            sourceVars[a] = b;
            markSourceVarsDirty();
          }
        case 'sourceVarDel':
          // `putVariable(key, null)`：显式删除，不能写成空串（空串仍是
          // 一个存在的值，取值链会命中它并阻断后续层）。
          if (sourceVars.remove(a) != null) markSourceVarsDirty();
        case 'bookVar':
          // 阈值分流与 legado 一致：≥10000 字符落大变量，普通值落 variableMap。
          if (b.length >= XiaoshuoBook.bigVariableThreshold) {
            bookVars.remove(a);
            bookVarsDeleted.remove(a);
            bookBigVars[a] = b;
            bookBigVarsDeleted.remove(a);
          } else {
            bookVars[a] = b;
            bookVarsDeleted.remove(a);
            bookBigVars.remove(a);
          }
        case 'bookVarDel':
          bookVars.remove(a);
          bookVarsDeleted.add(a);
          bookBigVars.remove(a);
          bookBigVarsDeleted.add(a);
        case 'bookBigVar':
          bookBigVars[a] = b;
          bookBigVarsDeleted.remove(a);
        case 'bookBigVarDel':
          bookBigVars.remove(a);
          bookBigVarsDeleted.add(a);
        case 'bookField':
          bookInfo[a] = b;
          bookInfoTouched.add(a);
        case 'concurrentRate':
          // source.putConcurrent / java.putConcurrent：运行期调整并发率。
          ConcurrentRateLimiter.updateConcurrentRate(
              bookSourceUrl.isNotEmpty ? bookSourceUrl : sourceId, a);
        case 'open':
          // java.open(name,url,title,origin)：宿主 UI 请求（登录/搜索/发现），
          // 由回调调用方在求值结束后排空执行。载荷为 JSON 数组。
          try {
            final decoded = jsonDecode(a);
            if (decoded is List && decoded.isNotEmpty) {
              openRequests.add(<String, String>{
                'name': decoded[0]?.toString() ?? '',
                'url': decoded.length > 1 ? decoded[1]?.toString() ?? '' : '',
                'title': decoded.length > 2 ? decoded[2]?.toString() ?? '' : '',
                'origin':
                    decoded.length > 3 ? decoded[3]?.toString() ?? '' : '',
              });
            }
          } catch (_) {}
        case 'searchBook':
          // java.searchBook(key, title)：载荷为 JSON 数组 [key, title]。
          try {
            final decoded = jsonDecode(a);
            if (decoded is List && decoded.isNotEmpty) {
              searchRequests.add(<String, String>{
                'key': decoded[0]?.toString() ?? '',
                'title': decoded.length > 1 ? decoded[1]?.toString() ?? '' : '',
              });
            }
          } catch (_) {}
        case 'cachePut':
          // 占位符值（本轮未回填的 ajax/webview 结果）不能落持久缓存：
          // 脚本常把取数结果拼进 headers 再 cache.put，一旦把带
          // `__WEBVIEW_n__` 的脏值存下来，后续重放轮会命中它而不再重建
          // （legado 的桥是同步的，缓存里只会出现真实响应）。
          if (!_hasReplayPlaceholderValue(b)) {
            cache[a] = b;
            cacheMemory[a] = b;
            cacheBytes.remove(a);
            final saveTime = int.tryParse(op['c']?.toString() ?? '') ?? 0;
            if (saveTime > 0) {
              cacheDeadlines[a] =
                  DateTime.now().millisecondsSinceEpoch + saveTime * 1000;
            } else {
              cacheDeadlines.remove(a);
            }
            cacheDirty = true;
            _trimCache();
          }
        case 'cacheMemPut':
          // cache.putMemory：只写内存层，不落盘（legado memoryLruCache）。
          if (!_hasReplayPlaceholderValue(b)) cacheMemory[a] = b;
        case 'cacheMemDel':
          // cache.deleteMemory：只清内存层，持久层仍可读。
          cacheMemory.remove(a);
        case 'cachePutBytes':
          // cache.put(key, byte[])：legado CacheManager 的二进制分支。
          // 与文本条目同键空间（后写覆盖），存取走 cacheBytes 表。
          // TTL 与文本分支一致：saveTime 秒；缺省/0 表示永久，此时清掉同键
          // 可能残留的旧 deadline。
          if (!_hasReplayPlaceholderValue(b)) {
            cacheBytes[a] = b;
            cache.remove(a);
            final saveTime = int.tryParse(op['c']?.toString() ?? '') ?? 0;
            if (saveTime > 0) {
              cacheDeadlines[a] =
                  DateTime.now().millisecondsSinceEpoch + saveTime * 1000;
            } else {
              cacheDeadlines.remove(a);
            }
            cacheDirty = true;
            _trimCache();
          }
        case 'cacheDel':
          cache.remove(a);
          cacheBytes.remove(a);
          cacheDeadlines.remove(a);
          cacheMemory.remove(a);
          cacheDirty = true;
        case 'refreshJSLib':
          jsLibRefreshRequested = true;
        case 'ajax':
          // 脚本发起的网络请求记录（settle 循环抓取）。按 URL 去重。
          if (!ajaxPending.contains(a)) ajaxPending.add(a);
          if (initUrlRequested) ajaxAfterInitUrl.add(a);
          _markReplayOrder(_opSeqOf(op), 'ajax', a);
          final timeoutMs = int.tryParse(b);
          if (timeoutMs != null && timeoutMs > 0) {
            ajaxTimeouts[a] = timeoutMs;
          }
          // 标记：[s] 串行；`b<id>` 批；`b1<id>` 批且跳过限流；`t<id>` /
          // `t1<id>` 测速批（isTest）。普通 java.ajax/get/post/head/connect
          // 记 `s`（legado 每次调用阻塞完成后才继续，后一个请求可能依赖
          // 前一个写入的 cookie/token，不能并发）。
          final flags = op['c']?.toString() ?? '';
          // 尾缀 `+w<ms>`：脚本 `Thread.sleep` 累积的等待时长，settle 在
          // 真正发这条请求前等待（沙箱不能阻塞 isolate）。
          var mainFlags = flags;
          final sleepMatch = RegExp(r'\+w(\d+)$').firstMatch(flags);
          if (sleepMatch != null) {
            mainFlags = flags.substring(0, sleepMatch.start);
            final sleepMs = int.tryParse(sleepMatch.group(1) ?? '') ?? 0;
            if (sleepMs > 0) ajaxDelays[a] = sleepMs;
          }
          // 审计 R78-02：syOp 统一把 `Thread.sleep` 记在 op 的 `w` 字段。
          final ajaxOpDelay = int.tryParse(op['w']?.toString() ?? '') ?? 0;
          if (ajaxOpDelay > 0) ajaxDelays[a] = ajaxOpDelay;
          final m = RegExp(r'^([bt])(1?)(.*)$').firstMatch(mainFlags);
          if (m != null) {
            ajaxBatch.add(a);
            ajaxBatchIds[a] = m.group(3) ?? '';
            if ((m.group(2) ?? '').isNotEmpty) ajaxSkipRateLimit.add(a);
            if (m.group(1) == 't') ajaxTestKeys.add(a);
          }
        case 'ajaxBytes':
          // bodyAsBytes 的二进制重放请求（同一 URL 可能同时被记录为
          // 'ajax'，settle 按并集抓取一次、双缓存填充）。
          if (!ajaxBytesPending.contains(a)) ajaxBytesPending.add(a);
          if (initUrlRequested) ajaxAfterInitUrl.add(a);
          // 审计 R78-02：downloadFile / zip 读取的二进制请求同样带等待
          // （ajaxBytes 键就是请求键，参与 settleAjax 的 ajaxDelays 查找）。
          final bytesOpDelay = int.tryParse(op['w']?.toString() ?? '') ?? 0;
          if (bytesOpDelay > 0) ajaxDelays[a] = bytesOpDelay;
          _markReplayOrder(_opSeqOf(op), 'ajax', a);
        case 'browserOpen':
          var title = b;
          var html = '';
          var openOptions = '';
          try {
            final decoded = jsonDecode(b);
            if (decoded is List) {
              title = decoded.isNotEmpty ? '${decoded[0] ?? ''}' : '';
              html = decoded.length > 1 ? '${decoded[1] ?? ''}' : '';
              // showBrowser 第 4 参数（legado 面板选项 JSON，含
              // heightPercentage 等），原样存给宿主解析。
              openOptions = decoded.length > 2 ? '${decoded[2] ?? ''}' : '';
            }
          } catch (_) {}
          kindBrowserOpens.add(<String, String>{
            'url': a,
            'title': title,
            'html': html,
            'options': openOptions,
            // 审计 R78-02：`Thread.sleep` 后的 startBrowser/showBrowser，
            // 打开前等待（交互宿主落地 browserOpen 时消费）。
            'delay': '${int.tryParse(op['w']?.toString() ?? '') ?? 0}',
          });
        case 'browserAwait':
          // startBrowserAwait：a=键，b=[url, title, refetch, html]。
          // 审计 R78-02：脚本 sleep 在该键真正开始浏览器交互前等待。
          final baOpDelay = int.tryParse(op['w']?.toString() ?? '') ?? 0;
          if (baOpDelay > 0) interactiveDelays[a] = baOpDelay;
          if (!browserAwaitPending.contains(a)) {
            browserAwaitPending.add(a);
            try {
              final decoded = jsonDecode(b);
              if (decoded is List) {
                browserAwaitArgs[a] = <String>[
                  for (final e in decoded) e?.toString() ?? '',
                ];
              }
            } catch (_) {}
          }
          _markReplayOrder(_opSeqOf(op), 'interactive', a);
        case 'verificationCode':
          // getVerificationCode：a=键，b=图片 URL。
          // 审计 R78-02：脚本 sleep 在该键真正弹验证码前等待。
          final vcOpDelay = int.tryParse(op['w']?.toString() ?? '') ?? 0;
          if (vcOpDelay > 0) interactiveDelays[a] = vcOpDelay;
          if (!verificationPending.contains(a)) {
            verificationPending.add(a);
            verificationArgs[a] = b;
          }
          _markReplayOrder(_opSeqOf(op), 'interactive', a);
        case 'fileOp':
          // 文件/归档族本地运算（unzipFile / getZipStringContent /
          // readTxtFile 文本解码）：a=运算键，b=JSON 载荷，settle 同步执行。
          // 审计 R78-02：脚本 sleep 在该键真正执行前等待。
          final fileOpDelay = int.tryParse(op['w']?.toString() ?? '') ?? 0;
          if (fileOpDelay > 0) fileDelays[a] = fileOpDelay;
          if (!fileOpPending.contains(a)) {
            fileOpPending.add(a);
            fileOpArgs[a] = b;
          }
          // 同样登记到重放序列：基准这几条桥是**同步**调用（调用点即完成），
          // 只登记队列会让「纯文件脚本」排不进任何分段——settle 段循环为空、
          // 结算永不执行，重放到预算耗尽（审计 §65.3.1）。
          _markReplayOrder(_opSeqOf(op), 'fileOp', a);
        case 'refreshKinds':
          // 按求值上下文分派（审计 UN32）：登录脚本里的 refreshExplore 等价
          // legado `SourceLoginJsExtensions.refreshExplore` → reUiView，要重建
          // 登录表单；其他阶段才刷新发现页选项栏。
          if (inLoginScript) {
            loginViewReloadRequested = true;
          } else {
            kindRefreshRequested = true;
            // legado `BaseSource.refreshExplore()` 当场清 ACache + 内存快照；
            // `clear` 先同步把内存条目置空、再异步删持久层，后续 load 立即
            // 未命中；本轮脚本照常产出，结果由调用方在 settle 后写回
            // （审计 §177 R59-02：旧实现只在下次入口消费，导致首次结果
            // 写回缓存后又被入口清掉、下次仍重跑）。
            final key = bookSourceUrl.trim().isNotEmpty
                ? bookSourceUrl.trim()
                : sourceId;
            unawaited(ShuyuanExploreKindsStore.clear(key));
          }
        case 'loginData':
          // `java.upLoginData(data)`：`null` = 重置为当前行默认值；对象 /
          // RowUi 数组 = 增量（对象里 `{k: null}` → 清空该字段，§153 R38-07）。
          // reset / 增量按调用顺序入队，先后次序不丢失（§156 R40-05）。
          try {
            final decoded = jsonDecode(a);
            if (decoded == null) {
              pendingLoginPushes.add(const ShuyuanLoginFormPush.reset());
            } else {
              final delta = <String, String>{};
              if (decoded is Map) {
                decoded.forEach((k, v) {
                  if (k != null) delta[k.toString()] = v?.toString() ?? '';
                });
              } else if (decoded is List) {
                for (final item in decoded) {
                  if (item is Map) {
                    final name = item['name'] ?? item['viewName'];
                    final value = item['value'] ?? item['text'];
                    if (name != null) {
                      delta[name.toString()] = value?.toString() ?? '';
                    }
                  }
                }
              }
              if (delta.isNotEmpty) {
                pendingLoginPushes.add(ShuyuanLoginFormPush.delta(delta));
              }
            }
          } catch (_) {}
        case 'loginViewReload':
          loginViewReloadRequested = true;
        case 'refreshTocUrl':
          bookInfoRefreshRequested = true;
        case 'reGetBook':
          // preUpdateJs 专属：宿主按书名/作者精确搜索改写 bookUrl 后重取详情。
          // 非目录阶段的调用无人消费（legado 直接抛 IllegalStateException，
          // 沙箱侧无法回溯已完成的脚本，按无害 no-op 记录偏差）。
          reGetBookRequested = true;
          try {
            final decoded = jsonDecode(a);
            if (decoded is Map<String, dynamic>) reGetBookArgs = decoded;
          } catch (_) {
            reGetBookArgs = null;
          }
        case 'initUrl':
          initUrlRequested = true;
        case 'copyText':
          copiedTexts.add(a);
        case 'webview':
          // 脚本发起的无头 WebView 取源（settle 循环执行）。参数为
          // [html, url, js, delay, resultJson, sourceRegex, overrideUrlRegex,
          //  ruleMode, cacheFirst, headersJson] 的 JSON 数组，b 里带着。
          // 同键重放（如动态源 header 经规则桥求解后脚本重跑）要用最新
          // 参数覆盖：旧实现仅在首次登记时写 args，首个未解析 headers
          // 快照会固化到 settle 执行。
          if (!webviewPending.contains(a)) webviewPending.add(a);
          // 审计 R78-02：脚本 sleep 在该键真正加载 WebView 前等待。
          final webviewOpDelay = int.tryParse(op['w']?.toString() ?? '') ?? 0;
          if (webviewOpDelay > 0) webviewDelays[a] = webviewOpDelay;
          try {
            final decoded = jsonDecode(b);
            if (decoded is List) {
              webviewArgs[a] = <String>[
                for (final e in decoded) e?.toString() ?? '',
              ];
            }
          } catch (_) {}
          _markReplayOrder(_opSeqOf(op), 'webview', a);
        case 'loginInfo':
          try {
            var decoded = jsonDecode(a);
            if (decoded is String) {
              try {
                decoded = jsonDecode(decoded);
              } catch (_) {}
            }
            if (decoded is Map) {
              loginInfo
                ..clear()
                ..addAll(<String, String>{
                  for (final e in decoded.entries)
                    e.key.toString(): e.value?.toString() ?? '',
                });
              loginDirty = true;
            }
          } catch (_) {}
        case 'loginInfoDel':
          if (a.isEmpty) {
            loginInfo.clear();
          } else {
            loginInfo.remove(a);
          }
          loginDirty = true;
        case 'loginHeader':
          // 旧头是否带 Cookie：换头后旧覆盖层要不要清，取决于它是不是
          // 上一次登录头带进来的（审计 §94）。
          final prevHadCookie = loginHeader.entries.any((e) =>
              e.key.toLowerCase() == 'cookie' && e.value.trim().isNotEmpty);
          try {
            final decoded = jsonDecode(a);
            if (decoded is String) {
              // legado putLoginHeader(String)：原样保存；getLoginHeaderMap()
              // 再按 JSON 解析（非 JSON 文本解析失败即视为无请求头）。
              loginHeaderRaw = decoded;
              loginHeader.clear();
              try {
                final parsed = jsonDecode(decoded);
                if (parsed is Map) {
                  parsed.forEach((k, v) =>
                      loginHeader[k.toString()] = v?.toString() ?? '');
                }
              } catch (_) {}
              loginDirty = true;
              _syncCookieOverlayFromLoginHeader(prevHadCookie: prevHadCookie);
            } else if (decoded is Map) {
              loginHeader
                ..clear()
                ..addAll(<String, String>{
                  for (final e in decoded.entries)
                    e.key.toString(): e.value?.toString() ?? '',
                });
              loginHeaderRaw = jsonEncode(loginHeader);
              loginDirty = true;
              _syncCookieOverlayFromLoginHeader(prevHadCookie: prevHadCookie);
            }
          } catch (_) {}
        case 'loginHeaderDel':
          loginHeaderRaw = '';
          loginHeader.clear();
          loginDirty = true;
          // legado `BaseSource.removeLoginHeader`：同时清本源 Cookie 覆盖层。
          _dropCookieOverlayForSource();
      }
    }
  }

  /// cache 条目是否已过期（legado CacheManager：deadline 0/缺省 = 永久）。
  bool _cacheExpired(String key) {
    final d = cacheDeadlines[key];
    return d != null && d <= DateTime.now().millisecondsSinceEpoch;
  }

  /// URL/标签 → host（与 JS 侧 syHost 同口径）。
  static String _hostOf(String url) {
    final s = url.trim();
    final m = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://([^/?#]+)').firstMatch(s);
    var host = m != null
        ? m.group(1)!
        : (s.contains('/') ? s.substring(0, s.indexOf('/')) : s);
    host = host.split('@').last.split(':').first.toLowerCase().trim();
    return host;
  }

  /// host 匹配：cookie 只向「同域或子域」下发（RFC 6265 domain-match）。
  ///
  /// 旧实现用无点边界的 `endsWith`，`evil-example.com` 会被判为命中
  /// `example.com`（把登录 cookie 送给仿冒域），且允许反向匹配把子域
  /// cookie 发给父域。
  @visibleForTesting
  static bool hostMatches(String cookieHost, String requestHost) {
    final ch = cookieHost.toLowerCase().trim();
    final h = requestHost.toLowerCase().trim();
    if (ch.isEmpty || h.isEmpty) return true; // 未记录 host：视为全局
    return h == ch || h.endsWith('.$ch');
  }

  static bool _hostMatch(String cookieHost, String requestHost) =>
      hostMatches(cookieHost, requestHost);

  /// 合并两段 Cookie 头：后者同名覆盖前者，其余按首次出现的顺序保留。
  static String _mergeCookieHeader(String? existing, String overlay) {
    final order = <String>[];
    final map = <String, String>{};
    void add(String raw) {
      for (final part in raw.split(';')) {
        final idx = part.indexOf('=');
        if (idx <= 0) continue;
        final name = part.substring(0, idx).trim();
        if (name.isEmpty) continue;
        if (!map.containsKey(name)) order.add(name);
        map[name] = part.substring(idx + 1).trim();
      }
    }

    if (existing != null && existing.isNotEmpty) add(existing);
    add(overlay);
    return order.map((n) => '$n=${map[n]}').join('; ');
  }

  /// Set-Cookie `Domain` 是否可被请求 host 接受（OkHttp `Cookie.parseAll`
  /// 的 domain-match 口径）：完全相等，或是请求 host 的父域；请求 host 为
  /// IP 字面量时只接受完全相同。
  @visibleForTesting
  static bool domainMatchesRequestHost(String domain, String requestHost) {
    final d = domain.toLowerCase().trim();
    final h = requestHost.toLowerCase().trim();
    if (d.isEmpty || h.isEmpty) return false;
    if (d == h) return true;
    if (_ipv4Pattern.hasMatch(h) || h.contains(':')) return false;
    return h.endsWith('.$d');
  }

  static final RegExp _ipv4Pattern = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');

  /// 公共后缀 / 单标签域黑名单（只覆盖常见注册后缀，够拦住「响应下发
  /// `Domain=.com` 就把 cookie 撒到整个顶级域」这类构造）。
  static const Set<String> _publicSuffixes = <String>{
    'com',
    'net',
    'org',
    'edu',
    'gov',
    'mil',
    'int',
    'info',
    'biz',
    'name',
    'io',
    'co',
    'me',
    'tv',
    'cc',
    'xyz',
    'top',
    'site',
    'online',
    'club',
    'vip',
    'shop',
    'app',
    'dev',
    'pro',
    'mobi',
    'asia',
    'link',
    'live',
    'cn',
    'hk',
    'tw',
    'mo',
    'jp',
    'kr',
    'sg',
    'my',
    'th',
    'vn',
    'ph',
    'id',
    'in',
    'pk',
    'bd',
    'ru',
    'ua',
    'de',
    'fr',
    'uk',
    'eu',
    'nl',
    'se',
    'no',
    'fi',
    'dk',
    'pl',
    'it',
    'es',
    'pt',
    'ch',
    'at',
    'be',
    'cz',
    'gr',
    'tr',
    'us',
    'ca',
    'mx',
    'br',
    'ar',
    'cl',
    'au',
    'nz',
    'za',
    'eg',
    'ir',
    'il',
    'com.cn',
    'net.cn',
    'org.cn',
    'gov.cn',
    'edu.cn',
    'ac.cn',
    'com.hk',
    'org.hk',
    'net.hk',
    'edu.hk',
    'gov.hk',
    'com.tw',
    'org.tw',
    'net.tw',
    'edu.tw',
    'gov.tw',
    'com.mo',
    'co.jp',
    'ne.jp',
    'or.jp',
    'ac.jp',
    'go.jp',
    'co.kr',
    'or.kr',
    'co.uk',
    'org.uk',
    'ac.uk',
    'gov.uk',
    'co.nz',
    'org.nz',
    'com.au',
    'net.au',
    'org.au',
    'com.br',
    'com.mx',
    'com.ar',
    'co.in',
    'com.sg',
    'com.my',
    'co.id',
    'com.tr',
    'com.ru',
    'co.za',
  };

  static bool _isPublicSuffixDomain(String domain) {
    if (!domain.contains('.')) return true; // 单标签：必然是 TLD
    return _publicSuffixes.contains(domain);
  }

  /// 取 host 匹配的 cookie 覆盖层（后缀匹配：cookie host 或请求 host 任一
  /// 为对方后缀即命中，兼容登录域与站点域不同的情况）。
  ///
  /// 登录头里的 Cookie 合并进覆盖层（legado `BaseSource.putLoginHeader`
  /// → `CookieStore.replaceCookie` 实际是 `cookieMap.putAll`：同名覆盖、
  /// 其余旧键保留）。
  ///
  /// 旧实现先清光同 host 全部键再写入，源先 `setCookie(a=1)` 再
  /// `putLoginHeader(Cookie: b=2)` 时只剩 `b=2`。
  void replaceCookiesFromHeader(String cookieHeader) {
    final host = _sourceCookieHost();
    if (host.isEmpty || cookieHeader.trim().isEmpty) return;
    var changed = false;
    for (final part in cookieHeader.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      final name = part.substring(0, idx).trim();
      if (name.isEmpty) continue;
      final value = part.substring(idx + 1).trim();
      final existingKey = _findCookieKeyForHost(host, name);
      if (existingKey != null) {
        final prev = cookies[existingKey]!;
        if (prev['value'] == value) continue;
      }
      // 同名键沿用原有 Path/Secure/Expires：登录头只给出 name=value，
      // 不能把带属性的持久条目退化成会话条目。
      final key = existingKey ?? cookieKeyOf(host, '', name);
      final next = <String, String>{...?cookies[key]};
      next['value'] = value;
      next['host'] = host;
      next['name'] = name;
      cookies[key] = next;
      changed = true;
    }
    if (changed) {
      cookiesDirty = true;
      _trimCookies();
    }
  }

  /// legado `BaseSource.removeLoginHeader`：清登录头并同步清本源 Cookie
  /// 覆盖层（旧实现只清头，退出登录后旧 Cookie 仍随请求发送）。
  void removeLoginHeader() {
    loginHeader.clear();
    loginHeaderRaw = '';
    loginDirty = true;
    _dropCookieOverlayForSource();
  }

  String _sourceCookieHost() {
    final key = bookSourceUrl.trim();
    if (key.isEmpty) return '';
    return Uri.tryParse(key)?.host.toLowerCase() ?? '';
  }

  void _dropCookieOverlayForSource() {
    final host = _sourceCookieHost();
    if (host.isEmpty) return;
    final before = cookies.length;
    cookies.removeWhere((_, meta) => hostMatches(meta['host'] ?? '', host));
    if (cookies.length != before) cookiesDirty = true;
  }

  void _syncCookieOverlayFromLoginHeader({bool prevHadCookie = false}) {
    String? cookie;
    loginHeader.forEach((k, v) {
      if (k.toLowerCase() == 'cookie' && v.trim().isNotEmpty) cookie = v;
    });
    final value = cookie;
    if (value != null) {
      replaceCookiesFromHeader(value);
    } else if (prevHadCookie) {
      // 换成不含 Cookie 的新登录头：旧覆盖层是上一次登录头带进来的，
      // 与 `loginHeaderDel` 同口径清掉（审计 §94）。旧头本来就没 Cookie
      // 时不碰 Cookie 库，避免误删响应 Set-Cookie 落下的会话。
      _dropCookieOverlayForSource();
    }
  }

  /// 发送前按 Cookie 属性过滤（审计 RJ112）：
  /// - `path`：RFC 6265 path-match，缺省 `/`（旧条目按全站生效，不改变行为）；
  /// - `secure`：只对 https 请求回放；
  /// - `expires`/`max-age`：到期的条目直接丢弃并置脏，不再发送。
  Map<String, String> cookiesForHost(String host,
      {String path = '/', bool secure = false}) {
    final h = host.toLowerCase().trim();
    if (h.isEmpty || cookies.isEmpty) return const {};
    final now = DateTime.now().millisecondsSinceEpoch;
    final expired = <String>[];
    final out = <String, String>{};
    cookies.forEach((key, meta) {
      if (!hostMatches(meta['host'] ?? '', h)) return;
      final cookiePath = meta['path'] ?? '';
      if (cookiePath.isNotEmpty && !pathMatches(cookiePath, path)) return;
      if (meta['secure'] == '1' && !secure) return;
      final exp = int.tryParse(meta['expires'] ?? '') ?? 0;
      if (exp > 0 && exp <= now) {
        expired.add(key);
        return;
      }
      out[cookieNameOf(key, meta)] = meta['value'] ?? '';
    });
    if (expired.isNotEmpty) {
      for (final key in expired) {
        cookies.remove(key);
      }
      cookiesDirty = true;
    }
    return out;
  }

  /// RFC 6265 `path-match`：请求路径等于 cookie path，或 cookie path 是请求
  /// 路径的前缀且边界落在 `/` 上（`/a` 不能匹配 `/abc`）。
  @visibleForTesting
  static bool pathMatches(String cookiePath, String requestPath) {
    final cp = cookiePath.isEmpty ? '/' : cookiePath;
    var rp = requestPath.trim();
    if (rp.isEmpty) rp = '/';
    if (rp == cp) return true;
    if (!rp.startsWith(cp)) return false;
    if (cp.endsWith('/')) return true;
    return rp.length > cp.length && rp.codeUnitAt(cp.length) == 0x2F;
  }

  /// 响应 Set-Cookie 写入覆盖层（legado `CookieManager.saveResponse` 对等：
  /// OkHttp 拦截器对每个响应按域保存、后续请求自动回放）。
  ///
  /// 旧实现只读不写：服务端在首个响应下发的会话 cookie（鉴权/防爬握手）
  /// 全部丢失，后续 API/列表请求不带 cookie → 服务端按未授权返回空数据，
  /// 表现为「发现页和分类页都解析不到内容」。
  ///
  /// Domain 属性优先（去前导点）；缺省落在请求 host。Max-Age<=0 / 过期时间
  /// 已过依浏览器语义删除同名 cookie。Path/Secure/过期时间随条目保存，发送
  /// 时参与匹配（审计 RJ112）。
  ///
  /// 没有 Max-Age / Expires 的是**会话 cookie**（标记 `s=1`）：只在本次运行
  /// 内回放，落盘时跳过，避免把会话凭据写进本地持久层跨重启继续发送。
  void applyResponseCookies(String requestUrl, List<String>? setCookies) {
    if (setCookies == null || setCookies.isEmpty) return;
    final reqHost = _hostOf(requestUrl);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    var changed = false;
    for (final raw in setCookies) {
      final header = raw.trim();
      if (header.isEmpty) continue;
      final segments = header.split(';');
      final pair = segments.first;
      final eq = pair.indexOf('=');
      if (eq <= 0) continue;
      final name = pair.substring(0, eq).trim();
      final value = pair.substring(eq + 1).trim();
      if (name.isEmpty) continue;

      var host = reqHost;
      // 缺省 Path 取 `/`：浏览器按请求目录推导，但基准（legado）只按域回放，
      // 这里保留「未声明 Path = 全站生效」，避免把源依赖的会话 cookie 在
      // 子路径上静默丢掉（显式声明的 Path 仍参与匹配）。
      var path = '/';
      var secure = false;
      var maxAge = 0;
      var hasMaxAge = false;
      var expiresMs = 0;
      var domainRejected = false;
      for (var i = 1; i < segments.length; i++) {
        final seg = segments[i];
        final sep = seg.indexOf('=');
        final key =
            (sep >= 0 ? seg.substring(0, sep) : seg).trim().toLowerCase();
        final val = sep >= 0 ? seg.substring(sep + 1).trim() : '';
        if (key == 'domain' && val.isNotEmpty) {
          final declared = val
              .toLowerCase()
              .replaceFirst(RegExp(r'^\.+'), '')
              .replaceFirst(RegExp(r'\.+$'), '');
          // OkHttp `Cookie.parseAll` 口径：Domain 必须与请求
          // host 域匹配（只能下发给自己或父域），且不得是公共后缀/单标签域。
          // 不满足时整条 Set-Cookie 丢弃，不能采信响应声明的任意域。
          if (!domainMatchesRequestHost(declared, reqHost) ||
              _isPublicSuffixDomain(declared)) {
            domainRejected = true;
          } else {
            host = declared;
          }
        } else if (key == 'path' && val.isNotEmpty) {
          path = val.startsWith('/') ? val : '/$val';
        } else if (key == 'secure') {
          secure = true;
        } else if (key == 'max-age') {
          final parsed = int.tryParse(val);
          if (parsed != null) {
            maxAge = parsed;
            hasMaxAge = true;
          }
        } else if (key == 'expires') {
          final parsed = _parseHttpDate(val);
          if (parsed != null) expiresMs = parsed;
        }
      }

      if (domainRejected) continue;

      // 删除按 RFC 6265 的 (domain, path, name) 三元组定位，不能误删别的域
      // 或别的路径上的同名 cookie。
      final entryKey = cookieKeyOf(host, path, name);
      if (hasMaxAge) {
        if (maxAge <= 0) {
          if (cookies.remove(entryKey) != null) changed = true;
          continue;
        }
        expiresMs = nowMs + maxAge * 1000;
      } else if (expiresMs > 0 && expiresMs <= nowMs) {
        // Expires 已过 = 删除（浏览器口径）。
        if (cookies.remove(entryKey) != null) changed = true;
        continue;
      }

      final next = <String, String>{
        'value': value,
        'host': host,
        'name': name,
        'path': path,
      };
      if (secure) next['secure'] = '1';
      if (expiresMs > 0) {
        next['expires'] = '$expiresMs';
      } else {
        next['s'] = '1';
      }
      final prev = cookies[entryKey];
      if (prev == null || !_sameCookieMeta(prev, next)) {
        cookies[entryKey] = next;
        changed = true;
      }
    }
    if (changed) {
      cookiesDirty = true;
      _trimCookies();
    }
  }

  static bool _sameCookieMeta(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) return false;
    for (final e in b.entries) {
      if (a[e.key] != e.value) return false;
    }
    return true;
  }

  static int? _parseHttpDate(String value) {
    // RFC 1123 主格式：`Wed, 21 Oct 2015 07:28:00 GMT`（其余两种历史格式
    // 只在极老站点出现，解析失败按会话 cookie 处理）。
    final m = RegExp(r'(\d{1,2})[ -]([A-Za-z]{3})[ -](\d{2,4})[ T]'
            r'(\d{1,2}):(\d{2}):(\d{2})')
        .firstMatch(value);
    if (m == null) return null;
    final day = int.tryParse(m.group(1) ?? '');
    final month = _months[m.group(2)?.toLowerCase() ?? ''];
    var year = int.tryParse(m.group(3) ?? '');
    final hour = int.tryParse(m.group(4) ?? '');
    final minute = int.tryParse(m.group(5) ?? '');
    final second = int.tryParse(m.group(6) ?? '');
    if (day == null ||
        month == null ||
        year == null ||
        hour == null ||
        minute == null ||
        second == null) {
      return null;
    }
    if (year < 100) year += 2000;
    return DateTime.utc(year, month, day, hour, minute, second)
        .millisecondsSinceEpoch;
  }

  static const Map<String, int> _months = <String, int>{
    'jan': 1,
    'feb': 2,
    'mar': 3,
    'apr': 4,
    'may': 5,
    'jun': 6,
    'jul': 7,
    'aug': 8,
    'sep': 9,
    'oct': 10,
    'nov': 11,
    'dec': 12,
  };

  /// 单源 cookie 条数上限：超出时先清过期，再按插入顺序丢最早条目
  /// （legado 侧是请求头超 4096 字节时随机删，这里给确定性的上界）。
  static const int _maxCookiesPerSource = 512;

  void _trimCookies() {
    if (cookies.length <= _maxCookiesPerSource) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    cookies.removeWhere((_, meta) {
      final exp = int.tryParse(meta['expires'] ?? '') ?? 0;
      return exp > 0 && exp <= now;
    });
    if (cookies.length <= _maxCookiesPerSource) return;
    final overflow = cookies.length - _maxCookiesPerSource;
    final victims = cookies.keys.take(overflow).toList();
    for (final name in victims) {
      cookies.remove(name);
    }
  }

  /// 单源脚本缓存的上界：legado 侧由 ACache 的磁盘配额（50MB）+ LRU 兜底，
  /// 本实现把缓存写进 SharedPreferences，必须给确定性的小上界，否则某些源
  /// （逐章把正文/图片塞进 cache.put）会让偏好文件无限膨胀、启动读写变慢。
  /// 超出时先清过期项，再按插入顺序淘汰最旧条目（与 cookie 裁剪同口径）。
  static const int _maxCacheEntriesPerSource = 256;
  static const int _maxCacheBytesPerSource = 1024 * 1024;

  void _trimCache() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final expired = <String>[];
    for (final k in cache.keys) {
      final d = cacheDeadlines[k];
      if (d != null && d <= now) expired.add(k);
    }
    for (final k in cacheBytes.keys) {
      final d = cacheDeadlines[k];
      if (d != null && d <= now) expired.add(k);
    }
    if (expired.isNotEmpty) {
      for (final k in expired) {
        cache.remove(k);
        cacheBytes.remove(k);
        cacheDeadlines.remove(k);
      }
      cacheDirty = true;
    }

    int sizeOf(String k) {
      final text = cache[k];
      if (text != null) return text.length;
      final b64 = cacheBytes[k];
      // base64 字符串与实际字节数约 4:3。
      return b64 == null ? 0 : b64.length * 3 ~/ 4;
    }

    var total = 0;
    for (final k in cache.keys) {
      total += sizeOf(k);
    }
    for (final k in cacheBytes.keys) {
      total += sizeOf(k);
    }
    var count = cache.length + cacheBytes.length;
    if (count <= _maxCacheEntriesPerSource &&
        total <= _maxCacheBytesPerSource) {
      return;
    }
    // 插入顺序即写入先后（Dart Map 保序，覆盖写不改变位置）。
    for (final k in <String>[...cache.keys, ...cacheBytes.keys]) {
      // 单条就超预算时保留它：删掉唯一一条会让刚写入的值立刻消失，
      // 与「容量上界」的本意（防膨胀）冲突。
      if (count <= 1) break;
      if (count <= _maxCacheEntriesPerSource &&
          total <= _maxCacheBytesPerSource) {
        break;
      }
      final size = sizeOf(k);
      cache.remove(k);
      cacheBytes.remove(k);
      cacheDeadlines.remove(k);
      total -= size;
      count--;
      cacheDirty = true;
    }
  }

  /// 交互浏览器 / WebView 捕获的 Cookie 回灌（只写 per-source 覆盖层）。
  ///
  /// 浏览器侧只给出 `name=value`，没有属性信息：已存在的同名条目沿用原有
  /// Path/Secure/Expires（不能把带属性的持久条目退化成会话条目），新条目
  /// 按全站持久 cookie 记录（用户手动登录的结果要跨重启保留）。
  void syncCookies(String host, String header) {
    final h = host.toLowerCase().trim();
    if (h.isEmpty || header.trim().isEmpty) return;
    var changed = false;
    for (final part in header.split(';')) {
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final name = part.substring(0, eq).trim();
      final value = part.substring(eq + 1).trim();
      if (name.isEmpty) continue;
      final prevKey = _findCookieKeyForHost(h, name);
      if (prevKey == null) {
        cookies[cookieKeyOf(h, '', name)] = <String, String>{
          'value': value,
          'host': h,
          'name': name,
        };
        changed = true;
        continue;
      }
      final prev = cookies[prevKey]!;
      if (prev['value'] == value) continue;
      prev['value'] = value;
      changed = true;
    }
    if (changed) {
      cookiesDirty = true;
      _trimCookies();
    }
  }

  /// 登录窗/交互浏览器可能由另一个 ctx 实例写入并落盘；解析前刷新一次。
  /// 本实例有未落盘写入时跳过（内存写优先，避免被旧盘值覆盖）。
  Future<void> refreshCookiesFromStore() async {
    if (cookiesDirty) return;
    try {
      final entry = await _readCookieEntry(sourceId);
      if (entry == null) return;
      _cookieCache ??= <String, Map<String, Map<String, String>>>{};
      _cookieCache![sourceId] = entry;
      final mine = _cookieCache![sourceId];
      // 以 store 为权威做全量对齐：旧实现只增改，登录窗删除
      // 的 Cookie 仍留在本实例内存里继续发送。会话条目（`s=1`）不落盘，
      // 本地可能存在盘上永远没有的会话，故不参与删除判定。
      cookies.removeWhere((name, meta) =>
          meta['s'] != '1' && !(mine?.containsKey(name) ?? false));
      if (mine == null) return;
      for (final e in mine.entries) {
        final prev = cookies[e.key];
        if (prev == null ||
            prev['value'] != e.value['value'] ||
            prev['host'] != e.value['host']) {
          cookies[e.key] = Map<String, String>.from(e.value);
        }
      }
    } catch (_) {}
  }

  /// 登录表单值/登录头的跨实例刷新（登录窗写入 → 解析器缓存的 ctx 可见）。
  /// 本实例有未落盘写入时跳过（同 Cookie 覆盖层口径）。
  Future<void> refreshLoginFromStore() async {
    if (loginDirty) return;
    try {
      final raw = await _readLoginStoreRaw();
      if (raw == null || raw.isEmpty) {
        // 盘上没有该源的登录态（登录窗退出/清空）：不能把本实例的旧
        // 登录信息与登录头继续留着，与 refreshCacheFromStore 先清后读一致。
        loginInfo.clear();
        loginHeader.clear();
        loginHeaderRaw = '';
        return;
      }
      _loginCache = _decodeLoginStore(raw);
      final entry = _loginCache![sourceId];
      if (entry == null) {
        loginInfo.clear();
        loginHeader.clear();
        loginHeaderRaw = '';
        return;
      }
      loginInfo.clear();
      loginHeader.clear();
      seedLogin(this, entry);
    } catch (_) {}
  }

  /// 源变量的跨实例刷新（宿主回取的登录脚本等写入 → 外层实例可见）。
  /// 本实例有未落盘写入时跳过（同 Cookie / 登录态口径）。
  Future<void> refreshSourceVarsFromStore() async {
    if (sourceVarsDirty) return;
    try {
      final vars = await ShuyuanVariableStore.load(sourceId);
      sourceVars
        ..clear()
        ..addAll(vars);
    } catch (_) {}
  }

  /// cache 的跨实例刷新（宿主回取的登录脚本等写入 → 外层实例可见）。
  /// 本实例有未落盘写入时跳过（同 Cookie / 登录态口径）。
  Future<void> refreshCacheFromStore() async {
    if (cacheDirty) return;
    try {
      final entry = await _readCacheEntry(sourceId);
      cache.clear();
      cacheBytes.clear();
      cacheDeadlines.clear();
      if (entry == null) return;
      for (final e in entry.entries) {
        final meta = e.value;
        final d = int.tryParse('${meta['d'] ?? 0}') ?? 0;
        if (d > 0 && d <= DateTime.now().millisecondsSinceEpoch) continue;
        final b64 = meta['b']?.toString();
        if (b64 != null && b64.isNotEmpty) {
          cacheBytes[e.key] = b64;
        } else {
          cache[e.key] = meta['v']?.toString() ?? '';
        }
        if (d > 0) cacheDeadlines[e.key] = d;
      }
    } catch (_) {}
  }

  // ── cookie 覆盖层持久化（per sourceId，按源分键，审计 X29） ──
  /// 旧版单 JSON 键：只读用于一次性迁移，迁移后删除。
  static const String _cookieStoreKey = 'shuyuan_source_cookies_v1';
  static const SourcePrefsShard _cookieShard =
      SourcePrefsShard('shuyuan_source_cookies_v2');
  static Map<String, Map<String, Map<String, String>>>? _cookieCache;

  // ── cache 持久化（per sourceId，legado CacheManager 对等，按源分键） ──
  // 每条形如 {sourceId: {key: {v: value, d: deadlineMs}}}；d=0 表示永久。
  /// 旧版单 JSON 键：只读用于一次性迁移，迁移后删除。
  static const String _cacheStoreKey = 'shuyuan_source_cache_v1';
  static const SourcePrefsShard _cacheShard =
      SourcePrefsShard('shuyuan_source_cache_v2');
  static Map<String, Map<String, Map<String, dynamic>>>? _cacheStore;

  /// cache 内存层（per sourceId，进程内静态）：见 [cacheMemory]。
  static final Map<String, Map<String, String>> _cacheMemoryStore = {};

  /// 页面宿主回取的虚拟文件系统（`__cacheFiles` 文本表 / `__fsBytes` 字节表）：
  /// 规则上下文的 `java.downloadFile → unzipFile → readTxtFile` 链依赖跨脚本
  /// 存活的虚拟文件，而每次宿主回取都新建内层上下文与 JS 运行时；这里按源
  /// 保存，回取前注入、回取后回收（§142）。
  static Map<String, Map<String, String>>? _pageVfsText;
  static Map<String, Map<String, String>>? _pageVfsBytes;

  static bool _storesMigrated = false;

  /// 一次性把两个旧单 JSON 拆到分键（每个源一条），之后只按源读写。
  ///
  /// 旧单 JSON 是 `{sourceId: 条目}`；分键后 [persistIfNeeded] 与
  /// [_readCookieEntry]/[_readCacheEntry] 读写的是 `{sourceId: 条目}`
  /// 包裹形状，因此迁移写入时必须保留这层包裹（直接 `jsonEncode(条目)`
  /// 会让读侧按 sourceId 取到 null，旧版用户升级后 Cookie/缓存全丢）。
  static Future<void> _migrateLegacyStoresIfNeeded() async {
    if (_storesMigrated) return;
    _storesMigrated = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final job in <(String, SourcePrefsShard, bool)>[
        (_cookieStoreKey, _cookieShard, false),
        (_cacheStoreKey, _cacheShard, true),
      ]) {
        final raw = prefs.getString(job.$1);
        if (raw == null || raw.isEmpty) continue;
        try {
          final decoded =
              job.$3 ? _decodeCacheStore(raw) : _decodeCookieStore(raw);
          for (final e in decoded.entries) {
            if (e.key.isEmpty) continue;
            // 分键已存在时以新数据为准（上次迁移写到一半中断的场景）。
            if (await job.$2.readRaw(e.key) != null) continue;
            await job.$2
                .writeRaw(e.key, jsonEncode(<String, dynamic>{e.key: e.value}));
          }
        } catch (_) {}
        await prefs.remove(job.$1);
      }
    } catch (_) {}
  }

  /// 读取某源的 cookie 覆盖层条目（分键内仍是 `{sourceId: 条目}` 的旧形状，
  /// 复用既有解码逻辑，迁移与运行期同一格式）。
  static Future<Map<String, Map<String, String>>?> _readCookieEntry(
      String sourceId) async {
    await _migrateLegacyStoresIfNeeded();
    final raw = await _cookieShard.readRaw(sourceId);
    if (raw == null || raw.isEmpty) return null;
    try {
      final entry = _decodeCookieStore(raw)[sourceId];
      return entry == null ? null : normalizeCookieEntry(entry);
    } catch (_) {
      return null;
    }
  }

  /// 旧落盘条目（只按 name 定键）升级为 `host\u0001path\u0001name` 三元组键。
  ///
  /// 一次性内存迁移：读盘即升级，下一次落盘写回新键，登录态不丢（审计 §85）。
  /// 同身份重复时后者覆盖前者（落盘顺序即写入新旧）。
  @visibleForTesting
  static Map<String, Map<String, String>> normalizeCookieEntry(
      Map<String, Map<String, String>> entry) {
    final out = <String, Map<String, String>>{};
    entry.forEach((key, meta) {
      final name = cookieNameOf(key, meta);
      final host = (meta['host'] ?? '').toLowerCase().trim();
      final path = meta['path'] ?? '';
      final next = <String, String>{...meta};
      next['host'] = host;
      next['name'] = name;
      out[cookieKeyOf(host, path, name)] = next;
    });
    return out;
  }

  static Future<Map<String, Map<String, dynamic>>?> _readCacheEntry(
      String sourceId) async {
    await _migrateLegacyStoresIfNeeded();
    final raw = await _cacheShard.readRaw(sourceId);
    if (raw == null || raw.isEmpty) return null;
    try {
      return _decodeCacheStore(raw)[sourceId];
    } catch (_) {
      return null;
    }
  }

  // ── 登录信息持久化（per sourceId，legado BaseSource.putLoginInfo/
  // putLoginHeader 的 CacheManager 落盘对等） ──
  // 形如 {sourceId: {info: {k:v}, header: "raw", headerMap: {k:v}}}。
  /// 旧版明文键（只读用于迁移，不再写入）。
  static const String _loginStoreKey = 'shuyuan_source_login_v1';

  /// 平台安全存储键（Keychain / Keystore / DPAPI 等）。
  ///
  /// 基准 `BaseSource` 把 loginInfo/loginHeader 以 AES 密文落库；此处改用
  /// 系统凭据库，语义一致且不自己管密钥。安全存储不可用时退回旧明文键，
  /// 保证功能不中断（日志留痕）。
  static const String _loginSecureKey = 'shuyuan_source_login_secure_v2';
  static Map<String, Map<String, dynamic>>? _loginCache;

  /// 安全存储可用性（null = 未探测）。
  ///
  /// 失败只影响**这一次**读写：读失败后不把 `false` 永久缓存，否则启动早期
  /// 的一次插件未就绪（鸿蒙特有过）会让整个进程生命周期都退回明文，凭据长期
  /// 落在 SharedPreferences 里。代价是每次写入多试一次安全存储。
  static bool? _loginSecureAvailable;

  /// 安全存储不可用的告警只记一次，避免每次读写都刷日志。
  static bool _loginSecureWarned = false;

  static const FlutterSecureStorage _loginSecure = FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true));

  /// 读取登录信息载荷（安全存储优先，旧明文键作迁移来源）。
  static Future<String?> _readLoginStoreRaw() async {
    if (_loginSecureAvailable != false) {
      try {
        final secure = await _loginSecure.read(key: _loginSecureKey);
        _loginSecureAvailable = true;
        if (secure != null && secure.isNotEmpty) return secure;
      } catch (e) {
        _loginSecureAvailable = null; // 下次仍重试，不永久降级
        _warnSecureOnce('[书源状态] 安全存储不可用，登录信息按明文保存（兼容模式）：$e');
      }
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final legacy = prefs.getString(_loginStoreKey);
      if (legacy == null || legacy.isEmpty) return null;
      // 迁移：成功写入安全存储后清掉明文，避免同一份凭据留两处。
      if (_loginSecureAvailable != false) {
        try {
          await _loginSecure.write(key: _loginSecureKey, value: legacy);
          await prefs.remove(_loginStoreKey);
          _loginSecureAvailable = true;
          AppLog.instance.i('[书源状态] 登录信息已迁移到安全存储');
        } on Object catch (e) {
          _loginSecureAvailable = null;
          _warnSecureOnce('[书源状态] 登录信息迁移失败（保留明文）：$e');
        }
      }
      return legacy;
    } catch (_) {
      return null;
    }
  }

  /// 写入登录信息载荷。
  static Future<void> _writeLoginStoreRaw(String payload) async {
    if (_loginSecureAvailable != false) {
      try {
        await _loginSecure.write(key: _loginSecureKey, value: payload);
        _loginSecureAvailable = true;
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.remove(_loginStoreKey);
        } catch (_) {}
        return;
      } catch (e) {
        _loginSecureAvailable = null;
        _warnSecureOnce('[书源状态] 安全存储写入失败，退回明文保存（兼容模式）：$e');
      }
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_loginStoreKey, payload);
  }

  /// 安全存储降级告警：同一进程只留一条，但每条都带上失败原因。
  static void _warnSecureOnce(String message) {
    if (_loginSecureWarned) return;
    _loginSecureWarned = true;
    AppLog.instance.w(message);
  }

  /// 创建上下文并装载持久化状态（cookie 覆盖层 + 源变量 + 登录信息）。
  ///
  /// 旧实现在 `_loadedSources` 命中时直接返回**空上下文**（无 cookie、
  /// 无变量）——resolver 实例重建后登录态即丢失。SharedPreferences 实例
  /// 自身有缓存，重复读取开销可忽略，这里每次都如实装载。
  static Future<ShuyuanSourceContext> forSource(String sourceId) async {
    final ctx = ShuyuanSourceContext(sourceId);
    try {
      final entry = await _readCookieEntry(sourceId);
      if (entry != null) {
        _cookieCache ??= <String, Map<String, Map<String, String>>>{};
        _cookieCache![sourceId] = entry;
        ctx.cookies.addAll(entry);
      }
    } catch (_) {}
    // 登录表单值 / 登录头（legado：重启后仍在）。
    try {
      final raw = await _readLoginStoreRaw();
      if (raw != null && raw.isNotEmpty) {
        _loginCache ??= _decodeLoginStore(raw);
        seedLogin(ctx, _loginCache![sourceId]);
      }
    } catch (_) {}
    // 源变量（源管理里维护的「源变量」）：脚本 source.getVariable 的初值。
    try {
      final vars = await ShuyuanVariableStore.load(sourceId);
      if (vars.isNotEmpty) ctx.sourceVars.addAll(vars);
    } catch (_) {}
    // cache.put 持久化条目（legado CacheManager：带 deadline 落库）。
    try {
      final entry = await _readCacheEntry(sourceId);
      if (entry != null) {
        _cacheStore ??= <String, Map<String, Map<String, dynamic>>>{};
        _cacheStore![sourceId] = entry;
        final mine = _cacheStore![sourceId];
        if (mine != null) {
          final now = DateTime.now().millisecondsSinceEpoch;
          mine.forEach((k, meta) {
            final d = int.tryParse('${meta['d'] ?? 0}') ?? 0;
            if (d > 0 && d <= now) return;
            final b64 = meta['b']?.toString();
            if (b64 != null && b64.isNotEmpty) {
              ctx.cacheBytes[k] = b64;
              if (d > 0) ctx.cacheDeadlines[k] = d;
              return;
            }
            ctx.cache[k] = meta['v']?.toString() ?? '';
            if (d > 0) ctx.cacheDeadlines[k] = d;
          });
        }
      }
    } catch (_) {}
    return ctx;
  }

  /// 已装载的 cookie 覆盖层（同步，供图片头钩子判断是否需要走慢路径）。
  static Map<String, Map<String, String>> persistedCookiesFor(String sourceId) {
    final mine = _cookieCache?[sourceId];
    if (mine == null || mine.isEmpty) return const {};
    return mine;
  }

  /// 启动期预读 cookie 覆盖层与登录态：图片头钩子是同步调用（取图期无法
  /// await），未预热时只会看到空覆盖层，登录后的 Cookie / 登录头不会进图片请求。
  static Future<void> warmCookieCache() async {
    try {
      if (_cookieCache == null) {
        // 分键后没有「整表」可一次读入：逐个源预热（prefs 已在内存里，
        // 单次 jsonDecode 很小；图片头钩子是同步调用，必须提前备好）。
        await _migrateLegacyStoresIfNeeded();
        final keys = await _cookieShard.keys();
        if (keys.isNotEmpty) {
          final warmed = <String, Map<String, Map<String, String>>>{};
          for (final key in keys) {
            final raw = await _cookieShard.readRaw(key);
            if (raw == null || raw.isEmpty) continue;
            try {
              _decodeCookieStore(raw).forEach((id, entry) {
                warmed[id] = normalizeCookieEntry(entry);
              });
            } catch (_) {
              // 单源坏数据跳过，不影响其它源。
            }
          }
          _cookieCache = warmed;
        }
      }
      if (_loginCache == null) {
        final raw = await _readLoginStoreRaw();
        if (raw != null && raw.isNotEmpty) {
          _loginCache = _decodeLoginStore(raw);
        }
      }
      // 同步图片头/解码脚本的 `cache.get` 也需要持久缓存快照（见
      // seedPersistedAuth）。缓存分键存储，与 Cookie 一样逐个源预读。
      if (_cacheStore == null) {
        await _migrateLegacyStoresIfNeeded();
        final keys = await _cacheShard.keys();
        if (keys.isNotEmpty) {
          final warmed = <String, Map<String, Map<String, dynamic>>>{};
          for (final key in keys) {
            final raw = await _cacheShard.readRaw(key);
            if (raw == null || raw.isEmpty) continue;
            try {
              _decodeCacheStore(raw).forEach((id, entry) {
                warmed[id] = entry;
              });
            } catch (_) {
              // 单源坏数据跳过，不影响其它源。
            }
          }
          _cacheStore = warmed;
        }
      }
    } catch (_) {}
  }

  /// 标记源变量有写，并同步到 [ShuyuanVariableStore] 的运行期内存镜像。
  ///
  /// 主上下文解析中写下的新值在 [persistIfNeeded] 落盘前对同步读取入口
  /// （取图/封面解码脚本的 `ShuyuanVariableStore.peek`）不可见；镜像让
  /// 它们立刻可见（审计 §130.4②）。所有 Dart 侧源变量写入点都走这里。
  void markSourceVarsDirty() {
    sourceVarsDirty = true;
    ShuyuanVariableStore.mirrorLive(sourceId, sourceVars);
  }

  /// 排空后持久化（仅 dirty 时）：源变量 + 登录信息 + cookie 覆盖层 + cache。
  ///
  /// 旧实现只落 cookie，`sourceVarsDirty` 写了没人读 —— 脚本里
  /// `source.putVariable` 的写入重启即丢。登录信息（`putLoginInfo`/
  /// `putLoginHeader`）同样是脚本写入、需要跨重启保留的状态。
  Future<void> persistIfNeeded() async {
    if (sourceVarsDirty) {
      // 先清标记再写：写失败时恢复标记，下一次排空重试——旧实现先清后吞
      // 异常，失败后 dirty 为 false，内存里的新值会被旧快照永久覆盖。
      sourceVarsDirty = false;
      final payload = Map<String, String>.from(sourceVars);
      try {
        await ShuyuanVariableStore.save(sourceId, payload);
      } catch (e) {
        sourceVarsDirty = true;
        AppLog.instance.w('[书源状态] 源变量持久化失败（下轮重试）：$e');
      }
    }
    if (loginDirty) {
      loginDirty = false;
      try {
        _loginCache ??= {};
        if (loginInfo.isEmpty &&
            loginHeader.isEmpty &&
            loginHeaderRaw.isEmpty) {
          // 全部清空（deleteLoginInfo/deleteLoginHeader）：移除记录，
          // 避免残留空壳条目。
          _loginCache!.remove(sourceId);
        } else {
          _loginCache![sourceId] = <String, dynamic>{
            'info': Map<String, String>.from(loginInfo),
            'header': loginHeaderRaw,
            'headerMap': Map<String, String>.from(loginHeader),
          };
        }
        await _writeLoginStoreRaw(jsonEncode(_loginCache));
      } catch (e) {
        loginDirty = true;
        AppLog.instance.w('[书源状态] 登录信息持久化失败（下轮重试）：$e');
      }
    }
    if (!cookiesDirty && !cacheDirty) return;
    if (cookiesDirty) {
      cookiesDirty = false;
      try {
        _cookieCache ??= {};
        // 会话 cookie（`s=1`）只在内存里回放，落盘跳过——否则会话凭据会
        // 跨重启继续发送（审计 RJ112）。属性随条目一起保存，重启后
        // Path/Secure/Expires 仍然生效。
        _cookieCache![sourceId] = {
          for (final e in cookies.entries)
            if (e.value['s'] != '1')
              e.key: <String, String>{
                'value': e.value['value'] ?? '',
                'host': e.value['host'] ?? '',
                // 名字单独落盘：键是 host+path+name 的不透明串，读回时不解析。
                'name': cookieNameOf(e.key, e.value),
                if ((e.value['path'] ?? '').isNotEmpty)
                  'path': e.value['path']!,
                if (e.value['secure'] == '1') 'secure': '1',
                if ((e.value['expires'] ?? '').isNotEmpty)
                  'expires': e.value['expires']!,
              }
        };
        await _cookieShard.writeRaw(
            sourceId, jsonEncode({sourceId: _cookieCache![sourceId]}));
      } catch (e) {
        cookiesDirty = true;
        AppLog.instance.w('[书源状态] Cookie 持久化失败（下轮重试）：$e');
      }
    }
    if (!cacheDirty) return;
    cacheDirty = false;
    try {
      _cacheStore ??= {};
      _cacheStore![sourceId] = {
        for (final e in cache.entries)
          if (!_cacheExpired(e.key))
            e.key: <String, dynamic>{
              'v': e.value,
              'd': cacheDeadlines[e.key] ?? 0,
            },
        // 二进制条目：`b` 字段标记（base64），与文本条目同键空间。
        // deadline 同样落库（旧实现固定写 0，字节缓存的 TTL 重启即永久）。
        for (final e in cacheBytes.entries)
          if (!_cacheExpired(e.key))
            e.key: <String, dynamic>{
              'v': '',
              'd': cacheDeadlines[e.key] ?? 0,
              'b': e.value,
            },
      };
      await _migrateLegacyStoresIfNeeded();
      await _cacheShard.writeRaw(
          sourceId, jsonEncode({sourceId: _cacheStore![sourceId]}));
    } catch (e) {
      cacheDirty = true;
      AppLog.instance.w('[书源状态] 脚本缓存持久化失败（下轮重试）：$e');
    }
  }

  /// 删除源：清除其持久化的 cookie 覆盖层与源变量（源已不存在，
  /// 登录态不应继续留在本地）。
  static Future<void> forget(String sourceId) async {
    try {
      _cookieCache?.remove(sourceId);
      await _cookieShard.remove(sourceId);
    } catch (_) {}
    try {
      await ShuyuanVariableStore.save(sourceId, const <String, String>{});
    } catch (_) {}
    try {
      _cacheStore?.remove(sourceId);
      _cacheMemoryStore.remove(sourceId);
      await _cacheShard.remove(sourceId);
    } catch (_) {}
    try {
      final raw = await _readLoginStoreRaw();
      if (raw != null && raw.isNotEmpty) {
        _loginCache = _decodeLoginStore(raw)..remove(sourceId);
        await _writeLoginStoreRaw(jsonEncode(_loginCache));
      }
    } catch (_) {}
  }

  static Map<String, Map<String, Map<String, String>>> _decodeCookieStore(
      String raw) {
    final out = <String, Map<String, Map<String, String>>>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        decoded.forEach((src, entries) {
          if (entries is! Map) return;
          final m = <String, Map<String, String>>{};
          entries.forEach((name, meta) {
            if (meta is Map) {
              final item = <String, String>{
                'value': meta['value']?.toString() ?? '',
                'host': meta['host']?.toString() ?? '',
              };
              // 属性随条目恢复：丢了 path/secure 会把受限 cookie 放大成
              // 全站 cookie，丢了 expires 会把会过期的条目变永久。
              final path = meta['path']?.toString() ?? '';
              if (path.isNotEmpty) item['path'] = path;
              if (meta['secure']?.toString() == '1') item['secure'] = '1';
              final expires = meta['expires']?.toString() ?? '';
              if (expires.isNotEmpty) item['expires'] = expires;
              m[name.toString()] = item;
            }
          });
          out[src.toString()] = m;
        });
      }
    } catch (_) {}
    return out;
  }

  static Map<String, Map<String, Map<String, dynamic>>> _decodeCacheStore(
      String raw) {
    final out = <String, Map<String, Map<String, dynamic>>>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        decoded.forEach((src, entries) {
          if (entries is! Map) return;
          final m = <String, Map<String, dynamic>>{};
          entries.forEach((k, meta) {
            if (meta is Map) {
              // `b`（base64 字节）必须原样保留：旧实现只重建 v/d，重启后
              // `forSource` 的 `meta['b']` 分支永不可达，字节缓存退化成空文本
              // 。
              final b64 = meta['b']?.toString() ?? '';
              m[k.toString()] = <String, dynamic>{
                'v': meta['v']?.toString() ?? '',
                'd': int.tryParse('${meta['d'] ?? 0}') ?? 0,
                if (b64.isNotEmpty) 'b': b64,
              };
            }
          });
          out[src.toString()] = m;
        });
      }
    } catch (_) {}
    return out;
  }

  static Map<String, Map<String, dynamic>> _decodeLoginStore(String raw) {
    final out = <String, Map<String, dynamic>>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        decoded.forEach((src, entry) {
          if (entry is! Map) return;
          final info = <String, String>{};
          final headerMap = <String, String>{};
          for (final field in <String, Map<String, String>>{
            'info': info,
            'headerMap': headerMap,
          }.entries) {
            final raw = entry[field.key];
            if (raw is! Map) continue;
            raw.forEach((k, v) {
              field.value[k.toString()] = v?.toString() ?? '';
            });
          }
          out[src.toString()] = <String, dynamic>{
            'info': info,
            'header': entry['header']?.toString() ?? '',
            'headerMap': headerMap,
          };
        });
      }
    } catch (_) {}
    return out;
  }

  /// 把持久化的登录表单值/登录头装回上下文（`forSource` 与取图期临时上下文共用）。
  static void seedLogin(ShuyuanSourceContext ctx, Map<String, dynamic>? entry) {
    if (entry == null) return;
    final info = entry['info'];
    if (info is Map) {
      info.forEach((k, v) => ctx.loginInfo[k.toString()] = v?.toString() ?? '');
    }
    ctx.loginHeaderRaw = entry['header']?.toString() ?? '';
    final headerMap = entry['headerMap'];
    if (headerMap is Map) {
      headerMap.forEach(
          (k, v) => ctx.loginHeader[k.toString()] = v?.toString() ?? '');
    }
    if (ctx.loginHeaderRaw.isEmpty && ctx.loginHeader.isNotEmpty) {
      ctx.loginHeaderRaw = jsonEncode(ctx.loginHeader);
    }
  }

  /// 该源是否有持久化的登录请求头（取图期快路径判定，同步读取）。
  static bool hasPersistedLoginHeaderFor(String sourceId) {
    final entry = _loginCache?[sourceId];
    if (entry == null) return false;
    final headerMap = entry['headerMap'];
    return headerMap is Map && headerMap.isNotEmpty;
  }

  /// 给取图/解码用的临时上下文注入持久化登录态（Cookie 覆盖层 + 登录头）。
  ///
  /// 图片/封面走的不是 AnalyzeUrl 主链路，旧实现只注入 Cookie，带
  /// `Authorization` 一类登录头的站点在取图期一律 401。
  static void seedPersistedAuth(ShuyuanSourceContext ctx) {
    persistedCookiesFor(ctx.sourceId).forEach((k, v) {
      ctx.cookies[k] = Map<String, String>.from(v);
    });
    seedLogin(ctx, _loginCache?[ctx.sourceId]);
    // 取图/封面解码的临时上下文没有走 forSource() 的异步装载：同步补上
    // 已缓存的源变量，否则动态图片头/解码脚本读 source.getVariable() 为空
    //（legado 的图片走 AnalyzeUrl → BaseSource 能直接读源变量；审计 §130.2.1）。
    final vars = ShuyuanVariableStore.peek(ctx.sourceId);
    if (vars.isNotEmpty) {
      ctx.sourceVars.addAll(vars);
    }
    // 同步补上持久脚本缓存快照：动态图片头/封面解码/正文插图解码脚本里的
    // cache.get 原先读空缓存（legado 的图片走 AnalyzeUrl → CacheManager 能
    // 读到已缓存条目；审计 §130.4①）。只读种子，过期条目跳过，不标脏。
    final entries = _cacheStore?[ctx.sourceId];
    if (entries != null && entries.isNotEmpty) {
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final e in entries.entries) {
        final meta = e.value;
        final d = int.tryParse('${meta['d'] ?? 0}') ?? 0;
        if (d > 0 && d <= now) continue;
        final b64 = meta['b']?.toString();
        if (b64 != null && b64.isNotEmpty) {
          ctx.cacheBytes[e.key] = b64;
        } else {
          ctx.cache[e.key] = meta['v']?.toString() ?? '';
        }
        if (d > 0) ctx.cacheDeadlines[e.key] = d;
      }
    }
  }

  /// settle：抓取 ajaxPending 中未满足的请求写入 ajaxCache（登录脚本等
  /// 非阶段流程复用；resolver 阶段循环委托本方法）。
  /// POST 记录键为 `url||POST||body` 组合（shim 约定），拆分后组装
  /// AnalyzeUrl 选项串发起真实请求。
  ///
  /// 返回**本次真正发起**的请求数（缓存命中不算）：调用方据此判断这一轮
  /// 是否有进展，避免「URL 带随机数」的脚本无限重放。
  ///
  /// [deadline] 语义同 [settleWebview]：整轮预算耗尽后剩余请求按失败缓存，
  /// 保证调用方等待有上界。
  static Future<int> settleAjax(
    ShuyuanSourceContext ctx,
    XiaoshuoBookSource source, {
    DateTime? deadline,
    Set<String>? onlyKeys,
  }) async {
    // 审计 R78-02：`Thread.sleep` 不再按「本轮总和在入口等一次」处理（那样
    // 同段多条请求全部被推后、缓存命中/重放轮也照等）。等待随 op 记在
    // 各请求键上（ctx.ajaxDelays），由内部 fetch 在该键**真正发起请求前**
    // 逐条等待——legado 的 sleep 阻塞调用点之后的所有操作，这里等价于
    // 「该键请求晚 [ms] 发出」，同段多请求自然按序叠加。缓存命中不发请求，
    // 对应的等待被丢弃（不产生 op）。
    var fetched = 0;
    // bodyAsBytes 与 java.ajax 可能记录同一 URL：按并集各抓一次，
    // 依各自的待办标志分别填充文本/二进制缓存。
    // [onlyKeys] 非空时只抓这一批（分段结算用），其余留在队列等下一段。
    final keys = <String>[
      ...ctx.ajaxPending,
      for (final k in ctx.ajaxBytesPending)
        if (!ctx.ajaxPending.contains(k)) k,
    ].where((k) => onlyKeys == null || onlyKeys.contains(k)).toList();
    // 含未回填占位符的请求键（如签名/请求头里嵌着 `__WEBVIEW_n__`）本轮
    // 一律不发：字面占位符打到站点只会拿到错误响应并写进缓存。直接丢弃
    // 待办，让下一轮用已回填的依赖重新构造真实 URL。
    keys.removeWhere(_hasReplayPlaceholderValue);
    ctx.ajaxPending.removeWhere(_hasReplayPlaceholderValue);
    ctx.ajaxBytesPending.removeWhere(_hasReplayPlaceholderValue);

    // java.ajaxAll 批请求按下载线程数并发抓取（legado `mapAsync(threadCount)`）；
    // 普通 java.ajax 保持串行（同步桥的 cookie/会话顺序依赖逐条完成）。
    final skipRateLimit = Set<String>.from(ctx.ajaxSkipRateLimit);
    final batchIds = Map<String, String>.from(ctx.ajaxBatchIds);
    final testKeys = Set<String>.from(ctx.ajaxTestKeys);
    if (onlyKeys == null) {
      ctx.ajaxSkipRateLimit.clear();
      ctx.ajaxBatch.clear();
      ctx.ajaxBatchIds.clear();
      ctx.ajaxTestKeys.clear();
    } else {
      // 分段结算：只消费本段键的标记，剩余段的批/限流标记保留。
      ctx.ajaxSkipRateLimit.removeWhere(onlyKeys.contains);
      ctx.ajaxBatch.removeWhere(onlyKeys.contains);
      ctx.ajaxBatchIds.removeWhere((k, _) => onlyKeys.contains(k));
      ctx.ajaxTestKeys.removeWhere(onlyKeys.contains);
    }

    Future<void> fetch(String key) async {
      final wantBody = ctx.ajaxPending.contains(key);
      final wantBytes = ctx.ajaxBytesPending.contains(key);
      if (wantBody && ctx.ajaxCache.containsKey(key)) {
        ctx.ajaxDelays.remove(key);
        return;
      }
      if (wantBytes && ctx.ajaxBytesCache.containsKey(key)) {
        ctx.ajaxDelays.remove(key);
        return;
      }
      fetched++;
      // 审计 R78-02：该请求键挂着的脚本 sleep 在真正发请求前等待；等待时长
      // 由 effectiveDeadline 从重放预算里剔除（不因脚本自身 sleep 判超时）。
      final sleepMs = ShuyuanSourceContext.takeDelay(ctx.ajaxDelays, key);
      if (sleepMs > 0) await waitScriptDelay(ctx, sleepMs);
      final deadlineNow = ctx.effectiveDeadline(deadline);
      if (deadlineNow != null && !DateTime.now().isBefore(deadlineNow)) {
        _recordAjaxFailure(ctx, key, key, '请求超时',
            isTest: testKeys.contains(key),
            wantBody: wantBody,
            wantBytes: wantBytes);
        return;
      }
      var url = _stripAjaxDupSuffix(key);
      final isDup = url != key;
      String? postBody;
      const marker = '||POST||';
      final markerIdx = url.indexOf(marker);
      if (markerIdx >= 0) {
        postBody = url.substring(markerIdx + marker.length);
        url = url.substring(0, markerIdx);
      }
      try {
        var requestUrl = url;
        if (postBody != null) {
          final bodyOption = '{"method":"POST","body":${jsonEncode(postBody)}}';
          final optIdx = url.indexOf(',{');
          if (optIdx >= 0) {
            try {
              final existing =
                  jsonDecode(url.substring(optIdx + 1)) as Map<String, dynamic>;
              existing['method'] = 'POST';
              existing['body'] = postBody;
              requestUrl =
                  '${url.substring(0, optIdx)},${jsonEncode(existing)}';
            } catch (_) {
              requestUrl = '${url.substring(0, optIdx)},$bodyOption';
            }
          } else {
            requestUrl = '$url,$bodyOption';
          }
        }
        final analyzeUrl = AnalyzeUrl(
          url: requestUrl,
          baseUrl: source.bookSourceUrl,
          source: source,
          // 只有同脚本重复调用（DUP 键）才绕过阶段缓存：legado 每次
          // java.ajax 都是真实请求，不能让第二次命中第一次的页面缓存。
          // 首次调用仍复用既有页面缓存（重放架构的跨轮去重）。
          skipPageCache: isDup,
          // java.ajaxAll(urls, true)：legado 把 skipRateLimit 透传给
          // getStrResponseAwait，跳过 concurrentRate 限流。
          skipRateLimit: skipRateLimit.contains(key),
        );
        final timeoutMs = ctx.ajaxTimeouts[key];
        final resp = await analyzeUrl.getStrResponse().timeout(
            timeoutMs != null && timeoutMs > 0
                ? Duration(milliseconds: timeoutMs)
                : const Duration(seconds: 45));
        if (wantBody) ctx.ajaxCache[key] = resp;
        if (wantBytes) {
          final bytes = analyzeUrl.lastResponseBytes ??
              Uint8List.fromList(utf8.encode(resp));
          ctx.ajaxBytesCache[key] = base64Encode(bytes);
        }
        ctx.ajaxMetaCache[key] = jsonEncode(<String, dynamic>{
          'code': analyzeUrl.lastStatusCode ?? 200,
          'url': analyzeUrl.lastFinalUrl ?? analyzeUrl.url,
          'headers':
              analyzeUrl.lastResponseHeaders ?? const <String, List<String>>{},
          // HTTP reason phrase（`StrResponse.message()` 的真实来源，审计
          // U29-13：旧实现只有 2xx 才硬编码 "OK"，非 2xx 回退成状态码文本）。
          'msg': analyzeUrl.lastStatusMessage ?? '',
          // 本次调用耗时（`StrResponse.callTime()`）：成功路径此前不带，
          // 导致 `java.ajaxTestAll` 的成功项恒为 0（审计 N29-01）。
          'ct': analyzeUrl.lastCallTimeMs ?? 0,
        });
      } catch (e) {
        _recordAjaxFailure(ctx, key, url, e,
            isTest: testKeys.contains(key),
            wantBody: wantBody,
            wantBytes: wantBytes);
      }
    }

    // 按脚本登记顺序推进：普通 java.ajax/get/post/head/connect 逐条串行
    // （legado 是同步阻塞调用，后一个请求依赖前一个写入的 cookie/token）；
    // 只有显式 ajaxAll 的**同批连续**键做一次有界并发
    // （legado `mapAsync(threadCount)`，整批完成后再继续后面的语句）。
    var cursor = 0;
    while (cursor < keys.length) {
      final key = keys[cursor];
      final batchId = batchIds[key] ?? '';
      if (batchId.isEmpty) {
        await fetch(key);
        cursor++;
        continue;
      }
      final group = <String>[];
      while (
          cursor < keys.length && (batchIds[keys[cursor]] ?? '') == batchId) {
        group.add(keys[cursor]);
        cursor++;
      }
      if (group.length == 1) {
        await fetch(group.first);
        continue;
      }
      final threadCount = await _ajaxThreadCount();
      var next = 0;
      Future<void> worker() async {
        while (next < group.length) {
          await fetch(group[next++]);
        }
      }

      await Future.wait(<Future<void>>[
        for (var i = 0; i < threadCount && i < group.length; i++) worker(),
      ]);
    }
    if (onlyKeys == null) {
      ctx.ajaxPending.clear();
      ctx.ajaxBytesPending.clear();
    } else {
      ctx.ajaxPending.removeWhere(onlyKeys.contains);
      ctx.ajaxBytesPending.removeWhere(onlyKeys.contains);
    }
    // 文件/归档族本地运算（解压/取包内条目/文本解码）：纯本地同步，
    // 不占网络预算；计入 fetched 让调用方的重放循环继续一轮。
    // 分段结算时由 `settleShuyuanReplay` 的 fileOp 段负责，这里只在整批调用
    // （[onlyKeys] 为空，含 analyze_url 的直连结算）兜底。
    if (onlyKeys == null) fetched += await settleFileOps(ctx);
    return fetched;
  }

  /// `java.__ajaxReq` 的重复调用拆键尾缀 `||DUP||n`（n≥1）：真实请求键是
  /// 去掉尾缀的原始键；缓存仍按带尾缀的完整键存，脚本重放时逐键命中。
  static String _stripAjaxDupSuffix(String key) =>
      key.replaceFirst(RegExp(r'\|\|DUP\|\|\d+$'), '');

  /// java.ajaxAll 并发数：复用下载设置的线程数（legado 同一 threadCount）。
  static Future<int> _ajaxThreadCount() async {
    try {
      final settings = await DownloadSettingsStore().load();
      if (settings.threadCount > 0) return settings.threadCount;
    } catch (_) {}
    return const DownloadSettings().threadCount;
  }

  /// legado `java.ajax` 失败口径：catch 后返回 `e.stackTraceStr`（异常类名 +
  /// 消息 + 栈帧），源常以 `startsWith("java")` 判定失败；失败缓存写空串会
  /// 让这类源把失败当成功继续解析。
  /// 旧实现恒定 `java.lang.Exception:` 前缀（E8），丢掉了真实异常类名。
  static const String ajaxFailurePrefix = 'java.lang.Exception: ';

  /// 失败文本的异常类名前缀集合（§153 R38-11）：脚本常按
  /// `contains('UnknownHostException')` / `startsWith('java')` 判定失败类型。
  static const List<String> ajaxFailureClassPrefixes = <String>[
    'java.lang.Exception: ',
    'java.io.IOException: ',
    'java.net.UnknownHostException: ',
    'java.net.SocketTimeoutException: ',
    'java.net.ConnectException: ',
    'java.net.SocketException: ',
    'javax.net.ssl.SSLException: ',
    'javax.net.ssl.SSLHandshakeException: ',
    'org.jsoup.HttpStatusException: ',
  ];

  /// 文本是否 `java.ajax` 的失败栈文本（jsLib 下载失败判据同用）。
  static bool looksLikeAjaxFailure(String text) {
    for (final p in ajaxFailureClassPrefixes) {
      if (text.startsWith(p)) return true;
    }
    return false;
  }

  /// 按错误内容归类为 legado（OkHttp/Jsoup）侧的真实异常类名
  /// （§153 R38-11：ajax 失败文本不再恒为 `java.lang.Exception`）。
  static String _ajaxFailureText(Object error, [String? url]) {
    final msg = error.toString();
    final lower = msg.toLowerCase();
    String cls = 'java.lang.Exception';
    var detail = msg;
    final statusMatch = RegExp(r'网络请求失败\[(\d+)\]').firstMatch(msg);
    if (statusMatch != null) {
      cls = 'org.jsoup.HttpStatusException';
      final code = statusMatch.group(1)!;
      final u = (url ?? '').trim();
      detail =
          'HTTP error fetching URL. Status=$code${u.isEmpty ? '' : ', URL=$u'}';
    } else if (lower.contains('failed host lookup') ||
        lower.contains('unknownhost') ||
        lower.contains('name or service not known') ||
        lower.contains('nodename nor servname') ||
        lower.contains('no address associated')) {
      cls = 'java.net.UnknownHostException';
    } else if (error is TimeoutException ||
        lower.contains('timeout') ||
        lower.contains('timed out') ||
        lower.contains('超时')) {
      cls = 'java.net.SocketTimeoutException';
    } else if (lower.contains('connection refused') ||
        lower.contains('connection was refused') ||
        lower.contains('拒绝')) {
      cls = 'java.net.ConnectException';
    } else if (lower.contains('handshake') ||
        lower.contains('certificate') ||
        lower.contains('certpath') ||
        lower.contains('hostname')) {
      cls = 'javax.net.ssl.SSLHandshakeException';
    } else if (lower.contains('ssl') || lower.contains('tls')) {
      cls = 'javax.net.ssl.SSLException';
    } else if (lower.contains('socket') ||
        lower.contains('connection closed') ||
        lower.contains('connection reset') ||
        lower.contains('broken pipe') ||
        lower.contains('connection terminated')) {
      cls = 'java.net.SocketException';
    } else if (lower.contains('ioexception') || lower.contains('i/o error')) {
      cls = 'java.io.IOException';
    }
    return '$cls: $detail\n'
        '\tat io.legado.app.model.analyzeRule.AnalyzeUrl.getStrResponseAwait(AnalyzeUrl.kt)';
  }

  /// 失败结果落缓存（普通请求与 `ajaxTestAll` 两种口径）。
  ///
  /// - 普通：legado `ajax` 的 catch 口径（异常栈文本）；元数据带 `e` 标记，
  ///   `java.ajaxAll` 命中失败项即整批抛错（legado mapAsync 任一项失败即
  ///   抛，不返回部分结果）。
  /// - isTest（`ajaxTestAll`）：legado 把异常转成响应——`body()` 是异常
  ///   消息、`code()` 仍是 200、`callTime()` 为负错误码，且不抛错。
  static void _recordAjaxFailure(
    ShuyuanSourceContext ctx,
    String key,
    String url,
    Object error, {
    required bool isTest,
    required bool wantBody,
    required bool wantBytes,
  }) {
    if (wantBytes) ctx.ajaxBytesCache[key] = '';
    if (isTest) {
      if (wantBody) ctx.ajaxCache[key] = _briefError(error);
      ctx.ajaxMetaCache[key] = jsonEncode(<String, dynamic>{
        'code': 200,
        'url': url,
        'headers': const <String, List<String>>{},
        'ct': _testErrorCode(error),
      });
      return;
    }
    if (wantBody) ctx.ajaxCache[key] = _ajaxFailureText(error, url);
    ctx.ajaxMetaCache[key] = jsonEncode(<String, dynamic>{
      'code': 0,
      'url': url,
      'headers': const <String, List<String>>{},
      'e': true,
      'em': _briefError(error),
    });
  }

  static String _briefError(Object error) {
    final s = error.toString();
    return s.length > 300 ? s.substring(0, 300) : s;
  }

  /// legado `AnalyzeUrl.getStrResponseAwait(isTest = true)` 的负 callTime
  /// 映射：-1 超时（InterruptedIOException timeout）/ -2 SocketTimeout /
  /// -3 域名不存在 / -4 连接被拒 / -5 Socket 错误 / -6 SSL / -7 其它。
  static int _testErrorCode(Object error) {
    if (error is TimeoutException) return -1;
    final s = error.toString().toLowerCase();
    if (s.contains('failed host lookup') ||
        s.contains('unknownhost') ||
        s.contains('name or service not known')) {
      return -3;
    }
    if (s.contains('connection refused')) return -4;
    if (s.contains('handshake') ||
        s.contains('certificate') ||
        s.contains('ssl')) {
      return -6;
    }
    if (s.contains('timeout') || s.contains('timed out')) return -2;
    if (s.contains('socket') || s.contains('connection reset')) return -5;
    return -7;
  }

  /// 结算文件/归档族本地运算（同步桥语义：调用点即完成）。
  ///
  /// [onlyKeys] 非空时只结算这一段（RJ02 分段结算 + 审计 §65.3.1），其余留在
  /// 队列给其它段；纯文件脚本此前不进任何分段，队列永远不清，占位符永久空。
  static Future<int> settleFileOps(
    ShuyuanSourceContext ctx, {
    Set<String>? onlyKeys,
  }) async {
    final keys = [
      for (final k in ctx.fileOpPending)
        if (onlyKeys == null || onlyKeys.contains(k)) k,
    ];
    if (keys.isEmpty) return 0;
    ctx.fileOpPending.removeWhere(keys.contains);
    for (final key in keys) {
      final raw = ctx.fileOpArgs.remove(key) ?? '';
      // 审计 R78-02：该键挂着的脚本 sleep 在真正执行解码/解包前等待。
      final sleepMs = takeDelay(ctx.fileDelays, key);
      if (sleepMs > 0) {
        ctx.sleepWaitedMs += sleepMs;
        await Future<void>.delayed(Duration(milliseconds: sleepMs));
      }
      ctx.fileOpResults[key] = await _runFileOp(key, raw);
    }
    return keys.length;
  }

  static const Set<String> _textExtensions = <String>{
    'txt',
    'text',
    'html',
    'htm',
    'xml',
    'json',
    'js',
    'css',
    'csv',
    'md',
    'log',
    'nfo',
  };

  static bool _looksLikeText(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0) return true;
    return _textExtensions.contains(name.substring(dot + 1).toLowerCase());
  }

  /// 文本解码（审计 R40）：显式声明 charset → 与请求编码（U13）共用
  /// [ShuyuanCharset] 注册表（GBK/Big5/Shift-JIS 缺位的 latin/cp/koi8 系
  /// 都能正确解码；未知标签显式抛错，不再静默按 UTF-8 解出乱码）；未声明
  /// → 严格 UTF-8 成功即用，失败回落 GBK，再失败按 UTF-8 容错。合法字符集
  /// 遇非法/截断字节走容错解码（Java `new String(bytes, cs)` 口径：坏序列
  /// 替换 U+FFFD 继续解出其余文本，不整体抛错）。
  static String _decodeTextFile(List<int> bytes, String? charsetName) {
    final label = (charsetName ?? '').trim();
    if (label.isEmpty) {
      // 无声明：与响应解码共用同一字节统计探测（UTF-8 → GBK/Big5），对齐
      // 基准 `readTxtFile`/`getZipStringContent` 走 `EncodingDetect.getEncode`
      //（审计 §124.2.2）；日韩编码仍不在此启发式内。
      try {
        final detected = ShuyuanCharset.detectEncoding(bytes);
        return ShuyuanCharset.decodeLenient(bytes, detected);
      } catch (_) {
        return utf8.decode(bytes, allowMalformed: true);
      }
    }
    return ShuyuanCharset.decodeLenient(bytes, label);
  }

  /// 执行一条文件族运算。键前缀约定：
  /// - `uz:<folder>:<contentHash>`：载荷 `[归档Base64]` → `{条目名: {b,t}}`；
  /// - `zc:<contentHash>:<entry>|<charset>[|x]`：载荷
  ///   `[归档Base64, entry, charset, explicit]` → `{b,t}`（未命中条目 → `{}`；
  ///   显式 charset 未知 → `{e}`）；
  /// - `tx:<contentHash>|<charset>[|x]`：载荷
  ///   `[bytesBase64, charset, explicit]` → `{t}`（显式 charset 未知 → `{e}`）。
  ///
  /// 归档解压走 [koni_archive]（审计 R40：unrar/un7z 此前是 zip 别名，
  /// RAR/7z 载荷静默返回空；koni 纯 Dart 支持 ZIP/TAR/7z/RAR 含 RAR5），
  /// 格式按内容自动识别。
  static Future<String> _runFileOp(String key, String raw) async {
    var payload = const <dynamic>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) payload = decoded;
    } catch (_) {}
    String arg(int i) => i < payload.length ? '${payload[i] ?? ''}' : '';
    try {
      if (key.startsWith('uz:') || key.startsWith('zc:')) {
        final bytes = base64Decode(arg(0));
        final archive = await Archive.openBytes(bytes);
        try {
          if (key.startsWith('uz:')) {
            final entries = <String, Map<String, String>>{};
            for (final f in archive.files) {
              final data = await archive.readBytes(f);
              entries[f.path] = <String, String>{
                'b': base64Encode(data),
                if (_looksLikeText(f.path)) 't': _decodeTextFile(data, null),
              };
            }
            return jsonEncode(entries);
          }
          final entry = arg(1);
          for (final f in archive.files) {
            if (f.path != entry) continue;
            final data = await archive.readBytes(f);
            final charset = arg(2);
            // 显式空/纯空白标签与 Java `Charset.forName("")` 同口径：非法字符集名
            // 直接抛错；未传标签（explicit 缺省）才走自动探测。
            if (arg(3) == '1' && charset.trim().isEmpty) {
              throw ShuyuanUnsupportedCharsetException(charset, '空标签不是合法字符集名');
            }
            return jsonEncode(<String, String>{
              'b': base64Encode(data),
              't': _decodeTextFile(data, charset),
            });
          }
          return '{}';
        } finally {
          await archive.close();
        }
      }
      if (key.startsWith('tx:')) {
        final bytes = base64Decode(arg(0));
        final charset = arg(1);
        if (arg(2) == '1' && charset.trim().isEmpty) {
          throw ShuyuanUnsupportedCharsetException(charset, '空标签不是合法字符集名');
        }
        return jsonEncode(<String, String>{
          't': _decodeTextFile(bytes, charset),
        });
      }
    } on ShuyuanUnsupportedCharsetException catch (e) {
      // 基准 `String(bytes, charset(charsetName))`：未知 charset 抛
      // UnsupportedCharsetException / IllegalCharsetNameException。不能吞成
      // `{}` 让脚本拿到空串（脚本会把「字符集写错」误当成「文件为空」）。
      // 返回错误载荷，由脚本侧 readTxtFile/getZipStringContent 重放时上抛
      // （脚本可 try/catch），与 `CharsetCodecHost` 的 `{e}` 协议一致。
      return jsonEncode(<String, String>{
        'e': 'java.io.UnsupportedEncodingException: ${e.label}',
      });
    } catch (_) {}
    return '{}';
  }

  /// 测试隔离。
  static void resetForTest() {
    _cookieCache = null;
    _cacheStore = null;
    _cacheMemoryStore.clear();
    _pageVfsText = null;
    _pageVfsBytes = null;
  }
}

/// 重放占位符（`__AJAX_n__` / `__WEBVIEW_n__`）：脚本在宿主取数前拿到的
/// 临时返回值。含占位符的内容不完整，不能持久化，也不能作为真实请求发出。
bool _hasReplayPlaceholderValue(String v) =>
    v.contains('__AJAX_') || v.contains('__WEBVIEW_');
