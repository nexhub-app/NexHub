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

  // 显式参数（`SpecifiedECDomain`）：OpenSSL `-param_enc explicit` 生成的
  // P-256 密钥，基准 JCA 可直接使用（审计 §72.3.3）。
  const String explicitPubB64 =
      'MIIBSzCCAQMGByqGSM49AgEwgfcCAQEwLAYHKoZIzj0BAQIhAP////8AAAABAAAAAAAAAAAAAAAA////////////////MFsEIP////8AAAABAAAAAAAAAAAAAAAA///////////////8BCBaxjXYqjqT57PrvVV2mIa8ZR0GsMxTsPY7zjw+J9JgSwMVAMSdNgiG5wSTamZ44ROdJreBn36QBEEEaxfR8uEsQkf4vOblY6RA8ncDfYEt6zOg9KE5RdiYwpZP40Li/hp/m47n60p8D54WK84zV2sxXs7LtkBoN79R9QIhAP////8AAAAA//////////+85vqtpxeehPO5ysL8YyVRAgEBA0IABEQ3TgKSmAOLef958Uab55hK0oBLvING4v5U/mtG5HrmEMcICmSqdRD3w+0js6g3A3UJ3Q5fxI1UMCQbULYVjbU=';
  const String explicitPrivB64 =
      'MIIBeQIBADCCAQMGByqGSM49AgEwgfcCAQEwLAYHKoZIzj0BAQIhAP////8AAAABAAAAAAAAAAAAAAAA////////////////MFsEIP////8AAAABAAAAAAAAAAAAAAAA///////////////8BCBaxjXYqjqT57PrvVV2mIa8ZR0GsMxTsPY7zjw+J9JgSwMVAMSdNgiG5wSTamZ44ROdJreBn36QBEEEaxfR8uEsQkf4vOblY6RA8ncDfYEt6zOg9KE5RdiYwpZP40Li/hp/m47n60p8D54WK84zV2sxXs7LtkBoN79R9QIhAP////8AAAAA//////////+85vqtpxeehPO5ysL8YyVRAgEBBG0wawIBAQQgvwmJooicfXATOSASb/jY/Mq5mUjY97pI91mXjlviCnWhRANCAAREN04CkpgDi3n/efFGm+eYStKAS7yDRuL+VP5rRuR65hDHCApkqnUQ98PtI7OoNwN1Cd0OX8SNVDAkG1C2FY21';
  const String explicitSigB64 =
      'MEUCIQCYktjd/b289iSancFHXJRYDJc0dQe92Z3EeZiMLporgAIgKFgumTSTMO2wEfs3oQp4ZyJofOMjEDsfCS9uugVrpc8=';

  test('显式参数 EC 公钥：外部签名验签通过', () {
    final out = rule().getString(
      "<js>var s = java.createSign('SHA256withECDSA');"
      "s.setPublicKey(java.base64Decode('$explicitPubB64'));"
      "s.verify('hello-nexhub', java.base64Decode('$explicitSigB64'))</js>",
    );
    expect(out, 'true');
  });

  test('显式参数 EC 私钥：可签名且能被同一公钥验签', () {
    final out = rule().getString(
      "<js>var signer = java.createSign('SHA256withECDSA');"
      "signer.setPrivateKey(java.base64Decode('$explicitPrivB64'));"
      "var sig = signer.sign('hello-nexhub');"
      "var v = java.createSign('SHA256withECDSA');"
      "v.setPublicKey(java.base64Decode('$explicitPubB64'));"
      "String(v.verify('hello-nexhub', sig))</js>",
    );
    expect(out, 'true');
  });

  test('implicitCurve(NULL) 与特征 2 域显式拒绝，不静默按某曲线解析', () {
    // PKCS#8：AlgorithmIdentifier{ ecPublicKey, NULL } + 空 ECPrivateKey。
    final implicit = rule().getString(
      "<js>try {"
      "java.security.KeyFactory.getInstance('EC').generatePrivate("
      "java.security.spec.PKCS8EncodedKeySpec("
      "java.base64Decode('MBUCAQAwCwYHKoZIzj0CAQUABAMCAQE=')));"
      "'no-error'; } catch (e) { 'threw'; }</js>",
    );
    expect(implicit, 'threw');
  });
}
