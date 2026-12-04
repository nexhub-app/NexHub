import 'dart:convert';
import 'dart:io';

import 'package:html/parser.dart' as html_parser;
import 'package:nexhub/features/shuyuan/analyze/analyze_jsoup.dart';

/// 规则侧（Dart `AnalyzeByJsoup`）跑 `spec.json`，输出每条选择器的命中文本，
/// 与 `spec_check.cjs` 的 JS shim 结果比对，用来发现「同一条规则在 CSS 路径
/// 与 JS 路径结果不同」。
void main(List<String> args) {
  final path = args.isNotEmpty ? args.first : 'tool/parity/spec.json';
  final groups = (jsonDecode(File(path).readAsStringSync()) as List)
      .cast<Map<String, dynamic>>();
  final out = <Map<String, dynamic>>[];
  for (final g in groups) {
    final doc = html_parser.parse(g['html'] as String);
    final a = AnalyzeByJsoup(doc);
    final cases = <Map<String, dynamic>>[];
    for (final c in (g['cases'] as List).cast<Map<String, dynamic>>()) {
      final sel = c['sel'] as String;
      String texts;
      try {
        final list = a.getStringList(sel, dedupe: false);
        texts = list.join('|');
      } catch (e) {
        texts = 'ERR:${e.runtimeType}';
      }
      cases.add({'sel': sel, 'texts': texts});
    }
    out.add({'cases': cases});
  }
  stdout.write(jsonEncode(out));
}
