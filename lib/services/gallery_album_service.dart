import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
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

/// 桌面端本地文件夹分组摘要（用于批量多选导入资产库）
class LocalFolderAlbum {
  final String dirPath;
  final String name;
  final String coverPath;
  final List<SharedImageItem> items;

  const LocalFolderAlbum({
    required this.dirPath,
    required this.name,
    required this.coverPath,
    required this.items,
  });

  int get count => items.length;
}

/// 本机相册 / 本地多文件夹扫描与批量导入服务
class GalleryAlbumService {
  static const MethodChannel _channel =
      MethodChannel('com.chen079.ai_draw_playground/gallery_albums');
  static const MethodChannel _desktopPickerChannel =
      MethodChannel('com.chen079.ai_draw_playground/desktop_picker');

  static const Set<String> _imageExtensions = {
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.gif',
    '.bmp',
  };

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

  /// 桌面端选择一个或多个本地文件夹：
  /// - Windows：优先调用原生 Win32 `IFileOpenDialog` (`FOS_PICKFOLDERS | FOS_ALLOWMULTISELECT`)，
  ///   支持在资源管理器弹窗中按住 Ctrl / Shift / 框选一次选中多个文件夹
  /// - 其他桌面平台 / 回退：调用 `FilePicker.pickDirectory`
  static Future<List<String>> pickMultipleDirectories({String? title}) async {
    final dialogTitle = title ?? '选择一个或多个文件夹（按住 Ctrl / Shift 可多选）';
    if (!kIsWeb && Platform.isWindows) {
      try {
        final raw = await _desktopPickerChannel.invokeMethod<List<dynamic>>(
          'pickMultipleDirectories',
          {'title': dialogTitle},
        );
        if (raw != null) {
          return raw
              .map((e) => '$e'.trim())
              .where((e) => e.isNotEmpty)
              .toList();
        }
      } catch (_) {
        // 通道不可用时（例如测试环境）回退到单目录选择器
      }
    }

    final dirUri = await FilePicker.pickDirectory(dialogTitle: dialogTitle);
    if (dirUri == null) return const [];
    final dirPath = dirUri.scheme == 'file' ? dirUri.toFilePath() : dirUri.path;
    if (dirPath.trim().isEmpty) return const [];
    return [dirPath];
  }

  /// 扫描用户选择的本地文件夹（跨平台后备方案，支持导入本地目录及子目录按文件夹名分库）
  static Future<List<SharedImageItem>> scanDirectoryImages(
    String dirPath,
  ) async {
    final albums = await scanDirectoriesAsAlbums([dirPath]);
    return [for (final a in albums) ...a.items];
  }

  /// 扫描一个或多个本地文件夹（递归包含子目录），按直接父文件夹自动分组并去重，供桌面端批量勾选建库
  static Future<List<LocalFolderAlbum>> scanDirectoriesAsAlbums(
    List<String> dirPaths,
  ) async {
    final grouped = <String, List<SharedImageItem>>{};
    final displayNames = <String, String>{};
    final originalDirPaths = <String, String>{};
    final seenFileKeys = <String>{};

    for (final rawDir in dirPaths) {
      final root = Directory(rawDir);
      if (!await root.exists()) continue;
      final rootName = p.basename(p.normalize(root.path)).trim();
      final fallbackName = rootName.isEmpty ? '本地文件夹' : rootName;

      await for (final entity in root.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final lowerExt = p.extension(entity.path).toLowerCase();
        if (!_imageExtensions.contains(lowerExt)) continue;

        final normalizedFile = p.normalize(entity.path);
        final fileKey =
            Platform.isWindows ? normalizedFile.toLowerCase() : normalizedFile;
        if (!seenFileKeys.add(fileKey)) continue;

        final parentDir = p.normalize(p.dirname(normalizedFile));
        final parentKey =
            Platform.isWindows ? parentDir.toLowerCase() : parentDir;
        final parentBase = p.basename(parentDir).trim();
        final albumName = parentBase.isEmpty ? fallbackName : parentBase;

        originalDirPaths.putIfAbsent(parentKey, () => parentDir);
        displayNames.putIfAbsent(parentKey, () => albumName);
        grouped.putIfAbsent(parentKey, () => <SharedImageItem>[]).add(
              SharedImageItem(
                path: normalizedFile,
                albumName: albumName,
                displayName: p.basename(normalizedFile),
              ),
            );
      }
    }

    final albums = <LocalFolderAlbum>[];
    for (final entry in grouped.entries) {
      final items = entry.value;
      if (items.isEmpty) continue;
      items.sort(
        (a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()),
      );
      albums.add(
        LocalFolderAlbum(
          dirPath: originalDirPaths[entry.key]!,
          name: displayNames[entry.key]!,
          coverPath: items.first.path,
          items: items,
        ),
      );
    }

    albums.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return albums;
  }
}
