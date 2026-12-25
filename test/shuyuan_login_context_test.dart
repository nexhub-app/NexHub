/// 登录链路认证上下文回归（对等余量 UN25 / U29-21）。
///
/// 锁定三件事：
/// - 登录形态按 `loginUi` 分派（只有 loginUi 没有 loginUrl 的表单源也能进登录）；
/// - 登录头写入时把 Cookie 段整段替换进本源覆盖层，删除时一并清掉；
/// - 认证头组装覆盖「源 header + 登录头 + Cookie 覆盖层」。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_login_dialog.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';

PluginConfig _config({String? loginUrl, Object? loginUi}) =>
    PluginConfig.fromJson(<String, dynamic>{
      'id': 'login_context_test',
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
          if (loginUrl != null) 'loginUrl': loginUrl,
          if (loginUi != null) 'loginUi': loginUi,
        },
      },
    });

XiaoshuoBookSource _bookSource() => ShuyuanSource.fromJson(<String, dynamic>{
      'bookSourceName': '登录测试源',
      'bookSourceUrl': 'https://s.test',
      'bookSourceType': 0,
      'header': '{"Referer":"https://s.test/"}',
      'ruleSearch': <String, dynamic>{'bookList': '.item'},
    }).toBookSource();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ShuyuanSourceContext.resetForTest();
  });

  group('登录形态分派（loginUi 优先）', () {
    test('只有 loginUi、没有 loginUrl → 表单', () {
      final source = _config(
        loginUi: <Map<String, dynamic>>[
          <String, dynamic>{'name': '账号', 'type': 'text'},
        ],
      );
      expect(shuyuanLoginModeOf(source), ShuyuanLoginMode.form);
    });

    test('loginUi + URL 形态 loginUrl → 表单（URL 不参与）', () {
      final source = _config(
        loginUrl: 'https://s.test/login',
        loginUi: <Map<String, dynamic>>[
          <String, dynamic>{'name': '账号', 'type': 'text'},
        ],
      );
      expect(shuyuanLoginModeOf(source), ShuyuanLoginMode.form);
    });

    test('只有 URL 形态 loginUrl → 可见浏览器', () {
      final source = _config(loginUrl: 'https://s.test/login');
      expect(shuyuanLoginModeOf(source), ShuyuanLoginMode.web);
    });

    test('只有脚本 loginUrl → 表单执行 login()', () {
      final source = _config(loginUrl: '@js:function login(){return true}');
      expect(shuyuanLoginModeOf(source), ShuyuanLoginMode.form);
    });

    test('两者都没有 → none', () {
      expect(shuyuanLoginModeOf(_config()), ShuyuanLoginMode.none);
    });
  });

  group('登录头与 Cookie 覆盖层同步', () {
    test('写入登录头把 Cookie 段整段替换进覆盖层', () {
      final ctx = ShuyuanSourceContext('login-header-sync');
      ctx.bindSource(_bookSource());
      ctx.applyOps(<dynamic>[
        <String, String>{
          'op': 'setCookie',
          'a': 'https://s.test/login',
          'b': 'old=stale',
        },
      ]);
      ctx.applyOps(<dynamic>[
        <String, String>{
          'op': 'loginHeader',
          'a': jsonEncode(<String, String>{'Cookie': 'sid=1; uid=2'}),
        },
      ]);
      expect(ctx.cookies['sid']?['value'], '1');
      expect(ctx.cookies['uid']?['value'], '2');
      // replace 语义：旧会话残留不能继续留在覆盖层。
      expect(ctx.cookies.containsKey('old'), isFalse);
    });

    test('删除登录头同时清本源 Cookie', () {
      final ctx = ShuyuanSourceContext('login-header-del');
      ctx.bindSource(_bookSource());
      ctx.applyOps(<dynamic>[
        <String, String>{
          'op': 'loginHeader',
          'a': jsonEncode(<String, String>{'Cookie': 'sid=1'}),
        },
      ]);
      expect(ctx.cookies.containsKey('sid'), isTrue);
      ctx.applyOps(<dynamic>[
        <String, String>{'op': 'loginHeaderDel'},
      ]);
      expect(ctx.loginHeader, isEmpty);
      expect(ctx.cookies.containsKey('sid'), isFalse);
    });

    test('认证头组装含源 header、登录头与 Cookie 覆盖层', () {
      final ctx = ShuyuanSourceContext('login-auth-headers');
      final bookSource = _bookSource();
      ctx.bindSource(bookSource);
      ctx.loginHeader['Authorization'] = 'Bearer t';
      ctx.applyOps(<dynamic>[
        <String, String>{
          'op': 'setCookie',
          'a': 'https://s.test/login',
          'b': 'sid=9',
        },
      ]);
      final headers = AnalyzeUrl.buildAuthHeaders(
        url: 'https://s.test/login',
        source: bookSource,
        ctx: ctx,
      );
      expect(headers['Referer'], 'https://s.test/');
      expect(headers['Authorization'], 'Bearer t');
      expect(headers['Cookie'], contains('sid=9'));
      expect(headers['User-Agent'], isNotEmpty);
    });
  });
}
