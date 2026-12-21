import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_draw_playground/domain/tag_autocomplete_engine.dart';
import 'package:ai_draw_playground/models/api_profile.dart';
import 'package:ai_draw_playground/models/app_settings.dart';
import 'package:ai_draw_playground/models/cloud_sync_config.dart';
import 'package:ai_draw_playground/models/image_host_config.dart';
import 'package:ai_draw_playground/models/reference_asset.dart';
import 'package:ai_draw_playground/services/cloud_sync_service.dart';
import 'package:ai_draw_playground/services/tag_autocomplete_service.dart';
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
  Future<Set<String>> listImageNames({CancelToken? cancelToken}) async => {};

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
    await container.read(settingsProvider.notifier).load();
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

CloudSyncConfig _syncCfg({
  String s3Prefix = 'sync',
  bool syncConfigs = true,
  bool syncAssetLibraries = true,
  int? lastSyncAt,
}) =>
    CloudSyncConfig(
      enabled: true,
      protocol: CloudSyncProtocol.s3,
      s3Endpoint: 'https://r2.example.com',
      s3Bucket: 'private-sync',
      s3AccessKeyId: 'ak',
      s3SecretAccessKey: 'sk',
      s3Prefix: s3Prefix,
      syncConfigs: syncConfigs,
      syncTasksAndImages: true,
      syncAssetLibraries: syncAssetLibraries,
      lastSyncAt: lastSyncAt,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Full Cross-Platform Configuration Sync (全平台配置同步)', () {
    test('SettingsNotifier bumps settingsUpdatedAt only on syncable config changes and LWW syncs all AppSettings + tag usage without clobbering newer edits', () async {
      final devA = await _DeviceEnv.create('aidraw_v180_cfgA_');
      final devB = await _DeviceEnv.create('aidraw_v180_cfgB_');
      try {
        final remote = _InMemorySyncTransport();
        final notifierA = devA.container.read(settingsProvider.notifier);
        final notifierB = devB.container.read(settingsProvider.notifier);

        // Changing only cloudSync credentials must NOT bump settingsUpdatedAt
        final cfgA = _syncCfg(s3Prefix: 'devA-prefix');
        final cfgB = _syncCfg(
          s3Prefix: 'devB-prefix',
          // Simulate Device B previously synced tasks much later than Device A's settings edit
          lastSyncAt: DateTime.now().millisecondsSinceEpoch + 999999,
        );
        await notifierA.updateSettings(
          devA.container.read(settingsProvider).copyWith(cloudSync: cfgA),
        );
        expect(devA.container.read(settingsProvider).settingsUpdatedAt, 0);

        await notifierB.updateSettings(
          devB.container.read(settingsProvider).copyWith(cloudSync: cfgB),
        );
        expect(devB.container.read(settingsProvider).settingsUpdatedAt, 0);

        // Device A configures API profile, custom provider, R2 image host, Agent, Theme, Language, TagAutocomplete
        final customProfile = ApiProfile(
          id: 'prof_apimart',
          name: 'APIMart Pro',
          provider: 'openai',
          baseUrl: 'https://api.example.com/v1',
          apiKey: 'sk-sync-secret',
          model: 'gpt-image-1.5',
          selectedModel: 'gpt-image-1.5',
        );
        final customProvider = CustomProviderDefinition.fromJson({
          'id': 'custom_my_gw',
          'name': 'My Gateway',
          'submit': {'url': '/v1/images/generations', 'method': 'POST'},
        });
        await notifierA.updateSettings(
          devA.container.read(settingsProvider).copyWith(
            profiles: [customProfile],
            activeProfileId: customProfile.id,
            customProviders: [customProvider],
            themeMode: ThemeMode.light,
            language: 'en',
            networkAutoRetryCount: 5,
            batchPromptEnabled: true,
            batchConcurrency: 4,
            autoSaveToGallery: true,
            agentApiConfigMode: AgentApiConfigMode.hybrid,
            agentTextProfileId: customProfile.id,
            agentImageProfileId: customProfile.id,
            agentWebSearch: true,
            agentMaxToolRounds: 12,
            imageHost: const ImageHostConfig(
              enabled: true,
              type: ImageHostTypes.cloudflareR2,
              baseUrl: 'https://img.example.com',
              r2Bucket: 'public-img-bucket',
              r2Prefix: 'reference',
              preferUrlOverBase64: true,
            ),
            tagAutocomplete: const TagAutocompleteOptions(
              enabled: true,
              maxResults: 20,
              searchByTranslation: true,
            ),
          ),
        );
        final tsA1 = devA.container.read(settingsProvider).settingsUpdatedAt;
        expect(tsA1, greaterThan(0));

        // Seed tag autocomplete usage counts on both devices
        await devA.db.putKv(
          TagAutocompleteService.usageKvKey,
          jsonEncode({'masterpiece': 12, '1girl': 5}),
        );
        await devB.db.putKv(
          TagAutocompleteService.usageKvKey,
          jsonEncode({'1girl': 9, 'cyberpunk': 4}),
        );

        // Device A pushes to cloud
        await devA.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfgA);

        // Device B syncs (even though Device B had a larger lastSyncAt, its settingsUpdatedAt is 0 < tsA1!)
        final sumB = await devB.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfgB);
        await notifierB.load();
        final settingsB = devB.container.read(settingsProvider);

        expect(sumB.settingsUpdated, isTrue);
        expect(settingsB.activeProfileId, 'prof_apimart');
        expect(settingsB.profiles.single.apiKey, 'sk-sync-secret');
        expect(settingsB.customProviders.single.id, 'custom_my_gw');
        expect(settingsB.themeMode, ThemeMode.light);
        expect(settingsB.language, 'en');
        expect(settingsB.networkAutoRetryCount, 5);
        expect(settingsB.batchPromptEnabled, isTrue);
        expect(settingsB.batchConcurrency, 4);
        expect(settingsB.autoSaveToGallery, isTrue);
        expect(settingsB.agentApiConfigMode, AgentApiConfigMode.hybrid);
        expect(settingsB.agentWebSearch, isTrue);
        expect(settingsB.agentMaxToolRounds, 12);
        expect(settingsB.imageHost.type, ImageHostTypes.cloudflareR2);
        expect(settingsB.imageHost.r2Bucket, 'public-img-bucket');
        expect(settingsB.imageHost.baseUrl, 'https://img.example.com');
        expect(settingsB.tagAutocomplete.maxResults, 20);
        // Device B's own cloudSync config MUST stay preserved
        expect(settingsB.cloudSync.s3Prefix, 'devB-prefix');
        // Timestamp matches tsA1 without false ping-pong bump
        expect(settingsB.settingsUpdatedAt, tsA1);

        // Tag autocomplete usage counts max-merged cleanly
        final mergedUsageB = jsonDecode(
          (await devB.db.getKv(TagAutocompleteService.usageKvKey))!,
        ) as Map<String, dynamic>;
        expect(mergedUsageB['masterpiece'], 12);
        expect(mergedUsageB['1girl'], 9);
        expect(mergedUsageB['cyberpunk'], 4);

        // Now Device B edits a setting locally -> strictly advances timestamp -> syncs -> Device A gets it!
        await notifierB.updateSettings(
          settingsB.copyWith(themeMode: ThemeMode.dark, networkAutoRetryCount: 2),
        );
        final tsB2 = devB.container.read(settingsProvider).settingsUpdatedAt;
        expect(tsB2, greaterThan(tsA1));

        await devB.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfgB);

        final sumA2 = await devA.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfgA);
        await notifierA.load();
        final settingsA2 = devA.container.read(settingsProvider);
        expect(sumA2.settingsUpdated, isTrue);
        expect(settingsA2.themeMode, ThemeMode.dark);
        expect(settingsA2.networkAutoRetryCount, 2);
        expect(settingsA2.cloudSync.s3Prefix, 'devA-prefix');
        expect(settingsA2.settingsUpdatedAt, tsB2);
      } finally {
        await devA.dispose();
        await devB.dispose();
      }
    });

    test('AssetLibrary settings sync completely across platforms (same-ID and same-name), preserve local linkedFolderPath, and honor clearing notes/toggles', () async {
      final win = await _DeviceEnv.create('aidraw_v180_win_');
      final android = await _DeviceEnv.create('aidraw_v180_and_');
      try {
        final remote = _InMemorySyncTransport();
        final cfg = _syncCfg(syncConfigs: true, syncAssetLibraries: true);

        // Windows creates linked-folder library "望朔"
        final winNotifier = win.container.read(referenceAssetsProvider.notifier);
        final winLib = await winNotifier.createLibrary(
          name: '望朔',
          defaultRole: ReferenceImageRole.subject,
          roleNote: '旧备注',
          defaultPromptSuffix: 'old suffix',
          autoSaveGenerated: false,
        );
        // Attach machine-local Windows linkedFolderPath
        await winNotifier.updateLibrary(
          winLib.copyWith(
            linkedFolderPath: r'D:\Photos\Wangshuo',
            updatedAt: 1000,
          ),
        );

        // Android independently creates same-name library "望朔" with DIFFERENT UUID and newer settings
        final andNotifier =
            android.container.read(referenceAssetsProvider.notifier);
        final andLib = await andNotifier.createLibrary(
          name: '望朔',
          defaultRole: ReferenceImageRole.style,
          roleNote: '新角色说明',
          defaultPromptSuffix: 'cinematic lighting',
          autoSaveGenerated: true,
          sourceAlbumName: '相册_望朔',
          syncToAlbum: true,
        );
        expect(andLib.id, isNot(winLib.id));

        // Android syncs first -> pushes newer library settings
        await android.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfg);

        // Windows syncs -> merges same-name library: receives ALL settings while preserving Windows linkedFolderPath!
        await win.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfg);
        await winNotifier.load();

        final winMerged =
            win.container.read(referenceAssetsProvider).libraries.single;
        expect(winMerged.defaultRole, ReferenceImageRole.style);
        expect(winMerged.roleNote, '新角色说明');
        expect(winMerged.defaultPromptSuffix, 'cinematic lighting');
        expect(winMerged.autoSaveGenerated, isTrue);
        expect(winMerged.syncToAlbum, isTrue);
        expect(winMerged.sourceAlbumName, '相册_望朔');
        expect(winMerged.linkedFolderPath, r'D:\Photos\Wangshuo');

        // Verify Android NEVER receives Windows linkedFolderPath
        final remoteManifest = jsonDecode(
          utf8.decode(remote.objects['manifest.json']!),
        ) as Map<String, dynamic>;
        final wireLibs =
            (remoteManifest['assetLibraries'] as List).cast<Map<String, dynamic>>();
        expect(wireLibs.single.containsKey('linkedFolderPath'), isFalse);

        // Now Windows CLEARS roleNote, CLEARS defaultPromptSuffix, and turns OFF autoSaveGenerated & syncToAlbum!
        await winNotifier.updateLibrary(
          winMerged.copyWith(
            defaultRole: ReferenceImageRole.palette,
            clearRoleNote: true,
            clearPromptSuffix: true,
            autoSaveGenerated: false,
            syncToAlbum: false,
          ),
        );

        await win.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfg);

        // Android syncs -> ALL clears and toggle-offs propagate accurately!
        await android.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfg);
        await andNotifier.load();

        final andUpdated =
            android.container.read(referenceAssetsProvider).libraries.single;
        expect(andUpdated.defaultRole, ReferenceImageRole.palette);
        expect(andUpdated.roleNote, isNull);
        expect(andUpdated.defaultPromptSuffix, isNull);
        expect(andUpdated.autoSaveGenerated, isFalse);
        expect(andUpdated.syncToAlbum, isFalse);
        expect(andUpdated.linkedFolderPath, isNull);
      } finally {
        await win.dispose();
        await android.dispose();
      }
    });

    test('syncConfigs=true syncs matching AssetLibrary settings even when syncAssetLibraries=false', () async {
      final devA = await _DeviceEnv.create('aidraw_v180_libOnlyA_');
      final devB = await _DeviceEnv.create('aidraw_v180_libOnlyB_');
      try {
        final remote = _InMemorySyncTransport();
        final cfgFull = _syncCfg(syncConfigs: true, syncAssetLibraries: true);
        final cfgConfigOnly =
            _syncCfg(syncConfigs: true, syncAssetLibraries: false);

        final libA = await devA.container
            .read(referenceAssetsProvider.notifier)
            .createLibrary(
              name: '画风库',
              defaultRole: ReferenceImageRole.style,
              defaultPromptSuffix: 'watercolor v1',
              autoSaveGenerated: false,
            );
        await devA.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfgFull);

        // Dev B gets the library initially
        await devB.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfgFull);
        await devB.container.read(referenceAssetsProvider.notifier).load();

        // Dev A updates the library settings
        await devA.container
            .read(referenceAssetsProvider.notifier)
            .updateLibrary(
              libA.copyWith(
                defaultPromptSuffix: 'watercolor v2',
                autoSaveGenerated: true,
              ),
            );
        await devA.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfgFull);

        // Dev B syncs with syncAssetLibraries=false but syncConfigs=true -> library settings STILL update!
        final sum = await devB.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfgConfigOnly);
        await devB.container.read(referenceAssetsProvider.notifier).load();

        expect(sum.settingsUpdated, isTrue);
        final libB =
            devB.container.read(referenceAssetsProvider).libraries.single;
        expect(libB.defaultPromptSuffix, 'watercolor v2');
        expect(libB.autoSaveGenerated, isTrue);
      } finally {
        await devA.dispose();
        await devB.dispose();
      }
    });

    test('deduplicates local same-name libraries and propagates cross-device same-name library deletions so Phone and PC converge to identical library counts', () async {
      final phone = await _DeviceEnv.create('aidraw_v180_phone_cnt_');
      final pc = await _DeviceEnv.create('aidraw_v180_pc_cnt_');
      try {
        final remote = _InMemorySyncTransport();
        final cfg = _syncCfg(syncConfigs: true, syncAssetLibraries: true);

        // Scenario 1: Phone accidentally has TWO local libraries with the same name ("望朔") + one unique library ("星河")
        final phoneNotifier =
            phone.container.read(referenceAssetsProvider.notifier);
        final pcNotifier = pc.container.read(referenceAssetsProvider.notifier);

        final pDup1 = await phoneNotifier.createLibrary(name: '望朔');
        final pDup2 = await phoneNotifier.createLibrary(name: '望朔');
        await phoneNotifier.createLibrary(name: '星河');
        expect(phone.container.read(referenceAssetsProvider).libraries.length, 3);

        // Put distinct assets into both duplicate libraries -> neither image should be lost after dedup!
        await phoneNotifier.addAssetFromBytes(
          bytes: Uint8List.fromList([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00,
            0x0D, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00,
            0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89,
            0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63,
            0x00, 0x01, 0x00, 0x00, 0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4,
            0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60,
            0x82, 0x01,
          ]),
          mimeType: 'image/png',
          libraryId: pDup1.id,
          name: 'img1',
        );
        await phoneNotifier.addAssetFromBytes(
          bytes: Uint8List.fromList([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00,
            0x0D, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00,
            0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89,
            0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63,
            0x00, 0x01, 0x00, 0x00, 0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4,
            0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60,
            0x82, 0x02,
          ]),
          mimeType: 'image/png',
          libraryId: pDup2.id,
          name: 'img2',
        );

        // Phone syncs -> duplicate local "望朔" collapsed into 1, total = 2 libraries, BOTH assets preserved!
        final phoneSum1 = await phone.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfg);
        await phoneNotifier.load();
        expect(phoneSum1.mergedAssetLibraries, 2);
        expect(phone.container.read(referenceAssetsProvider).libraries.length, 2);
        expect(phone.container.read(referenceAssetsProvider).assets.length, 2);

        // PC syncs -> exact same 2 libraries and 2 assets!
        final pcSum1 = await pc.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfg);
        await pcNotifier.load();
        expect(pcSum1.mergedAssetLibraries, 2);
        expect(pc.container.read(referenceAssetsProvider).libraries.length, 2);
        expect(pc.container.read(referenceAssetsProvider).assets.length, 2);

        // Scenario 2: PC has an independently-created same-name library "待删库" with DIFFERENT UUID than Phone
        final phoneDel = await phoneNotifier.createLibrary(name: '待删库');
        final pcDel = await pcNotifier.createLibrary(name: '待删库');
        expect(pcDel.id, isNot(phoneDel.id));

        // PC deletes "待删库" and syncs -> writes both assetLib:<pcDel.id> and assetLibName:待删库
        await pcNotifier.deleteLibrary(pcDel.id);
        final pcSum2 = await pc.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfg);
        expect(pcSum2.mergedAssetLibraries, 2);

        // Phone syncs -> assetLibName tombstone removes Phone's alias "待删库" too -> BOTH converge to 2!
        final phoneSum2 = await phone.container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(remote, cfg);
        await phoneNotifier.load();
        expect(phoneSum2.mergedAssetLibraries, 2);
        expect(phone.container.read(referenceAssetsProvider).libraries.length, 2);
      } finally {
        await phone.dispose();
        await pc.dispose();
      }
    });

    testWidgets('CloudSyncScreen renders full cross-platform config sync toggle cleanly on 360px viewport', (tester) async {
      final env = await tester.runAsync(
        () => _DeviceEnv.create('aidraw_v180_ui_'),
      );
      try {
        await tester.binding.setSurfaceSize(const Size(360, 780));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: env!.container,
            child: const MaterialApp(
              home: CloudSyncScreen(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.text('全平台配置同步（含 API / 图床 / 资产库设置）'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.runAsync(() => env!.dispose());
      }
    });
  });
}
