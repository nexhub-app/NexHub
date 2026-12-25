/// 离线复现（临时，不入库）：书源规则引擎在真实页面夹具上的解析行为。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';
import 'package:nexhub/features/shuyuan/web_book/book_chapter_list.dart';
import 'package:nexhub/features/shuyuan/web_book/book_list.dart';

const _corpusFiles = <String>[
  r'E:\nexhub\_tmp\sources_sample\read-main\sources\yck-novel.json',
  r'E:\nexhub\_tmp\sources_sample\read-main\sources\yiove-novel.json',
  r'E:\nexhub\_tmp\sources_sample\Yuedu-master\shuyuan',
];

List<ShuyuanSource> _loadAll() {
  final sources = <ShuyuanSource>[];
  for (final path in _corpusFiles) {
    final f = File(path);
    if (!f.existsSync()) continue;
    final data = jsonDecode(f.readAsStringSync().replaceAll('\uFEFF', ''));
    final list = data is List
        ? data
        : (data is Map ? (data['bookSources'] ?? [data]) : const []);
    for (final e in list) {
      if (e is! Map<String, dynamic>) continue;
      final s = ShuyuanSource.fromJson(e);
      if (s.isValid) sources.add(s);
    }
  }
  return sources;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final sources = _loadAll();

  ShuyuanSource pick(String urlPart, String searchUrlPart) {
    final matches = sources
        .where((s) =>
            s.bookSourceUrl.contains(urlPart) &&
            !s.bookSourceUrl.contains('#') &&
            (s.searchUrl ?? '').contains(searchUrlPart))
        .toList();
    if (matches.isEmpty) throw StateError('missing $urlPart/$searchUrlPart');
    return matches.first;
  }

  test('唐三中文 搜索页 → BookList', () {
    final src = pick('xtangsanshu', '/s.php');
    final bs = src.toBookSource();
    final body = File(r'E:\nexhub\_tmp\ts_search.html').readAsStringSync();
    const base = 'http://www.xtangsanshu.info/s.php?ie=utf-8&s=&q=%E6%96%97%E7%A0%B4%E8%8B%8D%E7%A9%B9';

    final ar = AnalyzeRule()
      ..setContent(body, base)
      ..setBaseUrl(base)
      ..setRedirectUrl(base);
    final sr = bs.getSearchRule();
    stdout.writeln('[ts] bookList=${sr.bookList} name=${sr.bookName} url=${sr.bookUrl} cover=${sr.bookCoverUrl}');
    stdout.writeln('[ts] getElements(.bookbox)=${ar.getElements('.bookbox').length}');
    stdout.writeln('[ts] getElements(.bookbox@a.0)=${ar.getElements('.bookbox@a.0').length}');

    final books = BookList.analyzeBookList(
        bookSource: bs, baseUrl: base, body: body, isSearch: true, searchKey: '斗破苍穹');
    stdout.writeln('[ts] books=${books.length}');
    for (final b in books.take(3)) {
      stdout.writeln('[ts]   ${b.name} | ${b.bookUrl} | cover=${b.coverUrl}');
    }
  });

  test('蚂蚁阅读 搜索页 → BookList', () {
    final src = pick('mayitxt', 'searchkey');
    final bs = src.toBookSource();
    final body = File(r'E:\nexhub\_tmp\my_search.html').readAsStringSync();
    final base = src.bookSourceUrl.startsWith('http')
        ? '${src.bookSourceUrl}/modules/article/search.php?searchkey=%E6%96%97%E7%A0%B4%E8%8B%8D%E7%A9%B9'
        : 'http://wap.mayitxt.org/modules/article/search.php?searchkey=%E6%96%97%E7%A0%B4%E8%8B%8D%E7%A9%B9';

    final ar = AnalyzeRule()
      ..setContent(body, base)
      ..setBaseUrl(base)
      ..setRedirectUrl(base);
    final sr = bs.getSearchRule();
    stdout.writeln('[my] src=${src.bookSourceUrl} bookList=${sr.bookList} name=${sr.bookName} url=${sr.bookUrl}');
    stdout.writeln('[my] getElements(${sr.bookList})=${ar.getElements(sr.bookList ?? '').length}');

    final books = BookList.analyzeBookList(
        bookSource: bs, baseUrl: base, body: body, isSearch: true, searchKey: '斗破苍穹');
    stdout.writeln('[my] books=${books.length}');
    for (final b in books.take(3)) {
      stdout.writeln('[my]   ${b.name} | ${b.bookUrl} | cover=${b.coverUrl}');
    }
  });

  test('唐三详情页 TOC 规则', () async {
    final src = pick('xtangsanshu', '/s.php');
    final bs = src.toBookSource();
    final body = File(r'E:\nexhub\_tmp\ts_detail.html').readAsStringSync();
    const base = 'http://www.xtangsanshu.info/doupocangqiong2/';

    final ar = AnalyzeRule()
      ..setContent(body, base)
      ..setBaseUrl(base)
      ..setRedirectUrl(base);
    final tr = bs.getTocRule();
    stdout.writeln('[toc] chapterList=${tr.chapterList} name=${tr.chapterName} url=${tr.chapterUrl}');
    stdout.writeln('[toc] getElements(${tr.chapterList})=${ar.getElements(tr.chapterList ?? '').length}');

    final book = XiaoshuoBook(bookUrl: base, name: '斗破苍穹', tocUrl: base);
    final chapters = await BookChapterList.analyzeChapterList(
        bookSource: bs,
        book: book,
        baseUrl: base,
        redirectUrl: base,
        body: body);
    stdout.writeln('[toc] chapters=${chapters.length}');
    for (final c in chapters.take(3)) {
      stdout.writeln('[toc]   ${c.title} | ${c.url}');
    }
  });
}
