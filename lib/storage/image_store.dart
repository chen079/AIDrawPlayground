import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domain/image_utils.dart';

/// 基于 SHA-256 的内容寻址本地图片仓库，避免重复存储并支持离线快速访问
class ImageStore {
  Directory? _dir;
  final Directory? customDir;
  final Map<String, String> _pathCache = {};

  ImageStore({this.customDir});

  Future<Directory> get imagesDir async {
    if (_dir != null) return _dir!;
    final base = customDir ??
        Directory(p.join((await getApplicationDocumentsDirectory()).path, 'images'));
    if (!await base.exists()) {
      await base.create(recursive: true);
    }
    _dir = base;
    return base;
  }

  /// 保存图片字节并返回唯一 imageId（格式：`<sha256>.<ext>`）
  Future<String> saveBytes(Uint8List bytes, {String? mimeType}) async {
    final mime = mimeType ?? ImageUtils.detectMimeFromBytes(bytes);
    final ext = ImageUtils.extensionFromMime(mime);
    final hash = ImageUtils.sha256Hex(bytes);
    final id = '$hash.$ext';
    final dir = await imagesDir;
    final filePath = p.join(dir.path, id);
    final file = File(filePath);
    if (!await file.exists()) {
      await file.writeAsBytes(bytes, flush: true);
    }
    _pathCache[id] = filePath;
    return id;
  }

  Future<String?> getFilePath(String imageId) async {
    final cached = _pathCache[imageId];
    if (cached != null && await File(cached).exists()) return cached;
    final dir = await imagesDir;
    final filePath = p.join(dir.path, imageId);
    if (await File(filePath).exists()) {
      _pathCache[imageId] = filePath;
      return filePath;
    }
    return null;
  }

  File fileForSync(String imageId) {
    final cached = _pathCache[imageId];
    if (cached != null) return File(cached);
    final base = _dir?.path ?? customDir?.path ?? '';
    return File(p.join(base, imageId));
  }

  Future<Uint8List?> readBytes(String imageId) async {
    final filePath = await getFilePath(imageId);
    if (filePath == null) return null;
    return File(filePath).readAsBytes();
  }

  Future<String?> readAsDataUrl(String imageId) async {
    final bytes = await readBytes(imageId);
    if (bytes == null) return null;
    final ext = p.extension(imageId);
    final mime = ext.isNotEmpty
        ? ImageUtils.mimeFromExtension(ext)
        : ImageUtils.detectMimeFromBytes(bytes);
    return ImageUtils.bytesToDataUrl(bytes, mimeType: mime);
  }

  Future<void> deleteIfUnreferenced(
    Iterable<String> candidateIds,
    Set<String> stillReferencedIds,
  ) async {
    for (final id in candidateIds) {
      if (stillReferencedIds.contains(id)) continue;
      final filePath = await getFilePath(id);
      if (filePath != null) {
        try {
          await File(filePath).delete();
        } catch (_) {}
      }
      _pathCache.remove(id);
    }
  }

  /// 按指定 imageId 写入字节（供云同步下载恢复原 ID 使用）
  Future<void> saveRawWithId(String imageId, Uint8List bytes) async {
    final dir = await imagesDir;
    final safeName = p.basename(imageId);
    final filePath = p.join(dir.path, safeName);
    final file = File(filePath);
    if (!await file.exists()) {
      await file.writeAsBytes(bytes, flush: true);
    }
    _pathCache[safeName] = filePath;
  }

  Future<Set<String>> listImageIds() async {
    final dir = await imagesDir;
    final ids = <String>{};
    await for (final entity in dir.list()) {
      if (entity is File) {
        ids.add(p.basename(entity.path));
      }
    }
    return ids;
  }

  Future<int> calculateTotalBytes() async {
    final stats = await getStorageStats();
    return stats.bytes;
  }

  Future<({int count, int bytes})> getStorageStats() async {
    final dir = await imagesDir;
    var count = 0;
    var total = 0;
    await for (final entity in dir.list()) {
      if (entity is File) {
        count++;
        total += await entity.length();
      }
    }
    return (count: count, bytes: total);
  }

  Future<void> clearAllImages() async {
    final dir = await imagesDir;
    if (await dir.exists()) {
      await for (final entity in dir.list()) {
        if (entity is File) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    }
    _pathCache.clear();
  }
}
