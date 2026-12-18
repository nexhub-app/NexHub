// java.math.BigInteger / java.util.Map / java.lang.System / java.lang.String /
// okhttp3 垫片的值语义断言（审计 §79–§82、§86）。
// 期望口径一律取 JDK / OkHttp 文档，不写死实现细节。
const fs = require('fs');

new Function(fs.readFileSync('tool/parity/java_ext.js', 'utf8'))();

const P = globalThis.Packages;
const BI = P.java.math.BigInteger;
const JMap = P.java.util.LinkedHashMap;
const Sys = P.java.lang.System;
const JString = P.java.lang.String;
const SDF = P.java.text.SimpleDateFormat;
const JDate = P.java.util.Date;
const BAOS = P.java.io.ByteArrayOutputStream;
const BAIS = P.java.io.ByteArrayInputStream;
const MessageDigest = P.java.security.MessageDigest;
const ZipUtil = P.cn.hutool.core.util.ZipUtil;

let fail = 0;
let total = 0;
function eq(name, got, want) {
  total++;
  const a = JSON.stringify(got);
  const b = JSON.stringify(want);
  if (a !== b) {
    fail++;
    console.log(`FAIL ${name}\n  got =${a}\n  want=${b}`);
  }
}
function throws(fn) {
  try { fn(); return false; } catch (e) { return true; }
}

// ── §79 BigInteger ──
// `new BigInteger(byte[])` 按二补码解释。
eq('byte[] 最高位为 1 = 负数', new BI([0x80]).toString(), '-128');
eq('byte[] 全 1 = -1', new BI([0xff]).toString(), '-1');
eq('byte[] 前导 0 仍为负数', new BI([0xff, 0x7f]).toString(), '-129');
eq('byte[] 正数', new BI([0x00, 0x80]).toString(), '128');
eq('byte[] 空数组为 0', new BI([]).toString(), '0');
eq('byte[] 往返 toByteArray', new BI(new BI('-256').toByteArray()).toString(), '-256');

// longValue / intValue 取二补码低位。
eq('longValue 低 64 位', new BI('1234567890123').longValue(), 1234567890123);
eq('longValue 负数', new BI('-42').longValue(), -42);
eq('longValue 不截到 32 位', new BI('4294967301').longValue(), 4294967301);
eq('intValue 32 位回绕', new BI('4294967295').intValue(), -1);
eq('intValue 小于 2^31', new BI('2147483647').intValue(), 2147483647);

// toByteArray：整体二补码最小表示。
eq('toByteArray -256', new BI('-256').toByteArray(), [-1, 0]);
eq('toByteArray -1', new BI('-1').toByteArray(), [-1]);
eq('toByteArray -128', new BI('-128').toByteArray(), [-128]);
eq('toByteArray 128', new BI('128').toByteArray(), [0, -128]);
eq('toByteArray 255', new BI('255').toByteArray(), [0, -1]);
eq('toByteArray 0', new BI('0').toByteArray(), [0]);

// ── §80 Map.getOrDefault ──
const m = new JMap();
m.put('k', null);
eq('getOrDefault present-null 返回 null', m.getOrDefault('k', 'fb'), null);
eq('getOrDefault 缺键返回默认', m.getOrDefault('none', 'fb'), 'fb');
m.put('v', 'x');
eq('getOrDefault 有值', m.getOrDefault('v', 'fb'), 'x');

// ── §81 String null 契约 ──
eq('equals(null) 为 false', new JString('').equals(null), false);
eq('equalsIgnoreCase(null) 为 false', new JString('a').equalsIgnoreCase(null), false);
eq('contains(null) 抛错', throws(() => new JString('a').contains(null)), true);
eq('indexOf(null) 抛错', throws(() => new JString('a').indexOf(null)), true);
eq('contains 正常', new JString('abc').contains('b'), true);

// ── §82 System ──
eq('arraycopy 正常复制', (function () {
  const src = [1, 2, 3, 4];
  const dst = [0, 0, 0, 0];
  Sys.arraycopy(src, 1, dst, 2, 2);
  return dst;
})(), [0, 0, 2, 3]);
eq('arraycopy 越界抛错', throws(() => Sys.arraycopy([1, 2], 0, [0, 0], 0, 3)), true);
eq('arraycopy 负索引抛错', throws(() => Sys.arraycopy([1, 2], -1, [0, 0], 0, 1)), true);
eq('arraycopy null 抛错', throws(() => Sys.arraycopy(null, 0, [0], 0, 0)), true);
const n1 = Sys.nanoTime();
const n2 = Sys.nanoTime();
eq('nanoTime 非递减', n2 >= n1, true);
eq('nanoTime 与墙钟无固定关系', Math.abs(n1 - Date.now() * 1e6) > 1e6, true);

// ── §80 / §86 okhttp 垫片 ──
const Ok = P.okhttp3;
let capturedKey = '';
let connectShouldFail = false;
globalThis.java.connect = function (key) {
  if (connectShouldFail) throw new Error('java.io.IOException: boom');
  capturedKey = key;
  return {
    code: function () { return 200; },
    isSuccessful: function () { return true; },
    message: function () { return 'OK'; },
    header: function () { return ''; },
    headers: function () { return {}; },
    body: function () { return 'BODY'; },
  };
};

// get() / head() 清空已设置的 body。
eq('get 清空 body', (function () {
  const r = new Ok.Request.Builder().url('https://x.test/a')
      .post(Ok.RequestBody.create('a=1')).get().build();
  return r.__method + '|' + String(r.__body);
})(), 'GET|null');
eq('head 清空 body', (function () {
  const r = new Ok.Request.Builder().url('https://x.test/a')
      .post(Ok.RequestBody.create('a=1')).head().build();
  return r.__method + '|' + String(r.__body);
})(), 'HEAD|null');

// 已有 URL 选项是宽松 JSON 时也要合并 method/body（不能整段丢掉）。
capturedKey = '';
new Ok.OkHttpClient().newCall(
  new Ok.Request.Builder()
    .url("https://x.test/api,{headers:{'X-A':'1'}}")
    .post(Ok.RequestBody.create('a=1'))
    .build()).execute();
eq('宽松 URL 选项不丢 method', /"method":"POST"/.test(capturedKey), true);
eq('宽松 URL 选项不丢 body', /a=1/.test(capturedKey), true);
eq('宽松 URL 选项保留原有键', /X-A/.test(capturedKey), true);

// enqueue：只实现 onFailure 的对象在失败时也必须收到回调。
connectShouldFail = true;
eq('onFailure-only 收到回调', (function () {
  let called = false;
  const r = new Ok.Request.Builder().url('https://x.test/f').build();
  new Ok.OkHttpClient().newCall(r).enqueue({
    onFailure: function () { called = true; },
  });
  return called;
})(), true);
eq('onFailure-only 不抛给脚本', (function () {
  try {
    const r = new Ok.Request.Builder().url('https://x.test/f').build();
    new Ok.OkHttpClient().newCall(r).enqueue({ onFailure: function () {} });
    return 'no-throw';
  } catch (e) {
    return 'threw';
  }
})(), 'no-throw');
connectShouldFail = false;
eq('onResponse 正常回调', (function () {
  let body = '';
  const r = new Ok.Request.Builder().url('https://x.test/ok').build();
  new Ok.OkHttpClient().newCall(r).enqueue({
    onResponse: function (call, res) { body = res.body().string(); },
  });
  return body;
})(), 'BODY');

// ── §78 附带：z 与 timeFormatUTC 的默认口径不互相污染 ──
globalThis.__syTzName = 'CST';
eq('SimpleDateFormat 用设备名', new SDF('z').format(new JDate(1700000000000)), 'CST');
const tfuc = P.java ? globalThis.java.timeFormatUTC : null;
if (tfuc) {
  eq('timeFormatUTC 仍输出 UTC', /^(UTC|协调世界时)$/.test(
    tfuc(1700000000000, 'z', 8 * 3600 * 1000)), true);
}
delete globalThis.__syTzName;

// ── §88 String 字节构造 / Arrays 复制口径 / replace ──
const JA = P.java.util.Arrays;

// String(byte[])：UTF-8 解码，非法/截断字节替换 U+FFFD（Java 默认解码器）。
eq('String(byte[]) UTF-8', new JString([0xe4, 0xb8, 0xad]).toString(), '中');
eq('String(byte[]) 截断替换', new JString([0xe4, 0xb8]).toString(), '\ufffd');
eq('String(byte[]) 非法首字节替换', new JString([0x80]).toString(), '\ufffd');
// String(byte[], off, len)：只取区间。
eq('String(byte[],off,len) 区间',
  new JString([1, 2, 3, 4, 5], 1, 3).toString(), '\u0002\u0003\u0004');
eq('String(byte[],off,len) 越界抛错',
  throws(() => new JString([1, 2], 1, 5)), true);

// replace：Java 是字面量全替换；空目标在首尾与字符间插入；两个参数 null 抛错。
eq('replace 全替换', new JString('a-b-c').replace('-', '+'), 'a+b+c');
eq('replace 空目标', new JString('abc').replace('', '-'), '-a-b-c-');
eq('replace null 目标抛错', throws(() => new JString('a').replace(null, 'x')), true);
eq('replace null 替换值抛错', throws(() => new JString('a').replace('a', null)), true);

// Arrays.copyOf / copyOfRange：非字节数组按元素复制，不折叠成字节。
eq('copyOfRange 字符串数组', JA.copyOfRange(['a', 'b', 'c'], 1, 3), ['b', 'c']);
eq('copyOfRange 越界补 null', JA.copyOfRange(['a'], 0, 2), ['a', null]);
eq('copyOf 大整数不被截断', JA.copyOf([300], 2), [300, 0]);
eq('copyOf 数值补 0', JA.copyOf([1, 2], 4), [1, 2, 0, 0]);
eq('copyOfRange 字节域保持有符号', JA.copyOfRange([-42, -48], 0, 3), [-42, -48, 0]);
eq('copyOfRange 字符串入参按字节', JA.copyOfRange('abcd', 1, 3), ['b', 'c']);

// ── §89 org.json 的 NULL 哨兵与 put(null) ──
const JO = P.org.json.JSONObject;
const JArr = P.org.json.JSONArray;
const jo = new JO();
jo.put('a', 1);
jo.put('b', JO.NULL);   // 显式 null：字段保留
jo.put('c', null);      // Java：删键
eq('NULL 哨兵保留字段', jo.toString(), '{"a":1,"b":null}');
eq('put(null) 删键', jo.has('c'), false);
eq('has 看到 NULL 字段', jo.has('b'), true);
eq('isNull 认哨兵', jo.isNull('b'), true);
eq('get 返回哨兵', jo.get('b') === JO.NULL, true);
eq('getString 哨兵为 "null"', jo.getString('b'), 'null');
eq('optString 哨兵为 "null"', jo.optString('b', 'fb'), 'null');
eq('哨兵不当 JSONObject', jo.optJSONObject('b'), null);
eq('哨兵不对 getJSONObject 放行',
  throws(() => jo.getJSONObject('b')), true);
const jarr = new JArr();
jarr.put(JO.NULL);
jarr.put('x');
eq('数组里的哨兵', jarr.toString(), '[null,"x"]');
eq('嵌套哨兵', new JO({ k: [JO.NULL, 1] }).toString(), '{"k":[null,1]}');

// ── §89 hutool Base64.decode 返回字节 ──
const HB = P.cn.hutool.core.codec.Base64;
// 5Lit5paH = 「中文」的 UTF-8 字节，有符号 -28,-72,-83,-26,-106,-121
eq('hutool decode 返回字节', HB.decode('5Lit5paH'), [-28, -72, -83, -26, -106, -121]);
eq('hutool decodeStr 返回文本', HB.decodeStr('5Lit5paH'), '中文');

// ── §90 javax.crypto.Cipher 的 init 校验与随机 IV ──
const Cipher = P.javax.crypto.Cipher;
const SecretKeySpec = P.javax.crypto.spec.SecretKeySpec;
const IvParameterSpec = P.javax.crypto.spec.IvParameterSpec;
const JB64 = P.java.util.Base64;
const aesKey = (bytes) => new SecretKeySpec(
  bytes.map((b) => (b > 127 ? b - 256 : b)), 'AES');
const k16 = aesKey(Array.from({ length: 16 }, (_, i) => i));

const encCbc = Cipher.getInstance('AES/CBC/PKCS5Padding');
encCbc.init(Cipher.ENCRYPT_MODE, k16);
const autoIv = encCbc.getIV();
eq('加密缺 IV 时自动生成 16 字节', autoIv.length, 16);
const ctCbc = encCbc.doFinal('中文abc');
const decCbc = Cipher.getInstance('AES/CBC/PKCS5Padding');
decCbc.init(Cipher.DECRYPT_MODE, k16, new IvParameterSpec(autoIv));
eq('随机 IV 可解回明文', new JString(decCbc.doFinal(ctCbc)).toString(), '中文abc');

eq('AES 非法密钥长度抛 InvalidKeyException', throws(() =>
  Cipher.getInstance('AES/CBC/PKCS5Padding')
    .init(Cipher.ENCRYPT_MODE, aesKey([1, 2, 3]))), true);
eq('解密缺 IV 抛 InvalidAlgorithmParameterException', throws(() =>
  Cipher.getInstance('AES/CBC/PKCS5Padding')
    .init(Cipher.DECRYPT_MODE, k16)), true);
eq('IV 长度不符抛 InvalidAlgorithmParameterException', throws(() =>
  Cipher.getInstance('AES/CBC/PKCS5Padding')
    .init(Cipher.ENCRYPT_MODE, k16, new IvParameterSpec([1, 2, 3]))), true);
eq('GCM 缺 IV 抛 InvalidAlgorithmParameterException', throws(() =>
  Cipher.getInstance('AES/GCM/NoPadding')
    .init(Cipher.ENCRYPT_MODE, k16)), true);

const ecb = Cipher.getInstance('AES/ECB/PKCS5Padding');
ecb.init(Cipher.ENCRYPT_MODE, k16);
eq('ECB 无 IV', ecb.getIV(), null);
eq('ECB 仍可加密', ecb.doFinal('abc').length, 16);

// ── §92 Gson 解析结果带 Map 方法（属性访问保留）──
const Gson = P.com.google.gson.Gson;
const JsonParser = P.com.google.gson.JsonParser;
const gson = new Gson();
const go = gson.fromJson('{"a":{"b":1},"n":2,"nil":null}');
eq('gson get', go.get('n'), 2);
eq('gson 嵌套 get', go.get('a').get('b'), 1);
eq('gson size', go.size(), 3);
eq('gson containsKey', go.containsKey('n'), true);
eq('gson 缺失返回 null', go.get('zz'), null);
eq('gson getOrDefault', go.getOrDefault('zz', 'D'), 'D');
eq('gson present-null 返回 null', go.getOrDefault('nil', 'D'), null);
eq('gson keySet', go.keySet(), ['a', 'n', 'nil']);
eq('gson entrySet', go.entrySet().map((e) => e.getKey() + '=' + e.getValue()),
  ['a=[object Object]', 'n=2', 'nil=null']);
eq('gson 属性访问保留', go.a.b, 1);
eq('gson 方法不可枚举', Object.keys(go), ['a', 'n', 'nil']);
eq('gson 序列化不受方法影响', JSON.stringify(go), '{"a":{"b":1},"n":2,"nil":null}');
eq('gson 数组仍为数组', Array.isArray(gson.fromJson('[{"x":1}]')), true);
eq('gson 数组元素也带 get', gson.fromJson('[{"x":1}]')[0].get('x'), 1);
eq('gson 标量直返', gson.fromJson('5'), 5);
eq('JsonParser.parseString 同口径', JsonParser.parseString('{"k":2}').get('k'), 2);
eq('字段名撞 get 时数据优先', gson.fromJson('{"get":"v"}').get, 'v');

// ── §92 GZIP：尾部 CRC/ISIZE 校验与多成员拼接 ──
const gz = ZipUtil.gzip('abc');
eq('gzip 往返', ZipUtil.unGzip(gz), [97, 98, 99]);
const gz2 = ZipUtil.gzip('中文');
eq('多成员拼接输出', ZipUtil.unGzip(Array.from(gz).concat(Array.from(gz2))).length,
  3 + 6);
const crcBad = Array.from(gz);
crcBad[16] = (crcBad[16] & 0xff) ^ 0x01;
eq('CRC 失配抛 ZipException', throws(() => ZipUtil.unGzip(crcBad)), true);
const sizeBad = Array.from(gz);
sizeBad[sizeBad.length - 1] = (sizeBad[sizeBad.length - 1] & 0xff) ^ 0x01;
eq('ISIZE 失配抛 ZipException', throws(() => ZipUtil.unGzip(sizeBad)), true);
eq('截断成员抛 EOF', throws(() => ZipUtil.unGzip(Array.from(gz).slice(0, 14))),
  true);
eq('非 gzip 抛 ZipException', throws(() => ZipUtil.unGzip([1, 2, 3])), true);

// ── §95 字节流：越界校验与字符集入口 ──
const bos = new BAOS();
bos.write([0x41, 0x42]);
eq('BAOS 写入与 size', [bos.toString(), bos.size()], ['AB', 2]);
eq('BAOS 负偏移抛 IndexOutOfBounds',
  throws(() => bos.write([1, 2, 3], -1, 1)), true);
eq('BAOS 超长抛 IndexOutOfBounds',
  throws(() => bos.write([1, 2, 3], 1, 5)), true);
eq('BAOS 空写不抛', throws(() => bos.write([1, 2, 3], 3, 0)), false);
eq('BAOS toByteArray 有符号口径', bos.toByteArray(), [65, 66]);
const bis = new BAIS([1, 2, 3]);
const rbuf = [0, 0, 0, 0];
eq('BAIS 读取返回实际长度', bis.read(rbuf, 0, 4), 3);
eq('BAIS 越界抛 IndexOutOfBounds', throws(() => bis.read(rbuf, 0, 9)), true);
eq('BAIS 负长度抛 IndexOutOfBounds', throws(() => bis.read(rbuf, -1, 1)), true);
eq('BAIS 读 0 长度返回 0（EOF 也是 0）', bis.read(rbuf, 0, 0), 0);
eq('BAIS EOF 返回 -1', bis.read(rbuf, 0, 1), -1);

// ── §96 MessageDigest.getInstance 未知算法即抛 ──
function mdError(fn) {
  try { fn(); return ''; } catch (e) { return String(e); }
}
eq('MessageDigest 未知算法抛 NoSuchAlgorithmException',
  mdError(() => MessageDigest.getInstance('FOO')).indexOf(
    'NoSuchAlgorithmException') >= 0, true);
eq('MessageDigest.getInstance(null) 抛 NoSuchAlgorithmException',
  mdError(() => MessageDigest.getInstance(null)).indexOf(
    'NoSuchAlgorithmException') >= 0, true);
eq('MessageDigest MD5 摘要', (() => {
  const md = MessageDigest.getInstance('MD5');
  md.update(new JString('abc').getBytes());
  return md.digest().slice(0, 4).map((b) => b & 0xff);
})(), [0x90, 0x01, 0x50, 0x98]);
eq('MessageDigest getAlgorithm 原样返回',
  MessageDigest.getInstance('SHA-256').getAlgorithm(), 'SHA-256');

// ── §111 java.* 字节转文本：非法/截断 UTF-8 替换 U+FFFD（Java new String 口径） ──
const JV = globalThis.java;
const cps = (str) => str.split('').map((ch) => ch.charCodeAt(0));
eq('bytesToStr 截断序列 → U+FFFD + 后续字节',
  cps(JV.bytesToStr([0xC3, 0x28])), [0xFFFD, 0x28]);
eq('base64Decode 非法 UTF-8 → U+FFFD + 后续',
  cps(JV.base64Decode('wyg=')), [0xFFFD, 40]);
eq('hexDecodeToString 截断 UTF-8 → U+FFFD',
  cps(JV.hexDecodeToString('E4B8')), [0xFFFD]);
// 合法 UTF-8 不受影响。
eq('bytesToStr 合法 UTF-8 原样', JV.bytesToStr([0xE4, 0xB8, 0xAD]), '中');
eq('base64Decode 合法 UTF-8 原样', JV.base64Decode('5Lit'), '中');

// ── §115 SymmetricCrypto.encryptStr：加密字节按 UTF-8 解为文本，非法序列替换 ──
const sc = JV.createSymmetricCrypto('AES/ECB/NoPadding', '0123456789abcdef');
eq('encryptStr 加密字节非法 UTF-8 替换 U+FFFD',
  cps(sc.encryptStr('1234567890abcdef')),
  [70, 26, 95, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 113, 53,
    0xFFFD, 0xFFFD, 1, 119, 0xFFFD, 78, 0xFFFD]);

// ── §119.3.7 AES 解密先解码密文再校验 IV：非法密文抛解码异常 ──
let ivOrderMsg = '';
try {
  JV.aesDecodeToString('!!!', '0123456789abcdef', 'AES/CBC/PKCS5Padding', 'short');
} catch (e) {
  ivOrderMsg = String(e && e.message || e);
}
eq('无效 IV + 非法密文暴露解码异常',
  ivOrderMsg.indexOf('密文') >= 0, true);

console.log(`cases=${total} fail=${fail}`);
process.exit(fail ? 1 : 0);
