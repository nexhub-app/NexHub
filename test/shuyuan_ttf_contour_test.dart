/// RJ113：`queryTTF` 的字形键从「glyf 原始字节哈希」改为「轮廓坐标串」
/// （legado `QueryTTF.getGlyfById` 口径）。
///
/// 回归背景：字体反爬的字形与真实字形常常同形不同编码——一边带 hint 指令、
/// 用 int16 增量，另一边无指令、用 short 增量。按字节比对时两者哈希不同，
/// `replaceFont` 反查不到，正文残留乱码。本组测试用合成字体守住：编码差异
/// 不影响匹配、无轮廓与复合字形的口径不变。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';

const int _pua1 = 0xE001;

/// 简单字形：单轮廓；[pts] 为各点的 (Δx, Δy, flag)。
///
/// [flagsRaw] 非空时原样作为 flag 字节序列（用于重复压缩形态）。
Uint8List _simple(List<(int, int, int)> pts,
    {int instructions = 0, List<int>? flagsRaw}) {
  final out = BytesBuilder();
  final header = ByteData(10)
    ..setInt16(0, 1, Endian.big)
    ..setInt16(6, 100, Endian.big)
    ..setInt16(8, 100, Endian.big);
  out.add(header.buffer.asUint8List());
  out.add((ByteData(2)..setUint16(0, pts.length - 1, Endian.big))
      .buffer
      .asUint8List());
  out.add((ByteData(2)..setUint16(0, instructions, Endian.big))
      .buffer
      .asUint8List());
  out.add(Uint8List(instructions));
  if (flagsRaw != null) {
    out.add(flagsRaw);
  } else {
    for (final p in pts) {
      out.addByte(p.$3);
    }
  }
  for (final p in pts) {
    _delta(out, p.$1, p.$3 & 0x02 != 0, p.$3 & 0x10 != 0);
  }
  for (final p in pts) {
    _delta(out, p.$2, p.$3 & 0x04 != 0, p.$3 & 0x20 != 0);
  }
  return out.toBytes();
}

void _delta(BytesBuilder out, int value, bool isShort, bool sameOrPositive) {
  if (isShort) {
    // short 向量恒占 1 字节；零增量要么发 0x00，要么改用 long + 同向位。
    out.addByte(value.abs());
    return;
  }
  if (sameOrPositive) return;
  out.add((ByteData(2)..setInt16(0, value, Endian.big)).buffer.asUint8List());
}

/// 复合字形：组件表 [(flags, glyphIndex, arg1, arg2)]；[trailing] 接在组件
/// 表之后（模拟 WE_HAVE_INSTRUCTIONS 的指令区）。
Uint8List _composite(List<(int, int, int, int)> components, {int trailing = 0}) {
  final out = BytesBuilder();
  out.add((ByteData(10)..setInt16(0, -1, Endian.big)).buffer.asUint8List());
  for (final c in components) {
    final head = ByteData(8)
      ..setUint16(0, c.$1, Endian.big)
      ..setUint16(2, c.$2, Endian.big)
      ..setInt16(4, c.$3, Endian.big)
      ..setInt16(6, c.$4, Endian.big);
    out.add(head.buffer.asUint8List());
  }
  if (trailing > 0) {
    out.add((ByteData(2)..setUint16(0, trailing, Endian.big)).buffer.asUint8List());
    out.add(Uint8List(trailing));
  }
  return out.toBytes();
}

/// 合成一个最小 TTF：
/// - `A`(0x41) → 正方形轮廓，int16 增量 + 4 字节 hint 指令；
/// - 0xE001 → 同一轮廓，short 增量、无指令（字节完全不同）；
/// - 0xE002 → flag 重复压缩的点列；0xE003 → 同一点列的 int16 形态；
/// - 0xE004 → 复合字形；0xE005 → 同结构、尾部指令区更长。
Uint8List buildTestFont() {
  // 正方形 (0,0)(100,0)(100,100)(0,100)，以增量给出。
  const square = <(int, int, int)>[
    (0, 0, 0x31), // long/long：Δ=0 由「同向位」表达
    (100, 0, 0x01),
    (0, 100, 0x01),
    (-100, 0, 0x01),
  ];
  // 与上面同一个正方形，换成 short 增量（零增量发 0x00）。
  const squareShort = <(int, int, int)>[
    (0, 0, 0x37),
    (100, 0, 0x37),
    (0, 100, 0x37),
    (-100, 0, 0x07),
  ];
  const trail = <(int, int, int)>[
    (-1, -5, 0x07),
    (-2, -6, 0x07),
    (-3, -7, 0x07),
    (-4, -8, 0x07),
  ];
  const trailLong = <(int, int, int)>[
    (-1, -5, 0x01),
    (-2, -6, 0x01),
    (-3, -7, 0x01),
    (-4, -8, 0x01),
  ];
  final glyphs = <Uint8List>[
    Uint8List(0),
    _simple(square, instructions: 4),
    _simple(squareShort),
    _simple(trail, flagsRaw: <int>[0x0F, 3]),
    _simple(trailLong),
    _composite(<(int, int, int, int)>[(0x23, 1, 10, 20), (0x103, 2, -5, 5)],
        trailing: 2),
    _composite(<(int, int, int, int)>[(0x23, 1, 10, 20), (0x103, 2, -5, 5)],
        trailing: 4),
  ];

  // loca（short：偏移 / 2），每个字形补齐到偶数长度。
  final loca = BytesBuilder();
  var offset = 0;
  void pushOffset() =>
      loca.add((ByteData(2)..setUint16(0, offset ~/ 2, Endian.big)).buffer.asUint8List());
  pushOffset();
  final glyf = BytesBuilder();
  for (final g in glyphs) {
    glyf.add(g);
    offset += g.length;
    if (offset.isOdd) {
      glyf.addByte(0);
      offset++;
    }
    pushOffset();
  }

  final head = ByteData(54)
    ..setUint32(0, 0x00010000, Endian.big)
    ..setUint32(12, 0x5F0F3CF5, Endian.big)
    ..setUint16(18, 1000, Endian.big)
    ..setInt16(40, 100, Endian.big)
    ..setInt16(42, 100, Endian.big);

  final maxp = ByteData(32)
    ..setUint32(0, 0x00010000, Endian.big)
    ..setUint16(4, glyphs.length, Endian.big)
    ..setUint16(6, 4, Endian.big)
    ..setUint16(8, 1, Endian.big);

  // cmap format 4：0x41 → gid 1；0xE001–0xE005 → gid 2–6。
  // 布局：头 14 + endCode + reservedPad + startCode + idDelta + idRangeOffset
  // + glyphIdArray。
  const segCount = 3;
  const cmapLength = 14 + 2 + segCount * 8 + 5 * 2;
  final cmap = ByteData(cmapLength)
    ..setUint16(0, 4, Endian.big)
    ..setUint16(2, cmapLength, Endian.big)
    ..setUint16(6, segCount * 2, Endian.big)
    ..setUint16(8, 4, Endian.big)
    ..setUint16(10, 1, Endian.big)
    ..setUint16(12, 2, Endian.big);
  var o = 14;
  for (final end in <int>[0x41, _pua1 + 4, 0xFFFF]) {
    cmap.setUint16(o, end, Endian.big);
    o += 2;
  }
  o += 2; // reservedPad
  for (final start in <int>[0x41, _pua1, 0xFFFF]) {
    cmap.setUint16(o, start, Endian.big);
    o += 2;
  }
  cmap.setUint16(o, (1 - 0x41) & 0xFFFF, Endian.big);
  cmap.setUint16(o + 2, 0, Endian.big);
  cmap.setUint16(o + 4, 1, Endian.big);
  o += 6;
  cmap.setUint16(o, 0, Endian.big);
  cmap.setUint16(o + 2, (segCount - 1) * 2, Endian.big);
  cmap.setUint16(o + 4, 0, Endian.big);
  for (var i = 0; i < 5; i++) {
    cmap.setUint16(o + 6 + i * 2, 2 + i, Endian.big);
  }

  final tables = <(String, Uint8List)>[
    ('head', head.buffer.asUint8List()),
    ('maxp', maxp.buffer.asUint8List()),
    ('cmap', cmap.buffer.asUint8List()),
    ('loca', loca.toBytes()),
    ('glyf', glyf.toBytes()),
  ];
  final file = BytesBuilder();
  final directory = ByteData(12 + tables.length * 16)
    ..setUint32(0, 0x00010000, Endian.big)
    ..setUint16(4, tables.length, Endian.big);
  var offset32 = 12 + tables.length * 16;
  for (var i = 0; i < tables.length; i++) {
    final (tag, data) = tables[i];
    final entry = 12 + i * 16;
    for (var c = 0; c < 4; c++) {
      directory.setUint8(entry + c, tag.codeUnitAt(c));
    }
    directory.setUint32(entry + 8, offset32, Endian.big);
    directory.setUint32(entry + 12, data.length, Endian.big);
    offset32 += (data.length + 3) & ~3;
  }
  file.add(directory.buffer.asUint8List());
  for (final (_, data) in tables) {
    file.add(data);
    file.add(Uint8List((4 - data.length % 4) % 4));
  }
  return file.toBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RJ113 字形轮廓键', () {
    late JsEngine e;

    setUp(() {
      e = JsEngine();
      e.eval("var f = java.queryTTF('${base64Encode(buildTestFont())}')");
    });

    test('同形不同编码的字形得到同一个键，并能反查到真实字符', () {
      const key = '0,0|100,0|100,100|0,100';
      expect(e.eval('typeof f.getGlyfByUnicode(0x41)'), 'string');
      expect(e.eval('f.getGlyfByUnicode(0x41)'), key);
      // 0xE001 与 A 轮廓相同，但一个带 hint 指令用 int16 增量、一个无指令
      // 用 short 增量：按原始字节比对时两者不同。
      expect(e.eval('f.getGlyfByUnicode(0xE001)'), key);
      expect(e.eval('f.getUnicodeByGlyf(f.getGlyfByUnicode(0xE001))'), '65');
    });

    test('flag 重复压缩不影响匹配', () {
      const key = '-1,-5|-3,-11|-6,-18|-10,-26';
      expect(e.eval('f.getGlyfByUnicode(0xE002)'), key);
      expect(e.eval('f.getGlyfByUnicode(0xE003)'), key);
      expect(e.eval('f.getUnicodeByGlyf(f.getGlyfByUnicode(0xE003))'), '57346');
    });

    test('复合字形按组件表比较，尾部指令不参与', () {
      expect(e.eval('f.getGlyfByUnicode(0xE004)'), startsWith('['));
      expect(
          e.eval('f.getGlyfByUnicode(0xE005) === f.getGlyfByUnicode(0xE004)'),
          'true');
    });

    test('legado 公开方法名与缺失值口径', () {
      expect(e.eval('f.getGlyfIdByUnicode(0x41)'), '1');
      expect(e.eval('f.getGlyfIdByUnicode(0x99)'), '0');
      expect(e.eval('f.getGlyfById(2)'), '0,0|100,0|100,100|0,100');
      // 没有轮廓（.notdef）：返回 null，反查为 0。
      expect(e.eval('f.getGlyfById(0) === null'), 'true');
      expect(e.eval('String(f.getUnicodeByGlyf(null))'), '0');
      expect(e.eval('String(f.getUnicodeByGlyf(""))'), '0');
      expect(e.eval('String(f.getUnicodeByGlyf("9,9"))'), '0');
    });

    test('仍接受早期的 glyf 原始字节数组入参', () {
      expect(e.eval('String(f.getUnicodeByGlyf(new Uint8Array(0)))'), '0');
    });

    test('replaceFont：同形反爬字符被还原，缺字形按 filter 处理', () {
      expect(
          e.eval(
              "java.replaceFont('\uE001\uE002x\uE0FF', f, f, false)"
              ".split('').map(function (c) { return c.charCodeAt(0); }).join(',')"),
          '65,57346,120,57599');
      expect(
          e.eval(
              "java.replaceFont('\uE001\uE002x\uE0FF', f, f, true)"
              ".split('').map(function (c) { return c.charCodeAt(0); }).join(',')"),
          '65,57346');
    });

    test('真实字体：反查结果自洽', () {
      final real = base64Encode(
          File('assets/fonts/SmileySans-Oblique.ttf').readAsBytesSync());
      e.eval("var r = java.queryTTF('$real')");
      expect(e.eval('typeof r.getGlyfByUnicode(0x4e2d)'), 'string');
      for (final cp in <int>[0x30, 0x41, 0x4e2d, 0x6587]) {
        // 反查到的码点，其轮廓键必须与原码点一致。
        expect(
            e.eval('r.getGlyfByUnicode(r.getUnicodeByGlyf(r.getGlyfByUnicode($cp)))'
                ' === r.getGlyfByUnicode($cp)'),
            'true',
            reason: 'U+${cp.toRadixString(16)}');
      }
    });
  });
}
