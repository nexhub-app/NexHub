import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/novel/novel_image_style.dart';

void main() {
  group('NovelImageStyle.parse', () {
    test('空 / 非 CSS / 无关声明解析为空', () {
      expect(NovelImageStyle.parse(null).isDefault, isTrue);
      expect(NovelImageStyle.parse('').isDefault, isTrue);
      expect(NovelImageStyle.parse('text').isDefault, isTrue);
      expect(NovelImageStyle.parse('inline').isDefault, isTrue);
      expect(NovelImageStyle.parse('height:auto').isDefault, isTrue);
      expect(NovelImageStyle.parse('width:100em').isDefault, isTrue);
      expect(NovelImageStyle.parse('color:red').isDefault, isTrue);
    });

    test('display:none 隐藏（大小写与 !important 都兼容）', () {
      expect(NovelImageStyle.parse('display:none').hidden, isTrue);
      expect(NovelImageStyle.parse('DISPLAY: None !important').hidden, isTrue);
      expect(NovelImageStyle.parse('display:block').hidden, isFalse);
    });

    test('width / max-width 支持 px 与百分比', () {
      final px = NovelImageStyle.parse('width:300px');
      expect(px.widthPx, 300);
      expect(px.resolveWidth(720), 300);

      final pct = NovelImageStyle.parse('width:50%');
      expect(pct.widthFactor, 0.5);
      expect(pct.resolveWidth(720), 360);

      final maxPx = NovelImageStyle.parse('max-width:600px');
      expect(maxPx.resolveWidth(720), 600);
      expect(maxPx.resolveWidth(360), 360);

      final maxPct = NovelImageStyle.parse('max-width:50%');
      expect(maxPct.resolveWidth(720), 360);

      // 超屏百分比夹到可用宽度，不横向溢出。
      expect(NovelImageStyle.parse('width:150%').resolveWidth(720), 720);
    });

    test('max-height 截断显示高度', () {
      final style = NovelImageStyle.parse('max-width:100%;max-height:400px');
      expect(style.clampHeight(1200), 400);
      expect(style.clampHeight(200), 200);
      // 百分比高度不参与（无参照高度）。
      expect(NovelImageStyle.parse('max-height:50%').maxHeightPx, isNull);
    });

    test('多声明混合与多余空白', () {
      final style =
          NovelImageStyle.parse('  max-width : 100% ; height:auto ; \n'
              'width:80%; border:0');
      expect(style.maxWidthFactor, 1.0);
      expect(style.widthFactor, 0.8);
      expect(style.resolveWidth(720), 576);
      expect(style.isDefault, isFalse);
    });
  });
}
