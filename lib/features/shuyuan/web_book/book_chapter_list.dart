/// 章节目录解析：依据书源 `ruleToc` 解析章节列表（标题、URL、卷/VIP/付费标记）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/scheduler.dart';

import '../../../core/utils/app_log.dart';
import '../analyze/js_engine.dart';
import '../analyze/analyze_rule.dart';
import '../analyze/legado_bool.dart';
import '../analyze/source_context.dart';
import '../model/book_source.dart';
import '../model/xiaoshuo_book.dart';
import '../model/xiaoshuo_book_chapter.dart';

/// 目录为空（对齐 legado `TocEmptyException`）：规则未命中、页面无章节或
/// 抓取失败都归为此异常，供上层区分「空目录」与「正常空结果」。
class TocEmptyException implements Exception {
  TocEmptyException([this.message = '目录为空']);

  final String message;

  @override
  String toString() => 'TocEmptyException: $message';
}

class BookChapterList {
  /// 章节解析分批让出的批量：每解析 N 章 `await` 一次，等界面画完一帧再继续。
  /// 设置页（高级 → 书源解析）可覆盖；默认 8。
  static int chapterYieldEvery = 8;

  /// 等界面真正画完一帧再继续解析：仅让出事件循环不够，连续同步计算仍会
  /// 饿死渲染帧导致页面冻住；这里挂到帧末回调，确保用户能持续滑动/点击。
  static Future<void> _yieldToFrame() async {
    try {
      final binding = SchedulerBinding.instance;
      final done = Completer<void>();
      binding.addPostFrameCallback((_) {
        if (!done.isCompleted) done.complete();
      });
      binding.scheduleFrame();
      await done.future.timeout(
        const Duration(milliseconds: 32),
        onTimeout: () {},
      );
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
  }

  /// [nextUrlsOut] 非空时回填本页 `ruleToc.nextTocUrl` 解析出的后续目录页
  /// 绝对 URL（对齐 legado：先取下一页列表，再解析章节；首页/串行跟随页
  /// 会继续提取，并发模式传 [getNextUrl]=false 不提取）。
  static Future<List<XiaoshuoBookChapter>> analyzeChapterList({
    required XiaoshuoBookSource bookSource,
    required XiaoshuoBook book,
    required String baseUrl,
    required String? redirectUrl,
    required String body,
    List<String>? nextUrlsOut,
    bool getNextUrl = true,
    bool applyReverse = true,
  }) async {
    final tocRule = bookSource.getTocRule();
    final analyzeRule = AnalyzeRule(book: book)
      ..setContent(body, redirectUrl ?? baseUrl)
      ..setBaseUrl(baseUrl)
      ..setRedirectUrl(redirectUrl ?? baseUrl);

    final nextTocRule = tocRule.nextTocUrl;

    var chapters = <XiaoshuoBookChapter>[];

    var listRule = tocRule.chapterList ?? '';
    var reverse = false;
    if (listRule.startsWith('-')) {
      reverse = true;
      listRule = listRule.substring(1);
    }
    if (listRule.startsWith('+')) {
      listRule = listRule.substring(1);
    }

    var elements = <dynamic>[];
    if (listRule.isEmpty) {
      AppLog.instance.w('[书源目录] chapterList 规则为空: 源=${bookSource.bookSourceName}');
    } else {
      try {
        elements = analyzeRule.getElements(listRule);
        AppLog.instance.d('[书源目录] 源=${bookSource.bookSourceName} '
            '规则=$listRule → ${elements.length}个元素');
      } catch (_) {}
    }

    // 下一页目录链接：legado `BookChapterList.getChapterList` 在 getElements
    // **之后**求值（旧实现放在之前：分页 URL 的变量/脚本副作用顺序与基准
    // 相反，且相对地址被提前绝对化会改变后续规则的输入）。
    if (getNextUrl &&
        nextUrlsOut != null &&
        nextTocRule != null &&
        nextTocRule.isNotEmpty) {
      try {
        final redirect = redirectUrl ?? baseUrl;
        for (final raw in analyzeRule.getStringList(nextTocRule, isUrl: true)) {
          final url = raw.trim();
          // legado BookChapterList：只排除当前页地址（redirectUrl），没有
          // 额外 scheme 白名单；分页链是否成环由调用方 visited 兜底。
          if (url.isEmpty || url == redirect) continue;
          if (!nextUrlsOut.contains(url)) nextUrlsOut.add(url);
        }
      } catch (_) {}
    }

    if (elements.isEmpty) {
      if (listRule.isNotEmpty) {
        AppLog.instance.w('[书源目录] 规则未命中任何元素: $listRule 源=${bookSource.bookSourceName}');
      }
      return chapters;
    }

    try {
      // 排除选择器：在进入逐条解析前，先剔除落在"最新章节预览"/"推荐"等
      // 非正文容器内的元素。比 [chapterScope] URL 前缀过滤更彻底——这些元素
      // 根本不会进入后续的标题提取/URL去重/垃圾标题过滤流程。
      if (tocRule.excludeSelector != null &&
          tocRule.excludeSelector!.isNotEmpty) {
        try {
          final excluded = analyzeRule.getElements(tocRule.excludeSelector!);
          if (excluded.isNotEmpty) {
            // 收集被排除容器及其所有后代元素（O(n*m)，但目录页元素通常 < 500）
            final excludedSet = <dynamic>{};
            for (final ex in excluded) {
              excludedSet.add(ex);
              // queryAll('*') 获取所有后代
              final descendants = ex.querySelectorAll('*');
              for (final d in descendants) {
                excludedSet.add(d);
              }
            }
            if (excludedSet.isNotEmpty) {
              elements = elements
                  .where((el) => !excludedSet.contains(el))
                  .toList();
            }
          }
        } catch (_) {
          // 排除选择器解析失败时不影响主流程（降级为不过滤）
        }
      }

      final ruleName = analyzeRule.splitSourceRule(tocRule.chapterName ?? '');
      final ruleUrl = analyzeRule.splitSourceRule(tocRule.chapterUrl ?? '');
      final ruleIsVolume = analyzeRule.splitSourceRule(tocRule.isVolume ?? '');
      final ruleIsVip = analyzeRule.splitSourceRule(tocRule.isVip ?? '');
      final ruleIsPay = analyzeRule.splitSourceRule(tocRule.isPay ?? '');
      final ruleUpdateTime = analyzeRule.splitSourceRule(tocRule.updateTime ?? '');

      var sliceStart = DateTime.now();
      for (int i = 0; i < elements.length; i++) {
        // 章节多时（数百章，每章 @js 规则同步占用 UI isolate）连续循环会
        // 冻结页面并触发系统 THREAD_BLOCK_3S/6S 强杀。每 [chapterYieldEvery]
        // 章、或单片耗时已超过一帧（16ms）就等界面画完一帧再继续，
        // 保证滑动/点击始终不被冻住。
        final needYield = i > 0 &&
            ((chapterYieldEvery > 0 && i % chapterYieldEvery == 0) ||
                DateTime.now().difference(sliceStart) >=
                    const Duration(milliseconds: 16));
        if (needYield) {
          await _yieldToFrame();
          sliceStart = DateTime.now();
        }
        if (ShuyuanSourceContext.current?.cancelProbe?.call() ?? false) {
          AppLog.instance.i('[书源目录] 解析已取消，停止剩余章节');
          break;
        }
        // 逐条隔离：源规则对个别条目抛异常（典型是 @js 空值）时跳过该条，
        // 不吞掉后续章节——否则一条坏数据会让整页目录解析为 0 章。
        try {
          analyzeRule.setContent(elements[i]);

          final bookChapter = XiaoshuoBookChapter(
            bookUrl: book.bookUrl,
            url: '',
            // legado `BookChapter(bookUrl, baseUrl = redirectUrl)`：章节自带
            // 目录页最终地址，供 getAbsoluteURL 拼接相对链接。
            baseUrl: redirectUrl ?? baseUrl,
          );
          // 对照 legado BookChapterList：逐条元素先绑定当前 chapter 再求值，
          // 章节规则的 JS（@js / {{...}}）才能读到 chapter.title/url 等；
          // 也保证本章 @put 的变量归本章。
          analyzeRule.setChapter(bookChapter);

          try {
            if (ruleName.isNotEmpty) {
              bookChapter.title = analyzeRule.getStringFromRules(ruleName);
            }
          } catch (_) {}

          try {
            if (ruleUrl.isNotEmpty) {
              // legado getString(urlRule, isUrl=true)：空结果回落 baseUrl
              //（而非空串），章节 URL 缺失的判定因此落在下方 isEmpty 分支。
              bookChapter.url =
                  analyzeRule.getStringFromRules(ruleUrl, isUrl: true);
            }
          } catch (_) {}

          // 与 legado 求值顺序一致：title → url → tag → isVolume。
          try {
            if (ruleUpdateTime.isNotEmpty) {
              bookChapter.tag = analyzeRule.getStringFromRules(ruleUpdateTime);
            }
          } catch (_) {}

          // 卷标记须在 URL 兜底前求值：urlRule 缺失时卷条目 URL 为空，
          // 需用标题占位而非 baseUrl。
          try {
            if (ruleIsVolume.isNotEmpty) {
              final isVolume = analyzeRule.getStringFromRules(ruleIsVolume);
              if (legadoIsTrue(isVolume)) {
                bookChapter.isVolume = true;
              }
            }
          } catch (_) {}

          if (bookChapter.url.isEmpty) {
            // 与 legado 一致：卷章节用标题+索引做 URL 占位，普通章节用
            // baseUrl 回退（不跳过，避免目录数丢失）。
            if (bookChapter.isVolume) {
              bookChapter.url = '${bookChapter.title}$i';
            } else {
              bookChapter.url = baseUrl;
            }
          }

          // 跨书过滤（源可配置 ruleToc.chapterScope = "bookDir"）：
          // 某些站点（如笔趣阁移动站）的目录页混入了"最新章节预览"等栏，
          // 其中包含指向【其他书籍】的章节链接。仅当章节 URL 与目录页同属一个
          // 书籍目录（前缀一致，含结尾斜线以区分 book_123 与 book_1234567）时
          // 才保留，剔除跨书链接。此为通用引擎能力，仅在源显式开启时生效，
          // 不影响其他源。
          //
          // 同时兼容绝对 URL（https://...）与相对路径（/book_N/...）两种格式：
          // getStringFromRules(isUrl:true) 通常会解析为绝对 URL，但某些解析路径
          // 可能返回相对路径，需双重校验。
          if (tocRule.chapterScope == 'bookDir' && baseUrl.isNotEmpty) {
            final prefix = _bookDirPrefix(baseUrl);
            if (prefix != null) {
              final absPrefix = '$prefix/';
              // 绝对 URL 前缀匹配
              if (bookChapter.url.startsWith(absPrefix)) {
                // 同一书 → 保留
              } else {
                // 相对路径兜底：从 baseUrl 和 chapterUrl 分别提取 /book_N 段比较
                final relMatch = _isSameBookDir(baseUrl, bookChapter.url);
                if (!relMatch) continue;
              }
            }
          }

          // 对照 legado：vip/pay 仅对标题非空的条目求值（少一次规则执行）。
          if (bookChapter.title.isNotEmpty) {
            try {
              if (ruleIsVip.isNotEmpty) {
                final isVip = analyzeRule.getStringFromRules(ruleIsVip);
                if (legadoIsTrue(isVip)) {
                  bookChapter.isVip = true;
                }
              }
            } catch (_) {}

            try {
              if (ruleIsPay.isNotEmpty) {
                final isPay = analyzeRule.getStringFromRules(ruleIsPay);
                if (legadoIsTrue(isPay)) {
                  bookChapter.isPay = true;
                }
              }
            } catch (_) {}

            // 对照 legado BookChapterList：单页内逐条全部入列（不去重）。
            // 同页重复链接（「最新章节预览」+ 正式列表）由合并层
            //（WebBook 的整列反转 → LinkedHashSet 去重）按工作顺序取舍，
            // 与基准的保留位置一致。
            chapters.add(bookChapter);
          }
        } catch (_) {
          // 跳过坏条目，继续解析后续元素。
        }
      }
    } catch (_) {}

    // legado 的 `-` 前缀翻转作用于**合并后的整章列表**（多页目录时页序
    // 也要反转）。分页调用方传 applyReverse=false，由汇总层统一翻转。
    if (reverse && applyReverse) {
      final reversed = chapters.reversed.toList();
      chapters.clear();
      chapters.addAll(reversed);
    }

    // 汇总日志：解析出的章节数与首章信息（目录为空时据此判断是
    // 「规则未命中」还是「命中但被过滤/URL为空」）。
    if (chapters.isEmpty) {
      AppLog.instance.w('[书源目录] 解析出 0 章: 源=${bookSource.bookSourceName} '
          '规则=$listRule（元素存在但章节为空，多为 chapterUrl 规则未命中）');
    } else {
      final first = chapters.first;
      final firstUrl =
          first.url.length > 60 ? '${first.url.substring(0, 60)}…' : first.url;
      AppLog.instance.d('[书源目录] 源=${bookSource.bookSourceName} '
          '共${chapters.length}章 首章=[${first.title}] url=$firstUrl');
    }

    for (int i = 0; i < chapters.length; i++) {
      chapters[i].index = i;
    }

    // preUpdateJs 是「更新目录前」执行的脚本（legado WebBook.runPreUpdateJs），
    // 由目录抓取方在请求目录页之前调用；解析阶段不再二次执行。
    // formatJs 不在这里执行：legado 在合并/去重/倒序/重编号之后做一次
    // 全局遍历（见 [applyFormatJs]），分页解析阶段不能提前消耗 gInt 状态。
    return chapters;
  }

  /// legado ruleToc.formatJs：整份目录合并、去重、倒序、重编号后单次执行。
  ///
  /// 绑定 `gInt`（整轮只初始化一次，脚本内自增跨章节延续）、`index`（1 起）、
  /// `chapter`（章节实体字段快照，含 baseUrl/variableMap）、`title`；legado
  /// 绑定的是 BookChapter 实体，脚本对 url/tag/isVip/index 等字段的直改都要
  /// 落回宿主；脚本返回值非 null（含空串）时最后覆盖章节标题。
  static void applyFormatJs(
      List<XiaoshuoBookChapter> chapters, String? formatJs) {
    if (formatJs == null || formatJs.trim().isEmpty || chapters.isEmpty) {
      return;
    }
    // 与其余规则共用「按源池化」的 JS 运行时（jsLib 全局可用、同源跨阶段
    // 复用），无活动上下文时退化为独立实例。
    final engine = JsEngine.forSource(ShuyuanSourceContext.current?.sourceId);
    final bindings = <String, dynamic>{'gInt': 0};
    // R57-01：legado 整份目录的 formatJs 在同一个 ScriptBindings 作用域里
    // 执行，脚本顶层 `var`/`function` 跨章可见；整轮结束后作用域销毁，
    // 临时声明不能泄漏到后续规则。
    engine.beginSharedTopLevelScope();
    try {
    for (var i = 0; i < chapters.length; i++) {
      final ch = chapters[i];
      bindings['index'] = i + 1;
      // legado 绑定的是 BookChapter 实体（字段名 title/url/tag/...）；
      // name 是旧别名，两者都提供以兼容不同写法。
      final snapshot = <String, dynamic>{
        'name': ch.title,
        'title': ch.title,
        'url': ch.url,
        'baseUrl': ch.baseUrl ?? '',
        'tag': ch.tag,
        'index': i,
        'isVolume': ch.isVolume,
        'isVip': ch.isVip,
        'isPay': ch.isPay,
        'bookUrl': ch.bookUrl,
        'wordCount': ch.wordCount,
        'reviewImg': ch.reviewImg,
        // legado 绑定的是真实 BookChapter 实体：媒体资源地址、EPUB 偏移与
        // 目录层级都必须可读可写，否则源对它们的修正会被静默丢弃。
        'resourceUrl': ch.resourceUrl ?? '',
        // legado BookChapter.titleMD5 惰性派生（getTitleMD5）：读取时未存
        // 即按 title 计算（审计 R50 剩余：此前脚本读该字段得 undefined）。
        'titleMD5': ch.titleMD5 ?? ch.effectiveTitleMD5(),
        'tocLevel': ch.tocLevel,
        'start': ch.start,
        'end': ch.end,
        'startFragmentId': ch.startFragmentId ?? '',
        'endFragmentId': ch.endFragmentId ?? '',
        'variable': ch.variable,
        'variableMap': Map<String, String>.from(ch.variableMap),
        '__syBigVariables': Map<String, String>.from(ch.bigVariableMap),
      };
      bindings['chapter'] = snapshot;
      bindings['title'] = ch.title;
      // 三态求值：异常保留原标题；null/undefined 不覆盖；空串也覆盖
      //（legado `eval(...)?.toString()?.let { title = it }`）。
      final outcome = engine.evalNullable(formatJs, bindings: bindings);
      // 章节变量写入回写（chapter.putVariable / 直改 variableMap）；
      // 须先于回读（回读触发的排空会重填快照通道）。
      final chapterVars = engine.takeJavaChapterVars();
      // 显式删除集：只遍历快照会把已删除的旧键永久留在章节实体上。
      for (final k in engine.takeJavaChapterDeleted()) {
        ch.putVariable(k, null);
      }
      chapterVars.forEach((k, v) {
        if (ch.variableMap[k] != v) ch.putVariable(k, v);
      });
      // 章节大变量（>=10000 字符）同口径回写：删除集先应用，再落新值。
      final bigVars = engine.takeJavaChapterBigVars();
      for (final k in bigVars.deleted) {
        ch.putBigVariable(k, null);
      }
      bigVars.vars.forEach((k, v) {
        if (ch.bigVariableMap[k] != v) ch.putBigVariable(k, v);
      });
      // 绑定快照在 JS 侧被原地修改（函数型助手不参与 JSON 序列化），
      // 回读整图后只落回脚本实际改动过的字段。直接读全局绑定，不再执行
      // 一遍脚本（避免 jsLib 检查与排空的额外副作用）。
      final mutated = engine.readGlobalJson('chapter');
      if (mutated is Map) {
        _applyChapterMutations(ch, snapshot, mutated);
      }
      // 返回值最后覆盖标题（脚本内直改 chapter.title 先生效，再被返回值覆盖）。
      if (!outcome.failed && outcome.value != null) {
        ch.title = outcome.value!;
      }
      // gInt 跨章累计（legado 整轮目录共用一个 ScriptBindings 作用域）：
      // 每章求值后把脚本里自增后的值读回绑定表，下一章按累计值注入。旧实现
      // 在这里 remove('gInt')，引擎的跨轮绑定清理会把全局 gInt 置成
      // undefined，第 2 章起 `gInt++` 变 NaN（审计 §104.3.1）。
      final nextGInt = engine.readGlobalJson('gInt');
      if (nextGInt != null) bindings['gInt'] = nextGInt;
    }
    } finally {
      engine.endSharedTopLevelScope();
    }
    // 回读的排空会留下本章变量快照，丢弃避免串到下一次规则求值。
    engine.takeJavaChapterVars();
    engine.takeJavaChapterBigVars();
  }

  /// 按差异把脚本对 chapter 快照的直改写回章节实体：未改字段不触碰
  ///（快照的 `baseUrl ?? ''` 等占位值不能写回成脏数据）。
  static void _applyChapterMutations(
      XiaoshuoBookChapter ch, Map<String, dynamic> before, Map mutated) {
    bool changed(String key) =>
        mutated.containsKey(key) && mutated[key] != before[key];

    if (changed('url') && mutated['url'] is String) {
      ch.url = mutated['url'] as String;
    }
    if (changed('baseUrl') && mutated['baseUrl'] is String) {
      ch.baseUrl = mutated['baseUrl'] as String;
    }
    if (changed('tag') && (mutated['tag'] == null || mutated['tag'] is String)) {
      ch.tag = mutated['tag'] as String?;
    }
    if (changed('title')) {
      final title = mutated['title'];
      if (title is String) {
        ch.title = title;
      } else if (title is num || title is bool) {
        ch.title = title.toString();
      }
    }
    if (changed('index')) {
      final raw = mutated['index'];
      final parsed = raw is num
          ? raw.toInt()
          : (raw is String ? int.tryParse(raw.trim()) : null);
      if (parsed != null) ch.index = parsed;
    }
    void applyText(String key, void Function(String? value) setter) {
      if (!changed(key)) return;
      final raw = mutated[key];
      if (raw == null) {
        setter(null);
      } else if (raw is String) {
        setter(raw);
      }
    }

    applyText('wordCount', (v) => ch.wordCount = v);
    applyText('reviewImg', (v) => ch.reviewImg = v);
    if (changed('variable')) {
      final raw = mutated['variable'];
      ch.variable = raw is String ? raw : null;
      // legado 的 variableMap 惰性取自 variable：直改 JSON 后正文阶段
      // @get 应读到新值；非 JSON 内容只保留原文，不破坏已解析变量表。
      final variable = ch.variable;
      if (variable != null && variable.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(variable);
          if (decoded is Map) {
            ch.variableMap
              ..clear()
              ..addAll(<String, String>{
                for (final e in decoded.entries)
                  e.key.toString(): e.value?.toString() ?? '',
              });
          }
        } catch (_) {}
      }
    }
    void applyFlag(String key, void Function(bool value) setter) {
      if (!changed(key)) return;
      final raw = mutated[key];
      // Rhino 对 primitive boolean 的 null 写入取 false。
      if (raw is bool) {
        setter(raw);
      } else if (raw == null) {
        setter(false);
      }
    }

    applyFlag('isVolume', (v) => ch.isVolume = v);
    applyFlag('isVip', (v) => ch.isVip = v);
    applyFlag('isPay', (v) => ch.isPay = v);

    applyText('resourceUrl', (v) => ch.resourceUrl = v);
    applyText('titleMD5', (v) => ch.titleMD5 = v);
    // bookUrl 非空字段：空串/占位写回不落（快照占位为 ''）。
    void applyBookUrl(String? v) {
      if (v != null && v.isNotEmpty) ch.bookUrl = v;
    }

    applyText('bookUrl', applyBookUrl);
    applyText('startFragmentId', (v) => ch.startFragmentId = v);
    applyText('endFragmentId', (v) => ch.endFragmentId = v);
    void applyInt(String key, void Function(int value) setter) {
      if (!changed(key)) return;
      final raw = mutated[key];
      final parsed = raw is num
          ? raw.toInt()
          : (raw is String ? int.tryParse(raw.trim()) : null);
      if (parsed != null) setter(parsed);
    }

    applyInt('tocLevel', (v) => ch.tocLevel = v);
    applyInt('start', (v) => ch.start = v);
    applyInt('end', (v) => ch.end = v);
  }

  /// 计算目录页 URL 所属书籍目录前缀（不含结尾斜杠）。
  ///
  /// 例：`https://m.biqubu3.com/book_12345/` 或
  /// `https://m.biqubu3.com/book_12345/index.html`
  /// → `https://m.biqubu3.com/book_12345`。
  /// 调用方比对时追加 "/" 以区分 `book_123` 与 `book_1234567` 这类相邻 ID。
  /// 若无法解析则返回 null（此时不过滤，保持原行为）。
  static String? _bookDirPrefix(String url) {
    try {
      final u = Uri.parse(url);
      var path = u.path;
      if (path.endsWith('/')) path = path.substring(0, path.length - 1);
      final dot = path.lastIndexOf('.');
      final slash = path.lastIndexOf('/');
      // 若路径以文件结尾（如 index.html），取其所在目录
      if (dot > slash) path = path.substring(0, slash);
      if (path.isEmpty) return null;
      return '${u.scheme}://${u.host}$path';
    } catch (_) {
      return null;
    }
  }

  /// 从 URL 中提取 /book_NNNN 段（书籍目录标识），用于跨书过滤的相对路径
  /// 兜底比对。若 URL 中不含 /book_ 数字模式则返回 null（不判定为跨书）。
  ///
  /// 例：`/book_4656/1.html` → `book_4656`
  /// `/book_4656/` → `book_4656`
  /// `https://m.biqubu3.com/book_4656/1.html` → `book_4656`
  /// `/search.php` → null
  static String? _extractBookDirSegment(String url) {
    final match = RegExp(r'/book_(\d+)').firstMatch(url);
    return match?.group(0)?.substring(1); // 去掉前导 '/' → "book_4656"
  }

  /// 判断 [baseUrl]（目录页）与 [chapterUrl]（章节链接）是否属于同一书籍目录。
  /// 双重策略：先尝试绝对/相对路径的 /book_N 段比较；都失败则剔除（默认不过滤
  /// 不确定的链接，避免「最新章节预览」等跨书栏目中的非标准 URL 被误放行）。
  static bool _isSameBookDir(String baseUrl, String chapterUrl) {
    final baseSeg = _extractBookDirSegment(baseUrl);
    final chSeg = _extractBookDirSegment(chapterUrl);
    if (baseSeg != null && chSeg != null) return baseSeg == chSeg;
    // 无法从任一 URL 提取 book_N 段 → 剔除（安全侧：宁可少收录也不混入跨书链接）
    return false;
  }
}

