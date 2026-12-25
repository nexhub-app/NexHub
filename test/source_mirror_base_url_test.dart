// 镜像切换后「当前基址」回归锁。
//
// 背景：镜像选择只记在 ConfigLoader（box `source_mirrors`），源配置对象的
// `site.baseUrl` 恒为声明主域。凡是拿 site.baseUrl 当「当前该去哪个域」的入口
// ——播放器 / 下载嗅探 WebView 的播放页地址、渲染页回灌解析的相对链接基准、
// 采集 API 的详情地址、Bearer 令牌的 Cookie 查找——都会绕过镜像切换：切了
// 镜像，WebView 打开的仍是默认镜像。
//
// 契约：未切镜像时行为与旧版一致（激活镜像 == site.baseUrl）；切了镜像后
// 一律落在激活镜像上；调用方显式传入的基址仍优先。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:nexhub/core/auth/source_auth_header.dart';
import 'package:nexhub/core/download/video_link_sniffer.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/core/resolver/builtin_resolver.dart';
import 'package:nexhub/core/scraper/collect_api_parser.dart';
import 'package:nexhub/core/scraper/http_fetcher.dart';
import 'package:nexhub/core/services/config_loader.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _declaredBase = 'https://www.example.com';
const String _mirrorBase = 'https://mirror.example.com';

PluginConfig _source(
  String id, {
  String baseUrl = _declaredBase,
  String domain = 'www.example.com',
  Map<String, dynamic>? selectors,
  Map<String, dynamic>? comments,
}) {
  return PluginConfig.fromJson(<String, dynamic>{
    'id': id,
    'name': id,
    'type': 'animeSource',
    'responseType': 'html',
    'site': <String, dynamic>{'domain': domain, 'baseUrl': baseUrl},
    'parser': <String, dynamic>{'type': 'xpath'},
    'routes': <String, dynamic>{'latest': '/latest.html'},
    if (selectors != null) 'selectors': selectors,
    if (comments != null) 'comments': comments,
  });
}

void main() {
  // HttpFetcher 单例构造会触达 SharedPreferences 平台通道；syncCookies 经
  // CookieStore 落盘（Hive）——显式初始化 + 打桩存储 + 临时目录。
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(const <String, Object>{});
  setUpAll(() async {
    Hive.init(
        Directory.systemTemp.createTempSync('nexhub_mirror_base_test').path);
    await ConfigLoader.instance.init();
  });

  group('ConfigLoader.getActiveMirror', () {
    test('未切镜像：回退声明主域（旧行为）', () {
      final source = _source('mirror_base_default');
      expect(ConfigLoader.instance.getActiveMirror(source), _declaredBase);
    });
  });

  group('VideoLinkSniffer.absolutePageUrl（嗅探 WebView 加载地址）', () {
    test('未切镜像：相对播放页按声明主域补全', () {
      final source = _source('mirror_sniffer_default');
      expect(
        VideoLinkSniffer.absolutePageUrl(source, '/vodplay/123-1-1.html'),
        '$_declaredBase/vodplay/123-1-1.html',
      );
    });

    test('切镜像后：相对播放页落在激活镜像，而不是默认镜像', () {
      final source = _source('mirror_sniffer_switched');
      ConfigLoader.instance.setActiveMirror(source.id, _mirrorBase);
      expect(
        VideoLinkSniffer.absolutePageUrl(source, '/vodplay/123-1-1.html'),
        '$_mirrorBase/vodplay/123-1-1.html',
      );
      expect(
        VideoLinkSniffer.absolutePageUrl(source, 'vodplay/123-1-1.html'),
        '$_mirrorBase/vodplay/123-1-1.html',
      );
    });

    test('已是绝对地址：原样返回，不改 host', () {
      final source = _source('mirror_sniffer_absolute');
      ConfigLoader.instance.setActiveMirror(source.id, _mirrorBase);
      const absolute = 'https://cdn.example.com/play/1.html';
      expect(VideoLinkSniffer.absolutePageUrl(source, absolute), absolute);
    });

    test('基址为空：无法补全返回 null（旧行为）', () {
      final source = _source('mirror_sniffer_empty', baseUrl: '');
      expect(VideoLinkSniffer.absolutePageUrl(source, '/play/1.html'), isNull);
    });
  });

  group('BuiltinResolver.resolveFromHtml 未传 baseUrl（渲染页回灌解析）', () {
    const html = '''
<html><body>
<div class="item">
  <a href="/v/1"><span class="t">某番剧</span><img data-src="/upload/vod/a.webp"/></a>
</div>
</body></html>
''';
    Map<String, dynamic> selectors() => <String, dynamic>{
          'latest': <String, dynamic>{
            'list': 'div.item',
            'id': 'a@href',
            'title': '.t',
            'cover': 'img@data-src',
          },
        };

    test('未切镜像：相对封面按声明主域补全（旧行为）', () async {
      final source = _source('mirror_render_default', selectors: selectors());
      final items =
          await const BuiltinResolver().resolveFromHtml(source, 'latest', html)
              as List;
      expect(items[0].coverUrl, '$_declaredBase/upload/vod/a.webp');
    });

    test('切镜像后：镜像页里的相对封面补到激活镜像，而不是默认镜像', () async {
      final source = _source('mirror_render_switched', selectors: selectors());
      ConfigLoader.instance.setActiveMirror(source.id, _mirrorBase);
      final items =
          await const BuiltinResolver().resolveFromHtml(source, 'latest', html)
              as List;
      expect(items[0].coverUrl, '$_mirrorBase/upload/vod/a.webp');
    });

    test('调用方显式传入的 baseUrl 仍优先', () async {
      final source = _source('mirror_render_explicit', selectors: selectors());
      ConfigLoader.instance.setActiveMirror(source.id, _mirrorBase);
      final items = await const BuiltinResolver().resolveFromHtml(
        source,
        'latest',
        html,
        baseUrl: 'https://explicit.example.com',
      ) as List;
      expect(
        items[0].coverUrl,
        'https://explicit.example.com/upload/vod/a.webp',
      );
    });
  });

  group('CollectApiParser（采集 API 详情地址）', () {
    final json = <String, dynamic>{
      'list': <Map<String, dynamic>>[
        <String, dynamic>{'vod_id': 7, 'vod_name': '某剧'},
      ],
    };

    test('未切镜像：详情地址在声明主域（旧行为）', () {
      final source = _source('mirror_collect_default');
      final items = CollectApiParser.parseList(json, source);
      expect(
        items[0].detailUrl,
        '$_declaredBase/api.php/provide/vod/?ac=detail&ids=7',
      );
    });

    test('切镜像后：详情地址落在激活镜像', () {
      final source = _source('mirror_collect_switched');
      ConfigLoader.instance.setActiveMirror(source.id, _mirrorBase);
      final items = CollectApiParser.parseList(json, source);
      expect(
        items[0].detailUrl,
        '$_mirrorBase/api.php/provide/vod/?ac=detail&ids=7',
      );
    });
  });

  group('sourceAuthHeader（Bearer 令牌 Cookie 查找）', () {
    Map<String, dynamic> login() => <String, dynamic>{
          'login': <String, dynamic>{
            'sendTokenAs': 'bearer',
            'checkCookie': 'access_token',
          },
        };

    // jar 写入没有清理钩子：每个用例独占一组假 host，防用例间串味。
    const declaredHost = 'bearer-declared.example.com';
    const mirrorHost = 'bearer-mirror.example.com';

    test('声明域有令牌：仍取声明域（旧行为）', () {
      final source = _source('mirror_bearer_default',
          baseUrl: 'https://$declaredHost',
          domain: declaredHost,
          comments: login());
      HttpFetcher.instance.syncCookies(declaredHost, 'access_token=declared');
      expect(sourceAuthHeader(source),
          <String, String>{'Authorization': 'Bearer declared'});
    });

    test('切镜像后在镜像域登录：令牌回退到激活镜像 host 查找', () {
      final source = _source('mirror_bearer_switched',
          baseUrl: 'https://$declaredHost',
          domain: declaredHost,
          comments: login());
      ConfigLoader.instance.setActiveMirror(
          source.id, 'https://$mirrorHost');
      // 镜像域的登录 Cookie 由登录 WebView 回灌到镜像 host；声明域下没有令牌。
      HttpFetcher.instance.syncCookies(declaredHost, 'cf_clearance=only');
      HttpFetcher.instance.syncCookies(mirrorHost, 'access_token=mirror');
      expect(sourceAuthHeader(source),
          <String, String>{'Authorization': 'Bearer mirror'});
    });

    test('两处都没有令牌：不附加 Authorization', () {
      final source = _source('mirror_bearer_none',
          baseUrl: 'https://bearer-none.example.com', comments: login());
      ConfigLoader.instance.setActiveMirror(
          source.id, 'https://bearer-none-mirror.example.com');
      expect(sourceAuthHeader(source), isNull);
    });
  });
}
