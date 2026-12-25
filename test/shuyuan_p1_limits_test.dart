/// P1 局限收口批回归（对照 legado md3，2026-11-29）：
/// - PE103：在线文本判定排除本地/WebDAV 来源；
/// - PE106：整章替换后行内 `<img>` 仍按出现位置还原为图块；
/// - RJ05：空白 JS 段按基准求值（收敛空串），JS 数组项不过空串；
/// - RJ104：getTxtInFolder 在子文件解码未结算前不删目录；
/// - RJ110：SymmetricCrypto 的 setIv 链式与 decryptHex/decryptBase64 面；
/// - UN32：java.upLoginData / reLoginView 回传登录表单增量。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/novel_block.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/rule_content.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/web_book/book_content.dart';

AnalyzeRule _rule(String html) => AnalyzeRule()
  ..setContent(html, 'https://e.test/')
  ..setBaseUrl('https://e.test/');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PE103 在线文本判定（legado isLocal/isOnLineTxt）', () {
    test('本地来源即使 type=0 且 http 地址也不算在线文本', () {
      expect(
        XiaoshuoBook(
                bookUrl: 'https://e.test/b',
                name: 'n',
                type: 0,
                origin: XiaoshuoBook.kLocalOriginTag)
            .isOnLineTxtBook,
        isFalse,
      );
      expect(
        XiaoshuoBook(
                bookUrl: 'https://e.test/b',
                name: 'n',
                type: 0,
                origin: '${XiaoshuoBook.kWebDavOriginTag}nas/b')
            .isOnLineTxtBook,
        isFalse,
      );
    });

    test('在线文本与本地位互斥', () {
      expect(
        XiaoshuoBook(bookUrl: 'https://e.test/b', name: 'n').isOnLineTxtBook,
        isTrue,
      );
      expect(
        XiaoshuoBook(
                bookUrl: 'https://e.test/b',
                name: 'n',
                type: 8,
                origin: XiaoshuoBook.kLocalOriginTag)
            .isOnLineTxtBook,
        isFalse,
      );
      expect(
        XiaoshuoBook(bookUrl: '/sdcard/b.txt', name: 'n', type: 8)
            .isOnLineTxtBook,
        isTrue,
      );
    });
  });

  group('PE106 行内图片还原', () {
    List<NovelBlock> finalize(List<NovelBlock> blocks) =>
        BookContent.finalizeChapter(
          blocks: blocks,
          contentRule: ContentRule(),
          analyzeRule: _rule(''),
          mediaSource: false,
        );

    test('文字与图片同行时按位置拆成 文本/图片/文本', () {
      final out = finalize(<NovelBlock>[
        const NovelTextBlock('前文<img src="https://e.test/a.png">后文'),
      ]);
      expect(out.length, 3);
      expect((out[0] as NovelTextBlock).text.trim(), '前文');
      expect((out[1] as NovelImageBlock).url, 'https://e.test/a.png');
      expect((out[2] as NovelTextBlock).text.trim(), '后文');
    });

    test('同一 URL 重复出现时各自保留选项身份', () {
      final out = finalize(<NovelBlock>[
        const NovelTextBlock('x'),
        const NovelImageBlock('https://e.test/i.png', clickScript: 'a()'),
        const NovelImageBlock('https://e.test/i.png', inline: true),
      ]);
      final images = out.whereType<NovelImageBlock>().toList();
      expect(images.length, 2);
      expect(images[0].clickScript, 'a()');
      expect(images[1].inline, isTrue);
    });
  });

  group('RJ05 JS 完成值归一', () {
    test('纯空白 JS 段按基准求值（收敛为空串，不透传上游）', () {
      final out = _rule('<a href="/x">y</a>').getString(r'a.0@href@js:   ');
      expect(out, '');
    });

    test('JS 数组项不过空串', () {
      final out = _rule('<a href="/x">y</a>')
          .getStringList(r"""a.0@href@js:['a','','b']""");
      expect(out, <String>['a', '', 'b']);
    });
  });

  group('RJ104 目录删除时机', () {
    test('子文件解码未结算时保留目录，结算后才删', () {
      final ctx = ShuyuanSourceContext('src-folder-defer');
      final e = JsEngine();
      final first = ShuyuanSourceContext.run(
        ctx,
        () => e.eval("__fsBytes['d/a.txt'] = 'AQ==';\n"
            "r1 = java.getTxtInFolder('d');\n"
            "typeof __fsBytes['d/a.txt']"),
      );
      expect(first, 'string');
      expect(ctx.fileOpPending, isNotEmpty);
    });

    test('目录内无待解码文件时立即删除', () {
      final ctx = ShuyuanSourceContext('src-folder-direct');
      final e = JsEngine();
      final out = ShuyuanSourceContext.run(
        ctx,
        () => e.eval("__cacheFiles['z/a.txt'] = 'A';\n"
            "r = java.getTxtInFolder('z');\n"
            "r + '|' + (__cacheFiles['z/a.txt'] === undefined ? 'gone' : 'here')"),
      );
      expect(out, 'A|gone');
    });
  });

  group('RJ110 SymmetricCrypto 面', () {
    JsEngine engine() => JsEngine();

    test('setIv 链式调用后可加解密', () {
      final e = engine();
      const key = '0123456789abcdef';
      const iv = 'abcdefghijklmnop';
      final cipher = e.eval("java.createSymmetricCrypto("
          "'AES/CBC/PKCS5Padding', '$key').setIv('$iv').encryptBase64('hello')");
      expect(cipher, isNotEmpty);
      expect(
        e.eval("java.createSymmetricCrypto('AES/CBC/PKCS5Padding', '$key')"
            ".setIv('$iv').decryptStr('$cipher')"),
        'hello',
      );
    });

    test('decryptHex / decryptBase64 与 encryptHex / encryptBase64 对称', () {
      final e = engine();
      const key = '0123456789abcdef';
      final hex = e.eval("java.createSymmetricCrypto('AES/ECB/PKCS5Padding',"
          " '$key').encryptHex('测试')");
      expect(
        e.eval("String(java.createSymmetricCrypto('AES/ECB/PKCS5Padding',"
            " '$key').decryptHex('$hex').length)"),
        '6',
      );
      final b64 = e.eval("java.createSymmetricCrypto('AES/ECB/PKCS5Padding',"
          " '$key').encryptBase64('ab')");
      expect(
        e.eval("String(java.createSymmetricCrypto('AES/ECB/PKCS5Padding',"
            " '$key').decryptBase64('$b64').length)"),
        '2',
      );
    });
  });

  group('UN32 登录表单回传', () {
    test('upLoginData 的键值对象进入待回写队列', () {
      final ctx = ShuyuanSourceContext('src-login-push');
      final e = JsEngine();
      ShuyuanSourceContext.run(ctx, () => e.eval('java.upLoginData({u:"1"})'));
      expect(ctx.pendingLoginPushes.length, 1);
      expect(ctx.pendingLoginPushes.first.delta?['u'], '1');
    });

    test('登录上下文里 reLoginView 只重载表单；其他上下文仍刷新分类', () {
      final ctx = ShuyuanSourceContext('src-login-reload');
      final e = JsEngine();
      ShuyuanSourceContext.run(
        ctx,
        () => e.eval('globalThis.__syInLoginScript = true; java.reLoginView()'),
      );
      expect(ctx.loginViewReloadRequested, isTrue);
      expect(ctx.kindRefreshRequested, isFalse);

      final ctx2 = ShuyuanSourceContext('src-explore-reload');
      ShuyuanSourceContext.run(ctx2, () => e.eval('java.reLoginView()'));
      expect(ctx2.kindRefreshRequested, isTrue);
    });
  });
}
