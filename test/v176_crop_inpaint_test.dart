import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_draw_playground/domain/image_utils.dart';
import 'package:ai_draw_playground/domain/inpaint_crop_processor.dart';
import 'package:ai_draw_playground/models/app_settings.dart';
import 'package:ai_draw_playground/models/cloud_sync_config.dart';
import 'package:ai_draw_playground/models/reference_asset.dart';
import 'package:ai_draw_playground/models/task_models.dart';
import 'package:ai_draw_playground/services/cloud_sync_service.dart';
import 'package:ai_draw_playground/state/reference_assets_controller.dart';
import 'package:ai_draw_playground/state/services_provider.dart';
import 'package:ai_draw_playground/storage/image_store.dart';
import 'package:ai_draw_playground/storage/local_database.dart';
import 'package:ai_draw_playground/ui/screens/cloud_sync_screen.dart';
import 'package:ai_draw_playground/ui/screens/mask_editor_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _ReadOnlyCloudTransport implements SyncRemoteTransport {
  final Map<String, Uint8List> objects;
  int putCount = 0;

  _ReadOnlyCloudTransport(this.objects);

  @override
  Future<void> ensureBaseDir() async {}

  @override
  Future<Uint8List?> getBytes(String relativeKey, {CancelToken? cancelToken}) async =>
      objects[relativeKey];

  @override
  Future<void> putBytes(
    String relativeKey,
    Uint8List bytes, {
    required String contentType,
    CancelToken? cancelToken,
  }) async {
    putCount++;
    objects[relativeKey] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> deleteObject(String relativeKey) async {
    objects.remove(relativeKey);
  }

  @override
  Future<Set<String>> listImageNames({CancelToken? cancelToken}) async =>
      objects.keys
          .where((k) => k.startsWith('images/'))
          .map((k) => k.substring('images/'.length))
          .toSet();
}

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

  group('云端强制覆盖本地全部资产 (Force Overwrite)', () {
    test('forceOverwriteFromTransport 完全用云端替换本地任务、资产库与图片且绝不修改云端；云端空索引时保护本地不清空',
        () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('aidraw_force_ovw_');
      final db = LocalDatabase(customPath: p.join(tempDir.path, 'test.db'));
      final store = ImageStore(
        customDir: Directory(p.join(tempDir.path, 'imgs'))..createSync(),
      );
      final container = ProviderContainer(
        overrides: [
          localDatabaseProvider.overrideWithValue(db),
          imageStoreProvider.overrideWithValue(store),
        ],
      );

      try {
        final localImgBytes = _makeSolidGreenPatch(16, 16);
        final localImgId = await store.saveBytes(localImgBytes, mimeType: 'image/png');
        await db.putTask(
          TaskRecord(
            id: 'local_only_task',
            prompt: 'local old',
            params: const TaskParams(),
            status: TaskStatus.done,
            createdAt: 1000,
            outputImageIds: [localImgId],
          ),
        );
        final localLib = await container
            .read(referenceAssetsProvider.notifier)
            .createLibrary(name: '本机旧库');
        await container.read(referenceAssetsProvider.notifier).addAssetFromBytes(
              bytes: localImgBytes,
              name: 'local_ref',
              libraryId: localLib.id,
            );
        // 写入一个会拦截 cloud_task 的旧本地墓碑，验证强制覆盖时忽略本地墓碑
        await container
            .read(cloudSyncServiceProvider)
            .recordTombstone('task', 'cloud_task');

        // 1. 云端无 manifest.json 时必须报错且保留本地数据不动
        final emptyCloud = _ReadOnlyCloudTransport({});
        await expectLater(
          container.read(cloudSyncServiceProvider).forceOverwriteFromTransport(
                emptyCloud,
                const CloudSyncConfig(enabled: true),
                updateLastSyncAt: false,
              ),
          throwsA(isA<Exception>()),
        );
        expect((await db.loadTasks()).single.id, 'local_only_task');

        // 2. 云端存在完整数据时：完全替换本地并拉下云端图片、清理旧本地孤立图、零写入云端
        final cloudImgBytes = _makeSplitImage(32, 32);
        final cloudImgId = '${ImageUtils.sha256Hex(cloudImgBytes)}.png';
        final cloudManifest = {
          'version': 2,
          'updatedAt': 5000,
          'tombstones': <String, int>{},
          'tasks': [
            TaskRecord(
              id: 'cloud_task',
              prompt: 'from cloud',
              params: const TaskParams(),
              status: TaskStatus.done,
              createdAt: 2000,
              outputImageIds: [cloudImgId],
            ).toJson(),
          ],
          'collections': const [],
          'agentConversations': const [],
          'assetLibraries': [
            const AssetLibrary(
              id: 'cloud_lib',
              name: '云端资产库',
              createdAt: 2000,
              updatedAt: 2000,
            ).toJson(),
          ],
          'assetItems': [
            ReferenceAssetItem(
              id: 'cloud_asset',
              libraryId: 'cloud_lib',
              name: 'cloud_ref',
              imageId: cloudImgId,
              createdAt: 2000,
              updatedAt: 2000,
              lastUsedAt: 2000,
            ).toJson(),
          ],
          'assetPacks': const [],
        };

        final cloudTransport = _ReadOnlyCloudTransport({
          'manifest.json': Uint8List.fromList(utf8.encode(jsonEncode(cloudManifest))),
          'images/$cloudImgId': cloudImgBytes,
        });

        final summary = await container
            .read(cloudSyncServiceProvider)
            .forceOverwriteFromTransport(
              cloudTransport,
              const CloudSyncConfig(enabled: true),
              updateLastSyncAt: false,
            );

        expect(cloudTransport.putCount, 0);
        expect(summary.mergedTasks, 1);
        expect(summary.mergedAssetLibraries, 1);
        expect(summary.mergedAssetItems, 1);
        expect(summary.downloadedImages, 1);

        final tasksAfter = await db.loadTasks();
        expect(tasksAfter.map((t) => t.id).toList(), ['cloud_task']);

        await container.read(referenceAssetsProvider.notifier).load();
        final assetsState = container.read(referenceAssetsProvider);
        expect(assetsState.libraries.map((l) => l.name).toList(), ['云端资产库']);
        expect(assetsState.assets.map((a) => a.id).toList(), ['cloud_asset']);

        // 云端图已落地，旧本机独有图已清理
        expect(await store.readBytes(cloudImgId), isNotNull);
        expect(await store.readBytes(localImgId), isNull);
      } finally {
        container.dispose();
        await db.close();
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets('CloudSyncScreen 在同步按钮旁展示「强制覆盖」按钮，点击弹出确认弹窗', (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final tempDir = Directory.systemTemp.createTempSync('aidraw_sync_btn_ui_');
      final db = LocalDatabase(customPath: p.join(tempDir.path, 'ui.db'));
      final container = ProviderContainer(
        overrides: [localDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      });

      await tester.runAsync(
        () => container.read(settingsProvider.notifier).updateSettings(
              AppSettings.defaults().copyWith(
                cloudSync: const CloudSyncConfig(
                  enabled: true,
                  protocol: CloudSyncProtocol.s3,
                  s3Endpoint: 'https://demo.r2.cloudflarestorage.com',
                  s3Bucket: 'sync-bucket',
                  s3AccessKeyId: 'AK',
                  s3SecretAccessKey: 'SK',
                ),
              ),
            ),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: CloudSyncScreen()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // 滚到底部按钮区，确认「立即云同步」与「强制覆盖」并排展示无溢出
      final forceBtn = find.text('强制覆盖');
      await tester.scrollUntilVisible(
        forceBtn,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('立即云同步'), findsOneWidget);
      expect(forceBtn, findsOneWidget);

      await tester.tap(forceBtn);
      await tester.pumpAndSettle();

      expect(find.text('强制用云端覆盖本地？'), findsOneWidget);
      expect(find.text('确认强制覆盖'), findsOneWidget);

      // 点取消关闭弹窗
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('强制用云端覆盖本地？'), findsNothing);
    });
  });
}
