import 'dart:convert';
import 'dart:io';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

/// 双引擎对拍（Dart 侧）：用 package:html 跑固定语料，输出结构化结果。
///
/// 与 `run_node.js`（JS 侧 jsoup DOM shim）输出同构，由 `diff.js` 比对。
void main(List<String> args) {
  final path = args.isNotEmpty ? args.first : 'tool/parity/corpus.json';
  final cases = (jsonDecode(File(path).readAsStringSync()) as List)
      .cast<Map<String, dynamic>>();
  final out = <String, dynamic>{};
  for (final c in cases) {
    final id = c['id'] as String;
    final html = c['html'] as String;
    final doc = html_parser.parse(html);
    final body = doc.body ?? doc.documentElement;
    final res = <String, dynamic>{
      'rootTag': doc.documentElement?.localName ?? '',
      'bodyChildren': _children(doc.body),
      'select': <String, dynamic>{},
      'text': body?.text ?? '',
    };
    for (final sel in (c['selectors'] as List).cast<String>()) {
      List<Element> list;
      try {
        list = doc.querySelectorAll(sel);
      } catch (e) {
        res['select'][sel] = 'ERR:${e.runtimeType}';
        continue;
      }
      res['select'][sel] = [
        for (final e in list)
          {
            'tag': e.localName,
            'text': e.text,
            'html': e.innerHtml,
            'attrs': Map<String, String>.from(e.attributes),
          }
      ];
    }
    out[id] = res;
  }
  stdout.write(jsonEncode(out));
}

List<String> _children(Element? el) {
  if (el == null) return const [];
  return [
    for (final c in el.children) c.localName ?? '',
  ];
}
