/// 背景图本地副本管理（P4-2）。
///
/// 选图后把外部文件复制进应用私有目录（`<应用支持目录>/backdrop/`）：
/// - 源文件日后被移动 / 删除不影响背景显示；
/// - 每次导入用新文件名，避免 `FileImage` 按路径缓存到旧图；
/// - 导入前先解码校验，损坏 / 非图片文件直接拒绝，不留半成品；
/// - 替换 / 清除时只清理本受管目录内的旧副本，绝不动用户源文件。
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 背景图副本存储。
class BackgroundImageStore {
  BackgroundImageStore({Future<Directory> Function()? supportDirProvider})
      : _supportDirProvider =
            supportDirProvider ?? getApplicationSupportDirectory;

  /// 受管目录名（应用私有目录下的子目录）。
  static const String dirName = 'backdrop';

  final Future<Directory> Function() _supportDirProvider;

  Future<Directory> _managedDir() async {
    final Directory support = await _supportDirProvider();
    final Directory dir = Directory(p.join(support.path, dirName));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// 路径是否位于受管目录内（只有受管副本才允许被清理）。
  Future<bool> isManaged(String? path) async {
    if (path == null || path.isEmpty) return false;
    try {
      final Directory dir = await _managedDir();
      return p.equals(p.dirname(p.normalize(path)), p.normalize(dir.path));
    } on Object {
      return false;
    }
  }

  /// 导入背景图：校验可解码后复制进受管目录，返回副本路径。
  ///
  /// 源文件不存在 / 不可读 / 无法解码 / 复制失败一律返回 null（调用方保持
  /// 原有背景不变）；成功后会清理受管目录内其它旧副本。
  Future<String?> importFrom(String sourcePath) async {
    final File source = File(sourcePath);
    try {
      if (!source.existsSync()) return null;
      final ui.Codec codec = await ui.instantiateImageCodec(
        await source.readAsBytes(),
        targetWidth: 64,
        allowUpscaling: false,
      );
      final ui.FrameInfo frame = await codec.getNextFrame();
      frame.image.dispose();
      codec.dispose();
    } on Object {
      return null;
    }

    try {
      final Directory dir = await _managedDir();
      final String ext = p.extension(sourcePath).toLowerCase();
      final String name =
          'background_${DateTime.now().millisecondsSinceEpoch}${ext.isEmpty ? '.img' : ext}';
      final String targetPath = p.join(dir.path, name);
      final File target = await source.copy(targetPath);
      await _deleteOtherFiles(dir, keep: target.path);
      return target.path;
    } on Object {
      return null;
    }
  }

  /// 删除受管目录内的旧副本（非受管路径不处理）。
  Future<void> deleteIfManaged(String? path) async {
    if (path == null || path.isEmpty) return;
    try {
      if (!await isManaged(path)) return;
      final File file = File(path);
      if (await file.exists()) await file.delete();
    } on Object {
      // 清理失败不影响设置切换。
    }
  }

  Future<void> _deleteOtherFiles(Directory dir, {required String keep}) async {
    try {
      await for (final FileSystemEntity entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (p.equals(entity.path, keep)) continue;
        try {
          await entity.delete();
        } on Object {
          // 单个旧副本删不掉不影响新背景使用。
        }
      }
    } on Object {
      // 目录列举失败（权限等）时保留旧副本，不阻断导入。
    }
  }
}
