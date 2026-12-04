import 'dart:io';

import 'package:nexhub/features/shuyuan/analyze/java_extensions.dart';
import 'package:nexhub/features/shuyuan/analyze/jsoup_dom.dart';

/// 把两段注入脚本导出成独立 JS，供 `run_node.cjs` / `js_spec_check.cjs` 加载。
///
/// 生成物 `tool/parity/*.js` 不入库（见同目录 `.gitignore`）；改动预置脚本后
/// 重跑本脚本即可。
void main() {
  File('tool/parity/jsoup_dom.js').writeAsStringSync(jsoupDomJsPrelude);
  File('tool/parity/java_ext.js').writeAsStringSync(javaExtensionsJsPrelude);
  stdout.writeln('wrote tool/parity/jsoup_dom.js + java_ext.js');
}
