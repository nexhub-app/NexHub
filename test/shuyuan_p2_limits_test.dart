/// P2 局限收口批回归（对照 legado md3，2026-11-28 第六部分 §6 净增项）：
/// - UN01：URL 选项未知 method 降 GET（okhttp3 垫片经内部标记保留原值）；
/// - UN23：阶段缓存整份快照（status/message/headers/bytes）随正文一起存取；
/// - MO07：只带 `variable` 串的 SearchBook 载荷也要还原变量表；
/// - RJ114：废弃双参 `downloadFile` 缺 type 返回空串；
/// - RJ113：`isBlankUnicode` 空白码点表 + 缺失值口径（0 而非 -1）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/search_book.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('UN01 URL 选项 method 归一（legado UrlOption.setMethod）', () {
    test('未知 method 降为 GET', () {
      final a = AnalyzeUrl(url: 'https://e.test/p,{"method":"PUT"}');
      expect(a.method, 'GET');
      final b = AnalyzeUrl(url: 'https://e.test/p,{"method":"delete"}');
      expect(b.method, 'GET');
    });

    test('okhttp3 垫片的任意方法标记保留原值', () {
      final a = AnalyzeUrl(
        url: 'https://e.test/p,{"method":"PATCH","_syArbitraryMethod":true}',
      );
      expect(a.method, 'PATCH');
    });

    test('GET/POST/HEAD 大小写不敏感', () {
      expect(AnalyzeUrl(url: 'https://e.test/p,{"method":"post"}').method,
          'POST');
      expect(AnalyzeUrl(url: 'https://e.test/p,{"method":"head"}').method,
          'HEAD');
      expect(AnalyzeUrl(url: 'https://e.test/p').method, isNull);
    });
  });

  group('UN23 阶段缓存整份响应快照', () {
    test('写入后状态/原因短语/响应头/字节全部可读，移除时一并清理', () {
      final ctx = ShuyuanSourceContext('src-cache-snapshot');
      ctx.pageCachePut(
        'k',
        '<html>ok</html>',
        finalUrl: 'https://e.test/final',
        statusCode: 201,
        statusMessage: 'Created',
        headers: <String, List<String>>{
          'set-cookie': <String>['a=1', 'a=2'],
        },
        bytes: Uint8List.fromList(<int>[1, 2, 3]),
      );
      expect(ctx.pageCache['k'], '<html>ok</html>');
      expect(ctx.pageCacheFinalUrl['k'], 'https://e.test/final');
      expect(ctx.pageCacheStatus['k'], 201);
      expect(ctx.pageCacheMessage['k'], 'Created');
      expect(ctx.pageCacheHeaders['k']!['set-cookie'], <String>['a=1', 'a=2']);
      expect(ctx.pageCacheBytes['k'], <int>[1, 2, 3]);

      ctx.pageCacheRemove('k');
      expect(ctx.pageCacheStatus.containsKey('k'), isFalse);
      expect(ctx.pageCacheMessage.containsKey('k'), isFalse);
      expect(ctx.pageCacheHeaders.containsKey('k'), isFalse);
      expect(ctx.pageCacheBytes.containsKey('k'), isFalse);
    });

    test('阶段清理会清空全部快照表', () {
      final ctx = ShuyuanSourceContext('src-cache-clear')
        ..pageCachePut('k', 'body',
            statusCode: 200,
            statusMessage: 'OK',
            headers: <String, List<String>>{
              'x': <String>['1'],
            },
            bytes: Uint8List.fromList(<int>[9]));
      ctx.clearStageCaches();
      expect(ctx.pageCacheStatus, isEmpty);
      expect(ctx.pageCacheMessage, isEmpty);
      expect(ctx.pageCacheHeaders, isEmpty);
      expect(ctx.pageCacheBytes, isEmpty);
    });
  });

  group('MO07 变量载荷兼容', () {
    test('只有 variable 串的 SearchBook 也能还原变量表', () {
      final sb = SearchBook.fromJson(<String, dynamic>{
        'bookUrl': 'https://e.test/b/1',
        'name': '书',
        'variable': jsonEncode(<String, String>{'sign': 'abc', 'ts': '1'}),
      });
      expect(sb.variableMap, <String, String>{'sign': 'abc', 'ts': '1'});
      expect(sb.toBook().variableMap['sign'], 'abc');
    });

    test('variableMap 与 variable 同时存在时以 variableMap 为准', () {
      final sb = SearchBook.fromJson(<String, dynamic>{
        'bookUrl': 'https://e.test/b/1',
        'name': '书',
        'variable': jsonEncode(<String, String>{'sign': 'old'}),
        'variableMap': <String, String>{'sign': 'new'},
      });
      expect(sb.variableMap['sign'], 'new');
    });

    test('坏 JSON / 无变量字段时为空表', () {
      expect(
        SearchBook.fromJson(<String, dynamic>{'bookUrl': 'u', 'variable': '{'})
            .variableMap,
        isEmpty,
      );
      expect(SearchBook.fromJson(<String, dynamic>{'bookUrl': 'u'}).variableMap,
          isEmpty);
    });
  });

  group('RJ114 / RJ113 java 面', () {
    JsEngine engine() => JsEngine();

    test('废弃双参 downloadFile 缺 type 返回空串，有 type 正常落路径', () {
      final e = engine();
      expect(
        e.eval("java.downloadFile('00ff', 'https://x.test/a.zip')"),
        '',
      );
      final withType = e.eval(
          "java.downloadFile('00ff', 'https://x.test/a,{\"type\":\"zip\"}')");
      expect(withType, startsWith('shuyuan_cache/'));
      expect(withType, endsWith('.zip'));
    });

    test('字体空白码点表与缺失值口径', () {
      final b64 = base64Encode(
          File('assets/fonts/SmileySans-Oblique.ttf').readAsBytesSync());
      final e = engine();
      expect(e.eval("var f = java.queryTTF('$b64'); f === null ? 'NULL' : 'F'"),
          'F');
      expect(e.eval('f.isBlankUnicode(0x20) ? "Y" : "N"'), 'Y');
      expect(e.eval('f.isBlankUnicode(0x205f) ? "Y" : "N"'), 'Y');
      expect(e.eval('f.isBlankUnicode(0x41) ? "Y" : "N"'), 'N');
      // 缺失轮廓反查返回 0（不是 -1），调用方用 `!== 0` 判定命中。
      expect(e.eval('String(f.getUnicodeByGlyf(null))'), '0');
      expect(e.eval('String(f.getGlyphId(0x10ffff))'), '0');
    });
  });
}
