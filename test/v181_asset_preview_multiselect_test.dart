import 'dart:io';
import 'dart:typed_data';

import 'package:ai_draw_playground/services/app_update_service.dart';
import 'package:ai_draw_playground/state/reference_assets_controller.dart';
import 'package:ai_draw_playground/state/services_provider.dart';
import 'package:ai_draw_playground/storage/image_store.dart';
import 'package:ai_draw_playground/storage/local_database.dart';
import 'package:ai_draw_playground/ui/screens/lightbox_screen.dart';
import 'package:ai_draw_playground/ui/screens/reference_assets_sheet.dart';
import 'package:ai_draw_playground/ui/widgets/app_update_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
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

  group('资产库图片预览与多选交互', () {
    test('setAssetsReferenceSelection 仅更新指定资产并推进 updatedAt', () async {
      final env = await _Env.create('aidraw_v181_ctrl_');
      try {
        final notifier = env.container.read(referenceAssetsProvider.notifier);
        final lib = await notifier.createLibrary(name: '测试库');
        final a1 = await notifier.addAssetFromBytes(
          bytes: _png(1),
          mimeType: 'image/png',
          libraryId: lib.id,
          name: '图1',
        );
        final a2 = await notifier.addAssetFromBytes(
          bytes: _png(2),
          mimeType: 'image/png',
          libraryId: lib.id,
          name: '图2',
        );
        await notifier.setAssetsReferenceSelection(
          [a1.id, a2.id],
          selected: false,
        );
        var st = env.container.read(referenceAssetsProvider);
        expect(st.assetById(a1.id)!.selectedAsReference, isFalse);
        expect(st.assetById(a2.id)!.selectedAsReference, isFalse);
        final before = st.assetById(a1.id)!.updatedAt;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await notifier.setAssetsReferenceSelection([a1.id], selected: true);
        st = env.container.read(referenceAssetsProvider);
        expect(st.assetById(a1.id)!.selectedAsReference, isTrue);
        expect(st.assetById(a2.id)!.selectedAsReference, isFalse);
        expect(st.assetById(a1.id)!.updatedAt, greaterThan(before));
        // empty input is a no-op
        await notifier.setAssetsReferenceSelection(const [], selected: true);
        expect(st.assetById(a2.id)!.selectedAsReference, isFalse);
      } finally {
        await env.dispose();
      }
    });

    testWidgets('点击图片进入放大预览；开启多选后才勾选并显示底部按钮', (tester) async {
      final env = await tester.runAsync(() => _Env.create('aidraw_v181_ui_'));
      expect(env, isNotNull);
      final assetIds = <String>[];
      try {
        await tester.runAsync(() async {
          final notifier =
              env!.container.read(referenceAssetsProvider.notifier);
          final lib = await notifier.createLibrary(name: '相册测试');
          await notifier.setAssetsReferenceSelection(const [], selected: false);
          final a1 = await notifier.addAssetFromBytes(
            bytes: _png(11),
            mimeType: 'image/png',
            libraryId: lib.id,
            name: '图片A',
            selectedAsReference: false,
          );
          final a2 = await notifier.addAssetFromBytes(
            bytes: _png(12),
            mimeType: 'image/png',
            libraryId: lib.id,
            name: '图片B',
            selectedAsReference: false,
          );
          assetIds.addAll([a1.id, a2.id]);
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
            await tester.pump(const Duration(milliseconds: 120));
          }
        }

        await tester.tap(find.text('OpenAssets'));
        await settle();
        await tester.tap(find.text('相册测试'));
        await settle();

        // Normal mode: bottom shows reference CTA, no selection batch buttons.
        expect(find.byTooltip('多选'), findsOneWidget);
        expect(find.text('设为参考资产'), findsNothing);
        expect(find.text('移入回收站'), findsNothing);

        // Tap image -> opens full-screen lightbox preview instead of selecting.
        final tile0 = find.byKey(ValueKey('library-asset-${assetIds[0]}'));
        expect(tile0, findsOneWidget);
        await tester.tap(tile0);
        await settle();
        expect(find.byType(LightboxScreen), findsOneWidget);
        expect(
          env.container.read(referenceAssetsProvider).assetsInLibrary(
                env.container.read(referenceAssetsProvider).libraries.first.id,
              ).where((a) => a.selectedAsReference),
          isEmpty,
        );

        // Back to library detail.
        Navigator.of(tester.element(find.byType(LightboxScreen))).pop();
        await settle();
        expect(find.byType(LightboxScreen), findsNothing);

        // Enter multi-select mode -> batch buttons appear at bottom.
        await tester.tap(find.byTooltip('多选'));
        await settle();
        expect(find.text('设为参考资产'), findsOneWidget);
        expect(find.text('移入回收站'), findsOneWidget);
        expect(find.text('从云端删除'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Tap an image in multi-select mode toggles selection, not preview.
        await tester.tap(tile0);
        await settle();
        expect(find.byType(LightboxScreen), findsNothing);
        expect(find.text('已选 1 / 2 张'), findsOneWidget);
        expect(find.text('设为参考资产 (1)'), findsOneWidget);
        expect(find.text('移入回收站 (1)'), findsOneWidget);
        expect(find.text('从云端删除 (1)'), findsOneWidget);

        // Select all then apply reference in batch.
        await tester.tap(find.text('全选'));
        await settle();
        expect(find.text('设为参考资产 (2)'), findsOneWidget);
        await tester.tap(find.text('设为参考资产 (2)'));
        await settle();
        // Wait until the async persistence writes finish (toast shows after await).
        for (var i = 0; i < 150; i++) {
          if (find
              .textContaining('已设为参考资产')
              .evaluate()
              .isNotEmpty) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        expect(find.textContaining('已设为参考资产'), findsOneWidget);
        final lib = env.container.read(referenceAssetsProvider).libraries.first;
        final items =
            env.container.read(referenceAssetsProvider).assetsInLibrary(lib.id);
        expect(items.every((a) => a.selectedAsReference), isTrue);
        // All pinned -> action flips to cancel reference.
        expect(find.text('取消参考 (2)'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Exit multi-select -> bottom buttons disappear again.
        await tester.tap(find.byTooltip('完成多选'));
        await settle();
        expect(find.text('移入回收站'), findsNothing);
        expect(find.byTooltip('多选'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Let the success toast auto-dismiss timer expire before teardown.
        await tester.pump(const Duration(seconds: 3));
      } finally {
        await tester.runAsync(() => env!.dispose());
      }
    });
  });

  group('更新弹窗 Markdown 支持', () {
    testWidgets('renders release notes as Markdown on a 360px screen', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const notes = '## 新功能\n\n- **多选模式**：点击右上角多选按钮\n- 修复 `Markdown` 渲染\n\n> 更新说明来自 GitHub Releases';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: FilledButton(
                  onPressed: () => showAppUpdateDialog(
                    ctx,
                    release: const AppReleaseInfo(
                      version: '1.9.0',
                      tagName: 'v1.9.0',
                      releaseNotes: notes,
                      htmlUrl: 'https://github.com/chen079/AIDrawPlayground/releases',
                    ),
                  ),
                  child: const Text('ShowUpdate'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('ShowUpdate'));
      await tester.pumpAndSettle();

      expect(find.text('发现新版本 v1.9.0'), findsOneWidget);
      expect(find.byType(MarkdownBody), findsOneWidget);
      final body = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
      expect(body.data, notes);
      // Markdown syntax is parsed rather than rendered as raw text.
      expect(
        find.textContaining('## 新功能', findRichText: true),
        findsNothing,
      );
      // Heading text is rendered.
      expect(
        find.textContaining('新功能', findRichText: true),
        findsWidgets,
      );
      expect(find.text('稍后'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('falls back to plain hint when release notes are empty', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: FilledButton(
                  onPressed: () => showAppUpdateDialog(
                    ctx,
                    release: const AppReleaseInfo(
                      version: '1.9.0',
                      tagName: 'v1.9.0',
                      releaseNotes: '   ',
                      htmlUrl: 'https://github.com/chen079/AIDrawPlayground/releases',
                    ),
                    dismissLabel: '关闭',
                  ),
                  child: const Text('ShowUpdate'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('ShowUpdate'));
      await tester.pumpAndSettle();
      expect(find.byType(MarkdownBody), findsNothing);
      expect(find.textContaining('GitHub Releases 已发布新版本'), findsOneWidget);
      expect(find.text('关闭'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
