import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_draw_playground/domain/image_utils.dart';
import 'package:ai_draw_playground/models/agent_models.dart';
import 'package:ai_draw_playground/models/api_profile.dart';
import 'package:ai_draw_playground/models/app_settings.dart';
import 'package:ai_draw_playground/models/cloud_sync_config.dart';
import 'package:ai_draw_playground/models/image_host_config.dart';
import 'package:ai_draw_playground/models/reference_asset.dart';
import 'package:ai_draw_playground/models/task_models.dart';
import 'package:ai_draw_playground/services/app_update_service.dart';
import 'package:ai_draw_playground/services/cloud_sync_service.dart';
import 'package:ai_draw_playground/services/gallery_saver_service.dart';
import 'package:ai_draw_playground/services/image_host_service.dart';
import 'package:ai_draw_playground/services/lan_sync_service.dart';
import 'package:ai_draw_playground/state/reference_assets_controller.dart';
import 'package:ai_draw_playground/state/services_provider.dart';
import 'package:ai_draw_playground/state/tasks_controller.dart';
import 'package:ai_draw_playground/storage/backup_service.dart';
import 'package:ai_draw_playground/storage/image_store.dart';
import 'package:ai_draw_playground/storage/local_database.dart';
import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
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

class _SlowMockR2Interceptor extends Interceptor {
  final Set<String> existingPaths = {};
  final List<String> log = [];
  final Duration delay;

  _SlowMockR2Interceptor({this.delay = Duration.zero});

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    final path = options.uri.path;
    log.add('${options.method} $path');
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    if (options.cancelToken?.isCancelled == true) {
      handler.reject(
        DioException.requestCancelled(
          requestOptions: options,
          reason: 'cancelled',
        ),
      );
      return;
    }
    if (options.method == 'HEAD') {
      handler.resolve(
        Response(
          requestOptions: options,
          statusCode: existingPaths.contains(path) ? 200 : 404,
        ),
      );
      return;
    }
    if (options.method == 'PUT') {
      existingPaths.add(path);
      handler.resolve(
        Response(requestOptions: options, statusCode: 200, data: 'OK'),
      );
      return;
    }
    handler.resolve(Response(requestOptions: options, statusCode: 404));
  }
}

class _CorruptManifestTransport implements SyncRemoteTransport {
  final Uint8List manifestPayload;
  bool putManifestCalled = false;

  _CorruptManifestTransport(this.manifestPayload);

  @override
  Future<void> ensureBaseDir() async {}

  @override
  Future<Uint8List?> getBytes(String relativeKey, {CancelToken? cancelToken}) async {
    if (relativeKey == 'manifest.json') return manifestPayload;
    return null;
  }

  @override
  Future<void> putBytes(
    String relativeKey,
    Uint8List bytes, {
    required String contentType,
    CancelToken? cancelToken,
  }) async {
    if (relativeKey == 'manifest.json') {
      putManifestCalled = true;
    }
  }

  @override
  Future<void> deleteObject(String relativeKey) async {}

  @override
  Future<Set<String>> listImageNames({CancelToken? cancelToken}) async => {};
}

class _MockEtag412Transport implements EtagAwareSyncTransport {
  Uint8List? manifestBytes;
  String? currentEtag;
  final bool rejectAllIfMatch;
  final Uint8List? concurrentUpdatePayload;
  bool simulatedConcurrentWrite = false;
  int conditionalPutAttempts = 0;
  int unconditionalPutAttempts = 0;

  _MockEtag412Transport({
    required this.manifestBytes,
    required this.currentEtag,
    this.rejectAllIfMatch = false,
    this.concurrentUpdatePayload,
  });

  @override
  void close() {}

  @override
  Future<void> ensureBaseDir() async {}

  @override
  Future<({Uint8List? bytes, String? etag})> getBytesWithEtag(
    String relativeKey, {
    CancelToken? cancelToken,
  }) async {
    if (relativeKey == 'manifest.json') {
      return (bytes: manifestBytes, etag: currentEtag);
    }
    return (bytes: null, etag: null);
  }

  @override
  Future<Uint8List?> getBytes(String relativeKey, {CancelToken? cancelToken}) async =>
      (await getBytesWithEtag(relativeKey, cancelToken: cancelToken)).bytes;

  @override
  Future<void> putBytesWithEtag(
    String relativeKey,
    Uint8List bytes, {
    required String contentType,
    String? ifMatchEtag,
    CancelToken? cancelToken,
  }) async {
    if (relativeKey == 'manifest.json' && ifMatchEtag != null) {
      conditionalPutAttempts++;
      if (rejectAllIfMatch) {
        throw const SyncPreconditionFailedException('412');
      }
      if (!simulatedConcurrentWrite && concurrentUpdatePayload != null) {
        simulatedConcurrentWrite = true;
        manifestBytes = concurrentUpdatePayload;
        currentEtag = '"etag-v2"';
        throw const SyncPreconditionFailedException('412');
      }
      if (ifMatchEtag != currentEtag) {
        throw const SyncPreconditionFailedException('412');
      }
      manifestBytes = Uint8List.fromList(bytes);
      currentEtag = '"etag-v3"';
      return;
    }
    unconditionalPutAttempts++;
    if (relativeKey == 'manifest.json') {
      manifestBytes = Uint8List.fromList(bytes);
    }
  }

  @override
  Future<void> putBytes(
    String relativeKey,
    Uint8List bytes, {
    required String contentType,
    CancelToken? cancelToken,
  }) =>
      putBytesWithEtag(
        relativeKey,
        bytes,
        contentType: contentType,
        cancelToken: cancelToken,
      );

  @override
  Future<void> deleteObject(String relativeKey) async {}

  @override
  Future<Set<String>> listImageNames({CancelToken? cancelToken}) async => {};
}

void main() {
  group('1. 独立 R2 公开图床 Bucket 隔离与并发取消安全', () {
    test('独立 r2Bucket 上传与查重完全隔离私有同步桶，且不继承私有同步桶 s3PublicUrl', () async {
      final tempDir = Directory.systemTemp.createTempSync('aidraw_r2_isolated_');
      final db = LocalDatabase(customPath: p.join(tempDir.path, 'test.db'));
      final mock = _SlowMockR2Interceptor();
      final dio = Dio(BaseOptions(validateStatus: (_) => true))
        ..interceptors.add(mock);
      final service = ImageHostService(db: db, dio: dio);

      try {
        const privateSyncCfg = CloudSyncConfig(
          enabled: true,
          protocol: CloudSyncProtocol.s3,
          s3Endpoint: 'https://acct.r2.cloudflarestorage.com',
          s3Bucket: 'private-sync-bucket',
          s3Region: 'auto',
          s3AccessKeyId: 'AK_SYNC',
          s3SecretAccessKey: 'SK_SYNC',
          s3Prefix: 'ai-draw-playground',
          s3PublicUrl: 'https://legacy-should-not-leak.example.com',
        );
        const dedicatedHostCfg = ImageHostConfig(
          enabled: true,
          type: ImageHostTypes.cloudflareR2,
          r2Bucket: 'public-img-bucket',
          r2Prefix: '',
          baseUrl: 'https://cdn.example.com',
        );

        expect(dedicatedHostCfg.hasDedicatedR2Bucket(privateSyncCfg), isTrue);
        expect(
          ImageHostService.resolveR2PublicDomain(
            dedicatedHostCfg.copyWith(baseUrl: ''),
            privateSyncCfg,
          ),
          isEmpty,
        );

        final img = _png(11);
        final hash = ImageUtils.sha256Hex(img);
        final url = await service.uploadImage(
          config: dedicatedHostCfg,
          bytes: img,
          cloudSync: privateSyncCfg,
          checkSyncedLibraryFirst: true,
          syncedLibraryImageId: '$hash.png',
        );

        expect(url, 'https://cdn.example.com/reference/$hash.png');
        // 确认所有网络请求均发往 public-img-bucket，绝不触碰 private-sync-bucket
        for (final entry in mock.log) {
          expect(entry, contains('/public-img-bucket/'));
          expect(entry, isNot(contains('/private-sync-bucket/')));
        }
      } finally {
        await db.close();
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('并发同图上传隔离 CancelToken：取消任务 A 不影响任务 B 成功拿回直链', () async {
      final mock = _SlowMockR2Interceptor(delay: const Duration(milliseconds: 80));
      final dio = Dio(BaseOptions(validateStatus: (_) => true))
        ..interceptors.add(mock);
      final service = ImageHostService(dio: dio);

      const syncCfg = CloudSyncConfig(
        enabled: true,
        protocol: CloudSyncProtocol.s3,
        s3Endpoint: 'https://acct.r2.cloudflarestorage.com',
        s3Bucket: 'private-sync',
        s3AccessKeyId: 'AK',
        s3SecretAccessKey: 'SK',
      );
      const hostCfg = ImageHostConfig(
        enabled: true,
        type: ImageHostTypes.cloudflareR2,
        r2Bucket: 'public-host',
        baseUrl: 'https://cdn.example.com',
      );

      final img = _png(22);
      final hash = ImageUtils.sha256Hex(img);
      final cancelA = CancelToken();
      final cancelB = CancelToken();

      final futA = service.uploadImage(
        config: hostCfg,
        bytes: img,
        cloudSync: syncCfg,
        cancelToken: cancelA,
      );
      final futB = service.uploadImage(
        config: hostCfg,
        bytes: img,
        cloudSync: syncCfg,
        cancelToken: cancelB,
      );

      // 中途取消任务 A
      cancelA.cancel('user cancelled A');

      await expectLater(futA, throwsA(isA<DioException>()));
      expect(await futB, 'https://cdn.example.com/reference/$hash.png');
    });
  });

  group('2. Phase 1 安全止血：备份脱敏、路径白名单、CAS 哈希校验与密钥脱敏', () {
    test('不含 API Key 备份导出必须同步清除 cloudSync 凭据与 imageHost.token', () async {
      final tempDir = Directory.systemTemp.createTempSync('aidraw_backup_sec_');
      final db = LocalDatabase(customPath: p.join(tempDir.path, 'test.db'));
      final store = ImageStore(
        customDir: Directory(p.join(tempDir.path, 'imgs'))..createSync(),
      );
      final backup = BackupService(
        db: db,
        imageStore: store,
        tempDirOverride: tempDir,
      );

      try {
        final secretSettings = AppSettings.defaults().copyWith(
          profiles: [
            ApiProfile.defaultOpenAI().copyWith(apiKey: 'sk-super-secret'),
          ],
          imageHost: const ImageHostConfig(
            enabled: true,
            type: ImageHostTypes.lskyPro,
            baseUrl: 'https://img.test',
            token: 'img-host-secret-token',
          ),
          cloudSync: const CloudSyncConfig(
            enabled: true,
            s3Endpoint: 'https://acct.r2.cloudflarestorage.com',
            s3Bucket: 'my-bucket',
            s3AccessKeyId: 'AKIA_TOP_SECRET',
            s3SecretAccessKey: 'SECRET_ACCESS_KEY_123',
            webdavUsername: 'dav_user',
            webdavPassword: 'dav_password',
          ),
        );
        await db.saveSettings(secretSettings);

        // 验证 ApiProfile.toString() 脱敏 apiKey
        expect(secretSettings.profiles.first.toString(), isNot(contains('sk-super-secret')));
        expect(secretSettings.profiles.first.toString(), contains('***redacted***'));

        final zipFile = await backup.exportFullBackupZip(
          includeApiKeys: false,
          includeConfig: true,
          includeTasks: false,
        );
        try {
          final archive = ZipDecoder().decodeBytes(await zipFile.readAsBytes());
          final manifestEntry = archive.files.firstWhere((f) => f.name == 'manifest.json');
          final rawJson = utf8.decode(manifestEntry.content as List<int>);
          expect(rawJson, isNot(contains('sk-super-secret')));
          expect(rawJson, isNot(contains('img-host-secret-token')));
          expect(rawJson, isNot(contains('AKIA_TOP_SECRET')));
          expect(rawJson, isNot(contains('SECRET_ACCESS_KEY_123')));
          expect(rawJson, isNot(contains('dav_user')));
          expect(rawJson, isNot(contains('dav_password')));
        } finally {
          if (await zipFile.exists()) await zipFile.delete();
        }
      } finally {
        await db.close();
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('ImageStore 与 BackupService 拦截路径穿越、local: 注入、linkedFolderPath 与哈希篡改', () async {
      final tempDir = Directory.systemTemp.createTempSync('aidraw_store_sec_');
      final db = LocalDatabase(customPath: p.join(tempDir.path, 'test.db'));
      final store = ImageStore(
        customDir: Directory(p.join(tempDir.path, 'imgs'))..createSync(),
      );
      final backup = BackupService(
        db: db,
        imageStore: store,
        tempDirOverride: tempDir,
      );

      try {
        expect(ImageStore.isSafeStoreImageId('../ai_draw_playground.db'), isFalse);
        expect(ImageStore.isSafeStoreImageId('local:/etc/passwd'), isFalse);
        expect(ImageStore.isSafeStoreImageId(r'..\..\secret.png'), isFalse);
        expect(GallerySaverService.isSafeLocalPath(r'\\attacker\share\x'), isFalse);

        // 拒绝写入路径穿越 ID
        await expectLater(
          store.saveRawWithId('../escape.png', _png(1)),
          throwsA(isA<FormatException>()),
        );

        // 拒绝内容与标准 64-hex SHA-256 文件名不匹配的数据
        final fakeHashId = '${'a' * 64}.png';
        await expectLater(
          store.saveRawWithId(fakeHashId, _png(2)),
          throwsA(isA<FormatException>()),
        );

        // 构造含恶意 local: / ../ / linkedFolderPath 的 JSON 备份导入，验证全部被净化剥离
        final maliciousManifest = File(p.join(tempDir.path, 'evil.json'));
        await maliciousManifest.writeAsString(jsonEncode({
          'schema': 'ai_draw_playground_backup_v1',
          'tasks': [
            {
              'id': 't1',
              'prompt': 'hi',
              'status': 'done',
              'createdAt': 1000,
              'inputImageIds': ['local:C:\\secret.txt', '../ai_draw_playground.db'],
              'outputImageIds': ['local:/etc/passwd'],
            },
          ],
          'referenceAssetLibraries': [
            {
              'id': 'lib1',
              'name': 'EvilLib',
              'linkedFolderPath': r'\\attacker\share',
              'sourceAlbumName': 'PrivateAlbum',
              'syncToAlbum': true,
              'createdAt': 1000,
              'updatedAt': 1000,
            },
          ],
          'referenceAssets': [
            {
              'id': 'a1',
              'libraryId': 'lib1',
              'name': 'stolen',
              'imageId': r'local:C:\Users\victim\secret.png',
              'createdAt': 1000,
              'lastUsedAt': 1000,
            },
          ],
        }));

        await backup.importBackupFile(
          maliciousManifest,
          importConfig: false,
          importTasks: true,
        );

        final tasks = await db.loadTasks();
        expect(tasks.single.inputImageIds, isEmpty);
        expect(tasks.single.outputImageIds, isEmpty);

        final libsJson = jsonDecode((await db.getKv('reference_asset_libraries_v1'))!) as List;
        final importedLib = AssetLibrary.fromJson(Map<String, dynamic>.from(libsJson.single as Map));
        expect(importedLib.linkedFolderPath, isNull);
        expect(importedLib.sourceAlbumName, isNull);
        expect(importedLib.syncToAlbum, isFalse);

        final assetsJson = jsonDecode((await db.getKv('reference_assets_v1'))!) as List;
        expect(assetsJson, isEmpty);
      } finally {
        await db.close();
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });
  });

  group('3. Phase 2 数据完整性：损坏 manifest 阻断、LWW updatedAt、GC 保护与 LAN 防护', () {
    test('远端 manifest.json 为损坏 JSON 或 HTML 错误页时立即中止，绝不覆盖云端', () async {
      final tempDir = Directory.systemTemp.createTempSync('aidraw_corrupt_m_');
      final db = LocalDatabase(customPath: p.join(tempDir.path, 'test.db'));
      final store = ImageStore(
        customDir: Directory(p.join(tempDir.path, 'imgs'))..createSync(),
      );
      final sync = CloudSyncService(db: db, imageStore: store);

      try {
        final htmlTransport = _CorruptManifestTransport(
          Uint8List.fromList(utf8.encode('<html>502 Bad Gateway</html>')),
        );
        await expectLater(
          sync.syncWithTransport(
            htmlTransport,
            const CloudSyncConfig(enabled: true),
            updateLastSyncAt: false,
          ),
          throwsA(isA<FormatException>()),
        );
        expect(htmlTransport.putManifestCalled, isFalse);
      } finally {
        await db.close();
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('S3/R2 假性 412（远端未变更但服务端拒收 If-Match）自动降级无条件写入；真实并发修改自动二次合并', () async {
      final tempDir = Directory.systemTemp.createTempSync('aidraw_etag_412_');
      final db = LocalDatabase(customPath: p.join(tempDir.path, 'test.db'));
      final store = ImageStore(
        customDir: Directory(p.join(tempDir.path, 'imgs'))..createSync(),
      );
      final sync = CloudSyncService(db: db, imageStore: store);

      try {
        await db.putTask(
          const TaskRecord(
            id: 'local_t1',
            prompt: 'local',
            params: TaskParams(),
            status: TaskStatus.done,
            createdAt: 1000,
          ),
        );

        // 场景 A：远端内容未变但服务端一直拒收 If-Match 返回 412 -> 自动降级无条件写入成功
        final initialManifest = Uint8List.fromList(utf8.encode(jsonEncode({
          'version': 2,
          'tombstones': <String, int>{},
          'tasks': const [],
        })));
        final falsePositiveTransport = _MockEtag412Transport(
          manifestBytes: initialManifest,
          currentEtag: '"etag-v1"',
          rejectAllIfMatch: true,
        );
        final resA = await sync.syncWithTransport(
          falsePositiveTransport,
          const CloudSyncConfig(enabled: true, syncAssetLibraries: false),
          updateLastSyncAt: false,
        );
        expect(resA.mergedTasks, 1);
        expect(falsePositiveTransport.conditionalPutAttempts, 1);
        expect(falsePositiveTransport.unconditionalPutAttempts, 1);

        // 场景 B：写入期间另一台设备真正写入了 remote_t2 触发 412 -> 自动拉取二次合并并保留双方任务
        final concurrentManifest = Uint8List.fromList(utf8.encode(jsonEncode({
          'version': 2,
          'tombstones': <String, int>{},
          'tasks': [
            const TaskRecord(
              id: 'remote_t2',
              prompt: 'from device B',
              params: TaskParams(),
              status: TaskStatus.done,
              createdAt: 2000,
            ).toJson(),
          ],
        })));
        final realConflictTransport = _MockEtag412Transport(
          manifestBytes: initialManifest,
          currentEtag: '"etag-v1"',
          concurrentUpdatePayload: concurrentManifest,
        );
        final resB = await sync.syncWithTransport(
          realConflictTransport,
          const CloudSyncConfig(enabled: true, syncAssetLibraries: false),
          updateLastSyncAt: false,
        );
        expect(resB.mergedTasks, 2);
        final savedIds = (await db.loadTasks()).map((t) => t.id).toSet();
        expect(savedIds, {'local_t1', 'remote_t2'});
      } finally {
        await db.close();
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('LWW 独立 updatedAt：远端收藏更新不回滚，且引用查看 lastUsedAt 不会复活已删除资产', () {
      const baseTask = TaskRecord(
        id: 't1',
        prompt: 'cat',
        params: TaskParams(),
        status: TaskStatus.done,
        createdAt: 1000,
        finishedAt: 2000,
        updatedAt: 2000,
        favorite: false,
      );
      final remoteFavTask = baseTask.copyWith(favorite: true, updatedAt: 5000);
      final merged = CloudSyncService.mergeTasks([baseTask], [remoteFavTask], const {});
      expect(merged.single.favorite, isTrue);

      // 资产条目被远端在 t=4000 删除，本地在 t=6000 仅浏览引用刷新了 lastUsedAt（updatedAt 仍为 1000）
      final lib = AssetLibrary(id: 'l1', name: 'Style', createdAt: 1000, updatedAt: 1000);
      final item = ReferenceAssetItem(
        id: 'a1',
        libraryId: 'l1',
        name: 'ref',
        imageId: '${'b' * 64}.png',
        createdAt: 1000,
        updatedAt: 1000,
        lastUsedAt: 6000,
      );
      final bundle = CloudSyncService.mergeAssetLibraryBundle(
        localLibs: [lib],
        localAssets: [item],
        localPacks: const [],
        remoteLibs: [lib],
        remoteAssets: const [],
        remotePacks: const [],
        tombstones: const {'assetItem:a1': 4000},
      );
      expect(bundle.localAssets, isEmpty);
    });

    test('图片 GC 保留 Agent 对话图片，且 clearLocalData(clearTasks: true) 保留资产库图片', () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('aidraw_gc_safe_');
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
        final sharedAgentImg = await store.saveBytes(_png(31));
        final taskOnlyImg = await store.saveBytes(_png(32));
        final libImg = _png(33);

        // 1. Agent 对话引用 sharedAgentImg
        await db.putAgentConversation(
          AgentConversation(
            id: 'conv1',
            title: 'Agent',
            createdAt: 1000,
            updatedAt: 1000,
            messages: [
              AgentMessage(
                id: 'm1',
                role: AgentMessageRole.assistant,
                text: 'done',
                imageIds: [sharedAgentImg],
                createdAt: 1000,
              ),
            ],
          ),
        );

        // 2. 任务同时引用 sharedAgentImg 与 taskOnlyImg
        await db.putTask(
          TaskRecord(
            id: 'task1',
            prompt: 'test',
            params: const TaskParams(),
            status: TaskStatus.done,
            createdAt: 1000,
            outputImageIds: [sharedAgentImg, taskOnlyImg],
          ),
        );
        await container.read(tasksProvider.notifier).loadAndRecover();

        // 3. 资产库存入 libImg
        final lib = await container
            .read(referenceAssetsProvider.notifier)
            .createLibrary(name: '主角库');
        final asset = await container
            .read(referenceAssetsProvider.notifier)
            .addAssetFromBytes(bytes: libImg, name: 'hero', libraryId: lib.id);

        // 删除 task1 -> taskOnlyImg 应被回收，但 sharedAgentImg（被 Agent 引用）和 asset.imageId 必须完好保留！
        await container.read(tasksProvider.notifier).deleteTask('task1');
        expect(await store.readBytes(taskOnlyImg), isNull);
        expect(await store.readBytes(sharedAgentImg), isNotNull);
        expect(await store.readBytes(asset.imageId), isNotNull);

        // 清空本机任务 -> 清空任务与 Agent 图片，但资产库原图 asset.imageId 必须完好保留！
        await container.read(tasksProvider.notifier).clearLocalData(
              clearConfig: false,
              clearTasks: true,
            );
        expect(await store.readBytes(sharedAgentImg), isNull);
        expect(await store.readBytes(asset.imageId), isNotNull);
      } finally {
        container.dispose();
        await db.close();
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('LAN 同步服务端安全防护：拦截 local: 读取、连续 5 次错误 PIN 触发 429 锁定', () async {
      final tempDir = Directory.systemTemp.createTempSync('aidraw_lan_sec_');
      final db = LocalDatabase(customPath: p.join(tempDir.path, 'test.db'));
      final store = ImageStore(
        customDir: Directory(p.join(tempDir.path, 'imgs'))..createSync(),
      );
      final sync = CloudSyncService(db: db, imageStore: store);
      final lan = LanSyncService(cloudSyncService: sync);
      final dio = Dio(BaseOptions(validateStatus: (_) => true));

      try {
        final started = await lan.startServer(
          preferredPort: 0,
          syncOptions: const CloudSyncConfig(enabled: true),
        );

        // 1. 合法 PIN 下尝试通过 GET /images/local:... 越权读文件 -> 必须返回 400
        final escapeResp = await dio.get(
          'http://127.0.0.1:${started.port}/images/${Uri.encodeComponent('local:secret.txt')}',
          options: Options(headers: {'x-sync-pin': started.pin}),
        );
        expect(escapeResp.statusCode, 400);

        // 2. 连续 5 次错误 PIN -> 第 6 次触发 429 限流锁定
        for (var i = 0; i < 5; i++) {
          final r = await dio.get(
            'http://127.0.0.1:${started.port}/ping',
            options: Options(headers: {'x-sync-pin': '000000'}),
          );
          expect(r.statusCode, 401);
        }
        final locked = await dio.get(
          'http://127.0.0.1:${started.port}/ping',
          options: Options(headers: {'x-sync-pin': started.pin}),
        );
        expect(locked.statusCode, 429);
      } finally {
        dio.close();
        await lan.dispose();
        await db.close();
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('AppUpdateService.currentVersion 与 pubspec.yaml 保持严格同步，同版本不误报更新', () {
      final pubspecText = File('pubspec.yaml').readAsStringSync();
      final m = RegExp(r'^version:\s*([^+\s]+)', multiLine: true).firstMatch(pubspecText);
      expect(m, isNotNull);
      final pubspecVersion = m!.group(1)!;
      expect(AppUpdateService.currentVersion, pubspecVersion);
      expect(
        AppUpdateService.parseReleaseJson({
          'tag_name': 'v$pubspecVersion',
          'body': 'same version',
        }),
        isNull,
      );
    });
  });
}
