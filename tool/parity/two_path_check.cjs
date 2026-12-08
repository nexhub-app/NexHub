// 双路径选择器比对：Dart 规则侧（AnalyzeByJsoup）vs JS shim。
// 用法：先 dart tool/parity/run_jsoup_dart.dart > tool/parity/out_jsoup.json，
//       再 node tool/parity/two_path_check.cjs
const fs = require('fs');

new Function(fs.readFileSync('tool/parity/java_ext.js', 'utf8'))();
new Function(fs.readFileSync('tool/parity/ctx_ext.js', 'utf8'))();
new Function(fs.readFileSync('tool/parity/jsoup_dom.js', 'utf8'))();
const Jsoup = globalThis.org.jsoup.Jsoup;

const spec = JSON.parse(fs.readFileSync('tool/parity/spec.json', 'utf8'));
const dart = JSON.parse(fs.readFileSync('tool/parity/out_jsoup.json', 'utf8'));

// 按原始文本逐字节比对。旧版用 `replace(/\s+/g, ' ').trim()` 归一后再比，
// 结果漏掉了 &nbsp; 折叠、零宽字符取舍、块尾空格这些真实差异——两边规则
// 路径的取值口径已经对齐（spec_check 逐条断言精确文本），这里也必须精确。
const wsKey = (s) => String(s).replace(/\s+/g, ' ').trim();
let fail = 0;
let total = 0;
spec.forEach((g, gi) => {
  const doc = Jsoup.parse(g.html, '');
  g.cases.forEach((c, ci) => {
    total++;
    let jsTexts;
    try {
      jsTexts = doc.select(c.sel).map((e) => e.text()).join('|');
    } catch (e) {
      jsTexts = 'ERR:' + e.message;
    }
    const dartTexts = dart[gi] && dart[gi].cases[ci] ? dart[gi].cases[ci].texts : '<missing>';
    if (jsTexts !== dartTexts) {
      fail++;
      const kind = wsKey(jsTexts) === wsKey(dartTexts)
        ? '（仅空白差异）' : '';
      console.log(`FAIL ${c.sel}${kind}\n  dart: ${JSON.stringify(dartTexts)}\n  js  : ${JSON.stringify(jsTexts)}`);
    }
  });
});
console.log(`cases=${total} fail=${fail}`);
process.exit(fail ? 1 : 0);
