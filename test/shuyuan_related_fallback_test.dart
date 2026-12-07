/// 相关推荐「作者其它作品」兜底的结果过滤（审计 X16/X17）：
/// 归一化作者精确匹配、排除当前书（URL 与同名）、按 bookUrl 去重；
/// 模块有结果时不触发兜底搜索。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/core/models/media_item.dart';
import 'package:nexhub/core/models/related_group.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_novel_resolver.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  late HttpServer server;
  late String base;
  late int searchHits;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    searchHits = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://${server.address.host}:${server.port}';
    server.listen((req) {
      final path = req.uri.path;
      void send(String html, [int status = 200]) {
        req.response
          ..statusCode = status
          ..headers.contentType = ContentType.html
          ..write(html);
        req.response.close();
      }

      String list(List<(String, String, String)> books) => '<ul id="list">'
          '${books.map((b) => '<li class="item">'
              '<a href="$base/book/${b.$1}">${b.$2}</a>'
              '<span class="author">${b.$3}</span></li>').join()}'
          '</ul>';

      switch (path) {
        case '/detail/current':
          return send('<div class="info"><h1>当前书</h1>'
              '<span class="author">作者：张三</span></div>');
        case '/rel/only.html':
          // 关联模块过滤当前书后为空 → 触发作者兜底。
          return send(list([('current', '当前书', '张三')]));
        case '/rel/has.html':
          return send(list([('other', '同类书', '张三')]));
        case '/search':
          searchHits++;
          // 搜索页混入：同名当前书、作者带前缀、异作者、重复 URL。
          return send(list([
            ('x1', '当前书', '张三'),
            ('a2', '甲书', '作者：张三'),
            ('a3', '乙书', '李四'),
            ('a2', '甲书重复', '张三'),
          ]));
        default:
          return send('', 404);
      }
    });
  });

  tearDown(() => server.close(force: true));

  Map<String, dynamic> sourceJson({String relatedBooks = '/rel/only.html'}) {
    return <String, dynamic>{
      'bookSourceUrl': '$base/',
      'bookSourceName': 'related-fallback',
      'bookSourceType': 0,
      'searchUrl': '$base/search?keyword={{key}}',
      'ruleSearch': <String, dynamic>{
        'bookList': '#list li.item',
        'name': 'a@text',
        'author': 'span.author@text',
        'bookUrl': 'a@href',
      },
      'ruleBookInfo': <String, dynamic>{
        'name': 'h1@text',
        'author': 'span.author@text',
        'relatedBooks': jsonEncode(<Map<String, String>>[
          {'key': 'm1', 'title': '同类推荐', 'url': relatedBooks},
        ]),
      },
      'ruleExplore': <String, dynamic>{
        'bookList': '#list li.item',
        'name': 'a@text',
        'author': 'span.author@text',
        'bookUrl': 'a@href',
      },
    };
  }

  Future<List<MediaItem>> relatedFor(String relatedBooks) async {
    final cfg = ShuyuanAdapter.toPluginConfig(
        ShuyuanSource.fromJson(sourceJson(relatedBooks: relatedBooks)));
    final resolver = ShuyuanNovelResolver();
    // 详情先跑一次：作者落进 resolver 的详情缓存，兜底才拿得到作者。
    await resolver.resolve(cfg, 'detail', vars: <String, String>{
      'id': '$base/detail/current',
    });
    final out = await resolver.resolve(cfg, 'related', vars: <String, String>{
      'id': '$base/detail/current',
    });
    return (out as List).cast<MediaItem>();
  }

  test('作者兜底：归一化作者精确匹配、排除同名当前书、按 URL 去重', () async {
    final items = await relatedFor('/rel/only.html');
    // 简繁补搜会多发一次请求，兜底本身必须发生。
    expect(searchHits, greaterThanOrEqualTo(1));
    // 只剩归一化作者相同、书名不同、URL 不重复的「甲书」。
    expect(items.map((i) => i.title).toList(), ['甲书']);
  });

  test('模块本身有结果时不触发作者兜底', () async {
    final items = await relatedFor('/rel/has.html');
    expect(searchHits, 0);
    expect(items.map((i) => i.title).toList(), ['同类书']);
  });

  Future<List<RelatedGroup>> groupsFor(String relatedBooks) async {
    final cfg = ShuyuanAdapter.toPluginConfig(
        ShuyuanSource.fromJson(sourceJson(relatedBooks: relatedBooks)));
    final resolver = ShuyuanNovelResolver();
    await resolver.resolve(cfg, 'detail', vars: <String, String>{
      'id': '$base/detail/current',
    });
    final groups = await resolver.resolve(
      cfg,
      'relatedModules',
      vars: <String, String>{'id': '$base/detail/current'},
    );
    return (groups as List).cast<RelatedGroup>();
  }

  test('分组形态保留模块标题与 key，兜底组标题为归一化作者', () async {
    final moduleGroups = await groupsFor('/rel/has.html');
    expect(moduleGroups, hasLength(1));
    expect(moduleGroups.first.title, '同类推荐');
    expect(moduleGroups.first.key, 'm1');
    expect(moduleGroups.first.items.map((i) => i.title).toList(), ['同类书']);

    final fallbackGroups = await groupsFor('/rel/only.html');
    expect(fallbackGroups, hasLength(1));
    expect(fallbackGroups.first.key, 'authorOtherWorks');
    expect(fallbackGroups.first.title, '张三');
    expect(fallbackGroups.first.items.map((i) => i.title).toList(), ['甲书']);
  });
}
