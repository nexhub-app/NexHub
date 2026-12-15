/// `AnalyzeRule.setRedirectUrl` 的覆盖守卫（审计 §100.3.1）：
/// 对齐 legado —— `data:` 形态与 `new URL(url)` 解析失败的串都不覆盖
/// 上一次有效的 redirectUrl。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';

void main() {
  test('合法 URL 更新并回传 redirectUrl', () {
    final r = AnalyzeRule();
    expect(r.setRedirectUrl('https://h.test/dir/page.html'),
        'https://h.test/dir/page.html');
    expect(r.redirectUrl, 'https://h.test/dir/page.html');
  });

  test('data: URL 不覆盖旧值', () {
    final r = AnalyzeRule()
      ..setRedirectUrl('https://h.test/dir/page.html');
    expect(r.setRedirectUrl('data:text/html;base64,PGRpdj4='),
        'https://h.test/dir/page.html');
    expect(r.setRedirectUrl('data:image/png;base64,AAAA'),
        'https://h.test/dir/page.html');
    // 无 `;base64,` 的 data 文本同样不能当成有效基址。
    expect(r.setRedirectUrl('data:text/html,<b>x</b>'),
        'https://h.test/dir/page.html');
    expect(r.redirectUrl, 'https://h.test/dir/page.html');
  });

  test('非法 / 无协议 URL 不覆盖旧值', () {
    final r = AnalyzeRule()
      ..setRedirectUrl('https://h.test/dir/page.html');
    for (final bad in <String>[
      '',
      'abc',
      '/rel/path',
      '//h.test/dir',
      'javascript:void(0)',
      'httpx://h.test/a',
      'ws://h.test/a',
    ]) {
      expect(r.setRedirectUrl(bad), 'https://h.test/dir/page.html',
          reason: '「$bad」不应覆盖旧基址');
    }
    expect(r.redirectUrl, 'https://h.test/dir/page.html');
  });

  test('没有旧值时非法 URL 让 redirectUrl 保持 null', () {
    final r = AnalyzeRule();
    expect(r.setRedirectUrl('/only/relative'), isNull);
    expect(r.redirectUrl, isNull);
    expect(r.setRedirectUrl('https://h.test/x'), 'https://h.test/x');
  });
}
