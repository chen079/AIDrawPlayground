import 'dart:io';
import 'dart:typed_data';

import 'package:ai_draw_playground/models/cloud_sync_config.dart';
import 'package:ai_draw_playground/models/reference_asset.dart';
import 'package:ai_draw_playground/models/task_models.dart';
import 'package:ai_draw_playground/services/cloud_sync_service.dart';
import 'package:ai_draw_playground/services/gallery_album_service.dart';
import 'package:ai_draw_playground/services/lan_sync_service.dart';
import 'package:ai_draw_playground/state/reference_assets_controller.dart';
import 'package:ai_draw_playground/state/services_provider.dart';
import 'package:ai_draw_playground/storage/image_store.dart';
import 'package:ai_draw_playground/storage/local_database.dart';
import 'package:ai_draw_playground/ui/screens/cloud_sync_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _InMemorySyncTransport implements SyncRemoteTransport {
  final Map<String, Uint8List> objects = {};

  @override
  Future<void> ensureBaseDir() async {}

  @override
  Future<Uint8List?> getBytes(String relativeKey, {CancelToken? cancelToken}) async {
    return objects[relativeKey];
  }

  @override
  Future<void> putBytes(
    String relativeKey,
    Uint8List bytes, {
    required String contentType,
    CancelToken? cancelToken,
  }) async {
    objects[relativeKey] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> deleteObject(String relativeKey) async {
    objects.remove(relativeKey);
  }

  @override
  Future<Set<String>> listImageNames({CancelToken? cancelToken}) async {
    return objects.keys
        .where((k) => k.startsWith('images/'))
        .map((k) => k.substring('images/'.length))
        .toSet();
  }
}

Uint8List _makePngVariant(int tagByte) => Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
      0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
      0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82, tagByte,
    ]);

void main() {
  group('v1.7.0 多端同步（云同步 + 局域网直连 + 资产库双向桥接）', () {
    test('云同步配置口令与局域网配对口令编解码往返一致', () {
      const cfg = CloudSyncConfig(
        enabled: true,
        protocol: CloudSyncProtocol.s3,
        s3Endpoint: 'https://demo.r2.cloudflarestorage.com',
        s3Bucket: 'my-draw-bucket',
        s3Region: 'auto',
        s3AccessKeyId: 'AKIA123456',
        s3SecretAccessKey: 'SECRET987654',
        syncTasksAndImages: true,
        syncAssetLibraries: true,
        assetSyncMode: AssetSyncMode.pinnedOnly,
      );
      final code = CloudSyncService.encodeCloudConfigShareCode(cfg);
      expect(code.startsWith('aidraw-cloud://'), isTrue);
      final decoded = CloudSyncService.decodeCloudConfigShareCode(code);
      expect(decoded, isNotNull);
      expect(decoded!.s3Bucket, 'my-draw-bucket');
      expect(decoded.s3SecretAccessKey, 'SECRET987654');
      expect(decoded.assetSyncMode, AssetSyncMode.pinnedOnly);

      final lanCode = LanSyncService.encodePairingCode(
        host: '192.168.1.25',
        port: 47921,
        pin: '654321',
      );
      final parsedLan = LanSyncService.parsePairingCode(lanCode);
      expect(parsedLan, isNotNull);
      expect(parsedLan!.host, '192.168.1.25');
      expect(parsedLan.port, 47921);
      expect(parsedLan.pin, '654321');
    });

    test('端到端局域网双向同步：电脑直连文件夹与手机资产库+画廊无损互通、同名库自动归并', () async {
      SharedPreferences.setMockInitialValues({});
      final prevHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final tempRoot = Directory.systemTemp.createTempSync('aidraw_lan_e2e_');

      // Device A: 模拟 Windows 电脑（带直连文件夹「芙莉莲」与画廊任务 A）
      final dbA = LocalDatabase(customPath: p.join(tempRoot.path, 'a.db'));
      final storeA = ImageStore(
        customDir: Directory(p.join(tempRoot.path, 'a_images'))..createSync(),
      );
      final pcLinkedDir = Directory(p.join(tempRoot.path, 'pc_assets', '芙莉莲'))
        ..createSync(recursive: true);
      File(p.join(pcLinkedDir.path, 'pc_ref.png'))
          .writeAsBytesSync(_makePngVariant(11));

      final containerA = ProviderContainer(
        overrides: [
          localDatabaseProvider.overrideWithValue(dbA),
          imageStoreProvider.overrideWithValue(storeA),
        ],
      );

      // Device B: 模拟 Android 手机（带同名库「芙莉莲」、独立库「赛博画风」与画廊任务 B）
      final dbB = LocalDatabase(customPath: p.join(tempRoot.path, 'b.db'));
      final storeB = ImageStore(
        customDir: Directory(p.join(tempRoot.path, 'b_images'))..createSync(),
      );
      final containerB = ProviderContainer(
        overrides: [
          localDatabaseProvider.overrideWithValue(dbB),
          imageStoreProvider.overrideWithValue(storeB),
        ],
      );

      final syncA = containerA.read(cloudSyncServiceProvider);
      final lanA = containerA.read(lanSyncServiceProvider);
      final lanB = containerB.read(lanSyncServiceProvider);

      try {
        // 1. 准备 Device A 数据
        final taskAImg = await storeA.saveBytes(_makePngVariant(1), mimeType: 'image/png');
        await dbA.putTask(
          TaskRecord(
            id: 'task_from_pc',
            createdAt: 1700000001000,
            prompt: 'PC端绘制的风景',
            apiProvider: 'openai',
            apiModel: 'gpt-image-1',
            params: const TaskParams(),
            status: TaskStatus.done,
            outputImageIds: [taskAImg],
          ),
        );
        final pcAlbums = await GalleryAlbumService.scanDirectoriesAsAlbums([pcLinkedDir.path]);
        await containerA
            .read(referenceAssetsProvider.notifier)
            .linkLocalFolderAlbums(pcAlbums, defaultRole: ReferenceImageRole.subject);

        // 2. 准备 Device B 数据
        final taskBImg = await storeB.saveBytes(_makePngVariant(2), mimeType: 'image/png');
        await dbB.putTask(
          TaskRecord(
            id: 'task_from_phone',
            createdAt: 1700000002000,
            prompt: '手机端绘制的角色',
            apiProvider: 'gemini',
            apiModel: 'gemini-3-pro-image',
            params: const TaskParams(),
            status: TaskStatus.done,
            outputImageIds: [taskBImg],
          ),
        );
        final phoneFrieren = await containerB
            .read(referenceAssetsProvider.notifier)
            .createLibrary(name: '芙莉莲', defaultRole: ReferenceImageRole.subject);
        await containerB.read(referenceAssetsProvider.notifier).addAssetFromBytes(
              bytes: _makePngVariant(22),
              name: 'phone_ref',
              libraryId: phoneFrieren.id,
              role: ReferenceImageRole.subject,
              selectedAsReference: true,
            );
        final phoneCyber = await containerB
            .read(referenceAssetsProvider.notifier)
            .createLibrary(name: '赛博画风', defaultRole: ReferenceImageRole.style);
        await containerB.read(referenceAssetsProvider.notifier).addAssetFromBytes(
              bytes: _makePngVariant(33),
              name: 'cyber_ref',
              libraryId: phoneCyber.id,
              role: ReferenceImageRole.style,
              selectedAsReference: true,
            );

        // 3. 在 Device A 启动真实局域网 HTTP 同步服务
        final started = await lanA.startServer(
          preferredPort: 0,
          syncOptions: const CloudSyncConfig(
            syncTasksAndImages: true,
            syncAssetLibraries: true,
            assetSyncMode: AssetSyncMode.all,
          ),
        );

        // 错误配对码必须被拒绝
        await expectLater(
          () => lanB.pingHost(
            host: '127.0.0.1',
            port: started.port,
            pin: '000000',
          ),
          throwsException,
        );

        // 正确配对码握手成功
        final peer = await lanB.pingHost(
          host: '127.0.0.1',
          port: started.port,
          pin: started.pin,
        );
        expect(peer.taskCount, 1);
        expect(peer.libraryCount, 1);

        // 4. Device B 发起局域网双向同步
        final summary = await lanB.syncWithHost(
          host: '127.0.0.1',
          port: started.port,
          pin: started.pin,
          config: const CloudSyncConfig(
            syncTasksAndImages: true,
            syncAssetLibraries: true,
            assetSyncMode: AssetSyncMode.all,
          ),
        );
        expect(summary.mergedTasks, 2);
        expect(summary.mergedAssetLibraries, 2);
        expect(summary.uploadedImages, greaterThanOrEqualTo(3));
        expect(summary.downloadedImages, greaterThanOrEqualTo(2));

        // 5. 校验 Device B (手机)：拿到 PC 任务 + PC 的直连图片（且已转为手机标准 ID，无 local: 泄漏）
        await containerB.read(referenceAssetsProvider.notifier).load();
        final phoneTasks = await dbB.loadTasks();
        expect(phoneTasks.map((t) => t.id).toSet(), {'task_from_pc', 'task_from_phone'});
        expect(await storeB.readBytes(taskAImg), isNotNull);

        final phoneState = containerB.read(referenceAssetsProvider);
        expect(phoneState.libraries.length, 2); // 同名「芙莉莲」归并 + 「赛博画风」
        final phoneMergedFrieren = phoneState.libraryByName('芙莉莲')!;
        final phoneFrierenAssets = phoneState.assetsInLibrary(phoneMergedFrieren.id);
        expect(phoneFrierenAssets.length, 2);
        for (final a in phoneFrierenAssets) {
          expect(ImageStore.isLinkedFileId(a.imageId), isFalse);
          expect(await storeB.readBytes(a.imageId), isNotNull);
        }

        // 6. 校验 Device A (PC)：拿到手机任务 + 手机的「赛博画风」库 + 手机图片已自动落盘到 PC 直连文件夹！
        await containerA.read(referenceAssetsProvider.notifier).load();
        final pcTasks = await dbA.loadTasks();
        expect(pcTasks.map((t) => t.id).toSet(), {'task_from_pc', 'task_from_phone'});
        expect(await storeA.readBytes(taskBImg), isNotNull);

        final pcState = containerA.read(referenceAssetsProvider);
        expect(pcState.libraries.length, 2);
        final pcMergedFrieren = pcState.libraryByName('芙莉莲')!;
        expect(pcMergedFrieren.isLinkedFolder, isTrue);
        expect(pcState.assetsInLibrary(pcMergedFrieren.id).length, 2);
        // PC 直连文件夹中现在既有原 pc_ref.png，也有手机同步过来的 phone_ref.png
        expect(pcLinkedDir.listSync().whereType<File>().length, 2);
        expect(syncA, isNotNull);
      } finally {
        HttpOverrides.global = prevHttpOverrides;
        await lanA.stopServer();
        containerA.dispose();
        containerB.dispose();
        await dbA.close();
        await dbB.close();
        try {
          tempRoot.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('资产库 pinnedOnly 模式仅上传勾选的参考资产图片，大幅节省空间', () async {
      SharedPreferences.setMockInitialValues({});
      final tempRoot = Directory.systemTemp.createTempSync('aidraw_pinned_sync_');
      final db = LocalDatabase(customPath: p.join(tempRoot.path, 'p.db'));
      final store = ImageStore(
        customDir: Directory(p.join(tempRoot.path, 'imgs'))..createSync(),
      );
      final container = ProviderContainer(
        overrides: [
          localDatabaseProvider.overrideWithValue(db),
          imageStoreProvider.overrideWithValue(store),
        ],
      );
      try {
        final lib = await container
            .read(referenceAssetsProvider.notifier)
            .createLibrary(name: '大图库');
        await container.read(referenceAssetsProvider.notifier).addAssetFromBytes(
              bytes: _makePngVariant(51),
              name: 'pinned_img',
              libraryId: lib.id,
              selectedAsReference: true,
            );
        await container.read(referenceAssetsProvider.notifier).addAssetFromBytes(
              bytes: _makePngVariant(52),
              name: 'unpinned_img',
              libraryId: lib.id,
              selectedAsReference: false,
            );

        final transport = _InMemorySyncTransport();
        final summary = await container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(
              transport,
              const CloudSyncConfig(
                enabled: true,
                syncTasksAndImages: false,
                syncAssetLibraries: true,
                assetSyncMode: AssetSyncMode.pinnedOnly,
              ),
              updateLastSyncAt: false,
            );

        expect(summary.mergedAssetLibraries, 1);
        expect(summary.uploadedImages, 1);
        expect((await transport.listImageNames()).length, 1);
      } finally {
        container.dispose();
        await db.close();
        try {
          tempRoot.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('v1.7.1 回归：本机缺失图片文件时自动识别补全下载 + S3 分页解析 + 双向删图墓碑防复活', () async {
      SharedPreferences.setMockInitialValues({});
      // 1. S3 ListObjectsV2 分页解析
      const page1Xml = '''
<ListBucketResult>
  <IsTruncated>true</IsTruncated>
  <NextContinuationToken>tok_page_2</NextContinuationToken>
  <Contents><Key>ai-draw-playground/images/aaa.png</Key></Contents>
</ListBucketResult>
''';
      final parsedPage = CloudSyncService.parseS3ListPage(page1Xml);
      expect(parsedPage.keys, ['ai-draw-playground/images/aaa.png']);
      expect(parsedPage.nextContinuationToken, 'tok_page_2');

      // 2. 缺失本地文件的资产库条目在再次同步时自动自愈下载 + 删图墓碑双向同步防复活
      final tempRoot = Directory.systemTemp.createTempSync('aidraw_v171_heal_');
      final dbA = LocalDatabase(customPath: p.join(tempRoot.path, 'a.db'));
      final storeA = ImageStore(
        customDir: Directory(p.join(tempRoot.path, 'a_imgs'))..createSync(),
      );
      final dbB = LocalDatabase(customPath: p.join(tempRoot.path, 'b.db'));
      final storeB = ImageStore(
        customDir: Directory(p.join(tempRoot.path, 'b_imgs'))..createSync(),
      );
      final containerA = ProviderContainer(
        overrides: [
          localDatabaseProvider.overrideWithValue(dbA),
          imageStoreProvider.overrideWithValue(storeA),
        ],
      );
      final containerB = ProviderContainer(
        overrides: [
          localDatabaseProvider.overrideWithValue(dbB),
          imageStoreProvider.overrideWithValue(storeB),
        ],
      );
      final transport = _InMemorySyncTransport();

      try {
        // Device A 创建库与 2 张图并上传到 transport
        final libA = await containerA
            .read(referenceAssetsProvider.notifier)
            .createLibrary(name: '李书剑');
        final item1 = await containerA
            .read(referenceAssetsProvider.notifier)
            .addAssetFromBytes(
              bytes: _makePngVariant(71),
              name: 'img1',
              libraryId: libA.id,
              selectedAsReference: true,
            );
        final item2 = await containerA
            .read(referenceAssetsProvider.notifier)
            .addAssetFromBytes(
              bytes: _makePngVariant(72),
              name: 'img2',
              libraryId: libA.id,
              selectedAsReference: false,
            );

        await containerA.read(cloudSyncServiceProvider).syncWithTransport(
              transport,
              const CloudSyncConfig(
                enabled: true,
                syncTasksAndImages: false,
                syncAssetLibraries: true,
                assetSyncMode: AssetSyncMode.all,
              ),
              updateLastSyncAt: false,
            );

        // Device B 先用 pinnedOnly 同步 -> B 端只应落盘 1 张已勾选图，不出现空白灰块
        await containerB.read(cloudSyncServiceProvider).syncWithTransport(
              transport,
              const CloudSyncConfig(
                enabled: true,
                syncTasksAndImages: false,
                syncAssetLibraries: true,
                assetSyncMode: AssetSyncMode.pinnedOnly,
              ),
              updateLastSyncAt: false,
            );
        await containerB.read(referenceAssetsProvider.notifier).load();
        expect(containerB.read(referenceAssetsProvider).assets.length, 1);

        // Device B 切换为 all 模式并人为删掉本地磁盘图片模拟旧版缺失文件 -> 同步后必须自动补全 2 张图！
        await storeB.clearAllImages();
        final healRes = await containerB
            .read(cloudSyncServiceProvider)
            .syncWithTransport(
              transport,
              const CloudSyncConfig(
                enabled: true,
                syncTasksAndImages: false,
                syncAssetLibraries: true,
                assetSyncMode: AssetSyncMode.all,
              ),
              updateLastSyncAt: false,
            );
        expect(healRes.downloadedImages, 2);
        expect(await storeB.readBytes(item1.imageId), isNotNull);
        expect(await storeB.readBytes(item2.imageId), isNotNull);

        // Device B 删除 item2 -> 写入墓碑 -> 同步到远端再同步回 Device A -> A 端也删除 item2 且不复活
        await containerB.read(referenceAssetsProvider.notifier).load();
        await containerB.read(referenceAssetsProvider.notifier).deleteAsset(item2.id);
        await containerB.read(cloudSyncServiceProvider).syncWithTransport(
              transport,
              const CloudSyncConfig(
                enabled: true,
                syncTasksAndImages: false,
                syncAssetLibraries: true,
                assetSyncMode: AssetSyncMode.all,
              ),
              updateLastSyncAt: false,
            );
        await containerA.read(cloudSyncServiceProvider).syncWithTransport(
              transport,
              const CloudSyncConfig(
                enabled: true,
                syncTasksAndImages: false,
                syncAssetLibraries: true,
                assetSyncMode: AssetSyncMode.all,
              ),
              updateLastSyncAt: false,
            );
        await containerA.read(referenceAssetsProvider.notifier).load();
        expect(containerA.read(referenceAssetsProvider).assets.length, 1);
        expect(containerA.read(referenceAssetsProvider).assets.first.id, item1.id);
      } finally {
        containerA.dispose();
        containerB.dispose();
        await dbA.close();
        await dbB.close();
        try {
          tempRoot.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets('CloudSyncScreen 在手机窄屏 (360px) 与桌面宽屏 (1280px) 双 Tab 渲染无溢出',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      for (final size in const [Size(360, 800), Size(1280, 800)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: CloudSyncScreen()),
          ),
        );
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.takeException(), isNull);
        expect(find.text('同步角色与风格资产库（含跨库套组）'), findsOneWidget);

        await tester.tap(find.text('局域网直连 (Wi-Fi)'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('方式 A：开启本机局域网同步服务'), findsOneWidget);
        expect(find.text('方式 B：连接另一台设备双向同步'), findsOneWidget);
      }
    });
  });
}
