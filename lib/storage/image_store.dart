import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domain/image_utils.dart';

/// 基于 SHA-256 的内容寻址本地图片仓库，同时支持以 `local:<path>` 前缀零复制直连外部本地文件
class ImageStore {
  static const String linkedFilePrefix = 'local:';

  static bool isLinkedFileId(String imageId) =>
      imageId.startsWith(linkedFilePrefix);

  static String linkedFilePath(String imageId) =>
      imageId.substring(linkedFilePrefix.length);

  static String makeLinkedFileId(String filePath) =>
      '$linkedFilePrefix${p.normalize(filePath)}';

  Directory? _dir;
  final Directory? customDir;
  final Map<String, String> _pathCache = {};
  Set<String>? _knownIds;

  ImageStore({this.customDir});

  /// 启动时预热目录与已知图片索引，使后续列表渲染可 O(1) 同步命中路径、避免滚动期 FutureBuilder 与磁盘 stat 抖动
  Future<void> warmup() async {
    final dir = await imagesDir;
    final ids = <String>{};
    final nextCache = <String, String>{};
    await for (final entity in dir.list()) {
      if (entity is File) {
        try {
          if (await entity.length() <= 0) continue;
        } catch (_) {
          continue;
        }
        final name = p.basename(entity.path);
        ids.add(name);
        nextCache[name] = entity.path;
      }
    }
    _pathCache
      ..clear()
      ..addAll(nextCache);
    _knownIds = ids;
  }

  /// 同步 O(1) 查询已缓存或已预热的图片绝对路径（零磁盘 I/O，用于高速滚动列表直接渲染）
  String? getFilePathSync(String imageId) {
    if (isLinkedFileId(imageId)) {
      return linkedFilePath(imageId);
    }
    final cached = _pathCache[imageId];
    if (cached != null) return cached;
    final baseDir = _dir ?? customDir;
    if (baseDir != null && _knownIds != null && _knownIds!.contains(imageId)) {
      final path = p.join(baseDir.path, imageId);
      _pathCache[imageId] = path;
      return path;
    }
    return null;
  }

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
    _knownIds?.add(id);
    return id;
  }

  Future<String?> getFilePath(String imageId) async {
    if (isLinkedFileId(imageId)) {
      final fp = linkedFilePath(imageId);
      return await File(fp).exists() ? fp : null;
    }
    final cached = _pathCache[imageId];
    if (cached != null) return cached;
    final dir = await imagesDir;
    final filePath = p.join(dir.path, imageId);
    if (await File(filePath).exists()) {
      _pathCache[imageId] = filePath;
      _knownIds?.add(imageId);
      return filePath;
    }
    return null;
  }

  File fileForSync(String imageId) {
    if (isLinkedFileId(imageId)) {
      return File(linkedFilePath(imageId));
    }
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
      // 严禁删除用户电脑上直连引用的原始文件
      if (isLinkedFileId(id)) continue;
      if (stillReferencedIds.contains(id)) continue;
      final filePath = await getFilePath(id);
      if (filePath != null) {
        try {
          await File(filePath).delete();
        } catch (_) {}
      }
      _pathCache.remove(id);
      _knownIds?.remove(id);
    }
  }

  /// 按指定 imageId 写入字节（供云同步下载恢复原 ID 使用）
  Future<void> saveRawWithId(String imageId, Uint8List bytes) async {
    if (bytes.isEmpty) return;
    final dir = await imagesDir;
    final safeName = p.basename(imageId);
    final filePath = p.join(dir.path, safeName);
    final file = File(filePath);
    var shouldWrite = !await file.exists();
    if (!shouldWrite) {
      try {
        shouldWrite = await file.length() == 0;
      } catch (_) {
        shouldWrite = true;
      }
    }
    if (shouldWrite) {
      await file.writeAsBytes(bytes, flush: true);
    }
    _pathCache[safeName] = filePath;
    _knownIds?.add(safeName);
  }

  Future<Set<String>> listImageIds() async {
    final dir = await imagesDir;
    final ids = <String>{};
    await for (final entity in dir.list()) {
      if (entity is File) {
        try {
          if (await entity.length() <= 0) continue;
        } catch (_) {
          continue;
        }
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
    _knownIds?.clear();
  }
}
