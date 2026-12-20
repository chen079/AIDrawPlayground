import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../models/agent_models.dart';
import '../models/app_settings.dart';
import '../models/cloud_sync_config.dart';
import '../models/task_models.dart';
import '../storage/image_store.dart';
import '../storage/local_database.dart';

class CloudSyncProgress {
  final String stage;
  final int current;
  final int total;

  const CloudSyncProgress(this.stage, [this.current = 0, this.total = 0]);
}

class CloudSyncSummary {
  final int uploadedImages;
  final int downloadedImages;
  final int mergedTasks;
  final int mergedCollections;
  final int mergedConversations;
  final bool settingsUpdated;

  const CloudSyncSummary({
    this.uploadedImages = 0,
    this.downloadedImages = 0,
    this.mergedTasks = 0,
    this.mergedCollections = 0,
    this.mergedConversations = 0,
    this.settingsUpdated = false,
  });
}

/// 多设备增量云同步服务（支持 S3 兼容存储 SigV4 与标准 WebDAV）
class CloudSyncService {
  static const String _tombstonesKey = 'cloud_sync_tombstones_v1';
  static const String _manifestFileName = 'manifest.json';

  final LocalDatabase db;
  final ImageStore imageStore;

  CloudSyncService({required this.db, required this.imageStore});

  Future<void> recordTombstone(String kind, String id) async {
    final map = await _loadTombstones();
    map['$kind:$id'] = DateTime.now().millisecondsSinceEpoch;
    await db.putKv(_tombstonesKey, jsonEncode(map));
  }

  Future<Map<String, int>> _loadTombstones() async {
    final raw = await db.getKv(_tombstonesKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry('$k', (v as num?)?.toInt() ?? 0));
      }
    } catch (_) {}
    return {};
  }

  /// 构造 AWS Signature V4 鉴权头（纯 Dart + crypto，支持 R2 / S3 / MinIO / OSS / COS）
  static Map<String, String> buildS3SignedHeaders({
    required CloudSyncConfig config,
    required String method,
    required Uri uri,
    required Uint8List payload,
    String? contentType,
    DateTime? nowUtc,
  }) {
    final now = (nowUtc ?? DateTime.now()).toUtc();
    final dateStamp =
        '${now.year.toString().padLeft(4, '0')}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final amzDate =
        '${dateStamp}T${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}Z';
    final payloadHash = sha256.convert(payload).toString();
    final region = config.s3Region.trim().isEmpty ? 'auto' : config.s3Region.trim();
    final host = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;

    final headersToSign = <String, String>{
      'host': host,
      'x-amz-content-sha256': payloadHash,
      'x-amz-date': amzDate,
      'content-type': ?contentType,
    };

    final sortedKeys = headersToSign.keys.toList()..sort();
    final canonicalHeaders =
        sortedKeys.map((k) => '$k:${headersToSign[k]!.trim()}\n').join();
    final signedHeaders = sortedKeys.join(';');

    final canonicalQuery = () {
      if (uri.queryParametersAll.isEmpty) return '';
      final pairs = <String>[];
      final keys = uri.queryParametersAll.keys.toList()..sort();
      for (final k in keys) {
        final values = List<String>.from(uri.queryParametersAll[k]!)..sort();
        for (final v in values) {
          pairs.add('${Uri.encodeQueryComponent(k)}=${Uri.encodeQueryComponent(v)}');
        }
      }
      return pairs.join('&');
    }();

    final canonicalPath = uri.path.isEmpty ? '/' : uri.path;
    final canonicalRequest = [
      method.toUpperCase(),
      canonicalPath,
      canonicalQuery,
      canonicalHeaders,
      signedHeaders,
      payloadHash,
    ].join('\n');

    final credentialScope = '$dateStamp/$region/s3/aws4_request';
    final stringToSign = [
      'AWS4-HMAC-SHA256',
      amzDate,
      credentialScope,
      sha256.convert(utf8.encode(canonicalRequest)).toString(),
    ].join('\n');

    List<int> hmacSha256(List<int> key, String data) =>
        Hmac(sha256, key).convert(utf8.encode(data)).bytes;

    final kDate = hmacSha256(utf8.encode('AWS4${config.s3SecretAccessKey.trim()}'), dateStamp);
    final kRegion = hmacSha256(kDate, region);
    final kService = hmacSha256(kRegion, 's3');
    final kSigning = hmacSha256(kService, 'aws4_request');
    final signature = Hmac(sha256, kSigning).convert(utf8.encode(stringToSign)).toString();

    final auth =
        'AWS4-HMAC-SHA256 Credential=${config.s3AccessKeyId.trim()}/$credentialScope, SignedHeaders=$signedHeaders, Signature=$signature';

    return {
      'Authorization': auth,
      'x-amz-date': amzDate,
      'x-amz-content-sha256': payloadHash,
      'Content-Type': ?contentType,
    };
  }

  static Uri buildS3ObjectUri(
    CloudSyncConfig config,
    String objectKey, {
    Map<String, String>? queryParameters,
  }) {
    var rawEndpoint = config.s3Endpoint.trim().replaceAll(RegExp(r'/+$'), '');
    if (!rawEndpoint.startsWith('http://') && !rawEndpoint.startsWith('https://')) {
      rawEndpoint = 'https://$rawEndpoint';
    }
    final base = Uri.parse(rawEndpoint);
    final bucket = config.s3Bucket.trim();
    final cleanKey = objectKey.replaceFirst(RegExp(r'^/+'), '');

    if (config.s3PathStyle) {
      final pathSegments = <String>[
        ...base.pathSegments.where((e) => e.isNotEmpty),
        bucket,
        if (cleanKey.isNotEmpty) ...cleanKey.split('/').where((e) => e.isNotEmpty),
      ];
      return base.replace(
        pathSegments: pathSegments,
        queryParameters: queryParameters,
      );
    }

    final host = '$bucket.${base.host}';
    final pathSegments = <String>[
      ...base.pathSegments.where((e) => e.isNotEmpty),
      if (cleanKey.isNotEmpty) ...cleanKey.split('/').where((e) => e.isNotEmpty),
    ];
    return base.replace(
      host: host,
      pathSegments: pathSegments,
      queryParameters: queryParameters,
    );
  }

  /// 解析 S3 ListObjectsV2 或 WebDAV PROPFIND 响应 XML 中的对象名列表
  static List<String> parseXmlKeys(String xml, {required bool isWebDav}) {
    final tag = isWebDav ? 'href' : 'Key';
    final re = RegExp('<(?:[a-zA-Z0-9_-]+:)?$tag>([^<]+)</(?:[a-zA-Z0-9_-]+:)?$tag>');
    return re
        .allMatches(xml)
        .map((m) => Uri.decodeFull(m.group(1)!.trim()))
        .where((e) => e.isNotEmpty)
        .toList();
  }

  _RemoteAdapter _adapterFor(CloudSyncConfig config) {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 25),
        sendTimeout: const Duration(seconds: 90),
        receiveTimeout: const Duration(seconds: 90),
        validateStatus: (_) => true,
      ),
    );
    return config.protocol == CloudSyncProtocol.webdav
        ? _WebDavAdapter(config: config, dio: dio)
        : _S3Adapter(config: config, dio: dio);
  }

  /// 测试云存储连接（写入并读取/删除一个轻量探针，验证读写权限）
  Future<void> testConnection(CloudSyncConfig config) async {
    final adapter = _adapterFor(config);
    await adapter.ensureBaseDir();
    final probeKey = '.probe_${DateTime.now().millisecondsSinceEpoch}.txt';
    final payload = Uint8List.fromList(utf8.encode('ai_draw_playground_sync_ok'));
    await adapter.putBytes(probeKey, payload, contentType: 'text/plain');
    final readBack = await adapter.getBytes(probeKey);
    if (readBack == null || utf8.decode(readBack) != 'ai_draw_playground_sync_ok') {
      throw Exception('写入探针后校验读取失败');
    }
    try {
      await adapter.deleteObject(probeKey);
    } catch (_) {}
  }

  /// 执行一次完整的双向增量合并同步
  Future<CloudSyncSummary> syncNow(
    CloudSyncConfig config, {
    void Function(CloudSyncProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    if (!config.isConfigured) {
      throw Exception('请先填写完整的云同步配置并启用同步');
    }
    final adapter = _adapterFor(config);
    onProgress?.call(const CloudSyncProgress('正在连接云端存储…'));
    await adapter.ensureBaseDir();

    // 1. 拉取远端 manifest
    onProgress?.call(const CloudSyncProgress('正在拉取云端索引…'));
    Map<String, dynamic> remoteManifest = {};
    final remoteBytes = await adapter.getBytes(_manifestFileName, cancelToken: cancelToken);
    if (remoteBytes != null && remoteBytes.isNotEmpty) {
      try {
        final decoded = jsonDecode(utf8.decode(remoteBytes));
        if (decoded is Map<String, dynamic>) {
          remoteManifest = decoded;
        }
      } catch (_) {}
    }

    // 2. 合并删除墓碑
    final localTombstones = await _loadTombstones();
    final remoteTombstones = <String, int>{};
    if (remoteManifest['tombstones'] is Map) {
      (remoteManifest['tombstones'] as Map).forEach((k, v) {
        remoteTombstones['$k'] = (v as num?)?.toInt() ?? 0;
      });
    }
    final mergedTombstones = <String, int>{...localTombstones};
    remoteTombstones.forEach((k, v) {
      final prev = mergedTombstones[k] ?? 0;
      if (v > prev) mergedTombstones[k] = v;
    });

    var uploadedImages = 0;
    var downloadedImages = 0;
    var mergedTaskCount = 0;
    var mergedColCount = 0;
    var mergedConvCount = 0;
    var settingsUpdated = false;

    List<TaskRecord> mergedTasks = await db.loadTasks();
    List<FavoriteCollection> mergedCols = await db.loadFavoriteCollections();
    List<AgentConversation> mergedConvs = await db.loadAgentConversations();

    // 3. 合并任务、收藏夹与 Agent 对话
    if (config.syncTasksAndImages) {
      final remoteTasks = (remoteManifest['tasks'] as List?)
              ?.whereType<Map>()
              .map((e) => TaskRecord.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          const <TaskRecord>[];
      mergedTasks = mergeTasks(mergedTasks, remoteTasks, mergedTombstones);
      mergedTaskCount = mergedTasks.length;

      final remoteCols = (remoteManifest['collections'] as List?)
              ?.whereType<Map>()
              .map((e) => FavoriteCollection.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          const <FavoriteCollection>[];
      mergedCols = _mergeCollections(mergedCols, remoteCols, mergedTombstones);
      mergedColCount = mergedCols.length;

      final remoteConvs = (remoteManifest['agentConversations'] as List?)
              ?.whereType<Map>()
              .map((e) => AgentConversation.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          const <AgentConversation>[];
      mergedConvs = _mergeConversations(mergedConvs, remoteConvs, mergedTombstones);
      mergedConvCount = mergedConvs.length;

      // 收集全部被引用的图片 ID
      final referencedIds = _collectReferencedImageIds(mergedTasks, mergedConvs);
      final localIds = await imageStore.listImageIds();
      final remoteImageKeys = await adapter.listImageNames(cancelToken: cancelToken);

      final toUpload = referencedIds
          .where((id) => localIds.contains(id) && !remoteImageKeys.contains(id))
          .toList();
      final toDownload = referencedIds
          .where((id) => !localIds.contains(id) && remoteImageKeys.contains(id))
          .toList();

      // 并发增量上传缺失图片
      await _runPool(
        items: toUpload,
        concurrency: config.concurrency,
        cancelToken: cancelToken,
        worker: (id, idx) async {
          onProgress?.call(
            CloudSyncProgress('上传增量图片 (${idx + 1}/${toUpload.length})', idx + 1, toUpload.length),
          );
          final bytes = await imageStore.readBytes(id);
          if (bytes == null) return;
          await adapter.putBytes(
            'images/$id',
            bytes,
            contentType: 'application/octet-stream',
            cancelToken: cancelToken,
          );
          uploadedImages++;
        },
      );

      // 并发增量下载缺失图片
      await _runPool(
        items: toDownload,
        concurrency: config.concurrency,
        cancelToken: cancelToken,
        worker: (id, idx) async {
          onProgress?.call(
            CloudSyncProgress('下载缺失图片 (${idx + 1}/${toDownload.length})', idx + 1, toDownload.length),
          );
          final bytes = await adapter.getBytes('images/$id', cancelToken: cancelToken);
          if (bytes == null) return;
          await imageStore.saveRawWithId(id, bytes);
          downloadedImages++;
        },
      );

      // 写入合并后的本地数据库
      for (final t in mergedTasks) {
        await db.putTask(t);
      }
      for (final entry in mergedTombstones.entries) {
        if (entry.key.startsWith('task:')) {
          final id = entry.key.substring(5);
          if (!mergedTasks.any((t) => t.id == id)) {
            await db.deleteTask(id);
          }
        }
      }
      for (final c in mergedCols) {
        await db.putFavoriteCollection(c);
      }
      for (final conv in mergedConvs) {
        await db.putAgentConversation(conv);
      }
    }

    // 4. 可选配置同步（保留本机 cloudSync 凭据不被覆盖）
    AppSettings currentSettings = await db.loadSettings();
    Map<String, dynamic>? syncedSettingsJson;
    if (config.syncConfigs) {
      final remoteSettingsRaw = remoteManifest['settings'];
      final remoteSettingsTs = (remoteManifest['settingsUpdatedAt'] as num?)?.toInt() ?? 0;
      final localLastSync = config.lastSyncAt ?? 0;
      if (remoteSettingsRaw is Map && remoteSettingsTs > localLastSync) {
        final merged = AppSettings.fromJson(
          Map<String, dynamic>.from(remoteSettingsRaw),
        ).copyWith(cloudSync: currentSettings.cloudSync);
        currentSettings = merged;
        await db.saveSettings(merged);
        settingsUpdated = true;
      }
      final copy = currentSettings.toJson()..remove('cloudSync');
      syncedSettingsJson = copy;
    }

    // 5. 上传最新合并 manifest
    onProgress?.call(const CloudSyncProgress('正在写入云端索引…'));
    final now = DateTime.now().millisecondsSinceEpoch;
    final nextManifest = <String, dynamic>{
      'version': 1,
      'updatedAt': now,
      'tombstones': mergedTombstones,
      if (config.syncTasksAndImages) ...{
        'tasks': mergedTasks.map((e) => e.toJson()).toList(),
        'collections': mergedCols.map((e) => e.toJson()).toList(),
        'agentConversations': mergedConvs.map((e) => e.toJson()).toList(),
      } else ...{
        if (remoteManifest['tasks'] != null) 'tasks': remoteManifest['tasks'],
        if (remoteManifest['collections'] != null) 'collections': remoteManifest['collections'],
        if (remoteManifest['agentConversations'] != null)
          'agentConversations': remoteManifest['agentConversations'],
      },
      if (syncedSettingsJson != null) ...{
        'settings': syncedSettingsJson,
        'settingsUpdatedAt': now,
      } else if (remoteManifest['settings'] != null) ...{
        'settings': remoteManifest['settings'],
        'settingsUpdatedAt': remoteManifest['settingsUpdatedAt'],
      },
    };

    await adapter.putBytes(
      _manifestFileName,
      Uint8List.fromList(utf8.encode(jsonEncode(nextManifest))),
      contentType: 'application/json',
      cancelToken: cancelToken,
    );

    await db.putKv(_tombstonesKey, jsonEncode(mergedTombstones));
    await db.saveSettings(
      currentSettings.copyWith(cloudSync: config.copyWith(lastSyncAt: now)),
    );

    return CloudSyncSummary(
      uploadedImages: uploadedImages,
      downloadedImages: downloadedImages,
      mergedTasks: mergedTaskCount,
      mergedCollections: mergedColCount,
      mergedConversations: mergedConvCount,
      settingsUpdated: settingsUpdated,
    );
  }

  /// 清理云端不再被 manifest 引用的孤立原图
  Future<int> cleanRemoteOrphanImages(CloudSyncConfig config) async {
    final adapter = _adapterFor(config);
    final remoteBytes = await adapter.getBytes(_manifestFileName);
    if (remoteBytes == null || remoteBytes.isEmpty) return 0;
    final decoded = jsonDecode(utf8.decode(remoteBytes)) as Map<String, dynamic>;
    final tasks = (decoded['tasks'] as List?)
            ?.whereType<Map>()
            .map((e) => TaskRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        const <TaskRecord>[];
    final convs = (decoded['agentConversations'] as List?)
            ?.whereType<Map>()
            .map((e) => AgentConversation.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        const <AgentConversation>[];
    final referenced = _collectReferencedImageIds(tasks, convs);
    final remoteNames = await adapter.listImageNames();
    var removed = 0;
    for (final name in remoteNames) {
      if (!referenced.contains(name)) {
        await adapter.deleteObject('images/$name');
        removed++;
      }
    }
    return removed;
  }

  /// 清空云端所有同步数据（不影响本机数据）
  Future<int> clearRemoteData(CloudSyncConfig config) async {
    final adapter = _adapterFor(config);
    final remoteNames = await adapter.listImageNames();
    var count = 0;
    for (final name in remoteNames) {
      await adapter.deleteObject('images/$name');
      count++;
    }
    try {
      await adapter.deleteObject(_manifestFileName);
      count++;
    } catch (_) {}
    return count;
  }

  /// 按记录时间戳与墓碑合并本地和远端任务列表
  static List<TaskRecord> mergeTasks(
    List<TaskRecord> local,
    List<TaskRecord> remote,
    Map<String, int> tombstones,
  ) {
    final byId = <String, TaskRecord>{};
    for (final t in [...remote, ...local]) {
      final delAt = tombstones['task:${t.id}'] ?? 0;
      final tVer = t.finishedAt ?? t.startedAt ?? t.createdAt;
      if (delAt > tVer) continue;
      final existing = byId[t.id];
      if (existing == null) {
        byId[t.id] = t;
      } else {
        final exVer = existing.finishedAt ?? existing.startedAt ?? existing.createdAt;
        if (tVer >= exVer) {
          byId[t.id] = t;
        }
      }
    }
    final list = byId.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  static List<FavoriteCollection> _mergeCollections(
    List<FavoriteCollection> local,
    List<FavoriteCollection> remote,
    Map<String, int> tombstones,
  ) {
    final byId = <String, FavoriteCollection>{};
    for (final c in [...remote, ...local]) {
      final delAt = tombstones['col:${c.id}'] ?? 0;
      if (delAt > c.createdAt) continue;
      byId[c.id] = c;
    }
    final list = byId.values.toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return list;
  }

  static List<AgentConversation> _mergeConversations(
    List<AgentConversation> local,
    List<AgentConversation> remote,
    Map<String, int> tombstones,
  ) {
    final byId = <String, AgentConversation>{};
    for (final c in [...remote, ...local]) {
      final delAt = tombstones['conv:${c.id}'] ?? 0;
      if (delAt > c.updatedAt) continue;
      final existing = byId[c.id];
      if (existing == null || c.updatedAt >= existing.updatedAt) {
        byId[c.id] = c;
      }
    }
    final list = byId.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  static Set<String> _collectReferencedImageIds(
    List<TaskRecord> tasks,
    List<AgentConversation> convs,
  ) {
    final ids = <String>{};
    for (final t in tasks) {
      ids.addAll(t.outputImageIds);
      ids.addAll(t.inputImageIds);
      if (t.maskImageId != null) ids.add(t.maskImageId!);
      if (t.markupImageId != null) ids.add(t.markupImageId!);
    }
    for (final c in convs) {
      for (final m in c.messages) {
        ids.addAll(m.imageIds);
      }
      for (final branch in c.branches) {
        for (final m in branch) {
          ids.addAll(m.imageIds);
        }
      }
    }
    return ids;
  }

  static Future<void> _runPool<T>({
    required List<T> items,
    required int concurrency,
    CancelToken? cancelToken,
    required Future<void> Function(T item, int index) worker,
  }) async {
    if (items.isEmpty) return;
    var cursor = 0;
    final limit = concurrency.clamp(1, 16);
    Future<void> runWorker() async {
      while (cursor < items.length) {
        if (cancelToken?.isCancelled == true) return;
        final idx = cursor++;
        await worker(items[idx], idx);
      }
    }

    await Future.wait(List.generate(limit < items.length ? limit : items.length, (_) => runWorker()));
  }
}

abstract class _RemoteAdapter {
  Future<void> ensureBaseDir();
  Future<Uint8List?> getBytes(String relativeKey, {CancelToken? cancelToken});
  Future<void> putBytes(
    String relativeKey,
    Uint8List bytes, {
    required String contentType,
    CancelToken? cancelToken,
  });
  Future<void> deleteObject(String relativeKey);
  Future<Set<String>> listImageNames({CancelToken? cancelToken});
}

class _S3Adapter implements _RemoteAdapter {
  final CloudSyncConfig config;
  final Dio dio;

  _S3Adapter({required this.config, required this.dio});

  String _fullKey(String relativeKey) {
    final prefix = config.s3Prefix.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    final rel = relativeKey.replaceFirst(RegExp(r'^/+'), '');
    return prefix.isEmpty ? rel : '$prefix/$rel';
  }

  @override
  Future<void> ensureBaseDir() async {}

  @override
  Future<Uint8List?> getBytes(String relativeKey, {CancelToken? cancelToken}) async {
    final uri = CloudSyncService.buildS3ObjectUri(config, _fullKey(relativeKey));
    final headers = CloudSyncService.buildS3SignedHeaders(
      config: config,
      method: 'GET',
      uri: uri,
      payload: Uint8List(0),
    );
    final resp = await dio.getUri<List<int>>(
      uri,
      cancelToken: cancelToken,
      options: Options(headers: headers, responseType: ResponseType.bytes),
    );
    if (resp.statusCode == 404) return null;
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw Exception('S3 读取失败 (HTTP ${resp.statusCode})');
    }
    return Uint8List.fromList(resp.data ?? const []);
  }

  @override
  Future<void> putBytes(
    String relativeKey,
    Uint8List bytes, {
    required String contentType,
    CancelToken? cancelToken,
  }) async {
    final uri = CloudSyncService.buildS3ObjectUri(config, _fullKey(relativeKey));
    final headers = CloudSyncService.buildS3SignedHeaders(
      config: config,
      method: 'PUT',
      uri: uri,
      payload: bytes,
      contentType: contentType,
    );
    final resp = await dio.putUri(
      uri,
      data: Stream.fromIterable([bytes]),
      cancelToken: cancelToken,
      options: Options(
        headers: {
          ...headers,
          'Content-Length': '${bytes.length}',
        },
      ),
    );
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw Exception('S3 写入失败 (HTTP ${resp.statusCode})：${resp.data}');
    }
  }

  @override
  Future<void> deleteObject(String relativeKey) async {
    final uri = CloudSyncService.buildS3ObjectUri(config, _fullKey(relativeKey));
    final headers = CloudSyncService.buildS3SignedHeaders(
      config: config,
      method: 'DELETE',
      uri: uri,
      payload: Uint8List(0),
    );
    final resp = await dio.deleteUri(uri, options: Options(headers: headers));
    if (resp.statusCode != 404 &&
        ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300)) {
      throw Exception('S3 删除失败 (HTTP ${resp.statusCode})');
    }
  }

  @override
  Future<Set<String>> listImageNames({CancelToken? cancelToken}) async {
    final imagesPrefix = '${_fullKey('images')}/';
    final uri = CloudSyncService.buildS3ObjectUri(
      config,
      '',
      queryParameters: {'list-type': '2', 'prefix': imagesPrefix},
    );
    final headers = CloudSyncService.buildS3SignedHeaders(
      config: config,
      method: 'GET',
      uri: uri,
      payload: Uint8List(0),
    );
    final resp = await dio.getUri<String>(
      uri,
      cancelToken: cancelToken,
      options: Options(headers: headers, responseType: ResponseType.plain),
    );
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      return {};
    }
    final keys = CloudSyncService.parseXmlKeys(resp.data ?? '', isWebDav: false);
    return keys
        .where((k) => k.startsWith(imagesPrefix))
        .map((k) => k.substring(imagesPrefix.length))
        .where((n) => n.isNotEmpty && !n.contains('/'))
        .toSet();
  }
}

class _WebDavAdapter implements _RemoteAdapter {
  final CloudSyncConfig config;
  final Dio dio;

  _WebDavAdapter({required this.config, required this.dio});

  Map<String, String> get _authHeaders {
    if (config.webdavUsername.trim().isEmpty && config.webdavPassword.isEmpty) {
      return const {};
    }
    final token = base64Encode(
      utf8.encode('${config.webdavUsername.trim()}:${config.webdavPassword}'),
    );
    return {'Authorization': 'Basic $token'};
  }

  String _urlFor(String relativePath) {
    final base = config.webdavUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final prefix = config.webdavPrefix.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    final rel = relativePath.replaceFirst(RegExp(r'^/+'), '');
    final parts = [
      base,
      if (prefix.isNotEmpty) prefix,
      if (rel.isNotEmpty) rel,
    ];
    return parts.join('/');
  }

  @override
  Future<void> ensureBaseDir() async {
    for (final path in ['', 'images']) {
      try {
        await dio.request(
          _urlFor(path),
          options: Options(method: 'MKCOL', headers: _authHeaders),
        );
      } catch (_) {}
    }
  }

  @override
  Future<Uint8List?> getBytes(String relativeKey, {CancelToken? cancelToken}) async {
    final resp = await dio.get<List<int>>(
      _urlFor(relativeKey),
      cancelToken: cancelToken,
      options: Options(headers: _authHeaders, responseType: ResponseType.bytes),
    );
    if (resp.statusCode == 404) return null;
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw Exception('WebDAV 读取失败 (HTTP ${resp.statusCode})');
    }
    return Uint8List.fromList(resp.data ?? const []);
  }

  @override
  Future<void> putBytes(
    String relativeKey,
    Uint8List bytes, {
    required String contentType,
    CancelToken? cancelToken,
  }) async {
    final resp = await dio.put(
      _urlFor(relativeKey),
      data: Stream.fromIterable([bytes]),
      cancelToken: cancelToken,
      options: Options(
        headers: {
          ..._authHeaders,
          'Content-Type': contentType,
          'Content-Length': '${bytes.length}',
        },
      ),
    );
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw Exception('WebDAV 写入失败 (HTTP ${resp.statusCode})');
    }
  }

  @override
  Future<void> deleteObject(String relativeKey) async {
    final resp = await dio.delete(
      _urlFor(relativeKey),
      options: Options(headers: _authHeaders),
    );
    if (resp.statusCode != 404 &&
        ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300)) {
      throw Exception('WebDAV 删除失败 (HTTP ${resp.statusCode})');
    }
  }

  @override
  Future<Set<String>> listImageNames({CancelToken? cancelToken}) async {
    final resp = await dio.request<String>(
      '${_urlFor('images')}/',
      cancelToken: cancelToken,
      options: Options(
        method: 'PROPFIND',
        headers: {..._authHeaders, 'Depth': '1'},
        responseType: ResponseType.plain,
      ),
    );
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      return {};
    }
    final hrefs = CloudSyncService.parseXmlKeys(resp.data ?? '', isWebDav: true);
    final names = <String>{};
    for (final h in hrefs) {
      if (h.endsWith('/')) continue;
      final seg = h.split('/').where((e) => e.isNotEmpty).lastOrNull;
      if (seg != null && seg != 'images' && seg.contains('.')) {
        names.add(seg);
      }
    }
    return names;
  }
}
