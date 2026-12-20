/// 文件命名 HEAD 探测的请求身份回归（审计 N29-03 / F29-07）。
///
/// 基准 `UrlUtil.getFileName(analyzeUrl)` 直接用已解析的 `headerMap` 发 HEAD，
/// 只覆盖方法与重定向策略；旧实现从剥掉 URL 选项的地址重新构造 AnalyzeUrl，
/// 鉴权头/retry/charset/type 全丢，需要鉴权的下载链接拿不到文件名。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/web_file_naming.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('headProbe 继承已解析请求身份', () {
    test('URL 选项的 header / retry / charset / type 全部沿用', () {
      final au = AnalyzeUrl(
        url: 'http://h.test/dl/123,{"headers":{"Authorization":"Bearer tok",'
            '"Referer":"https://ref.test/"},"retry":2,"charset":"gbk",'
            '"type":"text"}',
        baseUrl: 'http://h.test/',
      );
      final head = au.headProbe();
      expect(head.method, 'HEAD');
      expect(head.followRedirects, isFalse);
      expect(head.retry, 2);
      expect(head.charset, 'gbk');
      expect(head.requestType, 'text');
      expect(head.headerMap['Authorization'], 'Bearer tok');
      expect(head.headerMap['Referer'], 'https://ref.test/');
      // 基准 HEAD 走独立连接，不参与阶段缓存（键里没有 method）。
      expect(head.skipPageCache, isTrue);
      // url 字段保持已展开形态，选项后缀不再出现。
      expect(head.url, 'http://h.test/dl/123');
    });

    test('query 编码原样带过去，不二次编码', () {
      final au = AnalyzeUrl(
        url: 'http://h.test/dl/123?q={{key}},{"headers":{"X-A":"1"}}',
        key: '中文 空格',
        baseUrl: 'http://h.test/',
      );
      final head = au.headProbe();
      expect(head.requestUrl, au.requestUrl);
      expect(head.requestUrl, contains('%E4%B8%AD%E6%96%87%20%E7%A9%BA%E6%A0%BC'));
      // 不重复出现 `%25`（二次编码的痕迹）。
      expect(head.requestUrl, isNot(contains('%25')));
    });

    test('源 header 与选项 header 合并，且不丢源 header', () {
      final source = XiaoshuoBookSource(
        bookSourceUrl: 'http://h.test',
        bookSourceName: 't',
        header: '{"X-Source":"s1"}',
      );
      final au = AnalyzeUrl(
        url: 'http://h.test/dl/123,{"headers":{"Authorization":"Bearer tok"}}',
        baseUrl: 'http://h.test/',
        source: source,
      );
      final head = au.headProbe();
      expect(head.headerMap['X-Source'], 's1');
      expect(head.headerMap['Authorization'], 'Bearer tok');
    });
  });

  group('resolveWebFileName 的真实 HEAD 行为', () {
    late HttpServer server;
    late String origin;
    final requests = <String>[];
    final methods = <String>[];
    final auths = <String?>[];

    setUp(() async {
      requests.clear();
      methods.clear();
      auths.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) {
        requests.add('${req.uri.path}?${req.uri.query}');
        methods.add(req.method);
        auths.add(req.headers.value('authorization'));
        if (req.uri.path == '/dl/123') {
          // 路径无合法后缀 → 触发 HEAD；不跟随重定向，Location 头即真实地址。
          req.response
            ..statusCode = 302
            ..headers.set(HttpHeaders.locationHeader, '/files/ok.txt');
          req.response.close();
          return;
        }
        if (req.uri.path == '/dl/enc') {
          req.response
            ..statusCode = 302
            ..headers.set(HttpHeaders.locationHeader,
                '/files/%E4%B9%A6%20name.txt');
          req.response.close();
          return;
        }
        req.response
          ..statusCode = 200
          ..write('x');
        req.response.close();
      });
      origin = 'http://${server.address.address}:${server.port}';
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('带鉴权头的 HEAD 不跟随重定向，Location 末段作为文件名', () async {
      final au = AnalyzeUrl(
        url: '$origin/dl/123,{"headers":{"Authorization":"Bearer tok"},'
            '"retry":1}',
        baseUrl: '$origin/',
      );
      final name = await resolveWebFileName(au);
      expect(name, 'ok.txt');
      expect(methods, <String>['HEAD']);
      expect(requests, <String>['/dl/123?']);
      expect(auths, <String?>['Bearer tok']);
    });

    test('Location 百分号编码优先解码为真实文件名', () async {
      final au = AnalyzeUrl(
        url: '$origin/dl/enc',
        baseUrl: '$origin/',
      );
      final name = await resolveWebFileName(au);
      expect(name, '书 name.txt');
    });

    test('path 已带合法后缀时不发 HEAD', () async {
      final au = AnalyzeUrl(
        url: '$origin/files/ok.txt,{"headers":{"Authorization":"Bearer tok"}}',
        baseUrl: '$origin/',
      );
      final name = await resolveWebFileName(au);
      expect(name, 'ok.txt');
      expect(methods, isEmpty);
    });
  });

  test('Content-Disposition 声明 GBK 遇非法字节按 U+FFFD 容错解出文件名', () {
    // 合法 GBK「中文」+ 孤立非法字节 0x81：与 Java `new String(bytes, cs)`
    // 一致替换 U+FFFD 继续解，不能因一个坏字节把文件名解析整段抛掉。
    expect(
      webFileNameFromContentDisposition(
          "attachment; filename*=GBK''%D6%D0%CE%C4%81.txt"),
      '中文\uFFFD.txt',
    );
  });
}
