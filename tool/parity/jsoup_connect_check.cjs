// org.jsoup.Jsoup.connect 的请求语义断言（审计 §91）：快捷方法固定方法名、
// GET 上的 data() 拼进查询串、timeout(0) 走 5 分钟上限、负 timeout 抛非法参数。
//
// 用法：node tool/parity/jsoup_connect_check.cjs
// 只读脚本登记的 ajax op（key/超时），不触发真实网络；期望口径取 jsoup 文档。
const fs = require('fs');

for (const f of ['java_ext', 'ctx_ext', 'jsoup_dom']) {
  new Function(fs.readFileSync(`tool/parity/${f}.js`, 'utf8'))();
}

const Jsoup = globalThis.Packages.org.jsoup.Jsoup;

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

// 每次用例前清空 op 记录与调用序号，保证只看本次产生的请求。
function run(fn) {
  globalThis.__javaVars = {};
  globalThis.__syopSeq = 0;
  globalThis.__ajaxCallSeq = null;
  globalThis.__ajaxCache = null;
  let error = '';
  try {
    fn(Jsoup);
  } catch (e) {
    error = String(e);
  }
  const ops = [];
  for (const k of Object.keys(globalThis.__javaVars)) {
    if (!k.startsWith('__syop_')) continue;
    ops.push({ n: +k.slice(7), ...JSON.parse(globalThis.__javaVars[k]) });
  }
  ops.sort((a, b) => a.n - b.n);
  return {ops, error};
}

// post() 无数据也必须发 POST（旧实现按 data 推断成 GET）。
let r = run((J) => J.connect('https://e.invalid/p').post());
eq('post() 无数据仍声明 POST', r.ops[0].a.indexOf('"method":"POST"') >= 0, true);
eq('post() 只发一条请求', r.ops.length, 1);

// method('POST') 后调 get()：jsoup 的快捷方法覆盖先前设置。
r = run((J) => J.connect('https://e.invalid/g').method('POST').get());
eq('get() 覆盖 method("POST")', r.ops[0].a.indexOf('"method"'), -1);

// get() 上的 data() 拼进查询串（jsoup 的 get 语义）。
r = run((J) => J.connect('https://e.invalid/s').data('q', 'a b').get());
eq('get() 带 data 拼查询串',
  r.ops[0].a.startsWith('https://e.invalid/s?q=a+b,'), true);
eq('get() 带 data 不写 method', r.ops[0].a.indexOf('"method"'), -1);

// 已有查询串时用 & 续接，不产生第二个 ?。
r = run((J) => J.connect('https://e.invalid/s?x=1').data('q', '2').get());
eq('已有查询串补 &', r.ops[0].a.startsWith('https://e.invalid/s?x=1&q=2,'), true);

// 未显式方法：历史兼容仍按 data 推断 POST（超集不变）。
r = run((J) => J.connect('https://e.invalid/d').data('q', '1').execute());
eq('未指定方法 + data → POST 体', r.ops[0].a.indexOf('||POST||q=1') >= 0, true);

// post() 带 data：POST 体走组合键。
r = run((J) => J.connect('https://e.invalid/p2').data('q', '1').post());
eq('post() 带 data 走 POST 体', r.ops[0].a.indexOf('||POST||q=1') >= 0, true);

// timeout 映射：缺省 30s、显式值原样、0 走 5 分钟上限。
r = run((J) => J.connect('https://e.invalid/t0').execute());
eq('缺省超时 30000', r.ops[0].b, '30000');
r = run((J) => J.connect('https://e.invalid/t1').timeout(5000).execute());
eq('显式超时原样', r.ops[0].b, '5000');
r = run((J) => J.connect('https://e.invalid/t2').timeout(0).execute());
eq('timeout(0) 走 5 分钟上限', r.ops[0].b, '300000');

// 负 timeout 是非法参数，getInstance 阶段就该抛（不是静默沿用缺省）。
r = run((J) => J.connect('https://e.invalid/neg').timeout(-1).execute());
eq('timeout(-1) 抛 IllegalArgumentException',
  r.error.indexOf('IllegalArgumentException') >= 0, true);
eq('timeout(-1) 不发请求', r.ops.length, 0);

console.log(`cases=${total} fail=${fail}`);
process.exit(fail ? 1 : 0);
