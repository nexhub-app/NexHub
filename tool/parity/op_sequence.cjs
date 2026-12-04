// 重放协议诊断：跑一段合成脚本，打印 JS 侧登记的 op 序列（供 RJ02 改造前后对比）。
//
// 用法：node tool/parity/op_sequence.cjs
// 只打印、不断言：同一 URL 多次调用当前是否被合并、跨类别调用是否保序，
// 需要的正是现状事实，不是期望值。
const fs = require('fs');

globalThis.__javaVars = {};
globalThis.__javaLogs = [];
globalThis.__javaToasts = [];
new Function(fs.readFileSync('tool/parity/java_ext.js', 'utf8'))();
new Function(fs.readFileSync('tool/parity/ctx_ext.js', 'utf8'))();
new Function(fs.readFileSync('tool/parity/jsoup_dom.js', 'utf8'))();

const scripts = {
  '同 URL 两次 ajax': `
    java.ajax('https://e.invalid/a');
    java.ajax('https://e.invalid/a');
  `,
  '不同 URL 两次 ajax': `
    java.ajax('https://e.invalid/a');
    java.ajax('https://e.invalid/b');
  `,
  'webview 后再 ajax': `
    java.webView('https://e.invalid/w', null);
    java.ajax('https://e.invalid/a');
  `,
  'ajax → cache.put → ajax': `
    java.ajax('https://e.invalid/a');
    cache.put('k', 'v');
    java.ajax('https://e.invalid/b');
  `,
};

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
    if (k.startsWith('__syop_') || k === '__javaVars' || k === '__ajaxSeen' ||
        k === '__ajaxN' || k === '__webviewSeen' || k === '__ruleSeen' ||
        k === '__javaRuleSeen' || k === '__javaRulePending' ||
        k === '__javaRuleCache' || k === '__sySleepMs' ||
        k === '__ajaxCallSeq' || k === '__webviewCallSeq' ||
        k === '__fileOpSeq' || k === '__interactiveSeq') {
      delete globalThis[k];
    }
  }
  globalThis.__javaVars = {};
}

for (const [name, src] of Object.entries(scripts)) {
  resetState();
  let err = '';
  try {
    new Function(src)();
  } catch (e) {
    err = e.message;
  }
  const ops = drainOps();
  const brief = ops.map((o) => `${o.op}:${String(o.a).replace('https://e.invalid', '')}`);
  console.log(`${name}\n  条数=${ops.length} 序列=${brief.join(' → ')}${err ? ` 抛错=${err}` : ''}`);
}
