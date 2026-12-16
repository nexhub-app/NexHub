/// 取消/超时与登录表单刷新回归（对等余量 UN32 / U32）。
///
/// - 登录上下文里的 `refreshExplore` 等价 reUiView（重建表单），其他阶段才是
///   发现页刷新；
/// - okhttp `Call.cancel` 生效、`enqueue` 不再因缺方法直接失败；
/// - WebView 加载超时可注入（默认仍是 45s）；
/// - 登录 UI 原文读取与 RowUi 解析。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/analyze/webview_fetcher.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_login_dialog.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';
import 'package:nexhub/core/models/plugin_config.dart';

XiaoshuoBookSource _bookSource() => ShuyuanSource.fromJson(<String, dynamic>{
      'bookSourceName': '刷新测试源',
      'bookSourceUrl': 'https://s.test',
      'bookSourceType': 0,
      'ruleSearch': <String, dynamic>{'bookList': '.item'},
    }).toBookSource();

PluginConfig _config(Object? loginUi) => PluginConfig.fromJson(<String, dynamic>{
      'id': 'login_ui_test',
      'name': '登录测试源',
      'type': 'novelSource',
      'site': <String, dynamic>{
        'domain': 's.test',
        'baseUrl': 'https://s.test/',
      },
      'parser': <String, dynamic>{'type': 'builtin'},
      'routes': <String, dynamic>{
        'search': <String, dynamic>{'url': '', 'method': 'GET'},
      },
      'selectors': <String, dynamic>{
        'xiaoshuo': <String, dynamic>{
          'bookSourceName': '登录测试源',
          'bookSourceUrl': 'https://s.test',
          'loginUi': loginUi,
        },
      },
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ShuyuanSourceContext.resetForTest();
    JsEngine.resetPoolForTest();
  });

  group('refreshExplore 按上下文分派（UN32）', () {
    test('登录脚本上下文 → 重建登录表单', () {
      final ctx = ShuyuanSourceContext('refresh-login')..bindSource(_bookSource());
      ShuyuanSourceContext.run(ctx, () {
        ctx.inLoginScript = true;
        final rule = AnalyzeRule()..setContent('<i>x</i>');
        rule.getString('<js>java.refreshExplore()</js>');
      });
      expect(ctx.loginViewReloadRequested, isTrue);
      expect(ctx.kindRefreshRequested, isFalse);
    });

    test('其他阶段 → 刷新发现页选项', () {
      final ctx = ShuyuanSourceContext('refresh-explore')..bindSource(_bookSource());
      ShuyuanSourceContext.run(ctx, () {
        ctx.inLoginScript = false;
        final rule = AnalyzeRule()..setContent('<i>x</i>');
        rule.getString('<js>java.refreshExplore()</js>');
      });
      expect(ctx.kindRefreshRequested, isTrue);
      expect(ctx.loginViewReloadRequested, isFalse);
    });
  });

  group('okhttp Call 取消与回调（U32）', () {
    test('cancel 后 execute 抛 IOException', () {
      final ctx = ShuyuanSourceContext('okhttp-cancel');
      ctx.ajaxCache['https://x.com/ok'] = 'OKBODY';
      final out = ShuyuanSourceContext.run(ctx, () {
        final engine = JsEngine.forSource('okhttp-cancel');
        return engine.eval('(function(){'
            'var r=new Packages.okhttp3.Request.Builder().url("https://x.com/ok").build();'
            'var c=new Packages.okhttp3.OkHttpClient().newCall(r);'
            'c.cancel();'
            'try{c.execute();return "no-throw";}'
            'catch(e){return /Canceled/.test(String(e))?"canceled":"other:"+String(e);}'
            '})()');
      });
      expect(out, 'canceled');
    });

    test('enqueue 通过 onResponse 回调返回响应体', () {
      final ctx = ShuyuanSourceContext('okhttp-enqueue');
      ctx.ajaxCache['https://x.com/e'] = 'ENQ';
      final out = ShuyuanSourceContext.run(ctx, () {
        final engine = JsEngine.forSource('okhttp-enqueue');
        return engine.eval('(function(){'
            'var r=new Packages.okhttp3.Request.Builder().url("https://x.com/e").build();'
            'var got="";'
            'new Packages.okhttp3.OkHttpClient().newCall(r).enqueue({'
            'onResponse:function(c,res){got=res.body().string();},'
            'onFailure:function(c,e){got="fail";}});'
            'return got;'
            '})()');
      });
      expect(out, 'ENQ');
    });
  });

  test('WebView 加载超时默认 45s 且可注入（U32）', () {
    expect(const ShuyuanWebviewTuning().loadTimeout, const Duration(seconds: 45));
    // §112：规则 @webjs: 独立 10s 预算；普通取源仍 45s。
    expect(ShuyuanSourceContext.webviewTimeout, const Duration(seconds: 45));
    expect(ShuyuanSourceContext.ruleWebJsTimeout, const Duration(seconds: 10));
    const custom = ShuyuanWebviewTuning(loadTimeout: Duration(seconds: 8));
    expect(custom.loadTimeout, const Duration(seconds: 8));
  });

  group('登录 UI 原文（UN32）', () {
    test('数组形态直接解析', () {
      final rows = shuyuanLoginUi(_config(<Map<String, dynamic>>[
        <String, dynamic>{'name': '账号', 'type': 'text'},
      ]));
      expect(rows.single['name'], '账号');
    });

    test('JSON 字符串形态解析', () {
      final rows = shuyuanLoginUi(_config(
          '[{"name":"密码","type":"password"}]'));
      expect(rows.single['type'], 'password');
    });

    test('脚本形态保留原文供动态求值', () {
      final source = _config('@js:return JSON.stringify([])');
      expect(shuyuanLoginUiRaw(source), isA<String>());
      // 静态解析结果为空，由对话框按 loginJs 求值后重建。
      expect(shuyuanLoginUi(source), isEmpty);
    });
  });
}
