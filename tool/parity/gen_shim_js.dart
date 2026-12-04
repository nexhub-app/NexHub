import 'dart:io';

import 'package:nexhub/features/shuyuan/analyze/java_extensions.dart';
import 'package:nexhub/features/shuyuan/analyze/jsoup_dom.dart';

/// 把注入脚本导出成独立 JS，供 `run_node.cjs` / `*_check.cjs` / `op_sequence.cjs`
/// 加载。
///
/// 加载顺序必须与 `JsEngine._injectPrelude` 一致：`java_ext.js`（java 计算面）
/// → `ctx_ext.js`（cookie/source/book/cache 与网络族 `java.ajax/get/post/webView`）
/// → `jsoup_dom.js`。
///
/// 生成物 `tool/parity/*.js` 不入库（见同目录 `.gitignore`）；改动预置脚本后
/// 重跑本脚本即可。
void main() {
  File('tool/parity/java_ext.js').writeAsStringSync(javaExtensionsJsPrelude);
  File('tool/parity/ctx_ext.js').writeAsStringSync(sourceContextJsPrelude);
  File('tool/parity/jsoup_dom.js').writeAsStringSync(jsoupDomJsPrelude);
  stdout.writeln('wrote tool/parity/{java_ext,ctx_ext,jsoup_dom}.js');
}
