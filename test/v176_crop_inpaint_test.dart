import 'dart:typed_data';

import 'package:ai_draw_playground/domain/inpaint_crop_processor.dart';
import 'package:ai_draw_playground/models/task_models.dart';
import 'package:ai_draw_playground/ui/screens/mask_editor_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// 生成左右双色测试原图（左半纯蓝 RGB(30,80,220)，右半纯红 RGB(220,30,30)）
Uint8List _makeSplitImage(int width, int height) {
  final image = img.Image(width: width, height: height, numChannels: 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (x < width ~/ 2) {
        image.setPixelRgba(x, y, 30, 80, 220, 255);
      } else {
        image.setPixelRgba(x, y, 220, 30, 30, 255);
      }
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

/// 生成 Alpha 遮罩图：全黑不透明保留区，仅在指定矩形内挖空为 alpha=0 编辑区
Uint8List _makeMask(int width, int height, int ex, int ey, int ew, int eh) {
  final mask = img.Image(width: width, height: height, numChannels: 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final inEdit = x >= ex && x < ex + ew && y >= ey && y < ey + eh;
      mask.setPixelRgba(x, y, 0, 0, 0, inEdit ? 0 : 255);
    }
  }
  return Uint8List.fromList(img.encodePng(mask));
}

/// 生成纯绿色重绘子图（模拟模型返回不同分辨率的重绘结果）
Uint8List _makeSolidGreenPatch(int width, int height) {
  final patch = img.Image(width: width, height: height, numChannels: 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      patch.setPixelRgba(x, y, 40, 210, 60, 255);
    }
  }
  return Uint8List.fromList(img.encodePng(patch));
}

void main() {
  group('v1.7.6 局部裁剪重绘与本地羽化无损回贴 (Crop & Stitch)', () {
    test('仅裁剪左半区发送时，裁剪子图绝不包含右半区像素，且回贴后右半区 100% 原样无损', () {
      const w = 400;
      const h = 200;
      final fullOrig = _makeSplitImage(w, h);
      // 仅在左半区 (40..120, 50..150) 涂抹遮罩
      final fullMask = _makeMask(w, h, 40, 50, 80, 100);

      // 1. 验证自动外扩裁剪框完全落在原图有效范围内且覆盖遮罩
      final autoRect = InpaintCropProcessor.computeAutoCropRect(
        fullMask,
        paddingRatio: 0.25,
        minPaddingPx: 20,
        featherPx: 8,
      );
      expect(autoRect, isNotNull);
      expect(autoRect!.x, lessThanOrEqualTo(40));
      expect(autoRect.x + autoRect.width, greaterThanOrEqualTo(120));
      expect(autoRect.x + autoRect.width, lessThan(200)); // 完全不触及右半区

      // 2. 手动限定仅发送左半区 (0..180, 0..200)
      const manualLeftRect = InpaintCropRect(
        x: 0,
        y: 0,
        width: 180,
        height: 200,
        sourceWidth: w,
        sourceHeight: h,
        featherPx: 8,
      );

      final cropped = InpaintCropProcessor.cropImageAndMask({
        'baseImageBytes': fullOrig,
        'maskPngBytes': fullMask,
        'cropRect': manualLeftRect.toJson(),
      });

      final croppedImg = img.decodeImage(cropped.croppedImagePng)!;
      final croppedMask = img.decodeImage(cropped.croppedMaskPng)!;
      expect(croppedImg.width, 180);
      expect(croppedImg.height, 200);
      expect(croppedMask.width, 180);
      expect(croppedMask.height, 200);

      // 断言裁剪后要发往 API 的图片中绝不含任何右半区的红色像素
      for (var y = 0; y < croppedImg.height; y += 5) {
        for (var x = 0; x < croppedImg.width; x += 5) {
          final px = croppedImg.getPixel(x, y);
          expect(px.r, 30);
          expect(px.b, 220);
        }
      }

      // 3. 模拟模型返回了不同分辨率（256x256）的纯绿局部重绘结果 -> 本地缩放并羽化回贴
      final patch256 = _makeSolidGreenPatch(256, 256);
      final stitchedBytes = InpaintCropProcessor.stitchGeneratedPatch({
        'fullOriginalBytes': fullOrig,
        'fullMaskPngBytes': fullMask,
        'generatedPatchBytes': patch256,
        'cropRect': manualLeftRect.toJson(),
      });

      final stitched = img.decodeImage(stitchedBytes)!;
      expect(stitched.width, w);
      expect(stitched.height, h);

      // 遮罩核心区域 (80, 100) 应被替换为绿色重绘内容
      final centerEdited = stitched.getPixel(80, 100);
      expect(centerEdited.g, greaterThan(190));
      expect(centerEdited.b, lessThan(80));

      // 左半区内远离遮罩的保留区 (10, 10) 应保持原蓝色
      final leftUnedited = stitched.getPixel(10, 10);
      expect(leftUnedited.r, 30);
      expect(leftUnedited.g, 80);
      expect(leftUnedited.b, 220);

      // 右半区 (300, 100) 与边界外 (205, 100) 应 100% 保持原始红色像素分毫不差
      for (final pt in const [(205, 100), (300, 100), (399, 199)]) {
        final p = stitched.getPixel(pt.$1, pt.$2);
        expect(p.r, 220);
        expect(p.g, 30);
        expect(p.b, 30);
      }
    });

    test('TaskRecord 序列化完整保留 inpaintCropRect 字段', () {
      const rect = InpaintCropRect(
        x: 12,
        y: 34,
        width: 512,
        height: 640,
        sourceWidth: 1024,
        sourceHeight: 1024,
        featherPx: 14,
      );
      const task = TaskRecord(
        id: 'crop_t1',
        prompt: 'fix face',
        params: TaskParams(),
        status: TaskStatus.done,
        createdAt: 1000,
        inpaintCropRect: rect,
      );
      final roundTrip = TaskRecord.fromJson(task.toJson());
      expect(roundTrip.inpaintCropRect, isNotNull);
      expect(roundTrip.inpaintCropRect!.x, 12);
      expect(roundTrip.inpaintCropRect!.y, 34);
      expect(roundTrip.inpaintCropRect!.width, 512);
      expect(roundTrip.inpaintCropRect!.height, 640);
      expect(roundTrip.inpaintCropRect!.featherPx, 14);
    });

    testWidgets('MaskEditorScreen 在 360px 窄屏渲染框选发送区与局部裁剪开关无溢出', (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final imgBytes = _makeSplitImage(200, 120);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: MaskEditorScreen(baseImageBytes: imgBytes),
        ),
      );
      // 等待 ui.instantiateImageCodec 解码完成
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('框选发送区'), findsOneWidget);
      expect(find.textContaining('仅发送局部裁剪区'), findsOneWidget);

      // 点击「框选发送区」自动启用局部裁剪模式并展示引导提示
      await tester.tap(find.text('框选发送区'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('蓝框外绝不上传'), findsOneWidget);
    });
  });
}
