// java.text.SimpleDateFormat 语义断言（审计 §74.3.2）。
// 期望口径取 JDK：字段宽度 = 模式里连续字母个数且最少位数 1（`M` → `9`、
// `MM` → `09`、`S` → `7`、`SSS` → `007`）；`E`/`a`/`z` 等字段要出真实值，
// 不是把模式原样吐出。断言全部与时区无关（用相对比较，不写死绝对时间）。
const fs = require('fs');

new Function(fs.readFileSync('tool/parity/java_ext.js', 'utf8'))();

const SDF = globalThis.Packages.java.text.SimpleDateFormat;
const JDate = globalThis.Packages.java.util.Date;

const when = new JDate(1700000000000);
function fmt(pattern) {
  return new SDF(pattern).format(when);
}

let fail = 0;
let total = 0;
function eq(name, got, want) {
  total++;
  if (got !== want) {
    fail++;
    console.log(`FAIL ${name}\n  got =${JSON.stringify(got)}\n  want=${JSON.stringify(want)}`);
  }
}

// 数字字段：单字母不补零、双字母补零。
for (const pair of [['M', 'MM'], ['d', 'dd'], ['H', 'HH'], ['m', 'mm'], ['s', 'ss']]) {
  const short = fmt(pair[0]);
  const long = fmt(pair[1]);
  eq(`${pair[0]} 不补零`, short, String(Number(long)));
  eq(`${pair[1]} 两位`, long.length, 2);
}
eq('S 不补零', fmt('S'), String(Number(fmt('SSS'))));
eq('SSS 三位', fmt('SSS').length, 3);
eq('h 十二小时制', Number(fmt('h')) >= 1 && Number(fmt('h')) <= 12, true);

// 文本字段：必须出真实值（zh_CN 下 `E`=周X、`EEEE`=星期X，与 JDK 一致）。
eq('E 出星期', /^(周|星期)[日一二三四五六]$/.test(fmt('E')), true);
eq('EEEE 出完整星期', /^星期[日一二三四五六]$/.test(fmt('EEEE')), true);
eq('a 出上下午', /^(上午|下午)$/.test(fmt('a')), true);
// 时区字段：Java 输出设备默认时区的显示名（宿主经 `__syTzName` 注入），
// 取不到时按偏移拼 `GMT+08:00`（审计 §78）。
eq('z 无注入时按偏移/UTC', /^(UTC|GMT[+-]\d{2}:\d{2})$/.test(fmt('z')), true);
globalThis.__syTzName = 'CST';
eq('z 用设备时区名', fmt('z'), 'CST');
eq('zzzz 同设备时区名', fmt('zzzz'), 'CST');
delete globalThis.__syTzName;

// 引号字面量。
eq('引号段按字面量', fmt("yyyy'年'MM'月'"), fmt('yyyy') + '年' + fmt('MM') + '月');

// 入参：Date 实例与毫秒数等价；applyPattern 改模式。
eq('毫秒数与 Date 等价', new SDF('yyyyMMdd').format(when.getTime()), fmt('yyyyMMdd'));
eq('applyPattern 生效', (function () {
  const f = new SDF('yyyy');
  f.applyPattern('MM');
  return f.format(when) === fmt('MM');
})(), true);

// `new Date(String)`：ISO 零点（epoch 0）是合法结果，不能回落当前时间。
eq('epoch 0 构造', new JDate('1970-01-01T00:00:00Z').getTime(), 0);
eq('不可解析串回落当前时间',
  Math.abs(new JDate('not-a-date').getTime() - Date.now()) < 60000, true);

// `Date.toString()`：JDK 格式 `EEE MMM dd HH:mm:ss zzz yyyy`，英文缩写 + 本地时间。
globalThis.__syTzName = 'CST';
eq('Date.toString 时区名', /\bCST\b/.test(new JDate(when.getTime()).toString()), true);
eq('Date.toString 英文星期/月份',
  /^(Sun|Mon|Tue|Wed|Thu|Fri|Sat) (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) \d{2} \d{2}:\d{2}:\d{2} \S+ \d{4}$/
    .test(new JDate(when.getTime()).toString()), true);
delete globalThis.__syTzName;

// `before/after(null)` 抛 NPE（审计 §81）。
function throws(fn) { try { fn(); return false; } catch (e) { return true; } }
eq('before(null) 抛错', throws(() => new JDate(0).before(null)), true);
eq('after(null) 抛错', throws(() => new JDate(0).after(null)), true);
eq('before 正常比较', new JDate(1).before(new JDate(2)), true);

console.log(`cases=${total} fail=${fail}`);
process.exit(fail ? 1 : 0);
