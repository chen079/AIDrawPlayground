import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ai_draw_playground/domain/app_strings.dart';
import 'package:ai_draw_playground/domain/config_link_parser.dart';
import 'package:ai_draw_playground/domain/model_catalog.dart';
import 'package:ai_draw_playground/domain/model_support.dart';
import 'package:ai_draw_playground/models/api_profile.dart';
import 'package:ai_draw_playground/models/app_settings.dart';
import 'package:ai_draw_playground/models/task_models.dart';
import 'package:ai_draw_playground/providers_api/openai_provider.dart';
import 'package:ai_draw_playground/state/services_provider.dart';
import 'package:ai_draw_playground/ui/screens/collections_overview_sheet.dart';
import 'package:ai_draw_playground/ui/screens/home_screen.dart';
import 'package:ai_draw_playground/ui/screens/settings_screen.dart';
import 'package:ai_draw_playground/ui/screens/sketch_board_screen.dart';

void main() {
  group('ModelSupport', () {
    test('rejects legacy/non-generation models and accepts modern models', () {
      expect(
        ModelSupport.getUnsupportedReason(
          provider: BuiltInProviders.openai,
          model: 'dall-e-3',
        ),
        isNotNull,
      );
      expect(
        ModelSupport.getUnsupportedReason(
          provider: BuiltInProviders.openai,
          model: 'gpt-image-1',
        ),
        isNotNull,
      );
      expect(
        ModelSupport.getUnsupportedReason(
          provider: BuiltInProviders.openai,
          model: 'gpt-image-2.6-sunburst',
        ),
        isNull,
      );
      expect(
        ModelSupport.getUnsupportedReason(
          provider: BuiltInProviders.google,
          model: 'gemini-2.5-flash-image',
        ),
        isNotNull,
      );
      expect(
        ModelSupport.getUnsupportedReason(
          provider: BuiltInProviders.google,
          model: 'gemini-nano-banana-3',
        ),
        isNull,
      );
      expect(
        ModelSupport.getUnsupportedReason(
          provider: BuiltInProviders.bytedance,
          model: 'doubao-seedream-5-0-260128',
        ),
        isNotNull,
      );
      expect(
        ModelSupport.getUnsupportedReason(
          provider: BuiltInProviders.bytedance,
          model: 'doubao-seedream-5-5-261028',
        ),
        isNull,
      );
      expect(
        ModelSupport.getUnsupportedReason(
          provider: BuiltInProviders.xai,
          model: 'grok-2-image',
        ),
        isNotNull,
      );
      expect(
        ModelSupport.getUnsupportedReason(
          provider: BuiltInProviders.xai,
          model: 'grok-imagine-image-2.0',
        ),
        isNull,
      );
      expect(
        ModelSupport.getUnsupportedReason(
          provider: BuiltInProviders.openai,
          model: 'whisper-1',
        ),
        isNotNull,
      );
    });

    test('partitionModels splits supported and unsupported preserving order', () {
      final res = ModelSupport.partitionModels(
        provider: BuiltInProviders.openai,
        models: ['dall-e-2', 'gpt-image-2', 'whisper-1', 'gpt-image-2.6-sunburst'],
      );
      expect(res.supported, ['gpt-image-2', 'gpt-image-2.6-sunburst']);
      expect(res.unsupported.map((e) => e.model).toList(), ['dall-e-2', 'whisper-1']);
    });
  });

  group('CapabilityRulesEngine & ModelCatalog', () {
    test('Grok includes 9:20, 20:9 and fal Grok includes 1.5K', () {
      const falProfile = ApiProfile(
        id: 'p1',
        name: 'fal',
        provider: BuiltInProviders.fal,
        baseUrl: 'https://fal.run',
        apiKey: 'k',
        model: 'xai/grok-imagine-image/v2.0/text-to-image',
      );
      final caps = ModelCatalog.capabilitiesFor(falProfile);
      expect(caps.aspectRatios, containsAll(['9:20', '20:9']));
      expect(caps.resolutions, contains('1.5K'));
    });

    test('evaluates custom provider capabilityRules and disabledParameterValues', () {
      final cp = CustomProviderDefinition.fromJson({
        'id': 'custom-rules',
        'name': 'Custom Rules',
        'disabledParameterValues': {
          'quality': ['low'],
        },
        'capabilityRules': [
          {
            'when': {'mode': 'edit'},
            'params': {
              'moderation': false,
              'output_format': {
                'allowed': ['png', 'webp'],
              },
            },
            'reason': '编辑模式不支持此参数',
          },
        ],
        'submit': {'path': 'images/generations'},
      });

      const profile = ApiProfile(
        id: 'cp',
        name: 'Custom',
        provider: 'custom-rules',
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'k',
        model: 'gpt-image-2.6-sunburst',
      );

      final genCaps = ModelCatalog.capabilitiesFor(
        profile,
        'gpt-image-2.6-sunburst',
        cp,
        const TaskParams(),
        0,
      );
      expect(genCaps.qualityOptions, isNot(contains('low')));
      expect(genCaps.supportsModeration, isTrue);

      final editCaps = ModelCatalog.capabilitiesFor(
        profile,
        'gpt-image-2.6-sunburst',
        cp,
        const TaskParams(),
        1,
      );
      expect(editCaps.supportsModeration, isFalse);
      expect(editCaps.outputFormats, ['png', 'webp']);
    });
  });

  group('OpenAI SVG options & ConfigLinkParser', () {
    test('buildSvgOptions defaults model on Images API and passes reasoning effort', () {
      const profile = ApiProfile(
        id: 'o1',
        name: 'OpenAI',
        provider: BuiltInProviders.openai,
        baseUrl: 'https://api.openai.com/v1',
        apiKey: 'sk-1',
        model: 'gpt-image-2.6-sunburst',
        svgReasoningEffort: 'high',
      );
      final imgOpts = OpenAIImageProvider.buildSvgOptions(profile, tool: false);
      expect(imgOpts?['model'], ModelCatalog.defaultSvgModel);
      expect((imgOpts?['reasoning'] as Map)['effort'], 'high');

      final toolOpts = OpenAIImageProvider.buildSvgOptions(profile, tool: true);
      expect(toolOpts?['model'], isNull);
      expect((toolOpts?['reasoning'] as Map)['effort'], 'high');
    });

    test('ConfigLinkParser round-trips codexCli, svgReasoningEffort, description', () {
      const profile = ApiProfile(
        id: 'p-link',
        name: 'Relay',
        description: '**高速中转**',
        provider: BuiltInProviders.openai,
        baseUrl: 'https://relay.example.com/v1',
        apiKey: 'sk-secret',
        model: 'gpt-6.2-sol',
        apiMode: ApiMode.responses,
        codexCli: true,
        svgReasoningEffort: 'medium',
      );
      final link = ConfigLinkParser.buildShareLink(profile, includeApiKey: false);
      final parsed = ConfigLinkParser.parseInput(link, AppSettings.defaults());
      expect(parsed.profiles.length, 1);
      final imported = parsed.profiles.first;
      expect(imported.codexCli, isTrue);
      expect(imported.svgReasoningEffort, 'medium');
      expect(imported.description, '**高速中转**');
    });
  });

  group('Models JSON & PrivacyMode', () {
    test('AppSettings and TaskRecord serialize new v1.4.0 fields', () {
      final settings = AppSettings.defaults().copyWith(
        referenceImageEditAction: ReferenceImageEditAction.sketch,
        reuseTaskApiProfileTemporarily: true,
        alwaysShowRetryButton: true,
        imagePromptHints: false,
        batchConcurrent: false,
        batchConcurrencyLimited: false,
      );
      final roundTrip = AppSettings.fromJson(settings.toJson());
      expect(roundTrip.referenceImageEditAction, ReferenceImageEditAction.sketch);
      expect(roundTrip.reuseTaskApiProfileTemporarily, isTrue);
      expect(roundTrip.alwaysShowRetryButton, isTrue);
      expect(roundTrip.imagePromptHints, isFalse);
      expect(roundTrip.batchConcurrent, isFalse);
      expect(roundTrip.batchConcurrencyLimited, isFalse);

      const task = TaskRecord(
        id: 't1',
        prompt: 'sunset',
        params: TaskParams(),
        status: TaskStatus.done,
        createdAt: 1000,
        transparentOriginalImages: ['orig1.png'],
        streamPartialImageIds: ['part1.png'],
        rawImageUrls: ['https://cdn.example.com/1.png'],
        remoteOutputs: [
          RemoteImageOutput(
            requestIndex: 0,
            url: 'https://cdn.example.com/2.png',
            downloadError: 'timeout',
          ),
        ],
        rawResponsePayload: '{"ok":true}',
      );
      final rtTask = TaskRecord.fromJson(task.toJson());
      expect(rtTask.transparentOriginalImages, ['orig1.png']);
      expect(rtTask.streamPartialImageIds, ['part1.png']);
      expect(rtTask.rawImageUrls, ['https://cdn.example.com/1.png']);
      expect(rtTask.remoteOutputs.first.downloadError, 'timeout');
      expect(rtTask.rawResponsePayload, '{"ok":true}');
    });

    test('PrivacyMode hides old tasks and keeps newer ones visible', () {
      final privacy = PrivacyModeState(
        enabled: true,
        startedAt: 2000,
        hiddenTaskIds: const {'old-1'},
      );
      const oldTask = TaskRecord(
        id: 'old-1',
        prompt: 'secret',
        params: TaskParams(),
        status: TaskStatus.done,
        createdAt: 1000,
      );
      const newTask = TaskRecord(
        id: 'new-1',
        prompt: 'public',
        params: TaskParams(),
        status: TaskStatus.done,
        createdAt: 3000,
      );
      expect(privacy.isTaskHidden(oldTask), isTrue);
      expect(privacy.isTaskHidden(newTask), isFalse);
    });
  });

  group('Narrow-screen UI & i18n smoke tests', () {
    testWidgets('SettingsScreen renders without overflow on 360px in English', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: SettingsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('设置'), findsOneWidget);
      expect(const AppStrings(true).localDataSection, 'Local Storage & Data Management');
      expect(tester.takeException(), isNull);
    });

    testWidgets('HomeScreen toggles Privacy Mode cleanly on 360px', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pumpAndSettle();

      final privacyBtn = find.byIcon(Icons.visibility_off_outlined);
      expect(privacyBtn, findsOneWidget);
      await tester.tap(privacyBtn);
      await tester.pump();
      expect(find.textContaining('隐私模式已开启'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('SketchBoardScreen exposes shapes, text, eraser, redo, and zoom tools',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        const MaterialApp(home: SketchBoardScreen()),
      );
      await tester.pumpAndSettle();

      expect(find.text('画笔'), findsOneWidget);
      expect(find.text('橡皮'), findsOneWidget);
      expect(find.text('直线'), findsOneWidget);
      expect(find.text('箭头'), findsOneWidget);
      expect(find.byIcon(Icons.redo_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('CollectionsOverviewSheet renders cover grid cleanly on 360px',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: CollectionsOverviewSheet(
                onSelectFilterMode: (_) {},
                onCreateCollection: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('全部收藏'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
