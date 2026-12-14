/// Java 兼容层的值语义（审计 §78–§82）：日期时区与 epoch 0、BigInteger 二补码、
/// `Map.getOrDefault` 的 present-null、`System` 的单调时钟与数组复制边界、
/// 字符串 / 日期对 null 的严格契约。
///
/// 与 `tool/parity/java_value_check.cjs` 同一组断言（Node 侧可脱离 Flutter 跑），
/// 期望值一律取 JDK 文档口径。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  setUp(ShuyuanSourceContext.resetForTest);

  JsEngine engine() => JsEngine();

  group('java.util.Date / SimpleDateFormat', () {
    test('new Date(String) 的 epoch 0 不回落当前时间', () {
      final e = engine();
      expect(e.eval('String(new Packages.java.util.Date("1970-01-01T00:00:00Z")'
          '.getTime())'), '0');
      // 不可解析的串按 Java 兜底取当前时间（不抛）。
      expect(
        e.eval('(function(){var t=new Packages.java.util.Date("nope")'
            '.getTime();return String(t > 0);})()'),
        'true',
      );
    });

    test('z 用设备时区名（宿主注入），无注入时退成 UTC / GMT 偏移', () {
      final e = engine();
      e.eval('globalThis.__syTzName = "CST";');
      expect(
          e.eval('new Packages.java.text.SimpleDateFormat("z")'
              '.format(new Packages.java.util.Date(1700000000000))'),
          'CST');
      e.eval('globalThis.__syTzName = "";');
      final fallback = e.eval(
          'new Packages.java.text.SimpleDateFormat("z")'
          '.format(new Packages.java.util.Date(1700000000000))');
      expect(RegExp(r'^(UTC|GMT[+-]\d{2}:\d{2})$').hasMatch(fallback), isTrue,
          reason: fallback);
    });

    test('Date.toString() 是 JDK 的英文缩写 + 本地时区文本', () {
      final e = engine();
      e.eval('globalThis.__syTzName = "CST";');
      final text = e.eval(
          'new Packages.java.util.Date(1700000000000).toString()');
      expect(
        RegExp(r'^(Sun|Mon|Tue|Wed|Thu|Fri|Sat) '
                r'(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) '
                r'\d{2} \d{2}:\d{2}:\d{2} \S+ \d{4}$')
            .hasMatch(text),
        isTrue,
        reason: text,
      );
      expect(text, contains('CST'));
    });

    test('before/after(null) 抛错，正常比较不受影响', () {
      final e = engine();
      expect(
        e.eval('(function(){try{new Packages.java.util.Date(0).before(null);'
            'return "no";}catch(err){return "threw";}})()'),
        'threw',
      );
      expect(
        e.eval('String(new Packages.java.util.Date(1)'
            '.before(new Packages.java.util.Date(2)))'),
        'true',
      );
    });
  });

  group('java.math.BigInteger', () {
    test('new BigInteger(byte[]) 按二补码解释', () {
      final e = engine();
      expect(e.eval('new Packages.java.math.BigInteger([-128]).toString()'),
          '-128');
      expect(e.eval('new Packages.java.math.BigInteger([-1]).toString()'), '-1');
      expect(e.eval('new Packages.java.math.BigInteger([0, -128]).toString()'),
          '128');
    });

    test('longValue 取低 64 位、intValue 取低 32 位', () {
      final e = engine();
      expect(
          e.eval('String(new Packages.java.math.BigInteger("4294967301")'
              '.longValue())'),
          '4294967301');
      expect(
          e.eval('String(new Packages.java.math.BigInteger("-42")'
              '.longValue())'),
          '-42');
      expect(
          e.eval('String(new Packages.java.math.BigInteger("4294967295")'
              '.intValue())'),
          '-1');
    });

    test('toByteArray 取整体二补码最小表示', () {
      final e = engine();
      expect(
          e.eval('new Packages.java.math.BigInteger("-256")'
              '.toByteArray().join(",")'),
          '-1,0');
      expect(
          e.eval('new Packages.java.math.BigInteger("128")'
              '.toByteArray().join(",")'),
          '0,-128');
      expect(
          e.eval('new Packages.java.math.BigInteger("0")'
              '.toByteArray().join(",")'),
          '0');
    });
  });

  group('java.util.Map / java.lang.System / java.lang.String', () {
    test('getOrDefault 只在键缺失时用默认值', () {
      final e = engine();
      expect(
        e.eval('(function(){var m=new Packages.java.util.LinkedHashMap();'
            'm.put("k", null);'
            'return String(m.getOrDefault("k", "fb"));})()'),
        'null',
      );
      expect(
        e.eval('(function(){var m=new Packages.java.util.LinkedHashMap();'
            'return String(m.getOrDefault("none", "fb"));})()'),
        'fb',
      );
    });

    test('arraycopy 越界抛错，合法复制照旧', () {
      final e = engine();
      expect(
        e.eval('(function(){var d=[0,0,0];'
            'Packages.java.lang.System.arraycopy([1,2,3],0,d,0,3);'
            'return d.join(",");})()'),
        '1,2,3',
      );
      expect(
        e.eval('(function(){try{Packages.java.lang.System.arraycopy('
            '[1,2],0,[0],0,3);return "no";}catch(err){return "threw";}})()'),
        'threw',
      );
    });

    test('nanoTime 单调不减', () {
      final e = engine();
      expect(
        e.eval('(function(){var a=Packages.java.lang.System.nanoTime();'
            'var b=Packages.java.lang.System.nanoTime();'
            'return String(b >= a);})()'),
        'true',
      );
    });

    test('String 的 null 参数按 Java 契约', () {
      final e = engine();
      expect(e.eval('String(new Packages.java.lang.String("").equals(null))'),
          'false');
      expect(
        e.eval('(function(){try{new Packages.java.lang.String("a")'
            '.contains(null);return "no";}catch(err){return "threw";}})()'),
        'threw',
      );
      expect(
          e.eval('String(new Packages.java.lang.String("abc").contains("b"))'),
          'true');
    });
  });

  group('String 字节构造与 Arrays 复制（审计 §88）', () {
    test('new String(byte[], charset) 按声明字符集解码', () {
      final e = engine();
      // '中文' 的 GBK 字节是 D6 D0 CE C4（有符号 -42 -48 -50 -60）。
      expect(
        e.eval("new Packages.java.lang.String([-42,-48,-50,-60], 'GBK')"
            '.toString()'),
        '中文',
      );
      expect(
        e.eval("new Packages.java.lang.String([-42,-48,-50,-60], 0, 4, 'GBK')"
            '.toString()'),
        '中文',
      );
      // GB2312 是 GBK 的上位别名，同样走宿主解码器。
      expect(
        e.eval("new Packages.java.lang.String([-42,-48], 'GB2312').toString()"),
        '中',
      );
      // 不声明字符集仍按 UTF-8。
      expect(
        e.eval('new Packages.java.lang.String([-28,-72,-83]).toString()'),
        '中',
      );
    });

    test('非法 UTF-8 字节替换 U+FFFD，不产出错字符', () {
      final e = engine();
      expect(
        e.eval('new Packages.java.lang.String([-28,-72]).toString()'),
        '\ufffd',
      );
      expect(
        e.eval('new Packages.java.lang.String([-128]).toString()'),
        '\ufffd',
      );
    });

    test('Arrays.copyOfRange 不把字符串数组折成字节', () {
      final e = engine();
      expect(
        e.eval("Packages.java.util.Arrays.copyOfRange(['a','b','c'],1,3)"
            '.join(",")'),
        'b,c',
      );
      expect(
        e.eval('String(Packages.java.util.Arrays.copyOf([300],2).join(","))'),
        '300,0',
      );
    });

    test('String.replace 是字面量全替换，空目标在首尾插入', () {
      final e = engine();
      expect(
        e.eval("new Packages.java.lang.String('a-b-c').replace('-','+')"),
        'a+b+c',
      );
      expect(
        e.eval("new Packages.java.lang.String('abc').replace('','-')"),
        '-a-b-c-',
      );
    });
  });

  group('org.json 的 NULL 哨兵与 hutool 解码（审计 §89）', () {
    test('put(null) 删键，put(JSONObject.NULL) 保留显式 null', () {
      final e = engine();
      expect(
        e.eval('(function(){var o=new Packages.org.json.JSONObject();'
            'o.put("a",1);o.put("b",Packages.org.json.JSONObject.NULL);'
            'o.put("c",null);return o.toString();})()'),
        '{"a":1,"b":null}',
      );
      expect(
        e.eval('(function(){var o=new Packages.org.json.JSONObject();'
            'o.put("c",null);return String(o.has("c"));})()'),
        'false',
      );
      expect(
        e.eval('(function(){var o=new Packages.org.json.JSONObject();'
            'o.put("b",Packages.org.json.JSONObject.NULL);'
            'return String(o.isNull("b")) + "/" + String(o.get("b")==='
            'Packages.org.json.JSONObject.NULL);})()'),
        'true/true',
      );
    });

    test('hutool Base64.decode 返回字节，decodeStr 返回文本', () {
      final e = engine();
      expect(e.eval("Packages.cn.hutool.core.codec.Base64.decode('5Lit5paH')"
          '.join(",")'), '-28,-72,-83,-26,-106,-121');
      expect(e.eval("Packages.cn.hutool.core.codec.Base64.decodeStr('5Lit5paH')"),
          '中文');
    });
  });

  group('Cipher 的 init 校验与随机 IV（审计 §90）', () {
    test('CBC 加密缺 IV 时自动生成，getIV 可回取并解回明文', () {
      final e = engine();
      final ivLen = e.eval('(function(){'
          'var k=new Packages.javax.crypto.spec.SecretKeySpec('
          '[0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15],"AES");'
          'var c=Packages.javax.crypto.Cipher.getInstance("AES/CBC/PKCS5Padding");'
          'c.init(Packages.javax.crypto.Cipher.ENCRYPT_MODE,k);'
          'globalThis.__cipherIv=c.getIV();'
          'return String(globalThis.__cipherIv.length);})()');
      expect(ivLen, '16');
      final plain = e.eval('(function(){'
          'var k=new Packages.javax.crypto.spec.SecretKeySpec('
          '[0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15],"AES");'
          'var enc=Packages.javax.crypto.Cipher.getInstance("AES/CBC/PKCS5Padding");'
          'enc.init(Packages.javax.crypto.Cipher.ENCRYPT_MODE,k);'
          'var ct=enc.doFinal("中文abc");'
          'var dec=Packages.javax.crypto.Cipher.getInstance("AES/CBC/PKCS5Padding");'
          'dec.init(Packages.javax.crypto.Cipher.DECRYPT_MODE,k,'
          'new Packages.javax.crypto.spec.IvParameterSpec(enc.getIV()));'
          'return new Packages.java.lang.String(dec.doFinal(ct)).toString();'
          '})()');
      expect(plain, '中文abc');
    });

    test('非法密钥长度与缺失 IV 在 init 阶段报 Java 异常类型', () {
      final e = engine();
      expect(
        e.eval('(function(){try{'
            'Packages.javax.crypto.Cipher.getInstance("AES/CBC/PKCS5Padding")'
            '.init(1,new Packages.javax.crypto.spec.SecretKeySpec([1,2,3],"AES"));'
            'return "no";}catch(err){return String(err);}})()'),
        contains('InvalidKeyException'),
      );
      expect(
        e.eval('(function(){try{'
            'var k=new Packages.javax.crypto.spec.SecretKeySpec('
            '[0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15],"AES");'
            'Packages.javax.crypto.Cipher.getInstance("AES/CBC/PKCS5Padding")'
            '.init(Packages.javax.crypto.Cipher.DECRYPT_MODE,k);'
            'return "no";}catch(err){return String(err);}})()'),
        contains('InvalidAlgorithmParameterException'),
      );
    });
  });

  group('GZIP / 字节流 / MessageDigest（审计 §92、§95、§96）', () {
    test('gzip 解出全部成员，尾部 CRC/ISIZE 不符即报错', () {
      final e = engine();
      expect(
        e.eval('(function(){var Z=Packages.cn.hutool.core.util.ZipUtil;'
            'return String(Z.unGzip(Z.gzip("abc").concat(Z.gzip("中文"))).length);'
            '})()'),
        '9',
        reason: '两个成员应按序拼接输出',
      );
      // 改一个数据字节：CRC 失配，不能静默交出损坏明文。
      expect(
        e.eval('(function(){var Z=Packages.cn.hutool.core.util.ZipUtil;'
            'var a=Z.gzip("abcdef");a[16]=a[16]^1;'
            'try{Z.unGzip(a);return "NO_THROW";}catch(err){return String(err);}'
            '})()'),
        contains('CRC mismatch'),
      );
      // 截断的成员是 EOF，不是「解出前半段」。
      expect(
        e.eval('(function(){var Z=Packages.cn.hutool.core.util.ZipUtil;'
            'var a=Z.gzip("abcdef").slice(0,14);'
            'try{Z.unGzip(a);return "NO_THROW";}catch(err){return "CAUGHT";}'
            '})()'),
        'CAUGHT',
      );
    });

    test('ByteArrayOutputStream 按声明字符集解码，越界写抛异常', () {
      final e = engine();
      expect(
        e.eval('(function(){var o=new Packages.java.io.ByteArrayOutputStream();'
            'o.write([65,66]);return o.toString() + "|" + o.toString("UTF-8");'
            '})()'),
        'AB|AB',
      );
      expect(
        e.eval('(function(){var o=new Packages.java.io.ByteArrayOutputStream();'
            'try{o.write([1,2,3],-1,1);return "NO_THROW";}'
            'catch(err){return "CAUGHT";}})()'),
        'CAUGHT',
      );
      expect(
        e.eval('(function(){var o=new Packages.java.io.ByteArrayOutputStream();'
            'try{o.write([1,2,3],1,5);return "NO_THROW";}'
            'catch(err){return "CAUGHT";}})()'),
        'CAUGHT',
      );
    });

    test('ByteArrayInputStream 的越界读与空读契约', () {
      final e = engine();
      expect(
        e.eval('(function(){var i=new Packages.java.io.ByteArrayInputStream([1,2,3]);'
            'var b=[0,0,0,0];var n=i.read(b,0,4);'
            'return n + "|" + i.read(b,0,0) + "|" + i.read(b,0,1);})()'),
        '3|0|-1',
      );
      expect(
        e.eval('(function(){var i=new Packages.java.io.ByteArrayInputStream([1,2,3]);'
            'var b=[0,0,0,0];'
            'try{i.read(b,0,9);return "NO_THROW";}catch(err){return "CAUGHT";}'
            '})()'),
        'CAUGHT',
      );
    });

    test('MessageDigest.getInstance 未知算法在取实例时抛错', () {
      final e = engine();
      expect(
        e.eval('(function(){try{Packages.java.security.MessageDigest'
            '.getInstance("FOO");return "NO_THROW";}'
            'catch(err){return String(err);}})()'),
        contains('NoSuchAlgorithmException'),
      );
      expect(
        e.eval('(function(){var md=Packages.java.security.MessageDigest'
            '.getInstance("MD5");'
            'md.update(new Packages.java.lang.String("abc").getBytes());'
            'return String(md.digest().slice(0,4));})()'),
        '144,1,80,152',
        reason: 'MD5("abc") = 900150983cd24fb0…',
      );
    });
  });
}
