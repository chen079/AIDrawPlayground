import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;

class ImageUtils {
  static String sha256Hex(Uint8List bytes) => sha256.convert(bytes).toString();

  static String mimeFromExtension(String ext) {
    switch (ext.toLowerCase().replaceFirst('.', '')) {
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'webp':
        return 'image/webp';
      case 'gif':
        return 'image/gif';
      case 'svg':
        return 'image/svg+xml';
      case 'heic':
      case 'heif':
        return 'image/heic';
      case 'avif':
        return 'image/avif';
      case 'bmp':
        return 'image/bmp';
      case 'tif':
      case 'tiff':
        return 'image/tiff';
      case 'png':
      default:
        return 'image/png';
    }
  }

  static String extensionFromMime(String mime) {
    final m = mime.toLowerCase();
    if (m.contains('jpeg') || m.contains('jpg')) return 'jpg';
    if (m.contains('webp')) return 'webp';
    if (m.contains('gif')) return 'gif';
    if (m.contains('svg')) return 'svg';
    if (m.contains('heic') || m.contains('heif')) return 'heic';
    if (m.contains('avif')) return 'avif';
    if (m.contains('bmp')) return 'bmp';
    if (m.contains('tiff') || m.contains('tif')) return 'tiff';
    return 'png';
  }

  /// 是否为跨平台（Android / Windows Flutter Skia）与全部主流 AI 生图 API 原生兼容的标准图片格式
  static bool isStandardWebImageMime(String mime) {
    final m = mime.toLowerCase().trim();
    return m == 'image/png' ||
        m == 'image/jpeg' ||
        m == 'image/jpg' ||
        m == 'image/webp' ||
        m == 'image/gif' ||
        m == 'image/svg+xml';
  }

  /// 根据文件魔数判断是否为标准通用格式（绝不把伪装为 .png 的 HEIC/AVIF/BMP/TIFF 误判为标准格式）
  static bool isStandardWebImageBytes(Uint8List bytes) {
    final detected = detectMimeFromBytes(
      bytes,
      fallback: 'application/octet-stream',
    );
    return isStandardWebImageMime(detected);
  }

  static String detectMimeFromBytes(Uint8List bytes, {String fallback = 'image/png'}) {
    if (bytes.length >= 4) {
      if (bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47) {
        return 'image/png';
      }
      if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
        return 'image/jpeg';
      }
      if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) {
        return 'image/gif';
      }
      if (bytes[0] == 0x42 && bytes[1] == 0x4D) {
        return 'image/bmp';
      }
      if ((bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00) ||
          (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A)) {
        return 'image/tiff';
      }
      if (bytes.length >= 12 &&
          bytes[0] == 0x52 &&
          bytes[1] == 0x49 &&
          bytes[2] == 0x46 &&
          bytes[3] == 0x46 &&
          bytes[8] == 0x57 &&
          bytes[9] == 0x45 &&
          bytes[10] == 0x42 &&
          bytes[11] == 0x50) {
        return 'image/webp';
      }
      // ISO BMFF 容器：HEIC / HEIF / AVIF（bytes[4..7] == 'ftyp'）
      if (bytes.length >= 12 &&
          bytes[4] == 0x66 &&
          bytes[5] == 0x74 &&
          bytes[6] == 0x79 &&
          bytes[7] == 0x70) {
        final brand = String.fromCharCodes(bytes.sublist(8, 12)).toLowerCase();
        if (brand == 'avif' || brand == 'avis') {
          return 'image/avif';
        }
        if (brand == 'heic' ||
            brand == 'heix' ||
            brand == 'hevc' ||
            brand == 'hevx' ||
            brand == 'mif1' ||
            brand == 'msf1' ||
            brand == 'heif') {
          return 'image/heic';
        }
      }
    }
    final head = utf8.decode(bytes.take(256).toList(), allowMalformed: true).trimLeft();
    if (head.startsWith('<svg') || (head.startsWith('<?xml') && head.contains('<svg'))) {
      return 'image/svg+xml';
    }
    return fallback;
  }

  static String bytesToDataUrl(Uint8List bytes, {String? mimeType}) {
    final mime = mimeType ?? detectMimeFromBytes(bytes);
    return 'data:$mime;base64,${base64Encode(bytes)}';
  }

  static ({Uint8List bytes, String mimeType})? parseDataUrl(String dataUrl) {
    final trimmed = dataUrl.trim();
    if (!trimmed.startsWith('data:')) return null;
    final commaIdx = trimmed.indexOf(',');
    if (commaIdx < 0) return null;
    final meta = trimmed.substring(5, commaIdx);
    final payload = trimmed.substring(commaIdx + 1);
    final mime = meta.split(';').first.trim();
    final isBase64 = meta.toLowerCase().contains(';base64');
    final bytes = isBase64
        ? base64Decode(payload.replaceAll(RegExp(r'\s+'), ''))
        : Uint8List.fromList(utf8.encode(Uri.decodeComponent(payload)));
    return (bytes: bytes, mimeType: mime.isEmpty ? detectMimeFromBytes(bytes) : mime);
  }

  static ({int width, int height})? decodeDimensions(Uint8List bytes, {String? mimeType}) {
    final mime = mimeType ?? detectMimeFromBytes(bytes);
    if (mime.contains('svg')) {
      final text = utf8.decode(bytes, allowMalformed: true);
      final vb = RegExp(r'viewBox="[\d.\-]+\s+[\d.\-]+\s+([\d.]+)\s+([\d.]+)"')
          .firstMatch(text);
      if (vb != null) {
        final w = double.tryParse(vb.group(1)!)?.round() ?? 1024;
        final h = double.tryParse(vb.group(2)!)?.round() ?? 1024;
        return (width: w, height: h);
      }
      return (width: 1024, height: 1024);
    }
    try {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return null;
      return (width: decoded.width, height: decoded.height);
    } catch (_) {
      return null;
    }
  }

  /// 确保图片为 RGBA PNG（OpenAI 遮罩编辑要求主图与遮罩尺寸一致且为 PNG）
  static Uint8List ensurePngBytes(Uint8List bytes) {
    if (detectMimeFromBytes(bytes) == 'image/png') return bytes;
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return bytes;
    return Uint8List.fromList(img.encodePng(decoded));
  }

  /// 将 OpenAI 风格的 Alpha 透明遮罩（透明区域=编辑区）转换为 Gemini Nano Banana 3 二值黑白遮罩（白色=编辑区，黑色=保留区）
  static Uint8List alphaMaskToBinaryPng(Uint8List alphaMaskPng) {
    final src = img.decodeImage(alphaMaskPng);
    if (src == null) return alphaMaskPng;
    final out = img.Image(width: src.width, height: src.height);
    for (var y = 0; y < src.height; y++) {
      for (var x = 0; x < src.width; x++) {
        final pixel = src.getPixel(x, y);
        final isEdited = pixel.a < 128;
        final v = isEdited ? 255 : 0;
        out.setPixelRgba(x, y, v, v, v, 255);
      }
    }
    return Uint8List.fromList(img.encodePng(out));
  }

  /// 将多提示词按两个以上连续空行切分为批量列表
  static List<String> splitBatchPrompts(String rawPrompt) {
    final normalized = rawPrompt.replaceAll('\r\n', '\n').trim();
    if (normalized.isEmpty) return const [];
    final parts = normalized
        .split(RegExp(r'\n\s*\n\s*\n+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    return parts.length > 1 ? parts : [normalized];
  }
}
