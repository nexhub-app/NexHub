/// 分类 URL 规则的页码能力判定（`supportsPageSelectionRuleUrl`）。
///
/// 这些是纯字符串/词法判定，放在单独的测试文件里，不依赖 UI 依赖链
/// （widget 测试文件在部分环境下会因平台插件无法加载）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/utils/page_selection_rule.dart';

void main() {
  test('表达式 / 脚本 / 备选页语法可跳页', () {
    expect(supportsPageSelectionRuleUrl('/cat?page={{page}}'), isTrue);
    expect(supportsPageSelectionRuleUrl('/cat?page={{ page + 1 }}'), isTrue);
    expect(supportsPageSelectionRuleUrl('/cat?p=<js>"/x?p="+page</js>'), isTrue);
    expect(supportsPageSelectionRuleUrl('@js:"/cat?p="+page'), isTrue);
    expect(supportsPageSelectionRuleUrl('@js:cond ? page : 1'), isTrue);
    expect(supportsPageSelectionRuleUrl('/list<,_2,_3>.html'), isTrue);
    expect(supportsPageSelectionRuleUrl('/cat?p=<page>'), isTrue);
    expect(supportsPageSelectionRuleUrl('/cat?p=《page》'), isTrue);
  });

  test('非页码引用不触发（属性访问 / 对象键 / 本地声明 / 字符串）', () {
    expect(supportsPageSelectionRuleUrl('/cat1'), isFalse);
    expect(supportsPageSelectionRuleUrl('   '), isFalse);
    expect(supportsPageSelectionRuleUrl('/cat?p={{key}}'), isFalse);
    expect(supportsPageSelectionRuleUrl('/cat?p={{obj.page}}'), isFalse);
    expect(supportsPageSelectionRuleUrl('@js:obj.page'), isFalse);
    expect(supportsPageSelectionRuleUrl('@js:{page: 1}'), isFalse);
    expect(supportsPageSelectionRuleUrl('@js:{"page": 1}'), isFalse);
    expect(supportsPageSelectionRuleUrl('@js:"page".length'), isFalse);
    expect(
        supportsPageSelectionRuleUrl('@js:var page = 3; "/cat?p=" + page'),
        isFalse);
  });

  test('正则字面量里的 page 不算变量，除号不被误当正则', () {
    expect(supportsPageSelectionRuleUrl('@js:/page/.test(url)'), isFalse);
    expect(supportsPageSelectionRuleUrl(r'@js:url.replace(/\?page=\d+/, "")'),
        isFalse);
    expect(supportsPageSelectionRuleUrl('@js:return /page/.test(url)'),
        isFalse);
    expect(supportsPageSelectionRuleUrl(r'@js:[/page/, /p/].length'), isFalse);
    // 正则与变量混用：仍然算引用
    expect(
        supportsPageSelectionRuleUrl(
            r'@js:url.replace(/page=\d+/, "page=" + page)'),
        isTrue);
    // 除号后面的 page 正常识别（放宽正则判定不能把后续整段吞掉）
    expect(
        supportsPageSelectionRuleUrl('@js:x = a / b; "/cat?p=" + page'),
        isTrue);
    expect(supportsPageSelectionRuleUrl('@js:x = a / b; "/cat"'), isFalse);
    // 模板字符串插值仍算引用
    expect(supportsPageSelectionRuleUrl(r'@js:`/cat?p=${page}`'), isTrue);
  });
}
