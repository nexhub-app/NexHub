/// 书源解析第八十一轮对等回归（Legado `BaseSource.getHeaderMap` / `AnalyzeUrl` 口径）：
/// - 源显式声明空 `User-Agent` 视为已声明：保留空串随请求发送，不回退宿主默认 UA，
///   也不再在 HEAD/WebView/URL 求值路径上被替换成默认 UA（R81-01）；
/// - `loginHeader` 的空串值同样生效并覆盖源 header / 选项头同名键（R81-02）；
/// - 空 `Content-Type` 等同未声明，自动补出的类型可覆盖空声明。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexhub/core/scraper/http_fetcher.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  XiaoshuoBookSource sourceWithHeader(
    String origin,
    Map<String, String> header,
  ) {
    return XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': origin,
      'bookSourceName': 'round81-source',
      'bookSourceType': 0,
      'header': jsonEncode(header),
    });
  }

  test('resolveRequestHeaders 保留源显式空 UA，不回退默认 UA', () {
    const origin = 'https://ua-empty.test';
    final source = sourceWithHeader(origin, <String, String>{
      'user-agent': '',
      'X-From': 'src',
    });
    final headers = AnalyzeUrl(
      url: '$origin/book/1',
      baseUrl: origin,
      source: source,
    ).resolveRequestHeaders();
    final uaKeys = headers.keys
        .where((k) => k.toLowerCase() == 'user-agent')
        .toList();
    expect(uaKeys, hasLength(1));
    expect(headers[uaKeys.single], '');
    expect(headers['X-From'], 'src');
    // 无 UA 键的源仍补默认 UA（与 R80 行为一致）。
    final defaults = AnalyzeUrl(
      url: '$origin/book/1',
      baseUrl: origin,
      source: XiaoshuoBookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': origin,
        'bookSourceName': 'no-ua',
        'bookSourceType': 0,
      }),
    ).resolveRequestHeaders();
    expect(
      defaults['User-Agent'],
      HttpFetcher.instance.userAgentForUrl('$origin/book/1'),
    );
  });

  test('真实请求：源显式空 UA 原样发出，loginHeader 空值覆盖源同名头', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    String? seenUa;
    String? seenReferer;
    String? seenEmpty;
    server.listen((req) async {
      seenUa = req.headers.value('user-agent');
      seenReferer = req.headers.value('referer');
      seenEmpty = req.headers.value('x-empty');
      req.response
        ..statusCode = 200
        ..write('ok');
      await req.response.close();
    });
    try {
      final origin = 'http://${server.address.address}:${server.port}';
      final source = sourceWithHeader(origin, <String, String>{
        'User-Agent': '',
        'Referer': 'https://src.referer/',
        'X-From': 'src',
      });
      final ctx = ShuyuanSourceContext('round81')
        ..bindSource(source);
      ctx.loginHeader['Referer'] = '';
      ctx.loginHeader['X-Empty'] = '';
      final body = await ShuyuanSourceContext.run(ctx, () async {
        final au = AnalyzeUrl(
          url: '$origin/book/1',
          baseUrl: origin,
          source: source,
        );
        return au.getStrResponse();
      });
      expect(body, 'ok');
      expect(seenUa, '');
      expect(seenUa, isNot(contains('Dart')));
      expect(seenReferer, '');
      expect(seenEmpty, '');
    } finally {
      await server.close(force: true);
    }
  });

  test('空 Content-Type 声明等同未声明：POST 表单仍自动补类型并编码', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    String? seenType;
    String? seenBody;
    server.listen((req) async {
      seenType = req.headers.value('content-type');
      seenBody = await utf8.decoder.bind(req).join();
      req.response
        ..statusCode = 200
        ..write('ok');
      await req.response.close();
    });
    try {
      final origin = 'http://${server.address.address}:${server.port}';
      final source = sourceWithHeader(origin, <String, String>{
        'Content-Type': '',
      });
      final ctx = ShuyuanSourceContext('round81-ct')..bindSource(source);
      final body = await ShuyuanSourceContext.run(ctx, () async {
        final au = AnalyzeUrl(
          url: '$origin/post  ,{"method":"POST","body":"a=1&b=中"}',
          baseUrl: origin,
          source: source,
        );
        return au.getStrResponse();
      });
      expect(body, 'ok');
      expect(seenType, 'application/x-www-form-urlencoded');
      expect(seenBody, contains('a=1&b='));
    } finally {
      await server.close(force: true);
    }
  });

  test('resolveRequestHeaders：loginHeader 空值覆盖源 header，URL 选项头仍优先',
      () async {
    const origin = 'https://login-empty.test';
    final source = sourceWithHeader(origin, <String, String>{
      'Referer': 'https://src.referer/',
      'X-Keep': '1',
    });
    final ctx = ShuyuanSourceContext('round81-resolve')..bindSource(source);
    ctx.loginHeader['Referer'] = '';
    final (overSource, overLogin) = await ShuyuanSourceContext.run(ctx, () async {
      final plain = AnalyzeUrl(
        url: '$origin/v',
        baseUrl: origin,
        source: source,
      ).resolveRequestHeaders();
      final withOption = AnalyzeUrl(
        url:
            '$origin/v ,{"headers":{"Referer":"https://opt.referer/","X-Opt":"2"}}',
        baseUrl: origin,
        source: source,
      ).resolveRequestHeaders();
      return (plain, withOption);
    });
    // loginHeader 空值覆盖源 header 同名键（Legado putAll）。
    expect(overSource['Referer'], '');
    expect(overSource['X-Keep'], '1');
    // URL 选项 headers 在 Legado 中于源/登录头之后写入 headerMap，优先级更高。
    expect(overLogin['Referer'], 'https://opt.referer/');
    expect(overLogin['X-Keep'], '1');
    expect(overLogin['X-Opt'], '2');
  });
}
