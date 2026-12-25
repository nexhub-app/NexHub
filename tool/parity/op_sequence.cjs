// 重放协议诊断 + 断言：跑一段合成脚本，打印 JS 侧登记的 op 序列。
//
// 用法：node tool/parity/op_sequence.cjs
// 断言三件事（RJ02）：
//   1. 每条 op 都带跨类别单调序号 `n`（宿主分段结算的唯一依据）；
//   2. 跨类别调用（webView → ajax）在 JS 侧不重排；
//   3. 同一 URL 的多次 java.ajax 不被合并（`||DUP||n` 拆键）。
// 任一条不满足 → 打印差异并以退出码 1 结束。
const fs = require('fs');

globalThis.__javaVars = {};
globalThis.__javaLogs = [];
globalThis.__javaToasts = [];
new Function(fs.readFileSync('tool/parity/java_ext.js', 'utf8'))();
new Function(fs.readFileSync('tool/parity/ctx_ext.js', 'utf8'))();
new Function(fs.readFileSync('tool/parity/jsoup_dom.js', 'utf8'))();

const cases = [
  {
    name: '同 URL 两次 ajax',
    src: `
      java.ajax('https://e.invalid/a');
      java.ajax('https://e.invalid/a');
    `,
    expectOps: ['ajax', 'ajax'],
  },
  {
    name: '不同 URL 两次 ajax',
    src: `
      java.ajax('https://e.invalid/a');
      java.ajax('https://e.invalid/b');
    `,
    expectOps: ['ajax', 'ajax'],
  },
  {
    name: 'webview 后再 ajax',
    src: `
      java.webView('https://e.invalid/w', null);
      java.ajax('https://e.invalid/a');
    `,
    expectOps: ['webview', 'ajax'],
  },
  {
    name: 'ajax → cache.put → ajax',
    src: `
      java.ajax('https://e.invalid/a');
      cache.put('k', 'v');
      java.ajax('https://e.invalid/b');
    `,
    expectOps: ['ajax', 'cachePut', 'ajax'],
  },
  {
    name: 'ajax → queryTTF(URL 字体) → ajax（syOp 与 syJavaOp 混用）',
    src: `
      java.ajax('https://e.invalid/a');
      java.queryTTF('https://e.invalid/f.ttf');
      java.ajax('https://e.invalid/b');
    `,
    expectOps: ['ajax', 'ajaxBytes', 'ajax'],
  },
  {
    name: 'startBrowserAwait 后再 ajax',
    src: `
      java.startBrowserAwait('https://e.invalid/ba', 't', false);
      java.ajax('https://e.invalid/a');
    `,
    expectOps: ['browserAwait', 'ajax'],
  },
];

function drainOps() {
  const vars = globalThis.__javaVars || {};
  const ops = [];
  for (const k of Object.keys(vars)) {
    if (!k.startsWith('__syop_')) continue;
    try {
      ops.push(JSON.parse(vars[k]));
    } catch (_) {}
  }
  return ops;
}

// 每个用例用干净状态：JS 侧的去重表与计数器是全局的，跨用例会串味
// （同一 URL 第二次调用会带上 `||DUP||n` 后缀，看起来像实现缺陷）。
function resetState() {
  for (const k of Object.keys(globalThis)) {
    if (k.startsWith('__syop_') || k === '__syopSeq' || k === '__javaVars' ||
        k === '__ajaxSeen' || k === '__ajaxN' || k === '__webviewSeen' ||
        k === '__ruleSeen' || k === '__javaRuleSeen' || k === '__javaRulePending' ||
        k === '__javaRuleCache' || k === '__sySleepMs' ||
        k === '__ajaxCallSeq' || k === '__webviewCallSeq' ||
        k === '__fileOpSeq' || k === '__interactiveSeq') {
      delete globalThis[k];
    }
  }
  globalThis.__javaVars = {};
}

const failures = [];
for (const c of cases) {
  resetState();
  let err = '';
  try {
    new Function(c.src)();
  } catch (e) {
    err = e.message;
  }
  const ops = drainOps();
  const brief = ops.map(
    (o) => `#${o.n} ${o.op}:${String(o.a).replace('https://e.invalid', '')}`);
  console.log(`${c.name}\n  条数=${ops.length} 序列=${brief.join(' → ')}${err ? ` 抛错=${err}` : ''}`);
  if (err) {
    failures.push(`${c.name}: 脚本抛错 ${err}`);
    continue;
  }
  let last = -1;
  for (const o of ops) {
    if (!Number.isInteger(o.n)) {
      failures.push(`${c.name}: op ${o.op} 缺少数值序号 n`);
    } else if (o.n <= last) {
      failures.push(`${c.name}: op ${o.op} 序号非单调（${o.n} <= ${last}）`);
    } else {
      last = o.n;
    }
  }
  if (c.expectOps) {
    const got = ops.map((o) => o.op);
    if (got.join(',') !== c.expectOps.join(',')) {
      failures.push(`${c.name}: 序列不符\n  期望=${c.expectOps.join(' → ')}\n  实际=${got.join(' → ')}`);
    }
  }
}

if (failures.length) {
  console.error(`\n断言失败 ${failures.length} 项：`);
  for (const f of failures) console.error(`  - ${f}`);
  process.exit(1);
}
console.log('\n断言通过：序号单调、跨类别保序、同 URL 不合并。');
