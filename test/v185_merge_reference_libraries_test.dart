import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_draw_playground/models/reference_asset.dart';
import 'package:ai_draw_playground/services/cloud_sync_service.dart';
import 'package:ai_draw_playground/services/gallery_album_service.dart';
import 'package:ai_draw_playground/services/share_intent_service.dart';
import 'package:ai_draw_playground/state/reference_assets_controller.dart';
import 'package:ai_draw_playground/state/services_provider.dart';
import 'package:ai_draw_playground/storage/image_store.dart';
import 'package:ai_draw_playground/storage/local_database.dart';
import 'package:ai_draw_playground/ui/screens/reference_assets_sheet.dart';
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

class _Env {
  final Directory rootDir;
  final LocalDatabase db;
  final ImageStore imageStore;
  final ProviderContainer container;

  _Env._({
    required this.rootDir,
    required this.db,
    required this.imageStore,
    required this.container,
  });

  static Future<_Env> create(String prefix) async {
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
    return _Env._(
      rootDir: dir,
      db: db,
      imageStore: store,
      container: container,
    );
  }

  Future<Map<String, int>> readTombstones() async {
    final raw = await db.getKv('cloud_sync_tombstones_v1');
    if (raw == null || raw.isEmpty) return {};
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    return decoded.map((k, v) => MapEntry(k, (v as num).toInt()));
  }

  Future<void> dispose() async {
    container.dispose();
    await db.close();
    try {
      if (await rootDir.exists()) {
        await rootDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('合并参考库（去重）控制器逻辑', () {
    test('去重合并两个参考库、合并重复项元数据、重写套组并支持跨端云同步', () async {
      final env = await _Env.create('aidraw_merge_basic_');
      try {
        final notifier = env.container.read(referenceAssetsProvider.notifier);
        final targetLib = await notifier.createLibrary(
          name: '主角库',
          defaultRole: ReferenceImageRole.subject,
        );
        final sourceLib = await notifier.createLibrary(
          name: '主角补充库',
          defaultRole: ReferenceImageRole.subject,
        );

        // 目标库有 图1（未勾选参考、无备注、通用角色）和 图2
        final t1 = await notifier.addAssetFromBytes(
          bytes: _png(1),
          mimeType: 'image/png',
          libraryId: targetLib.id,
          name: '默认名1',
          hasCustomName: false,
          role: ReferenceImageRole.general,
          selectedAsReference: false,
        );
        final t2 = await notifier.addAssetFromBytes(
          bytes: _png(2),
          mimeType: 'image/png',
          libraryId: targetLib.id,
          name: '图2',
          role: ReferenceImageRole.subject,
          selectedAsReference: true,
        );

        // 来源库有 图1（重复！但勾选了参考、有备注与自定义名）、图3（新增）和 图3重复（源库内部重复）
        final s1Dup = await notifier.addAssetFromBytes(
          bytes: _png(1),
          mimeType: 'image/png',
          libraryId: sourceLib.id,
          name: '正面精选',
          hasCustomName: true,
          role: ReferenceImageRole.subject,
          note: '保留蓝发特征',
          selectedAsReference: true,
        );
        final s3Unique = await notifier.addAssetFromBytes(
          bytes: _png(3),
          mimeType: 'image/png',
          libraryId: sourceLib.id,
          name: '侧面立绘',
          role: ReferenceImageRole.subject,
          selectedAsReference: false,
        );
        final s3InternalDup = await notifier.addAssetFromBytes(
          bytes: _png(3),
          mimeType: 'image/png',
          libraryId: sourceLib.id,
          name: '侧面立绘副本',
          note: '侧面视角',
          selectedAsReference: true,
        );

        // 跨库套组同时引用了 t1、s1Dup（合并后应去重为 t1）和 s3Unique
        await notifier.upsertPack(
          ReferenceAssetPack(
            id: 'pack_1',
            name: '测试套组',
            assetIds: [t1.id, s1Dup.id, s3Unique.id, s3InternalDup.id],
            createdAt: 1000,
          ),
        );

        // 合并前快照（模拟另一台尚未同步的设备）
        final deviceBState = env.container.read(referenceAssetsProvider);
        final deviceBLibs = [...deviceBState.libraries];
        final deviceBAssets = [...deviceBState.assets];
        final deviceBPacks = [...deviceBState.packs];

        // 1. 预计算去重预览
        final preview = await notifier.previewMergeLibraries(
          sourceLibraryId: sourceLib.id,
          targetLibraryId: targetLib.id,
        );
        expect(preview.sourceAssetCount, 3);
        expect(preview.targetAssetCount, 2);
        expect(preview.uniqueToAddCount, 1);
        expect(preview.duplicateCount, 2);
        expect(preview.mergedTotalCount, 3);

        // 2. 执行去重合并（默认删除来源库）
        final summary = await notifier.mergeLibraries(
          sourceLibraryId: sourceLib.id,
          targetLibraryId: targetLib.id,
          deleteSourceLibrary: true,
        );
        expect(summary.addedCount, 1);
        expect(summary.duplicateCount, 2);
        expect(summary.totalTargetCount, 3);
        expect(summary.sourceDeleted, isTrue);

        final after = env.container.read(referenceAssetsProvider);
        expect(after.libraries.map((l) => l.id), [targetLib.id]);
        final mergedAssets = after.assetsInLibrary(targetLib.id);
        expect(mergedAssets.length, 3);

        // 重复项 t1 保留目标库 ID，同时吸收了 s1Dup 的参考勾选、自定义名、角色与备注
        final mergedT1 = after.assetById(t1.id)!;
        expect(mergedT1.selectedAsReference, isTrue);
        expect(mergedT1.name, '正面精选');
        expect(mergedT1.hasCustomName, isTrue);
        expect(mergedT1.role, ReferenceImageRole.subject);
        expect(mergedT1.note, '保留蓝发特征');

        // 原有 t2 保持不变
        expect(after.assetById(t2.id), isNotNull);

        // 唯一新增项 s3Unique 移入目标库，并吸收源库内部重复项的参考勾选与备注
        final movedS3 = mergedAssets.firstWhere((a) => a.id == s3Unique.id || a.id == s3InternalDup.id);
        expect(movedS3.libraryId, targetLib.id);
        expect(movedS3.selectedAsReference, isTrue);
        expect(movedS3.note, '侧面视角');

        // 跨库套组引用已重映射且去重
        final updatedPack = after.packs.firstWhere((p) => p.id == 'pack_1');
        expect(updatedPack.assetIds, [t1.id, movedS3.id]);

        // 3. 验证墓碑与跨设备云同步一致性
        final tombstones = await env.readTombstones();
        expect(tombstones.containsKey('assetLib:${sourceLib.id}'), isTrue);
        expect(tombstones.containsKey('assetLibName:主角补充库'), isTrue);
        expect(tombstones.containsKey('assetItem:${s1Dup.id}'), isTrue);

        final syncedOnB = CloudSyncService.mergeAssetLibraryBundle(
          localLibs: deviceBLibs,
          localAssets: deviceBAssets,
          localPacks: deviceBPacks,
          remoteLibs: after.libraries,
          remoteAssets: after.assets,
          remotePacks: after.packs,
          tombstones: tombstones,
        );
        expect(syncedOnB.libraries.map((l) => l.id), [targetLib.id]);
        expect(syncedOnB.localAssets.length, 3);
        expect(
          syncedOnB.localAssets.every((a) => a.libraryId == targetLib.id),
          isTrue,
        );
      } finally {
        await env.dispose();
      }
    });

    test('保留来源库模式（deleteSourceLibrary: false）不删源库且生成全新资产 ID', () async {
      final env = await _Env.create('aidraw_merge_keep_src_');
      try {
        final notifier = env.container.read(referenceAssetsProvider.notifier);
        final libA = await notifier.createLibrary(name: '库A');
        final libB = await notifier.createLibrary(name: '库B');

        await notifier.addAssetFromBytes(
          bytes: _png(10),
          mimeType: 'image/png',
          libraryId: libA.id,
          name: '共有图',
        );
        final bDup = await notifier.addAssetFromBytes(
          bytes: _png(10),
          mimeType: 'image/png',
          libraryId: libB.id,
          name: '共有图B',
        );
        final bUnique = await notifier.addAssetFromBytes(
          bytes: _png(11),
          mimeType: 'image/png',
          libraryId: libB.id,
          name: '独有图B',
        );

        final summary = await notifier.mergeLibraries(
          sourceLibraryId: libB.id,
          targetLibraryId: libA.id,
          deleteSourceLibrary: false,
        );
        expect(summary.addedCount, 1);
        expect(summary.duplicateCount, 1);
        expect(summary.sourceDeleted, isFalse);

        final st = env.container.read(referenceAssetsProvider);
        expect(st.libraries.length, 2);
        expect(st.assetsInLibrary(libA.id).length, 2);
        expect(st.assetsInLibrary(libB.id).length, 2);
        // 所有资产 ID 唯一，无冲突
        expect(st.assets.map((a) => a.id).toSet().length, st.assets.length);
        expect(st.assetById(bDup.id)!.libraryId, libB.id);
        expect(st.assetById(bUnique.id)!.libraryId, libB.id);
        expect(await env.readTombstones(), isEmpty);
      } finally {
        await env.dispose();
      }
    });

    test('同名参考库合并时不写入 assetLibName 墓碑，避免云同步误删目标库', () async {
      final env = await _Env.create('aidraw_merge_samename_');
      try {
        final notifier = env.container.read(referenceAssetsProvider.notifier);
        final lib1 = await notifier.createLibrary(name: '重复名称库');
        final lib2 = await notifier.createLibrary(name: '重复名称库');

        await notifier.addAssetFromBytes(
          bytes: _png(21),
          mimeType: 'image/png',
          libraryId: lib1.id,
          name: '图21',
        );
        await notifier.addAssetFromBytes(
          bytes: _png(22),
          mimeType: 'image/png',
          libraryId: lib2.id,
          name: '图22',
        );

        await notifier.mergeLibraries(
          sourceLibraryId: lib2.id,
          targetLibraryId: lib1.id,
          deleteSourceLibrary: true,
        );

        final tombstones = await env.readTombstones();
        expect(tombstones.containsKey('assetLib:${lib2.id}'), isTrue);
        expect(tombstones.containsKey('assetLibName:重复名称库'), isFalse);

        final st = env.container.read(referenceAssetsProvider);
        final synced = CloudSyncService.mergeAssetLibraryBundle(
          localLibs: st.libraries,
          localAssets: st.assets,
          localPacks: st.packs,
          remoteLibs: st.libraries,
          remoteAssets: st.assets,
          remotePacks: st.packs,
          tombstones: tombstones,
        );
        expect(synced.libraries.length, 1);
        expect(synced.libraries.first.id, lib1.id);
        expect(synced.localAssets.length, 2);
      } finally {
        await env.dispose();
      }
    });

    test('桌面直连文件夹库与普通库双向去重合并（按真实文件 SHA-256 比对并写回目标文件夹）', () async {
      final env = await _Env.create('aidraw_merge_linked_');
      try {
        final notifier = env.container.read(referenceAssetsProvider.notifier);
        final folderA = Directory(p.join(env.rootDir.path, 'folder_a'))
          ..createSync();
        final folderB = Directory(p.join(env.rootDir.path, 'folder_b'))
          ..createSync();

        final fA1 = File(p.join(folderA.path, 'shared.png'))
          ..writeAsBytesSync(_png(31));
        final fA2 = File(p.join(folderA.path, 'only_a.png'))
          ..writeAsBytesSync(_png(32));
        final fB1 = File(p.join(folderB.path, 'renamed_shared.png'))
          ..writeAsBytesSync(_png(31)); // 与 folderA/shared.png 字节完全一致但文件名不同
        final fB2 = File(p.join(folderB.path, 'only_b.png'))
          ..writeAsBytesSync(_png(33));

        await notifier.linkLocalFolderAlbums([
          LocalFolderAlbum(
            name: '本地A',
            dirPath: folderA.path,
            coverPath: fA1.path,
            items: [
              SharedImageItem(path: fA1.path, displayName: 'shared.png'),
              SharedImageItem(path: fA2.path, displayName: 'only_a.png'),
            ],
          ),
          LocalFolderAlbum(
            name: '本地B',
            dirPath: folderB.path,
            coverPath: fB1.path,
            items: [
              SharedImageItem(
                path: fB1.path,
                displayName: 'renamed_shared.png',
              ),
              SharedImageItem(path: fB2.path, displayName: 'only_b.png'),
            ],
          ),
        ]);

        var st = env.container.read(referenceAssetsProvider);
        final libA = st.libraryByName('本地A')!;
        final libB = st.libraryByName('本地B')!;

        // 合并 本地B -> 本地A（两个直连文件夹）
        final summary1 = await notifier.mergeLibraries(
          sourceLibraryId: libB.id,
          targetLibraryId: libA.id,
          deleteSourceLibrary: true,
        );
        expect(summary1.addedCount, 1);
        expect(summary1.duplicateCount, 1);
        expect(summary1.totalTargetCount, 3);

        // 新增图片已写入 folderA，刷新直连目录不应丢失
        final syncRes = await notifier.syncLinkedLibrary(libA.id);
        expect(syncRes.added, 0);
        expect(syncRes.removed, 0);
        expect(
          env.container.read(referenceAssetsProvider).assetsInLibrary(libA.id).length,
          3,
        );

        // 再合并直连库 本地A -> 普通库
        final normalLib = await notifier.createLibrary(name: '普通库');
        await notifier.addAssetFromBytes(
          bytes: _png(32), // 与 only_a.png 相同内容
          mimeType: 'image/png',
          libraryId: normalLib.id,
          name: '已存在图',
        );

        final summary2 = await notifier.mergeLibraries(
          sourceLibraryId: libA.id,
          targetLibraryId: normalLib.id,
          deleteSourceLibrary: true,
        );
        expect(summary2.addedCount, 2);
        expect(summary2.duplicateCount, 1);
        expect(summary2.totalTargetCount, 3);

        // 合并到普通库后不再依赖 local: 路径，全部落盘至 ImageStore
        st = env.container.read(referenceAssetsProvider);
        final normalAssets = st.assetsInLibrary(normalLib.id);
        expect(normalAssets.length, 3);
        expect(
          normalAssets.every((a) => !ImageStore.isLinkedFileId(a.imageId)),
          isTrue,
        );
      } finally {
        await env.dispose();
      }
    });
  });

  group('合并参考库 UI 交互', () {
    testWidgets('列表入口与设置入口均可打开合并弹窗、实时预览、互换方向并完成合并', (tester) async {
      final env = await tester.runAsync(() => _Env.create('aidraw_merge_ui_'));
      expect(env, isNotNull);
      try {
        await tester.runAsync(() async {
          final notifier =
              env!.container.read(referenceAssetsProvider.notifier);
          final lib1 = await notifier.createLibrary(name: '角色甲');
          await notifier.addAssetFromBytes(
            bytes: _png(41),
            mimeType: 'image/png',
            libraryId: lib1.id,
            name: '共有图',
          );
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
          for (var i = 0; i < 8; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
        }

        await tester.tap(find.text('OpenAssets'));
        await settle();

        // 仅 1 个参考库时不显示「合并库」按钮
        expect(find.byKey(const ValueKey('merge-libraries-btn')), findsNothing);

        // 新增第 2 个参考库（包含 1 张重复图 + 1 张新图）
        await tester.runAsync(() async {
          final notifier =
              env.container.read(referenceAssetsProvider.notifier);
          final lib2 = await notifier.createLibrary(name: '角色乙');
          await notifier.addAssetFromBytes(
            bytes: _png(41),
            mimeType: 'image/png',
            libraryId: lib2.id,
            name: '重复图',
          );
          await notifier.addAssetFromBytes(
            bytes: _png(42),
            mimeType: 'image/png',
            libraryId: lib2.id,
            name: '独有图',
          );
        });
        await settle();

        // 至少 2 个库时显示「合并库」按钮且无布局溢出
        final mergeBtn = find.byKey(const ValueKey('merge-libraries-btn'));
        expect(mergeBtn, findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(mergeBtn);
        await settle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await settle();

        // 仅 2 个库时自动填入来源与目标并展示去重预览
        expect(find.text('合并参考库'), findsOneWidget);
        expect(find.text('预计新增'), findsOneWidget);
        expect(find.text('自动去重'), findsOneWidget);
        expect(find.text('合并后共'), findsOneWidget);
        expect(find.text('1 张'), findsWidgets);
        expect(find.text('2 张'), findsOneWidget);

        // 点击互换方向，预览实时更新（角色乙(2张) -> 角色甲(1张) => 新增 +1 张、去重 1 张、共 2 张）
        await tester.tap(find.byKey(const ValueKey('merge-swap-btn')));
        await settle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await settle();
        expect(find.text('+1 张'), findsOneWidget);

        // 点击开始合并
        await tester.tap(find.byKey(const ValueKey('merge-confirm-btn')));
        await settle();
        for (var i = 0; i < 150; i++) {
          if (find
              .textContaining('已将「角色乙」合并到「角色甲」')
              .evaluate()
              .isNotEmpty) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        expect(find.textContaining('已将「角色乙」合并到「角色甲」'), findsOneWidget);

        final finalState = env.container.read(referenceAssetsProvider);
        expect(finalState.libraries.length, 1);
        expect(finalState.libraries.first.name, '角色甲');
        expect(
          finalState.assetsInLibrary(finalState.libraries.first.id).length,
          2,
        );

        // 再新增一个参考库，验证从「资料库设置」弹窗进入「合并到其他参考库（去重）」入口
        await tester.runAsync(() async {
          final notifier =
              env.container.read(referenceAssetsProvider.notifier);
          final lib3 = await notifier.createLibrary(name: '角色丙');
          await notifier.addAssetFromBytes(
            bytes: _png(43),
            mimeType: 'image/png',
            libraryId: lib3.id,
            name: '新图丙',
          );
        });
        await settle();

        // 打开「角色丙」卡片上的库设置按钮
        await tester.tap(find.byTooltip('库设置').first);
        await settle();
        expect(find.text('合并到其他参考库（去重）'), findsOneWidget);
        await tester.tap(find.text('合并到其他参考库（去重）'));
        await settle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await settle();

        expect(find.text('合并参考库'), findsOneWidget);
        expect(find.text('+1 张'), findsOneWidget);

        // 关闭弹窗并排空 Toast 计时器
        await tester.tap(find.text('取消'));
        await tester.pump(const Duration(seconds: 4));
        await settle();
        expect(tester.takeException(), isNull);
      } finally {
        await tester.runAsync(() => env!.dispose());
      }
    });
  });
}
