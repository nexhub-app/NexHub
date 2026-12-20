/// 文件/归档族对等 legado `JsExtensions`：
/// `downloadFile`（含已废弃 hex 重载）/`readFile`/`readTxtFile`/
/// `deleteFile`/`unzipFile|unrarFile|un7zFile`/`getTxtInFolder`/
/// `getZipStringContent`/`importScript` 本地分支。
///
/// 沙箱内是虚拟文件系统 + 确定性重放：网络字节走 `__ajaxBytesCache`，
/// 解压/取包内条目/文本解码走宿主 settle（`__fileOpCache`）。测试全部为
/// 合成 zip 与十六进制向量，不访问网络。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';

const _utf8Text = '第一章 合成';
const _gbkText = '第二章 合成';

String _hex(List<int> bytes) =>
    bytes.map((b) => (b & 0xff).toRadixString(16).padLeft(2, '0')).join();

List<int> _zipBytes() {
  final archive = Archive();
  final a = utf8.encode(_utf8Text);
  final b = gbk.encode(_gbkText);
  archive.addFile(ArchiveFile('a.txt', a.length, a));
  archive.addFile(ArchiveFile('dir/b.txt', b.length, b));
  return ZipEncoder().encode(archive)!;
}

XiaoshuoBookSource _source() => XiaoshuoBookSource(
      bookSourceUrl: 'https://x.test/',
      bookSourceName: '文件归档合成测试源',
    );

/// 宿主重放循环：脚本里登记的文件族/网络待办 settle 后重跑，直到无待办。
Future<String> _run(
  JsEngine engine,
  ShuyuanSourceContext ctx,
  String js, {
  int maxPasses = 6,
}) async {
  final source = _source();
  var out = '';
  for (var pass = 0; pass < maxPasses; pass++) {
    out = engine.eval(js);
    if (ctx.fileOpPending.isEmpty &&
        ctx.ajaxPending.isEmpty &&
        ctx.ajaxBytesPending.isEmpty) {
      break;
    }
    await ShuyuanSourceContext.settleAjax(ctx, source);
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  setUp(() {
    JsEngine.resetPoolForTest();
    ShuyuanSourceContext.resetForTest();
  });

  test('downloadFile → unzipFile → readTxtFile（包内 UTF-8 与 GBK 文本）', () async {
    final e = JsEngine();
    final ctx = ShuyuanSourceContext('file-archive-zip');
    ctx.ajaxBytesCache['https://x.test/book.zip'] = base64Encode(_zipBytes());
    const js = '''
(function(){
  var p = java.downloadFile('https://x.test/book.zip');
  var dir = java.unzipFile(p);
  var a = java.readTxtFile(dir + '/a.txt');
  var b = java.readTxtFile(dir + '/dir/b.txt');
  return [p, dir, a, b].join('|');
})()''';
    final out = await ShuyuanSourceContext.run(ctx, () => _run(e, ctx, js));
    final parts = out.split('|');
    expect(parts[0], startsWith('shuyuan_cache/'));
    expect(parts[0], endsWith('.zip'));
    expect(parts[1], startsWith('ArchiveTemp/'));
    expect(parts[2], _utf8Text);
    expect(parts[3], _gbkText);
  });

  test('Big5 文本无 charset 时自动识别（readTxtFile/getZipStringContent）',
      () async {
    final archive = Archive();
    // Big5 编码的「中文」：A4A4 A4E5。
    final big5 = <int>[0xA4, 0xA4, 0xA4, 0xE5];
    archive.addFile(ArchiveFile('big5.txt', big5.length, big5));
    final zip = ZipEncoder().encode(archive)!;
    final e = JsEngine();
    final ctx = ShuyuanSourceContext('file-archive-big5');
    ctx.ajaxBytesCache['https://x.test/big5.zip'] = base64Encode(zip);
    final hex = _hex(zip);
    final js = '''
(function(){
  var p = java.downloadFile('https://x.test/big5.zip');
  var dir = java.unzipFile(p);
  var a = java.readTxtFile(dir + '/big5.txt');
  var b = java.getZipStringContent('https://x.test/big5.zip', 'big5.txt');
  var c = java.getZipStringContent('$hex', 'big5.txt');
  return [a, b, c].join('|');
})()''';
    final out = await ShuyuanSourceContext.run(ctx, () => _run(e, ctx, js));
    expect(out, '中文|中文|中文');
  });

  test('getTxtInFolder 换行连接全部文件并删除目录', () async {
    final e = JsEngine();
    final ctx = ShuyuanSourceContext('file-archive-folder');
    ctx.ajaxBytesCache['https://x.test/book.zip'] = base64Encode(_zipBytes());
    const js = '''
(function(){
  var p = java.downloadFile('https://x.test/book.zip');
  var dir = java.unzipFile(p);
  var all = java.getTxtInFolder(dir);
  var again = java.readTxtFile(dir + '/a.txt');
  return all + '#' + again;
})()''';
    final out = await ShuyuanSourceContext.run(ctx, () => _run(e, ctx, js));
    expect(out, '$_utf8Text\n$_gbkText#');
  });

  test('getZipStringContent：URL / hex 输入、显式 GBK、未命中空串', () async {
    final e = JsEngine();
    final ctx = ShuyuanSourceContext('file-archive-zip-content');
    ctx.ajaxBytesCache['https://x.test/book.zip'] = base64Encode(_zipBytes());
    final hex = _hex(_zipBytes());
    final js = '''
(function(){
  var u = java.getZipStringContent('https://x.test/book.zip', 'a.txt');
  var h = java.getZipStringContent('$hex', 'dir/b.txt', 'gbk');
  var m = java.getZipStringContent('$hex', 'none.txt');
  return [u, h, m].join('|');
})()''';
    final out = await ShuyuanSourceContext.run(ctx, () => _run(e, ctx, js));
    expect(out, '$_utf8Text|$_gbkText|');
  });

  test('downloadFile(hex,url) 旧签名 + type 选项 + readFile/deleteFile', () async {
    final e = JsEngine();
    final ctx = ShuyuanSourceContext('file-archive-legacy');
    final hex = _hex(_zipBytes());
    final expectedLen = utf8.encode(_utf8Text).length;
    final js = '''
(function(){
  var p = java.downloadFile('$hex', 'https://x.test/legacy,{"type":"zip"}');
  var dir = java.unzipFile(p);
  var arr = java.readFile(dir + '/a.txt') || [];
  var del = String(java.deleteFile(dir));
  var after = java.readTxtFile(dir + '/a.txt');
  return [p, String(arr.length), del, after].join('|');
})()''';
    final out = await ShuyuanSourceContext.run(ctx, () => _run(e, ctx, js));
    final parts = out.split('|');
    expect(parts[0], endsWith('.zip'));
    expect(parts[1], '$expectedLen');
    expect(parts[2], 'true');
    expect(parts[3], '');
  });

  test('非 zip 容器：unrarFile/un7zFile 不产内容也不崩', () async {
    final e = JsEngine();
    final ctx = ShuyuanSourceContext('file-archive-rar');
    final hex = _hex(<int>[1, 2, 3, 4, 5, 6, 7, 8]);
    final js = '''
(function(){
  var p = java.downloadFile('$hex', 'https://x.test/x.rar,{"type":"rar"}');
  var dir = java.unrarFile(p);
  var t = java.readTxtFile(dir + '/a.txt');
  var d2 = java.un7zFile(p);
  return [String(dir).indexOf('ArchiveTemp/') === 0, t, String(d2).length > 0]
      .join('|');
})()''';
    final out = await ShuyuanSourceContext.run(ctx, () => _run(e, ctx, js));
    expect(out, 'true||true');
  });

  test('readTxtFile 对下载的 GBK 文本自动回落解码（含显式 charset）', () async {
    final e = JsEngine();
    final ctx = ShuyuanSourceContext('file-archive-gbk');
    final hex = _hex(Uint8List.fromList(gbk.encode('中文内容')));
    final js = '''
(function(){
  var p = java.downloadFile('$hex', 'https://x.test/x.txt,{"type":"txt"}');
  var auto = java.readTxtFile(p);
  var explicit = java.readTxtFile(p, 'gbk');
  return auto + '#' + explicit;
})()''';
    final out = await ShuyuanSourceContext.run(ctx, () => _run(e, ctx, js));
    expect(out, '中文内容#中文内容');
  });

  test('readTxtFile 显式未知/空 charset 抛错（脚本可 catch），有效 charset 仍可读',
      () async {
    final e = JsEngine();
    final ctx = ShuyuanSourceContext('file-archive-charset');
    final hex = _hex(Uint8List.fromList(gbk.encode('中文内容')));
    final js = '''
(function(){
  var p = java.downloadFile('$hex', 'https://x.test/x.txt,{"type":"txt"}');
  var bad = '';
  try { bad = 'ok:' + java.readTxtFile(p, 'no-such-charset'); }
  catch (err) { bad = 'ERR:' + String(err); }
  var empty = '';
  try { empty = 'ok:' + java.readTxtFile(p, ''); }
  catch (err) { empty = 'ERR:' + String(err); }
  var missing = java.readTxtFile('shuyuan_cache/none.txt', 'no-such-charset');
  var good = java.readTxtFile(p, 'gbk');
  return [bad, empty, missing, good].join('|');
})()''';
    final out = await ShuyuanSourceContext.run(ctx, () => _run(e, ctx, js));
    final parts = out.split('|');
    expect(parts[0], startsWith('ERR:'));
    expect(parts[0], contains('no-such-charset'));
    expect(parts[1], startsWith('ERR:'));
    expect(parts[2], '');
    expect(parts[3], '中文内容');
  });

  test('getZipStringContent 显式未知 charset 抛错，未命中条目仍返回空串',
      () async {
    final e = JsEngine();
    final ctx = ShuyuanSourceContext('file-archive-zip-charset');
    final hex = _hex(_zipBytes());
    final js = '''
(function(){
  var bad = '';
  try { bad = 'ok:' + java.getZipStringContent('$hex', 'a.txt', 'no-such-charset'); }
  catch (err) { bad = 'ERR:' + String(err); }
  var blank = '';
  try { blank = 'ok:' + java.getZipStringContent('$hex', 'a.txt', ''); }
  catch (err) { blank = 'ERR:' + String(err); }
  var miss = java.getZipStringContent('$hex', 'none.txt', 'no-such-charset');
  var good = java.getZipStringContent('$hex', 'a.txt');
  return [bad, blank, miss, good].join('|');
})()''';
    final out = await ShuyuanSourceContext.run(ctx, () => _run(e, ctx, js));
    final parts = out.split('|');
    expect(parts[0], startsWith('ERR:'));
    expect(parts[0], contains('no-such-charset'));
    expect(parts[1], startsWith('ERR:'));
    expect(parts[2], '');
    expect(parts[3], _utf8Text);
  });

  test('readTxtFile/getZipStringContent 显式 GBK 遇非法字节按 U+FFFD 容错解码',
      () async {
    final e = JsEngine();
    final ctx = ShuyuanSourceContext('file-archive-charset-lenient');
    // 合法 GBK「中文」+ 一个孤立非法字节 0x81：基准 `new String(bytes, "GBK")`
    // 应替换为 U+FFFD 继续解出其余文本，而非整段失败/回落成空串。
    final raw = <int>[...gbk.encode('中文'), 0x81];
    final hex = _hex(Uint8List.fromList(raw));
    final archive = Archive();
    archive.addFile(ArchiveFile('bad.txt', raw.length, raw));
    final zipHex = _hex(Uint8List.fromList(ZipEncoder().encode(archive)!));
    final js = '''
(function(){
  var p = java.downloadFile('$hex', 'https://x.test/x.txt,{"type":"txt"}');
  var a = java.readTxtFile(p, 'gbk');
  var b = java.getZipStringContent('$zipHex', 'bad.txt', 'gbk');
  var c = java.readTxtFile(p);
  return [a, b, c].join('|');
})()''';
    final out = await ShuyuanSourceContext.run(ctx, () => _run(e, ctx, js));
    expect(out, '中文\uFFFD|中文\uFFFD|中文\uFFFD');
  });
}
