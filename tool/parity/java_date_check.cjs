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
eq('z 出时区名', /^(UTC|协调世界时)$/.test(fmt('z')), true);

// 引号字面量。
eq('引号段按字面量', fmt("yyyy'年'MM'月'"), fmt('yyyy') + '年' + fmt('MM') + '月');

// 入参：Date 实例与毫秒数等价；applyPattern 改模式。
eq('毫秒数与 Date 等价', new SDF('yyyyMMdd').format(when.getTime()), fmt('yyyyMMdd'));
eq('applyPattern 生效', (function () {
  const f = new SDF('yyyy');
  f.applyPattern('MM');
  return f.format(when) === fmt('MM');
})(), true);

console.log(`cases=${total} fail=${fail}`);
process.exit(fail ? 1 : 0);
