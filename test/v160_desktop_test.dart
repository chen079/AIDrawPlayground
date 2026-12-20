import 'dart:io';

import 'package:ai_draw_playground/models/reference_asset.dart';
import 'package:ai_draw_playground/services/app_update_service.dart';
import 'package:ai_draw_playground/services/gallery_album_service.dart';
import 'package:ai_draw_playground/services/gallery_saver_service.dart';
import 'package:ai_draw_playground/state/reference_assets_controller.dart';
import 'package:ai_draw_playground/state/services_provider.dart';
import 'package:ai_draw_playground/storage/image_store.dart';
import 'package:ai_draw_playground/storage/local_database.dart';
import 'package:ai_draw_playground/ui/screens/home_screen.dart';
import 'package:ai_draw_playground/ui/screens/lightbox_screen.dart';
import 'package:ai_draw_playground/ui/screens/settings_screen.dart';
import 'package:ai_draw_playground/ui/widgets/masonry_gallery_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('v1.6.0 Windows 桌面端服务与适配测试', () {
    test('AppUpdateService 正确解析 Android APK 与 Windows 安装包/便携包', () {
      final info = AppUpdateService.parseReleaseJson(
        {
          'tag_name': 'v1.7.0',
          'body': '新增 Windows 与 Android 改进',
          'html_url': 'https://github.com/chen079/AIDrawPlayground/releases/tag/v1.7.0',
          'assets': [
            {
              'name': 'ai-draw-playground-v1.7.0-armeabi-v7a.apk',
              'browser_download_url': 'https://example.com/v7a.apk',
            },
            {
              'name': 'ai-draw-playground-v1.7.0-arm64-v8a.apk',
              'browser_download_url': 'https://example.com/arm64.apk',
            },
            {
              'name': 'ai-draw-playground-v1.7.0-windows-x64-portable.zip',
              'browser_download_url': 'https://example.com/win.zip',
            },
            {
              'name': 'ai-draw-playground-v1.7.0-windows-x64-setup.exe',
              'browser_download_url': 'https://example.com/win-setup.exe',
            },
          ],
        },
        current: '1.6.0',
      );

      expect(info, isNotNull);
      expect(info!.version, '1.7.0');
      expect(info.apkDownloadUrl, 'https://example.com/arm64.apk');
      expect(info.windowsInstallerUrl, 'https://example.com/win-setup.exe');
      expect(info.windowsZipUrl, 'https://example.com/win.zip');
      expect(info.preferredWindowsUrl, 'https://example.com/win-setup.exe');

      // 相同版本不提示更新
      expect(
        AppUpdateService.parseReleaseJson({'tag_name': 'v1.6.0'}, current: '1.6.0'),
        isNull,
      );
    });

    test('GallerySaverService 清理非法路径字符并支持桌面端保存到 Pictures/<album> 且避免重名覆盖', () async {
      expect(GallerySaverService.sanitizeAlbumName('角色:测试/A*B?'), '角色_测试_A_B_');
      expect(GallerySaverService.sanitizeAlbumName('  ... '), 'AIDrawPlayground');

      final tempRoot = Directory.systemTemp.createTempSync('aidraw_saver_test_');
      try {
        final srcFile = File(p.join(tempRoot.path, 'sample.png'));
        srcFile.writeAsBytesSync(const [137, 80, 78, 71, 13, 10, 26, 10]);

        final picturesDir = Directory(p.join(tempRoot.path, 'Pictures'));
        final saved1 = await GallerySaverService.saveImage(
          srcFile.path,
          album: '角色:测试',
          picturesDirOverride: picturesDir,
        );
        final saved2 = await GallerySaverService.saveImage(
          srcFile.path,
          album: '角色:测试',
          picturesDirOverride: picturesDir,
        );

        expect(File(saved1).existsSync(), isTrue);
        expect(File(saved2).existsSync(), isTrue);
        expect(saved1, isNot(saved2));
        expect(p.basename(p.dirname(saved1)), '角色_测试');
        expect(p.basename(saved2), 'sample_1.png');
      } finally {
        tempRoot.deleteSync(recursive: true);
      }
    });

    test('GalleryAlbumService.scanDirectoriesAsAlbums 支持多文件夹并行扫描、按目录分库并自动去重', () async {
      final root = Directory.systemTemp.createTempSync('aidraw_multi_dir_');
      try {
        final dirA = Directory(p.join(root.path, '角色A'))..createSync();
        final dirB = Directory(p.join(root.path, '画风B'))..createSync();
        final subC = Directory(p.join(root.path, '合集', '场景C'))
          ..createSync(recursive: true);

        File(p.join(dirA.path, 'a1.png')).writeAsBytesSync(const [1, 2, 3]);
        File(p.join(dirA.path, 'a2.jpg')).writeAsBytesSync(const [1, 2, 3]);
        File(p.join(dirA.path, 'notes.txt')).writeAsStringSync('ignore me');
        File(p.join(dirB.path, 'b1.webp')).writeAsBytesSync(const [1, 2, 3]);
        File(p.join(subC.path, 'c1.png')).writeAsBytesSync(const [1, 2, 3]);

        // 同时传入多个独立目录 + 重叠父目录，验证不重复统计且按目录名分 3 个库
        final albums = await GalleryAlbumService.scanDirectoriesAsAlbums([
          dirA.path,
          dirB.path,
          p.join(root.path, '合集'),
          dirA.path,
        ]);

        expect(albums.length, 3);
        final byName = {for (final a in albums) a.name: a};
        expect(byName['角色A']?.count, 2);
        expect(byName['画风B']?.count, 1);
        expect(byName['场景C']?.count, 1);
      } finally {
        root.deleteSync(recursive: true);
      }
    });

    test('桌面端直连文件夹：零复制引用原路径、自动增量同步新增/删除、生成图直写目标文件夹且绝不误删原文件', () async {
      SharedPreferences.setMockInitialValues({});
      final tempRoot = Directory.systemTemp.createTempSync('aidraw_linked_lib_');
      try {
        final storeDir = Directory(p.join(tempRoot.path, 'app_images'))..createSync();
        final userFolder = Directory(p.join(tempRoot.path, '角色_芙莉莲'))..createSync();

        const tinyPng = <int>[
          0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
          0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
          0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
          0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
          0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
          0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
        ];
        final img1 = File(p.join(userFolder.path, 'ref1.png'))..writeAsBytesSync(tinyPng);
        final img2 = File(p.join(userFolder.path, 'ref2.png'))..writeAsBytesSync(tinyPng);

        final db = LocalDatabase(customPath: p.join(tempRoot.path, 'test.db'));
        final store = ImageStore(customDir: storeDir);
        final container = ProviderContainer(
          overrides: [
            localDatabaseProvider.overrideWithValue(db),
            imageStoreProvider.overrideWithValue(store),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await db.close();
        });

        final albums = await GalleryAlbumService.scanDirectoriesAsAlbums([userFolder.path]);
        final summary = await container
            .read(referenceAssetsProvider.notifier)
            .linkLocalFolderAlbums(albums, defaultRole: ReferenceImageRole.subject);

        expect(summary.librariesAffected, 1);
        expect(summary.addedCount, 2);
        // 零复制：应用内 imagesDir 应为空
        expect(storeDir.listSync(), isEmpty);

        final lib = container.read(referenceAssetsProvider).libraries.first;
        expect(lib.isLinkedFolder, isTrue);
        expect(p.normalize(lib.linkedFolderPath!), p.normalize(userFolder.path));

        final assets = container.read(referenceAssetsProvider).assetsInLibrary(lib.id);
        expect(assets.length, 2);
        expect(ImageStore.isLinkedFileId(assets.first.imageId), isTrue);
        expect(store.getFilePathSync(assets.first.imageId), isNotNull);

        // 安全保护：ImageStore.deleteIfUnreferenced 绝不删除用户电脑上的直连原文件
        await store.deleteIfUnreferenced([assets.first.imageId], const {});
        expect(img1.existsSync(), isTrue);
        expect(img2.existsSync(), isTrue);

        // 模拟用户在电脑文件夹内新增一张图并删除 ref2.png -> 同步后自动更新
        File(p.join(userFolder.path, 'ref3.png')).writeAsBytesSync(tinyPng);
        img2.deleteSync();
        final syncRes = await container
            .read(referenceAssetsProvider.notifier)
            .syncLinkedLibrary(lib.id);
        expect(syncRes.added, 1);
        expect(syncRes.removed, 1);
        expect(syncRes.missingFolder, isFalse);
        expect(container.read(referenceAssetsProvider).assetsInLibrary(lib.id).length, 2);

        // 将 AI 生成结果保存到直连资料库 -> 直接写入用户本地文件夹且支持已存入状态识别
        final genId = await store.saveBytes(Uint8List.fromList(tinyPng), mimeType: 'image/png');
        final saveRes = await container
            .read(referenceAssetsProvider.notifier)
            .saveGeneratedOutputsToLibraries(
              libraryIds: [lib.id],
              outputImageIds: [genId],
              prompt: '芙莉莲施法',
            );
        expect(saveRes.savedCount, 1);
        expect(
          container.read(referenceAssetsProvider).hasAnyImageInLibraries([genId]),
          isTrue,
        );
        // 目标用户文件夹现在应包含 ref1.png, ref3.png 与新写入的 aidraw_*.png 共 3 个文件
        expect(userFolder.listSync().whereType<File>().length, 3);
      } finally {
        try {
          tempRoot.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('MasonryGalleryView 瀑布流列数随桌面宽度平滑扩展', () {
      expect(MasonryGalleryView.resolveColumnCount(390), 2);
      expect(MasonryGalleryView.resolveColumnCount(720), 3);
      expect(MasonryGalleryView.resolveColumnCount(1180), 4);
      expect(MasonryGalleryView.resolveColumnCount(1500), 5);
    });

    testWidgets('宽屏 PC (1440x900) 下首页与设置页正常渲染无溢出', (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: SettingsScreen()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);

      // 桌面端不应误入手机专属设置项
      if (GallerySaverService.isDesktop) {
        expect(find.text('绘图时启用 Android 前台服务保活'), findsNothing);
        expect(find.text('绘图时保持屏幕常亮'), findsNothing);
        expect(find.text('生成完成自动保存到图片文件夹'), findsOneWidget);
      }
    });

    testWidgets('LightboxScreen 支持桌面端方向键切图与 Esc 退出', (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('aidraw_lb_keys_');
      addTearDown(() {
        PaintingBinding.instance.imageCache.clear();
        try {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        } catch (_) {}
      });

      final store = ImageStore(customDir: tempDir);
      // 写入两张最小有效 1x1 PNG（在 runAsync 内执行真实磁盘 I/O，避免 FakeAsync 阻塞）
      const tinyPng = <int>[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
        0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
        0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
        0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
      ];
      late String id1;
      late String id2;
      await tester.runAsync(() async {
        id1 = await store.saveBytes(Uint8List.fromList(tinyPng), mimeType: 'image/png');
        id2 = await store.saveBytes(Uint8List.fromList([...tinyPng, 0]), mimeType: 'image/png');
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [imageStoreProvider.overrideWithValue(store)],
          child: MaterialApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: ElevatedButton(
                  onPressed: () => Navigator.of(ctx).push(
                    MaterialPageRoute(
                      builder: (_) => LightboxScreen(imageIds: [id1, id2]),
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump();
      expect(find.text('1 / 2'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('2 / 2'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Open'), findsOneWidget);
    });
  });
}
