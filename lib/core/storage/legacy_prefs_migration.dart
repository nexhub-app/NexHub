/// 单键大值持久化的一次性迁移：从 `shared_preferences` 搬进独立文件后端。
///
/// 背景（鸿蒙缺陷账 A9/A10）：`shared_preferences` 底层是平台「轻量级偏好
/// 存储」，大字符串值在部分平台落盘不可靠且失败静默；收藏 / 下载任务 /
/// 历史已改走 [FilePrefsBackend]（独立 JSON 文件 + 原子写 + 备份回退）。
/// RSS 订阅、RSS 文章缓存与按剧集播放器设置属于同一类「整映射重写」的大值，
/// 本文件给它们补同款迁移：首次读取时若文件后端还没有该键、旧偏好里仍有值，
/// 就搬过来并按文件为准。
///
/// 约定与既有三处一致：迁移只在后端是 [FilePrefsBackend] 时发生；旧键保留
/// 不动作兜底（回退旧版本仍能读到）；失败只记日志，不让启动流程中断。
library;

import '../comic/models/reader_preferences.dart';
import '../utils/app_log.dart';
import 'file_prefs_backend.dart';

/// 读取 [key]；文件后端没有而旧偏好键有时就地迁移并返回旧值。
///
/// [tag] 只用于日志前缀（如 `RSS` / `播放设置`），便于定位是哪块数据。
Future<String?> migrateLegacyPrefsValue({
  required PrefsBackend backend,
  required String key,
  required String tag,
}) async {
  final raw = await backend.get(key);
  if (raw != null || backend is! FilePrefsBackend) return raw;
  try {
    final legacy = await const SharedPrefsBackend().get(key);
    if (legacy != null && legacy.isNotEmpty) {
      await backend.set(key, legacy);
      AppLog.instance.i('[$tag] $key 已从偏好存储迁移到独立文件'
          '（${legacy.length} 字节）');
      return legacy;
    }
  } on Object catch (e) {
    AppLog.instance.w('[$tag] $key 迁移旧偏好存储失败: $e');
  }
  return raw;
}
