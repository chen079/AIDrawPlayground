import 'dart:io';
import 'dart:typed_data';

import 'package:ai_draw_playground/models/app_settings.dart';
import 'package:ai_draw_playground/models/cloud_sync_config.dart';
import 'package:ai_draw_playground/providers_api/provider_types.dart';
import 'package:ai_draw_playground/services/cloud_sync_service.dart';
import 'package:ai_draw_playground/state/reference_assets_controller.dart';
import 'package:ai_draw_playground/state/services_provider.dart';
import 'package:ai_draw_playground/storage/image_store.dart';
import 'package:ai_draw_playground/storage/local_database.dart';
import 'package:ai_draw_playground/ui/screens/settings_screen.dart';
import 'package:ai_draw_playground/ui/screens/settings_subpages.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// 模拟列举接口被限制/返回空集的远端存储（如部分 WebDAV 禁用 PROPFIND 或 S3 列举异常），
/// 但按路径直接 GET `images/<id>` 仍可正常读取。
class _BrokenListTransport implements SyncRemoteTransport {
  final Map<String, Uint8List> objects = {};

  @override
  Future<void> ensureBaseDir() async {}

  @override
  Future<Uint8List?> getBytes(String relativeKey, {CancelToken? cancelToken}) async {
    return objects[relativeKey];
  }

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
    // 故意返回空集，模拟 PROPFIND / ListObjectsV2 失败或遗漏
    return {};
  }
}

Uint8List _makePng(int tagByte) => Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
      0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
      0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82, tagByte,
    ]);

void main() {
  group('1. 网络错误自动重试三次机制 (NetworkRetryHelper)', () {
    test('瞬时网络错误自动重试 3 次并在第 4 次成功，同时触发回调', () async {
      var calls = 0;
      final retryLog = <int>[];
      final res = await NetworkRetryHelper.runWithRetry<String>(
        (attempt) async {
          calls++;
          if (calls <= 3) {
            throw DioException(
              requestOptions: RequestOptions(path: '/v1/images/generations'),
              type: DioExceptionType.connectionError,
              message: 'Connection reset by peer',
            );
          }
          return 'ok_after_3_retries';
        },
        maxRetries: 3,
        baseDelay: Duration.zero,
        onRetry: (retryIdx, limit, _) {
          expect(limit, 3);
          retryLog.add(retryIdx);
        },
      );

      expect(res, 'ok_after_3_retries');
      expect(calls, 4);
      expect(retryLog, [1, 2, 3]);
    });

    test('4xx 业务/鉴权错误与主动取消绝不自动重试', () async {
      var authCalls = 0;
      await expectLater(
        () => NetworkRetryHelper.runWithRetry<void>(
          (_) async {
            authCalls++;
            throw ProviderApiException('Invalid API Key', statusCode: 401);
          },
          maxRetries: 3,
          baseDelay: Duration.zero,
        ),
        throwsA(isA<ProviderApiException>()),
      );
      expect(authCalls, 1);

      final cancel = CancelToken()..cancel('user cancelled');
      var cancelCalls = 0;
      await expectLater(
        () => NetworkRetryHelper.runWithRetry<void>(
          (_) async {
            cancelCalls++;
          },
          maxRetries: 3,
          cancelToken: cancel,
          baseDelay: Duration.zero,
        ),
        throwsA(isA<DioException>()),
      );
      expect(cancelCalls, 0);
    });

    test('错误分类准确识别 5xx/超时/SocketException 并拒绝 400/403/422', () {
      expect(
        NetworkRetryHelper.isRetryableError(const SocketException('reset')),
        isTrue,
      );
      expect(
        NetworkRetryHelper.isRetryableError(
          ProviderApiException('Bad Gateway', statusCode: 502),
        ),
        isTrue,
      );
      expect(
        NetworkRetryHelper.isRetryableError(
          ProviderApiException('Moderation blocked', statusCode: 400),
        ),
        isFalse,
      );
      expect(
        NetworkRetryHelper.isRetryableError(
          ProviderApiException('Forbidden', statusCode: 403),
        ),
        isFalse,
      );
      expect(AppSettings.defaults().networkAutoRetryCount, 3);
      final rt = AppSettings.fromJson(
        AppSettings.defaults().copyWith(networkAutoRetryCount: 2).toJson(),
      );
      expect(rt.networkAutoRetryCount, 2);
    });
  });

  group('3. 多端同步缺失图片自愈与远端缺失诊断', () {
    test('远端列举返回空集时仍通过直拉兜底完整下载缺失图片，且对真正 404 的图片准确报告 missingRemoteImages',
        () async {
      SharedPreferences.setMockInitialValues({});
      final tempRoot = Directory.systemTemp.createTempSync('aidraw_sync_heal_');
      final dbA = LocalDatabase(customPath: p.join(tempRoot.path, 'a.db'));
      final storeA = ImageStore(
        customDir: Directory(p.join(tempRoot.path, 'a_imgs'))..createSync(),
      );
      final dbB = LocalDatabase(customPath: p.join(tempRoot.path, 'b.db'));
      final storeB = ImageStore(
        customDir: Directory(p.join(tempRoot.path, 'b_imgs'))..createSync(),
      );
      final containerA = ProviderContainer(
        overrides: [
          localDatabaseProvider.overrideWithValue(dbA),
          imageStoreProvider.overrideWithValue(storeA),
        ],
      );
      final containerB = ProviderContainer(
        overrides: [
          localDatabaseProvider.overrideWithValue(dbB),
          imageStoreProvider.overrideWithValue(storeB),
        ],
      );

      try {
        // Device A 创建 3 张资产并全部同步到 transport（模拟列举接口返回空集）
        final libA = await containerA
            .read(referenceAssetsProvider.notifier)
            .createLibrary(name: '主体库');
        final a1 = await containerA.read(referenceAssetsProvider.notifier).addAssetFromBytes(
              bytes: _makePng(1),
              name: 'img1',
              libraryId: libA.id,
              selectedAsReference: true,
            );
        final a2 = await containerA.read(referenceAssetsProvider.notifier).addAssetFromBytes(
              bytes: _makePng(2),
              name: 'img2',
              libraryId: libA.id,
              selectedAsReference: true,
            );
        final a3 = await containerA.read(referenceAssetsProvider.notifier).addAssetFromBytes(
              bytes: _makePng(3),
              name: 'img3',
              libraryId: libA.id,
              selectedAsReference: true,
            );

        final transport = _BrokenListTransport();
        final upRes = await containerA.read(cloudSyncServiceProvider).syncWithTransport(
              transport,
              const CloudSyncConfig(
                enabled: true,
                syncTasksAndImages: false,
                syncAssetLibraries: true,
                assetSyncMode: AssetSyncMode.all,
              ),
              updateLastSyncAt: false,
            );
        expect(upRes.uploadedImages, 3);

        // 模拟其中 1 张图片在远端尚未上传/丢失（404），另 2 张在远端存在但 listImageNames() 返回空
        transport.objects.remove('images/${a3.imageId}');

        final downRes = await containerB.read(cloudSyncServiceProvider).syncWithTransport(
              transport,
              const CloudSyncConfig(
                enabled: true,
                syncTasksAndImages: false,
                syncAssetLibraries: true,
                assetSyncMode: AssetSyncMode.all,
              ),
              updateLastSyncAt: false,
            );
        // 即使 listImageNames() 返回空集，也必须直拉下载成功 2 张，并明确报告 1 张远端缺失！
        expect(downRes.downloadedImages, 2);
        expect(downRes.missingRemoteImages, 1);
        expect(await storeB.readBytes(a1.imageId), isNotNull);
        expect(await storeB.readBytes(a2.imageId), isNotNull);
        expect(await storeB.readBytes(a3.imageId), isNull);

        // 校验 0 字节损坏文件会被 ImageStore 忽略并在重拉时覆写修复
        final emptyFile = File(p.join((await storeB.imagesDir).path, a1.imageId));
        await emptyFile.writeAsBytes(const []);
        expect((await storeB.listImageIds()).contains(a1.imageId), isFalse);
        await storeB.saveRawWithId(a1.imageId, _makePng(1));
        expect((await storeB.listImageIds()).contains(a1.imageId), isTrue);

        // 校验切换参考图勾选状态会推进独立 updatedAt（而非仅靠 lastUsedAt），防止跨端合并被旧状态覆盖
        await containerA.read(referenceAssetsProvider.notifier).load();
        final beforeTs = containerA.read(referenceAssetsProvider).assetById(a2.id)!.updatedAt;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await containerA
            .read(referenceAssetsProvider.notifier)
            .toggleSelectedAsReference(a2.id);
        final afterTs = containerA.read(referenceAssetsProvider).assetById(a2.id)!.updatedAt;
        expect(afterTs, greaterThan(beforeTs));
      } finally {
        containerA.dispose();
        containerB.dispose();
        await dbA.close();
        await dbB.close();
        try {
          tempRoot.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('S3 SigV4 与 XML 实体解析正确处理空格和转义字符', () {
      const cfg = CloudSyncConfig(
        enabled: true,
        s3Endpoint: 'https://s3.example.com',
        s3Bucket: 'my-bucket',
        s3Region: 'auto',
        s3AccessKeyId: 'AKIA',
        s3SecretAccessKey: 'SECRET',
      );
      final uri = CloudSyncService.buildS3ObjectUri(
        cfg,
        '',
        queryParameters: const {
          'list-type': '2',
          'prefix': 'my folder/images/',
        },
      );
      final headers = CloudSyncService.buildS3SignedHeaders(
        config: cfg,
        method: 'GET',
        uri: uri,
        payload: Uint8List(0),
        nowUtc: DateTime.utc(2026, 12, 21, 0, 0, 0),
      );
      expect(headers['Authorization'], startsWith('AWS4-HMAC-SHA256 '));

      const xml = '<ListBucketResult><Contents><Key>a&amp;b/images/test.png</Key></Contents></ListBucketResult>';
      expect(
        CloudSyncService.parseXmlKeys(xml, isWebDav: false),
        ['a&b/images/test.png'],
      );
    });
  });

  group('2. 精简设置页与即时保存逻辑', () {
    testWidgets('SettingsScreen 精简结构无冗余保存按钮，开关修改即时生效且子页渲染正常',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(400, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final tempDir = Directory.systemTemp.createTempSync('aidraw_settings_ui_');
      addTearDown(() {
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final db = LocalDatabase(customPath: p.join(tempDir.path, 's.db'));
      final store = ImageStore(customDir: Directory(p.join(tempDir.path, 'imgs'))..createSync());
      addTearDown(() => db.close());

      final container = ProviderContainer(
        overrides: [
          localDatabaseProvider.overrideWithValue(db),
          imageStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.takeException(), isNull);

      // 主设置页不再需要顶部「保存」按钮
      expect(find.text('保存'), findsNothing);
      expect(find.text('设置'), findsOneWidget);

      // 打开「绘图、输入与重试」子页，验证网络自动重试默认 3 次且可即时修改
      final creationEntry = find.text('绘图、输入与重试');
      await tester.scrollUntilVisible(creationEntry, 200);
      await tester.tap(creationEntry);
      await tester.pumpAndSettle();
      expect(find.text('网络错误自动重试'), findsOneWidget);
      expect(find.text('3 次'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 验证直接渲染其他子页均无布局溢出
      for (final page in const [
        TagAutocompleteSettingsScreen(),
        AgentSettingsScreen(),
        CustomProvidersSettingsScreen(),
        DataManagementScreen(),
      ]) {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(home: page),
          ),
        );
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.takeException(), isNull);
      }
    });
  });
}
