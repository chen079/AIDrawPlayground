import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'package:ai_draw_playground/domain/app_strings.dart';
import 'package:ai_draw_playground/domain/config_link_parser.dart';
import 'package:ai_draw_playground/domain/image_utils.dart';
import 'package:ai_draw_playground/domain/model_catalog.dart';
import 'package:ai_draw_playground/domain/prompt_mentions.dart';
import 'package:ai_draw_playground/domain/reference_presets.dart';
import 'package:ai_draw_playground/domain/size_utils.dart';
import 'package:ai_draw_playground/domain/transparent_image_processor.dart';
import 'package:ai_draw_playground/main.dart';
import 'package:ai_draw_playground/models/api_profile.dart';
import 'package:ai_draw_playground/models/app_settings.dart';
import 'package:ai_draw_playground/models/cloud_sync_config.dart';
import 'package:ai_draw_playground/models/image_host_config.dart';
import 'package:ai_draw_playground/models/task_models.dart';
import 'package:ai_draw_playground/providers_api/http_template_provider.dart';
import 'package:ai_draw_playground/providers_api/openai_provider.dart';
import 'package:ai_draw_playground/providers_api/provider_types.dart';
import 'package:ai_draw_playground/providers_api/sse_parser.dart';
import 'package:ai_draw_playground/services/app_update_service.dart';
import 'package:ai_draw_playground/services/cloud_sync_service.dart';
import 'package:ai_draw_playground/services/image_host_service.dart';
import 'package:ai_draw_playground/services/notification_service.dart';
import 'package:ai_draw_playground/services/share_intent_service.dart';
import 'package:ai_draw_playground/state/services_provider.dart';
import 'package:ai_draw_playground/state/tasks_controller.dart';
import 'package:ai_draw_playground/storage/local_database.dart';
import 'package:ai_draw_playground/ui/screens/settings_screen.dart';
import 'package:ai_draw_playground/ui/screens/task_detail_sheet.dart';
import 'package:ai_draw_playground/ui/theme/app_theme.dart';
import 'package:ai_draw_playground/ui/widgets/app_toast.dart';
import 'package:ai_draw_playground/ui/widgets/confirm_dialog.dart';
import 'package:ai_draw_playground/ui/widgets/task_card.dart';

void main() {
  group('ModelCatalog', () {
    test('detects families across providers and models', () {
      const openai = ApiProfile(
        id: '1',
        name: 'OpenAI',
        provider: BuiltInProviders.openai,
        baseUrl: 'https://api.openai.com/v1',
        apiKey: 'k',
        model: 'gpt-image-2.6-sunburst',
      );
      expect(ModelCatalog.detectFamily(openai), ImageModelFamily.gptImage);
      final gptCaps = ModelCatalog.capabilitiesFor(openai);
      expect(gptCaps.supportsMask, isTrue);
      expect(gptCaps.supportsComplexity, isTrue);
      expect(gptCaps.supportsModeration, isTrue);
      expect(gptCaps.supportsCompression, isTrue);
      expect(gptCaps.outputFormats, containsAll(['svg', 'gif']));

      final falGemini = openai.copyWith(
        provider: BuiltInProviders.fal,
        model: 'fal-ai/nano-banana-3',
      );
      final falGemCaps = ModelCatalog.capabilitiesFor(falGemini);
      expect(falGemCaps.supportsSafetyTolerance, isTrue);
      expect(falGemCaps.supportsModeration, isFalse);

      final falGpt = openai.copyWith(
        provider: BuiltInProviders.fal,
        model: 'fal-ai/gpt-image-2.6',
      );
      expect(ModelCatalog.capabilitiesFor(falGpt).supportsModeration, isFalse);

      // 参数联动与范围校验（对齐 reference parameterDefs.json）
      const p1 = TaskParams(
        outputFormat: 'jpeg',
        outputCompression: 85,
        moderation: 'low',
        safetyTolerance: '6',
        frameCount: 9,
        frameDurationMs: 200,
      );
      final pPng = p1.copyWith(outputFormat: 'png', clearSafetyTolerance: true);
      expect(pPng.outputCompression, isNull);
      expect(pPng.safetyTolerance, isNull);
      expect(p1.copyWith(frameCount: 99).frameCount, 16);
      expect(p1.copyWith(frameDurationMs: 5).frameDurationMs, 20);

      // 审核拦截详情解析
      final modErr = ProviderHttpHelper.extractErrorMessage({
        'error': {
          'message': 'Your request was rejected by the safety system.',
          'moderation_details': {
            'moderation_stage': 'input',
            'moderation_categories': ['sexual', 'violence'],
          },
        },
      }, 400);
      expect(modErr, contains('拦截阶段：输入审核'));
      expect(modErr, contains('sexual、violence'));

      final google = openai.copyWith(
        provider: BuiltInProviders.google,
        model: 'gemini-nano-banana-3',
      );
      expect(ModelCatalog.detectFamily(google), ImageModelFamily.gemini);
      final gemCaps = ModelCatalog.capabilitiesFor(google);
      expect(gemCaps.sizeMode, ImageSizeMode.aspectRatio);
      expect(gemCaps.supportsGoogleSearch, isTrue);
      expect(gemCaps.supportsMask, isTrue);
      expect(gemCaps.resolutions, contains('8K'));

      final grok = openai.copyWith(
        provider: BuiltInProviders.xai,
        model: 'grok-imagine-image-2.0',
      );
      expect(ModelCatalog.detectFamily(grok), ImageModelFamily.grok);

      final seedream = openai.copyWith(
        provider: BuiltInProviders.bytedance,
        model: 'doubao-seedream-5-5-261028',
      );
      expect(ModelCatalog.detectFamily(seedream), ImageModelFamily.seedream);
    });
  });

  group('SizeUtils', () {
    test('normalizes GPT Image pixel dimensions to multiples of 16', () {
      expect(SizeUtils.normalizeImageSize('1025x1025'), '1024x1024');
      expect(SizeUtils.normalizeImageSize('5000x5000'), '2880x2880');
      expect(SizeUtils.formatAspectRatioBadge(1024, 1536), '2:3');
      expect(SizeUtils.formatAspectRatioBadge(1672, 941), '16:9');
      expect(SizeUtils.formatAspectRatioBadge(1600, 920), '≈16:9');
    });

    test('computes tier and ratio dimensions', () {
      final px = SizeUtils.calculateSizeFromTierAndRatio('2K', '16:9', seedream: true);
      expect(px, isNotNull);
      final dims = SizeUtils.parseDimensions(px!);
      expect(dims, isNotNull);
      expect(dims!.width > dims.height, isTrue);
    });
  });

  group('ImageUtils', () {
    test('splits batch prompts separated by double blank lines', () {
      final prompts = ImageUtils.splitBatchPrompts('cat in space\n\n\ndog on moon\n\n\nfox');
      expect(prompts, ['cat in space', 'dog on moon', 'fox']);
    });

    test('converts alpha mask to binary black-and-white mask PNG', () {
      final src = img.Image(width: 4, height: 4, numChannels: 4);
      for (var y = 0; y < 4; y++) {
        for (var x = 0; x < 4; x++) {
          // 左半透明（编辑区），右半不透明（保留区）
          src.setPixelRgba(x, y, 0, 0, 0, x < 2 ? 0 : 255);
        }
      }
      final png = Uint8List.fromList(img.encodePng(src));
      final binaryBytes = ImageUtils.alphaMaskToBinaryPng(png);
      final decoded = img.decodeImage(binaryBytes)!;
      expect(decoded.getPixel(0, 0).r, 255);
      expect(decoded.getPixel(3, 0).r, 0);
    });
  });

  group('Provider helpers & SSE', () {
    test('builds provider URLs cleanly', () {
      expect(
        ProviderHttpHelper.buildUrl('https://api.openai.com/v1', 'images/generations'),
        'https://api.openai.com/v1/images/generations',
      );
      expect(
        ProviderHttpHelper.buildUrl('https://example.com', 'images/generations'),
        'https://example.com/v1/images/generations',
      );
      expect(
        ProviderHttpHelper.buildUrl(
          'https://generativelanguage.googleapis.com/v1beta/',
          'models/gemini-nano-banana-3:generateContent',
          defaultVersion: 'v1beta',
        ),
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-nano-banana-3:generateContent',
      );
    });

    test('extracts nested paths and resolves custom HTTP templates', () {
      final payload = {
        'result': {
          'data': [
            {'url': 'https://a.test/1.png'},
            {'url': 'https://a.test/2.png'},
          ],
        },
      };
      expect(
        ProviderHttpHelper.getAllByPath(payload, 'result.data.*.url'),
        ['https://a.test/1.png', 'https://a.test/2.png'],
      );

      final resolved = HttpTemplateImageProvider.resolveTemplate(
        {'model': r'$profile.model', 'prompt': r'$prompt', 'size': r'$params.size'},
        {
          'profile': {'model': 'gpt-image-2'},
          'prompt': 'sunset',
          'params': {'size': '1024x1024'},
        },
        null,
      );
      expect(resolved, {'model': 'gpt-image-2', 'prompt': 'sunset', 'size': '1024x1024'});
    });

    test('detects async task_id and extracts APIMart/OpenAI async poll results', () {
      final submitPayload = {
        'code': 200,
        'data': [
          {'status': 'submitted', 'task_id': 'task_01MA7R6TA6A13RM383C5VNCTWR'},
        ],
      };
      expect(
        OpenAIImageProvider.extractAsyncTaskId(submitPayload),
        'task_01MA7R6TA6A13RM383C5VNCTWR',
      );

      final pollPayloadArrayUrl = {
        'code': 200,
        'data': {
          'status': 'completed',
          'result': {
            'images': [
              {
                'url': ['https://cdn.example.com/out1.png'],
              },
            ],
          },
        },
      };
      expect(
        ProviderHttpHelper.getAllByPath(pollPayloadArrayUrl, 'data.result.images.*.url'),
        ['https://cdn.example.com/out1.png'],
      );
      expect(
        ProviderHttpHelper.getAllByPath(pollPayloadArrayUrl, 'data.result.images.*.url.*'),
        ['https://cdn.example.com/out1.png'],
      );
    });

    test('resolves APIMart modelOverrides and custom aspect-ratio capabilities', () {
      final apimart = ReferenceProviderPresets.apimartCustomProvider;
      final nbResolved = apimart.resolveForModel('gemini-nano-banana-2.1');
      expect(nbResolved.imageSize?.mode, 'aspect-ratio');
      expect(nbResolved.submit.body?['size'], r'$params.aspect_ratio');

      final grokResolved = apimart.resolveForModel('grok-imagine-image-2.0');
      expect(grokResolved.submit.body?['aspect_ratio'], r'$params.aspect_ratio');
      expect(grokResolved.submit.body?['resolution'], r'$resolution.lower');

      expect(ReferenceProviderPresets.allPresets.length, greaterThanOrEqualTo(10));
    });

    test('resolves image host endpoints and extracts direct URLs for Lsky Pro & others', () {
      const lsky = ImageHostConfig(
        enabled: true,
        type: ImageHostTypes.lskyPro,
        baseUrl: 'https://img.demo.test',
        token: 'abc',
      );
      expect(
        ImageHostService.resolveUploadEndpoint(lsky),
        'https://img.demo.test/api/v1/upload',
      );
      expect(
        ImageHostService.extractDirectUrl(
          lsky,
          {
            'status': true,
            'data': {
              'links': {'url': 'https://img.demo.test/i/2026/12/a.png'},
            },
          },
          'https://img.demo.test/api/v1/upload',
        ),
        'https://img.demo.test/i/2026/12/a.png',
      );

      const cf = ImageHostConfig(
        enabled: true,
        type: ImageHostTypes.cfImgBed,
        baseUrl: 'https://bed.pages.dev',
        token: 'secret',
      );
      expect(
        ImageHostService.resolveUploadEndpoint(cf),
        'https://bed.pages.dev/upload?authCode=secret',
      );
      expect(
        ImageHostService.extractDirectUrl(
          cf,
          [
            {'src': '/file/demo.png'},
          ],
          'https://bed.pages.dev/upload',
        ),
        'https://bed.pages.dev/file/demo.png',
      );

      const custom = ImageHostConfig(
        enabled: true,
        type: ImageHostTypes.custom,
        baseUrl: 'https://up.test/v2',
        customResponseUrlPath: 'result.direct',
      );
      expect(
        ImageHostService.extractDirectUrl(
          custom,
          {
            'result': {'direct': 'https://cdn.up.test/1.webp'},
          },
          'https://up.test/v2',
        ),
        'https://cdn.up.test/1.webp',
      );
    });

    test('parses JSON SSE stream chunks', () async {
      final stream = Stream<Uint8List>.fromIterable([
        Uint8List.fromList(utf8.encode('data: {"type":"partial","index":0}\n\n')),
        Uint8List.fromList(utf8.encode('data: {"type":"done"}\n\ndata: [DONE]\n\n')),
      ]);
      final events = await parseJsonSseStream(stream).toList();
      expect(events.length, 2);
      expect(events.first['type'], 'partial');
      expect(events.last['type'], 'done');
    });
  });

  group('LocalDatabase', () {
    test('persists and reloads tasks and collections', () async {
      final tmpDir = await Directory.systemTemp.createTemp('ai_draw_db_test_');
      final db = LocalDatabase(customPath: p.join(tmpDir.path, 'test.db'));
      try {
        final task = TaskRecord(
          id: 't1',
          prompt: 'cyberpunk alley',
          params: const TaskParams(size: '1024x1024', quality: 'high'),
          status: TaskStatus.done,
          createdAt: 1000,
          outputImageIds: const ['abc.png'],
          favorite: true,
        );
        await db.putTask(task);
        final loaded = await db.loadTasks();
        expect(loaded.length, 1);
        expect(loaded.first.prompt, 'cyberpunk alley');
        expect(loaded.first.favorite, isTrue);

        // 验证图床直链 SQLite 持久化缓存跨实例命中（模拟应用重启不重复上传）
        const cfg = ImageHostConfig(
          enabled: true,
          type: ImageHostTypes.lskyPro,
          baseUrl: 'https://img.demo.test',
        );
        final sampleBytes = Uint8List.fromList([1, 2, 3, 4, 5]);
        final svc1 = ImageHostService(db: db);
        final key = svc1.buildCacheKey(cfg, sampleBytes);
        await db.putHostedImageUrl(key, 'https://img.demo.test/cached.png');

        final svc2 = ImageHostService(db: db);
        expect(await svc2.cachedUrlCount(), 1);
        final hit = await svc2.uploadImage(config: cfg, bytes: sampleBytes);
        expect(hit, 'https://img.demo.test/cached.png');

        final cleared = await svc2.clearCache();
        expect(cleared, 1);
        expect(await svc2.cachedUrlCount(), 0);

        // 验证系统分享临时图片读取与自动清理
        final shareFile = File(p.join(tmpDir.path, 'shared.png'));
        final tinyPng = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
        );
        await shareFile.writeAsBytes(tinyPng);
        final shareSvc = ShareIntentService();
        final drafts = await shareSvc.loadDraftsFromPaths([shareFile.path]);
        expect(drafts.length, 1);
        expect(drafts.first.mimeType, 'image/png');
        expect(await shareFile.exists(), isFalse);
      } finally {
        await db.close();
        await tmpDir.delete(recursive: true);
      }
    });
  });

  group('NotificationService', () {
    test('builds single consolidated summary titles and bodies cleanly', () {
      expect(
        NotificationService.buildSummaryTitle(
          runningCount: 2,
          completedCount: 0,
          failedCount: 0,
        ),
        '2 个任务正在进行',
      );
      expect(
        NotificationService.buildSummaryTitle(
          runningCount: 2,
          completedCount: 1,
          failedCount: 0,
        ),
        '2 个任务正在进行，1 个任务已完成',
      );
      expect(
        NotificationService.buildSummaryTitle(
          runningCount: 1,
          completedCount: 2,
          failedCount: 1,
        ),
        '1 个任务正在进行，2 个任务已完成，1 个失败',
      );
      expect(
        NotificationService.buildSummaryTitle(
          runningCount: 0,
          completedCount: 3,
          failedCount: 0,
        ),
        '3 个任务已完成',
      );
      expect(
        NotificationService.buildSummaryTitle(
          runningCount: 0,
          completedCount: 2,
          failedCount: 1,
        ),
        '2 个任务已完成，1 个失败',
      );
      expect(
        NotificationService.buildSummaryTitle(
          runningCount: 0,
          completedCount: 0,
          failedCount: 1,
        ),
        '1 个任务生成失败',
      );
      expect(
        NotificationService.buildSummaryBody(
          runningCount: 1,
          latestPrompt: '赛博朋克猫',
          elapsedText: '00:12',
        ),
        '后台运行中 (00:12) · 赛博朋克猫',
      );
    });

    test('suppresses notifications in foreground and notifies only in background', () async {
      final svc = NotificationService();
      expect(AppSettings.defaults().notificationPolicy, NotificationPolicy.backgroundOnly);
      expect(NotificationPolicy.fromString('always'), NotificationPolicy.backgroundOnly);
      expect(NotificationPolicy.fromString('off'), NotificationPolicy.off);

      // 用户在 APP 内（默认前台）：任何策略都不展示通知
      svc.isAppInForeground = true;
      expect(svc.shouldNotify(NotificationPolicy.backgroundOnly), isFalse);
      expect(svc.shouldNotify(NotificationPolicy.always), isFalse);
      expect(svc.shouldNotify(NotificationPolicy.off), isFalse);

      // 用户切到后台：开启时才展示通知
      svc.isAppInForeground = false;
      expect(svc.shouldNotify(NotificationPolicy.backgroundOnly), isTrue);
      expect(svc.shouldNotify(NotificationPolicy.always), isTrue);
      expect(svc.shouldNotify(NotificationPolicy.off), isFalse);

      // 进入 APP 清理通知在无平台插件环境中应安全完成
      await svc.clearDeliveredNotifications();
      svc.dispose();
    });
  });

  group('PromptImageMentions', () {
    test('detects @ query, filters candidates, inserts, remaps and replaces for API', () {
      expect(PromptImageMentions.getAtImageQuery('把@', 2, 0), isNull);
      final q1 = PromptImageMentions.getAtImageQuery('把@', 2, 2);
      expect(q1?.start, 1);
      expect(q1?.query, '');

      final q2 = PromptImageMentions.getAtImageQuery('参考 @图2', 6, 3);
      expect(q2?.start, 3);
      expect(q2?.query, '图2');

      expect(PromptImageMentions.getAtImageQuery('参考 @图2 的风格', 10, 3), isNull);

      expect(PromptImageMentions.matchesQuery('', 0), isTrue);
      expect(PromptImageMentions.matchesQuery('2', 1), isTrue);
      expect(PromptImageMentions.matchesQuery('2', 0), isFalse);
      expect(PromptImageMentions.matchesQuery('img1', 0), isTrue);

      final inserted = PromptImageMentions.insertMention('把@换成赛博风格', 1, 2, 0);
      expect(inserted.text, '把@图1 换成赛博风格');
      expect(inserted.cursor, 5);

      // 删除第一张图后，@图2 自动重映射为 @图1，被删图片变为 @已移除图片
      final remappedDelete = PromptImageMentions.remapForOrder(
        '把@图1的背景换成@图2的风格',
        ['idA', 'idB'],
        ['idB'],
      );
      expect(remappedDelete, '把@已移除图片的背景换成@图1的风格');

      // 重排顺序（例如带蒙版图片移到首位）
      final remappedReorder = PromptImageMentions.remapForOrder(
        '融合@图1和@图2',
        ['idA', 'idB'],
        ['idB', 'idA'],
      );
      expect(remappedReorder, '融合@图2和@图1');

      // 发送给 API 时替换有效 @图N 为 [image N]，越界保持原样
      expect(
        PromptImageMentions.replaceForApi('把@图1的人物放进@图2，忽略@图9', 2),
        '把[image 1]的人物放进[image 2]，忽略@图9',
      );
    });
  });

  testWidgets('TaskCard with reference images shows tappable delete button on narrow width',
      (tester) async {
    var deleted = false;
    const task = TaskRecord(
      id: 'task_ref_1',
      prompt: '把@图1中的主角放在@图2的赛博朋克霓虹雨夜街头，电影级光影质感，超精细8K渲染，保留面部特征与服装细节',
      params: TaskParams(size: '1024x1024', quality: 'high'),
      status: TaskStatus.done,
      createdAt: 1000,
      elapsedMs: 12400,
      apiProfileName: 'APIMart 官方配置',
      apiModel: 'gemini-nano-banana-2.1-pro',
      inputImageIds: ['ref_1.png', 'ref_2.png'],
      outputImageIds: ['out_1.png'],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: TaskCard(
                  task: task,
                  onTapImage: () {},
                  onTapCard: () {},
                  onToggleFavorite: () {},
                  onRetry: () {},
                  onUseAsReference: () {},
                  onDelete: () => deleted = true,
                  onCancel: () {},
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final deleteIcon = find.byIcon(Icons.delete_outline_rounded);
    expect(deleteIcon, findsOneWidget);
    expect(find.text('2参考'), findsOneWidget);

    await tester.tap(deleteIcon);
    await tester.pump();
    expect(deleted, isTrue);
  });

  testWidgets('SettingsScreen data subpage renders single-line 导出备份 & 导入备份 on narrow width',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final listFinder = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('本地存储与数据管理'),
      250,
      scrollable: listFinder,
    );
    await tester.ensureVisible(find.text('本地存储与数据管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本地存储与数据管理'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('导出 ZIP 备份'), findsNothing);
    expect(find.text('导出备份'), findsOneWidget);
    expect(find.text('导入备份'), findsOneWidget);

    final exportSize = tester.getSize(find.text('导出备份'));
    final importSize = tester.getSize(find.text('导入备份'));
    expect(exportSize.height, lessThan(28));
    expect(importSize.height, lessThan(28));
  });

  testWidgets('TaskDetailSheet 4-char action buttons never wrap to 2 lines on narrow width',
      (tester) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const task = TaskRecord(
      id: 'detail_1',
      prompt: '赛博朋克街头',
      params: TaskParams(size: '1024x1024', quality: 'high'),
      status: TaskStatus.done,
      createdAt: 1000,
      outputImageIds: ['out_1.png'],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          tasksProvider.overrideWith(() => _SeededTasksNotifier(const [task])),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: TaskDetailSheet(taskId: 'detail_1')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final listFinder = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('重新生成'),
      250,
      scrollable: listFinder,
    );

    for (final label in const ['复用参数', '继续编辑', '重新生成']) {
      final f = find.text(label);
      expect(f, findsOneWidget);
      expect(tester.getSize(f).height, lessThan(28));
    }
  });

  testWidgets('AppToast floats at top of viewport without blocking bottom controls',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      AppToast.dismiss();
      tester.view.reset();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: FilledButton(
                onPressed: () => AppToast.success(ctx, '已添加到参考图列表'),
                child: const Text('触发提示'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('触发提示'));
    await tester.pumpAndSettle();

    final toastText = find.text('已添加到参考图列表');
    expect(toastText, findsOneWidget);
    // 验证 Toast 位于屏幕顶部区域（远高于底部生成栏）
    expect(tester.getTopLeft(toastText).dy, lessThan(120));

    // 自动消失后应清理完成
    await tester.pump(const Duration(seconds: 3));
    expect(toastText, findsNothing);
  });

  testWidgets('SettingsScreen persists preference toggles immediately without save button',
      (tester) async {
    final container = ProviderContainer();
    addTearDown(() {
      AppToast.dismiss();
      container.dispose();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('保存'), findsNothing);
    expect(container.read(settingsProvider).autoSaveToGallery, isFalse);

    // 切换开关：即时生效并写入 settingsProvider，无需额外点击保存
    final autoSaveLabel = find.textContaining('生成完成自动保存到');
    await tester.scrollUntilVisible(
      autoSaveLabel.first,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(autoSaveLabel.first);
    await tester.pumpAndSettle();
    await tester.tap(autoSaveLabel.first);
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).autoSaveToGallery, isTrue);
  });

  testWidgets('ConfirmDialog returns true on confirm and false on cancel', (tester) async {
    bool? lastResult;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: FilledButton(
                onPressed: () async {
                  lastResult = await ConfirmDialog.show(
                    ctx,
                    title: '删除任务',
                    content: '确定删除？',
                    confirmLabel: '删除',
                    destructive: true,
                  );
                },
                child: const Text('打开弹窗'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开弹窗'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(lastResult, isFalse);

    await tester.tap(find.text('打开弹窗'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(lastResult, isTrue);
  });

  test('ComposerNotifier.loadFromTask restores prompt, params and reference images', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final draftImg = InputImageDraft(
      id: 'ref_1',
      bytes: Uint8List.fromList([1, 2, 3]),
      mimeType: 'image/png',
      maskPngBytes: Uint8List.fromList([4, 5]),
    );
    container.read(composerProvider.notifier).loadFromTask(
          prompt: '把@图1变成水彩风格',
          params: const TaskParams(size: '1536x1024', quality: 'high', moderation: 'low'),
          inputImages: [draftImg],
        );

    final state = container.read(composerProvider);
    expect(state.prompt, '把@图1变成水彩风格');
    expect(state.params.size, '1536x1024');
    expect(state.params.moderation, 'low');
    expect(state.inputImages.length, 1);
    expect(state.inputImages.first.id, 'ref_1');
    expect(state.inputImages.first.maskPngBytes, isNotNull);
    expect(state.expanded, isTrue);
  });

  group('v1.3.0 Parity Features (CloudSync, ConfigLink, Updater, Cutout, Comments, i18n)', () {
    test('CloudSyncService signs S3 SigV4, parses S3/WebDAV XML, and merges tasks with tombstones',
        () {
      const cfg = CloudSyncConfig(
        enabled: true,
        protocol: CloudSyncProtocol.s3,
        s3Endpoint: 'https://r2.example.com',
        s3Bucket: 'my-bucket',
        s3Region: 'auto',
        s3AccessKeyId: 'AKIA_TEST',
        s3SecretAccessKey: 'SECRET_TEST',
        s3PathStyle: true,
      );
      final uri = CloudSyncService.buildS3ObjectUri(cfg, 'ai-draw-playground/manifest.json');
      expect(uri.toString(), 'https://r2.example.com/my-bucket/ai-draw-playground/manifest.json');

      final headers = CloudSyncService.buildS3SignedHeaders(
        config: cfg,
        method: 'GET',
        uri: uri,
        payload: Uint8List(0),
        nowUtc: DateTime.utc(2026, 12, 20, 12, 0, 0),
      );
      expect(headers['Authorization'], startsWith('AWS4-HMAC-SHA256 Credential=AKIA_TEST/20261220/auto/s3/aws4_request'));
      expect(headers['x-amz-date'], '20261220T120000Z');

      const s3Xml =
          '<ListBucketResult><Contents><Key>ai-draw-playground/images/a.png</Key></Contents></ListBucketResult>';
      expect(
        CloudSyncService.parseXmlKeys(s3Xml, isWebDav: false),
        ['ai-draw-playground/images/a.png'],
      );
      const davXml = '<d:multistatus><d:response><d:href>/dav/images/b.webp</d:href></d:response></d:multistatus>';
      expect(
        CloudSyncService.parseXmlKeys(davXml, isWebDav: true),
        ['/dav/images/b.webp'],
      );

      const t1 = TaskRecord(
        id: 't1',
        prompt: 'keep',
        params: TaskParams(),
        status: TaskStatus.done,
        createdAt: 100,
      );
      const t2 = TaskRecord(
        id: 't2',
        prompt: 'deleted',
        params: TaskParams(),
        status: TaskStatus.done,
        createdAt: 100,
      );
      final merged = CloudSyncService.mergeTasks([t1], [t2], {'task:t2': 200});
      expect(merged.map((e) => e.id).toList(), ['t1']);
    });

    test('ConfigLinkParser builds share links and parses query/JSON imports with diffs', () {
      final current = AppSettings.defaults();
      final link = ConfigLinkParser.buildShareLink(
        const ApiProfile(
          id: 'p1',
          name: 'NewAPI',
          provider: BuiltInProviders.newApi,
          baseUrl: 'https://demo.newapi.ai',
          apiKey: 'sk-secret',
          model: 'gpt-image-2.6-sunburst',
        ),
        includeApiKey: true,
      );
      final parsed = ConfigLinkParser.parseInput(link, current);
      expect(parsed.profiles.length, 1);
      expect(parsed.profiles.first.provider, BuiltInProviders.newApi);
      expect(parsed.profiles.first.apiKey, 'sk-secret');
      expect(parsed.diffs, isNotEmpty);

      final updateParsed = ConfigLinkParser.parseInput(
        'https://example.com/?profileId=default-openai&model=gpt-image-2.6-flare',
        current,
      );
      expect(updateParsed.isUpdate, isTrue);
      expect(updateParsed.diffs.any((d) => d.field == '模型'), isTrue);
    });

    test('AppUpdateService compares semver tags cleanly', () {
      expect(AppUpdateService.isNewerVersion('v1.3.1', '1.3.0'), isTrue);
      expect(AppUpdateService.isNewerVersion('v1.3.0', '1.3.0'), isFalse);
      expect(AppUpdateService.isNewerVersion('v1.2.9', '1.3.0'), isFalse);
      expect(AppUpdateService.isNewerVersion('v2.0.0', '1.9.9'), isTrue);
    });

    test('TransparentImageProcessor removes solid border background and keeps center subject', () {
      final canvas = img.Image(width: 10, height: 10, numChannels: 3);
      for (var y = 0; y < 10; y++) {
        for (var x = 0; x < 10; x++) {
          final isCenter = x >= 3 && x <= 6 && y >= 3 && y <= 6;
          canvas.setPixelRgb(x, y, isCenter ? 220 : 255, isCenter ? 20 : 255, isCenter ? 20 : 255);
        }
      }
      final outPng = TransparentImageProcessor.removeBackgroundToPng(
        Uint8List.fromList(img.encodePng(canvas)),
      );
      final decoded = img.decodeImage(outPng)!;
      expect(decoded.getPixel(0, 0).a, 0);
      expect(decoded.getPixel(5, 5).a, 255);
    });

    test('ImageComment formats spatial pin instructions and AppStrings switches zh/en', () {
      final formatted = ImageComment.formatCommentsForPrompt([
        const [ImageComment(x: 0.25, y: 0.6, text: '换成红色帽子')],
      ]);
      expect(formatted, contains('[image 1] #1 (x:25%, y:60%): 换成红色帽子'));
      expect(const AppStrings(false).gallery, '画廊');
      expect(const AppStrings(true).gallery, 'Gallery');
    });
  });

  testWidgets('App renders main Gallery & Agent navigation shell', (tester) async {
    await tester.pumpWidget(const ProviderScope(child: AiDrawPlaygroundApp()));
    expect(find.text('AI Draw Playground'), findsNothing);
    expect(find.text('画廊'), findsOneWidget);
    expect(find.text('Agent'), findsOneWidget);
  });
}

class _SeededTasksNotifier extends TasksNotifier {
  final List<TaskRecord> _seed;
  _SeededTasksNotifier(this._seed);

  @override
  TasksState build() => TasksState(tasks: _seed);
}
