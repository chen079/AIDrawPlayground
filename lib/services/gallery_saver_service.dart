import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// 跨平台图片保存与系统文件管理器定位服务：
/// - Android / iOS：通过 `gal` 写入系统相册（支持指定相册名）
/// - Windows / macOS / Linux：写入用户「图片 (Pictures)/album」目录，支持直接打开所在文件夹
class GallerySaverService {
  static bool get isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  static String get saveDestinationLabel => isDesktop ? '图片文件夹 (Pictures)' : '系统相册';

  /// 清理目录名中的非法路径字符（尤其是 Windows 禁止字符）
  static String sanitizeAlbumName(String raw) {
    final cleaned = raw
        .trim()
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'\.+$'), '')
        .trim();
    return cleaned.isEmpty ? 'AIDrawPlayground' : cleaned;
  }

  /// 解析桌面端用户 Pictures 目录
  static Future<Directory> resolveDesktopPicturesDir({
    Directory? picturesDirOverride,
  }) async {
    if (picturesDirOverride != null) return picturesDirOverride;

    final env = Platform.environment;
    if (Platform.isWindows) {
      final userProfile = env['USERPROFILE'];
      if (userProfile != null && userProfile.isNotEmpty) {
        return Directory(p.join(userProfile, 'Pictures'));
      }
    } else {
      final home = env['HOME'];
      if (home != null && home.isNotEmpty) {
        return Directory(p.join(home, 'Pictures'));
      }
    }
    final docs = await getApplicationDocumentsDirectory();
    return Directory(p.join(docs.path, 'Pictures'));
  }

  /// 将图片保存到系统相册（移动端）或用户 `Pictures/<album>` 目录（桌面端），返回保存后的路径
  static Future<String> saveImage(
    String sourcePath, {
    String album = 'AIDrawPlayground',
    Directory? picturesDirOverride,
  }) async {
    final srcFile = File(sourcePath);
    if (!await srcFile.exists()) {
      throw FileSystemException('源文件不存在', sourcePath);
    }

    final safeAlbum = sanitizeAlbumName(album);
    if (!isDesktop && picturesDirOverride == null) {
      await Gal.putImage(sourcePath, album: safeAlbum);
      return sourcePath;
    }

    final picturesRoot = await resolveDesktopPicturesDir(
      picturesDirOverride: picturesDirOverride,
    );
    final albumDir = Directory(p.join(picturesRoot.path, safeAlbum));
    if (!await albumDir.exists()) {
      await albumDir.create(recursive: true);
    }

    final baseName = p.basenameWithoutExtension(sourcePath);
    final ext = p.extension(sourcePath).isEmpty ? '.png' : p.extension(sourcePath);
    var targetPath = p.join(albumDir.path, '$baseName$ext');
    var suffix = 1;
    while (await File(targetPath).exists()) {
      targetPath = p.join(albumDir.path, '${baseName}_$suffix$ext');
      suffix++;
    }

    await srcFile.copy(targetPath);
    return targetPath;
  }

  /// 校验是否为安全的本地路径（拒绝 UNC 远程共享路径、控制字符与空路径）
  static bool isSafeLocalPath(String rawPath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return false;
    if (trimmed.startsWith(r'\\') || trimmed.startsWith('//')) return false;
    if (RegExp(r'[\x00-\x1F]').hasMatch(trimmed)) return false;
    return true;
  }

  /// 在系统文件管理器中定位并选中指定文件（桌面端）
  static Future<bool> revealInFileManager(String filePath) async {
    if (!isDesktop || !isSafeLocalPath(filePath)) return false;
    try {
      final normalized = p.normalize(filePath.trim());
      if (!await File(normalized).exists()) return false;
      if (Platform.isWindows) {
        final winPath = normalized.replaceAll('/', '\\');
        await Process.start('explorer.exe', ['/select,$winPath']);
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start('open', ['-R', normalized]);
        return true;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', [p.dirname(normalized)]);
        return true;
      }
    } catch (_) {
      return false;
    }
    return false;
  }

  /// 导出文件给用户：
  /// - 移动端：调起系统分享面板（SharePlus）
  /// - 桌面端：调起系统「另存为」对话框并返回保存路径（用户取消则返回 null）
  static Future<String?> exportFile(
    File sourceFile, {
    String? suggestedFileName,
    String? shareText,
    String mimeType = 'application/zip',
  }) async {
    final fileName = suggestedFileName ?? p.basename(sourceFile.path);
    if (!isDesktop) {
      await SharePlus.instance.share(
        ShareParams(files: [XFile(sourceFile.path)], text: shareText),
      );
      return sourceFile.path;
    }

    final bytes = await sourceFile.readAsBytes();
    final savedUri = await FilePicker.saveFile(
      dialogTitle: '保存导出文件',
      fileName: fileName,
      bytes: bytes,
      mimeType: mimeType,
    );
    if (savedUri == null) return null;
    try {
      return savedUri.toFilePath();
    } catch (_) {
      return savedUri.path;
    }
  }

  /// 在系统文件管理器中打开指定目录（桌面端）
  static Future<bool> openDirectory(String dirPath) async {
    if (!isDesktop || !isSafeLocalPath(dirPath)) return false;
    try {
      final normalized = p.normalize(dirPath.trim());
      if (!await Directory(normalized).exists()) return false;
      if (Platform.isWindows) {
        final winPath = normalized.replaceAll('/', '\\');
        await Process.start('explorer.exe', [winPath]);
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start('open', [normalized]);
        return true;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', [normalized]);
        return true;
      }
    } catch (_) {
      return false;
    }
    return false;
  }
}
