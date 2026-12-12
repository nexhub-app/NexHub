/// 测试用本地代理服务：SOCKS4 / SOCKS5 与 HTTP CONNECT，供网络层与书源的
/// 代理拨号测试共用。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 自签测试证书的 CN（`test/fixtures/sni_probe_cert.pem`）。
const String tlsProbeHost = 'probe.test';

/// 本地 SOCKS4 / SOCKS5 测试服务：记录 CONNECT 目标，域名目标按 [resolve]
/// 映射后再转发（模拟代理端解析），[reject] 为 true 时回「目标端口拒绝连接」。
class SocksTestServer {
  SocksTestServer._(
    this._server, {
    required this.socks4,
    required this.username,
    required this.password,
    required this.resolve,
    required this.reject,
    required this.silent,
  });

  final ServerSocket _server;
  final bool socks4;
  final String? username;
  final String? password;
  final Map<String, String> resolve;
  final bool reject;

  /// true：接受连接后不应答，用于验证连接超时与半开连接的释放。
  final bool silent;

  /// 每次 CONNECT 记一笔：`形态 host:port`。
  final List<String> connects = <String>[];

  int get port => _server.port;

  static Future<SocksTestServer> start({
    bool socks4 = false,
    String? username,
    String? password,
    Map<String, String> resolve = const <String, String>{},
    bool reject = false,
    bool silent = false,
  }) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final s = SocksTestServer._(
      server,
      socks4: socks4,
      username: username,
      password: password,
      resolve: resolve,
      reject: reject,
      silent: silent,
    );
    server.listen(s._handle, onError: (Object _) {});
    return s;
  }

  Future<void> close() => _server.close();

  Future<void> _handle(Socket client) async {
    Socket? upstream;
    try {
      if (silent) {
        // 收下连接但永不应答：模拟代理失联。
        client.listen((_) {});
        return;
      }
      final r = ExactReader(client);
      final target =
          socks4 ? await _socks4Target(r) : await _socks5Target(client, r);
      if (target == null) return;
      if (reject) {
        client.add(<int>[
          0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0,
        ]);
        await client.flush();
        client.destroy();
        return;
      }
      upstream =
          await Socket.connect(resolve[target.$1] ?? target.$1, target.$2);
      client.add(socks4
          ? <int>[0x00, 0x5a, 0, 0, 0, 0, 0, 0]
          : <int>[0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0]);
      r.handoff(upstream);
      upstream.listen(client.add,
          onError: (Object _) {}, onDone: () => client.close());
    } on Object {
      client.destroy();
      upstream?.destroy();
    }
  }

  /// SOCKS5：协商 → （可选）账号密码 → CONNECT。返回目标，握手被拒时 null。
  Future<(String, int)?> _socks5Target(Socket client, ExactReader r) async {
    final greeting = (await r.read(2))!;
    final methods = (await r.read(greeting[1]))!;
    final needAuth = username != null;
    if (needAuth && !methods.contains(0x02)) {
      client.add(<int>[0x05, 0xff]);
      return null;
    }
    client.add(<int>[0x05, needAuth ? 0x02 : 0x00]);
    if (needAuth) {
      await r.read(1);
      final userLength = (await r.read(1))![0];
      final user = utf8.decode((await r.read(userLength))!);
      final passLength = (await r.read(1))![0];
      final pass = utf8.decode((await r.read(passLength))!);
      final ok = user == username && pass == password;
      client.add(<int>[0x01, ok ? 0x00 : 0x01]);
      if (!ok) return null;
    }
    final head = (await r.read(4))!;
    String host;
    if (head[3] == 0x01) {
      host = (await r.read(4))!.join('.');
    } else if (head[3] == 0x03) {
      final length = (await r.read(1))![0];
      host = utf8.decode((await r.read(length))!);
    } else {
      await r.read(16);
      host = 'v6';
    }
    final p = (await r.read(2))!;
    final target = (host, (p[0] << 8) | p[1]);
    connects.add('${head[3] == 0x03 ? 'domain' : 'ip'} ${target.$1}:${target.$2}');
    return target;
  }

  /// SOCKS4 / 4a。返回目标，握手被拒时 null。
  Future<(String, int)?> _socks4Target(ExactReader r) async {
    await r.read(2);
    final p = (await r.read(2))!;
    final ip = (await r.read(4))!;
    while ((await r.read(1))![0] != 0) {}
    String host;
    final is4a = ip[0] == 0 && ip[1] == 0 && ip[2] == 0 && ip[3] != 0;
    if (is4a) {
      final name = BytesBuilder();
      while (true) {
        final b = (await r.read(1))![0];
        if (b == 0) break;
        name.addByte(b);
      }
      host = utf8.decode(name.takeBytes());
    } else {
      host = ip.join('.');
    }
    final target = (host, (p[0] << 8) | p[1]);
    connects.add('${is4a ? '4a-domain' : 'ip'} ${target.$1}:${target.$2}');
    return target;
  }
}

/// 本地 HTTP CONNECT 测试代理：只处理 CONNECT 隧道并记录目标，域名目标按
/// [resolve] 映射后再转发。用于回归「HTTP 代理仍由 HttpClient 自己做
/// CONNECT + TLS」这条不变得的路径。
class ConnectProxyTestServer {
  ConnectProxyTestServer._(this._server, this._resolve);

  final ServerSocket _server;
  final Map<String, String> _resolve;

  /// 每条隧道记一笔：`host:port`。
  final List<String> connects = <String>[];

  int get port => _server.port;

  static Future<ConnectProxyTestServer> start(
      {Map<String, String> resolve = const <String, String>{}}) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = ConnectProxyTestServer._(server, resolve);
    server.listen(proxy._handle, onError: (Object _) {});
    return proxy;
  }

  Future<void> close() => _server.close();

  Future<void> _handle(Socket client) async {
    Socket? upstream;
    try {
      final r = ExactReader(client);
      final head = await r.readHead();
      if (head == null) return;
      final target = latin1.decode(head).split(' ')[1];
      connects.add(target);
      final colon = target.lastIndexOf(':');
      final host = target.substring(0, colon);
      upstream = await Socket.connect(
          _resolve[host] ?? host, int.parse(target.substring(colon + 1)));
      client.add(latin1.encode('HTTP/1.1 200 Connection established\r\n\r\n'));
      r.handoff(upstream);
      upstream.listen(client.add,
          onError: (Object _) {}, onDone: () => client.close());
    } on Object {
      client.destroy();
      upstream?.destroy();
    }
  }
}

/// 本地 TLS 服务器（自签证书 CN=[tlsProbeHost]），请求交给 [respond]。
Future<HttpServer> startTlsTestServer(
  FutureOr<void> Function(HttpRequest request) respond,
) async {
  final server = await HttpServer.bindSecure(
    InternetAddress.loopbackIPv4,
    0,
    SecurityContext()
      ..useCertificateChainBytes(
          File('test/fixtures/sni_probe_cert.pem').readAsBytesSync())
      ..usePrivateKeyBytes(
          File('test/fixtures/sni_probe_key.pem').readAsBytesSync()),
  );
  server.listen((request) async {
    try {
      await respond(request);
    } on Object {
      // 测试服务端出错不影响被测客户端的断言。
    }
  });
  return server;
}

/// 精确读取 n 字节；握手后把后续数据转给目标（读流不能取消后重听）。
class ExactReader {
  ExactReader(Socket socket) {
    socket.listen(
      _onData,
      onError: (Object _) {
        _closed = true;
        _target?.destroy();
        _wake();
      },
      onDone: () {
        _closed = true;
        _target?.close();
        _wake();
      },
    );
  }

  final BytesBuilder _buffer = BytesBuilder(copy: false);
  final List<Completer<void>> _waiters = <Completer<void>>[];
  Socket? _target;
  bool _closed = false;

  /// 握手后调用：此后到达的数据原样转给 [target]。
  void handoff(Socket target) {
    _target = target;
    final buffered = _buffer.takeBytes();
    if (buffered.isNotEmpty) target.add(buffered);
    if (_closed) target.close();
  }

  Future<Uint8List?> read(int length) async {
    while (_buffer.length < length) {
      if (_closed) return null;
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future;
      if (_closed) return null;
    }
    final all = _buffer.takeBytes();
    final head = Uint8List.sublistView(all, 0, length);
    if (all.length > length) _buffer.add(Uint8List.sublistView(all, length));
    return head;
  }

  /// 读到请求头结束（空行之前的部分）；连接先关闭时返回 null。
  Future<Uint8List?> readHead() async {
    var end = _indexOfHeadEnd();
    while (end == null) {
      if (_closed) return null;
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future;
      end = _indexOfHeadEnd();
    }
    final all = _buffer.takeBytes();
    final head = Uint8List.sublistView(all, 0, end);
    if (all.length > end + 4) {
      _buffer.add(Uint8List.sublistView(all, end + 4));
    }
    return head;
  }

  int? _indexOfHeadEnd() {
    final data = _buffer.toBytes();
    for (var i = 0; i <= data.length - 4; i++) {
      if (data[i] == 13 &&
          data[i + 1] == 10 &&
          data[i + 2] == 13 &&
          data[i + 3] == 10) {
        return i;
      }
    }
    return null;
  }

  void _onData(Uint8List data) {
    final target = _target;
    if (target != null) {
      target.add(data);
      return;
    }
    _buffer.add(data);
    _wake();
  }

  void _wake() {
    while (_waiters.isNotEmpty) {
      _waiters.removeAt(0).complete();
    }
  }
}
