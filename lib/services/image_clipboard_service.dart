import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domain/image_utils.dart';

/// 将图片复制到系统剪贴板（Android 通过 FileProvider + ClipData.newUri）
class ImageClipboardService {
  static const MethodChannel _channel =
      MethodChannel('com.chen079.ai_draw_playground/clipboard');

  static Future<bool> copyImageFile(String filePath) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('copyImage', {'path': filePath});
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> copyImageBytes(Uint8List bytes, {String? mimeType}) async {
    if (!Platform.isAndroid) return false;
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
}
