// jsoup 选择器语义断言：按 `spec.json` 逐条比对命中数量与拼接文本。
// 期望值取 jsoup 1.16.2 实测语义（`:eq/:lt/:gt` 为同级 0 起索引、`:empty`
// 为首个实质节点判定——空白文本节点即判空（`<div> </div>` 是空）、`:contains`
// 大小写不敏感等）。
const fs = require('fs');

new Function(fs.readFileSync('tool/parity/jsoup_dom.js', 'utf8'))();
const Jsoup = globalThis.org.jsoup.Jsoup;
const groups = JSON.parse(fs.readFileSync('tool/parity/spec.json', 'utf8'));

let fail = 0;
let total = 0;
for (const g of groups) {
  const doc = Jsoup.parse(g.html, '');
  for (const c of g.cases) {
    total++;
    let list;
    try {
      list = doc.select(c.sel);
    } catch (e) {
      fail++;
      console.log(`FAIL ${c.sel} -> 抛错 ${e.message}`);
      continue;
    }
    const texts = list.map((e) => e.text()).join('|');
    const ok = list.length === c.count && texts === c.texts;
    if (!ok) {
      fail++;
      console.log(
        `FAIL ${c.sel} -> count=${list.length} texts=${JSON.stringify(texts)}` +
          ` (want count=${c.count} texts=${JSON.stringify(c.texts)})`
      );
    }
  }
}
console.log(`cases=${total} fail=${fail}`);
process.exit(fail ? 1 : 0);
