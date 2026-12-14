/// source.getLoginHeader/putLoginHeader 等桥接的 legado 语义回归。
///
/// 部分书源的发现页把选项值写进"登录头"通道：`putLoginHeader("#" + JSON)`
/// 存原始字符串，脚本再用 `getLoginHeader()` 取回自行 parse（`#` 是书源
/// 私有约定，legado 原样保存）。桥接若按 Map 处理会丢掉该值，导致选择后
/// 刷新发现页读不到新值、内容不随选择变化。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/java_extensions.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  setUp(() {
    HttpOverrides.global = null;
    JsEngine.resetPoolForTest();
    JavaFeedback.onLog = null;
    JavaFeedback.onToast = null;
  });

  Future<(ShuyuanSourceContext, JsEngine)> ctxEngine(String id) async {
    final ctx = await ShuyuanSourceContext.forSource(id);
    return (ctx, JsEngine.forSource(id));
  }

  test('putLoginHeader 字符串按 legado 原样存取（含 # 私有前缀）', () async {
    final (ctx, engine) = await ctxEngine('login-header-raw');
    await ShuyuanSourceContext.run(ctx, () async {
      engine.eval(
          'source.putLoginHeader("#" + JSON.stringify({searchselect: "🎥视频"}))');
      expect(ctx.loginHeaderRaw, '#{"searchselect":"🎥视频"}');
      // '#' 前缀不是合法 JSON：legado getLoginHeaderMap() 解析失败 → 空表。
      expect(ctx.loginHeader, isEmpty);
      expect(engine.eval('String(source.getLoginHeader())'),
          '#{"searchselect":"🎥视频"}');
      expect(
          engine.eval(
              r'JSON.parse(String(source.getLoginHeader()).replace(/^#/, "")).searchselect'),
          '🎥视频');
    });
  });

  test('JSON 头字符串落盘并同步请求头 map', () async {
    final (ctx, engine) = await ctxEngine('login-header-json');
    await ShuyuanSourceContext.run(ctx, () async {
      engine.eval('source.putLoginHeader(JSON.stringify({Mode: "video"}))');
      expect(ctx.loginHeaderRaw, '{"Mode":"video"}');
      expect(ctx.loginHeader['Mode'], 'video');
      expect(engine.eval('source.getLoginHeaderMap().Mode'), 'video');
    });
  });

  test('getLoginInfoMap 提供 Java Map 方法并写回宿主', () async {
    final (ctx, engine) = await ctxEngine('login-info-map');
    await ShuyuanSourceContext.run(ctx, () async {
      engine.eval('source.putLoginInfo(JSON.stringify({u: "1"}))');
      expect(ctx.loginInfo['u'], '1');
      expect(engine.eval('source.getLoginInfoMap().get("u")'), '1');
      expect(engine.eval('source.getLoginInfoMap().get("missing") === null'),
          'true');
      engine.eval('source.getLoginInfoMap().put("t", "2")');
      expect(ctx.loginInfo['t'], '2');
      expect(engine.eval('source.getLoginInfoMap().get("t")'), '2');
    });
  });

  test('getLoginInfoMap 补齐 MutableMap 查询/清空面', () async {
    final (ctx, engine) = await ctxEngine('login-info-map-api');
    await ShuyuanSourceContext.run(ctx, () async {
      engine.eval('source.putLoginInfo(JSON.stringify({a: "1"}))');
      expect(engine.eval('source.getLoginInfoMap().size()'), '1');
      expect(engine.eval('source.getLoginInfoMap().containsValue("1")'),
          'true');
      expect(
          engine.eval('source.getLoginInfoMap().getOrDefault("zz", "D")'), 'D');
      expect(engine.eval('JSON.stringify(source.getLoginInfoMap().keySet())'),
          '["a"]');
      // putAll 写回宿主 + 触发 loginInfo op
      engine.eval('source.getLoginInfoMap().putAll({b: "2", c: "3"})');
      expect(ctx.loginInfo['b'], '2');
      expect(ctx.loginInfo['c'], '3');
      expect(engine.eval('source.getLoginInfoMap().size()'), '3');
      expect(
          engine.eval(
              'source.getLoginInfoMap().entrySet().map(function (e) {'
              ' return e.getKey() + ":" + e.getValue(); }).join(",")'),
          'a:1,b:2,c:3');
      // clear 清空对象表与宿主表
      engine.eval('source.getLoginInfoMap().clear()');
      expect(engine.eval('source.getLoginInfoMap().isEmpty()'), 'true');
      expect(ctx.loginInfo, isEmpty);
    });
  });

  test('换成无 Cookie 的新登录头时清掉旧覆盖层（审计 §94）', () async {
    final (ctx, engine) = await ctxEngine('login-header-cookie');
    await ShuyuanSourceContext.run(ctx, () async {
      ctx.bindSource(XiaoshuoBookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': 'https://site.test',
      }));
      engine.eval('source.putLoginHeader(JSON.stringify({Cookie: "sid=old"}))');
      expect(ctx.cookiesForHost('site.test')['sid'], 'old');

      // 旧头带 Cookie、新头不带：整段替换后旧覆盖层不能继续回放。
      engine.eval('source.putLoginHeader(JSON.stringify({"User-Agent": "App"}))');
      expect(ctx.cookiesForHost('site.test'), isEmpty);

      // 旧头本来就没有 Cookie 时不误删响应 Set-Cookie 落下的会话。
      ctx.syncCookies('site.test', 'sess=server');
      engine.eval('source.putLoginHeader(JSON.stringify({"Referer": "x"}))');
      expect(ctx.cookiesForHost('site.test')['sess'], 'server');
    });
  });
}
