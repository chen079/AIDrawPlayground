import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domain/image_utils.dart';
import '../services/image_transcode_service.dart';

/// 基于 SHA-256 的内容寻址本地图片仓库，同时支持以 `local:<path>` 前缀零复制直连外部本地文件
class ImageStore {
  static const String linkedFilePrefix = 'local:';
  static final RegExp canonicalIdPattern =
      RegExp(r'^[a-fA-F0-9]{64}\.[a-zA-Z0-9]{2,6}$');
  static final RegExp _safeStoreFileNameRe =
      RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$');

  static bool isLinkedFileId(String imageId) =>
      imageId.startsWith(linkedFilePrefix);

  static String linkedFilePath(String imageId) =>
      imageId.substring(linkedFilePrefix.length);

  static String makeLinkedFileId(String filePath) =>
      '$linkedFilePrefix${p.normalize(filePath)}';

  /// 校验是否为合法的沙箱内图片文件名（禁止路径穿越、`local:` 前缀、盘符或控制字符）
  static bool isSafeStoreImageId(String imageId) {
    if (imageId.isEmpty || isLinkedFileId(imageId)) return false;
    if (imageId.contains('..') ||
        imageId.contains('/') ||
        imageId.contains('\\') ||
        imageId.contains(':') ||
        imageId.startsWith('.tmp.')) {
      return false;
    }
    return _safeStoreFileNameRe.hasMatch(imageId) && p.basename(imageId) == imageId;
  }

  String? _resolveSafeStorePath(Directory dir, String imageId) {
    if (!isSafeStoreImageId(imageId)) return null;
    final normDir = p.normalize(dir.absolute.path);
    final resolved = p.normalize(p.join(normDir, imageId));
    if (!p.isWithin(normDir, resolved)) return null;
    return resolved;
  }

  static int _tmpSeq = 0;

  Future<void> _writeAtomically(Directory dir, String targetPath, Uint8List bytes) async {
    final tmpName =
        '.tmp.${pid}_${DateTime.now().microsecondsSinceEpoch}_${++_tmpSeq}';
    final tmpFile = File(p.join(dir.path, tmpName));
    try {
      await tmpFile.writeAsBytes(bytes, flush: true);
      final target = File(targetPath);
      if (await target.exists()) {
        try {
          await target.delete();
        } catch (_) {}
      }
      await tmpFile.rename(targetPath);
    } catch (e) {
      try {
        if (await tmpFile.exists()) await tmpFile.delete();
      } catch (_) {}
      rethrow;
    }
  }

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
        if (!isSafeStoreImageId(name)) continue;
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
    if (!isSafeStoreImageId(imageId)) return null;
    final cached = _pathCache[imageId];
    if (cached != null) return cached;
    final baseDir = _dir ?? customDir;
    if (baseDir != null && _knownIds != null && _knownIds!.contains(imageId)) {
      final path = _resolveSafeStorePath(baseDir, imageId);
      if (path == null) return null;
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

  /// 保存图片字节并返回唯一 imageId（格式：`<sha256>.<ext>`，自动将 HEIC/HEIF/AVIF/BMP/TIFF 等非标准格式标准化为通用 JPEG/PNG，原子落盘防止损坏）
  Future<String> saveBytes(Uint8List bytes, {String? mimeType}) async {
    var effectiveBytes = bytes;
    var mime = mimeType ?? ImageUtils.detectMimeFromBytes(bytes);
    if (!ImageUtils.isStandardWebImageBytes(bytes)) {
      final normalized = await ImageTranscodeService.normalizeToStandardImage(
        bytes,
        hintMime: mimeType,
      );
      if (normalized != null) {
        effectiveBytes = normalized.bytes;
        mime = normalized.mimeType;
      } else {
        mime = ImageUtils.detectMimeFromBytes(bytes, fallback: mime);
      }
    }
    final ext = ImageUtils.extensionFromMime(mime);
    final hash = ImageUtils.sha256Hex(effectiveBytes);
    final id = '$hash.$ext';
    final dir = await imagesDir;
    final filePath = _resolveSafeStorePath(dir, id);
    if (filePath == null) {
      throw FormatException('非法的图片 ID：$id');
    }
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
      await _writeAtomically(dir, filePath, effectiveBytes);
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
    if (!isSafeStoreImageId(imageId)) return null;
    final cached = _pathCache[imageId];
    if (cached != null) {
      if (await File(cached).exists()) {
        return cached;
      }
      _pathCache.remove(imageId);
      _knownIds?.remove(imageId);
    }
    final dir = await imagesDir;
    final filePath = _resolveSafeStorePath(dir, imageId);
    if (filePath == null) return null;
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
    if (!isSafeStoreImageId(imageId)) {
      throw ArgumentError.value(imageId, 'imageId', '非法的沙箱图片 ID');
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
      // 严禁删除用户电脑上直连引用的原始文件或非法路径
      if (isLinkedFileId(id) || !isSafeStoreImageId(id)) continue;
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

  /// 按指定 imageId 原子写入字节（供云同步/备份恢复使用；强制边界校验 + 标准 SHA-256 哈希核验）
  Future<void> saveRawWithId(String imageId, Uint8List bytes) async {
    if (bytes.isEmpty) return;
    if (!isSafeStoreImageId(imageId)) {
      throw FormatException('拒绝写入非法图片 ID：$imageId');
    }
    if (canonicalIdPattern.hasMatch(imageId)) {
      final expectedHash = imageId.substring(0, 64).toLowerCase();
      final actualHash = ImageUtils.sha256Hex(bytes).toLowerCase();
      if (actualHash != expectedHash) {
        throw FormatException('图片内容 SHA-256 校验失败：$imageId');
      }
    }
    final dir = await imagesDir;
    final filePath = _resolveSafeStorePath(dir, imageId);
    if (filePath == null) {
      throw FormatException('图片路径越界：$imageId');
    }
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
      await _writeAtomically(dir, filePath, bytes);
    }
    _pathCache[imageId] = filePath;
    _knownIds?.add(imageId);
  }

  Future<Set<String>> listImageIds() async {
    final dir = await imagesDir;
    final ids = <String>{};
    await for (final entity in dir.list()) {
      if (entity is File) {
        final name = p.basename(entity.path);
        if (!isSafeStoreImageId(name)) continue;
        try {
          if (await entity.length() <= 0) continue;
        } catch (_) {
          continue;
        }
        ids.add(name);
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
