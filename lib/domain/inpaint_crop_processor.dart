import 'dart:math' as math;
import 'dart:typed_data';
import 'package:image/image.dart' as img;

import '../models/task_models.dart';

/// 局部裁剪重绘与本地羽化回贴处理器（Crop & Stitch / Only-Masked Inpainting）：
/// 1. 仅按裁剪框切出包含遮罩的局部子图与子遮罩发送给远端 API，裁剪框外像素绝不离开本机；
/// 2. 模型返回重绘子图后，在本地按遮罩 + 高斯近似羽化融合回贴到原始大图对应坐标，
///    确保编辑区边缘平滑过渡、非编辑区域 100% 保持原图像素无损。
class InpaintCropProcessor {
  /// 根据 Alpha 遮罩（alpha < 128 为编辑区）自动计算外扩上下文后的裁剪框
  static InpaintCropRect? computeAutoCropRect(
    Uint8List maskPngBytes, {
    double paddingRatio = 0.25,
    int minPaddingPx = 48,
    int featherPx = 12,
  }) {
    final mask = img.decodeImage(maskPngBytes);
    if (mask == null || mask.width <= 0 || mask.height <= 0) return null;

    var minX = mask.width;
    var minY = mask.height;
    var maxX = -1;
    var maxY = -1;

    for (var y = 0; y < mask.height; y++) {
      for (var x = 0; x < mask.width; x++) {
        if (mask.getPixel(x, y).a < 128) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }

    if (maxX < minX || maxY < minY) return null;

    final boxW = maxX - minX + 1;
    final boxH = maxY - minY + 1;
    final padX = math.max(minPaddingPx, (boxW * paddingRatio).round());
    final padY = math.max(minPaddingPx, (boxH * paddingRatio).round());

    final left = (minX - padX).clamp(0, mask.width - 1);
    final top = (minY - padY).clamp(0, mask.height - 1);
    final right = (maxX + padX).clamp(left, mask.width - 1);
    final bottom = (maxY + padY).clamp(top, mask.height - 1);

    return InpaintCropRect(
      x: left,
      y: top,
      width: right - left + 1,
      height: bottom - top + 1,
      sourceWidth: mask.width,
      sourceHeight: mask.height,
      featherPx: featherPx,
    );
  }

  /// 将裁剪框规范化到目标图像有效像素边界内
  static InpaintCropRect clampRect(
    InpaintCropRect rect,
    int imageWidth,
    int imageHeight,
  ) {
    final sx = rect.sourceWidth > 0 ? imageWidth / rect.sourceWidth : 1.0;
    final sy = rect.sourceHeight > 0 ? imageHeight / rect.sourceHeight : 1.0;

    final left = (rect.x * sx).round().clamp(0, math.max(0, imageWidth - 1)).toInt();
    final top = (rect.y * sy).round().clamp(0, math.max(0, imageHeight - 1)).toInt();
    final rawW = (rect.width * sx).round().clamp(1, math.max(1, imageWidth - left)).toInt();
    final rawH = (rect.height * sy).round().clamp(1, math.max(1, imageHeight - top)).toInt();

    return InpaintCropRect(
      x: left,
      y: top,
      width: rawW,
      height: rawH,
      sourceWidth: imageWidth,
      sourceHeight: imageHeight,
      featherPx: rect.featherPx.clamp(0, 64),
    );
  }

  /// 本地裁剪出待发送的局部原图 PNG 与局部遮罩 PNG（供 Isolate `compute` 调用）
  static ({
    Uint8List croppedImagePng,
    Uint8List croppedMaskPng,
    InpaintCropRect normalizedRect,
  }) cropImageAndMask(Map<String, dynamic> args) {
    final baseImageBytes = args['baseImageBytes'] as Uint8List;
    final maskPngBytes = args['maskPngBytes'] as Uint8List;
    final cropRect = InpaintCropRect.fromJson(
      Map<String, dynamic>.from(args['cropRect'] as Map),
    );

    final baseImg = img.decodeImage(baseImageBytes);
    final maskImg = img.decodeImage(maskPngBytes);
    if (baseImg == null || maskImg == null) {
      throw const FormatException('无法解码原图或遮罩图以执行局部裁剪');
    }

    final resizedMask = (maskImg.width == baseImg.width && maskImg.height == baseImg.height)
        ? maskImg
        : img.copyResize(
            maskImg,
            width: baseImg.width,
            height: baseImg.height,
            interpolation: img.Interpolation.nearest,
          );

    final norm = clampRect(cropRect, baseImg.width, baseImg.height);
    final croppedBase = img.copyCrop(
      baseImg,
      x: norm.x,
      y: norm.y,
      width: norm.width,
      height: norm.height,
    );
    final croppedMask = img.copyCrop(
      resizedMask,
      x: norm.x,
      y: norm.y,
      width: norm.width,
      height: norm.height,
    );

    return (
      croppedImagePng: Uint8List.fromList(img.encodePng(croppedBase)),
      croppedMaskPng: Uint8List.fromList(img.encodePng(croppedMask)),
      normalizedRect: norm,
    );
  }

  /// 将模型返回的局部重绘子图按遮罩羽化无损回贴到完整原图（供 Isolate `compute` 调用）
  static Uint8List stitchGeneratedPatch(Map<String, dynamic> args) {
    final fullOriginalBytes = args['fullOriginalBytes'] as Uint8List;
    final fullMaskPngBytes = args['fullMaskPngBytes'] as Uint8List;
    final generatedPatchBytes = args['generatedPatchBytes'] as Uint8List;
    final cropRect = InpaintCropRect.fromJson(
      Map<String, dynamic>.from(args['cropRect'] as Map),
    );

    final origImg = img.decodeImage(fullOriginalBytes);
    final maskImg = img.decodeImage(fullMaskPngBytes);
    final patchRaw = img.decodeImage(generatedPatchBytes);
    if (origImg == null || maskImg == null || patchRaw == null) {
      return generatedPatchBytes;
    }

    final norm = clampRect(cropRect, origImg.width, origImg.height);
    final patch = (patchRaw.width == norm.width && patchRaw.height == norm.height)
        ? patchRaw
        : img.copyResize(
            patchRaw,
            width: norm.width,
            height: norm.height,
            interpolation: img.Interpolation.cubic,
          );

    final alignedMask = (maskImg.width == origImg.width && maskImg.height == origImg.height)
        ? maskImg
        : img.copyResize(
            maskImg,
            width: origImg.width,
            height: origImg.height,
            interpolation: img.Interpolation.nearest,
          );

    // 1. 提取裁剪区域内的二值编辑权重（1.0 = 编辑区, 0.0 = 保留区）
    final w = norm.width;
    final h = norm.height;
    var weights = Float32List(w * h);
    var anyEdited = false;
    for (var y = 0; y < h; y++) {
      final rowOffset = y * w;
      for (var x = 0; x < w; x++) {
        final isEdited = alignedMask.getPixel(norm.x + x, norm.y + y).a < 128;
        if (isEdited) {
          weights[rowOffset + x] = 1.0;
          anyEdited = true;
        }
      }
    }

    // 若遮罩落在裁剪框内为空（防御性兜底），按裁剪框整体回贴并羽化内部边缘
    if (!anyEdited) {
      weights.fillRange(0, weights.length, 1.0);
    }

    // 2. 两轮可分离盒式模糊近似高斯羽化，使编辑区与原图边缘平滑自然过渡
    final radius = norm.featherPx.clamp(0, math.min(w, h) ~/ 4);
    if (radius > 0) {
      weights = _boxBlurSeparable(weights, w, h, radius);
      weights = _boxBlurSeparable(weights, w, h, radius);
    }

    // 3. 对裁剪框“位于原图内部”的非外边界施加轻微防接缝衰减（防止画笔涂到裁剪框边缘产生硬折线）
    final seamFade = math.max(4, math.min(12, radius > 0 ? radius : 8));
    final fadeLeft = norm.x > 0;
    final fadeTop = norm.y > 0;
    final fadeRight = norm.x + w < origImg.width;
    final fadeBottom = norm.y + h < origImg.height;

    if (fadeLeft || fadeTop || fadeRight || fadeBottom) {
      for (var y = 0; y < h; y++) {
        var edgeFactorY = 1.0;
        if (fadeTop && y < seamFade) {
          edgeFactorY = math.min(edgeFactorY, y / seamFade);
        }
        if (fadeBottom && (h - 1 - y) < seamFade) {
          edgeFactorY = math.min(edgeFactorY, (h - 1 - y) / seamFade);
        }
        final rowOffset = y * w;
        for (var x = 0; x < w; x++) {
          var factor = edgeFactorY;
          if (fadeLeft && x < seamFade) {
            factor = math.min(factor, x / seamFade);
          }
          if (fadeRight && (w - 1 - x) < seamFade) {
            factor = math.min(factor, (w - 1 - x) / seamFade);
          }
          if (factor < 1.0) {
            weights[rowOffset + x] *= factor;
          }
        }
      }
    }

    // 4. 在完整原图副本上逐像素按权重融合（裁剪框之外 100% 保持原图像素不动）
    final out = origImg.convert(numChannels: 4);
    for (var y = 0; y < h; y++) {
      final rowOffset = y * w;
      final dstY = norm.y + y;
      for (var x = 0; x < w; x++) {
        final alpha = weights[rowOffset + x].clamp(0.0, 1.0);
        if (alpha <= 0.001) continue;
        final dstX = norm.x + x;
        final srcP = patch.getPixel(x, y);
        if (alpha >= 0.999) {
          out.setPixelRgba(
            dstX,
            dstY,
            srcP.r.round().clamp(0, 255),
            srcP.g.round().clamp(0, 255),
            srcP.b.round().clamp(0, 255),
            srcP.a.round().clamp(0, 255),
          );
        } else {
          final dstP = out.getPixel(dstX, dstY);
          final inv = 1.0 - alpha;
          final r = (dstP.r * inv + srcP.r * alpha).round().clamp(0, 255);
          final g = (dstP.g * inv + srcP.g * alpha).round().clamp(0, 255);
          final b = (dstP.b * inv + srcP.b * alpha).round().clamp(0, 255);
          final a = (dstP.a * inv + srcP.a * alpha).round().clamp(0, 255);
          out.setPixelRgba(dstX, dstY, r, g, b, a);
        }
      }
    }

    return Uint8List.fromList(img.encodePng(out));
  }

  /// O(W×H) 滑窗可分离盒式模糊（不随半径退化，大图也毫秒级完成）
  static Float32List _boxBlurSeparable(
    Float32List src,
    int w,
    int h,
    int radius,
  ) {
    final tmp = Float32List(w * h);
    final dst = Float32List(w * h);
    final windowSize = (radius * 2 + 1).toDouble();

    // 水平方向
    for (var y = 0; y < h; y++) {
      final row = y * w;
      var sum = 0.0;
      for (var k = -radius; k <= radius; k++) {
        final idx = k.clamp(0, w - 1);
        sum += src[row + idx];
      }
      tmp[row] = sum / windowSize;
      for (var x = 1; x < w; x++) {
        final addIdx = (x + radius).clamp(0, w - 1);
        final remIdx = (x - radius - 1).clamp(0, w - 1);
        sum += src[row + addIdx] - src[row + remIdx];
        tmp[row + x] = sum / windowSize;
      }
    }

    // 垂直方向
    for (var x = 0; x < w; x++) {
      var sum = 0.0;
      for (var k = -radius; k <= radius; k++) {
        final idx = k.clamp(0, h - 1);
        sum += tmp[idx * w + x];
      }
      dst[x] = sum / windowSize;
      for (var y = 1; y < h; y++) {
        final addIdx = (y + radius).clamp(0, h - 1);
        final remIdx = (y - radius - 1).clamp(0, h - 1);
        sum += tmp[addIdx * w + x] - tmp[remIdx * w + x];
        dst[y * w + x] = sum / windowSize;
      }
    }

    return dst;
  }
}
