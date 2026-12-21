import 'dart:io';
import 'dart:typed_data';

import 'package:ai_draw_playground/domain/image_utils.dart';
import 'package:ai_draw_playground/models/app_settings.dart';
import 'package:ai_draw_playground/models/cloud_sync_config.dart';
import 'package:ai_draw_playground/models/image_host_config.dart';
import 'package:ai_draw_playground/services/cloud_sync_service.dart';
import 'package:ai_draw_playground/services/image_host_service.dart';
import 'package:ai_draw_playground/state/reference_assets_controller.dart';
import 'package:ai_draw_playground/state/services_provider.dart';
import 'package:ai_draw_playground/storage/image_store.dart';
import 'package:ai_draw_playground/storage/local_database.dart';
import 'package:ai_draw_playground/ui/screens/image_host_settings_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _MockR2Interceptor extends Interceptor {
  final Set<String> existingPaths;
  final List<String> log = [];

  _MockR2Interceptor({Set<String>? existingPaths})
      : existingPaths = existingPaths ?? <String>{};

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final path = options.uri.path;
    log.add('${options.method} $path');
    if (options.method == 'HEAD') {
      final exists = existingPaths.contains(path);
      handler.resolve(
        Response(
          requestOptions: options,
          statusCode: exists ? 200 : 404,
        ),
      );
      return;
    }
    if (options.method == 'PUT') {
      existingPaths.add(path);
      handler.resolve(
        Response(
          requestOptions: options,
          statusCode: 200,
          data: 'OK',
        ),
      );
      return;
    }
    handler.resolve(Response(requestOptions: options, statusCode: 404));
  }
}

class _MemorySyncTransport implements SyncRemoteTransport {
  final Map<String, Uint8List> objects = {};

  @override
  Future<void> ensureBaseDir() async {}

  @override
  Future<Uint8List?> getBytes(String relativeKey, {CancelToken? cancelToken}) async =>
      objects[relativeKey];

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

Uint8List _makePng(int tag) => Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
      0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
      0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82, tag,
    ]);

const _sampleR2Sync = CloudSyncConfig(
  enabled: true,
  protocol: CloudSyncProtocol.s3,
  s3Endpoint: 'https://demo.r2.cloudflarestorage.com',
  s3Bucket: 'my-r2-bucket',
  s3Region: 'auto',
  s3AccessKeyId: 'AKIA_TEST',
  s3SecretAccessKey: 'SECRET_TEST',
  s3Prefix: 'ai-draw-playground',
  s3PathStyle: true,
  s3PublicUrl: 'https://r2.example.com',
);

void main() {
  group('Cloudflare R2 图床直链集成（自动复用同步配置、自定义域、去重与风格库复用）', () {
    test('未配置 R2 时隐藏 Cloudflare R2 选项，配置后自动出现', () {
      expect(
        ImageHostTypes.availableTypes(r2Configured: false),
        isNot(contains(ImageHostTypes.cloudflareR2)),
      );
      expect(
        ImageHostTypes.availableTypes(r2Configured: true).first,
        ImageHostTypes.cloudflareR2,
      );
      expect(_sampleR2Sync.isR2Available, isTrue);
      expect(const CloudSyncConfig().isR2Available, isFalse);
    });

    test('参考图上传至 reference 目录、支持自定义域、本地与远程 HEAD 去重及并发去重', () async {
      final tempDir = Directory.systemTemp.createTempSync('aidraw_r2_host_');
      final db = LocalDatabase(customPath: p.join(tempDir.path, 'test.db'));
      final mock = _MockR2Interceptor();
      final dio = Dio(BaseOptions(validateStatus: (_) => true))
        ..interceptors.add(mock);
      final service = ImageHostService(db: db, dio: dio);

      try {
        final png = _makePng(9);
        final hash = ImageUtils.sha256Hex(png);
        const hostCfg = ImageHostConfig(
          enabled: true,
          type: ImageHostTypes.cloudflareR2,
          baseUrl: 'r2.example.com', // 测试无 https:// 前缀自动补全
        );

        // 并发发起 3 次同图上传 -> 仅执行 1 次 HEAD + 1 次 PUT
        final urls = await Future.wait([
          service.uploadImage(config: hostCfg, bytes: png, cloudSync: _sampleR2Sync),
          service.uploadImage(config: hostCfg, bytes: png, cloudSync: _sampleR2Sync),
          service.uploadImage(config: hostCfg, bytes: png, cloudSync: _sampleR2Sync),
        ]);
        final expectedUrl = 'https://r2.example.com/ai-draw-playground/reference/$hash.png';
        expect(urls, [expectedUrl, expectedUrl, expectedUrl]);
        expect(mock.log.where((e) => e.startsWith('PUT ')).length, 1);
        expect(
          mock.log,
          contains('PUT /my-r2-bucket/ai-draw-playground/reference/$hash.png'),
        );

        // 再次调用直接命中本地缓存（0 网络请求）
        final prevLogLen = mock.log.length;
        final cached = await service.uploadImage(
          config: hostCfg,
          bytes: png,
          cloudSync: _sampleR2Sync,
        );
        expect(cached, expectedUrl);
        expect(mock.log.length, prevLogLen);

        // 清空本地缓存后再次上传 -> 远程 HEAD 命中 200，跳过 PUT 免重复上传
        await service.clearCache();
        final dedupedUrl = await service.uploadImage(
          config: hostCfg,
          bytes: png,
          cloudSync: _sampleR2Sync,
        );
        expect(dedupedUrl, expectedUrl);
        expect(mock.log.where((e) => e.startsWith('PUT ')).length, 1);

        // 未填写自定义域时自动回退 AWS SigV4 预签名直链
        final noDomainSync = _sampleR2Sync.copyWith(s3PublicUrl: '');
        const noDomainHost = ImageHostConfig(
          enabled: true,
          type: ImageHostTypes.cloudflareR2,
          baseUrl: '',
        );
        final presigned = await service.uploadImage(
          config: noDomainHost,
          bytes: png,
          cloudSync: noDomainSync,
        );
        expect(presigned, contains('X-Amz-Algorithm=AWS4-HMAC-SHA256'));
        expect(presigned, contains('X-Amz-Signature='));
      } finally {
        await db.close();
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('风格库图片已上传到 R2 images/ 时直接复用风格库直链，绝不重复上传到 reference/', () async {
      final tempDir = Directory.systemTemp.createTempSync('aidraw_r2_lib_reuse_');
      final db = LocalDatabase(customPath: p.join(tempDir.path, 'test.db'));
      final png = _makePng(42);
      final hash = ImageUtils.sha256Hex(png);
      final syncedPath = '/my-r2-bucket/ai-draw-playground/images/$hash.png';

      // 模拟该风格库图片已在 R2 同步目录中存在
      final mock = _MockR2Interceptor(existingPaths: {syncedPath});
      final dio = Dio(BaseOptions(validateStatus: (_) => true))
        ..interceptors.add(mock);
      final service = ImageHostService(db: db, dio: dio);

      try {
        const hostCfg = ImageHostConfig(
          enabled: true,
          type: ImageHostTypes.cloudflareR2,
          baseUrl: 'https://img.custom-domain.com',
        );

        final url = await service.uploadImage(
          config: hostCfg,
          bytes: png,
          cloudSync: _sampleR2Sync,
          checkSyncedLibraryFirst: true,
          syncedLibraryImageId: '$hash.png',
        );

        expect(url, 'https://img.custom-domain.com/ai-draw-playground/images/$hash.png');
        // 严禁向 reference/ 发起任何 PUT 上传
        expect(mock.log.where((e) => e.startsWith('PUT ')), isEmpty);
        expect(mock.log, contains('HEAD $syncedPath'));
      } finally {
        await db.close();
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('云同步完成后自动将 R2 每张已同步图片的直链持久化保存到本地缓存，后续引用零网络命中', () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('aidraw_r2_sync_cache_');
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
        final lib = await container
            .read(referenceAssetsProvider.notifier)
            .createLibrary(name: '国风厚涂');
        final png = _makePng(77);
        final hash = ImageUtils.sha256Hex(png);
        await container.read(referenceAssetsProvider.notifier).addAssetFromBytes(
              bytes: png,
              name: 'style_ref',
              libraryId: lib.id,
              selectedAsReference: true,
            );

        final transport = _MemorySyncTransport();
        final summary = await container
            .read(cloudSyncServiceProvider)
            .syncWithTransport(
              transport,
              _sampleR2Sync.copyWith(
                syncTasksAndImages: false,
                syncAssetLibraries: true,
                assetSyncMode: AssetSyncMode.all,
              ),
              updateLastSyncAt: false,
            );

        expect(summary.uploadedImages, 1);
        expect(summary.cachedDirectUrls, 1);

        // 用一个不放行任何网络请求的 Dio 验证 ImageHostService 直接从本地 SQLite 零请求命中！
        final mock = _MockR2Interceptor();
        final dio = Dio(BaseOptions(validateStatus: (_) => true))
          ..interceptors.add(mock);
        final hostService = ImageHostService(db: db, dio: dio);
        const hostCfg = ImageHostConfig(
          enabled: true,
          type: ImageHostTypes.cloudflareR2,
          baseUrl: '', // 故意留空，验证自动复用 cloudSync.s3PublicUrl
        );

        final directUrl = await hostService.uploadImage(
          config: hostCfg,
          bytes: png,
          cloudSync: _sampleR2Sync,
          checkSyncedLibraryFirst: true,
        );
        expect(
          directUrl,
          'https://r2.example.com/ai-draw-playground/images/$hash.png',
        );
        // 完全命中同步写入的本地缓存：0 次网络请求！
        expect(mock.log, isEmpty);
      } finally {
        container.dispose();
        await db.close();
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets('ImageHostSettingsScreen 在已配置 R2 时展示 Cloudflare R2 类型与自定义域输入框',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1024, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final tempDir = Directory.systemTemp.createTempSync('aidraw_r2_ui_');
      final db = LocalDatabase(customPath: p.join(tempDir.path, 'ui.db'));
      final container = ProviderContainer(
        overrides: [localDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      });

      // 预设已配置 R2 同步凭据并选中 Cloudflare R2 图床
      await tester.runAsync(
        () => container.read(settingsProvider.notifier).updateSettings(
              AppSettings.defaults().copyWith(
                cloudSync: _sampleR2Sync,
                imageHost: const ImageHostConfig(
                  enabled: true,
                  type: ImageHostTypes.cloudflareR2,
                  baseUrl: 'https://r2.example.com',
                ),
              ),
            ),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: ImageHostSettingsScreen()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 150));

      expect(tester.takeException(), isNull);
      expect(find.text('Cloudflare R2（复用同步配置）'), findsOneWidget);
      expect(find.textContaining('已自动复用多端同步中的 Cloudflare R2'), findsOneWidget);
      expect(find.textContaining('图床独立公开 Bucket'), findsOneWidget);
      expect(find.textContaining('R2 自定义公网域名'), findsOneWidget);
      // R2 模式下无需填写传统图床 Token
      expect(find.text('Token / API Key'), findsNothing);
    });
  });
}
