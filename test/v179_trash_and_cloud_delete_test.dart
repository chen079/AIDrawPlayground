import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_draw_playground/models/cloud_sync_config.dart';
import 'package:ai_draw_playground/models/reference_asset.dart';
import 'package:ai_draw_playground/models/task_models.dart';
import 'package:ai_draw_playground/services/cloud_sync_service.dart';
import 'package:ai_draw_playground/state/reference_assets_controller.dart';
import 'package:ai_draw_playground/state/services_provider.dart';
import 'package:ai_draw_playground/state/tasks_controller.dart';
import 'package:ai_draw_playground/storage/image_store.dart';
import 'package:ai_draw_playground/storage/local_database.dart';
import 'package:ai_draw_playground/ui/screens/reference_assets_sheet.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _png(int tag) => Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
      0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
      0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82, tag,
    ]);

class _InMemorySyncTransport implements EtagAwareSyncTransport {
  final Map<String, Uint8List> objects = {};
  final Map<String, String> etags = {};
  int _rev = 0;

  @override
  Future<void> ensureBaseDir() async {}

  @override
  Future<Uint8List?> getBytes(
    String relativeKey, {
    CancelToken? cancelToken,
  }) async {
    final b = objects[relativeKey];
    return b == null ? null : Uint8List.fromList(b);
  }

  @override
  Future<({Uint8List? bytes, String? etag})> getBytesWithEtag(
    String relativeKey, {
    CancelToken? cancelToken,
  }) async {
    final b = objects[relativeKey];
    return (
      bytes: b == null ? null : Uint8List.fromList(b),
      etag: etags[relativeKey],
    );
  }

  @override
  Future<void> putBytes(
    String relativeKey,
    Uint8List bytes, {
    required String contentType,
    CancelToken? cancelToken,
  }) async {
    objects[relativeKey] = Uint8List.fromList(bytes);
    etags[relativeKey] = '"rev-${++_rev}"';
  }

  @override
  Future<void> putBytesWithEtag(
    String relativeKey,
    Uint8List bytes, {
    required String contentType,
    String? ifMatchEtag,
    CancelToken? cancelToken,
  }) async {
    final current = etags[relativeKey];
    if (ifMatchEtag != null && current != null && current != ifMatchEtag) {
      throw const SyncPreconditionFailedException('etag mismatch');
    }
    await putBytes(
      relativeKey,
      bytes,
      contentType: contentType,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<void> deleteObject(String relativeKey) async {
    objects.remove(relativeKey);
    etags.remove(relativeKey);
  }

  @override
  Future<Set<String>> listImageNames({CancelToken? cancelToken}) async {
    return objects.keys
        .where((k) => k.startsWith('images/'))
        .map((k) => k.substring(7))
        .toSet();
  }

  @override
  void close() {}
}

class _DeviceEnv {
  final Directory rootDir;
  final LocalDatabase db;
  final ImageStore imageStore;
  final ProviderContainer container;

  _DeviceEnv._({
    required this.rootDir,
    required this.db,
    required this.imageStore,
    required this.container,
  });

  static Future<_DeviceEnv> create(String prefix) async {
    final dir = await Directory.systemTemp.createTemp(prefix);
    final db = LocalDatabase(customPath: p.join(dir.path, 'app.db'));
    final imgDir = Directory(p.join(dir.path, 'images'))..createSync();
    final store = ImageStore(customDir: imgDir);
    final container = ProviderContainer(
      overrides: [
        localDatabaseProvider.overrideWithValue(db),
        imageStoreProvider.overrideWithValue(store),
      ],
    );
    await container.read(referenceAssetsProvider.notifier).load();
    return _DeviceEnv._(
      rootDir: dir,
      db: db,
      imageStore: store,
      container: container,
    );
  }

  Future<void> dispose() async {
    container.dispose();
    await db.close();
    if (await rootDir.exists()) {
      await rootDir.delete(recursive: true);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Recycle Bin (回收站)', () {
    test('soft delete moves asset to trash, protects image from GC, and restores cleanly across reload & sync', () async {
      final env = await _DeviceEnv.create('aidraw_v179_trash_');
      try {
        final notifier = env.container.read(referenceAssetsProvider.notifier);
        final lib = await notifier.createLibrary(
          name: '角色A',
          defaultRole: ReferenceImageRole.subject,
        );
        final asset = await notifier.addAssetFromBytes(
          bytes: _png(11),
          mimeType: 'image/png',
          libraryId: lib.id,
          name: '正视图',
          selectedAsReference: true,
        );

        // 1. Delete asset -> moves into Recycle Bin, image file stays intact
        await notifier.deleteAsset(asset.id);
        var state = env.container.read(referenceAssetsProvider);
        expect(state.assets, isEmpty);
        expect(state.trash.length, 1);
        expect(state.trash.first.item.id, asset.id);
        expect(state.trash.first.originalLibraryName, '角色A');
        expect(state.referencedImageIds.contains(asset.imageId), isTrue);
        expect(await env.imageStore.readBytes(asset.imageId), isNotNull);

        // 2. TasksNotifier clearLocalData(clearTasks: true) must NOT GC trashed image
        await env.container
            .read(tasksProvider.notifier)
            .clearLocalData(clearTasks: true, clearConfig: false);
        expect(await env.imageStore.readBytes(asset.imageId), isNotNull);

        // 3. Reload from SQLite preserves trash
        await notifier.load();
        expect(env.container.read(referenceAssetsProvider).trash.length, 1);

        // 4. Delete the parent library too, then restore from trash -> library auto-recreated!
        await notifier.deleteLibrary(lib.id);
        expect(env.container.read(referenceAssetsProvider).libraries, isEmpty);

        final restoredCount = await notifier.restoreFromTrash([asset.id]);
        expect(restoredCount, 1);
        state = env.container.read(referenceAssetsProvider);
        expect(state.trash, isEmpty);
        expect(state.libraries.length, 1);
        expect(state.libraries.first.name, '角色A');
        expect(state.assets.length, 1);
        expect(state.assets.first.id, asset.id);

        // 5. Syncing after restore must NOT let old tombstones re-delete the restored asset!
        final remote = _InMemorySyncTransport();
        const cfg = CloudSyncConfig(
          enabled: true,
          protocol: CloudSyncProtocol.s3,
          s3Endpoint: 'https://r2.example.com',
          s3Bucket: 'bucket',
          s3AccessKeyId: 'ak',
          s3SecretAccessKey: 'sk',
          syncTasksAndImages: true,
          syncAssetLibraries: true,
        );
        await env.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfg);
        await notifier.load();
        final afterSync = env.container.read(referenceAssetsProvider);
        expect(afterSync.libraries.length, 1);
        expect(afterSync.assets.length, 1);
        expect(afterSync.assets.first.id, asset.id);
      } finally {
        await env.dispose();
      }
    });

    test('permanentlyDeleteFromTrash & emptyTrash clean unreferenced local images while keeping task images', () async {
      final env = await _DeviceEnv.create('aidraw_v179_purge_');
      try {
        final notifier = env.container.read(referenceAssetsProvider.notifier);
        final lib = await notifier.createLibrary(name: '清理测试');
        final a1 = await notifier.addAssetFromBytes(
          bytes: _png(21),
          mimeType: 'image/png',
          libraryId: lib.id,
          name: '仅资产库图',
        );
        final a2 = await notifier.addAssetFromBytes(
          bytes: _png(22),
          mimeType: 'image/png',
          libraryId: lib.id,
          name: '任务共用图',
        );

        // Put a TaskRecord referencing a2.imageId
        final now = DateTime.now().millisecondsSinceEpoch;
        await env.db.putTask(
          TaskRecord(
            id: 'task_shared',
            prompt: 'shared image test',
            params: const TaskParams(),
            createdAt: now,
            updatedAt: now,
            status: TaskStatus.done,
            outputImageIds: [a2.imageId],
          ),
        );

        await notifier.deleteAssetsBatch([a1.id, a2.id], moveToTrash: true);
        expect(env.container.read(referenceAssetsProvider).trash.length, 2);

        final purged = await notifier.emptyTrash();
        expect(purged, 2);
        expect(env.container.read(referenceAssetsProvider).trash, isEmpty);
        // Unreferenced image removed; task-referenced image preserved
        expect(await env.imageStore.readBytes(a1.imageId), isNull);
        expect(await env.imageStore.readBytes(a2.imageId), isNotNull);
      } finally {
        await env.dispose();
      }
    });
  });

  group('Delete from Cloud & Cross-Device Sync Deletion (从云端删除)', () {
    test('deletes selected assets from cloud, prunes only unreferenced remote images, and propagates deletion to all synced devices including same-name libraries', () async {
      final devA = await _DeviceEnv.create('aidraw_v179_devA_');
      final devB = await _DeviceEnv.create('aidraw_v179_devB_');
      final devC = await _DeviceEnv.create('aidraw_v179_devC_');
      try {
        final remote = _InMemorySyncTransport();
        const cfg = CloudSyncConfig(
          enabled: true,
          protocol: CloudSyncProtocol.s3,
          s3Endpoint: 'https://r2.example.com',
          s3Bucket: 'bucket',
          s3AccessKeyId: 'ak',
          s3SecretAccessKey: 'sk',
          syncTasksAndImages: true,
          syncAssetLibraries: true,
        );

        // Device A creates library "望朔" with 3 assets:
        // - assetDeleteOnly: will be deleted from cloud (unreferenced elsewhere -> remote image deleted)
        // - assetDeleteShared: will be deleted from cloud, but also referenced by a TaskRecord -> remote image preserved!
        // - assetKeep: stays untouched
        final notifierA = devA.container.read(referenceAssetsProvider.notifier);
        final libA = await notifierA.createLibrary(name: '望朔');
        final assetDeleteOnly = await notifierA.addAssetFromBytes(
          bytes: _png(31),
          mimeType: 'image/png',
          libraryId: libA.id,
          name: '待删图1',
        );
        final assetDeleteShared = await notifierA.addAssetFromBytes(
          bytes: _png(32),
          mimeType: 'image/png',
          libraryId: libA.id,
          name: '待删共用图2',
        );
        final assetKeep = await notifierA.addAssetFromBytes(
          bytes: _png(33),
          mimeType: 'image/png',
          libraryId: libA.id,
          name: '保留图3',
        );

        final now = DateTime.now().millisecondsSinceEpoch;
        await devA.db.putTask(
          TaskRecord(
            id: 'task_keep_shared_img',
            prompt: 'keeps shared image alive',
            params: const TaskParams(),
            createdAt: now,
            updatedAt: now,
            status: TaskStatus.done,
            outputImageIds: [assetDeleteShared.imageId],
          ),
        );

        // Device A syncs to cloud
        await devA.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfg);

        // Device B syncs from cloud -> receives all 3 assets
        await devB.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfg);
        await devB.container.read(referenceAssetsProvider.notifier).load();
        expect(devB.container.read(referenceAssetsProvider).assets.length, 3);

        // Device C independently created same-name library "望朔" with a different library UUID
        // and imported the exact same image bytes under a different asset UUID!
        final notifierC = devC.container.read(referenceAssetsProvider.notifier);
        final libC = await notifierC.createLibrary(name: '望朔');
        expect(libC.id, isNot(libA.id));
        await notifierC.addAssetFromBytes(
          bytes: _png(31),
          mimeType: 'image/png',
          libraryId: libC.id,
          name: 'C端独立导入的待删图1',
        );

        // Verify all 3 images exist in remote before cloud delete
        final remoteImgsBefore = await remote.listImageNames();
        expect(remoteImgsBefore, contains(assetDeleteOnly.imageId));
        expect(remoteImgsBefore, contains(assetDeleteShared.imageId));
        expect(remoteImgsBefore, contains(assetKeep.imageId));

        // Device A triggers Delete from Cloud for [assetDeleteOnly, assetDeleteShared]
        final deleteRes = await notifierA.deleteAssetsFromCloudAndLocal(
          assetIds: [assetDeleteOnly.id, assetDeleteShared.id],
          transportOverride: remote,
        );

        expect(deleteRes.deletedLocalAssets, 2);
        expect(deleteRes.deletedRemoteItems, 2);
        // Only assetDeleteOnly's remote image is deleted; assetDeleteShared's image is still used by task!
        expect(deleteRes.deletedRemoteImages, 1);

        // Check Device A local state: not in active assets, NOT in trash, local unreferenced image cleaned
        final stateA = devA.container.read(referenceAssetsProvider);
        expect(stateA.assets.map((a) => a.id).toList(), [assetKeep.id]);
        expect(stateA.trash, isEmpty);
        expect(await devA.imageStore.readBytes(assetDeleteOnly.imageId), isNull);
        expect(
          await devA.imageStore.readBytes(assetDeleteShared.imageId),
          isNotNull,
        );

        // Check cloud state
        final remoteImgsAfter = await remote.listImageNames();
        expect(remoteImgsAfter, isNot(contains(assetDeleteOnly.imageId)));
        expect(remoteImgsAfter, contains(assetDeleteShared.imageId));
        expect(remoteImgsAfter, contains(assetKeep.imageId));

        final remoteManifest = jsonDecode(
          utf8.decode(remote.objects['manifest.json']!),
        ) as Map<String, dynamic>;
        final remoteItems = (remoteManifest['assetItems'] as List)
            .cast<Map<String, dynamic>>();
        expect(remoteItems.map((e) => e['id']).toList(), [assetKeep.id]);

        // Device B syncs -> automatically removes BOTH deleted assets!
        await devB.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfg);
        await devB.container.read(referenceAssetsProvider.notifier).load();
        final stateB = devB.container.read(referenceAssetsProvider);
        expect(stateB.assets.map((a) => a.id).toList(), [assetKeep.id]);

        // Device C (different lib UUID + different asset UUID, same library name & image hash) syncs ->
        // its duplicate copy of assetDeleteOnly is ALSO removed by assetContentName tombstone!
        await devC.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfg);
        await devC.container.read(referenceAssetsProvider.notifier).load();
        final stateC = devC.container.read(referenceAssetsProvider);
        expect(
          stateC.assets.any((a) => a.imageId == assetDeleteOnly.imageId),
          isFalse,
        );
        expect(
          stateC.assets.any((a) => a.imageId == assetKeep.imageId),
          isTrue,
        );
      } finally {
        await devA.dispose();
        await devB.dispose();
        await devC.dispose();
      }
    });
  });

  group('ReferenceAssetsSheet narrow viewport UI smoke test', () {
    testWidgets(
      'renders Recycle Bin & batch management with Delete from Cloud on 360px screen without overflow',
      (tester) async {
        final env = await tester.runAsync(
          () => _DeviceEnv.create('aidraw_v179_ui_'),
        );
        expect(env, isNotNull);
        try {
          await tester.runAsync(() async {
            final notifier =
                env!.container.read(referenceAssetsProvider.notifier);
            final lib = await notifier.createLibrary(name: '望朔');
            await notifier.addAssetFromBytes(
              bytes: _png(41),
              mimeType: 'image/png',
              libraryId: lib.id,
              name: '正常图',
            );
            final toTrash = await notifier.addAssetFromBytes(
              bytes: _png(42),
              mimeType: 'image/png',
              libraryId: lib.id,
              name: '已删图',
            );
            await notifier.deleteAsset(toTrash.id, moveToTrash: true);
          });

          await tester.binding.setSurfaceSize(const Size(360, 780));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: env!.container,
              child: MaterialApp(
                home: Scaffold(
                  body: Builder(
                    builder: (ctx) => Center(
                      child: FilledButton(
                        onPressed: () => ReferenceAssetsSheet.show(ctx),
                        child: const Text('OpenAssets'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          Future<void> settle() async {
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
          }

          // Open sheet
          await tester.tap(find.text('OpenAssets'));
          await settle();
          expect(tester.takeException(), isNull);

          // Verify Recycle Bin button with badge count (1) is present
          expect(find.byTooltip('回收站 (1)'), findsOneWidget);

          // Open Recycle Bin view
          await tester.tap(find.byTooltip('回收站 (1)'));
          await settle();
          expect(find.text('回收站'), findsOneWidget);
          expect(find.text('全部恢复'), findsOneWidget);
          expect(tester.takeException(), isNull);

          // Select all in Recycle Bin -> verify 3 bottom buttons fit on 360px without overflow
          await tester.tap(find.text('全选'));
          await settle();
          expect(find.text('恢复 (1)'), findsOneWidget);
          expect(find.text('彻底删除'), findsOneWidget);
          expect(find.text('删云端'), findsOneWidget);
          expect(tester.takeException(), isNull);

          // Go back to library list -> open library "望朔" -> enter batch management mode
          await tester.tap(find.byTooltip('返回资料库列表'));
          await settle();
          await tester.tap(find.text('望朔'));
          await settle();
          expect(find.byTooltip('多选'), findsOneWidget);

          await tester.tap(find.byTooltip('多选'));
          await settle();
          expect(find.text('设为参考资产'), findsOneWidget);
          expect(find.text('移入回收站'), findsOneWidget);
          expect(find.text('从云端删除'), findsOneWidget);
          expect(tester.takeException(), isNull);

          // Select all in multi-select mode
          await tester.tap(find.text('全选'));
          await settle();
          expect(find.text('移入回收站 (1)'), findsOneWidget);
          expect(find.text('从云端删除 (1)'), findsOneWidget);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.runAsync(() => env!.dispose());
        }
      },
    );
  });
}
