import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'package:ai_draw_playground/domain/tag_autocomplete_engine.dart';
import 'package:ai_draw_playground/models/reference_asset.dart';
import 'package:ai_draw_playground/models/task_models.dart';
import 'package:ai_draw_playground/services/share_intent_service.dart';
import 'package:ai_draw_playground/state/reference_assets_controller.dart';
import 'package:ai_draw_playground/state/services_provider.dart';
import 'package:ai_draw_playground/state/tasks_controller.dart';
import 'package:ai_draw_playground/storage/image_store.dart';
import 'package:ai_draw_playground/storage/local_database.dart';
import 'package:ai_draw_playground/ui/screens/outpaint_editor_screen.dart';
import 'package:ai_draw_playground/ui/screens/sketch_board_screen.dart';
import 'package:ai_draw_playground/ui/widgets/before_after_compare_view.dart';
import 'package:ai_draw_playground/ui/widgets/masonry_gallery_view.dart';
import 'package:ai_draw_playground/ui/widgets/task_card.dart';

Uint8List _makeSolidPng(int w, int h, int r, int g, int b) {
  final image = img.Image(width: w, height: h);
  img.fill(image, color: img.ColorRgb8(r, g, b));
  return Uint8List.fromList(img.encodePng(image));
}

void main() {
  group('TagAutocompleteEngine (a1111-sd-webui-tagcomplete)', () {
    late TagAutocompleteEngine engine;

    setUp(() {
      final tags = TagAutocompleteEngine.parseTagsCsv('''
1girl,0,6008644,"1girls,sole_female"
long_hair,0,4350743,"/lh,longhair"
blue_eyes,0,1762765,"blueeyes,light_blue_eyes"
hat_(object),0,120000,"headwear"
''');
      final extras = TagAutocompleteEngine.parseTagsCsv(
        'masterpiece,5,Quality tag,,\nbest_quality,5,Quality tag,,',
        isExtra: true,
      );
      final chants = TagAutocompleteEngine.parseChantsJson('''
[
  {"name": "Basic-HighQuality", "terms": "Best,Quality", "content": "(masterpiece, best quality)", "color": 1}
]
''');
      final translations = TagAutocompleteEngine.parseTranslationsCsv('''
1girl,单个女孩
long_hair,长发
blue_eyes,蓝瞳
''');
      engine = TagAutocompleteEngine(
        tags: tags,
        extras: extras,
        chants: chants,
        translations: translations,
      );
    });

    test('extractQueryAtCursor ignores @图 mentions and extracts active tag', () {
      expect(
        TagAutocompleteEngine.extractQueryAtCursor('modify @图1', 'modify @图1'.length),
        isNull,
      );
      final q = TagAutocompleteEngine.extractQueryAtCursor('1girl, lon', '1girl, lon'.length);
      expect(q, isNotNull);
      expect(q!.query, 'lon');
      expect(q.start, 7);

      final chantQ = TagAutocompleteEngine.extractQueryAtCursor('<c:high', '<c:high'.length);
      expect(chantQ, isNotNull);
      expect(chantQ!.isChantTrigger, isTrue);
      expect(chantQ.query, 'high');
    });

    test('searches by prefix, alias, Chinese translation, wildcard and usage frequency', () {
      const opts = TagAutocompleteOptions();

      // Alias match: longhair -> long_hair
      final aliasQ = TagAutocompleteEngine.extractQueryAtCursor('longhair', 8)!;
      final aliasRes = engine.search(aliasQ, fullPrompt: 'longhair', options: opts);
      expect(aliasRes.first.entry.name, 'long_hair');
      expect(aliasRes.first.matchedAlias, 'longhair');

      // Chinese translation search
      final zhQ = TagAutocompleteEngine.extractQueryAtCursor('蓝瞳', 2)!;
      final zhRes = engine.search(zhQ, fullPrompt: '蓝瞳', options: opts);
      expect(zhRes.first.entry.name, 'blue_eyes');
      expect(zhRes.first.translation, '蓝瞳');

      // Wildcard *eyes search
      final wcQ = TagAutocompleteEngine.extractQueryAtCursor('*eyes', 5)!;
      final wcRes = engine.search(wcQ, fullPrompt: '*eyes', options: opts);
      expect(wcRes.any((s) => s.entry.name == 'blue_eyes'), isTrue);

      // Chant search
      final chantQ = TagAutocompleteEngine.extractQueryAtCursor('<c:high', 7)!;
      final chantRes = engine.search(chantQ, fullPrompt: '<c:high', options: opts);
      expect(chantRes.single.entry.name, 'Basic-HighQuality');

      // Already used detection & frequency boost
      final dupQ = TagAutocompleteEngine.extractQueryAtCursor('1girl, 1g', 9)!;
      final dupRes = engine.search(
        dupQ,
        fullPrompt: '1girl, 1g',
        options: opts,
        usageCounts: {'1girl': 5},
      );
      expect(dupRes.first.alreadyInPrompt, isTrue);
      expect(dupRes.first.isFrequent, isTrue);
    });

    test('applySuggestion respects replaceUnderscores, appendComma and escapeParentheses', () {
      final q = TagAutocompleteEngine.extractQueryAtCursor('1girl, hat', 10)!;
      final s = engine.search(q, fullPrompt: '1girl, hat', options: const TagAutocompleteOptions()).first;
      final applied = TagAutocompleteEngine.applySuggestion(
        text: '1girl, hat',
        query: q,
        suggestion: s,
        options: const TagAutocompleteOptions(
          replaceUnderscores: true,
          appendComma: true,
          escapeParentheses: true,
        ),
      );
      expect(applied.text, r'1girl, hat \(object\), ');
      expect(applied.cursor, applied.text.length);
    });
  });

  group('ReferenceImageRole & Asset Libraries (Album split, reference subset, auto-save)', () {
    late Directory tempDir;
    late LocalDatabase db;
    late ImageStore store;
    late ProviderContainer container;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('aidraw_v150_test_');
      db = LocalDatabase(customPath: p.join(tempDir.path, 'test.db'));
      store = ImageStore(customDir: Directory(p.join(tempDir.path, 'images')));
      container = ProviderContainer(
        overrides: [
          localDatabaseProvider.overrideWithValue(db),
          imageStoreProvider.overrideWithValue(store),
        ],
      );
      await container.read(referenceAssetsProvider.notifier).load();
    });

    tearDown(() async {
      container.dispose();
      await db.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('formatRolesForPrompt builds clean directives only for non-general roles', () {
      expect(
        ReferenceImageRole.formatRolesForPrompt([
          (role: ReferenceImageRole.general, note: null),
        ]),
        isEmpty,
      );
      final text = ReferenceImageRole.formatRolesForPrompt([
        (role: ReferenceImageRole.subject, note: '蓝发少女'),
        (role: ReferenceImageRole.style, note: null),
      ]);
      expect(text, contains('[image 1] (Subject)'));
      expect(text, contains('蓝发少女'));
      expect(text, contains('[image 2] (Style)'));
    });

    test('importGroupedByAlbum splits multiple albums into separate libraries and deduplicates', () async {
      final f1 = File(p.join(tempDir.path, 'rem_1.png'))
        ..writeAsBytesSync(_makeSolidPng(32, 32, 10, 20, 220));
      final f2 = File(p.join(tempDir.path, 'rem_2.png'))
        ..writeAsBytesSync(_makeSolidPng(32, 32, 30, 40, 200));
      final f3 = File(p.join(tempDir.path, 'style_1.png'))
        ..writeAsBytesSync(_makeSolidPng(32, 32, 220, 100, 10));

      final notifier = container.read(referenceAssetsProvider.notifier);
      final summary = await notifier.importGroupedByAlbum([
        SharedImageItem(path: f1.path, albumName: '蕾姆', displayName: 'rem_1.png'),
        SharedImageItem(path: f2.path, albumName: '蕾姆', displayName: 'rem_2.png'),
        SharedImageItem(path: f3.path, albumName: '水彩画风', displayName: 'style_1.png'),
      ]);

      expect(summary.librariesAffected, 2);
      expect(summary.addedCount, 3);
      expect(summary.skippedDuplicates, 0);

      final st = container.read(referenceAssetsProvider);
      expect(st.libraries.length, 2);
      final remLib = st.libraryByName('蕾姆')!;
      final styleLib = st.libraryByName('水彩画风')!;
      expect(st.assetsInLibrary(remLib.id).length, 2);
      expect(st.assetsInLibrary(styleLib.id).length, 1);

      // 默认仅自动勾选每库第 1 张作为参考图
      expect(st.selectedReferencesInLibrary(remLib.id).length, 1);

      // 再次导入相同图片应去重跳过
      final dupSummary = await notifier.importGroupedByAlbum([
        SharedImageItem(path: f1.path, albumName: '蕾姆', displayName: 'rem_1.png'),
      ]);
      expect(dupSummary.addedCount, 0);
      expect(dupSummary.skippedDuplicates, 1);
    });

    test('mounting a library attaches ONLY selectedAsReference subset & supports multi-library auto-save choice', () async {
      final notifier = container.read(referenceAssetsProvider.notifier);
      final charLib = await notifier.createLibrary(
        name: '角色A',
        defaultRole: ReferenceImageRole.subject,
        autoSaveGenerated: true,
      );
      final styleLib = await notifier.createLibrary(
        name: '胶片风',
        defaultRole: ReferenceImageRole.style,
        autoSaveGenerated: true,
      );

      // 角色A 库放 3 张图，仅勾选其中 1 张为参考资产
      await notifier.addAssetFromBytes(
        bytes: _makeSolidPng(24, 24, 255, 0, 0),
        name: '正面参考',
        libraryId: charLib.id,
        role: ReferenceImageRole.subject,
        selectedAsReference: true,
      );
      await notifier.addAssetFromBytes(
        bytes: _makeSolidPng(24, 24, 0, 255, 0),
        name: '日常图1',
        libraryId: charLib.id,
        role: ReferenceImageRole.subject,
        selectedAsReference: false,
      );
      await notifier.addAssetFromBytes(
        bytes: _makeSolidPng(24, 24, 0, 0, 255),
        name: '日常图2',
        libraryId: charLib.id,
        role: ReferenceImageRole.subject,
        selectedAsReference: false,
      );
      await notifier.addAssetFromBytes(
        bytes: _makeSolidPng(24, 24, 200, 180, 100),
        name: '胶片色调',
        libraryId: styleLib.id,
        role: ReferenceImageRole.style,
        selectedAsReference: true,
      );

      // 引用两个库：角色A 应只附带 1 张参考图，胶片风附带 1 张
      final mountedChar = await notifier.mountLibraryToComposer(charLib);
      final mountedStyle = await notifier.mountLibraryToComposer(styleLib);
      expect(mountedChar, 1);
      expect(mountedStyle, 1);

      final composer = container.read(composerProvider);
      expect(composer.inputImages.length, 2);
      expect(composer.referencedLibraryIds, containsAll([charLib.id, styleLib.id]));

      // 用户选择仅存入 角色A（排除 胶片风）
      container.read(composerProvider.notifier).toggleAutoSaveLibrary(styleLib.id);
      final updatedComposer = container.read(composerProvider);
      final chosenTargets = updatedComposer.referencedLibraryIds
          .where((id) => !updatedComposer.excludedAutoSaveLibraryIds.contains(id))
          .toList();
      expect(chosenTargets, [charLib.id]);

      // 模拟成图自动回存到选中的目标库
      final genImgId = await store.saveBytes(_makeSolidPng(40, 40, 128, 128, 128));
      final saveRes = await notifier.saveGeneratedOutputsToLibraries(
        libraryIds: chosenTargets,
        outputImageIds: [genImgId],
        prompt: '在樱花树下微笑',
      );
      expect(saveRes.savedCount, 1);

      final afterState = container.read(referenceAssetsProvider);
      final charAssets = afterState.assetsInLibrary(charLib.id);
      expect(charAssets.length, 4);
      final savedGen = charAssets.firstWhere((a) => a.imageId == genImgId);
      expect(savedGen.isGeneratedOutput, isTrue);
      // 自动存入的成图不应自动勾选为参考资产，避免污染已精选的参考子集
      expect(savedGen.selectedAsReference, isFalse);
      // 未选中的 胶片风 库不应收到该成图
      expect(afterState.assetsInLibrary(styleLib.id).length, 1);
    });

    test('resolveAutoSaveLibraryIds enforces 3-case auto-save rules & displayLabelFor formats library/custom labels', () async {
      final notifier = container.read(referenceAssetsProvider.notifier);
      final libAuto1 = await notifier.createLibrary(
        name: '蕾姆',
        autoSaveGenerated: true,
        sourceAlbumName: '蕾姆相册',
        syncToAlbum: true,
      );
      final libAuto2 = await notifier.createLibrary(
        name: '水彩画风',
        autoSaveGenerated: true,
      );
      final libManual = await notifier.createLibrary(
        name: '背景素材',
        autoSaveGenerated: false,
      );

      final st = container.read(referenceAssetsProvider);
      expect(libAuto1.isFromAlbum, isTrue);
      expect(libAuto1.effectiveAlbumName, '蕾姆相册');
      expect(libAuto1.syncToAlbum, isTrue);

      // 规则 1：单库且开启自动存入 -> 自动存入
      expect(st.resolveAutoSaveLibraryIds([libAuto1.id]), [libAuto1.id]);
      // 规则 2：多库但仅 1 个开启自动存入 -> 存入那个自动存入库
      expect(
        st.resolveAutoSaveLibraryIds([libAuto1.id, libManual.id]),
        [libAuto1.id],
      );
      // 规则 3：多库且 >=2 个开启自动存入 -> 不自动存入
      expect(
        st.resolveAutoSaveLibraryIds([libAuto1.id, libAuto2.id]),
        isEmpty,
      );

      // 智能参考图名称规则验证
      final dummy = _makeSolidPng(8, 8, 1, 2, 3);
      final singleUnnamed = [
        InputImageDraft(
          id: 'd1',
          bytes: dummy,
          sourceLibraryId: libAuto1.id,
          sourceLibraryName: '蕾姆',
        ),
      ];
      expect(InputImageDraft.displayLabelFor(singleUnnamed, 0), '蕾姆');

      final multiMixed = [
        InputImageDraft(
          id: 'd1',
          bytes: dummy,
          sourceLibraryId: libAuto1.id,
          sourceLibraryName: '蕾姆',
        ),
        InputImageDraft(
          id: 'd2',
          bytes: dummy,
          sourceLibraryId: libAuto1.id,
          sourceLibraryName: '蕾姆',
        ),
        InputImageDraft(
          id: 'd3',
          bytes: dummy,
          sourceLibraryId: libAuto1.id,
          sourceLibraryName: '蕾姆',
          customLabel: '女仆正脸',
        ),
        InputImageDraft(id: 'd4', bytes: dummy),
      ];
      expect(InputImageDraft.displayLabelFor(multiMixed, 0), '蕾姆·1');
      expect(InputImageDraft.displayLabelFor(multiMixed, 1), '蕾姆·2');
      expect(InputImageDraft.displayLabelFor(multiMixed, 2), '女仆正脸');
      expect(InputImageDraft.displayLabelFor(multiMixed, 3), '图4');
    });
  });

  group('GalleryFilter & MasonryGalleryView', () {
    test('filters tasks and flattens pure images by orientation, model, and reference mode', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      final portraitTask = TaskRecord(
        id: 't1',
        prompt: 'portrait shot',
        params: const TaskParams(aspectRatio: '9:16'),
        status: TaskStatus.done,
        createdAt: now,
        apiModel: 'gemini-nano-banana-3',
        apiProvider: 'google',
        outputImageIds: const ['img_p1.png'],
        imageDimensions: const {'img_p1.png': ImageDimensions(768, 1360)},
      );
      final landscapeImg2ImgTask = TaskRecord(
        id: 't2',
        prompt: 'landscape edit',
        params: const TaskParams(aspectRatio: '16:9'),
        status: TaskStatus.done,
        createdAt: now - const Duration(days: 10).inMilliseconds,
        apiModel: 'gpt-image-2',
        apiProvider: 'openai',
        inputImageIds: const ['ref1.png'],
        outputImageIds: const ['img_l1.png', 'img_l2.png'],
        imageDimensions: const {
          'img_l1.png': ImageDimensions(1536, 1024),
          'img_l2.png': ImageDimensions(1536, 1024),
        },
      );

      const portraitOnly = GalleryFilter(orientation: 'portrait');
      expect(portraitOnly.matchesTask(portraitTask), isTrue);
      expect(portraitOnly.matchesTask(landscapeImg2ImgTask), isFalse);

      const img2imgOnly = GalleryFilter(referenceFilter: 'img2img', model: 'gpt-image-2');
      expect(img2imgOnly.matchesTask(portraitTask), isFalse);
      expect(img2imgOnly.matchesTask(landscapeImg2ImgTask), isTrue);

      const todayOnly = GalleryFilter(dateRange: 'today');
      expect(todayOnly.matchesTask(portraitTask), isTrue);
      expect(todayOnly.matchesTask(landscapeImg2ImgTask), isFalse);

      final flattened = MasonryGalleryView.flattenEntries(
        [portraitTask, landscapeImg2ImgTask],
        const GalleryFilter(),
      );
      expect(flattened.length, 3);
      expect(flattened.first.aspectRatio, closeTo(768 / 1360, 0.01));
    });
  });

  group('OutpaintEditorScreen & BeforeAfterCompareView widget smoke tests', () {
    testWidgets('OutpaintEditorScreen renders cleanly on 360px narrow screen', (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final png = _makeSolidPng(64, 64, 80, 120, 200);
      await tester.pumpWidget(
        MaterialApp(
          home: OutpaintEditorScreen(baseImageBytes: png),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      await tester.pump();

      expect(find.text('可视化扩图 (Outpaint)'), findsOneWidget);
      expect(find.text('16:9'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('BeforeAfterCompareView drags split divider without errors', (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('aidraw_cmp_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final p1 = p.join(tempDir.path, 'a.png');
      final p2 = p.join(tempDir.path, 'b.png');
      File(p1).writeAsBytesSync(_makeSolidPng(32, 32, 20, 20, 20));
      File(p2).writeAsBytesSync(_makeSolidPng(32, 32, 240, 240, 240));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BeforeAfterCompareView(
              beforePath: p1,
              afterPath: p2,
              beforeLabel: '参考原图',
              afterLabel: '生成结果',
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('参考原图'), findsOneWidget);
      expect(find.text('生成结果'), findsOneWidget);

      await tester.drag(find.byType(BeforeAfterCompareView), const Offset(80, 0));
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
    });

    testWidgets('SketchBoardScreen keeps bottom toolbar visible with bottom safe inset on 360px', (tester) async {
      tester.view.physicalSize = const Size(360, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final png = _makeSolidPng(64, 96, 50, 90, 160);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 700),
              padding: EdgeInsets.only(bottom: 48),
              viewPadding: EdgeInsets.only(bottom: 48),
            ),
            child: SketchBoardScreen(baseImageBytes: png),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();

      expect(find.text('画笔'), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
      final sliderBottom = tester.getBottomLeft(find.byType(Slider)).dy;
      expect(sliderBottom, lessThanOrEqualTo(700 - 48));
      expect(tester.takeException(), isNull);
    });

    testWidgets('TaskCard renders blue save-to-library button to the left of favorite star', (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      var tappedSaveLib = false;
      final task = TaskRecord(
        id: 'task_blue_btn',
        prompt: 'cyberpunk portrait',
        params: const TaskParams(),
        status: TaskStatus.done,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        outputImageIds: const ['dummy.png'],
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: TaskCard(
                task: task,
                onTapImage: () {},
                onTapCard: () {},
                onToggleFavorite: () {},
                onSaveToLibrary: () => tappedSaveLib = true,
                onRetry: () {},
                onUseAsReference: () {},
                onDelete: () {},
                onCancel: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final saveBtn = find.byIcon(Icons.library_add_outlined);
      final starBtn = find.byIcon(Icons.star_outline_rounded);
      expect(saveBtn, findsOneWidget);
      expect(starBtn, findsOneWidget);
      expect(tester.getCenter(saveBtn).dx, lessThan(tester.getCenter(starBtn).dx));
      await tester.tap(saveBtn);
      expect(tappedSaveLib, isTrue);
      expect(tester.takeException(), isNull);
    });
  });
}
