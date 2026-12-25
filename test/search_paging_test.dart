/// 搜索翻页能力判定回归（对等余量 LI01）。
///
/// 搜索界面只在「该源声明了翻页占位符」时才触底追加下一页。原生源看
/// 路由 URL 的 `{page}`；书源路由 URL 恒为空，能力在
/// `selectors['xiaoshuo']['searchUrl']` 的 `{{page}}` 模板里——旧实现漏了
/// 后者，书源搜索永远只取第 1 页。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/core/scraper/search_paging.dart';

PluginConfig _config({
  Map<String, dynamic> routes = const <String, dynamic>{},
  Map<String, dynamic>? selectors,
}) =>
    PluginConfig.fromJson(<String, dynamic>{
      'id': 'paging_test',
      'name': 'paging_test',
      'type': 'novelSource',
      'site': <String, dynamic>{
        'domain': 'www.example.com',
        'baseUrl': 'https://www.example.com/',
      },
      'parser': <String, dynamic>{'type': 'builtin'},
      if (routes.isNotEmpty) 'routes': routes,
      if (selectors != null) 'selectors': selectors,
    });

void main() {
  group('原生源：路由 URL 的 {page}', () {
    test('声明 {page} 判定可翻页', () {
      final source = _config(
        routes: <String, dynamic>{
          'search': <String, dynamic>{
            'url': '/search?q={key}&p={page}',
            'method': 'GET',
          },
        },
      );
      expect(sourceSupportsSearchPaging(source), isTrue);
    });

    test('未声明 {page} 判定不可翻页', () {
      final source = _config(
        routes: <String, dynamic>{
          'search': <String, dynamic>{
            'url': '/search?q={key}',
            'method': 'GET',
          },
        },
      );
      expect(sourceSupportsSearchPaging(source), isFalse);
    });
  });

  group('书源：searchUrl 模板的 {{page}}', () {
    test('{{page}} 判定可翻页', () {
      final source = _config(
        routes: <String, dynamic>{
          'search': <String, dynamic>{'url': '', 'method': 'GET'},
        },
        selectors: <String, dynamic>{
          'xiaoshuo': <String, dynamic>{
            'bookSourceUrl': 'https://s.test',
            'searchUrl': 'https://s.test/search?q={{key}}&p={{page}}',
          },
        },
      );
      expect(sourceSupportsSearchPaging(source), isTrue);
    });

    test('算术写法 {{page-1}} 也能识别', () {
      final source = _config(
        selectors: <String, dynamic>{
          'xiaoshuo': <String, dynamic>{
            'searchUrl': 'https://s.test/search?q={{key}}&p={{page-1}}',
          },
        },
      );
      expect(sourceSupportsSearchPaging(source), isTrue);
    });

    test('无 page 占位符判定不可翻页', () {
      final source = _config(
        selectors: <String, dynamic>{
          'xiaoshuo': <String, dynamic>{
            'searchUrl': 'https://s.test/search?q={{key}}',
          },
        },
      );
      expect(sourceSupportsSearchPaging(source), isFalse);
    });

    test('searchUrl 为 JS 规则时不误判', () {
      final source = _config(
        selectors: <String, dynamic>{
          'xiaoshuo': <String, dynamic>{
            'searchUrl': '@js:"https://s.test/s?q="+key',
          },
        },
      );
      expect(sourceSupportsSearchPaging(source), isFalse);
    });
  });

  test('无任何路由/选择器时不可翻页', () {
    expect(sourceSupportsSearchPaging(_config()), isFalse);
  });
}
