import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';

import '../domain/image_utils.dart';
import '../models/cloud_sync_config.dart';
import '../models/image_host_config.dart';
import '../providers_api/provider_types.dart';
import '../storage/image_store.dart';
import '../storage/local_database.dart';
import 'cloud_sync_service.dart';

/// 图床上传服务：将本地参考图或成品图上传至 Cloudflare R2 / Lsky Pro / Chevereto / SM.MS / ImgBB / EasyImages / CF-ImgBed / 自定义图床获取公网直链
/// 支持内存 + SQLite 持久化缓存（按 图床指纹 + 图片 SHA-256 去重），并发上传去重，以及 Cloudflare R2 风格库已同步直链自动复用。
class ImageHostService {
  final LocalDatabase? db;
  final Dio? _customDio;

  /// 内存热缓存：`<configFingerprint>:<sha256>` -> `https://...`
  final Map<String, String> _urlCache = {};

  /// 并发同图上传去重表：同一张图同时发起多次引用/批量生图时仅检查/上传一次，且隔离各调用方的 CancelToken
  final Map<String, _InFlightUpload> _inFlightUploads = {};

  ImageHostService({this.db, Dio? dio}) : _customDio = dio;

  /// 解析实际用于图床上传的 R2 目标配置：
  /// 若用户配置了独立公开图床 Bucket（`config.r2Bucket`），则与私有同步桶完全隔离（避免公开同步桶暴露 manifest.json）
  static CloudSyncConfig resolveR2TargetConfig(
    ImageHostConfig config,
    CloudSyncConfig cloudSync,
  ) {
    final dedicatedBucket = config.r2Bucket.trim();
    if (dedicatedBucket.isNotEmpty &&
        dedicatedBucket != cloudSync.s3Bucket.trim()) {
      return cloudSync.copyWith(
        s3Bucket: dedicatedBucket,
        s3Prefix: config.r2Prefix.trim(),
        s3PublicUrl: config.baseUrl.trim(),
      );
    }
    if (config.r2Prefix.trim().isNotEmpty) {
      return cloudSync.copyWith(s3Prefix: config.r2Prefix.trim());
    }
    return cloudSync;
  }

  /// 规范化 R2 自定义公网域名：
  /// - 使用独立公开图床桶时：仅读取图床设置中的域名，不继承私有同步桶的 s3PublicUrl；
  /// - 兼容旧同桶模式：优先图床设置中填写的域名，其次复用多端同步里的 s3PublicUrl。
  static String resolveR2PublicDomain(
    ImageHostConfig config,
    CloudSyncConfig? cloudSync,
  ) {
    var raw = config.baseUrl.trim();
    if (raw.isEmpty &&
        cloudSync != null &&
        !config.hasDedicatedR2Bucket(cloudSync)) {
      raw = cloudSync.s3PublicUrl.trim();
    }
    raw = raw.replaceAll(RegExp(r'/+$'), '');
    if (raw.isEmpty) return '';
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      raw = 'https://$raw';
    }
    return raw;
  }

  /// 构造统一的 R2 直链缓存键（供 ImageHostService 与 CloudSyncService 共享，确保同步缓存可 100% 命中）
  static String buildR2CacheKey({
    required CloudSyncConfig cloudSync,
    required String publicDomain,
    required String sha256Hex,
  }) {
    final normEndpoint =
        cloudSync.s3Endpoint.trim().replaceAll(RegExp(r'/+$'), '').toLowerCase();
    final normBucket = cloudSync.s3Bucket.trim();
    final normPrefix =
        cloudSync.s3Prefix.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    var normPublic = publicDomain.trim().replaceAll(RegExp(r'/+$'), '');
    if (normPublic.isNotEmpty &&
        !normPublic.startsWith('http://') &&
        !normPublic.startsWith('https://')) {
      normPublic = 'https://$normPublic';
    }
    return '${ImageHostTypes.cloudflareR2}|$normEndpoint|$normBucket|$normPrefix|$normPublic|${sha256Hex.toLowerCase()}';
  }

  String buildCacheKey(
    ImageHostConfig config,
    Uint8List bytes, {
    CloudSyncConfig? cloudSync,
  }) {
    final hash = ImageUtils.sha256Hex(bytes);
    if (config.type == ImageHostTypes.cloudflareR2 && cloudSync != null) {
      final target = resolveR2TargetConfig(config, cloudSync);
      final publicDomain = resolveR2PublicDomain(config, cloudSync);
      return buildR2CacheKey(
        cloudSync: target,
        publicDomain: publicDomain,
        sha256Hex: hash,
      );
    }
    return '${config.type}|${config.baseUrl.trim()}|${config.strategyId.trim()}|$hash';
  }

  /// 同步完成后可预热内存热缓存，避免重新查库
  void primeCacheEntries(Map<String, String> entries) {
    _urlCache.addAll(entries);
  }

  /// 清空内存热缓存（不删 SQLite 持久化记录），供云同步写入新直链后即时生效
  void invalidateMemoryCache() {
    _urlCache.clear();
  }

  Future<int> cachedUrlCount() async {
    if (db != null) {
      return db!.countHostedImageUrls();
    }
    return _urlCache.length;
  }

  Future<int> clearCache() async {
    final memCount = _urlCache.length;
    _urlCache.clear();
    if (db != null) {
      return db!.clearHostedImageUrls();
    }
    return memCount;
  }

  /// 计算实际上传端点（支持用户仅填域名，也支持直接填完整上传路径）
  static String resolveUploadEndpoint(
    ImageHostConfig config, {
    CloudSyncConfig? cloudSync,
  }) {
    if (config.type == ImageHostTypes.cloudflareR2) {
      if (cloudSync == null ||
          cloudSync.protocol != CloudSyncProtocol.s3 ||
          cloudSync.s3Endpoint.trim().isEmpty ||
          cloudSync.s3AccessKeyId.trim().isEmpty ||
          cloudSync.s3SecretAccessKey.trim().isEmpty ||
          (config.r2Bucket.trim().isEmpty &&
              cloudSync.s3Bucket.trim().isEmpty)) {
        throw ProviderApiException('请先在「设置 → 多端同步」中配置 Cloudflare R2');
      }
      final target = resolveR2TargetConfig(config, cloudSync);
      final refKey =
          CloudSyncService.buildS3FullKey(target, 'reference/<sha256>.png');
      final publicDomain = resolveR2PublicDomain(config, cloudSync);
      if (publicDomain.isNotEmpty) {
        return CloudSyncService.buildR2PublicObjectUrl(
          publicDomain: publicDomain,
          objectKey: refKey,
        );
      }
      return CloudSyncService.buildS3ObjectUri(target, refKey).toString();
    }

    var base = config.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) {
      base = ImageHostTypes.defaultBaseUrl(config.type);
    }
    if (base.isEmpty) {
      throw ProviderApiException('请先填写图床 API 地址');
    }
    if (!base.startsWith('http://') && !base.startsWith('https://')) {
      base = 'https://$base';
    }

    switch (config.type) {
      case ImageHostTypes.lskyPro:
        if (base.endsWith('/upload')) return base;
        if (base.endsWith('/api/v1')) return '$base/upload';
        return '$base/api/v1/upload';

      case ImageHostTypes.chevereto:
        if (base.endsWith('/upload')) return base;
        if (base.endsWith('/api/1')) return '$base/upload';
        return '$base/api/1/upload';

      case ImageHostTypes.smms:
        return base.endsWith('/upload') ? base : 'https://sm.ms/api/v2/upload';

      case ImageHostTypes.imgbb:
        return base.endsWith('/upload') ? base : 'https://api.imgbb.com/1/upload';

      case ImageHostTypes.easyImages:
        if (base.endsWith('.php')) return base;
        return '$base/api/index.php';

      case ImageHostTypes.cfImgBed:
        final endpoint = base.endsWith('/upload') ? base : '$base/upload';
        final token = config.token.trim();
        if (token.isEmpty || endpoint.contains('authCode=')) return endpoint;
        final sep = endpoint.contains('?') ? '&' : '?';
        return '$endpoint${sep}authCode=${Uri.encodeQueryComponent(token)}';

      case ImageHostTypes.custom:
      default:
        return base;
    }
  }

  /// 从各图床响应中解析图片直链
  static String? extractDirectUrl(
    ImageHostConfig config,
    dynamic payload,
    String endpointUrl,
  ) {
    dynamic data = payload;
    if (data is String) {
      try {
        data = jsonDecode(data);
      } catch (_) {
        final trimmed = data.trim();
        if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
          return trimmed;
        }
        return null;
      }
    }

    final candidatePaths = <String>[
      if (config.type == ImageHostTypes.custom &&
          config.customResponseUrlPath.trim().isNotEmpty)
        config.customResponseUrlPath.trim(),
      ImageHostTypes.defaultResponseUrlPath(config.type),
      // 常见图床兼容兜底路径
      'data.links.url',
      'data.url',
      'image.url',
      'images', // SM.MS 重复上传返回
      'url',
      '0.src',
      'data.src',
    ];

    for (final path in candidatePaths) {
      final value = ProviderHttpHelper.getByPath(data, path);
      if (value is String && value.trim().isNotEmpty) {
        final raw = value.trim();
        if (raw.startsWith('http://') || raw.startsWith('https://')) {
          return raw;
        }
        if (raw.startsWith('/')) {
          final uri = Uri.tryParse(endpointUrl);
          if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
            return '${uri.origin}$raw';
          }
        }
      }
    }
    return null;
  }

  /// 上传图片字节并返回直链 URL（自动命中内存 + SQLite 持久化缓存、并发去重；
  /// 若类型为 Cloudflare R2：优先复用风格库已上传至 R2 `images/` 的直链，否则按 SHA-256 去重上传到 `reference/` 文件夹）
  Future<String> uploadImage({
    required ImageHostConfig config,
    required Uint8List bytes,
    String? mimeType,
    CloudSyncConfig? cloudSync,
    bool checkSyncedLibraryFirst = false,
    String? syncedLibraryImageId,
    CancelToken? cancelToken,
    bool bypassCache = false,
  }) async {
    final key = buildCacheKey(config, bytes, cloudSync: cloudSync);
    final isR2 = config.type == ImageHostTypes.cloudflareR2;
    final hasPermanentUrl =
        !isR2 || resolveR2PublicDomain(config, cloudSync).isNotEmpty;

    if (!bypassCache && hasPermanentUrl) {
      final memHit = _urlCache[key];
      if (memHit != null && memHit.isNotEmpty) return memHit;
      if (db != null) {
        final diskHit = await db!.getHostedImageUrl(key);
        if (diskHit != null && diskHit.isNotEmpty) {
          _urlCache[key] = diskHit;
          return diskHit;
        }
      }
    }

    // 同一张图在并发批量提交或重复挂载时复用同一个在途请求，且隔离各调用方的 CancelToken
    if (!bypassCache) {
      final existingFlight = _inFlightUploads[key];
      if (existingFlight != null) {
        return existingFlight.wait(cancelToken);
      }
    }

    if (bypassCache) {
      return isR2
          ? _uploadToCloudflareR2(
              config: config,
              cloudSync: cloudSync,
              bytes: bytes,
              mimeType: mimeType,
              cacheKey: key,
              checkSyncedLibraryFirst: checkSyncedLibraryFirst,
              syncedLibraryImageId: syncedLibraryImageId,
              cancelToken: cancelToken,
              bypassCache: true,
            )
          : _uploadToHttpImageHost(
              config: config,
              bytes: bytes,
              mimeType: mimeType,
              cacheKey: key,
              cancelToken: cancelToken,
              bypassCache: true,
            );
    }

    final flight = _InFlightUpload();
    _inFlightUploads[key] = flight;
    final waitFuture = flight.wait(cancelToken);

    () async {
      try {
        final result = isR2
            ? await _uploadToCloudflareR2(
                config: config,
                cloudSync: cloudSync,
                bytes: bytes,
                mimeType: mimeType,
                cacheKey: key,
                checkSyncedLibraryFirst: checkSyncedLibraryFirst,
                syncedLibraryImageId: syncedLibraryImageId,
                cancelToken: flight.innerCancel,
                bypassCache: false,
              )
            : await _uploadToHttpImageHost(
                config: config,
                bytes: bytes,
                mimeType: mimeType,
                cacheKey: key,
                cancelToken: flight.innerCancel,
                bypassCache: false,
              );
        if (!flight.completer.isCompleted) {
          flight.completer.complete(result);
        }
      } catch (e, st) {
        if (!flight.completer.isCompleted) {
          flight.completer.completeError(e, st);
        }
      } finally {
        if (identical(_inFlightUploads[key], flight)) {
          _inFlightUploads.remove(key);
        }
      }
    }();

    return waitFuture;
  }

  Future<bool> _s3ObjectExists({
    required Dio dio,
    required CloudSyncConfig cloudSync,
    required String fullObjectKey,
    CancelToken? cancelToken,
  }) async {
    final uri = CloudSyncService.buildS3ObjectUri(cloudSync, fullObjectKey);
    final headers = CloudSyncService.buildS3SignedHeaders(
      config: cloudSync,
      method: 'HEAD',
      uri: uri,
      payload: Uint8List(0),
    );
    final resp = await dio.headUri(
      uri,
      cancelToken: cancelToken,
      options: Options(headers: headers),
    );
    final code = resp.statusCode ?? 0;
    return code >= 200 && code < 300;
  }

  String _resolveR2AccessUrl({
    required CloudSyncConfig cloudSync,
    required String publicDomain,
    required String fullObjectKey,
  }) {
    if (publicDomain.isNotEmpty) {
      return CloudSyncService.buildR2PublicObjectUrl(
        publicDomain: publicDomain,
        objectKey: fullObjectKey,
      );
    }
    return CloudSyncService.buildS3PresignedGetUri(
      config: cloudSync,
      objectKey: fullObjectKey,
    ).toString();
  }

  Future<String> _uploadToCloudflareR2({
    required ImageHostConfig config,
    required CloudSyncConfig? cloudSync,
    required Uint8List bytes,
    required String? mimeType,
    required String cacheKey,
    required bool checkSyncedLibraryFirst,
    required String? syncedLibraryImageId,
    CancelToken? cancelToken,
    required bool bypassCache,
  }) async {
    if (cloudSync == null ||
        cloudSync.protocol != CloudSyncProtocol.s3 ||
        cloudSync.s3Endpoint.trim().isEmpty ||
        cloudSync.s3AccessKeyId.trim().isEmpty ||
        cloudSync.s3SecretAccessKey.trim().isEmpty ||
        (config.r2Bucket.trim().isEmpty && cloudSync.s3Bucket.trim().isEmpty)) {
      throw ProviderApiException(
        '未检测到可用的 Cloudflare R2 凭据，请先在「设置 → 多端同步」中填写 R2 Endpoint 与密钥，并在图床设置中填写独立公开 Bucket',
      );
    }

    final targetConfig = resolveR2TargetConfig(config, cloudSync);
    final dio = _customDio ?? ProviderHttpHelper.createDio(60);
    final ownsDio = _customDio == null;
    try {
      final detectedMime = ImageUtils.detectMimeFromBytes(
        bytes,
        fallback: mimeType ?? 'image/png',
      );
      final ext = ImageUtils.extensionFromMime(detectedMime);
      final hash = ImageUtils.sha256Hex(bytes);
      final canonicalName = '$hash.$ext';
      final publicDomain = resolveR2PublicDomain(config, cloudSync);

      // 1. 若图片在风格/角色资产库中，优先检查目标 R2 桶的 images/<id> 是否已存在：
      // （独立图床桶模式下仅检查公开图床桶，绝不对外暴露私有同步桶路径）
      if (checkSyncedLibraryFirst) {
        final candidates = <String>[
          if (syncedLibraryImageId != null &&
              syncedLibraryImageId.trim().isNotEmpty &&
              !ImageStore.isLinkedFileId(syncedLibraryImageId))
            syncedLibraryImageId.trim(),
          canonicalName,
        ];
        final seen = <String>{};
        for (final candidate in candidates) {
          if (!seen.add(candidate)) continue;
          final syncedKey = CloudSyncService.buildS3FullKey(
            targetConfig,
            'images/$candidate',
          );
          try {
            final existsInTarget = await _s3ObjectExists(
              dio: dio,
              cloudSync: targetConfig,
              fullObjectKey: syncedKey,
              cancelToken: cancelToken,
            );
            if (existsInTarget) {
              final url = _resolveR2AccessUrl(
                cloudSync: targetConfig,
                publicDomain: publicDomain,
                fullObjectKey: syncedKey,
              );
              if (publicDomain.isNotEmpty) {
                _urlCache[cacheKey] = url;
                if (!bypassCache && db != null) {
                  await db!.putHostedImageUrl(cacheKey, url);
                }
              }
              return url;
            }
          } catch (e) {
            if (e is DioException && CancelToken.isCancel(e)) rethrow;
            // HEAD 检查异常不阻断主流程，回退到 reference/ 路径
          }
        }
      }

      // 2. 上传至目标 R2 桶的 reference/<sha256>.<ext> 目录（按内容哈希远程 HEAD 去重，已存在免重复 PUT）
      final refKey = CloudSyncService.buildS3FullKey(
        targetConfig,
        'reference/$canonicalName',
      );
      var alreadyUploaded = false;
      if (!bypassCache) {
        try {
          alreadyUploaded = await _s3ObjectExists(
            dio: dio,
            cloudSync: targetConfig,
            fullObjectKey: refKey,
            cancelToken: cancelToken,
          );
        } catch (e) {
          if (e is DioException && CancelToken.isCancel(e)) rethrow;
        }
      }

      if (!alreadyUploaded) {
        final putUri = CloudSyncService.buildS3ObjectUri(targetConfig, refKey);
        final headers = CloudSyncService.buildS3SignedHeaders(
          config: targetConfig,
          method: 'PUT',
          uri: putUri,
          payload: bytes,
          contentType: detectedMime,
        );
        final resp = await dio.putUri(
          putUri,
          data: Stream.fromIterable([bytes]),
          cancelToken: cancelToken,
          options: Options(
            headers: {
              ...headers,
              'Content-Length': '${bytes.length}',
            },
          ),
        );
        final status = resp.statusCode ?? 0;
        if (status < 200 || status >= 300) {
          throw ProviderApiException(
            'Cloudflare R2 上传失败 (HTTP $status)：${ProviderHttpHelper.extractErrorMessage(resp.data, status)}',
            statusCode: status,
            rawPayload: resp.data is String ? resp.data as String : '${resp.data}',
          );
        }
      }

      final url = _resolveR2AccessUrl(
        cloudSync: targetConfig,
        publicDomain: publicDomain,
        fullObjectKey: refKey,
      );
      if (publicDomain.isNotEmpty) {
        _urlCache[cacheKey] = url;
        if (!bypassCache && db != null) {
          await db!.putHostedImageUrl(cacheKey, url);
        }
      }
      return url;
    } finally {
      if (ownsDio) dio.close();
    }
  }

  Future<String> _uploadToHttpImageHost({
    required ImageHostConfig config,
    required Uint8List bytes,
    required String? mimeType,
    required String cacheKey,
    CancelToken? cancelToken,
    required bool bypassCache,
  }) async {
    final endpoint = resolveUploadEndpoint(config);
    final mime = mimeType ?? ImageUtils.detectMimeFromBytes(bytes);
    final ext = ImageUtils.extensionFromMime(mime);
    final filename = 'aidraw_${DateTime.now().millisecondsSinceEpoch}.$ext';
    final token = config.token.trim();

    final dio = _customDio ?? ProviderHttpHelper.createDio(60);
    final ownsDio = _customDio == null;
    try {
      final headers = <String, dynamic>{
        'Accept': 'application/json',
      };

      dynamic body;
      switch (config.type) {
        case ImageHostTypes.lskyPro:
          if (token.isNotEmpty) {
            headers['Authorization'] =
                token.startsWith('Bearer ') ? token : 'Bearer $token';
          }
          body = FormData.fromMap({
            'file': MultipartFile.fromBytes(
              bytes,
              filename: filename,
              contentType: DioMediaType.parse(mime),
            ),
            if (config.strategyId.trim().isNotEmpty)
              'strategy_id': config.strategyId.trim(),
          });
          break;

        case ImageHostTypes.chevereto:
          if (token.isNotEmpty) headers['X-API-Key'] = token;
          body = FormData.fromMap({
            'source': MultipartFile.fromBytes(
              bytes,
              filename: filename,
              contentType: DioMediaType.parse(mime),
            ),
            if (token.isNotEmpty) 'key': token,
            'format': 'json',
          });
          break;

        case ImageHostTypes.smms:
          if (token.isNotEmpty) headers['Authorization'] = token;
          body = FormData.fromMap({
            'smfile': MultipartFile.fromBytes(
              bytes,
              filename: filename,
              contentType: DioMediaType.parse(mime),
            ),
          });
          break;

        case ImageHostTypes.imgbb:
          body = FormData.fromMap({
            'key': token,
            'image': base64Encode(bytes),
          });
          break;

        case ImageHostTypes.easyImages:
          body = FormData.fromMap({
            'image': MultipartFile.fromBytes(
              bytes,
              filename: filename,
              contentType: DioMediaType.parse(mime),
            ),
            if (token.isNotEmpty) 'token': token,
          });
          break;

        case ImageHostTypes.cfImgBed:
          body = FormData.fromMap({
            'file': MultipartFile.fromBytes(
              bytes,
              filename: filename,
              contentType: DioMediaType.parse(mime),
            ),
          });
          break;

        case ImageHostTypes.custom:
        default:
          final field = config.customFileField.trim().isNotEmpty
              ? config.customFileField.trim()
              : 'file';
          if (token.isNotEmpty && config.customAuthHeader.trim().isNotEmpty) {
            headers[config.customAuthHeader.trim()] =
                '${config.customAuthPrefix}$token';
          }
          body = FormData.fromMap({
            field: MultipartFile.fromBytes(
              bytes,
              filename: filename,
              contentType: DioMediaType.parse(mime),
            ),
          });
          break;
      }

      final resp = await dio.post(
        endpoint,
        data: body,
        cancelToken: cancelToken,
        options: Options(headers: headers),
      );

      final status = resp.statusCode ?? 0;
      if (status < 200 || status >= 300) {
        throw ProviderApiException(
          '图床上传失败 (HTTP $status)：${ProviderHttpHelper.extractErrorMessage(resp.data, status)}',
          statusCode: status,
          rawPayload: resp.data is String ? resp.data as String : jsonEncode(resp.data),
        );
      }

      final url = extractDirectUrl(config, resp.data, endpoint);
      if (url == null || url.isEmpty) {
        final msg = ProviderHttpHelper.extractErrorMessage(resp.data, status);
        throw ProviderApiException(
          '图床未返回可识别的图片直链（$msg）',
          rawPayload: resp.data is String ? resp.data as String : jsonEncode(resp.data),
        );
      }

      _urlCache[cacheKey] = url;
      if (!bypassCache && db != null) {
        await db!.putHostedImageUrl(cacheKey, url);
      }
      return url;
    } finally {
      if (ownsDio) dio.close();
    }
  }

  /// 测试图床配置（上传一张 1x1 透明 PNG 并返回直链）
  Future<String> testConnection(
    ImageHostConfig config, {
    CloudSyncConfig? cloudSync,
  }) {
    // 最小有效 1x1 PNG 字节
    final tinyPng = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
    );
    return uploadImage(
      config: config,
      bytes: tinyPng,
      mimeType: 'image/png',
      cloudSync: cloudSync,
      bypassCache: true,
    );
  }
}

/// 并发去重上传控制器：隔离每个等待者的 CancelToken，仅当所有等待者都取消时才中断底层网络上传
class _InFlightUpload {
  final CancelToken innerCancel = CancelToken();
  final Completer<String> completer = Completer<String>();
  int _activeWaiters = 0;

  Future<String> wait(CancelToken? callerCancel) {
    if (callerCancel?.isCancelled == true) {
      return Future.error(
        DioException.requestCancelled(
          requestOptions: RequestOptions(path: 'image_host_upload'),
          reason: callerCancel?.cancelError ?? 'cancelled',
        ),
      );
    }
    _activeWaiters++;
    final waiter = Completer<String>();
    var settled = false;

    void onCallerCancelled(DioException err) {
      if (settled) return;
      settled = true;
      _activeWaiters--;
      if (_activeWaiters <= 0 && !innerCancel.isCancelled) {
        innerCancel.cancel('all waiters cancelled');
      }
      if (!waiter.isCompleted) waiter.completeError(err);
    }

    callerCancel?.whenCancel.then(onCallerCancelled);

    completer.future.then(
      (value) {
        if (settled) return;
        settled = true;
        _activeWaiters--;
        if (!waiter.isCompleted) waiter.complete(value);
      },
      onError: (Object err, StackTrace st) {
        if (settled) return;
        settled = true;
        _activeWaiters--;
        if (!waiter.isCompleted) waiter.completeError(err, st);
      },
    );

    return waiter.future;
  }
}
