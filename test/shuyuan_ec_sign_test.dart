/// ECDSA 签名/验签（审计 RJ111）：`java.createSign` 的 EC 分支与
/// `KeyFactory('EC')` 的非法密钥处理。
///
/// 向量由 Node.js crypto（OpenSSL）生成，签名是 DER 编码；宿主实现另由
/// `dart tool/ec_sig_check.dart` 与 OpenSSL 双向对拍。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';

// P-256 公钥（X.509 SPKI）、私钥（PKCS#8）与 "hello-nexhub" 的 DER 签名。
const String _pubB64 =
    'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE7fZwJEQVtwtfgx5DgYRJvsiQDsROYiZn/W2W60qAWzUufEqN17G+solx7H5WiVr4yFRYKptGSKIRr03l+JehWQ==';
const String _privB64 =
    'MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQg+FLrt3SRDvry9n3lqqgHt2TvsrMWkejw/TnUDynZR+ChRANCAATt9nAkRBW3C1+DHkOBhEm+yJAOxE5iJmf9bZbrSoBbNS58So3Xsb6yiXHsflaJWvjIVFgqm0ZIohGvTeX4l6FZ';
const String _sigB64 =
    'MEQCICOkEsrnXdU54LP/0rKSGlOiw2K06UWCnB8KeHqiGhG8AiB89lQZ1a+Xx/TDDcqwmf0xW7B+vdMqIgbicjh1suoCEQ==';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ShuyuanSourceContext.resetForTest();
    JsEngine.resetPoolForTest();
  });

  AnalyzeRule rule() => AnalyzeRule()..setContent('<i>x</i>');

  test('createSign(ECDSA)：OpenSSL 生成的签名验签通过', () {
    final out = rule().getString(
      "<js>var s = java.createSign('SHA256withECDSA');"
      "s.setPublicKey(java.base64Decode('$_pubB64'));"
      "s.verify('hello-nexhub', java.base64Decode('$_sigB64'))</js>",
    );
    expect(out, 'true');
  });

  test('createSign(ECDSA)：篡改数据后验签为 false', () {
    final out = rule().getString(
      "<js>var s = java.createSign('SHA256withECDSA');"
      "s.setPublicKey(java.base64Decode('$_pubB64'));"
      "s.verify('hello-nexhub!', java.base64Decode('$_sigB64'))</js>",
    );
    expect(out, 'false');
  });

  test('createSign(ECDSA)：自签结果能被同一公钥验签', () {
    final out = rule().getString(
      "<js>var signer = java.createSign('SHA256withECDSA');"
      "signer.setPrivateKey(java.base64Decode('$_privB64'));"
      "var sig = signer.sign('hello-nexhub');"
      "var v = java.createSign('SHA256withECDSA');"
      "v.setPublicKey(java.base64Decode('$_pubB64'));"
      "String(v.verify('hello-nexhub', sig))</js>",
    );
    expect(out, 'true');
  });

  test('KeyFactory(EC)：非法公钥在解析阶段抛错', () {
    final out = rule().getString(
      "<js>try {"
      "java.security.KeyFactory.getInstance('EC').generatePublic("
      "java.security.spec.X509EncodedKeySpec(java.base64Decode('AAAA')));"
      "'no-error'; } catch (e) { 'threw'; }</js>",
    );
    expect(out, 'threw');
  });
}
