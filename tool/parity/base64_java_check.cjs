// java.util.Base64 编码器语义断言（审计 §72.3.2）。
// 期望口径取 Java 8 `Base64.Encoder`：
// - getEncoder()/getUrlEncoder() 保留 `=`；只有 withoutPadding() 去填充；
// - withoutPadding() 返回新实例（原 encoder 不变）；
// - getMimeEncoder() 标准字母表 + 保留填充 + 每 76 字符插 `\r\n`（行间插入）。
const fs = require('fs');

new Function(fs.readFileSync('tool/parity/java_ext.js', 'utf8'))();
const B64 = globalThis.Packages.java.util.Base64;

let fail = 0;
let total = 0;
function eq(name, got, want) {
  total++;
  if (got !== want) {
    fail++;
    console.log(`FAIL ${name}\n  got =${JSON.stringify(got)}\n  want=${JSON.stringify(want)}`);
  }
}

// 2 字节输入 → 1 个填充符；3 字节 → 无填充。
const twoBytes = [0x61, 0x62]; // 'ab'
const threeBytes = [0x61, 0x62, 0x63]; // 'abc'
// 0xfb 0xff → basic `+/8=`（同时覆盖 `+` `/` 与填充）。
const urlChars = [0xfb, 0xff];

function javaBytes(text) {
  const out = [];
  for (const ch of Buffer.from(text, 'utf8')) out.push(ch);
  return out;
}

eq('getEncoder 保留填充', B64.getEncoder().encodeToString(twoBytes), 'YWI=');
eq('getEncoder.withoutPadding 去填充',
    B64.getEncoder().withoutPadding().encodeToString(twoBytes), 'YWI');
eq('withoutPadding 不改原实例',
    (function () {
      const e = B64.getEncoder();
      e.withoutPadding();
      return e.encodeToString(twoBytes);
    })(), 'YWI=');
eq('getUrlEncoder 保留填充',
    B64.getUrlEncoder().encodeToString(urlChars), '-_8=');
eq('getUrlEncoder 用 URL 字母表',
    /^[A-Za-z0-9_-]+=*$/.test(B64.getUrlEncoder().encodeToString(urlChars)), true);
eq('getUrlEncoder.withoutPadding 去填充',
    B64.getUrlEncoder().withoutPadding().encodeToString(twoBytes), 'YWI');
eq('getEncoder 无填充输入不变', B64.getEncoder().encodeToString(threeBytes), 'YWJj');
eq('encode() 返回字节数组',
    B64.getEncoder().encode(threeBytes).map((b) => b & 0xff).join(','),
    '89,87,74,106');

// MIME：57 字节 → 76 字符，第 58 字节起换行。
const longBytes = new Array(60).fill(0x61);
const mime = B64.getMimeEncoder().encodeToString(longBytes);
const mimeLines = mime.split('\r\n');
eq('MIME 使用 \\r\\n 分行', mime.indexOf('\r\n') > 0, true);
eq('MIME 首行 76 字符', mimeLines[0].length, 76);
eq('MIME 恰好两行', mimeLines.length, 2);
eq('MIME 末尾不加分隔符', mime.endsWith('\r\n'), false);
eq('MIME 行宽/分隔符可定制',
    B64.getMimeEncoder(20, [10]).encodeToString(longBytes).indexOf('\n') > 0, true);
eq('MIME withoutPadding 保留换行',
    B64.getMimeEncoder().withoutPadding().encodeToString(longBytes).indexOf('\r\n') > 0,
    true);

// 解码重载：`decode(byte[])` 把 ASCII 字节当 base64 文本（不能读成 `89,87...`）。
const asciiYwi = Buffer.from('YWI=', 'ascii').toJSON().data; // [89,87,73,61]
eq('getDecoder 接受 byte[] 入参',
    B64.getDecoder().decode(asciiYwi).map((b) => b & 0xff).join(','), '97,98');
eq('getDecoder.decode(String) 一致',
    B64.getDecoder().decode('YWI=').map((b) => b & 0xff).join(','), '97,98');
eq('AndroidBase64.decode 接受 byte[] 入参',
    globalThis.Packages.android.util.Base64.decode(asciiYwi, 0)
        .map((b) => b & 0xff).join(','), '97,98');
eq('getMimeDecoder 忽略换行',
    B64.getMimeDecoder().decode('YWJj\r\nZGVm').length, 6);

console.log(`cases=${total} fail=${fail}`);
process.exit(fail ? 1 : 0);
