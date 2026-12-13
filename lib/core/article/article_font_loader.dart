/// 文章阅读设置的加载器（读取字体文件并注册字族）。
///
/// 阅读设置面板与文章页共用：面板里换字体后当下预览，文章页打开时也要能用到
/// 上次选的那份字体文件。注册是幂等的，重复调用不会重复加载。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show ByteData, FontLoader;

import 'article_reading_preferences.dart';

/// 已加载过的字体文件（同一进程内只注册一次）。
final Set<String> _loadedArticleFonts = <String>{};

/// 从字体文件路径加载并注册字族（.ttf/.otf）。
///
/// 失败不抛错：字族回退系统默认，不影响阅读与设置面板。
Future<void> ensureArticleFontLoaded(String path) async {
  if (path.isEmpty || _loadedArticleFonts.contains(path)) return;
  try {
    final File file = File(path);
    if (!await file.exists()) return;
    final Uint8List bytes = await file.readAsBytes();
    final FontLoader loader =
        FontLoader(ArticleReadingPreferences.customLoadedFontFamily);
    loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();
    _loadedArticleFonts.add(path);
  } on Object {
    // 加载失败不阻塞阅读，字族回退系统默认。
  }
}
