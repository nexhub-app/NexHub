// NetworkClientBuilder 测试：三代理模式与自定义连接档案均能构建
// HttpClient 而不抛异常；SOCKS 代理决策经连接工厂拨号的端到端行为。
//
// 说明：`HttpClient.findProxy` / `connectionFactory` 均为 setter-only，
// 无法读回断言其值，故以「构建成功且可关闭」为可验证行为。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexhub/core/network/model/effective_network_profile.dart';
import 'package:nexhub/core/network/model/network_config.dart';
import 'package:nexhub/core/network/model/source_network_config.dart';
import 'package:nexhub/core/network/network_config_service.dart';
import 'package:nexhub/core/network/runtime/network_client_builder.dart';
import 'package:nexhub/core/scraper/http_fetcher.dart';

import 'support/socks_test_server.dart';

EffectiveNetworkProfile _profile({SourceNetworkConfig? override}) =>
    EffectiveNetworkProfile.fromConfig(NetworkConfig.defaults,
        override: override);

const Duration _wait = Duration(seconds: 10);

/// 全局 / 源级档案里手动配一台 SOCKS5 代理。
EffectiveNetworkProfile _socks(SocksTestServer proxy, {String username = ''}) =>
    EffectiveNetworkProfile.fromConfig(NetworkConfig(
      proxy: ProxyConfig(
        mode: ProxyMode.manual,
        protocol: ProxyProtocol.socks5,
        host: '127.0.0.1',
        port: proxy.port,
        username: username,
      ),
    ));

/// 手动 HTTP 代理档案；[hosts] 非空时档案需要自定义连接（连接工厂会被装上）。
EffectiveNetworkProfile _httpProxy(int port, {HostsEntry? hosts}) =>
    EffectiveNetworkProfile.fromConfig(NetworkConfig(
      proxy: ProxyConfig(
        mode: ProxyMode.manual,
        protocol: ProxyProtocol.http,
        host: '127.0.0.1',
        port: port,
      ),
      hosts: hosts == null ? const <HostsEntry>[] : <HostsEntry>[hosts],
    ));

Future<String> _get(HttpClient client, String url) async {
  final request = await client.getUrl(Uri.parse(url)).timeout(_wait);
  final response = await request.close().timeout(_wait);
  return response.transform(utf8.decoder).join().timeout(_wait);
}

void main() {
  // HttpFetcher 单例构造会触达 SharedPreferences 平台通道。
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  group('NetworkClientBuilder.buildHttpClient 代理模式', () {
    test('direct 模式构建成功', () {
      final client = NetworkClientBuilder.buildHttpClient(
        _profile(
          override: const SourceNetworkConfig(
            proxy: ProxyConfig(mode: ProxyMode.direct),
          ),
        ),
      );
      expect(client, isA<HttpClient>());
      client.close(force: true);
    });

    test('system 模式构建成功', () {
      final client = NetworkClientBuilder.buildHttpClient(
        _profile(
          override: const SourceNetworkConfig(
            proxy: ProxyConfig(mode: ProxyMode.system),
          ),
        ),
      );
      expect(client, isA<HttpClient>());
      client.close(force: true);
    });

    test('manual http + 用户名 注入凭据构建成功', () {
      final client = NetworkClientBuilder.buildHttpClient(
        _profile(
          override: const SourceNetworkConfig(
            proxy: ProxyConfig(
              mode: ProxyMode.manual,
              protocol: ProxyProtocol.http,
              host: '127.0.0.1',
              port: 8080,
              username: 'user',
            ),
          ),
        ),
        proxyPassword: 'secret',
      );
      expect(client, isA<HttpClient>());
      client.close(force: true);
    });

    test('manual socks5 构建成功', () {
      final client = NetworkClientBuilder.buildHttpClient(
        _profile(
          override: const SourceNetworkConfig(
            proxy: ProxyConfig(
              mode: ProxyMode.manual,
              protocol: ProxyProtocol.socks5,
              host: '127.0.0.1',
              port: 1080,
            ),
          ),
        ),
      );
      expect(client, isA<HttpClient>());
      client.close(force: true);
    });

    test('manual 缺 host/port 回退直连仍构建成功', () {
      final client = NetworkClientBuilder.buildHttpClient(
        _profile(
          override: const SourceNetworkConfig(
            proxy: ProxyConfig(mode: ProxyMode.manual, host: '', port: 0),
          ),
        ),
      );
      expect(client, isA<HttpClient>());
      client.close(force: true);
    });
  });

  group('needsCustomConnection 档案安装 connectionFactory', () {
    test('DoH 档案（需自定义连接）构建成功', () {
      final profile = _profile(
        override: const SourceNetworkConfig(
          dns: DnsConfig(mode: DnsMode.doh, dohUrl: 'https://x/dns-query'),
        ),
      );
      expect(profile.needsCustomConnection, isTrue);
      final client = NetworkClientBuilder.buildHttpClient(profile);
      expect(client, isA<HttpClient>());
      client.close(force: true);
    });

    test('默认档案（无需自定义连接）构建成功', () {
      final profile = _profile();
      expect(profile.needsCustomConnection, isFalse);
      final client = NetworkClientBuilder.buildHttpClient(profile);
      expect(client, isA<HttpClient>());
      client.close(force: true);
    });
  });

  group('HttpOverrides 递归回归', () {
    // 回归：安装一个「委托回 buildHttpClient」的全局覆盖（模拟
    // NexHubHttpOverrides + main.dart 的生产环境）。若 buildHttpClient 内部用
    // 公开 HttpClient() 工厂，会无限递归 StackOverflow，导致全应用请求失败。
    test('全局覆盖委托 buildHttpClient 时构建不递归（不抛 StackOverflow）', () {
      final previous = HttpOverrides.current;
      HttpOverrides.global = _DelegatingOverrides();
      try {
        // 公开工厂：经全局覆盖 → buildHttpClient → 裸客户端，不得递归。
        final viaFactory = HttpClient();
        expect(viaFactory, isA<HttpClient>());
        viaFactory.close(force: true);
        // 直接调用：即便处于活动覆盖下也应安全。
        final direct = NetworkClientBuilder.buildHttpClient(_profile());
        expect(direct, isA<HttpClient>());
        direct.close(force: true);
      } finally {
        HttpOverrides.global = previous;
      }
    });
  });

  group('resolveProfileProxy 代理决策（纯函数）', () {
    final uri = Uri.parse('https://example.com/path');

    test('direct 恒为 DIRECT', () {
      final resolve = NetworkClientBuilder.resolveProfileProxy(
        const ProxyConfig(mode: ProxyMode.direct),
      );
      expect(resolve(uri), 'DIRECT');
    });

    test('manual http 输出 PROXY host:port', () {
      final resolve = NetworkClientBuilder.resolveProfileProxy(
        const ProxyConfig(
          mode: ProxyMode.manual,
          protocol: ProxyProtocol.http,
          host: '127.0.0.1',
          port: 8080,
        ),
      );
      expect(resolve(uri), 'PROXY 127.0.0.1:8080');
    });

    test('manual socks5 的决策是内部记法 SOCKS host:port（交给 SDK 前改写为 DIRECT）', () {
      final resolve = NetworkClientBuilder.resolveProfileProxy(
        const ProxyConfig(
          mode: ProxyMode.manual,
          protocol: ProxyProtocol.socks5,
          host: '127.0.0.1',
          port: 1080,
        ),
      );
      expect(resolve(uri), 'SOCKS 127.0.0.1:1080');
    });

    test('manual 缺 host/port 回退 DIRECT', () {
      final resolve = NetworkClientBuilder.resolveProfileProxy(
        const ProxyConfig(mode: ProxyMode.manual, host: '', port: 0),
      );
      expect(resolve(uri), 'DIRECT');
    });

    test('system 输出非空代理指令', () {
      final resolve = NetworkClientBuilder.resolveProfileProxy(
        const ProxyConfig(mode: ProxyMode.system),
      );
      expect(resolve(uri), isA<String>());
    });
  });

  group('composeProxyResolver 覆盖策略组合', () {
    const manualProxy = ProxyConfig(
      mode: ProxyMode.manual,
      protocol: ProxyProtocol.http,
      host: '127.0.0.1',
      port: 8080,
    );
    final bangumi = Uri.parse('https://api.bgm.tv/v0/subjects/1');
    final other = Uri.parse('https://example.com/x');

    test('覆盖策略命中的域名被接管', () {
      final composed = NetworkClientBuilder.composeProxyResolver(
        manualProxy,
        override: (uri) =>
            uri.host.endsWith('bgm.tv') ? 'PROXY localhost:9999' : null,
      );
      expect(composed(bangumi), 'PROXY localhost:9999');
    });

    test('未被覆盖策略接管的域名仍走用户代理（严防代理被吞）', () {
      final composed = NetworkClientBuilder.composeProxyResolver(
        manualProxy,
        override: (uri) =>
            uri.host.endsWith('bgm.tv') ? 'PROXY localhost:9999' : null,
      );
      expect(composed(other), 'PROXY 127.0.0.1:8080');
    });

    test('无覆盖策略时纯走档案决策', () {
      final composed =
          NetworkClientBuilder.composeProxyResolver(manualProxy);
      expect(composed(bangumi), 'PROXY 127.0.0.1:8080');
      expect(composed(other), 'PROXY 127.0.0.1:8080');
    });

    test('覆盖策略对 direct 档案同样只在命中时接管', () {
      final composed = NetworkClientBuilder.composeProxyResolver(
        const ProxyConfig(mode: ProxyMode.direct),
        override: (uri) =>
            uri.host.endsWith('bgm.tv') ? 'PROXY localhost:9999' : null,
      );
      expect(composed(bangumi), 'PROXY localhost:9999');
      expect(composed(other), 'DIRECT');
    });
  });

  group('SOCKS 代理决策记法', () {
    test('SOCKS / SOCKS5 / SOCKS4 写法解析出代理目标', () {
      final v5 = parseSocksDecision('SOCKS 127.0.0.1:1080')!;
      expect((v5.host, v5.port, v5.socks4), ('127.0.0.1', 1080, false));
      final v6 = parseSocksDecision('SOCKS5 [::1]:1080')!;
      expect((v6.host, v6.port, v6.socks4), ('::1', 1080, false));
      final v4 = parseSocksDecision('SOCKS4 proxy.local:1080')!;
      expect((v4.host, v4.port, v4.socks4), ('proxy.local', 1080, true));
    });

    test('非 SOCKS 决策与无法解析的目标返回 null', () {
      const decisions = <String>[
        'DIRECT',
        'PROXY 127.0.0.1:8080',
        '',
        'SOCKS',
        'SOCKS host',
        'SOCKS h:0',
        'SOCKS h:99999',
        'SOCKS h:abc',
        'SOCKSIFY h:1',
      ];
      for (final decision in decisions) {
        expect(parseSocksDecision(decision), isNull, reason: decision);
      }
    });
  });

  group('全局档案 SOCKS5：决策经连接工厂拨号', () {
    late HttpServer plain;
    late HttpServer tls;
    late String plainOrigin;
    var plainHits = 0;
    late int tlsPort;
    late SocksTestServer socks5;
    late SocksTestServer socks5auth;
    late SocksTestServer socks5reject;
    late ConnectProxyTestServer httpProxy;

    setUpAll(() async {
      plain = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      plainOrigin = 'http://${plain.address.address}:${plain.port}';
      plain.listen((request) {
        plainHits++;
        request.response
          ..headers.contentType = ContentType.text
          ..write('PLAIN-OK');
        request.response.close();
      });
      tls = await startTlsTestServer((request) {
        request.response
          ..headers.contentType = ContentType.text
          ..write('TLS-OK');
        request.response.close();
      });
      tlsPort = tls.port;
    });

    tearDownAll(() {
      plain.close(force: true);
      tls.close(force: true);
    });

    setUp(() async {
      // flutter_test 的绑定会把 HttpOverrides 换成「一律 400」的桩：本地真实
      // 服务需要裸 client。
      HttpOverrides.global = null;
      NetworkClientBuilder.proxyOverrideResolver = null;
      plainHits = 0;
      final resolve = <String, String>{tlsProbeHost: '127.0.0.1'};
      socks5 = await SocksTestServer.start(resolve: resolve);
      socks5auth = await SocksTestServer.start(
          username: 'u', password: 'p', resolve: resolve);
      socks5reject = await SocksTestServer.start(reject: true);
      httpProxy = await ConnectProxyTestServer.start(
          resolve: <String, String>{tlsProbeHost: '127.0.0.1'});
    });

    tearDown(() async {
      NetworkClientBuilder.proxyOverrideResolver = null;
      await socks5.close();
      await socks5auth.close();
      await socks5reject.close();
      await httpProxy.close();
    });

    HttpClient build(EffectiveNetworkProfile profile, {String? proxyPassword}) {
      final client = NetworkClientBuilder.buildHttpClient(profile,
          proxyPassword: proxyPassword)
        ..connectionTimeout = _wait;
      addTearDown(() => client.close(force: true));
      return client;
    }

    test('http：请求经 SOCKS5 到达目标', () async {
      final client = build(_socks(socks5));
      expect(await _get(client, '$plainOrigin/a'), 'PLAIN-OK');
      expect(plainHits, 1);
      expect(socks5.connects, ['ip 127.0.0.1:${plain.port}']);
    });

    test('https：握手后起 TLS，目标域名交给代理解析', () async {
      final client = build(_socks(socks5));
      expect(await _get(client, 'https://$tlsProbeHost:$tlsPort/'), 'TLS-OK');
      expect(socks5.connects, ['domain $tlsProbeHost:$tlsPort']);
    });

    test('账号密码取自档案与安全存储里的密码；密码错误如实失败', () async {
      final ok =
          build(_socks(socks5auth, username: 'u'), proxyPassword: 'p');
      expect(await _get(ok, '$plainOrigin/auth'), 'PLAIN-OK');

      final bad =
          build(_socks(socks5auth, username: 'u'), proxyPassword: 'wrong');
      await expectLater(
        _get(bad, '$plainOrigin/auth'),
        throwsA(isA<SocketException>()
            .having((e) => e.message, 'message', contains('账号或密码错误'))),
      );
      expect(plainHits, 1);
    });

    test('源级「网络覆盖」里的 SOCKS5 同样生效（全局保持默认）', () async {
      final client = build(_profile(
        override: SourceNetworkConfig(
          proxy: ProxyConfig(
            mode: ProxyMode.manual,
            protocol: ProxyProtocol.socks5,
            host: '127.0.0.1',
            port: socks5.port,
          ),
        ),
      ));
      expect(await _get(client, '$plainOrigin/source'), 'PLAIN-OK');
      expect(socks5.connects, hasLength(1));
    });

    test('代理连不上目标：请求失败，不回落直连', () async {
      final client = build(_socks(socks5reject));
      await expectLater(
        _get(client, '$plainOrigin/rejected'),
        throwsA(isA<SocketException>()
            .having((e) => e.message, 'message', contains('拒绝连接'))),
      );
      expect(plainHits, 0);
    });

    test('强制直连改写决策后不再经代理（连接工厂已装上的客户端）', () async {
      final client = build(_socks(socks5));
      // 先经代理发一次：SOCKS 连接工厂此时才装上。
      expect(await _get(client, '$plainOrigin/via-socks'), 'PLAIN-OK');
      final connects = socks5.connects.length;

      NetworkClientBuilder.overrideProxyDecision(client, (_) => 'DIRECT');
      // 换一个 host:port 迫使新建连接；https 直连由工厂自己完成 TLS。
      expect(await _get(client, 'https://127.0.0.1:$tlsPort/direct'), 'TLS-OK');
      expect(socks5.connects.length, connects);
    });

    test('静态代理改写决策后由 HttpClient 自己做 CONNECT 隧道', () async {
      final client = build(_socks(socks5));
      expect(await _get(client, '$plainOrigin/via-socks'), 'PLAIN-OK');

      NetworkClientBuilder.overrideProxyDecision(
          client, (_) => 'PROXY 127.0.0.1:${httpProxy.port}');
      expect(await _get(client, 'https://$tlsProbeHost:$tlsPort/static'),
          'TLS-OK');
      expect(httpProxy.connects, ['$tlsProbeHost:$tlsPort']);
      expect(socks5.connects, hasLength(1));
    });

    test('覆盖策略给出的 SOCKS 决策同样经代理（默认档案，工厂惰性装上）', () async {
      NetworkClientBuilder.proxyOverrideResolver =
          (_) => 'SOCKS 127.0.0.1:${socks5.port}';
      final client = build(_profile());
      expect(_profile().needsCustomConnection, isFalse);
      expect(await _get(client, '$plainOrigin/override'), 'PLAIN-OK');
      expect(socks5.connects, ['ip 127.0.0.1:${plain.port}']);
    });

    test('档案里的账号密码只发给它自己配置的那台代理', () async {
      // 档案配的是另一台代理；覆盖策略指向的要求认证的代理拿不到凭据。
      NetworkClientBuilder.proxyOverrideResolver =
          (_) => 'SOCKS 127.0.0.1:${socks5auth.port}';
      final client =
          build(_socks(socks5, username: 'u'), proxyPassword: 'p');
      await expectLater(
        _get(client, '$plainOrigin/no-creds'),
        throwsA(isA<SocketException>()
            .having((e) => e.message, 'message', contains('可能要求账号密码'))),
      );
      expect(plainHits, 0);
    });

    test('HTTP 代理档案的路径不变：装不装连接工厂都由 CONNECT 隧道通过', () async {
      final plainProfile = _httpProxy(httpProxy.port);
      final pinnedProfile = _httpProxy(
        httpProxy.port,
        hosts: const HostsEntry(ip: '127.0.0.1', host: 'pinned.test'),
      );
      expect(plainProfile.needsCustomConnection, isFalse);
      expect(pinnedProfile.needsCustomConnection, isTrue);
      for (final profile in <EffectiveNetworkProfile>[plainProfile, pinnedProfile]) {
        final client = build(profile);
        expect(
            await _get(client, 'https://$tlsProbeHost:$tlsPort/http-proxy'),
            'TLS-OK');
      }
      expect(httpProxy.connects, hasLength(2));
    });

    test('HttpFetcher：源级档案的请求经 SOCKS5', () async {
      final body = await HttpFetcher.instance
          .getHtml('$plainOrigin/source-profile',
              stealth: false, net: _socks(socks5))
          .timeout(_wait);
      expect(body, 'PLAIN-OK');
      expect(socks5.connects, isNotEmpty);
    });

    test('HttpFetcher：全局选 SOCKS5 后请求经代理，强制直连后不经代理',
        () async {
      final service = NetworkConfigService.instance;
      await service.update(NetworkConfig(
        proxy: ProxyConfig(
          mode: ProxyMode.manual,
          protocol: ProxyProtocol.socks5,
          host: '127.0.0.1',
          port: socks5.port,
        ),
      ));
      try {
        expect(
            await HttpFetcher.instance
                .getHtml('$plainOrigin/global-socks', stealth: false)
                .timeout(_wait),
            'PLAIN-OK');
        final connects = socks5.connects.length;
        expect(connects, greaterThan(0));

        HttpFetcher.setForceDirect(true);
        expect(
            await HttpFetcher.instance
                .getHtml('$plainOrigin/forced-direct', stealth: false)
                .timeout(_wait),
            'PLAIN-OK');
        expect(socks5.connects.length, connects);
      } finally {
        HttpFetcher.setForceDirect(false);
        await service.resetToDefaults();
      }
    });
  });
}

/// 测试用覆盖：像 NexHubHttpOverrides 一样把 createHttpClient 委托回
/// [NetworkClientBuilder.buildHttpClient]，用于验证不会自引用递归。
class _DelegatingOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return NetworkClientBuilder.buildHttpClient(
      _profile(),
      ctx: context,
    );
  }
}
