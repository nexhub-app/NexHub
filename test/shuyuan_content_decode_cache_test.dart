/// 书源正文插图解码（imageDecode）读取持久 cache 的回归（§130.4①）：
/// 取图/解码走同步脚本上下文，无法 await 读盘；启动预热把持久 cache
/// 读回内存镜像，同步上下文补种后脚本可读到 cache.put 落盘的条目。
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/features/shuyuan/analyze/image_decoder.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

PluginConfig _config({String? imageDecode}) =>
    ShuyuanAdapter.toPluginConfig(ShuyuanSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://content-cache.test/',
      'bookSourceName': 'content-cache',
      'bookSourceType': 0,
      'ruleContent': <String, dynamic>{
        'content': '#content',
        if (imageDecode != null) 'imageDecode': imageDecode,
      },
    }));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  test('正文插图解码脚本读取持久 cache（同步上下文补种，§130.4①）', () async {
    final cfg = _config(
      imageDecode: 'var k = cache.get("contentKey"); '
          'if (k == null) { result } else { '
          'result.map(function (b) { return b ^ parseInt(k, 10); }) }',
    );
    // 主上下文写入并落盘脚本缓存（legado CacheManager 对等）。
    final writer = await ShuyuanSourceContext.forSource(cfg.id);
    final engine = JsEngine();
    ShuyuanSourceContext.run(writer, () {
      engine.eval("cache.put('contentKey', '5', 300);");
    });
    await writer.persistIfNeeded();
    // 模拟重启：清空内存镜像，由启动预热重新读入。
    ShuyuanSourceContext.resetForTest();
    await ShuyuanSourceContext.warmCookieCache();
    final decoded = ShuyuanImageDecoder.decodeContent(
        cfg, 'https://content-cache.test/a.jpg', Uint8List.fromList(<int>[0, 1]));
    expect(decoded, Uint8List.fromList(<int>[5, 4]));
  });
}
