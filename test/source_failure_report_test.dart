/// 源失败错误契约（搜索页 / 发现页共用）：原因压缩与摘要文本。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/widgets/source_failure_report.dart';

void main() {
  group('shortErrorMessage', () {
    test('压平换行与多余空白，剥掉 Exception 前缀', () {
      expect(
        shortErrorMessage(Exception('加载失败\n  第二行')),
        '加载失败 第二行',
      );
    });

    test('null 得到空串（调用方不用再判空）', () {
      expect(shortErrorMessage(null), '');
    });

    test('超长原因按上限截断并加省略号', () {
      final String text = 'x' * 400;
      final String short = shortErrorMessage(text);
      expect(short.length, 301);
      expect(short.endsWith('…'), isTrue);
    });
  });

  group('SourceFailure.summary', () {
    test('源名 + 原因', () {
      const SourceFailure f =
          SourceFailure(id: 's1', name: '示例源', reason: '连接超时');
      expect(f.summary, '示例源 · 连接超时');
    });

    test('源名缺失时只给原因', () {
      const SourceFailure f =
          SourceFailure(id: 's1', name: '', reason: '连接超时');
      expect(f.summary, '连接超时');
    });

    test('原因为空时只给源名', () {
      const SourceFailure f = SourceFailure(id: 's1', name: '示例源', reason: '');
      expect(f.summary, '示例源');
    });
  });
}
