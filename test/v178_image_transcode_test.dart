import 'dart:io';
import 'dart:typed_data';

import 'package:ai_draw_playground/domain/image_utils.dart';
import 'package:ai_draw_playground/models/agent_models.dart';
import 'package:ai_draw_playground/models/task_models.dart';
import 'package:ai_draw_playground/services/image_transcode_service.dart';
import 'package:ai_draw_playground/state/reference_assets_controller.dart';
import 'package:ai_draw_playground/state/services_provider.dart';
import 'package:ai_draw_playground/storage/image_store.dart';
import 'package:ai_draw_playground/storage/local_database.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _makeBmpBytes() {
  final pic = img.Image(width: 8, height: 8, numChannels: 3);
  for (var y = 0; y < 8; y++) {
    for (var x = 0; x < 8; x++) {
      pic.setPixelRgb(x, y, 50, 140, 220);
    }
  }
  return Uint8List.fromList(img.encodeBmp(pic));
}

Uint8List _makeStandardJpeg() {
  final pic = img.Image(width: 12, height: 10, numChannels: 3);
  for (var y = 0; y < 10; y++) {
    for (var x = 0; x < 12; x++) {
      pic.setPixelRgb(x, y, 200, 120, 40);
    }
  }
  return Uint8List.fromList(img.encodeJpg(pic, quality: 92));
}

Uint8List _makeFakeHeicBytes() => Uint8List.fromList([
      0x00, 0x00, 0x00, 0x18,
      0x66, 0x74, 0x79, 0x70, // ftyp
      0x68, 0x65, 0x69, 0x63, // heic
      0x00, 0x00, 0x00, 0x00,
      0x6D, 0x69, 0x66, 0x31, // mif1
      0x68, 0x65, 0x69, 0x63, // heic
    ]);

Uint8List _makeFakeAvifBytes() => Uint8List.fromList([
      0x00, 0x00, 0x00, 0x18,
      0x66, 0x74, 0x79, 0x70, // ftyp
      0x61, 0x76, 0x69, 0x66, // avif
      0x00, 0x00, 0x00, 0x00,
    ]);

void main() {
  group('方案 A：全格式图片检测、自动标准化转码与存量 HEIC 一键修复', () {
    test('ImageUtils 准确识别 HEIC / AVIF / BMP 文件头，绝不误判为标准 PNG', () {
      final heic = _makeFakeHeicBytes();
      final avif = _makeFakeAvifBytes();
      final bmp = _makeBmpBytes();
      final jpg = _makeStandardJpeg();

      expect(ImageUtils.detectMimeFromBytes(heic), 'image/heic');
      expect(ImageUtils.detectMimeFromBytes(avif), 'image/avif');
      expect(ImageUtils.detectMimeFromBytes(bmp), 'image/bmp');
      expect(ImageUtils.detectMimeFromBytes(jpg), 'image/jpeg');

      expect(ImageUtils.isStandardWebImageBytes(heic), isFalse);
      expect(ImageUtils.isStandardWebImageBytes(avif), isFalse);
      expect(ImageUtils.isStandardWebImageBytes(bmp), isFalse);
      expect(ImageUtils.isStandardWebImageBytes(jpg), isTrue);
    });

    test('ImageStore.saveBytes 自动将 BMP 等非标准图片转码为通用 JPEG/PNG 落盘', () async {
      final tempDir = Directory.systemTemp.createTempSync('aidraw_bmp_norm_');
      final store = ImageStore(
        customDir: Directory(p.join(tempDir.path, 'imgs'))..createSync(),
      );
      try {
        final bmp = _makeBmpBytes();
        final savedId = await store.saveBytes(bmp);
        expect(savedId.endsWith('.jpg') || savedId.endsWith('.png'), isTrue);
        final storedBytes = await store.readBytes(savedId);
        expect(storedBytes, isNotNull);
        expect(ImageUtils.isStandardWebImageBytes(storedBytes!), isTrue);
      } finally {
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('repairIncompatibleStoredImages 自动修复伪装 .png 的存量 HEIC，并同步更新资产库/任务/Agent 引用与墓碑',
        () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('aidraw_heic_repair_');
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
        // 模拟历史遗留：真实字节为 ftypheic，但后缀误存为 .png
        final heicBytes = _makeFakeHeicBytes();
        final oldHeicId = '${ImageUtils.sha256Hex(heicBytes)}.png';
        await store.saveRawWithId(oldHeicId, heicBytes);

        final lib = await container
            .read(referenceAssetsProvider.notifier)
            .createLibrary(name: '望朔');
        final oldAsset = await container
            .read(referenceAssetsProvider.notifier)
            .addAssetFromStoredImageId(
              imageId: oldHeicId,
              name: 'IMG_1614',
              libraryId: lib.id,
              mimeType: 'image/png',
              contentHash: oldHeicId,
            );

        await db.putTask(
          TaskRecord(
            id: 't_heic',
            prompt: 'edit',
            params: const TaskParams(),
            status: TaskStatus.done,
            createdAt: 1000,
            inputImageIds: [oldHeicId],
            outputImageIds: [oldHeicId],
          ),
        );
        await db.putAgentConversation(
          AgentConversation(
            id: 'c_heic',
            title: 'chat',
            createdAt: 1000,
            updatedAt: 1000,
            messages: [
              AgentMessage(
                id: 'm1',
                role: AgentMessageRole.user,
                text: 'hi',
                imageIds: [oldHeicId],
                createdAt: 1000,
              ),
            ],
          ),
        );

        final convertedJpeg = _makeStandardJpeg();
        final expectedNewId = '${ImageUtils.sha256Hex(convertedJpeg)}.jpg';

        final summary = await ImageTranscodeService.repairIncompatibleStoredImages(
          db: db,
          imageStore: store,
          cloudSyncService: container.read(cloudSyncServiceProvider),
          transcoderOverride: (_) async => (
            bytes: convertedJpeg,
            mimeType: 'image/jpeg',
          ),
        );

        expect(summary.incompatibleFound, 1);
        expect(summary.repairedCount, 1);
        expect(summary.failedCount, 0);
        expect(summary.updatedAssets, 1);
        expect(summary.updatedTasks, 1);
        expect(summary.updatedConversations, 1);

        // 旧 HEIC 文件已被删除，新标准 JPEG 文件已落盘
        expect(await store.readBytes(oldHeicId), isNull);
        final newBytes = await store.readBytes(expectedNewId);
        expect(newBytes, isNotNull);
        expect(ImageUtils.detectMimeFromBytes(newBytes!), 'image/jpeg');

        // 资产库、任务、Agent 对话均已切换为新 JPEG ID
        await container.read(referenceAssetsProvider.notifier).load();
        final repairedAsset =
            container.read(referenceAssetsProvider).assetById(oldAsset.id)!;
        expect(repairedAsset.imageId, expectedNewId);
        expect(repairedAsset.mimeType, 'image/jpeg');
        expect(repairedAsset.contentHash, expectedNewId);

        final repairedTask = (await db.loadTasks()).single;
        expect(repairedTask.inputImageIds, [expectedNewId]);
        expect(repairedTask.outputImageIds, [expectedNewId]);

        final repairedConv = (await db.loadAgentConversations()).single;
        expect(repairedConv.messages.single.imageIds, [expectedNewId]);

        // 已写入旧 HEIC 的内容墓碑，确保云同步时自动清理云端与对端的旧坏图
        final tombstonesRaw = await db.getKv('cloud_sync_tombstones_v1');
        expect(tombstonesRaw, contains('assetContent:${lib.id}::$oldHeicId'));
      } finally {
        container.dispose();
        await db.close();
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });
  });
}
