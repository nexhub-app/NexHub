/// 发现页 `<useweb>` 完整 HTML 布局的解析回归。
///
/// 书源把整个发现页声明成一个 `<useweb>HTML</useweb>`（如「书城导航」布局）
/// 时，exploreUrl 的 `<js>` 返回 75KB HTML 而不是 `名称::URL` 分类文本。
/// 旧实现把整段 HTML 当成一条 title 巨大的分类项——界面只显示 1 项、
/// 错误面板却显示「无错误」，用户以为发现页打不开。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/explore_kind.dart';
import 'package:nexhub/features/shuyuan/web_book/web_book_types.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('整串 <useweb> 返回单一 webview 项，HTML 原样保留在 url', () {
    const html = '<!doctype html><html><body>书城</body></html>';
    // 直接传求值后的 HTML（真实路径是 <js> 求值后得到同样字符串）。
    final kinds = parseExploreKinds('<useweb>$html</useweb>');
    expect(kinds, hasLength(1));
    expect(kinds.first.title, '书城导航');
    expect(kinds.first.type, 'useweb');
    expect(kinds.first.recognizedType, ExploreKindType.webview);
    expect(kinds.first.url, contains('<html>'));
  });

  test('普通分类文本不受影响', () {
    final kinds = parseExploreKinds('玄幻::/x\n修真::/y');
    expect(kinds.length, 2);
    expect(kinds.every((k) => k.isBrowsable), isTrue);
  });
}
