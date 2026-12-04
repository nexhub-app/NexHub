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

const norm = (s) => String(s).replace(/\s+/g, ' ').trim();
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
    if (norm(jsTexts) !== norm(dartTexts)) {
      fail++;
      console.log(`FAIL ${c.sel}\n  dart: ${JSON.stringify(norm(dartTexts))}\n  js  : ${JSON.stringify(norm(jsTexts))}`);
    }
  });
});
console.log(`cases=${total} fail=${fail}`);
process.exit(fail ? 1 : 0);
