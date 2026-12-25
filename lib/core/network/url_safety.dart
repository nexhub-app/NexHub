/// 请求前地址校验（SSRF 防护）。
///
/// 应用会去抓「内容里带的地址」（书源 meta、RSS 条目链接等），这些地址来自
/// 站点而非用户输入。无人值守的抓取在发请求前先过这一道：仅接受 http/https，
/// 且 host 不是 localhost / 环回 / 私有 / 保留地址——否则一份恶意 feed 就能
/// 让应用替它探测用户所在的内网。
///
/// 普通域名不在静态层判断（DNS 解析侧限制超出本层职责）。
library;

import 'dart:io';

/// 该地址是否可以发请求：http/https，且 host 不是本机 / 内网 / 保留地址。
bool isSafeRequestUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  final host = uri.host.toLowerCase();
  if ((scheme != 'http' && scheme != 'https') || host.isEmpty) return false;
  if (host == 'localhost' || host.endsWith('.localhost')) return false;
  // IPv4-mapped IPv6（::ffff:127.0.0.1）先还原成 IPv4 再判。
  if (host.startsWith('::ffff:') && host.contains('.')) {
    return _isSafeIPv4(host.substring(7));
  }
  final addr = InternetAddress.tryParse(host);
  if (addr == null) return true; // 域名主机名，静态层放行
  if (addr.type == InternetAddressType.IPv4) return _isSafeIPv4(addr.address);
  // IPv6：`::`（未指定）、`::1`（环回）、fe80::/10（链路本地）、
  // fc00::/7（唯一本地）、ff00::/8（组播）一律拒绝。
  if (host == '::' || host == '::1') return false;
  final first = int.tryParse(host.split(':').first, radix: 16);
  if (first == null) return true;
  return !((first & 0xffc0) == 0xfe80 ||
      (first & 0xfe00) == 0xfc00 ||
      (first & 0xff00) == 0xff00);
}

/// IPv4 保留段判定：未指定(0/8)、环回(127/8)、私有(10/8、172.16/12、
/// 192.168/16)、链路本地(169.254/16)、CGNAT(100.64/10)、文档段与组播/保留。
bool _isSafeIPv4(String address) {
  final o = address.split('.').map((e) => int.tryParse(e) ?? -1).toList();
  if (o.length != 4 || o.any((e) => e < 0 || e > 255)) return false;
  bool r(int v, int lo, int hi) => v >= lo && v <= hi;
  return !(o[0] == 0 ||
      o[0] == 10 ||
      o[0] == 127 ||
      (o[0] == 169 && o[1] == 254) ||
      (o[0] == 172 && r(o[1], 16, 31)) ||
      (o[0] == 192 && o[1] == 168) ||
      (o[0] == 100 && r(o[1], 64, 127)) ||
      (o[0] == 192 && o[1] == 0 && o[2] == 2) ||
      (o[0] == 198 && o[1] == 51 && o[2] == 100) ||
      (o[0] == 203 && o[1] == 0 && o[2] == 113) ||
      o[0] >= 224);
}
