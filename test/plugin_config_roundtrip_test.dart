/// 源配置序列化往返：fromJson 接受的宿主字段必须被 toJson 原样写回（审计 M17）。
///
/// 历史问题：engine、防盗链头、WebView 扩展配置曾「能读不能写」——用户导入
/// 源正是经 toJson 落盘，重启/导出后这些字段丢失，行为随之改变。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/plugin_config.dart';

void main() {
  final source = <String, dynamic>{
    'id': 'demo_roundtrip',
    'version': 7,
    'name': '往返源',
    'author': 'tester',
    'type': 'animeSource',
    'responseType': 'html',
    'useWebview': true,
    'site': {
      'domain': 'www.example.com',
      'baseUrl': 'https://www.example.com/',
      'userAgent': 'UA/2.0',
      'cookies': 'k=v',
      'headers': {'X-Site': '1'},
      'publishPageUrl': 'https://pub.example.com/',
      'publishMirrorSelector': 'a.mirror',
    },
    'parser': {
      'type': 'hybrid',
      'entrypoints': {'latest': 'parseLatest'},
      'script': 'function parseLatest(){}',
      'overrides': {
        'detail': {'type': 'script', 'function': 'parseDetail'},
      },
    },
    'routes': {
      'latest': '/latest.html',
      'detail': {
        'url': '/detail/{id}.html',
        'method': 'get',
        'headers': {'Referer': 'https://www.example.com/'},
        'parser': {'type': 'builtin', 'function': 'parseDetail'},
      },
    },
    'selectors': {
      'latest': {'list': 'div.item'},
    },
    'stealthMode': true,
    'antiHotlinking': {
      'referer': 'https://ref.example/',
      'userAgent': 'UA/anti',
      'headers': {'X-Anti': 'yes'},
    },
    'mediaHostRewrite': {'img.example.com': 'cdn.example.com'},
    'webviewConfig': {
      'adblock': false,
      'timeoutSeconds': 33,
      'extraUserAgent': 'UA/webview',
    },
    'deprecated': true,
    'enabled': false,
    'enabledExplore': false,
    'isHidden': true,
    'migrationMessage': '已迁移',
    'engine': 'js',
    'ageRating': 'general',
  };

  test('关键宿主字段经 toJson 完整写回', () {
    final back = PluginConfig.fromJson(source).toJson();
    expect(back['engine'], 'js');
    expect(back['antiHotlinking'], source['antiHotlinking']);
    expect(back['webviewConfig'], source['webviewConfig']);
    expect(back['mediaHostRewrite'], source['mediaHostRewrite']);
    expect(back['selectors'], source['selectors']);
    expect(back['author'], 'tester');
    expect(back['useWebview'], true);
    expect(back['stealthMode'], true);
    expect(back['deprecated'], true);
    expect(back['enabled'], false);
    expect(back['enabledExplore'], false);
    expect(back['isHidden'], true);
    expect(back['migrationMessage'], '已迁移');
    expect(back['responseType'], 'html');
    expect(back['version'], 7);
    expect((back['site'] as Map)['publishMirrorSelector'], 'a.mirror');
    expect((back['site'] as Map)['headers'], {'X-Site': '1'});
    expect((back['routes'] as Map)['detail']['parser']['function'],
        'parseDetail');
  });

  test('二次往返稳定（toJson 结果可被 fromJson 原样读回）', () {
    final once = PluginConfig.fromJson(source).toJson();
    final twice = PluginConfig.fromJson(once).toJson();
    expect(twice, equals(once));
  });
}
