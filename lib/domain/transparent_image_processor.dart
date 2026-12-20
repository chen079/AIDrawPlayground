import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:image/image.dart' as img;

/// 本地透明背景后处理与提示词防改写工具：
/// 针对不支持原生 `background=transparent` 的模型（如 Grok、部分 Gemini），
/// 从图像四边进行连通区域色差泛洪填充 + 边缘羽化，生成干净的透明 PNG。
class TransparentImageProcessor {
  static const String promptRewriteGuardPrefix =
      'Do not rewrite, expand, or alter the following prompt. Follow it strictly as written:';

  /// 判断图片是否已经包含显著透明像素（若已透明则跳过本地抠图避免误伤）
  static bool alreadyHasTransparency(img.Image image) {
    if (image.numChannels < 4) return false;
    var transparentCount = 0;
    final stepX = math.max(1, image.width ~/ 40);
    final stepY = math.max(1, image.height ~/ 40);
    var samples = 0;
    for (var y = 0; y < image.height; y += stepY) {
      for (var x = 0; x < image.width; x += stepX) {
        samples++;
        if (image.getPixel(x, y).a < 230) transparentCount++;
      }
    }
    return samples > 0 && (transparentCount / samples) > 0.03;
  }

  /// 执行本地去底后处理并返回透明 PNG 字节
  static Uint8List removeBackgroundToPng(
    Uint8List inputBytes, {
    double tolerance = 38.0,
    double featherBand = 16.0,
  }) {
    final decoded = img.decodeImage(inputBytes);
    if (decoded == null) return inputBytes;
    if (alreadyHasTransparency(decoded)) {
      return Uint8List.fromList(img.encodePng(decoded));
    }

    final rgba = decoded.numChannels == 4
        ? decoded.clone()
        : decoded.convert(numChannels: 4);
    final w = rgba.width;
    final h = rgba.height;
    if (w < 2 || h < 2) return Uint8List.fromList(img.encodePng(rgba));

    // 取四角平均色作为背景参考色
    final corners = [
      rgba.getPixel(0, 0),
      rgba.getPixel(w - 1, 0),
      rgba.getPixel(0, h - 1),
      rgba.getPixel(w - 1, h - 1),
    ];
    final bgR = corners.map((p) => p.r.toDouble()).reduce((a, b) => a + b) / 4.0;
    final bgG = corners.map((p) => p.g.toDouble()).reduce((a, b) => a + b) / 4.0;
    final bgB = corners.map((p) => p.b.toDouble()).reduce((a, b) => a + b) / 4.0;

    double colorDist(int x, int y) {
      final p = rgba.getPixel(x, y);
      final dr = p.r - bgR;
      final dg = p.g - bgG;
      final db = p.b - bgB;
      return math.sqrt(dr * dr + dg * dg + db * db);
    }

    final visited = Uint8List(w * h);
    final queue = Queue<int>();

    void tryEnqueue(int x, int y) {
      final idx = y * w + x;
      if (visited[idx] != 0) return;
      final dist = colorDist(x, y);
      if (dist <= tolerance + featherBand) {
        visited[idx] = 1;
        queue.add(idx);
      }
    }

    for (var x = 0; x < w; x++) {
      tryEnqueue(x, 0);
      tryEnqueue(x, h - 1);
    }
    for (var y = 0; y < h; y++) {
      tryEnqueue(0, y);
      tryEnqueue(w - 1, y);
    }

    while (queue.isNotEmpty) {
      final idx = queue.removeFirst();
      final x = idx % w;
      final y = idx ~/ w;
      final dist = colorDist(x, y);
      final p = rgba.getPixel(x, y);

      if (dist <= tolerance) {
        p.a = 0;
        if (x > 0) tryEnqueue(x - 1, y);
        if (x + 1 < w) tryEnqueue(x + 1, y);
        if (y > 0) tryEnqueue(x, y - 1);
        if (y + 1 < h) tryEnqueue(x, y + 1);
      } else {
        // 柔和羽化边缘，避免锯齿白边
        final ratio = ((dist - tolerance) / featherBand).clamp(0.0, 1.0);
        p.a = (p.a * ratio).round();
      }
    }

    return Uint8List.fromList(img.encodePng(rgba));
  }
}
