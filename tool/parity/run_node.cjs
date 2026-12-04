// 双引擎对拍（JS 侧）：跑 jsoup DOM shim，输出与 run_dart.dart 同构的结果。
const fs = require('fs');
const path = 'tool/parity/jsoup_dom.js';
new Function(fs.readFileSync(path, 'utf8'))();
const Jsoup = globalThis.org.jsoup.Jsoup;

const corpusPath = process.argv[2] || 'tool/parity/corpus.json';
const cases = JSON.parse(fs.readFileSync(corpusPath, 'utf8'));
const out = {};
for (const c of cases) {
  const doc = Jsoup.parse(c.html, '');
  const body = doc.select('body').first() || doc;
  const res = {
    rootTag: doc.children().size() ? (doc.children().get(0).tagName() || '') : '',
    bodyChildren: (body.children ? body.children() : []).map((e) => e.tagName()),
    select: {},
    text: body.text ? body.text() : '',
  };
  for (const sel of c.selectors) {
    let list;
    try {
      list = doc.select(sel);
    } catch (e) {
      res.select[sel] = 'ERR:' + e.message;
      continue;
    }
    res.select[sel] = list.map((e) => ({
      tag: e.tagName(),
      text: e.text(),
      html: e.html(),
      attrs: Object.assign({}, e.__attrs || {}),
    }));
  }
  out[c.id] = res;
}
process.stdout.write(JSON.stringify(out));
