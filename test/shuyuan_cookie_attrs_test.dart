/// Cookie 覆盖层的属性语义（审计 RJ112）：Secure 只走 https、Path 按
/// RFC 6265 匹配、过期条目发送前清理、会话 cookie 只在内存回放不落盘。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/features/shuyuan/analyze/source_context.dart';

const String _cookieShardKey = 'shuyuan_source_cookies_v2:ck-persist';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ShuyuanSourceContext.resetForTest();
  });

  test('Secure 只在 https 请求里回放', () {
    final ctx = ShuyuanSourceContext('ck-secure');
    ctx.applyResponseCookies('https://a.test/login', <String>[
      'sid=1; Path=/; Secure',
      'plain=2; Path=/',
    ]);
    expect(ctx.cookiesForHost('a.test', secure: true),
        containsPair('sid', '1'));
    expect(ctx.cookiesForHost('a.test', secure: false),
        isNot(contains('sid')));
    expect(ctx.cookiesForHost('a.test', secure: false),
        containsPair('plain', '2'));
  });

  test('Path 按 RFC 6265 前缀边界匹配', () {
    final ctx = ShuyuanSourceContext('ck-path');
    ctx.applyResponseCookies('https://a.test/api/login', <String>[
      'api=1; Path=/api',
      'root=2; Path=/',
    ]);
    // `/api` 命中 `/api`、`/api/x`，不命中 `/api2` 与其它目录。
    expect(ctx.cookiesForHost('a.test', path: '/api'), containsPair('api', '1'));
    expect(ctx.cookiesForHost('a.test', path: '/api/list'),
        containsPair('api', '1'));
    expect(ctx.cookiesForHost('a.test', path: '/api2'),
        isNot(contains('api')));
    expect(ctx.cookiesForHost('a.test', path: '/other'),
        isNot(contains('api')));
    expect(ctx.cookiesForHost('a.test', path: '/other'),
        containsPair('root', '2'));
  });

  test('未声明 Path 时按全站生效（不静默丢子路径会话）', () {
    final ctx = ShuyuanSourceContext('ck-default-path');
    ctx.applyResponseCookies('https://a.test/m/api/list', <String>['x=1']);
    expect(ctx.cookiesForHost('a.test', path: '/m/api/detail'),
        containsPair('x', '1'));
    expect(ctx.cookiesForHost('a.test', path: '/other'),
        containsPair('x', '1'));
    expect(ctx.cookieEntryOf('a.test', 'x')!['path'], '/');
  });

  test('Expires 已过即删除，未来的 Expires 落成时间戳', () {
    final ctx = ShuyuanSourceContext('ck-expires');
    ctx.applyResponseCookies('https://a.test/', <String>[
      'gone=1; Path=/; Expires=Wed, 21 Oct 2015 07:28:00 GMT',
      'keep=2; Path=/; Expires=Wed, 21 Oct 2037 07:28:00 GMT',
    ]);
    expect(ctx.cookieEntryOf('a.test', 'gone'), isNull);
    expect(ctx.cookiesForHost('a.test'), containsPair('keep', '2'));
    expect(ctx.cookieEntryOf('a.test', 'keep')!['expires'], isNotNull);
    expect(ctx.cookieEntryOf('a.test', 'keep')!['s'], isNull);
  });

  test('到期条目在发送前被清理', () {
    final ctx = ShuyuanSourceContext('ck-purge');
    ctx.applyResponseCookies(
        'https://a.test/', <String>['t=1; Path=/; Max-Age=3600']);
    // 直接改小到期时间模拟时间推进。
    ctx.cookieEntryOf('a.test', 't')!['expires'] = '1';
    expect(ctx.cookiesForHost('a.test'), isEmpty);
    expect(ctx.cookieEntryOf('a.test', 't'), isNull);
    expect(ctx.cookiesDirty, isTrue);
  });

  test('会话 cookie 不落盘，Max-Age cookie 带属性持久化', () async {
    final ctx = ShuyuanSourceContext('ck-persist');
    ctx.applyResponseCookies('https://a.test/login', <String>[
      'persist=1; Path=/api; Max-Age=3600; Secure',
      'session=2; Path=/',
    ]);
    await ctx.persistIfNeeded();

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_cookieShardKey);
    expect(raw, isNotNull);
    final store = jsonDecode(raw!) as Map<String, dynamic>;
    final mine = store['ck-persist'] as Map<String, dynamic>;
    final names = <String>[
      for (final v in mine.values) (v as Map<String, dynamic>)['name'] as String,
    ];
    expect(names, isNot(contains('session')));
    final saved = mine.values
        .cast<Map<String, dynamic>>()
        .firstWhere((v) => v['name'] == 'persist');
    expect(saved['value'], '1');
    expect(saved['path'], '/api');
    expect(saved['secure'], '1');
    expect(saved['expires'], isNotNull);

    // 重新装载后属性仍在（Secure 不会退化成全站 cookie）。
    ShuyuanSourceContext.resetForTest();
    final reloaded = await ShuyuanSourceContext.forSource('ck-persist');
    expect(reloaded.cookiesForHost('a.test', path: '/api', secure: true),
        containsPair('persist', '1'));
    expect(reloaded.cookiesForHost('a.test', path: '/api', secure: false),
        isEmpty);
  });

  test('同一 host 的 cookie 数超过上限时按插入顺序裁剪', () {
    final ctx = ShuyuanSourceContext('ck-cap');
    ctx.applyResponseCookies(
      'https://a.test/',
      <String>[for (var i = 0; i < 520; i++) 'k$i=v; Path=/'],
    );
    expect(ctx.cookies.length, lessThanOrEqualTo(512));
    expect(ctx.cookieEntryOf('a.test', 'k0'), isNull);
    expect(ctx.cookieEntryOf('a.test', 'k519'), isNotNull);
  });
}
