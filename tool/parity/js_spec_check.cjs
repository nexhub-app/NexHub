// java.* 宿主 API 语义断言：按 `js_spec.json` 逐条求值比对。
// 期望值取基准实现（JsExtensions / EncoderUtils / MD5Utils / CacheManager）口径。
const fs = require('fs');

globalThis.__javaVars = {};
globalThis.__javaLogs = [];
globalThis.__javaToasts = [];
globalThis.__javaDeleted = [];
new Function(fs.readFileSync('tool/parity/jsoup_dom.js', 'utf8'))();
new Function(fs.readFileSync('tool/parity/java_ext.js', 'utf8'))();

const cases = JSON.parse(fs.readFileSync('tool/parity/js_spec.json', 'utf8'));
let fail = 0;
for (const c of cases) {
  let got;
  let threw = false;
  try {
    got = new Function('return (' + c.expr + ')')();
  } catch (e) {
    threw = true;
    got = 'THROW:' + e.message;
  }
  const ok = c.throws ? threw : String(got) === String(c.expect);
  if (!ok) {
    fail++;
    console.log(
      `FAIL ${c.id} -> ${JSON.stringify(String(got))}` +
        (c.throws ? ' (want throw)' : ` (want ${JSON.stringify(String(c.expect))})`)
    );
  }
}
console.log(`cases=${cases.length} fail=${fail}`);
process.exit(fail ? 1 : 0);
