/// ECDSA 宿主实现的自检（`dart tool/ec_sig_check.dart`）。
///
/// 向量由 Node.js `crypto`（OpenSSL）生成：P-256 / P-384 / secp256k1 的
/// PKCS#8 私钥、SPKI 公钥与 SHA-256 DER 签名。校验三件事：
/// 1. 外部签名的验签结果为真；
/// 2. 篡改数据后验签为假；
/// 3. 自签结果能被自己验签（DER 编解码闭环）。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:nexhub/features/shuyuan/analyze/ec_signature_host.dart';

const List<Map<String, String>> _vectors = <Map<String, String>>[
  <String, String>{
    'name': 'prime256v1',
    'priv':
        '308187020100301306072a8648ce3d020106082a8648ce3d030107046d306b0201010420f852ebb774910efaf2f67de5aaa807b764efb2b31691e8f0fd39d40f29d947e0a14403420004edf670244415b70b5f831e43818449bec8900ec44e622667fd6d96eb4a805b352e7c4a8dd7b1beb28971ec7e56895af8c854582a9b4648a211af4de5f897a159',
    'pub':
        '3059301306072a8648ce3d020106082a8648ce3d03010703420004edf670244415b70b5f831e43818449bec8900ec44e622667fd6d96eb4a805b352e7c4a8dd7b1beb28971ec7e56895af8c854582a9b4648a211af4de5f897a159',
    'data': '68656c6c6f2d6e6578687562',
    'sig':
        '3044022023a412cae75dd539e0b3ffd2b2921a53a2c362b4e945829c1f0a787aa21a11bc02207cf65419d5af97c7f4c30dcab099fd315bb07ebdd32a2206e2723875b2ea0211',
  },
  <String, String>{
    'name': 'secp384r1',
    'priv':
        '3081b6020100301006072a8648ce3d020106052b8104002204819e30819b020101043046791e5a2b495bfc82562b80aa79f8573a0b45c3caa98eb2a73f1566f1c78b47e8c1732f770ec4249789e0d0aadc470ba16403620004f55407cf5b77eb60a514d163b9182f3d5ad3a5c01a4b88ee0c65669b4b9a63140c1dacbc6c9e1c3c7e4adcd11b658fab6238a02ece684b8268cb9ef6908e9fd95ac44764d762f342cf8554d64c92d56f0cd59582644ee489aa693c403ed089a3',
    'pub':
        '3076301006072a8648ce3d020106052b8104002203620004f55407cf5b77eb60a514d163b9182f3d5ad3a5c01a4b88ee0c65669b4b9a63140c1dacbc6c9e1c3c7e4adcd11b658fab6238a02ece684b8268cb9ef6908e9fd95ac44764d762f342cf8554d64c92d56f0cd59582644ee489aa693c403ed089a3',
    'data': '68656c6c6f2d6e6578687562',
    'sig':
        '3066023100b46a78d2e377ba9b3e16513ddf9b6c547b7212ebad5c4538d44c56faea67ef97b58b474c6d44c14161c2fafcd60c294f023100b1335d80f07568f37b351705f6e46a68a6f209b3eb4d5e5e3c8d95aec212d9f5bd04a8e04575982cdb0feec46d5b93a3',
  },
  <String, String>{
    'name': 'secp256k1',
    'priv':
        '308184020100301006072a8648ce3d020106052b8104000a046d306b020101042044a96a6eedfd89f9aef1d5b6bc3bf678476400f4c44eda6a3a8af5c9e236fd86a14403420004cfc89ad7fd3a7017d25fed967431a805aa93e74396de0b9c89d4c3c4e61573383a56cf1945d647f5374a949609a8aca3bf50c62343bf968f2487d0f509fc2bcd',
    'pub':
        '3056301006072a8648ce3d020106052b8104000a03420004cfc89ad7fd3a7017d25fed967431a805aa93e74396de0b9c89d4c3c4e61573383a56cf1945d647f5374a949609a8aca3bf50c62343bf968f2487d0f509fc2bcd',
    'data': '68656c6c6f2d6e6578687562',
    'sig':
        '3045022004cc5b0ebed0be4d0731c39dd9e090810b24e4d64de711400ddc55147c71242202210094a9f5f3bcb2a0d700379b8ec3bf00964267f084bb964c47859f757d000be2cb',
  },
  // 显式参数（`SpecifiedECDomain`）编码的 P-256 密钥：OpenSSL
  // `ecparam -name prime256v1 -param_enc explicit` → `pkcs8 -topk8 -nocrypt`。
  // 基准 JCA/Conscrypt 可直接用，宿主此前只认命名 OID 会整批失败。
  <String, String>{
    'name': 'prime256v1-explicit',
    'priv':
        '308201790201003082010306072a8648ce3d02013081f7020101302c06072a8648ce3d0101022100ffffffff00000001000000000000000000000000ffffffffffffffffffffffff305b0420ffffffff00000001000000000000000000000000fffffffffffffffffffffffc04205ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b031500c49d360886e704936a6678e1139d26b7819f7e900441046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5022100ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551020101046d306b0201010420bf0989a2889c7d70133920126ff8d8fccab99948d8f7ba48f759978e5be20a75a1440342000444374e029298038b79ff79f1469be7984ad2804bbc8346e2fe54fe6b46e47ae610c7080a64aa7510f7c3ed23b3a837037509dd0e5fc48d5430241b50b6158db5',
    'pub':
        '3082014b3082010306072a8648ce3d02013081f7020101302c06072a8648ce3d0101022100ffffffff00000001000000000000000000000000ffffffffffffffffffffffff305b0420ffffffff00000001000000000000000000000000fffffffffffffffffffffffc04205ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b031500c49d360886e704936a6678e1139d26b7819f7e900441046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5022100ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc6325510201010342000444374e029298038b79ff79f1469be7984ad2804bbc8346e2fe54fe6b46e47ae610c7080a64aa7510f7c3ed23b3a837037509dd0e5fc48d5430241b50b6158db5',
    'data': '68656c6c6f2d6e6578687562',
    'sig':
        '30450221009892d8ddfdbdbcf6249a9dc1475c94580c97347507bdd99dc479988c2e9a2b80022028582e99349330edb011fb37a10a786722687ce323103b1f092f6eba056ba5cf',
  },
  // 同一把密钥的 SEC1（RFC 5915）形态：曲线参数放在 `[0]` 里，同样是显式
  // `SpecifiedECDomain`。
  <String, String>{
    'name': 'prime256v1-explicit-sec1',
    'priv':
        '308201680201010420bf0989a2889c7d70133920126ff8d8fccab99948d8f7ba48f759978e5be20a75a081fa3081f7020101302c06072a8648ce3d0101022100ffffffff00000001000000000000000000000000ffffffffffffffffffffffff305b0420ffffffff00000001000000000000000000000000fffffffffffffffffffffffc04205ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b031500c49d360886e704936a6678e1139d26b7819f7e900441046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5022100ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551020101a1440342000444374e029298038b79ff79f1469be7984ad2804bbc8346e2fe54fe6b46e47ae610c7080a64aa7510f7c3ed23b3a837037509dd0e5fc48d5430241b50b6158db5',
    'pub':
        '3082014b3082010306072a8648ce3d02013081f7020101302c06072a8648ce3d0101022100ffffffff00000001000000000000000000000000ffffffffffffffffffffffff305b0420ffffffff00000001000000000000000000000000fffffffffffffffffffffffc04205ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b031500c49d360886e704936a6678e1139d26b7819f7e900441046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5022100ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc6325510201010342000444374e029298038b79ff79f1469be7984ad2804bbc8346e2fe54fe6b46e47ae610c7080a64aa7510f7c3ed23b3a837037509dd0e5fc48d5430241b50b6158db5',
    'data': '68656c6c6f2d6e6578687562',
    'sig':
        '30450221009892d8ddfdbdbcf6249a9dc1475c94580c97347507bdd99dc479988c2e9a2b80022028582e99349330edb011fb37a10a786722687ce323103b1f092f6eba056ba5cf',
  },
];

String _hex(Uint8List bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Uint8List _bytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

int main() {
  var failures = 0;
  for (final v in _vectors) {
    final name = v['name']!;
    final verify = EcSignatureHost.execute(<String, dynamic>{
      'kind': 'ver',
      'a': 'SHA256withECDSA',
      'key': v['pub'],
      'data': v['data'],
      'sig': v['sig'],
    });
    if (verify['v'] == '01') {
      print('PASS verify($name)');
    } else {
      failures++;
      print('FAIL verify($name): $verify');
    }

    final tampered = EcSignatureHost.execute(<String, dynamic>{
      'kind': 'ver',
      'a': 'SHA256withECDSA',
      'key': v['pub'],
      'data': '00${v['data']}',
      'sig': v['sig'],
    });
    if (tampered['v'] == '00') {
      print('PASS reject-tampered($name)');
    } else {
      failures++;
      print('FAIL reject-tampered($name): $tampered');
    }

    final signed = EcSignatureHost.execute(<String, dynamic>{
      'kind': 'sig',
      'a': 'SHA256withECDSA',
      'key': v['priv'],
      'data': v['data'],
    });
    final sigHex = signed['v'];
    if (sigHex == null) {
      failures++;
      print('FAIL sign($name): $signed');
      continue;
    }
    final roundTrip = EcSignatureHost.execute(<String, dynamic>{
      'kind': 'ver',
      'a': 'SHA256withECDSA',
      'key': v['pub'],
      'data': v['data'],
      'sig': sigHex,
    });
    if (roundTrip['v'] == '01') {
      print('PASS sign-roundtrip($name) der=${sigHex.length ~/ 2}B');
    } else {
      failures++;
      print('FAIL sign-roundtrip($name): $roundTrip (sig=$sigHex)');
    }
    // 交叉校验用：把自签结果按 Node 可读格式打印。
    print('SIG($name)=${base64Encode(_bytes(sigHex))}');
  }
  // 负样本：不支持的参数形态必须**显式**拒绝，不能静默按某条曲线解析。
  const implicitCurveNullPriv =
      '3015020100300b06072a8648ce3d020105000403020101'; // AlgorithmIdentifier{ecPublicKey, NULL}
  final implicit = EcSignatureHost.execute(<String, dynamic>{
    'kind': 'chk',
    'key': implicitCurveNullPriv,
  });
  if ((implicit['e'] ?? '').contains('implicit')) {
    print('PASS reject-implicit-curve');
  } else {
    failures++;
    print('FAIL reject-implicit-curve: $implicit');
  }

  // 特征 2 域（sect163k1 显式参数）：pointycastle 无 F2m，按显式拒绝。
  const binaryFieldPriv =
      '308201010201003081ad06072a8648ce3d02013081a1020101302506072a8648ce3d0102301a020200a306092a8648ce3d010203033009020103020106020107302e04150000000000000000000000000000000000000000010415000000000000000000000000000000000000000001042b0402fe13c0537bbc11acaa07d793de4e6d5e5c94eee80289070fb05d38ff58321f2e800536d538ccdaa3d9021504000000000000000000020108a2e0cc0d99f8a5ef020102044c304a020101041503a21e1b0c4a56091eb02ff882a0353ae019676bd5a12e032c000402e37bbf57188e09eb1bbd89496274bb31e7010bda01df702c1eaa901e66c389241fd68f568527b28b7b';
  final binary = EcSignatureHost.execute(<String, dynamic>{
    'kind': 'chk',
    'key': binaryFieldPriv,
  });
  if ((binary['e'] ?? '').contains('EC field')) {
    print('PASS reject-binary-field');
  } else {
    failures++;
    print('FAIL reject-binary-field: $binary');
  }

  print(failures == 0 ? 'ALL PASS' : 'FAILURES: $failures');
  return failures == 0 ? 0 : 1;
}
