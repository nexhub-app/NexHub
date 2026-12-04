import 'dart:io';

import 'package:nexhub/features/shuyuan/analyze/jsoup_dom.dart';

/// 把 jsoup DOM shim 导出成独立 JS 文件，供 `run_node.cjs` 加载。
///
/// 生成物 `tool/parity/jsoup_dom.js` 不入库（见同目录 `.gitignore`），
/// 改动 shim 后重跑本脚本即可。
void main() {
  File('tool/parity/jsoup_dom.js').writeAsStringSync(jsoupDomJsPrelude);
  stdout.writeln('wrote tool/parity/jsoup_dom.js');
}
