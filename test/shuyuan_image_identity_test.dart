/// 图片缓存键的「书/章身份」隔离（审计 F29-04）：
/// 只有声明了 `ruleContent.imageDecode` 的源才追加身份后缀；身份随书/章变化，
/// 没有书目时回到 URL 键（不影响普通源，也不让既有缓存整体失效）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/core/widgets/source_image.dart';
import 'package:nexhub/features/shuyuan/analyze/image_decoder.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';

PluginConfig _config({String? imageDecode}) {
  final raw = <String, dynamic>{
    'bookSourceUrl': 'https://img.test/',
    'bookSourceName': 'img-identity',
    'bookSourceType': 0,
    if (imageDecode != null)
      'ruleContent': <String, dynamic>{
        'content': '#c@text',
        'imageDecode': imageDecode,
      },
  };
  return ShuyuanAdapter.toPluginConfig(ShuyuanSource.fromJson(raw));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ShuyuanSourceContext.resetForTest();
    JsEngine.resetPoolForTest();
    ShuyuanImageDecoder.register();
  });

  test('未声明 imageDecode 的源不带身份（缓存键保持 URL）', () {
    final config = _config();
    ShuyuanImageDecoder.rememberActiveBook(
      config.id,
      XiaoshuoBook(bookUrl: 'https://img.test/b/1', name: '书'),
      chapterUrl: 'https://img.test/c/1',
    );
    expect(imageIdentitySuffix(config), isNull);
  });

  test('声明 imageDecode：后缀随书/章变化且同身份稳定', () {
    final config = _config(imageDecode: 'result');
    final book = XiaoshuoBook(bookUrl: 'https://img.test/b/1', name: '书');
    ShuyuanImageDecoder.rememberActiveBook(config.id, book,
        chapterUrl: 'https://img.test/c/1');
    final first = imageIdentitySuffix(config);
    expect(first, isNotNull);

    // 同一身份重复登记 → 同后缀（进程间可复用同一份磁盘缓存）。
    ShuyuanImageDecoder.rememberActiveBook(config.id, book,
        chapterUrl: 'https://img.test/c/1');
    expect(imageIdentitySuffix(config), first);

    // 换章 → 换后缀。
    ShuyuanImageDecoder.rememberActiveBook(config.id, book,
        chapterUrl: 'https://img.test/c/2');
    expect(imageIdentitySuffix(config), isNot(first));

    // 换书（同章）→ 也换后缀。
    final other = imageIdentitySuffix(config);
    ShuyuanImageDecoder.rememberActiveBook(
      config.id,
      XiaoshuoBook(bookUrl: 'https://img.test/b/2', name: '另一本'),
      chapterUrl: 'https://img.test/c/2',
    );
    expect(imageIdentitySuffix(config), isNot(other));
  });

  test('没有书目时清空身份', () {
    final config = _config(imageDecode: 'result');
    ShuyuanImageDecoder.rememberActiveBook(
      config.id,
      XiaoshuoBook(bookUrl: 'https://img.test/b/1', name: '书'),
      chapterUrl: 'https://img.test/c/1',
    );
    expect(imageIdentitySuffix(config), isNotNull);
    ShuyuanImageDecoder.rememberActiveBook(config.id, null);
    expect(imageIdentitySuffix(config), isNull);
  });
}
