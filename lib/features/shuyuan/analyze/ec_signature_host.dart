/// ECDSA 签名/验签的宿主侧实现（legado `Sign` / `java.security.Signature`
/// 的 EC 分支）。
///
/// 为什么放在宿主：QuickJS 沙箱没有大数与椭圆曲线运算能力，ECDSA 只能在
/// Dart 侧算。与 RSA 一样走确定性重放：脚本登记 `{kind:'sig'|'ver', a, key,
/// data, sig}`，本类算出结果回填 `__asymCache`，重放轮命中缓存。
///
/// 语义对齐 JCE（Conscrypt）：
/// - 私钥按 PKCS#8（`PKCS8EncodedKeySpec`）或 ECPrivateKey（SEC1）解析，
///   公钥按 X.509 SPKI（`X509EncodedKeySpec`）解析；
/// - 签名算法 `SHA{1,224,256,384,512}withECDSA`，输出/输入都是 DER
///   `SEQUENCE { INTEGER r, INTEGER s }`（Java `Signature.sign()` 口径）；
/// - 曲线参数支持**命名曲线 OID**（prime256v1 / secp384r1 / secp521r1 /
///   secp256k1 / prime192v1）与**显式参数**（X9.62 `SpecifiedECDomain`，
///   JCA `KeyFactory('EC')` 同样接受）；其它情形显式报
///   `InvalidKeySpecException`（不静默近似）。
/// - 显式参数只支持素域（`prime-field`）。特征 2 域需要 F2m 域运算，
///   pointycastle 未提供，按显式拒绝处理（审计 §72.3.3 残余）。
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/api.dart';
import 'package:pointycastle/digests/sha1.dart';
import 'package:pointycastle/digests/sha224.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/digests/sha384.dart';
import 'package:pointycastle/digests/sha512.dart';
import 'package:pointycastle/ecc/api.dart';
import 'package:pointycastle/ecc/ecc_base.dart' show ECDomainParametersImpl;
import 'package:pointycastle/ecc/ecc_fp.dart' as fp;
import 'package:pointycastle/random/fortuna_random.dart';
import 'package:pointycastle/ecc/curves/prime192v1.dart';
import 'package:pointycastle/ecc/curves/prime256v1.dart';
import 'package:pointycastle/ecc/curves/secp256k1.dart';
import 'package:pointycastle/ecc/curves/secp384r1.dart';
import 'package:pointycastle/ecc/curves/secp521r1.dart';
import 'package:pointycastle/signers/ecdsa_signer.dart';

class EcSignatureHost {
  EcSignatureHost._();

  /// 执行一个签名 op；返回 `{'v': hex}` 或 `{'e': 异常文本}`。
  static Map<String, String> execute(Map<String, dynamic> op) {
    try {
      final kind = op['kind']?.toString() ?? '';
      final algorithm = _normalizeAlgorithm(op['a']?.toString() ?? '');
      final digest = _digestFor(algorithm);
      final keyHex = op['key']?.toString() ?? '';
      final data = _fromHex(op['data']?.toString() ?? '');
      if (kind == 'sig') {
        final priv = _parsePrivateKey(_fromHex(keyHex));
        return {'v': _toHex(_sign(priv, digest, data))};
      }
      if (kind == 'ver') {
        final pub = _parsePublicKey(_fromHex(keyHex));
        final sig = _fromHex(op['sig']?.toString() ?? '');
        final ok = _verify(pub, digest, data, sig);
        return {'v': ok ? '01' : '00'};
      }
      if (kind == 'chk') {
        // KeyFactory 的即时校验（generatePrivate/generatePublic 在 JCA 里
        // 会立刻解出密钥，非法编码应在此处就失败）。
        if (op['u']?.toString() == '1') {
          _parsePublicKey(_fromHex(keyHex));
        } else {
          _parsePrivateKey(_fromHex(keyHex));
        }
        return {'v': '01'};
      }
      throw _EcError('NoSuchAlgorithmException: unsupported EC op $kind');
    } on _EcError catch (e) {
      return {'e': e.message};
    } catch (e) {
      return {'e': 'SignatureException: $e'};
    }
  }

  /// `SHA256withECDSA` / `SHA256WITHECDSA` / `NONEwithECDSA` → 归一化名字。
  static String _normalizeAlgorithm(String raw) {
    var s = raw.trim().toUpperCase().replaceAll('-', '');
    if (s.isEmpty) s = 'SHA256WITHECDSA';
    if (!s.endsWith('WITHECDSA')) {
      throw _EcError('NoSuchAlgorithmException: Cannot find any provider '
          'supporting $raw');
    }
    return s;
  }

  static Digest _digestFor(String algorithm) {
    switch (algorithm) {
      case 'SHA1WITHECDSA':
        return SHA1Digest();
      case 'SHA224WITHECDSA':
        return SHA224Digest();
      case 'SHA256WITHECDSA':
        return SHA256Digest();
      case 'SHA384WITHECDSA':
        return SHA384Digest();
      case 'SHA512WITHECDSA':
        return SHA512Digest();
    }
    throw _EcError('NoSuchAlgorithmException: Cannot find any provider '
        'supporting $algorithm');
  }

  static Uint8List _sign(ECPrivateKey key, Digest digest, Uint8List data) {
    final signer = ECDSASigner(digest);
    final random = FortunaRandom()
      ..seed(KeyParameter(Uint8List.fromList(
          List<int>.generate(32, (_) => Random.secure().nextInt(256)))));
    signer.init(true, ParametersWithRandom(PrivateKeyParameter(key), random));
    final sig = signer.generateSignature(data) as ECSignature;
    return _encodeDerSignature(sig.r, sig.s);
  }

  static bool _verify(
      ECPublicKey key, Digest digest, Uint8List data, Uint8List sig) {
    if (sig.isEmpty) {
      throw const _EcError('SignatureException: signature is empty');
    }
    final (r, s) = _decodeDerSignature(sig);
    final signer = ECDSASigner(digest);
    signer.init(false, PublicKeyParameter(key));
    return signer.verifySignature(data, ECSignature(r, s));
  }

  // ── 密钥解析 ──

  static ECPrivateKey _parsePrivateKey(Uint8List der) {
    if (der.isEmpty) {
      throw const _EcError('InvalidKeySpecException: empty private key');
    }
    final outer = _Der(der).single();
    if (outer.tag != _tagSequence) {
      throw const _EcError(
          'InvalidKeySpecException: private key is not a DER sequence');
    }
    final items = _Der(outer.value).all();
    if (items.isEmpty) {
      throw const _EcError(
          'InvalidKeySpecException: private key sequence is empty');
    }
    // PKCS#8：INTEGER 0 + AlgorithmIdentifier + OCTET STRING(ECPrivateKey)。
    // 曲线 OID 在外层 AlgorithmIdentifier，内层 ECPrivateKey 往往不带 [0]。
    if (items.length >= 3 &&
        items[0].tag == _tagInteger &&
        items[1].tag == _tagSequence &&
        items[2].tag == _tagOctetString) {
      final algItems = _Der(items[1].value).all();
      if (algItems.length < 2) {
        throw const _EcError(
            'InvalidKeySpecException: EC parameters are required');
      }
      final params = _curveFromParams(algItems[1]);
      final inner = _Der(items[2].value).single();
      return _parseSec1(_Der(inner.value).all(), params);
    }
    // SEC1：INTEGER 1 + OCTET STRING privateKey [+ [0] params] [+ [1] pubkey]。
    return _parseSec1(items, null);
  }

  static ECPrivateKey _parseSec1(
      List<_Tlv> items, ECDomainParameters? inheritedParams) {
    if (items.length < 2 ||
        items[0].tag != _tagInteger ||
        items[1].tag != _tagOctetString) {
      throw const _EcError('InvalidKeySpecException: unsupported private key');
    }
    var params = inheritedParams;
    if (params == null) {
      for (final item in items) {
        if (item.tag == _tagContext0) {
          // [0] 显式参数（SEQUENCE { OID }）：实际编码是 OID 或 SEQUENCE 包裹。
          params = _curveFromParams(_Der(item.value).single());
          break;
        }
      }
    }
    if (params == null) {
      throw const _EcError(
          'InvalidKeySpecException: EC parameters are required');
    }
    final d = _bytesToBigInt(items[1].value);
    return ECPrivateKey(d, params);
  }

  static ECPublicKey _parsePublicKey(Uint8List der) {
    if (der.isEmpty) {
      throw const _EcError('InvalidKeySpecException: empty public key');
    }
    final outer = _Der(der).single();
    if (outer.tag != _tagSequence) {
      throw const _EcError(
          'InvalidKeySpecException: public key is not a DER sequence');
    }
    final items = _Der(outer.value).all();
    if (items.length < 2 ||
        items[0].tag != _tagSequence ||
        items[1].tag != _tagBitString) {
      throw const _EcError('InvalidKeySpecException: unsupported public key');
    }
    final algItems = _Der(items[0].value).all();
    if (algItems.length < 2) {
      throw const _EcError(
          'InvalidKeySpecException: EC parameters are required');
    }
    final params = _curveFromParams(algItems[1]);
    final bits = items[1].value;
    if (bits.isEmpty) {
      throw const _EcError('InvalidKeySpecException: empty public point');
    }
    // BIT STRING：首字节是 unused bits，其后是 SEC1 点（04 未压缩 / 02|03 压缩）。
    final point = Uint8List.sublistView(bits, 1);
    final q = params.curve.decodePoint(point);
    return ECPublicKey(q, params);
  }

  static ECDomainParameters _curveFromParams(_Tlv tlv) {
    // `ECParameters` 是 CHOICE：命名曲线 OID、`implicitCurve NULL`、
    // `specifiedCurve SpecifiedECDomain`。部分库还会把 OID 包一层
    // `SEQUENCE { OID }`（等价命名曲线），这里一并接受。
    var node = tlv;
    if (node.tag == _tagSequence) {
      final inner = _Der(node.value).all();
      if (inner.isEmpty) {
        throw const _EcError(
            'InvalidKeySpecException: EC parameters are empty');
      }
      // SpecifiedECDomain 的首元素是 `version INTEGER`；命名曲线的包裹
      // SEQUENCE 里只有 OID，靠首元素 tag 区分两者。
      if (inner.first.tag == _tagInteger) {
        return _curveFromSpecifiedDomain(inner);
      }
      node = inner.first;
    }
    if (node.tag == _tagNull) {
      // `implicitCurve`：曲线由外部约定、密钥自身不含参数，JCA 同样拒绝。
      throw const _EcError(
          'InvalidKeySpecException: implicit EC parameters are not supported');
    }
    if (node.tag != _tagObjectId) {
      throw const _EcError(
          'InvalidKeySpecException: unsupported EC parameters');
    }
    final oid = _decodeOid(node.value);
    switch (oid) {
      case '1.2.840.10045.3.1.7':
        return ECCurve_prime256v1();
      case '1.3.132.0.34':
        return ECCurve_secp384r1();
      case '1.3.132.0.35':
        return ECCurve_secp521r1();
      case '1.3.132.0.10':
        return ECCurve_secp256k1();
      case '1.2.840.10045.3.1.1':
        return ECCurve_prime192v1();
    }
    throw _EcError('InvalidKeySpecException: unsupported curve $oid');
  }

  /// 显式曲线参数（X9.62 `SpecifiedECDomain`，RFC 3279 允许它出现在
  /// PKCS#8 的 AlgorithmIdentifier 与 SPKI 里）。
  ///
  /// 只支持素域 `1.2.840.10045.1.1`（`parameters` 是 INTEGER p）；特征 2 域
  /// `1.2.840.10045.1.2` 需要 F2m 域运算，pointycastle 没有，按显式拒绝。
  static ECDomainParameters _curveFromSpecifiedDomain(List<_Tlv> items) {
    if (items.length < 5) {
      throw const _EcError(
          'InvalidKeySpecException: EC parameters are incomplete');
    }
    final version = _bytesToBigInt(items[0].value);
    if (version != BigInt.one) {
      throw _EcError('InvalidKeySpecException: unsupported EC parameters '
          'version $version');
    }
    if (items[1].tag != _tagSequence || items[2].tag != _tagSequence) {
      throw const _EcError(
          'InvalidKeySpecException: unsupported EC parameters');
    }
    final fieldItems = _Der(items[1].value).all();
    if (fieldItems.length < 2 || fieldItems[0].tag != _tagObjectId) {
      throw const _EcError('InvalidKeySpecException: unsupported EC field');
    }
    final fieldType = _decodeOid(fieldItems[0].value);
    if (fieldType != '1.2.840.10045.1.1') {
      throw _EcError(
          'InvalidKeySpecException: unsupported EC field $fieldType');
    }
    if (fieldItems[1].tag != _tagInteger) {
      throw const _EcError('InvalidKeySpecException: unsupported EC field');
    }
    final p = _bytesToBigInt(fieldItems[1].value);
    if (p < BigInt.from(5)) {
      throw const _EcError('InvalidKeySpecException: illegal EC field size');
    }
    final curveItems = _Der(items[2].value).all();
    if (curveItems.length < 2 ||
        curveItems[0].tag != _tagOctetString ||
        curveItems[1].tag != _tagOctetString) {
      throw const _EcError('InvalidKeySpecException: unsupported EC curve');
    }
    final a = _bytesToBigInt(curveItems[0].value);
    final b = _bytesToBigInt(curveItems[1].value);
    if (items[3].tag != _tagOctetString || items[4].tag != _tagInteger) {
      throw const _EcError(
          'InvalidKeySpecException: EC base point or order is missing');
    }
    final n = _bytesToBigInt(items[4].value);
    if (n <= BigInt.one) {
      throw const _EcError('InvalidKeySpecException: illegal EC order');
    }
    var h = BigInt.one;
    if (items.length > 5 && items[5].tag == _tagInteger) {
      h = _bytesToBigInt(items[5].value);
    }
    final curve = fp.ECCurve(p, a, b);
    final ECPoint g;
    try {
      final point = curve.decodePoint(items[3].value);
      if (point == null || point.isInfinity) {
        throw const _EcError(
            'InvalidKeySpecException: EC base point is the point at infinity');
      }
      g = point;
    } on _EcError {
      rethrow;
    } on Object {
      throw const _EcError(
          'InvalidKeySpecException: malformed EC base point');
    }
    // `decodePoint` 只校验编码长度，不校验点是否真的在曲线上；基点非法会让
    // 签名结果静默错误，这里补一次 on-curve 检查（X9.62 §4.2.1）。
    final gx = g.x!.toBigInteger()!;
    final gy = g.y!.toBigInteger()!;
    if (!_isOnCurve(p, a, b, gx, gy)) {
      throw const _EcError(
          'InvalidKeySpecException: EC base point is not on curve');
    }
    return ECDomainParametersImpl('explicit', curve, g, n, h);
  }

  /// `y² ≡ x³ + ax + b (mod p)`。
  static bool _isOnCurve(
      BigInt p, BigInt a, BigInt b, BigInt x, BigInt y) {
    final lhs = (y * y) % p;
    var rhs = (x * x) % p;
    rhs = (rhs * x) % p;
    rhs = (rhs + a * x % p + b) % p;
    return lhs == rhs;
  }

  // ── DER 读写 ──

  static Uint8List _encodeDerSignature(BigInt r, BigInt s) {
    final rBytes = _derInteger(r);
    final sBytes = _derInteger(s);
    final body = <int>[...rBytes, ...sBytes];
    return Uint8List.fromList(<int>[..._derHeader(_tagSequence, body.length), ...body]);
  }

  static (BigInt, BigInt) _decodeDerSignature(Uint8List der) {
    final outer = _Der(der).single();
    if (outer.tag != _tagSequence) {
      throw const _EcError('SignatureException: malformed DER signature');
    }
    final items = _Der(outer.value).all();
    if (items.length != 2 ||
        items[0].tag != _tagInteger ||
        items[1].tag != _tagInteger) {
      throw const _EcError('SignatureException: malformed DER signature');
    }
    return (_bytesToBigInt(items[0].value), _bytesToBigInt(items[1].value));
  }

  static List<int> _derInteger(BigInt v) {
    List<int> bytes = _bigIntToBytes(v);
    if (bytes.isNotEmpty && (bytes[0] & 0x80) != 0) {
      bytes = <int>[0, ...bytes];
    }
    return <int>[..._derHeader(_tagInteger, bytes.length), ...bytes];
  }

  static List<int> _derHeader(int tag, int length) {
    if (length < 0x80) return <int>[tag, length];
    final lenBytes = <int>[];
    var v = length;
    while (v > 0) {
      lenBytes.insert(0, v & 0xff);
      v >>= 8;
    }
    return <int>[tag, 0x80 | lenBytes.length, ...lenBytes];
  }

  static BigInt _bytesToBigInt(Uint8List bytes) {
    var v = BigInt.zero;
    for (final b in bytes) {
      v = (v << 8) | BigInt.from(b & 0xff);
    }
    return v;
  }

  static Uint8List _bigIntToBytes(BigInt v) {
    if (v == BigInt.zero) return Uint8List.fromList(<int>[0]);
    var n = v;
    final out = <int>[];
    final mask = BigInt.from(0xff);
    while (n > BigInt.zero) {
      out.insert(0, (n & mask).toInt());
      n = n >> 8;
    }
    return Uint8List.fromList(out);
  }

  static String _decodeOid(Uint8List bytes) {
    if (bytes.isEmpty) return '';
    final parts = <int>[bytes[0] ~/ 40, bytes[0] % 40];
    var value = 0;
    for (var i = 1; i < bytes.length; i++) {
      value = (value << 7) | (bytes[i] & 0x7f);
      if ((bytes[i] & 0x80) == 0) {
        parts.add(value);
        value = 0;
      }
    }
    return parts.join('.');
  }

  static Uint8List _fromHex(String hex) {
    final clean = hex.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
    if (clean.length.isOdd) {
      throw const _EcError('IllegalArgumentException: odd hex length');
    }
    final out = Uint8List(clean.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static String _toHex(Uint8List bytes) {
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write((b & 0xff).toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }
}

const int _tagInteger = 0x02;
const int _tagBitString = 0x03;
const int _tagOctetString = 0x04;
const int _tagNull = 0x05;
const int _tagObjectId = 0x06;
const int _tagSequence = 0x30;
const int _tagContext0 = 0xa0;

class _EcError implements Exception {
  const _EcError(this.message);
  final String message;
}

class _Tlv {
  const _Tlv(this.tag, this.value);
  final int tag;
  final Uint8List value;
}

/// 最小 DER 读取器：只处理签名/密钥里出现的单字节 tag 与定长长度。
class _Der {
  _Der(this.bytes);
  final Uint8List bytes;
  int pos = 0;

  bool get hasMore => pos < bytes.length;

  _Tlv single() {
    final tlv = next();
    if (hasMore) {
      throw const _EcError('InvalidKeySpecException: trailing DER data');
    }
    return tlv;
  }

  List<_Tlv> all() {
    final out = <_Tlv>[];
    while (hasMore) {
      out.add(next());
    }
    return out;
  }

  _Tlv next() {
    if (pos + 2 > bytes.length) {
      throw const _EcError('InvalidKeySpecException: truncated DER');
    }
    final tag = bytes[pos++];
    var len = bytes[pos++];
    if (len & 0x80 != 0) {
      final n = len & 0x7f;
      if (n == 0 || n > 4 || pos + n > bytes.length) {
        throw const _EcError('InvalidKeySpecException: bad DER length');
      }
      len = 0;
      for (var i = 0; i < n; i++) {
        len = (len << 8) | bytes[pos++];
      }
    }
    if (pos + len > bytes.length) {
      throw const _EcError('InvalidKeySpecException: truncated DER value');
    }
    final value = Uint8List.sublistView(bytes, pos, pos + len);
    pos += len;
    return _Tlv(tag, value);
  }
}
