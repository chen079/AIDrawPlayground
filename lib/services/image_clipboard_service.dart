import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domain/image_utils.dart';

/// 跨平台系统图片剪贴板服务：
/// - Android：通过原生 FileProvider + ClipData.newUri 写入图片
/// - Windows：通过 PowerShell STA + System.Windows.Forms.Clipboard 同时写入位图与文件列表，
///   并支持从 Windows 剪贴板读取截图/复制的图片文件（用于 Ctrl+V 直接粘贴参考图）
class ImageClipboardService {
  static const MethodChannel _channel =
      MethodChannel('com.chen079.ai_draw_playground/clipboard');

  static bool get supportsCopyImage =>
      !kIsWeb && (Platform.isAndroid || Platform.isWindows);

  static bool get supportsPasteImage => !kIsWeb && Platform.isWindows;

  static Future<bool> copyImageFile(String filePath) async {
    if (kIsWeb) return false;
    if (Platform.isAndroid) {
      try {
        final ok = await _channel.invokeMethod<bool>('copyImage', {'path': filePath});
        return ok == true;
      } catch (_) {
        return false;
      }
    }
    if (Platform.isWindows) {
      return _copyImageFileWindows(filePath);
    }
    return false;
  }

  static Future<bool> copyImageBytes(Uint8List bytes, {String? mimeType}) async {
    if (!supportsCopyImage) return false;
    try {
      final mime = mimeType ?? ImageUtils.detectMimeFromBytes(bytes);
      final ext = ImageUtils.extensionFromMime(mime);
      final tempDir = await getTemporaryDirectory();
      final outFile = File(
        p.join(tempDir.path, 'clip_src_${DateTime.now().millisecondsSinceEpoch}.$ext'),
      );
      await outFile.writeAsBytes(bytes, flush: true);
      return await copyImageFile(outFile.path);
    } catch (_) {
      return false;
    }
  }

  /// 从系统剪贴板读取图片字节（目前支持 Windows 截图与复制的图片文件）
  static Future<Uint8List?> readImageBytesFromClipboard() async {
    if (!supportsPasteImage) return null;
    File? tempPng;
    try {
      final tempDir = await getTemporaryDirectory();
      tempPng = File(
        p.join(tempDir.path, 'clip_paste_${DateTime.now().millisecondsSinceEpoch}.png'),
      );

      const script = r'''
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$outPath = $env:AIDRAW_CLIP_OUT
if ([System.Windows.Forms.Clipboard]::ContainsImage()) {
  $img = [System.Windows.Forms.Clipboard]::GetImage()
  if ($null -ne $img) {
    $img.Save($outPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $img.Dispose()
    Write-Output "IMAGE_SAVED"
    exit 0
  }
}
if ([System.Windows.Forms.Clipboard]::ContainsFileDropList()) {
  $files = [System.Windows.Forms.Clipboard]::GetFileDropList()
  foreach ($f in $files) {
    if ($f -match '\.(png|jpe?g|webp|bmp|gif)$' -and (Test-Path -LiteralPath $f)) {
      Write-Output "FILE:$f"
      exit 0
    }
  }
}
exit 1
''';

      final result = await Process.run(
        'powershell.exe',
        const ['-NoProfile', '-NonInteractive', '-STA', '-WindowStyle', 'Hidden', '-Command', script],
        environment: {'AIDRAW_CLIP_OUT': tempPng.path},
      );
      if (result.exitCode != 0) return null;

      final stdoutText = (result.stdout as String? ?? '').trim();
      if (stdoutText == 'IMAGE_SAVED' && await tempPng.exists()) {
        final bytes = await tempPng.readAsBytes();
        return bytes.isNotEmpty ? bytes : null;
      }
      if (stdoutText.startsWith('FILE:')) {
        final filePath = stdoutText.substring('FILE:'.length).trim();
        final file = File(filePath);
        if (await file.exists()) {
          final bytes = await file.readAsBytes();
          return bytes.isNotEmpty ? bytes : null;
        }
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      if (tempPng != null && await tempPng.exists()) {
        try {
          await tempPng.delete();
        } catch (_) {}
      }
    }
  }

  static Future<bool> _copyImageFileWindows(String filePath) async {
    File? convertedPng;
    try {
      final src = File(filePath);
      if (!await src.exists()) return false;

      var imageLoadPath = filePath;
      final lower = filePath.toLowerCase();
      // .NET System.Drawing.Image::FromFile 原生不支持 WebP，先用 image 库转存为临时 PNG
      if (lower.endsWith('.webp') || lower.endsWith('.avif')) {
        final raw = await src.readAsBytes();
        final decoded = img.decodeImage(raw);
        if (decoded != null) {
          final tempDir = await getTemporaryDirectory();
          convertedPng = File(
            p.join(tempDir.path, 'clip_win_${DateTime.now().millisecondsSinceEpoch}.png'),
          );
          await convertedPng.writeAsBytes(img.encodePng(decoded), flush: true);
          imageLoadPath = convertedPng.path;
        }
      }

      const script = r'''
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$imgPath = $env:AIDRAW_CLIP_IMG
$dropPath = $env:AIDRAW_CLIP_DROP
$do = New-Object System.Windows.Forms.DataObject
if (Test-Path -LiteralPath $imgPath) {
  $fs = [System.IO.File]::OpenRead($imgPath)
  try {
    $loaded = [System.Drawing.Image]::FromStream($fs)
    $bmp = New-Object System.Drawing.Bitmap($loaded)
    $loaded.Dispose()
    $do.SetImage($bmp)
  } finally {
    $fs.Dispose()
  }
}
if (Test-Path -LiteralPath $dropPath) {
  $list = New-Object System.Collections.Specialized.StringCollection
  [void]$list.Add($dropPath)
  $do.SetFileDropList($list)
}
[System.Windows.Forms.Clipboard]::SetDataObject($do, $true)
''';

      final result = await Process.run(
        'powershell.exe',
        const ['-NoProfile', '-NonInteractive', '-STA', '-WindowStyle', 'Hidden', '-Command', script],
        environment: {
          'AIDRAW_CLIP_IMG': imageLoadPath.replaceAll('/', '\\'),
          'AIDRAW_CLIP_DROP': filePath.replaceAll('/', '\\'),
        },
      );
      return result.exitCode == 0;
    } catch (_) {
      return false;
    } finally {
      if (convertedPng != null && await convertedPng.exists()) {
        try {
          await convertedPng.delete();
        } catch (_) {}
      }
    }
  }
}
