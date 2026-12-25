/// UN14：书源声明 SOCKS 代理时的建连（`core/network/runtime/socks_dialer`）。
///
/// 背景：`HttpClient.findProxy` 只认 `PROXY` / `DIRECT`，书源此前声明
/// `socks5://` 只能显式直连。SOCKS 改走 `connectionFactory` 握手后，本组
/// 测试守住四件事：http / https 都能通、账号密码与拒绝应答如实报错（不回落
/// 直连）、域名交给代理解析、长连接复用不重复握手。
/// 同一拨号器的全局档案接入（手动 SOCKS5 / 系统代理）在
/// `network_client_builder_test.dart`。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexhub/core/network/runtime/socks_dialer.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';

import 'support/socks_test_server.dart';

const Duration _wait = Duration(seconds: 10);

late HttpServer _plain;
int _plainHits = 0;
late HttpServer _tls;

HttpClient _proxied(SocksTestServer proxy, {String user = '', String pass = ''}) {
  final client = HttpClient()..connectionTimeout = _wait;
  bindSocksProxy(
    client,
    SocksProxy(
      host: '127.0.0.1',
      port: proxy.port,
      username: user,
      password: pass,
      socks4: proxy.socks4,
    ),
    onBadCertificate: (_) => true,
  );
  return client;
}

Future<String> _get(HttpClient client, String url) async {
  final request = await client.getUrl(Uri.parse(url)).timeout(_wait);
  final response = await request.close().timeout(_wait);
  return response.transform(utf8.decoder).join().timeout(_wait);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  late SocksTestServer socks5;
  late SocksTestServer socks5auth;
  late SocksTestServer socks5reject;
  late SocksTestServer socks4;
  late String plainOrigin;
  late int tlsPort;

  setUpAll(() async {
    _plain = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    plainOrigin = 'http://${_plain.address.address}:${_plain.port}';
    _plain.listen((request) {
      _plainHits++;
      request.response
        ..headers.contentType = ContentType.json
        ..write('{"items":["plain-ok"]}');
      request.response.close();
    });
    _tls = await startTlsTestServer((request) {
      request.response
        ..headers.contentType = ContentType.text
        ..write('TLS-OK');
      request.response.close();
    });
    tlsPort = _tls.port;
  });

  tearDownAll(() {
    _plain.close(force: true);
    _tls.close(force: true);
  });

  setUp(() async {
    HttpOverrides.global = null;
    _plainHits = 0;
    final resolve = <String, String>{tlsProbeHost: '127.0.0.1'};
    socks5 = await SocksTestServer.start(resolve: resolve);
    socks5auth = await SocksTestServer.start(
        username: 'u', password: 'p', resolve: resolve);
    socks5reject = await SocksTestServer.start(reject: true);
    socks4 = await SocksTestServer.start(socks4: true, resolve: resolve);
  });

  tearDown(() async {
    await socks5.close();
    await socks5auth.close();
    await socks5reject.close();
    await socks4.close();
  });

  group('socks_dialer', () {
    test('findProxy 的 SOCKS 写法被 SDK 判为非法配置（本实现不走 findProxy 的原因）', () async {
      final client = HttpClient()..findProxy = (_) => 'SOCKS 127.0.0.1:1080';
      addTearDown(() => client.close(force: true));
      await expectLater(
        _get(client, '$plainOrigin/'),
        throwsA(isA<HttpException>().having(
            (e) => e.message, 'message', contains('Invalid proxy configuration'))),
      );
    });

    test('SOCKS5 http：经代理到达目标', () async {
      final client = _proxied(socks5);
      addTearDown(() => client.close(force: true));
      expect(await _get(client, '$plainOrigin/a'), contains('plain-ok'));
      expect(_plainHits, 1);
      expect(socks5.connects, hasLength(1));
    });

    test('长连接复用：同一条隧道承载后续请求', () async {
      final client = _proxied(socks5);
      addTearDown(() => client.close(force: true));
      var connects = 0;
      for (var i = 0; i < 3; i++) {
        expect(await _get(client, '$plainOrigin/keep-alive'), contains('plain-ok'));
        // HttpClient 在响应读完后才把连接放回空闲池（异步）：留一个事件循环
        // 让下一次请求能取回它，这里验证的是中转后的连接可被复用。
        await Future<void>.delayed(Duration.zero);
        connects = socks5.connects.length;
      }
      expect(_plainHits, 3);
      // 三次请求没有各自握手一次，即同一条隧道承载了后续请求。
      expect(connects, lessThan(3));
    });

    test('SOCKS5 https：握手后在同一 socket 上完成 TLS，域名交给代理解析', () async {
      final client = _proxied(socks5);
      addTearDown(() => client.close(force: true));
      expect(await _get(client, 'https://$tlsProbeHost:$tlsPort/'), 'TLS-OK');
      // 本机解析不到 probe.test，能通即证明域名是原样发给代理的。
      expect(socks5.connects, ['domain $tlsProbeHost:$tlsPort']);
    });

    test('SOCKS5 账号密码：正确通过，错误如实报错', () async {
      final ok = _proxied(socks5auth, user: 'u', pass: 'p');
      addTearDown(() => ok.close(force: true));
      expect(await _get(ok, '$plainOrigin/auth'), contains('plain-ok'));

      final bad = _proxied(socks5auth, user: 'u', pass: 'wrong');
      addTearDown(() => bad.close(force: true));
      await expectLater(
        _get(bad, '$plainOrigin/auth'),
        throwsA(isA<SocketException>()
            .having((e) => e.message, 'message', contains('账号或密码错误'))),
      );
      expect(_plainHits, 1);
    });

    test('代理要求认证但未提供账号：报错而不是空手上阵', () async {
      // 代理对「只提议免认证」的客户端回 0xFF（无可接受方式）。
      final client = _proxied(socks5auth);
      addTearDown(() => client.close(force: true));
      await expectLater(
        _get(client, '$plainOrigin/no-auth'),
        throwsA(isA<SocketException>()
            .having((e) => e.message, 'message', contains('可能要求账号密码'))),
      );
      expect(_plainHits, 0);
    });

    test('代理连不上目标：请求失败，不回落直连', () async {
      final client = _proxied(socks5reject);
      addTearDown(() => client.close(force: true));
      await expectLater(
        _get(client, '$plainOrigin/rejected'),
        throwsA(isA<SocketException>()
            .having((e) => e.message, 'message', contains('拒绝连接'))),
      );
      expect(_plainHits, 0);
    });

    test('代理不应答：按连接超时失败，不留半开连接', () async {
      final silent = await SocksTestServer.start(silent: true);
      addTearDown(silent.close);
      final client = HttpClient()
        ..connectionTimeout = const Duration(milliseconds: 400);
      bindSocksProxy(client, SocksProxy(host: '127.0.0.1', port: silent.port));
      addTearDown(() => client.close(force: true));
      await expectLater(
        _get(client, '$plainOrigin/slow'),
        throwsA(isA<SocketException>()
            .having((e) => e.message, 'message', contains('timed out'))),
      );
      expect(_plainHits, 0);
    });

    test('SOCKS4a：域名目标经 4a 形态转发', () async {
      final client = _proxied(socks4);
      addTearDown(() => client.close(force: true));
      expect(await _get(client, 'https://$tlsProbeHost:$tlsPort/v4'), 'TLS-OK');
      expect(socks4.connects, ['4a-domain $tlsProbeHost:$tlsPort']);
    });
  });

  group('AnalyzeUrl 源声明 proxy', () {
    Future<String> fetch(String proxy) => AnalyzeUrl(
          url: '$plainOrigin/api,{"proxy":"$proxy"}',
          baseUrl: '$plainOrigin/',
          source: XiaoshuoBookSource(
            bookSourceUrl: '$plainOrigin/',
            bookSourceName: '本地 SOCKS 源',
            enabledCookieJar: false,
          ),
        ).getStrResponse();

    test('socks5://host:port 经代理取回正文', () async {
      final ctx = await ShuyuanSourceContext.forSource('socks-plain');
      final body = await ShuyuanSourceContext.run(ctx, () => fetch('socks5://127.0.0.1:${socks5.port}'));
      expect(body, contains('plain-ok'));
      expect(socks5.connects, hasLength(1));
    });

    test('标准 user:pass@host:port 与 legado host:port@user@pass 两种写法都带上认证', () async {
      final ctx = await ShuyuanSourceContext.forSource('socks-auth');
      final standard = await ShuyuanSourceContext.run(ctx,
          () => fetch('socks5://u:p@127.0.0.1:${socks5auth.port}'));
      expect(standard, contains('plain-ok'));
      final legadoForm = await ShuyuanSourceContext.run(ctx,
          () => fetch('socks5://127.0.0.1:${socks5auth.port}@u@p'));
      expect(legadoForm, contains('plain-ok'));
      expect(_plainHits, 2);
    });

    test('socks4:// 的 IP 目标按 SOCKS4（非 4a）处理', () async {
      final ctx = await ShuyuanSourceContext.forSource('socks-v4');
      final body = await ShuyuanSourceContext.run(
          ctx, () => fetch('socks4://127.0.0.1:${socks4.port}'));
      expect(body, contains('plain-ok'));
      expect(socks4.connects, ['ip 127.0.0.1:${_plain.port}']);
    });
  });
}
