// 比对 Dart（package:html）与 JS（jsoup DOM shim）两侧结果，输出差异清单。
const fs = require('fs');

const dart = JSON.parse(fs.readFileSync('tool/parity/out_dart.json', 'utf8'));
const js = JSON.parse(fs.readFileSync('tool/parity/out_js.json', 'utf8'));

const norm = (v) => (v === null || v === undefined ? '' : String(v));
// 文本口径：两侧都按 jsoup 的「折叠 ASCII 空白 + trim ASCII」归一后比较，
// 避免把 package:html 的原始 text 与 shim 的归一结果当成差异。
const normText = (v) =>
  norm(v)
    .replace(/[\t\n\x0b\f\r ]+/g, ' ')
    .replace(/^[ \t\n\x0b\f\r]+/, '')
    .replace(/[ \t\n\x0b\f\r]+$/, '');
const lines = [];
let diffs = 0;

function cmp(id, label, a, b, textMode) {
  const sa = textMode ? normText(a) : norm(a);
  const sb = textMode ? normText(b) : norm(b);
  if (sa === sb) return;
  diffs++;
  lines.push(`- ${id} | ${label}\n  - dart: ${JSON.stringify(sa)}\n  - js  : ${JSON.stringify(sb)}`);
}

for (const id of Object.keys(dart)) {
  const d = dart[id];
  const j = js[id];
  if (!j) {
    diffs++;
    lines.push(`- ${id} | 缺 JS 结果`);
    continue;
  }
  cmp(id, 'rootTag', d.rootTag, j.rootTag);
  cmp(id, 'bodyChildren', d.bodyChildren.join(','), j.bodyChildren.join(','));
  cmp(id, 'body.text', d.text, j.text, true);
  for (const sel of Object.keys(d.select)) {
    const dl = d.select[sel];
    const jl = j.select[sel];
    if (typeof jl === 'string') {
      diffs++;
      lines.push(`- ${id} | select ${sel} JS 抛错: ${jl}`);
      continue;
    }
    if (!Array.isArray(jl)) {
      diffs++;
      lines.push(`- ${id} | select ${sel} 无结果`);
      continue;
    }
    cmp(id, `select ${sel} count`, dl.length, jl.length);
    const n = Math.min(dl.length, jl.length);
    for (let i = 0; i < n; i++) {
      const key = `select ${sel}[${i}]`;
      cmp(id, `${key}.tag`, dl[i].tag, jl[i].tag);
      cmp(id, `${key}.text`, dl[i].text, jl[i].text, true);
      cmp(id, `${key}.html`, dl[i].html, jl[i].html);
      cmp(id, `${key}.attrs`, JSON.stringify(dl[i].attrs), JSON.stringify(jl[i].attrs));
    }
  }
}

const head = `# R30 双引擎对拍\n\n用例 ${Object.keys(dart).length} 个，差异 ${diffs} 处。\n`;
fs.writeFileSync('tool/parity/report.md', head + '\n' + lines.join('\n') + '\n');
console.log(`cases=${Object.keys(dart).length} diffs=${diffs}`);
if (diffs) console.log(lines.slice(0, 40).join('\n'));
