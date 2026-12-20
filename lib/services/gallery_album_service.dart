import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'share_intent_service.dart';

/// 本机相册摘要信息（用于整册导入资产库）
class DevicePhotoAlbum {
  final String bucketId;
  final String name;
  final int count;
  final String coverPath;

  const DevicePhotoAlbum({
    required this.bucketId,
    required this.name,
    required this.count,
    required this.coverPath,
  });
}

/// Android MediaStore 本机相册列表与整册导入服务
class GalleryAlbumService {
  static const MethodChannel _channel =
      MethodChannel('com.chen079.ai_draw_playground/gallery_albums');

  static bool get isSupported => !kIsWeb && Platform.isAndroid;

  /// 请求相册读取权限（兼容 Android 13+ READ_MEDIA_IMAGES 与 Android 12- READ_EXTERNAL_STORAGE）
  static Future<bool> ensurePermission() async {
    if (!isSupported) return false;
    final photosStatus = await Permission.photos.request();
    if (photosStatus.isGranted || photosStatus.isLimited) return true;
    final storageStatus = await Permission.storage.request();
    return storageStatus.isGranted;
  }

  /// 获取设备上所有包含图片的相册（含封面缩略图与张数）
  static Future<List<DevicePhotoAlbum>> listAlbums() async {
    if (!isSupported) return const [];
    final granted = await ensurePermission();
    if (!granted) {
      throw const FormatException('需要授予相册读取权限才能浏览与整册导入相册');
    }
    final raw = await _channel.invokeMethod<dynamic>('listAlbums');
    if (raw is! List) return const [];
    final out = <DevicePhotoAlbum>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final bucketId = '${item['bucketId'] ?? ''}'.trim();
      final name = '${item['name'] ?? ''}'.trim();
      if (bucketId.isEmpty || name.isEmpty) continue;
      out.add(
        DevicePhotoAlbum(
          bucketId: bucketId,
          name: name,
          count: (item['count'] as num?)?.toInt() ?? 0,
          coverPath: '${item['coverPath'] ?? ''}'.trim(),
        ),
      );
    }
    return out;
  }

  /// 读取所选一个或多个相册内的全部图片并暂存至缓存（返回含相册名的 SharedImageItem 列表）
  static Future<List<SharedImageItem>> readAlbumImages(
    List<String> bucketIds,
  ) async {
    if (!isSupported || bucketIds.isEmpty) return const [];
    final raw = await _channel.invokeMethod<dynamic>(
      'readAlbumImages',
      {'bucketIds': bucketIds},
    );
    if (raw is! List) return const [];
    final out = <SharedImageItem>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final path = '${item['path'] ?? ''}'.trim();
      if (path.isEmpty) continue;
      out.add(
        SharedImageItem(
          path: path,
          albumName: '${item['albumName'] ?? ''}'.trim(),
          displayName: '${item['displayName'] ?? ''}'.trim(),
        ),
      );
    }
    return out;
  }

  /// 扫描用户选择的本地文件夹（跨平台后备方案，支持导入本地目录及子目录按文件夹名分库）
  static Future<List<SharedImageItem>> scanDirectoryImages(
    String dirPath,
  ) async {
    final root = Directory(dirPath);
    if (!await root.exists()) return const [];
    final exts = {'.png', '.jpg', '.jpeg', '.webp', '.gif', '.bmp'};
    final rootName = root.path
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty)
        .lastOrNull ??
        '本地相册';
    final out = <SharedImageItem>[];
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final lower = entity.path.toLowerCase();
      if (!exts.any(lower.endsWith)) continue;
      final normalized = entity.path.replaceAll('\\', '/');
      final parts = normalized.split('/');
      final fileName = parts.isNotEmpty ? parts.last : 'image';
      final parentName = parts.length >= 2 ? parts[parts.length - 2] : rootName;
      out.add(
        SharedImageItem(
          path: entity.path,
          albumName: parentName.isEmpty ? rootName : parentName,
          displayName: fileName,
        ),
      );
    }
    return out;
  }
}
