/// SOCKS 代理拨号：让 `dart:io` 的 [HttpClient] 经 SOCKS4/4a/5 代理建连。
///
/// `HttpClient.findProxy` 只认 `PROXY` / `DIRECT`（`SOCKS`、`SOCKS5` 等写法都会
/// 被 SDK 判为非法配置直接抛错）；SOCKS 只能走 `HttpClient.connectionFactory`：
/// 对 SDK 报 `DIRECT`，由工厂自己握手。两个 SDK 约束决定了这里的结构：
///
/// - **https**：握手后在同一个 socket 上直接起 TLS。`SecureSocket.secure`
///   会接管 socket 上已有的读订阅（SDK 自己的 CONNECT 隧道是同一做法）。
/// - **http**：socket 的读流只能被监听一次，握手读过之后不能再交给
///   HttpClient 重读（取消订阅会关闭接收方向且不可重听），所以经一次本机
///   回环中转把字节原样搬过去。
///
/// 握手期间的 socket 与中转资源都登记在 [_Dial] 上：`HttpClient` 的连接
/// 超时到点后调用 `ConnectionTask.cancel`，由它统一销毁，不留半开连接。
///
/// 使用方：全局网络档案的 SOCKS 决策（[NetworkClientBuilder]）与书源声明的
/// `socks5://` 代理。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// SOCKS 代理端点（`(socks4|socks5)://host:port`）。
class SocksProxy {
  const SocksProxy({
    required this.host,
    required this.port,
    this.username = '',
    this.password = '',
    this.socks4 = false,
  });

  final String host;
  final int port;

  /// SOCKS5 的 RFC 1929 账号密码；SOCKS4 没有密码认证，[username] 作为
  /// USERID 发送（与 JDK 的 SOCKS4 实现一致），[password] 不参与。
  final String username;
  final String password;

  /// true 走 SOCKS4（目标为域名时按 SOCKS4a 发送），false 走 SOCKS5。
  final bool socks4;
}

/// 拨到代理的 TCP 连接，形态与 `HttpClient.connectionFactory` 一致（可取消）。
typedef SocksTcpDialer = Future<ConnectionTask<Socket>> Function();

/// 握手后在隧道上起 TLS，返回加密 socket。
typedef SocksTlsHandshake = Future<Socket> Function(Socket tunnel);

/// 经 [proxy] 建一条到 [target] 的连接，交给 [HttpClient] 当作直连目标的
/// socket 使用（只取 [target] 的主机与端口）。
///
/// - [tcp]：拨到代理的连接，默认 `Socket.startConnect`；有 DNS / Hosts 定向的
///   调用方传自己的实现。
/// - [tls]：https 用，在握手后的隧道上起 TLS；不传则目标按明文 http 交付
///   （本机回环中转）。
///
/// 返回 [ConnectionTask]：连接超时时 SDK 调 `cancel`，握手与中转资源随之销毁。
Future<ConnectionTask<Socket>> socksConnect(
  SocksProxy proxy,
  Uri target, {
  SocksTcpDialer? tcp,
  SocksTlsHandshake? tls,
}) =>
    _Dial(proxy, target, tcp: tcp, tls: tls).start();

/// 给 [client] 装上经 [proxy] 建连的连接工厂（整个客户端固定走一个代理）。
///
/// [client.findProxy] 一并置为 `DIRECT`：此时 connectionFactory 收到的是
/// 目标主机而非代理主机，https 的 TLS 由本工厂完成，HttpClient 不会再补做。
/// [onBadCertificate] 即 TLS 握手的证书放行回调（`SecureSocket.secure`），
/// 不传则按系统信任链校验。
void bindSocksProxy(
  HttpClient client,
  SocksProxy proxy, {
  bool Function(X509Certificate certificate)? onBadCertificate,
}) {
  client.findProxy = (_) => 'DIRECT';
  client.connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) =>
      socksConnect(
        proxy,
        uri,
        tls: uri.scheme == 'https'
            ? (tunnel) => SecureSocket.secure(
                  tunnel,
                  host: uri.host,
                  onBadCertificate: onBadCertificate,
                )
            : null,
      );
}

const SocketException _cancelledError = SocketException('SOCKS 建连已取消');

/// 一次目标建连：拨代理 → 握手 → 交给 HttpClient。
class _Dial {
  _Dial(this._proxy, this._target, {SocksTcpDialer? tcp, SocksTlsHandshake? tls})
      : _tcp = tcp,
        _tls = tls;

  final SocksProxy _proxy;
  final Uri _target;
  final SocksTcpDialer? _tcp;
  final SocksTlsHandshake? _tls;

  /// 已交给 HttpClient 的那一端：取消时销毁它即可断开整条链。
  Socket? _socket;

  /// 尚未完成的拨代理任务：取消时要一并撤掉，不留半开连接。
  ConnectionTask<Socket>? _pending;
  ServerSocket? _relayServer;
  Socket? _relayPeer;
  Completer<Socket>? _peerReady;
  bool _cancelled = false;

  Future<ConnectionTask<Socket>> start() {
    final socket = _run();
    return Future.value(ConnectionTask.fromSocket(socket, _cancel));
  }

  /// `HttpClient.connectionTimeout` 到点后由 SDK 调用。此时 `_run` 可能停在
  /// 任一 await 上，除销毁资源外还要让它在恢复后立即收手。
  void _cancel() {
    _cancelled = true;
    _pending?.cancel();
    _pending = null;
    final peerReady = _peerReady;
    if (peerReady != null && !peerReady.isCompleted) {
      peerReady.completeError(_cancelledError);
    }
    _relayServer?.close();
    _relayServer = null;
    _relayPeer?.destroy();
    _relayPeer = null;
    _socket?.destroy();
  }

  Future<Socket> _run() async {
    final task = await (_tcp ?? _startConnect)();
    _pending = task;
    final tunnel = await task.socket;
    _pending = null;
    _socket = tunnel;
    if (_cancelled) {
      tunnel.destroy();
      throw _cancelledError;
    }
    tunnel.setOption(SocketOption.tcpNoDelay, true);
    final reader = _ExactReader(tunnel);
    try {
      if (_proxy.socks4) {
        await _socks4Handshake(tunnel, reader);
      } else {
        await _socks5Handshake(tunnel, reader);
      }
    } on Object {
      tunnel.destroy();
      rethrow;
    }
    if (_cancelled) throw _cancelledError;

    final tls = _tls;
    if (tls != null) {
      final Socket secure;
      try {
        secure = await tls(tunnel);
      } on Object {
        tunnel.destroy();
        rethrow;
      }
      _socket = secure;
      if (_cancelled) {
        secure.destroy();
        throw _cancelledError;
      }
      return secure;
    }

    // http：本机回环中转，见 library 注释。
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    if (_cancelled) {
      await server.close();
      tunnel.destroy();
      throw _cancelledError;
    }
    _relayServer = server;
    final peerReady = _peerReady = Completer<Socket>();
    final accept = server.listen(peerReady.complete,
        onError: peerReady.completeError, cancelOnError: true);
    try {
      final client = await Socket.connect(server.address, server.port);
      _socket = client;
      final peer = await peerReady.future;
      _relayPeer = peer;
      if (_cancelled) throw _cancelledError;
      reader.handoff(peer);
      peer.listen(
        (data) => tunnel.add(data),
        onError: (Object _) => tunnel.destroy(),
        onDone: () => tunnel.close(),
      );
      return client;
    } on Object {
      tunnel.destroy();
      rethrow;
    } finally {
      _relayServer = null;
      _peerReady = null;
      await accept.cancel();
      await server.close();
    }
  }

  Future<ConnectionTask<Socket>> _startConnect() =>
      Socket.startConnect(_proxy.host, _proxy.port);

  int get _targetPort => _target.port != 0
      ? _target.port
      : (_target.scheme == 'https' ? 443 : 80);

  Future<void> _socks5Handshake(Socket socket, _ExactReader reader) async {
    const closed = SocketException('SOCKS5 代理在握手阶段断开连接');
    final user = _proxy.username;
    final hasAuth = user.isNotEmpty || _proxy.password.isNotEmpty;
    socket.add(<int>[0x05, hasAuth ? 2 : 1, 0x00, if (hasAuth) 0x02]);
    final method = await reader.read(2);
    if (method == null) throw closed;
    if (method[0] != 0x05) {
      throw SocketException('SOCKS5 代理应答的协议版本异常：${method[0]}');
    }
    switch (method[1]) {
      case 0x00:
        break;
      case 0x02:
        if (user.isEmpty) {
          throw const SocketException('SOCKS5 代理要求账号密码，但代理串未提供用户名');
        }
        final name = utf8.encode(user);
        final pass = utf8.encode(_proxy.password);
        if (name.length > 255 || pass.length > 255) {
          throw const SocketException('SOCKS5 代理的账号或密码过长');
        }
        socket.add(<int>[0x01, name.length, ...name, pass.length, ...pass]);
        final auth = await reader.read(2);
        if (auth == null) throw closed;
        if (auth[1] != 0x00) {
          throw const SocketException('SOCKS5 代理账号或密码错误');
        }
      case 0xff:
        throw const SocketException('SOCKS5 代理不接受本实现提供的认证方式（代理可能要求账号密码）');
      default:
        throw SocketException('SOCKS5 代理返回了未提议的认证方式：${method[1]}');
    }

    final request = BytesBuilder(copy: false)
      ..add(const <int>[0x05, 0x01, 0x00]);
    final ip = InternetAddress.tryParse(_target.host);
    if (ip == null) {
      // 域名原样交给代理解析（远端 DNS）：本机解析不到的站点也能经代理访问。
      final name = utf8.encode(_target.host);
      if (name.isEmpty || name.length > 255) {
        throw const SocketException('SOCKS5 代理的目标域名非法');
      }
      request.add(<int>[0x03, name.length, ...name]);
    } else {
      request.add(<int>[
        ip.type == InternetAddressType.IPv6 ? 0x04 : 0x01,
        ...ip.rawAddress,
      ]);
    }
    request.add(<int>[(_targetPort >> 8) & 0xff, _targetPort & 0xff]);
    socket.add(request.takeBytes());

    final reply = await reader.read(4);
    if (reply == null) throw closed;
    if (reply[1] != 0x00) {
      throw SocketException(
          'SOCKS5 代理未能连接目标（${_socks5ReplyText(reply[1])}）');
    }
    // 应答里的 BND.ADDR / BND.PORT 与本实现无关，按长度跳过。
    switch (reply[3]) {
      case 0x01:
        await reader.read(4);
      case 0x04:
        await reader.read(16);
      case 0x03:
        final length = await reader.read(1);
        if (length != null) await reader.read(length[0]);
      default:
        throw SocketException('SOCKS5 代理应答的地址类型异常：${reply[3]}');
    }
    await reader.read(2);
    _requireDrained(reader);
  }

  static String _socks5ReplyText(int code) => switch (code) {
        1 => '代理常规失败',
        2 => '代理规则不允许连接',
        3 => '网络不可达',
        4 => '目标主机不可达',
        5 => '目标端口拒绝连接',
        6 => 'TTL 已过期',
        7 => '代理不支持 CONNECT 命令',
        8 => '代理不支持该地址类型',
        _ => '应答码 $code',
      };

  Future<void> _socks4Handshake(Socket socket, _ExactReader reader) async {
    final port = _targetPort;
    final ip = InternetAddress.tryParse(_target.host);
    if (ip != null && ip.type == InternetAddressType.IPv6) {
      throw const SocketException('SOCKS4 不支持 IPv6 目标，请改用 socks5');
    }
    final request = BytesBuilder(copy: false)
      ..add(<int>[0x04, 0x01, (port >> 8) & 0xff, port & 0xff]);
    final user = utf8.encode(_proxy.username);
    if (user.length > 255) {
      throw const SocketException('SOCKS4 代理的 USERID 过长');
    }
    if (ip != null) {
      request
        ..add(ip.rawAddress)
        ..add(<int>[...user, 0x00]);
    } else {
      // SOCKS4a：DSTIP 写成 0.0.0.x（x≠0）占位，真实域名跟在 USERID 之后。
      request
        ..add(const <int>[0x00, 0x00, 0x00, 0x7f])
        ..add(<int>[...user, 0x00])
        ..add(<int>[...utf8.encode(_target.host), 0x00]);
    }
    socket.add(request.takeBytes());

    final reply = await reader.read(8);
    if (reply == null) {
      throw const SocketException('SOCKS4 代理在握手阶段断开连接');
    }
    if (reply[1] != 0x5a) {
      final reason = switch (reply[1]) {
        0x5b => '代理拒绝或未能连接目标',
        0x5c => '代理无法识别客户端（identd 不可用）',
        0x5d => 'USERID 校验失败',
        _ => '应答码 ${reply[1]}',
      };
      throw SocketException('SOCKS4 代理未能连接目标（$reason）');
    }
    _requireDrained(reader);
  }

  /// 握手后代理不应再有待读数据：有的话无法区分它属于哪一层，只能判失败，
  /// 不能让残字节混进 TLS 或 HTTP 流。
  static void _requireDrained(_ExactReader reader) {
    if (reader.pendingBytes != 0) {
      throw const SocketException('SOCKS 代理在握手阶段发送了多余数据');
    }
  }
}

/// 精确读取握手应答的 n 字节，且不吞后续数据。
///
/// socket 的读流只能监听一次：这里挂上的订阅握手后**不取消**（取消会关闭
/// 接收方向且不可重听）——https 由 `SecureSocket.secure` 接管，http 经
/// [handoff] 把后续数据转给中转端。
class _ExactReader {
  _ExactReader(Socket socket) {
    // 订阅不保存为字段：读流只能监听一次，这个订阅握手后保持活跃（取消会
    // 关闭接收方向），不需要也没有机会再去操作它。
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

  int get pendingBytes => _buffer.length;

  /// 握手后调用：此后到达的数据原样转给 [target]。
  void handoff(Socket target) {
    _target = target;
    final buffered = _buffer.takeBytes();
    if (buffered.isNotEmpty) target.add(buffered);
    if (_closed) target.close();
  }

  /// 返回 null 表示握手完成前连接已关闭。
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
