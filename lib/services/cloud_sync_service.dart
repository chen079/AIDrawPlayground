import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../domain/image_utils.dart';
import '../models/agent_models.dart';
import '../models/app_settings.dart';
import '../models/cloud_sync_config.dart';
import '../models/image_host_config.dart';
import '../models/reference_asset.dart';
import '../models/task_models.dart';
import '../storage/image_store.dart';
import '../storage/local_database.dart';
import 'image_host_service.dart';

class CloudSyncProgress {
  final String stage;
  final int current;
  final int total;

  const CloudSyncProgress(this.stage, [this.current = 0, this.total = 0]);
}

class CloudSyncSummary {
  final int uploadedImages;
  final int downloadedImages;
  /// 本机需要但远端（云端或对端）尚未上传的图片数（返回 404）
  final int missingRemoteImages;
  /// 同步期间自动写入本地缓存的 R2/S3 公网直链条数（方便后续引用直接命中，零上传）
  final int cachedDirectUrls;
  final int mergedTasks;
  final int mergedCollections;
  final int mergedConversations;
  final int mergedAssetLibraries;
  final int mergedAssetItems;
  final int mergedAssetPacks;
  final bool settingsUpdated;

  const CloudSyncSummary({
    this.uploadedImages = 0,
    this.downloadedImages = 0,
    this.missingRemoteImages = 0,
    this.cachedDirectUrls = 0,
    this.mergedTasks = 0,
    this.mergedCollections = 0,
    this.mergedConversations = 0,
    this.mergedAssetLibraries = 0,
    this.mergedAssetItems = 0,
    this.mergedAssetPacks = 0,
    this.settingsUpdated = false,
  });
}

class CloudAssetDeleteResult {
  final int deletedLocalAssets;
  final int deletedRemoteItems;
  final int deletedRemoteImages;
  final int recordedTombstones;

  const CloudAssetDeleteResult({
    this.deletedLocalAssets = 0,
    this.deletedRemoteItems = 0,
    this.deletedRemoteImages = 0,
    this.recordedTombstones = 0,
  });
}

/// 统一远端同步传输接口（S3 / WebDAV / 局域网直连共用一套合并引擎）
abstract class SyncRemoteTransport {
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

/// 远端条件写入（If-Match）返回 HTTP 412 冲突信号
class SyncPreconditionFailedException implements Exception {
  final String message;
  const SyncPreconditionFailedException(this.message);
  @override
  String toString() => message;
}

/// 可选扩展接口：支持 ETag / If-Match 乐观并发控制与资源释放
abstract class EtagAwareSyncTransport implements SyncRemoteTransport {
  Future<({Uint8List? bytes, String? etag})> getBytesWithEtag(
    String relativeKey, {
    CancelToken? cancelToken,
  });

  Future<void> putBytesWithEtag(
    String relativeKey,
    Uint8List bytes, {
    required String contentType,
    String? ifMatchEtag,
    CancelToken? cancelToken,
  });

  void close();
}

class LocalSyncSnapshot {
  final Map<String, dynamic> manifest;
  final Set<String> availableImageIds;
  final Map<String, String> syncIdToSourceId;

  const LocalSyncSnapshot({
    required this.manifest,
    required this.availableImageIds,
    required this.syncIdToSourceId,
  });
}

/// 多设备增量同步核心服务：
/// - 支持 S3 兼容存储 (SigV4)、标准 WebDAV，以及由 `LanSyncService` 提供的局域网直连传输；
/// - 完整覆盖画廊（任务、收藏夹、Agent 对话与图片）、角色/风格资产库（含桌面直连文件夹双向桥接）与可选配置。
class CloudSyncService {
  static const String _tombstonesKey = 'cloud_sync_tombstones_v1';
  static const String _manifestFileName = 'manifest.json';
  static const String _assetLibrariesKvKey = 'reference_asset_libraries_v1';
  static const String _assetItemsKvKey = 'reference_assets_v1';
  static const String _assetPacksKvKey = 'reference_asset_packs_v1';
  static const String _tagUsageKvKey = 'tag_autocomplete_usage_v1';
  static const String cloudConfigSharePrefix = 'aidraw-cloud://';

  static final RegExp _canonicalImageIdRe =
      RegExp(r'^[a-fA-F0-9]{64}\.[a-zA-Z0-9]+$');

  final LocalDatabase db;
  final ImageStore imageStore;

  /// 进程内同步互斥队列，防止启动自动同步、手动云同步与局域网同步并发竞态互相覆盖
  Future<void> _syncMutex = Future<void>.value();
  Future<void> _tombstoneMutex = Future<void>.value();

  CloudSyncService({required this.db, required this.imageStore});

  Future<T> _withSyncLock<T>(Future<T> Function() action) {
    final prev = _syncMutex;
    final completer = Completer<void>();
    _syncMutex = completer.future;
    return prev.then((_) => action()).whenComplete(() {
      if (!completer.isCompleted) completer.complete();
    });
  }

  Future<T> _withTombstoneLock<T>(Future<T> Function() action) {
    final prev = _tombstoneMutex;
    final completer = Completer<void>();
    _tombstoneMutex = completer.future;
    return prev.then((_) => action()).whenComplete(() {
      if (!completer.isCompleted) completer.complete();
    });
  }

  /// 将 S3 / WebDAV 配置编码为可跨设备复制粘贴的口令串（免手机手打 Access Key）
  static String encodeCloudConfigShareCode(CloudSyncConfig config) {
    final jsonMap = config.toJson()
      ..remove('lastSyncAt')
      ..remove('lastLanHost')
      ..remove('lastLanPort');
    final encoded = base64UrlEncode(utf8.encode(jsonEncode(jsonMap)));
    return '$cloudConfigSharePrefix$encoded';
  }

  /// 解析跨设备复制的云同步配置口令串
  static CloudSyncConfig? decodeCloudConfigShareCode(String raw) {
    final trimmed = raw.trim();
    if (!trimmed.startsWith(cloudConfigSharePrefix)) return null;
    try {
      final b64 = trimmed.substring(cloudConfigSharePrefix.length).trim();
      final normalized = base64Url.normalize(b64);
      final jsonText = utf8.decode(base64Url.decode(normalized));
      final decoded = jsonDecode(jsonText);
      if (decoded is Map) {
        return CloudSyncConfig.fromJson(Map<String, dynamic>.from(decoded))
            .copyWith(enabled: true);
      }
    } catch (_) {}
    return null;
  }

  Future<void> recordTombstone(String kind, String id) async {
    await recordTombstonesBatch([(kind, id)]);
  }

  /// 原子批量写入多条删除墓碑（串行互斥锁保护，避免并发读-改-写丢失墓碑）
  Future<void> recordTombstonesBatch(
    Iterable<(String kind, String id)> entries, {
    int? timestampMs,
  }) async {
    final list = entries.toList();
    if (list.isEmpty) return;
    await _withTombstoneLock(() async {
      final map = await _loadTombstones();
      final now = timestampMs ?? DateTime.now().millisecondsSinceEpoch;
      for (final (kind, id) in list) {
        if (id.trim().isEmpty) continue;
        final key = '$kind:$id';
        final prev = map[key] ?? 0;
        map[key] = now > prev ? now : prev;
      }
      _pruneExpiredTombstones(map, now);
      await db.putKv(_tombstonesKey, jsonEncode(map));
    });
  }

  static void _pruneExpiredTombstones(Map<String, int> map, int nowMs) {
    const maxAgeMs = 180 * 24 * 3600 * 1000; // 保留 180 天删除记录
    map.removeWhere((_, ts) => ts > 0 && (nowMs - ts) > maxAgeMs);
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

  Future<List<AssetLibrary>> _loadLocalAssetLibraries() async {
    final raw = await db.getKv(_assetLibrariesKvKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((e) => AssetLibrary.fromJson(Map<String, dynamic>.from(e)))
            .where((l) => l.id.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return [];
  }

  Future<List<ReferenceAssetItem>> _loadLocalAssetItems() async {
    final raw = await db.getKv(_assetItemsKvKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((e) => ReferenceAssetItem.fromJson(Map<String, dynamic>.from(e)))
            .where((a) => a.id.isNotEmpty && a.imageId.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return [];
  }

  Future<List<ReferenceAssetPack>> _loadLocalAssetPacks() async {
    final raw = await db.getKv(_assetPacksKvKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((e) => ReferenceAssetPack.fromJson(Map<String, dynamic>.from(e)))
            .where((p) => p.id.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return [];
  }

  Future<void> _saveLocalAssetData(
    List<AssetLibrary> libraries,
    List<ReferenceAssetItem> assets,
    List<ReferenceAssetPack> packs,
  ) async {
    await db.putKv(
      _assetLibrariesKvKey,
      jsonEncode(libraries.map((e) => e.toJson()).toList()),
    );
    await db.putKv(
      _assetItemsKvKey,
      jsonEncode(assets.map((e) => e.toJson()).toList()),
    );
    await db.putKv(
      _assetPacksKvKey,
      jsonEncode(packs.map((e) => e.toJson()).toList()),
    );
  }

  /// 将本机资产库（含电脑端 `local:` 直连文件）规范化为跨端标准内容寻址 ID，
  /// 并返回 `syncId -> localSourceId` 映射（严格仅登记本机磁盘上真实存在的图片，绝不把缺失文件误标为已有）
  Future<
      ({
        List<ReferenceAssetItem> updatedLocalAssets,
        List<ReferenceAssetItem> wireAssets,
        Map<String, String> syncIdToSourceId,
        bool localDirty,
      })> _canonicalizeLocalAssets(
    List<ReferenceAssetItem> localAssets, {
    required Set<String> existingStoreImageIds,
    bool includeFileHash = true,
  }) async {
    final updatedLocal = <ReferenceAssetItem>[];
    final wireAssets = <ReferenceAssetItem>[];
    final syncIdToSourceId = <String, String>{};
    var localDirty = false;

    for (final a in localAssets) {
      if (ImageStore.isLinkedFileId(a.imageId)) {
        final filePath = ImageStore.linkedFilePath(a.imageId);
        final file = File(filePath);
        final fileExists = await file.exists();
        String? fileStamp;
        if (fileExists) {
          try {
            final st = await file.stat();
            fileStamp = '${st.size}:${st.modified.millisecondsSinceEpoch}';
          } catch (_) {}
        }
        String? canonicalId;
        final cachedHashValid = a.contentHash != null &&
            _canonicalImageIdRe.hasMatch(a.contentHash!.trim());
        // 仅当直连原文件的 size + mtime 未变更（或文件已离线）时复用缓存哈希，否则重算防止上传过期哈希
        final canReuseCachedHash = cachedHashValid &&
            (!fileExists ||
                (a.sourceFileStamp != null && a.sourceFileStamp == fileStamp));
        if (canReuseCachedHash) {
          canonicalId = a.contentHash!.trim();
        } else if (includeFileHash && fileExists) {
          try {
            final bytes = await file.readAsBytes();
            if (bytes.isNotEmpty) {
              final mime = ImageUtils.detectMimeFromBytes(bytes);
              final ext = ImageUtils.extensionFromMime(mime);
              final hash = ImageUtils.sha256Hex(bytes);
              canonicalId = '$hash.$ext';
              localDirty = true;
            }
          } catch (_) {}
        } else if (cachedHashValid) {
          canonicalId = a.contentHash!.trim();
        }

        if (canonicalId != null) {
          if (fileExists) {
            final needsUpdate = a.contentHash != canonicalId ||
                (fileStamp != null && a.sourceFileStamp != fileStamp);
            if (needsUpdate) localDirty = true;
            final cachedLocal = needsUpdate
                ? a.copyWith(
                    contentHash: canonicalId,
                    sourceFileStamp: fileStamp,
                  )
                : a;
            updatedLocal.add(cachedLocal);
            // 仅当直连原文件在磁盘上确实存在时，才登记为本机可用源文件
            syncIdToSourceId[canonicalId] = a.imageId;
          } else {
            // 若直连本地文件已失效但已知内容哈希，回退为标准 ID 以便从本机 ImageStore 或远端自愈恢复
            localDirty = true;
            updatedLocal.add(
              ReferenceAssetItem(
                id: a.id,
                libraryId: a.libraryId,
                name: a.name,
                hasCustomName: a.hasCustomName,
                imageId: canonicalId,
                mimeType: a.mimeType,
                role: a.role,
                note: a.note,
                selectedAsReference: a.selectedAsReference,
                isGeneratedOutput: a.isGeneratedOutput,
                contentHash: canonicalId,
                createdAt: a.createdAt,
                updatedAt: a.updatedAt,
                lastUsedAt: a.lastUsedAt,
              ),
            );
            if (existingStoreImageIds.contains(canonicalId)) {
              syncIdToSourceId[canonicalId] = canonicalId;
            }
          }
          wireAssets.add(
            ReferenceAssetItem(
              id: a.id,
              libraryId: a.libraryId,
              name: a.name,
              hasCustomName: a.hasCustomName,
              imageId: canonicalId,
              mimeType: a.mimeType,
              role: a.role,
              note: a.note,
              selectedAsReference: a.selectedAsReference,
              isGeneratedOutput: a.isGeneratedOutput,
              contentHash: canonicalId,
              createdAt: a.createdAt,
              updatedAt: a.updatedAt,
              lastUsedAt: a.lastUsedAt,
            ),
          );
        } else {
          updatedLocal.add(a);
        }
      } else {
        updatedLocal.add(a);
        // 关键修复：必须校验该图片确实存在于本机 ImageStore 中，否则绝不加入 syncIdToSourceId，
        // 这样上次缺失/未下载的图片在下次同步时会自动被识别并补全下载！
        if (existingStoreImageIds.contains(a.imageId)) {
          syncIdToSourceId[a.imageId] = a.imageId;
        }
        wireAssets.add(a);
      }
    }

    return (
      updatedLocalAssets: updatedLocal,
      wireAssets: wireAssets,
      syncIdToSourceId: syncIdToSourceId,
      localDirty: localDirty,
    );
  }

  static String? _sanitizeAlbumName(String? raw) {
    if (raw == null) return null;
    final cleaned = raw
        .trim()
        .replaceAll(RegExp(r'[/\\<>:"|?*\x00-\x1F]'), '_')
        .replaceAll('..', '_')
        .trim();
    return cleaned.isEmpty ? null : cleaned;
  }

  static Map<String, dynamic> _libraryToWireJson(AssetLibrary lib) {
    // 仅剥离本机私有桌面文件夹路径 linkedFolderPath，保留全部跨端资产库设置（含默认角色、备注、提示词后缀、自动存入及相册同步偏好）
    final safeAlbum = _sanitizeAlbumName(lib.sourceAlbumName);
    return {
      'id': lib.id,
      'name': lib.name,
      'defaultRole': lib.defaultRole.name,
      if (lib.roleNote != null && lib.roleNote!.trim().isNotEmpty)
        'roleNote': lib.roleNote,
      if (lib.defaultPromptSuffix != null &&
          lib.defaultPromptSuffix!.trim().isNotEmpty)
        'defaultPromptSuffix': lib.defaultPromptSuffix,
      'autoSaveGenerated': lib.autoSaveGenerated,
      'sourceAlbumName': ?safeAlbum,
      'syncToAlbum': lib.syncToAlbum,
      'createdAt': lib.createdAt,
      'updatedAt': lib.updatedAt,
    };
  }

  Future<Map<String, int>> _loadLocalTagUsageCounts() async {
    final raw = await db.getKv(_tagUsageKvKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      return _parseTagUsageCounts(decoded);
    } catch (_) {}
    return {};
  }

  Future<void> _saveLocalTagUsageCounts(Map<String, int> counts) async {
    await db.putKv(_tagUsageKvKey, jsonEncode(counts));
  }

  static Map<String, int> _parseTagUsageCounts(dynamic raw) {
    final out = <String, int>{};
    if (raw is Map) {
      raw.forEach((k, v) {
        final key = '$k'.trim().toLowerCase();
        final count = (v as num?)?.toInt() ?? 0;
        if (key.isNotEmpty && count > 0) {
          out[key] = count;
        }
      });
    }
    return out;
  }

  static Map<String, int> mergeTagUsageCounts(
    Map<String, int> local,
    dynamic remoteRaw,
  ) {
    final merged = Map<String, int>.from(local);
    final remote = _parseTagUsageCounts(remoteRaw);
    remote.forEach((k, v) {
      final prev = merged[k] ?? 0;
      if (v > prev) merged[k] = v;
    });
    if (merged.length > 1500) {
      final sorted = merged.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      return Map<String, int>.fromEntries(sorted.take(1500));
    }
    return merged;
  }

  /// 基于 `settingsUpdatedAt` 的精确 LWW 跨端配置合并：
  /// - 绝不把未修改过设置的旧设备覆盖回云端，也不把刚编辑过设置的新设备回滚为旧云端配置；
  /// - 严格保留各设备独立的 `cloudSync` 连接凭据与同步状态。
  static ({
    AppSettings effectiveSettings,
    int effectiveTimestamp,
    bool localUpdated,
    bool needsLocalPersist,
    Map<String, dynamic> wireSettings,
  }) mergeSettingsLww({
    required AppSettings localSettings,
    required dynamic remoteSettingsRaw,
    required int remoteSettingsTs,
    required int fallbackNow,
  }) {
    if (remoteSettingsRaw is Map) {
      final parsedRemote = AppSettings.fromJson(
        Map<String, dynamic>.from(remoteSettingsRaw),
      );
      final rTs = remoteSettingsTs > 0
          ? remoteSettingsTs
          : parsedRemote.settingsUpdatedAt;
      final lTs = localSettings.settingsUpdatedAt;

      if (rTs > lTs) {
        final merged = parsedRemote.copyWith(
          cloudSync: localSettings.cloudSync,
          settingsUpdatedAt: rTs,
        );
        final changed = localSettings.hasSyncableConfigDifference(merged);
        return (
          effectiveSettings: merged,
          effectiveTimestamp: rTs,
          localUpdated: changed,
          needsLocalPersist: changed || lTs != rTs,
          wireSettings: merged.toSyncableJson(),
        );
      }

      if (lTs > rTs) {
        return (
          effectiveSettings: localSettings,
          effectiveTimestamp: lTs,
          localUpdated: false,
          needsLocalPersist: false,
          wireSettings: localSettings.toSyncableJson(),
        );
      }

      // lTs == rTs
      if (rTs == 0) {
        final defaults = AppSettings.defaults();
        final localIsDefault =
            !localSettings.hasSyncableConfigDifference(defaults);
        final remoteIsDefault =
            !parsedRemote.hasSyncableConfigDifference(defaults);
        if (localIsDefault && !remoteIsDefault) {
          final merged = parsedRemote.copyWith(
            cloudSync: localSettings.cloudSync,
            settingsUpdatedAt: fallbackNow,
          );
          return (
            effectiveSettings: merged,
            effectiveTimestamp: fallbackNow,
            localUpdated: true,
            needsLocalPersist: true,
            wireSettings: merged.toSyncableJson(),
          );
        }
        final stamped = localSettings.copyWith(settingsUpdatedAt: fallbackNow);
        return (
          effectiveSettings: stamped,
          effectiveTimestamp: fallbackNow,
          localUpdated: false,
          needsLocalPersist: true,
          wireSettings: stamped.toSyncableJson(),
        );
      }

      return (
        effectiveSettings: localSettings,
        effectiveTimestamp: lTs,
        localUpdated: false,
        needsLocalPersist: false,
        wireSettings: localSettings.toSyncableJson(),
      );
    }

    // 远端尚无配置：将本机配置推送到云端并固定时间戳
    final effectiveTs = localSettings.settingsUpdatedAt > 0
        ? localSettings.settingsUpdatedAt
        : fallbackNow;
    final stamped = localSettings.settingsUpdatedAt > 0
        ? localSettings
        : localSettings.copyWith(settingsUpdatedAt: effectiveTs);
    return (
      effectiveSettings: stamped,
      effectiveTimestamp: effectiveTs,
      localUpdated: false,
      needsLocalPersist: localSettings.settingsUpdatedAt <= 0,
      wireSettings: stamped.toSyncableJson(),
    );
  }

  /// 当仅开启「全平台配置同步」而未开启「资产库图片同步」时，仍双向同步已匹配资产库的元数据设置
  static ({
    List<AssetLibrary> updatedLocalLibs,
    List<AssetLibrary> updatedRemoteLibs,
    bool localChanged,
  }) mergeLibrarySettingsOnly({
    required List<AssetLibrary> localLibs,
    required List<AssetLibrary> remoteLibs,
    required Map<String, int> tombstones,
  }) {
    bool isDeletedLib(AssetLibrary l) {
      final ver = l.updatedAt > l.createdAt ? l.updatedAt : l.createdAt;
      final delAt = tombstones['assetLib:${l.id}'] ?? 0;
      if (delAt > ver) return true;
      final nameKey = l.name.trim().toLowerCase();
      if (nameKey.isNotEmpty) {
        final nameDelAt = tombstones['assetLibName:$nameKey'] ?? 0;
        if (nameDelAt > ver) return true;
      }
      return false;
    }

    final remoteById = <String, AssetLibrary>{};
    final remoteByName = <String, AssetLibrary>{};
    for (final r in remoteLibs) {
      if (isDeletedLib(r)) continue;
      remoteById[r.id] = r;
      final key = r.name.trim().toLowerCase();
      if (key.isNotEmpty) remoteByName.putIfAbsent(key, () => r);
    }

    var localChanged = false;
    final nextLocal = <AssetLibrary>[];
    final localWinnerByRemoteId = <String, AssetLibrary>{};

    for (final l in localLibs) {
      final matched = remoteById[l.id] ?? remoteByName[l.name.trim().toLowerCase()];
      if (matched == null) {
        nextLocal.add(l);
        continue;
      }
      if (matched.updatedAt > l.updatedAt) {
        final merged = l.copyWith(
          name: matched.name,
          defaultRole: matched.defaultRole,
          roleNote: matched.roleNote,
          clearRoleNote: matched.roleNote == null,
          defaultPromptSuffix: matched.defaultPromptSuffix,
          clearPromptSuffix: matched.defaultPromptSuffix == null,
          autoSaveGenerated: matched.autoSaveGenerated,
          syncToAlbum: matched.syncToAlbum,
          sourceAlbumName: matched.sourceAlbumName,
          clearSourceAlbumName: matched.sourceAlbumName == null,
          updatedAt: matched.updatedAt,
        );
        nextLocal.add(merged);
        localChanged = true;
      } else {
        nextLocal.add(l);
        if (l.updatedAt > matched.updatedAt) {
          localWinnerByRemoteId[matched.id] = matched.copyWith(
            name: l.name,
            defaultRole: l.defaultRole,
            roleNote: l.roleNote,
            clearRoleNote: l.roleNote == null,
            defaultPromptSuffix: l.defaultPromptSuffix,
            clearPromptSuffix: l.defaultPromptSuffix == null,
            autoSaveGenerated: l.autoSaveGenerated,
            syncToAlbum: l.syncToAlbum,
            sourceAlbumName: l.sourceAlbumName,
            clearSourceAlbumName: l.sourceAlbumName == null,
            updatedAt: l.updatedAt,
          );
        }
      }
    }

    final nextRemote = remoteLibs
        .map((r) => localWinnerByRemoteId[r.id] ?? r)
        .toList();

    return (
      updatedLocalLibs: nextLocal,
      updatedRemoteLibs: nextRemote,
      localChanged: localChanged,
    );
  }

  /// RFC 3986 规范编码（AWS SigV4 要求空格编为 %20 而非 +，且保留 unreserved 字符 A-Za-z0-9-_.~）
  static String _awsUriEncode(String input, {bool encodeSlash = true}) {
    final bytes = utf8.encode(input);
    final sb = StringBuffer();
    for (final b in bytes) {
      final isUnreserved = (b >= 0x41 && b <= 0x5A) || // A-Z
          (b >= 0x61 && b <= 0x7A) || // a-z
          (b >= 0x30 && b <= 0x39) || // 0-9
          b == 0x2D || // -
          b == 0x5F || // _
          b == 0x2E || // .
          b == 0x7E || // ~
          (!encodeSlash && b == 0x2F); // /
      if (isUnreserved) {
        sb.writeCharCode(b);
      } else {
        sb.write('%');
        sb.write(b.toRadixString(16).toUpperCase().padLeft(2, '0'));
      }
    }
    return sb.toString();
  }

  static String _unescapeXml(String raw) {
    return raw
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'");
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
          pairs.add('${_awsUriEncode(k)}=${_awsUriEncode(v)}');
        }
      }
      return pairs.join('&');
    }();

    final canonicalPath = () {
      if (uri.pathSegments.isEmpty) return '/';
      final encoded = uri.pathSegments.map(_awsUriEncode).join('/');
      final trailingSlash = uri.path.endsWith('/') ? '/' : '';
      return '/$encoded$trailingSlash';
    }();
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

  /// 拼接 S3 / R2 完整对象路径（统一处理 s3Prefix 与相对路径斜杠）
  static String buildS3FullKey(CloudSyncConfig config, String relativeKey) {
    final prefix = config.s3Prefix.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    final rel = relativeKey.replaceFirst(RegExp(r'^/+'), '');
    return prefix.isEmpty ? rel : '$prefix/$rel';
  }

  /// 构造 R2 自定义公网域名直链（自动补全 https:// 并规范斜杠）
  static String buildR2PublicObjectUrl({
    required String publicDomain,
    required String objectKey,
  }) {
    var base = publicDomain.trim().replaceAll(RegExp(r'/+$'), '');
    if (!base.startsWith('http://') && !base.startsWith('https://')) {
      base = 'https://$base';
    }
    final cleanKey = objectKey.replaceFirst(RegExp(r'^/+'), '');
    final encodedKey = cleanKey
        .split('/')
        .where((s) => s.isNotEmpty)
        .map((s) => _awsUriEncode(s, encodeSlash: true))
        .join('/');
    return encodedKey.isEmpty ? base : '$base/$encodedKey';
  }

  /// 构造 AWS SigV4 预签名 GET 直链（当用户未绑定 R2 公网域名时作为无痛兜底）
  static Uri buildS3PresignedGetUri({
    required CloudSyncConfig config,
    required String objectKey,
    int expiresSeconds = 86400,
    DateTime? nowUtc,
  }) {
    final now = (nowUtc ?? DateTime.now()).toUtc();
    final dateStamp =
        '${now.year.toString().padLeft(4, '0')}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final amzDate =
        '${dateStamp}T${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}Z';
    final region = config.s3Region.trim().isEmpty ? 'auto' : config.s3Region.trim();
    final credentialScope = '$dateStamp/$region/s3/aws4_request';

    final baseUri = buildS3ObjectUri(config, objectKey);
    final host = baseUri.hasPort ? '${baseUri.host}:${baseUri.port}' : baseUri.host;
    final qp = <String, String>{
      'X-Amz-Algorithm': 'AWS4-HMAC-SHA256',
      'X-Amz-Credential': '${config.s3AccessKeyId.trim()}/$credentialScope',
      'X-Amz-Date': amzDate,
      'X-Amz-Expires': '${expiresSeconds.clamp(60, 604800)}',
      'X-Amz-SignedHeaders': 'host',
    };

    final sortedKeys = qp.keys.toList()..sort();
    final canonicalQuery = sortedKeys
        .map((k) => '${_awsUriEncode(k)}=${_awsUriEncode(qp[k]!)}')
        .join('&');
    final canonicalPath = baseUri.pathSegments.isEmpty
        ? '/'
        : '/${baseUri.pathSegments.map(_awsUriEncode).join('/')}';
    final canonicalRequest = [
      'GET',
      canonicalPath,
      canonicalQuery,
      'host:$host\n',
      'host',
      'UNSIGNED-PAYLOAD',
    ].join('\n');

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

    return baseUri.replace(
      queryParameters: {
        ...qp,
        'X-Amz-Signature': signature,
      },
    );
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
    final re = RegExp(
      '<(?:[a-zA-Z0-9_-]+:)?$tag>([^<]+)</(?:[a-zA-Z0-9_-]+:)?$tag>',
      caseSensitive: false,
    );
    return re
        .allMatches(xml)
        .map((m) {
          final raw = _unescapeXml(m.group(1)!.trim());
          if (!isWebDav) return raw;
          try {
            return Uri.decodeFull(raw);
          } catch (_) {
            return raw;
          }
        })
        .where((e) => e.isNotEmpty)
        .toList();
  }

  SyncRemoteTransport _adapterFor(CloudSyncConfig config) {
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
    try {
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
    } finally {
      if (adapter is EtagAwareSyncTransport) {
        adapter.close();
      }
    }
  }

  /// 导出本机当前标准化同步快照（供局域网同步服务端响应对端拉取）
  Future<LocalSyncSnapshot> exportLocalSyncSnapshot({
    bool includeSettings = false,
  }) async {
    final tombstones = await _loadTombstones();
    final tasks = await db.loadTasks();
    final cols = await db.loadFavoriteCollections();
    final convs = await db.loadAgentConversations();
    final localLibs = await _loadLocalAssetLibraries();
    final localAssets = await _loadLocalAssetItems();
    final localPacks = await _loadLocalAssetPacks();

    final localImageIds = await imageStore.listImageIds();
    final canon = await _canonicalizeLocalAssets(
      localAssets,
      existingStoreImageIds: localImageIds,
    );
    if (canon.localDirty) {
      await _saveLocalAssetData(localLibs, canon.updatedLocalAssets, localPacks);
    }

    final syncIdToSourceId = <String, String>{
      for (final id in localImageIds) id: id,
      ...canon.syncIdToSourceId,
    };

    final now = DateTime.now().millisecondsSinceEpoch;
    final settings = await db.loadSettings();
    final settingsCopy = includeSettings ? settings.toSyncableJson() : null;
    final tagUsage = includeSettings ? await _loadLocalTagUsageCounts() : null;

    final manifest = <String, dynamic>{
      'version': 2,
      'updatedAt': now,
      'tombstones': tombstones,
      'tasks': tasks.map((e) => e.toJson()).toList(),
      'collections': cols.map((e) => e.toJson()).toList(),
      'agentConversations': convs.map((e) => e.toJson()).toList(),
      'assetLibraries': localLibs.map(_libraryToWireJson).toList(),
      'assetItems': canon.wireAssets.map((e) => e.toJson()).toList(),
      'assetPacks': localPacks.map((e) => e.toJson()).toList(),
      if (settingsCopy != null) ...{
        'settings': settingsCopy,
        'settingsUpdatedAt': settings.settingsUpdatedAt,
        if (tagUsage != null && tagUsage.isNotEmpty)
          'tagAutocompleteUsage': tagUsage,
      },
    };

    return LocalSyncSnapshot(
      manifest: manifest,
      availableImageIds: syncIdToSourceId.keys.toSet(),
      syncIdToSourceId: syncIdToSourceId,
    );
  }

  /// 将对端合并完成的最终 manifest 落地写入本机（供局域网同步服务端在收到对端推送后即时合并）
  Future<CloudSyncSummary> applyIncomingMergedManifest(
    Map<String, dynamic> incomingManifest, {
    required CloudSyncConfig options,
  }) async {
    return _withSyncLock(() => _applyIncomingMergedManifestLocked(
          incomingManifest,
          options: options,
        ));
  }

  Future<CloudSyncSummary> _applyIncomingMergedManifestLocked(
    Map<String, dynamic> incomingManifest, {
    required CloudSyncConfig options,
  }) async {
    final localTombstones = await _loadTombstones();
    final remoteTombstones = _parseTombstones(incomingManifest['tombstones']);
    final mergedTombstones = _mergeTombstones(localTombstones, remoteTombstones);

    var mergedTaskCount = 0;
    var mergedColCount = 0;
    var mergedConvCount = 0;
    var mergedLibCount = 0;
    var mergedAssetCount = 0;
    var mergedPackCount = 0;
    var settingsUpdated = false;

    if (options.syncTasksAndImages && incomingManifest['tasks'] is List) {
      final localTasks = await db.loadTasks();
      final remoteTasks = _parseTasks(incomingManifest['tasks']);
      final mergedTasks = mergeTasks(localTasks, remoteTasks, mergedTombstones);
      mergedTaskCount = mergedTasks.length;

      final localCols = await db.loadFavoriteCollections();
      final remoteCols = _parseCollections(incomingManifest['collections']);
      final mergedCols = _mergeCollections(localCols, remoteCols, mergedTombstones);
      mergedColCount = mergedCols.length;

      final localConvs = await db.loadAgentConversations();
      final remoteConvs = _parseConversations(incomingManifest['agentConversations']);
      final mergedConvs = _mergeConversations(localConvs, remoteConvs, mergedTombstones);
      mergedConvCount = mergedConvs.length;

      await _persistGalleryData(mergedTasks, mergedCols, mergedConvs, mergedTombstones);
    }

    if (options.syncAssetLibraries && incomingManifest['assetLibraries'] is List) {
      final localLibs = await _loadLocalAssetLibraries();
      final localAssets = await _loadLocalAssetItems();
      final localPacks = await _loadLocalAssetPacks();
      final localImageIds = await imageStore.listImageIds();
      final canon = await _canonicalizeLocalAssets(
        localAssets,
        existingStoreImageIds: localImageIds,
      );

      final remoteLibs = _parseAssetLibraries(incomingManifest['assetLibraries']);
      final allRemoteAssets = _parseAssetItems(incomingManifest['assetItems']);
      final remotePacks = _parseAssetPacks(incomingManifest['assetPacks']);
      final remoteAssets = _filterIncomingAssetsByMode(
        allRemoteAssets,
        remotePacks: remotePacks,
        localExistingSyncIds: {
          ...localImageIds,
          ...canon.syncIdToSourceId.keys,
        },
        mode: options.assetSyncMode,
      );

      final merged = mergeAssetLibraryBundle(
        localLibs: localLibs,
        localAssets: canon.updatedLocalAssets,
        localPacks: localPacks,
        remoteLibs: remoteLibs,
        remoteAssets: remoteAssets,
        remotePacks: remotePacks,
        tombstones: mergedTombstones,
      );

      // 若目标库为桌面直连文件夹，且新同步进来的图片已经在 ImageStore 中，则顺手落盘到直连文件夹
      final hydratedAssets = await _materializeLinkedFolderAssets(
        merged.libraries,
        merged.localAssets,
      );
      await _saveLocalAssetData(merged.libraries, hydratedAssets, merged.packs);
      mergedLibCount = merged.libraries.length;
      mergedAssetCount = hydratedAssets.length;
      mergedPackCount = merged.packs.length;
    }

    if (options.syncConfigs) {
      if (!options.syncAssetLibraries && incomingManifest['assetLibraries'] is List) {
        final localLibs = await _loadLocalAssetLibraries();
        final remoteLibs = _parseAssetLibraries(incomingManifest['assetLibraries']);
        final libSettingsMerge = mergeLibrarySettingsOnly(
          localLibs: localLibs,
          remoteLibs: remoteLibs,
          tombstones: mergedTombstones,
        );
        if (libSettingsMerge.localChanged) {
          final localAssets = await _loadLocalAssetItems();
          final localPacks = await _loadLocalAssetPacks();
          await _saveLocalAssetData(
            libSettingsMerge.updatedLocalLibs,
            localAssets,
            localPacks,
          );
          mergedLibCount = libSettingsMerge.updatedLocalLibs.length;
          settingsUpdated = true;
        }
      }
      if (incomingManifest['settings'] is Map) {
        final currentSettings = await db.loadSettings();
        final remoteSettingsTs =
            (incomingManifest['settingsUpdatedAt'] as num?)?.toInt() ?? 0;
        final res = mergeSettingsLww(
          localSettings: currentSettings,
          remoteSettingsRaw: incomingManifest['settings'],
          remoteSettingsTs: remoteSettingsTs,
          fallbackNow: DateTime.now().millisecondsSinceEpoch,
        );
        if (res.needsLocalPersist) {
          await db.saveSettings(res.effectiveSettings);
        }
        if (res.localUpdated) {
          settingsUpdated = true;
        }
      }
      if (incomingManifest['tagAutocompleteUsage'] is Map) {
        final localUsage = await _loadLocalTagUsageCounts();
        final mergedUsage = mergeTagUsageCounts(
          localUsage,
          incomingManifest['tagAutocompleteUsage'],
        );
        if (jsonEncode(mergedUsage) != jsonEncode(localUsage)) {
          await _saveLocalTagUsageCounts(mergedUsage);
        }
      }
    }

    await _withTombstoneLock(() async {
      final latestLocal = await _loadTombstones();
      final finalTombstones = _mergeTombstones(latestLocal, mergedTombstones);
      await db.putKv(_tombstonesKey, jsonEncode(finalTombstones));
    });
    return CloudSyncSummary(
      mergedTasks: mergedTaskCount,
      mergedCollections: mergedColCount,
      mergedConversations: mergedConvCount,
      mergedAssetLibraries: mergedLibCount,
      mergedAssetItems: mergedAssetCount,
      mergedAssetPacks: mergedPackCount,
      settingsUpdated: settingsUpdated,
    );
  }

  /// 执行一次完整的云端（S3 / WebDAV）双向增量合并同步
  Future<CloudSyncSummary> syncNow(
    CloudSyncConfig config, {
    void Function(CloudSyncProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    if (!config.isConfigured) {
      throw Exception('请先填写完整的云同步配置并启用同步');
    }
    final adapter = _adapterFor(config);
    try {
      return await syncWithTransport(
        adapter,
        config,
        onProgress: onProgress,
        cancelToken: cancelToken,
        updateLastSyncAt: true,
      );
    } finally {
      if (adapter is EtagAwareSyncTransport) {
        adapter.close();
      }
    }
  }

  /// 强制使用云端数据完全覆盖本机全部画廊、资产库与图片（只读云端、不回写云端，先完整拉取校验再替换本机）
  Future<CloudSyncSummary> forceOverwriteFromCloud(
    CloudSyncConfig config, {
    void Function(CloudSyncProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    if (!config.isConfigured) {
      throw Exception('请先填写完整的云同步配置并启用同步');
    }
    final adapter = _adapterFor(config);
    try {
      return await forceOverwriteFromTransport(
        adapter,
        config,
        onProgress: onProgress,
        cancelToken: cancelToken,
        updateLastSyncAt: true,
      );
    } finally {
      if (adapter is EtagAwareSyncTransport) {
        adapter.close();
      }
    }
  }

  /// 使用任意远端传输通道执行「云端强制覆盖本机全部资产」（绝不覆写远端；拉取取消或云端为空时保留本机不动）
  Future<CloudSyncSummary> forceOverwriteFromTransport(
    SyncRemoteTransport adapter,
    CloudSyncConfig config, {
    void Function(CloudSyncProgress progress)? onProgress,
    CancelToken? cancelToken,
    bool updateLastSyncAt = true,
  }) async {
    return _withSyncLock(() => _forceOverwriteFromTransportLocked(
          adapter,
          config,
          onProgress: onProgress,
          cancelToken: cancelToken,
          updateLastSyncAt: updateLastSyncAt,
        ));
  }

  Future<CloudSyncSummary> _forceOverwriteFromTransportLocked(
    SyncRemoteTransport adapter,
    CloudSyncConfig config, {
    void Function(CloudSyncProgress progress)? onProgress,
    CancelToken? cancelToken,
    bool updateLastSyncAt = true,
  }) async {
    onProgress?.call(const CloudSyncProgress('正在连接云端并校验索引…'));
    await adapter.ensureBaseDir();

    // 1. 拉取并严格校验远端 manifest（云端不存在或损坏时直接中止，绝不误清本机）
    final remoteBytes = await adapter.getBytes(
      _manifestFileName,
      cancelToken: cancelToken,
    );
    if (remoteBytes == null || remoteBytes.isEmpty) {
      throw Exception('云端尚未找到同步索引 (manifest.json)，已中止覆盖以保护本机数据');
    }
    Map<String, dynamic> remoteManifest;
    try {
      final decoded = jsonDecode(utf8.decode(remoteBytes));
      if (decoded is! Map) {
        throw const FormatException('manifest 根节点不是 JSON 对象');
      }
      remoteManifest = Map<String, dynamic>.from(decoded);
    } catch (e) {
      throw FormatException('云端同步索引 manifest.json 损坏或格式异常，已中止强制覆盖：$e');
    }

    // 2. 仅以云端墓碑与云端记录为准（忽略本机一切本地记录与旧墓碑）
    final remoteTombstones = _parseTombstones(remoteManifest['tombstones']);
    final remoteTasks = mergeTasks(
      const [],
      _parseTasks(remoteManifest['tasks']),
      remoteTombstones,
    );
    final remoteCols = _mergeCollections(
      const [],
      _parseCollections(remoteManifest['collections']),
      remoteTombstones,
    );
    final remoteConvs = _mergeConversations(
      const [],
      _parseConversations(remoteManifest['agentConversations']),
      remoteTombstones,
    );
    final remoteAssetBundle = mergeAssetLibraryBundle(
      localLibs: const [],
      localAssets: const [],
      localPacks: const [],
      remoteLibs: _parseAssetLibraries(remoteManifest['assetLibraries']),
      remoteAssets: _parseAssetItems(remoteManifest['assetItems']),
      remotePacks: _parseAssetPacks(remoteManifest['assetPacks']),
      tombstones: remoteTombstones,
    );

    final wantedImageIds = <String>{
      ..._collectReferencedImageIds(remoteTasks, remoteConvs),
      for (final a in remoteAssetBundle.localAssets)
        if (!ImageStore.isLinkedFileId(a.imageId)) a.imageId,
    };

    // 3. 下载所有本机缺失的云端图片（全部下载完成后再替换本机 DB，确保中途取消不破坏本机）
    var downloadedImages = 0;
    var missingRemoteImages = 0;
    var cachedDirectUrls = 0;
    final confirmedRemoteImageIds = <String>{};

    final localImageIds = await imageStore.listImageIds();
    if (wantedImageIds.isNotEmpty) {
      onProgress?.call(const CloudSyncProgress('正在比对云端图片列表…'));
      final remoteImageKeys = await adapter.listImageNames(cancelToken: cancelToken);
      confirmedRemoteImageIds.addAll(remoteImageKeys);

      final toDownload = wantedImageIds
          .where((id) => !localImageIds.contains(id) && remoteImageKeys.contains(id))
          .toList();
      final toProbeMissing = wantedImageIds
          .where((id) => !localImageIds.contains(id) && !remoteImageKeys.contains(id))
          .toList();

      await _runPool(
        items: toDownload,
        concurrency: config.concurrency,
        cancelToken: cancelToken,
        worker: (id, idx) async {
          onProgress?.call(
            CloudSyncProgress(
              '下载云端图片 (${idx + 1}/${toDownload.length})',
              idx + 1,
              toDownload.length,
            ),
          );
          final bytes = await _withRetry(
            () => adapter.getBytes('images/$id', cancelToken: cancelToken),
            cancelToken: cancelToken,
          );
          if (bytes == null || bytes.isEmpty) {
            missingRemoteImages++;
            return;
          }
          await imageStore.saveRawWithId(id, bytes);
          confirmedRemoteImageIds.add(id);
          downloadedImages++;
        },
      );

      if (toProbeMissing.isNotEmpty) {
        await _runPool(
          items: toProbeMissing,
          concurrency: config.concurrency,
          cancelToken: cancelToken,
          worker: (id, idx) async {
            onProgress?.call(
              CloudSyncProgress(
                '补全拉取云端图片 (${idx + 1}/${toProbeMissing.length})',
                idx + 1,
                toProbeMissing.length,
              ),
            );
            final bytes = await _withRetry(
              () => adapter.getBytes('images/$id', cancelToken: cancelToken),
              cancelToken: cancelToken,
            );
            if (bytes == null || bytes.isEmpty) {
              missingRemoteImages++;
              return;
            }
            await imageStore.saveRawWithId(id, bytes);
            confirmedRemoteImageIds.add(id);
            downloadedImages++;
          },
        );
      }
    }

    if (cancelToken?.isCancelled == true) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: _manifestFileName),
        reason: '强制覆盖已取消',
      );
    }

    // 4. 全量覆盖本机画廊、收藏夹、Agent 对话、资产库、套组与墓碑
    onProgress?.call(const CloudSyncProgress('正在用云端数据覆盖本机…'));
    await db.clearTasksAndConversations();
    for (final t in remoteTasks) {
      await db.putTask(t);
    }
    for (final c in remoteCols) {
      await db.putFavoriteCollection(c);
    }
    for (final conv in remoteConvs) {
      await db.putAgentConversation(conv);
    }
    await _saveLocalAssetData(
      remoteAssetBundle.libraries,
      remoteAssetBundle.localAssets,
      remoteAssetBundle.packs,
    );
    await _withTombstoneLock(() async {
      await db.putKv(_tombstonesKey, jsonEncode(remoteTombstones));
    });

    // 清理本机 ImageStore 中不再被云端数据引用的旧图片（严禁触碰外部 local: 文件）
    final latestLocalStoreIds = await imageStore.listImageIds();
    await imageStore.deleteIfUnreferenced(latestLocalStoreIds, wantedImageIds);

    // 5. 可选覆盖配置（保留本机 cloudSync 凭据）并刷新 R2 公网直链缓存
    var currentSettings = await db.loadSettings();
    var settingsUpdated = false;
    if (config.syncConfigs) {
      if (remoteManifest['settings'] is Map) {
        final remoteTs =
            (remoteManifest['settingsUpdatedAt'] as num?)?.toInt() ?? 0;
        final parsed = AppSettings.fromJson(
          Map<String, dynamic>.from(remoteManifest['settings'] as Map),
        );
        final effectiveTs = remoteTs > 0
            ? remoteTs
            : (parsed.settingsUpdatedAt > 0
                ? parsed.settingsUpdatedAt
                : DateTime.now().millisecondsSinceEpoch);
        final overwritten = parsed.copyWith(
          cloudSync: currentSettings.cloudSync,
          settingsUpdatedAt: effectiveTs,
        );
        currentSettings = overwritten;
        await db.saveSettings(overwritten);
        settingsUpdated = true;
      }
      if (remoteManifest['tagAutocompleteUsage'] is Map) {
        final remoteUsage =
            _parseTagUsageCounts(remoteManifest['tagAutocompleteUsage']);
        await _saveLocalTagUsageCounts(remoteUsage);
      }
    }

    if (config.protocol == CloudSyncProtocol.s3 && config.hasS3Credentials) {
      final imgHostCfg = currentSettings.imageHost;
      final isDedicatedPublicR2 =
          imgHostCfg.type == ImageHostTypes.cloudflareR2 &&
              imgHostCfg.hasDedicatedR2Bucket(config);
      if (isDedicatedPublicR2) {
        final publicDomain = ImageHostService.resolveR2PublicDomain(
          imgHostCfg,
          config,
        );
        if (publicDomain.isNotEmpty) {
          final targetR2 = ImageHostService.resolveR2TargetConfig(
            imgHostCfg,
            config,
          );
          final publicAdapter = _adapterFor(targetR2);
          try {
            if (publicAdapter is _S3Adapter) {
              final cacheBatch = <String, String>{};
              for (final folder in const ['reference', 'images']) {
                final names = await publicAdapter.listNamesUnderFolder(
                  folder,
                  cancelToken: cancelToken,
                );
                for (final imageId in names) {
                  final dot = imageId.indexOf('.');
                  final hashHex = dot > 0 ? imageId.substring(0, dot) : imageId;
                  if (hashHex.length != 64) continue;
                  final fullKey = buildS3FullKey(targetR2, '$folder/$imageId');
                  final directUrl = buildR2PublicObjectUrl(
                    publicDomain: publicDomain,
                    objectKey: fullKey,
                  );
                  final cacheKey = ImageHostService.buildR2CacheKey(
                    cloudSync: targetR2,
                    publicDomain: publicDomain,
                    sha256Hex: hashHex,
                  );
                  cacheBatch[cacheKey] = directUrl;
                }
              }
              if (cacheBatch.isNotEmpty) {
                await db.putHostedImageUrlsBatch(cacheBatch);
                cachedDirectUrls = cacheBatch.length;
              }
            }
          } catch (_) {
          } finally {
            if (publicAdapter is EtagAwareSyncTransport) {
              publicAdapter.close();
            }
          }
        }
      } else if (confirmedRemoteImageIds.isNotEmpty) {
        final effectivePublicDomain = ImageHostService.resolveR2PublicDomain(
          imgHostCfg.type == ImageHostTypes.cloudflareR2
              ? imgHostCfg
              : const ImageHostConfig(type: ImageHostTypes.cloudflareR2),
          config,
        );
        if (effectivePublicDomain.isNotEmpty) {
          final cacheBatch = <String, String>{};
          for (final imageId in confirmedRemoteImageIds) {
            final dot = imageId.indexOf('.');
            final hashHex = dot > 0 ? imageId.substring(0, dot) : imageId;
            if (hashHex.length != 64) continue;
            final fullKey = buildS3FullKey(config, 'images/$imageId');
            final directUrl = buildR2PublicObjectUrl(
              publicDomain: effectivePublicDomain,
              objectKey: fullKey,
            );
            final cacheKey = ImageHostService.buildR2CacheKey(
              cloudSync: config,
              publicDomain: effectivePublicDomain,
              sha256Hex: hashHex,
            );
            cacheBatch[cacheKey] = directUrl;
          }
          if (cacheBatch.isNotEmpty) {
            await db.putHostedImageUrlsBatch(cacheBatch);
            cachedDirectUrls = cacheBatch.length;
          }
        }
      }
    }

    if (updateLastSyncAt) {
      final now = DateTime.now().millisecondsSinceEpoch;
      await db.saveSettings(
        currentSettings.copyWith(cloudSync: config.copyWith(lastSyncAt: now)),
      );
    }

    return CloudSyncSummary(
      uploadedImages: 0,
      downloadedImages: downloadedImages,
      missingRemoteImages: missingRemoteImages,
      cachedDirectUrls: cachedDirectUrls,
      mergedTasks: remoteTasks.length,
      mergedCollections: remoteCols.length,
      mergedConversations: remoteConvs.length,
      mergedAssetLibraries: remoteAssetBundle.libraries.length,
      mergedAssetItems: remoteAssetBundle.localAssets.length,
      mergedAssetPacks: remoteAssetBundle.packs.length,
      settingsUpdated: settingsUpdated,
    );
  }

  /// 使用任意远端传输通道（S3 / WebDAV / 局域网直连）执行完整双向增量合并同步
  Future<CloudSyncSummary> syncWithTransport(
    SyncRemoteTransport adapter,
    CloudSyncConfig config, {
    void Function(CloudSyncProgress progress)? onProgress,
    CancelToken? cancelToken,
    bool updateLastSyncAt = true,
  }) async {
    return _withSyncLock(() => _syncWithTransportLocked(
          adapter,
          config,
          onProgress: onProgress,
          cancelToken: cancelToken,
          updateLastSyncAt: updateLastSyncAt,
        ));
  }

  Future<CloudSyncSummary> _syncWithTransportLocked(
    SyncRemoteTransport adapter,
    CloudSyncConfig config, {
    void Function(CloudSyncProgress progress)? onProgress,
    CancelToken? cancelToken,
    bool updateLastSyncAt = true,
  }) async {
    onProgress?.call(const CloudSyncProgress('正在连接对端存储…'));
    await adapter.ensureBaseDir();

    // 1. 拉取远端 manifest（记录 ETag；若非空但解析失败则立即中止，绝不将损坏响应当空对象覆写云端！）
    onProgress?.call(const CloudSyncProgress('正在拉取远端索引…'));
    Map<String, dynamic> remoteManifest = {};
    String? remoteManifestEtag;
    Uint8List? remoteBytes;
    if (adapter is EtagAwareSyncTransport) {
      final fetched = await adapter.getBytesWithEtag(
        _manifestFileName,
        cancelToken: cancelToken,
      );
      remoteBytes = fetched.bytes;
      remoteManifestEtag = fetched.etag;
    } else {
      remoteBytes = await adapter.getBytes(
        _manifestFileName,
        cancelToken: cancelToken,
      );
    }
    if (remoteBytes != null && remoteBytes.isNotEmpty) {
      try {
        final decoded = jsonDecode(utf8.decode(remoteBytes));
        if (decoded is! Map) {
          throw const FormatException('manifest 根节点不是 JSON 对象');
        }
        remoteManifest = Map<String, dynamic>.from(decoded);
      } catch (e) {
        throw FormatException(
          '远端同步索引 manifest.json 损坏或格式异常，已中止同步以防止覆盖云端数据：$e',
        );
      }
    }

    // 2. 合并删除墓碑
    final localTombstones = await _loadTombstones();
    final remoteTombstones = _parseTombstones(remoteManifest['tombstones']);
    final mergedTombstones = _mergeTombstones(localTombstones, remoteTombstones);

    var uploadedImages = 0;
    var downloadedImages = 0;
    var missingRemoteImages = 0;
    var cachedDirectUrls = 0;
    final confirmedRemoteImageIds = <String>{};
    var mergedTaskCount = 0;
    var mergedColCount = 0;
    var mergedConvCount = 0;
    var mergedLibCount = 0;
    var mergedAssetCount = 0;
    var mergedPackCount = 0;
    var settingsUpdated = false;

    List<TaskRecord> mergedTasks = await db.loadTasks();
    List<FavoriteCollection> mergedCols = await db.loadFavoriteCollections();
    List<AgentConversation> mergedConvs = await db.loadAgentConversations();

    final localImageIds = await imageStore.listImageIds();
    final syncIdToSourceId = <String, String>{
      for (final id in localImageIds) id: id,
    };
    final wantedImageIds = <String>{};

    // 3. 合并画廊（任务、收藏夹、Agent 对话）
    if (config.syncTasksAndImages) {
      final remoteTasks = _parseTasks(remoteManifest['tasks']);
      mergedTasks = mergeTasks(mergedTasks, remoteTasks, mergedTombstones);
      mergedTaskCount = mergedTasks.length;

      final remoteCols = _parseCollections(remoteManifest['collections']);
      mergedCols = _mergeCollections(mergedCols, remoteCols, mergedTombstones);
      mergedColCount = mergedCols.length;

      final remoteConvs = _parseConversations(remoteManifest['agentConversations']);
      mergedConvs = _mergeConversations(mergedConvs, remoteConvs, mergedTombstones);
      mergedConvCount = mergedConvs.length;

      wantedImageIds.addAll(_collectReferencedImageIds(mergedTasks, mergedConvs));
    }

    // 4. 合并角色与风格资产库（含桌面直连文件夹无痛跨端桥接）
    List<AssetLibrary> mergedLibs = const [];
    List<ReferenceAssetItem> mergedLocalAssets = const [];
    List<ReferenceAssetItem> mergedWireAssets = const [];
    List<ReferenceAssetPack> mergedPacks = const [];

    if (config.syncAssetLibraries) {
      onProgress?.call(const CloudSyncProgress('正在整理与合并角色资产库…'));
      final localLibs = await _loadLocalAssetLibraries();
      final localAssets = await _loadLocalAssetItems();
      final localPacks = await _loadLocalAssetPacks();
      final canon = await _canonicalizeLocalAssets(
        localAssets,
        existingStoreImageIds: localImageIds,
      );
      syncIdToSourceId.addAll(canon.syncIdToSourceId);

      final remoteLibs = _parseAssetLibraries(remoteManifest['assetLibraries']);
      final allRemoteAssets = _parseAssetItems(remoteManifest['assetItems']);
      final remotePacks = _parseAssetPacks(remoteManifest['assetPacks']);

      // 完整合并用于写回远端 manifest（不丢失未勾选条目）；
      // 若本机选择 pinnedOnly（仅同步勾选参考图），本机仅落盘已勾选/套组引用/本机已有的条目，避免产生无图灰块！
      final fullBundle = mergeAssetLibraryBundle(
        localLibs: localLibs,
        localAssets: canon.updatedLocalAssets,
        localPacks: localPacks,
        remoteLibs: remoteLibs,
        remoteAssets: allRemoteAssets,
        remotePacks: remotePacks,
        tombstones: mergedTombstones,
      );
      final localBundle = config.assetSyncMode == AssetSyncMode.all
          ? fullBundle
          : mergeAssetLibraryBundle(
              localLibs: localLibs,
              localAssets: canon.updatedLocalAssets,
              localPacks: localPacks,
              remoteLibs: remoteLibs,
              remoteAssets: _filterIncomingAssetsByMode(
                allRemoteAssets,
                remotePacks: remotePacks,
                localExistingSyncIds: syncIdToSourceId.keys.toSet(),
                mode: config.assetSyncMode,
              ),
              remotePacks: remotePacks,
              tombstones: mergedTombstones,
            );
      mergedLibs = localBundle.libraries;
      mergedLocalAssets = localBundle.localAssets;
      mergedWireAssets = fullBundle.wireAssets;
      mergedPacks = localBundle.packs;

      mergedLibCount = mergedLibs.length;
      mergedAssetCount = mergedLocalAssets.length;
      mergedPackCount = mergedPacks.length;

      // 依据同步策略收集需要双向传输的资产库图片 ID
      final packReferencedAssetIds = <String>{
        for (final pack in fullBundle.packs) ...pack.assetIds,
      };
      for (final wireItem in fullBundle.wireAssets) {
        if (ImageStore.isLinkedFileId(wireItem.imageId)) continue;
        final shouldSyncImage = config.assetSyncMode == AssetSyncMode.all ||
            wireItem.selectedAsReference ||
            packReferencedAssetIds.contains(wireItem.id);
        if (shouldSyncImage) {
          wantedImageIds.add(wireItem.imageId);
        }
      }
    }

    // 5. 并发增量上传 / 下载缺失图片（画廊 + 资产库统一按内容哈希去重）
    if (wantedImageIds.isNotEmpty) {
      onProgress?.call(const CloudSyncProgress('正在比对增量图片列表…'));
      final remoteImageKeys = await adapter.listImageNames(cancelToken: cancelToken);
      confirmedRemoteImageIds.addAll(remoteImageKeys);

      final toUpload = wantedImageIds
          .where((id) =>
              syncIdToSourceId.containsKey(id) && !remoteImageKeys.contains(id))
          .toList();
      final toDownload = wantedImageIds
          .where((id) =>
              !syncIdToSourceId.containsKey(id) && remoteImageKeys.contains(id))
          .toList();
      // 兜底直拉：若远端列举接口不完整/被限制/未包含某些本机缺失的图片，直接按 images/<id> 尝试拉取（404 静默跳过）
      final toProbeMissing = wantedImageIds
          .where((id) =>
              !syncIdToSourceId.containsKey(id) && !remoteImageKeys.contains(id))
          .toList();

      await _runPool(
        items: toUpload,
        concurrency: config.concurrency,
        cancelToken: cancelToken,
        worker: (id, idx) async {
          onProgress?.call(
            CloudSyncProgress(
              '上传增量图片 (${idx + 1}/${toUpload.length})',
              idx + 1,
              toUpload.length,
            ),
          );
          final sourceId = syncIdToSourceId[id] ?? id;
          final bytes = await imageStore.readBytes(sourceId);
          if (bytes == null || bytes.isEmpty) return;
          final mime = ImageUtils.detectMimeFromBytes(bytes);
          await _withRetry(
            () => adapter.putBytes(
              'images/$id',
              bytes,
              contentType: mime,
              cancelToken: cancelToken,
            ),
            cancelToken: cancelToken,
          );
          confirmedRemoteImageIds.add(id);
          uploadedImages++;
        },
      );

      await _runPool(
        items: toDownload,
        concurrency: config.concurrency,
        cancelToken: cancelToken,
        worker: (id, idx) async {
          onProgress?.call(
            CloudSyncProgress(
              '下载缺失图片 (${idx + 1}/${toDownload.length})',
              idx + 1,
              toDownload.length,
            ),
          );
          final bytes = await _withRetry(
            () => adapter.getBytes('images/$id', cancelToken: cancelToken),
            cancelToken: cancelToken,
          );
          if (bytes == null || bytes.isEmpty) {
            missingRemoteImages++;
            return;
          }
          await imageStore.saveRawWithId(id, bytes);
          downloadedImages++;
        },
      );

      if (toProbeMissing.isNotEmpty) {
        await _runPool(
          items: toProbeMissing,
          concurrency: config.concurrency,
          cancelToken: cancelToken,
          worker: (id, idx) async {
            onProgress?.call(
              CloudSyncProgress(
                '补全校验缺失图片 (${idx + 1}/${toProbeMissing.length})',
                idx + 1,
                toProbeMissing.length,
              ),
            );
            final bytes = await _withRetry(
              () => adapter.getBytes('images/$id', cancelToken: cancelToken),
              cancelToken: cancelToken,
            );
            if (bytes == null || bytes.isEmpty) {
              missingRemoteImages++;
              return;
            }
            await imageStore.saveRawWithId(id, bytes);
            confirmedRemoteImageIds.add(id);
            downloadedImages++;
          },
        );
      }
    }

    // 若图片传输期间用户取消同步，立即中止且绝不把半成品写入本地 DB 或远端 manifest
    if (cancelToken?.isCancelled == true) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: _manifestFileName),
        reason: '同步已取消',
      );
    }

    // 5.5 传输完成后重新读取最新本地状态做二次合并，防止长耗时图片传输期间用户的并发本地修改被旧快照覆盖
    final freshLocalTombstones = await _loadTombstones();
    final finalMergedTombstones = _mergeTombstones(
      _mergeTombstones(freshLocalTombstones, localTombstones),
      remoteTombstones,
    );

    if (config.syncTasksAndImages) {
      final latestLocalTasks = await db.loadTasks();
      final remoteTasks = _parseTasks(remoteManifest['tasks']);
      mergedTasks = mergeTasks(latestLocalTasks, remoteTasks, finalMergedTombstones);
      mergedTaskCount = mergedTasks.length;

      final latestLocalCols = await db.loadFavoriteCollections();
      final remoteCols = _parseCollections(remoteManifest['collections']);
      mergedCols = _mergeCollections(latestLocalCols, remoteCols, finalMergedTombstones);
      mergedColCount = mergedCols.length;

      final latestLocalConvs = await db.loadAgentConversations();
      final remoteConvs = _parseConversations(remoteManifest['agentConversations']);
      mergedConvs = _mergeConversations(latestLocalConvs, remoteConvs, finalMergedTombstones);
      mergedConvCount = mergedConvs.length;
    }

    if (config.syncAssetLibraries) {
      final latestLibs = await _loadLocalAssetLibraries();
      final latestAssets = await _loadLocalAssetItems();
      final latestPacks = await _loadLocalAssetPacks();
      final latestStoreIds = await imageStore.listImageIds();
      final latestCanon = await _canonicalizeLocalAssets(
        latestAssets,
        existingStoreImageIds: latestStoreIds,
        includeFileHash: false,
      );
      final latestSyncIds = <String>{
        ...latestStoreIds,
        ...latestCanon.syncIdToSourceId.keys,
      };
      final remoteLibs = _parseAssetLibraries(remoteManifest['assetLibraries']);
      final allRemoteAssets = _parseAssetItems(remoteManifest['assetItems']);
      final remotePacks = _parseAssetPacks(remoteManifest['assetPacks']);
      final fullBundle = mergeAssetLibraryBundle(
        localLibs: latestLibs,
        localAssets: latestCanon.updatedLocalAssets,
        localPacks: latestPacks,
        remoteLibs: remoteLibs,
        remoteAssets: allRemoteAssets,
        remotePacks: remotePacks,
        tombstones: finalMergedTombstones,
      );
      final localBundle = config.assetSyncMode == AssetSyncMode.all
          ? fullBundle
          : mergeAssetLibraryBundle(
              localLibs: latestLibs,
              localAssets: latestCanon.updatedLocalAssets,
              localPacks: latestPacks,
              remoteLibs: remoteLibs,
              remoteAssets: _filterIncomingAssetsByMode(
                allRemoteAssets,
                remotePacks: remotePacks,
                localExistingSyncIds: latestSyncIds,
                mode: config.assetSyncMode,
              ),
              remotePacks: remotePacks,
              tombstones: finalMergedTombstones,
            );
      mergedLibs = localBundle.libraries;
      mergedLocalAssets = localBundle.localAssets;
      mergedWireAssets = fullBundle.wireAssets;
      mergedPacks = localBundle.packs;
      mergedLibCount = mergedLibs.length;
      mergedAssetCount = mergedLocalAssets.length;
      mergedPackCount = mergedPacks.length;
    }

    // 6. 落盘合并后的画廊与资产库（桌面直连文件夹库自动把新下载图片写入对应本地目录）
    if (config.syncTasksAndImages) {
      await _persistGalleryData(
        mergedTasks,
        mergedCols,
        mergedConvs,
        finalMergedTombstones,
      );
    }
    if (config.syncAssetLibraries) {
      final hydratedAssets = await _materializeLinkedFolderAssets(
        mergedLibs,
        mergedLocalAssets,
      );
      await _saveLocalAssetData(mergedLibs, hydratedAssets, mergedPacks);
      mergedAssetCount = hydratedAssets.length;
    }

    // 7. 可选配置同步（保留本机 cloudSync 凭据与局域网记忆不被覆盖）
    AppSettings currentSettings = await db.loadSettings();
    Map<String, dynamic>? syncedSettingsJson;

    // 7.5 同步期间自动缓存 R2 公网直链到本地 SQLite：
    // - 若配置了独立公开图床 Bucket：扫描公开图床桶的 reference/ 与 images/ 写入直链缓存（绝不暴露私有同步桶）；
    // - 兼容旧同桶模式：沿用私有桶 s3PublicUrl 缓存已确认同步的图片直链。
    if (config.protocol == CloudSyncProtocol.s3 && config.hasS3Credentials) {
      final imgHostCfg = currentSettings.imageHost;
      final isDedicatedPublicR2 =
          imgHostCfg.type == ImageHostTypes.cloudflareR2 &&
              imgHostCfg.hasDedicatedR2Bucket(config);
      if (isDedicatedPublicR2) {
        final publicDomain = ImageHostService.resolveR2PublicDomain(
          imgHostCfg,
          config,
        );
        if (publicDomain.isNotEmpty) {
          final targetR2 = ImageHostService.resolveR2TargetConfig(
            imgHostCfg,
            config,
          );
          final publicAdapter = _adapterFor(targetR2);
          try {
            if (publicAdapter is _S3Adapter) {
              final cacheBatch = <String, String>{};
              for (final folder in const ['reference', 'images']) {
                final names = await publicAdapter.listNamesUnderFolder(
                  folder,
                  cancelToken: cancelToken,
                );
                for (final imageId in names) {
                  final dot = imageId.indexOf('.');
                  final hashHex = dot > 0 ? imageId.substring(0, dot) : imageId;
                  if (hashHex.length != 64) continue;
                  final fullKey = buildS3FullKey(targetR2, '$folder/$imageId');
                  final directUrl = buildR2PublicObjectUrl(
                    publicDomain: publicDomain,
                    objectKey: fullKey,
                  );
                  final cacheKey = ImageHostService.buildR2CacheKey(
                    cloudSync: targetR2,
                    publicDomain: publicDomain,
                    sha256Hex: hashHex,
                  );
                  cacheBatch[cacheKey] = directUrl;
                }
              }
              if (cacheBatch.isNotEmpty) {
                await db.putHostedImageUrlsBatch(cacheBatch);
                cachedDirectUrls = cacheBatch.length;
              }
            }
          } catch (_) {
            // 公开图床桶列举失败不阻断主同步流程
          } finally {
            if (publicAdapter is EtagAwareSyncTransport) {
              publicAdapter.close();
            }
          }
        }
      } else if (confirmedRemoteImageIds.isNotEmpty) {
        final effectivePublicDomain = ImageHostService.resolveR2PublicDomain(
          imgHostCfg.type == ImageHostTypes.cloudflareR2
              ? imgHostCfg
              : const ImageHostConfig(type: ImageHostTypes.cloudflareR2),
          config,
        );
        if (effectivePublicDomain.isNotEmpty) {
          final cacheBatch = <String, String>{};
          for (final imageId in confirmedRemoteImageIds) {
            final dot = imageId.indexOf('.');
            final hashHex = dot > 0 ? imageId.substring(0, dot) : imageId;
            if (hashHex.length != 64) continue;
            final fullKey = buildS3FullKey(config, 'images/$imageId');
            final directUrl = buildR2PublicObjectUrl(
              publicDomain: effectivePublicDomain,
              objectKey: fullKey,
            );
            final cacheKey = ImageHostService.buildR2CacheKey(
              cloudSync: config,
              publicDomain: effectivePublicDomain,
              sha256Hex: hashHex,
            );
            cacheBatch[cacheKey] = directUrl;
          }
          if (cacheBatch.isNotEmpty) {
            await db.putHostedImageUrlsBatch(cacheBatch);
            cachedDirectUrls = cacheBatch.length;
          }
        }
      }
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    int? syncedSettingsUpdatedAt;
    Map<String, int>? syncedTagUsage;
    List<AssetLibrary>? syncedConfigOnlyRemoteLibs;

    if (config.syncConfigs) {
      if (!config.syncAssetLibraries && remoteManifest['assetLibraries'] is List) {
        final localLibs = await _loadLocalAssetLibraries();
        final remoteLibs = _parseAssetLibraries(remoteManifest['assetLibraries']);
        final libSettingsMerge = mergeLibrarySettingsOnly(
          localLibs: localLibs,
          remoteLibs: remoteLibs,
          tombstones: finalMergedTombstones,
        );
        if (libSettingsMerge.localChanged) {
          final localAssets = await _loadLocalAssetItems();
          final localPacks = await _loadLocalAssetPacks();
          await _saveLocalAssetData(
            libSettingsMerge.updatedLocalLibs,
            localAssets,
            localPacks,
          );
          mergedLibCount = libSettingsMerge.updatedLocalLibs.length;
          settingsUpdated = true;
        }
        syncedConfigOnlyRemoteLibs = libSettingsMerge.updatedRemoteLibs;
      }

      final remoteSettingsRaw = remoteManifest['settings'];
      final remoteSettingsTs =
          (remoteManifest['settingsUpdatedAt'] as num?)?.toInt() ?? 0;
      final res = mergeSettingsLww(
        localSettings: currentSettings,
        remoteSettingsRaw: remoteSettingsRaw,
        remoteSettingsTs: remoteSettingsTs,
        fallbackNow: now,
      );
      currentSettings = res.effectiveSettings;
      syncedSettingsUpdatedAt = res.effectiveTimestamp;
      syncedSettingsJson = res.wireSettings;
      if (res.needsLocalPersist) {
        await db.saveSettings(currentSettings);
      }
      if (res.localUpdated) {
        settingsUpdated = true;
      }

      final localUsage = await _loadLocalTagUsageCounts();
      final mergedUsage = mergeTagUsageCounts(
        localUsage,
        remoteManifest['tagAutocompleteUsage'],
      );
      if (jsonEncode(mergedUsage) != jsonEncode(localUsage)) {
        await _saveLocalTagUsageCounts(mergedUsage);
      }
      if (mergedUsage.isNotEmpty) {
        syncedTagUsage = mergedUsage;
      }
    }

    // 8. 写回合并后的最新 manifest（支持 ETag If-Match 乐观并发保护：
    //    - 遇到真实多端并发冲突（412 且远端内容确已变化）时自动拉取最新远端重新合并重试；
    //    - 遇到 R2/S3/WebDAV 服务端不兼容 PutObject If-Match 或弱 ETag 导致的假性 412（远端内容未变）时自动降级为无条件写入）
    onProgress?.call(const CloudSyncProgress('正在写入最新同步索引…'));
    final initialRemoteHash =
        remoteBytes != null ? sha256.convert(remoteBytes).toString() : null;

    Uint8List buildManifestBytes(
      Map<String, dynamic> baseRemote,
      Map<String, int> tombstonesToWrite,
      List<TaskRecord> tasksToWrite,
      List<FavoriteCollection> colsToWrite,
      List<AgentConversation> convsToWrite,
      List<AssetLibrary> libsToWrite,
      List<ReferenceAssetItem> wireAssetsToWrite,
      List<ReferenceAssetPack> packsToWrite,
    ) {
      final nextManifest = <String, dynamic>{
        'version': 2,
        'updatedAt': now,
        'tombstones': tombstonesToWrite,
        if (config.syncTasksAndImages) ...{
          'tasks': tasksToWrite.map((e) => e.toJson()).toList(),
          'collections': colsToWrite.map((e) => e.toJson()).toList(),
          'agentConversations': convsToWrite.map((e) => e.toJson()).toList(),
        } else ...{
          if (baseRemote['tasks'] != null) 'tasks': baseRemote['tasks'],
          if (baseRemote['collections'] != null)
            'collections': baseRemote['collections'],
          if (baseRemote['agentConversations'] != null)
            'agentConversations': baseRemote['agentConversations'],
        },
        if (config.syncAssetLibraries) ...{
          'assetLibraries': libsToWrite.map(_libraryToWireJson).toList(),
          'assetItems': wireAssetsToWrite.map((e) => e.toJson()).toList(),
          'assetPacks': packsToWrite.map((e) => e.toJson()).toList(),
        } else ...{
          if (syncedConfigOnlyRemoteLibs != null)
            'assetLibraries':
                syncedConfigOnlyRemoteLibs.map(_libraryToWireJson).toList()
          else if (baseRemote['assetLibraries'] != null)
            'assetLibraries': baseRemote['assetLibraries'],
          if (baseRemote['assetItems'] != null)
            'assetItems': baseRemote['assetItems'],
          if (baseRemote['assetPacks'] != null)
            'assetPacks': baseRemote['assetPacks'],
        },
        if (syncedSettingsJson != null) ...{
          'settings': syncedSettingsJson,
          'settingsUpdatedAt': syncedSettingsUpdatedAt ?? now,
          if (syncedTagUsage != null && syncedTagUsage.isNotEmpty)
            'tagAutocompleteUsage': syncedTagUsage,
        } else ...{
          if (baseRemote['settings'] != null) 'settings': baseRemote['settings'],
          if (baseRemote['settingsUpdatedAt'] != null)
            'settingsUpdatedAt': baseRemote['settingsUpdatedAt'],
          if (baseRemote['tagAutocompleteUsage'] != null)
            'tagAutocompleteUsage': baseRemote['tagAutocompleteUsage'],
        },
      };
      return Uint8List.fromList(utf8.encode(jsonEncode(nextManifest)));
    }

    var activeRemoteManifest = remoteManifest;
    var activeRemoteHash = initialRemoteHash;
    var activeEtag = remoteManifestEtag;
    var activeTombstones = finalMergedTombstones;
    var manifestPayload = buildManifestBytes(
      activeRemoteManifest,
      activeTombstones,
      mergedTasks,
      mergedCols,
      mergedConvs,
      mergedLibs,
      mergedWireAssets,
      mergedPacks,
    );

    bool isStrongEtag(String? etag) {
      if (etag == null) return false;
      final t = etag.trim();
      if (t.isEmpty) return false;
      // RFC 9110 §13.1.1：弱 ETag (W/"...") 永远无法通过 If-Match 强比较，绝不能发送
      if (t.startsWith('W/') || t.startsWith('w/')) return false;
      return true;
    }

    if (adapter is EtagAwareSyncTransport && isStrongEtag(activeEtag)) {
      var written = false;
      for (var attempt = 0; attempt < 3 && !written; attempt++) {
        try {
          await adapter.putBytesWithEtag(
            _manifestFileName,
            manifestPayload,
            contentType: 'application/json',
            ifMatchEtag: activeEtag,
            cancelToken: cancelToken,
          );
          written = true;
        } on SyncPreconditionFailedException {
          // 收到 412 时重新拉取远端 manifest 判断是「假性 412（服务端不支持/不匹配 If-Match）」还是「真实并发修改」
          final latest = await adapter.getBytesWithEtag(
            _manifestFileName,
            cancelToken: cancelToken,
          );
          final latestBytes = latest.bytes;
          final latestHash =
              latestBytes != null ? sha256.convert(latestBytes).toString() : null;
          if (latestHash == activeRemoteHash) {
            // 远端内容分毫未变：说明服务端拒绝了 PutObject 的 If-Match 条件头（如 R2/部分 S3/WebDAV 兼容差异），直接无条件写回
            await adapter.putBytes(
              _manifestFileName,
              manifestPayload,
              contentType: 'application/json',
              cancelToken: cancelToken,
            );
            written = true;
            break;
          }
          if (latestBytes == null || latestBytes.isEmpty) {
            await adapter.putBytes(
              _manifestFileName,
              manifestPayload,
              contentType: 'application/json',
              cancelToken: cancelToken,
            );
            written = true;
            break;
          }
          // 远端内容确实已被其他设备更新：自动二次合并后再提交，用户无感解决并发冲突
          final decodedLatest = jsonDecode(utf8.decode(latestBytes));
          if (decodedLatest is! Map) {
            throw const FormatException('远端同步索引 manifest.json 损坏或格式异常，已中止同步');
          }
          activeRemoteManifest = Map<String, dynamic>.from(decodedLatest);
          activeRemoteHash = latestHash;
          activeEtag = latest.etag;
          activeTombstones = _mergeTombstones(
            activeTombstones,
            _parseTombstones(activeRemoteManifest['tombstones']),
          );
          if (config.syncTasksAndImages) {
            mergedTasks = mergeTasks(
              mergedTasks,
              _parseTasks(activeRemoteManifest['tasks']),
              activeTombstones,
            );
            mergedCols = _mergeCollections(
              mergedCols,
              _parseCollections(activeRemoteManifest['collections']),
              activeTombstones,
            );
            mergedConvs = _mergeConversations(
              mergedConvs,
              _parseConversations(activeRemoteManifest['agentConversations']),
              activeTombstones,
            );
            mergedTaskCount = mergedTasks.length;
            mergedColCount = mergedCols.length;
            mergedConvCount = mergedConvs.length;
            await _persistGalleryData(
              mergedTasks,
              mergedCols,
              mergedConvs,
              activeTombstones,
            );
          }
          if (config.syncAssetLibraries) {
            final reMerged = mergeAssetLibraryBundle(
              localLibs: mergedLibs,
              localAssets: mergedLocalAssets,
              localPacks: mergedPacks,
              remoteLibs: _parseAssetLibraries(activeRemoteManifest['assetLibraries']),
              remoteAssets: _parseAssetItems(activeRemoteManifest['assetItems']),
              remotePacks: _parseAssetPacks(activeRemoteManifest['assetPacks']),
              tombstones: activeTombstones,
            );
            mergedLibs = reMerged.libraries;
            mergedLocalAssets = reMerged.localAssets;
            mergedWireAssets = reMerged.wireAssets;
            mergedPacks = reMerged.packs;
            mergedLibCount = mergedLibs.length;
            mergedAssetCount = mergedLocalAssets.length;
            mergedPackCount = mergedPacks.length;
            await _saveLocalAssetData(mergedLibs, mergedLocalAssets, mergedPacks);
          }
          if (config.syncConfigs) {
            if (!config.syncAssetLibraries &&
                activeRemoteManifest['assetLibraries'] is List) {
              final localLibs = await _loadLocalAssetLibraries();
              final remoteLibs =
                  _parseAssetLibraries(activeRemoteManifest['assetLibraries']);
              final libSettingsMerge = mergeLibrarySettingsOnly(
                localLibs: localLibs,
                remoteLibs: remoteLibs,
                tombstones: activeTombstones,
              );
              if (libSettingsMerge.localChanged) {
                final localAssets = await _loadLocalAssetItems();
                final localPacks = await _loadLocalAssetPacks();
                await _saveLocalAssetData(
                  libSettingsMerge.updatedLocalLibs,
                  localAssets,
                  localPacks,
                );
                mergedLibCount = libSettingsMerge.updatedLocalLibs.length;
                settingsUpdated = true;
              }
              syncedConfigOnlyRemoteLibs = libSettingsMerge.updatedRemoteLibs;
            }
            final reSettings = mergeSettingsLww(
              localSettings: currentSettings,
              remoteSettingsRaw: activeRemoteManifest['settings'],
              remoteSettingsTs:
                  (activeRemoteManifest['settingsUpdatedAt'] as num?)
                          ?.toInt() ??
                      0,
              fallbackNow: now,
            );
            currentSettings = reSettings.effectiveSettings;
            syncedSettingsUpdatedAt = reSettings.effectiveTimestamp;
            syncedSettingsJson = reSettings.wireSettings;
            if (reSettings.needsLocalPersist) {
              await db.saveSettings(currentSettings);
            }
            if (reSettings.localUpdated) {
              settingsUpdated = true;
            }
            final reUsage = mergeTagUsageCounts(
              syncedTagUsage ?? await _loadLocalTagUsageCounts(),
              activeRemoteManifest['tagAutocompleteUsage'],
            );
            if (reUsage.isNotEmpty) {
              syncedTagUsage = reUsage;
              await _saveLocalTagUsageCounts(reUsage);
            }
          }
          manifestPayload = buildManifestBytes(
            activeRemoteManifest,
            activeTombstones,
            mergedTasks,
            mergedCols,
            mergedConvs,
            mergedLibs,
            mergedWireAssets,
            mergedPacks,
          );
          if (!isStrongEtag(activeEtag) || attempt == 2) {
            await adapter.putBytes(
              _manifestFileName,
              manifestPayload,
              contentType: 'application/json',
              cancelToken: cancelToken,
            );
            written = true;
          }
        }
      }
    } else {
      await adapter.putBytes(
        _manifestFileName,
        manifestPayload,
        contentType: 'application/json',
        cancelToken: cancelToken,
      );
    }

    await _withTombstoneLock(() async {
      final latestLocal = await _loadTombstones();
      final combined = _mergeTombstones(latestLocal, activeTombstones);
      await db.putKv(_tombstonesKey, jsonEncode(combined));
    });
    if (updateLastSyncAt) {
      await db.saveSettings(
        currentSettings.copyWith(cloudSync: config.copyWith(lastSyncAt: now)),
      );
    }

    return CloudSyncSummary(
      uploadedImages: uploadedImages,
      downloadedImages: downloadedImages,
      missingRemoteImages: missingRemoteImages,
      cachedDirectUrls: cachedDirectUrls,
      mergedTasks: mergedTaskCount,
      mergedCollections: mergedColCount,
      mergedConversations: mergedConvCount,
      mergedAssetLibraries: mergedLibCount,
      mergedAssetItems: mergedAssetCount,
      mergedAssetPacks: mergedPackCount,
      settingsUpdated: settingsUpdated,
    );
  }

  Future<void> _persistGalleryData(
    List<TaskRecord> mergedTasks,
    List<FavoriteCollection> mergedCols,
    List<AgentConversation> mergedConvs,
    Map<String, int> mergedTombstones,
  ) async {
    for (final t in mergedTasks) {
      await db.putTask(t);
    }
    for (final entry in mergedTombstones.entries) {
      if (entry.key.startsWith('task:')) {
        final id = entry.key.substring(5);
        if (!mergedTasks.any((t) => t.id == id)) {
          await db.deleteTask(id);
        }
      } else if (entry.key.startsWith('col:')) {
        final id = entry.key.substring(4);
        if (!mergedCols.any((c) => c.id == id)) {
          await db.deleteFavoriteCollection(id);
        }
      } else if (entry.key.startsWith('conv:')) {
        final id = entry.key.substring(5);
        if (!mergedConvs.any((c) => c.id == id)) {
          await db.deleteAgentConversation(id);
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

  /// 对桌面端绑定了 `linkedFolderPath` 的资产库：
  /// 若新同步进来的条目目前指向 `ImageStore` 标准 ID，则自动将其落盘到关联本地目录并改写为 `local:` 直连引用
  Future<List<ReferenceAssetItem>> _materializeLinkedFolderAssets(
    List<AssetLibrary> libraries,
    List<ReferenceAssetItem> assets,
  ) async {
    final linkedById = <String, AssetLibrary>{
      for (final l in libraries)
        if (l.isLinkedFolder) l.id: l,
    };
    if (linkedById.isEmpty) return assets;

    final out = <ReferenceAssetItem>[];
    for (final a in assets) {
      final lib = linkedById[a.libraryId];
      if (lib == null || ImageStore.isLinkedFileId(a.imageId)) {
        out.add(a);
        continue;
      }
      final dir = Directory(lib.linkedFolderPath!);
      if (!await dir.exists()) {
        out.add(a);
        continue;
      }
      try {
        final bytes = await imageStore.readBytes(a.imageId);
        if (bytes == null || bytes.isEmpty) {
          out.add(a);
          continue;
        }
        final mime = ImageUtils.detectMimeFromBytes(bytes);
        final ext = ImageUtils.extensionFromMime(mime);
        final safeBase = a.name
            .trim()
            .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
            .replaceAll(RegExp(r'\.+$'), '')
            .trim();
        final clipped = safeBase.length > 60 ? safeBase.substring(0, 60) : safeBase;
        final base = clipped.isEmpty ? 'synced_asset' : clipped;
        var target = p.join(dir.path, '$base.$ext');
        var suffix = 1;
        while (await File(target).exists()) {
          target = p.join(dir.path, '${base}_$suffix.$ext');
          suffix++;
        }
        await File(target).writeAsBytes(bytes, flush: true);
        out.add(
          ReferenceAssetItem(
            id: a.id,
            libraryId: a.libraryId,
            name: a.name,
            hasCustomName: a.hasCustomName,
            imageId: ImageStore.makeLinkedFileId(target),
            mimeType: mime,
            role: a.role,
            note: a.note,
            selectedAsReference: a.selectedAsReference,
            isGeneratedOutput: a.isGeneratedOutput,
            contentHash: a.imageId,
            createdAt: a.createdAt,
            updatedAt: a.updatedAt,
            lastUsedAt: a.lastUsedAt,
          ),
        );
      } catch (_) {
        out.add(a);
      }
    }
    return out;
  }

  /// 从云端删除指定资产并写入跨端墓碑，使所有其他已同步设备在下次同步时自动删除这些资产；
  /// 同时自动清理云端不再被任何画廊任务、Agent 对话或其余资产引用的原图文件。
  Future<CloudAssetDeleteResult> deleteAssetsFromCloud({
    required CloudSyncConfig config,
    required List<({ReferenceAssetItem item, String? libraryName})> targets,
    void Function(CloudSyncProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    if (!config.isConfigured) {
      throw Exception('请先填写完整的云同步配置并启用同步');
    }
    final adapter = _adapterFor(config);
    try {
      return await deleteAssetsFromTransport(
        adapter,
        targets: targets,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    } finally {
      if (adapter is EtagAwareSyncTransport) {
        adapter.close();
      }
    }
  }

  /// 使用任意远端传输通道从云端删除指定资产条目与未引用原图，并广播删除墓碑
  Future<CloudAssetDeleteResult> deleteAssetsFromTransport(
    SyncRemoteTransport adapter, {
    required List<({ReferenceAssetItem item, String? libraryName})> targets,
    void Function(CloudSyncProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    return _withSyncLock(() => _deleteAssetsFromTransportLocked(
          adapter,
          targets: targets,
          onProgress: onProgress,
          cancelToken: cancelToken,
        ));
  }

  Future<CloudAssetDeleteResult> _deleteAssetsFromTransportLocked(
    SyncRemoteTransport adapter, {
    required List<({ReferenceAssetItem item, String? libraryName})> targets,
    void Function(CloudSyncProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    if (targets.isEmpty) {
      return const CloudAssetDeleteResult();
    }

    onProgress?.call(const CloudSyncProgress('正在准备云端删除清单…'));
    await adapter.ensureBaseDir();

    // 1. 解析每个待删资产的标准同步文件名（支持本机 ImageStore ID 与桌面直连 local: 文件）
    final targetIds = <String>{};
    final targetLibSyncPairs = <String>{};
    final targetLibNameSyncPairs = <String>{};
    final candidateRemoteImageIds = <String>{};
    final resolvedTargets =
        <({ReferenceAssetItem item, String? syncId, String? lowerLibName})>[];

    var baseTs = DateTime.now().millisecondsSinceEpoch;
    for (final t in targets) {
      final item = t.item;
      targetIds.add(item.id);
      final ver = item.updatedAt > item.createdAt ? item.updatedAt : item.createdAt;
      if (ver >= baseTs) baseTs = ver + 1;

      String? syncId;
      if (!ImageStore.isLinkedFileId(item.imageId)) {
        syncId = item.imageId;
      } else if (item.contentHash != null &&
          _canonicalImageIdRe.hasMatch(item.contentHash!.trim())) {
        syncId = item.contentHash!.trim();
      } else {
        try {
          final bytes = await imageStore.readBytes(item.imageId);
          if (bytes != null && bytes.isNotEmpty) {
            final hash = sha256.convert(bytes).toString();
            final ext = ImageUtils.extensionFromMime(
              ImageUtils.detectMimeFromBytes(bytes),
            );
            syncId = '$hash.$ext';
          }
        } catch (_) {}
      }

      final lowerLibName = t.libraryName?.trim().toLowerCase();
      if (syncId != null && syncId.isNotEmpty) {
        candidateRemoteImageIds.add(syncId);
        targetLibSyncPairs.add('${item.libraryId}::$syncId');
        if (lowerLibName != null && lowerLibName.isNotEmpty) {
          targetLibNameSyncPairs.add('$lowerLibName::$syncId');
        }
      }
      resolvedTargets.add((
        item: item,
        syncId: syncId,
        lowerLibName:
            (lowerLibName != null && lowerLibName.isNotEmpty) ? lowerLibName : null,
      ));
    }

    bool isStrongEtag(String? etag) {
      if (etag == null) return false;
      final t = etag.trim();
      if (t.isEmpty) return false;
      if (t.startsWith('W/') || t.startsWith('w/')) return false;
      return true;
    }

    String? canonicalSyncIdOf(ReferenceAssetItem item) {
      if (!ImageStore.isLinkedFileId(item.imageId)) return item.imageId;
      if (item.contentHash != null &&
          _canonicalImageIdRe.hasMatch(item.contentHash!.trim())) {
        return item.contentHash!.trim();
      }
      return null;
    }

    ({
      Map<String, dynamic> nextManifest,
      Map<String, int> nextTombstones,
      int deletedItems,
      Set<String> remainingReferencedImages,
      int recordedTombstoneCount,
    }) applyDeletionToManifest(Map<String, dynamic> remoteManifest) {
      final remoteTombstones = _parseTombstones(remoteManifest['tombstones']);
      final remoteLibs = _parseAssetLibraries(remoteManifest['assetLibraries']);
      final remoteAssets = _parseAssetItems(remoteManifest['assetItems']);
      final remotePacks = _parseAssetPacks(remoteManifest['assetPacks']);
      final remoteTasks = _parseTasks(remoteManifest['tasks']);
      final remoteConvs = _parseConversations(remoteManifest['agentConversations']);

      final remoteLibNameById = <String, String>{
        for (final l in remoteLibs) l.id: l.name.trim().toLowerCase(),
      };
      final remoteLibIdsByName = <String, List<String>>{};
      for (final l in remoteLibs) {
        final key = l.name.trim().toLowerCase();
        if (key.isNotEmpty) {
          remoteLibIdsByName.putIfAbsent(key, () => []).add(l.id);
        }
      }

      var ts = baseTs;
      final matchedRemoteAssets = <ReferenceAssetItem>[];
      final keptRemoteAssets = <ReferenceAssetItem>[];

      for (final r in remoteAssets) {
        final rSyncId = canonicalSyncIdOf(r);
        final rLowerName = remoteLibNameById[r.libraryId];
        final isMatch = targetIds.contains(r.id) ||
            (rSyncId != null &&
                targetLibSyncPairs.contains('${r.libraryId}::$rSyncId')) ||
            (rSyncId != null &&
                rLowerName != null &&
                rLowerName.isNotEmpty &&
                targetLibNameSyncPairs.contains('$rLowerName::$rSyncId'));
        if (isMatch) {
          matchedRemoteAssets.add(r);
          final ver = r.updatedAt > r.createdAt ? r.updatedAt : r.createdAt;
          if (ver >= ts) ts = ver + 1;
          if (rSyncId != null && rSyncId.isNotEmpty) {
            candidateRemoteImageIds.add(rSyncId);
          }
        } else {
          keptRemoteAssets.add(r);
        }
      }

      final newTombstones = <String, int>{};
      void markTombstone(String key) {
        final prev = newTombstones[key] ?? 0;
        if (ts > prev) newTombstones[key] = ts;
      }

      for (final t in resolvedTargets) {
        markTombstone('assetItem:${t.item.id}');
        final sid = t.syncId;
        if (sid != null && sid.isNotEmpty) {
          markTombstone('assetContent:${t.item.libraryId}::$sid');
          if (t.lowerLibName != null) {
            markTombstone('assetContentName:${t.lowerLibName}::$sid');
            final sameNameRemoteIds = remoteLibIdsByName[t.lowerLibName!] ?? const [];
            for (final rid in sameNameRemoteIds) {
              markTombstone('assetContent:$rid::$sid');
            }
          }
        }
      }
      for (final r in matchedRemoteAssets) {
        markTombstone('assetItem:${r.id}');
        final rSyncId = canonicalSyncIdOf(r);
        if (rSyncId != null && rSyncId.isNotEmpty) {
          markTombstone('assetContent:${r.libraryId}::$rSyncId');
          final rLowerName = remoteLibNameById[r.libraryId];
          if (rLowerName != null && rLowerName.isNotEmpty) {
            markTombstone('assetContentName:$rLowerName::$rSyncId');
          }
        }
      }

      final mergedTombstones = _mergeTombstones(remoteTombstones, newTombstones);
      _pruneExpiredTombstones(mergedTombstones, ts);

      final removedIds = <String>{
        ...targetIds,
        for (final r in matchedRemoteAssets) r.id,
      };
      final keptPacks = remotePacks
          .map(
            (p) => p.assetIds.any(removedIds.contains)
                ? p.copyWith(
                    assetIds:
                        p.assetIds.where((id) => !removedIds.contains(id)).toList(),
                    updatedAt: ts,
                  )
                : p,
          )
          .toList();

      final nextManifest = Map<String, dynamic>.from(remoteManifest);
      nextManifest['version'] = remoteManifest['version'] ?? 2;
      nextManifest['updatedAt'] = ts;
      nextManifest['tombstones'] = mergedTombstones;
      nextManifest['assetItems'] =
          keptRemoteAssets.map((e) => e.toJson()).toList();
      if (remoteManifest.containsKey('assetPacks')) {
        nextManifest['assetPacks'] = keptPacks.map((e) => e.toJson()).toList();
      }

      final remainingRef = _collectReferencedImageIds(remoteTasks, remoteConvs)
        ..addAll(
          keptRemoteAssets
              .map(canonicalSyncIdOf)
              .whereType<String>()
              .where((id) => id.isNotEmpty),
        );

      return (
        nextManifest: nextManifest,
        nextTombstones: mergedTombstones,
        deletedItems: matchedRemoteAssets.length,
        remainingReferencedImages: remainingRef,
        recordedTombstoneCount: newTombstones.length,
      );
    }

    onProgress?.call(const CloudSyncProgress('正在读取云端索引…'));
    Uint8List? remoteBytes;
    String? activeEtag;
    if (adapter is EtagAwareSyncTransport) {
      final fetched = await adapter.getBytesWithEtag(
        _manifestFileName,
        cancelToken: cancelToken,
      );
      remoteBytes = fetched.bytes;
      activeEtag = fetched.etag;
    } else {
      remoteBytes = await adapter.getBytes(
        _manifestFileName,
        cancelToken: cancelToken,
      );
    }

    if (remoteBytes == null || remoteBytes.isEmpty) {
      // 云端尚无 manifest.json：仍写入本地删除墓碑，确保未来同步不会复活
      final localTombstones = <(String, String)>[];
      for (final t in resolvedTargets) {
        localTombstones.add(('assetItem', t.item.id));
        if (t.syncId != null && t.syncId!.isNotEmpty) {
          localTombstones.add(('assetContent', '${t.item.libraryId}::${t.syncId!}'));
          if (t.lowerLibName != null) {
            localTombstones
                .add(('assetContentName', '${t.lowerLibName!}::${t.syncId!}'));
          }
        }
      }
      await recordTombstonesBatch(localTombstones, timestampMs: baseTs);
      return CloudAssetDeleteResult(
        deletedRemoteItems: 0,
        deletedRemoteImages: 0,
        recordedTombstones: localTombstones.length,
      );
    }

    Map<String, dynamic> decodeManifestOrThrow(Uint8List bytes) {
      try {
        final decoded = jsonDecode(utf8.decode(bytes));
        if (decoded is! Map) {
          throw const FormatException('manifest 根节点不是 JSON 对象');
        }
        return Map<String, dynamic>.from(decoded);
      } catch (e) {
        throw FormatException('云端同步索引 manifest.json 损坏或格式异常，已中止云端删除：$e');
      }
    }

    var activeManifest = decodeManifestOrThrow(remoteBytes);
    var activeHash = sha256.convert(remoteBytes).toString();
    var applied = applyDeletionToManifest(activeManifest);
    var payload = Uint8List.fromList(utf8.encode(jsonEncode(applied.nextManifest)));

    onProgress?.call(const CloudSyncProgress('正在更新云端索引并广播删除记录…'));
    if (adapter is EtagAwareSyncTransport && isStrongEtag(activeEtag)) {
      var written = false;
      for (var attempt = 0; attempt < 3 && !written; attempt++) {
        try {
          await adapter.putBytesWithEtag(
            _manifestFileName,
            payload,
            contentType: 'application/json',
            ifMatchEtag: activeEtag,
            cancelToken: cancelToken,
          );
          written = true;
        } on SyncPreconditionFailedException {
          final latest = await adapter.getBytesWithEtag(
            _manifestFileName,
            cancelToken: cancelToken,
          );
          final latestBytes = latest.bytes;
          final latestHash =
              latestBytes != null ? sha256.convert(latestBytes).toString() : null;
          if (latestHash == activeHash ||
              latestBytes == null ||
              latestBytes.isEmpty) {
            await adapter.putBytes(
              _manifestFileName,
              payload,
              contentType: 'application/json',
              cancelToken: cancelToken,
            );
            written = true;
            break;
          }
          activeManifest = decodeManifestOrThrow(latestBytes);
          activeHash = latestHash!;
          activeEtag = latest.etag;
          applied = applyDeletionToManifest(activeManifest);
          payload =
              Uint8List.fromList(utf8.encode(jsonEncode(applied.nextManifest)));
          if (!isStrongEtag(activeEtag) || attempt == 2) {
            await adapter.putBytes(
              _manifestFileName,
              payload,
              contentType: 'application/json',
              cancelToken: cancelToken,
            );
            written = true;
          }
        }
      }
    } else {
      await adapter.putBytes(
        _manifestFileName,
        payload,
        contentType: 'application/json',
        cancelToken: cancelToken,
      );
    }

    // 2. 删除云端已无任何引用的原图对象（仍被画廊任务、Agent 对话或其他资产引用的图片予以保留）
    final toDeleteImages = candidateRemoteImageIds
        .where((id) => !applied.remainingReferencedImages.contains(id))
        .toList();
    var deletedRemoteImages = 0;
    if (toDeleteImages.isNotEmpty) {
      for (var i = 0; i < toDeleteImages.length; i++) {
        if (cancelToken?.isCancelled == true) break;
        final name = toDeleteImages[i];
        onProgress?.call(
          CloudSyncProgress(
            '正在清理云端原图 (${i + 1}/${toDeleteImages.length})…',
            i + 1,
            toDeleteImages.length,
          ),
        );
        try {
          await adapter.deleteObject('images/$name');
          deletedRemoteImages++;
        } catch (_) {}
      }
    }

    // 3. 将包含新墓碑的完整墓碑表持久化到本机
    await _withTombstoneLock(() async {
      final latestLocal = await _loadTombstones();
      final combined = _mergeTombstones(latestLocal, applied.nextTombstones);
      await db.putKv(_tombstonesKey, jsonEncode(combined));
    });

    return CloudAssetDeleteResult(
      deletedRemoteItems: applied.deletedItems,
      deletedRemoteImages: deletedRemoteImages,
      recordedTombstones: applied.recordedTombstoneCount,
    );
  }

  /// 清理云端不再被 manifest 引用的孤立原图（同时保留画廊与资产库引用的图片）
  Future<int> cleanRemoteOrphanImages(CloudSyncConfig config) async {
    final adapter = _adapterFor(config);
    final remoteBytes = await adapter.getBytes(_manifestFileName);
    if (remoteBytes == null || remoteBytes.isEmpty) return 0;
    final decoded = jsonDecode(utf8.decode(remoteBytes)) as Map<String, dynamic>;
    final tasks = _parseTasks(decoded['tasks']);
    final convs = _parseConversations(decoded['agentConversations']);
    final assetItems = _parseAssetItems(decoded['assetItems']);
    final referenced = _collectReferencedImageIds(tasks, convs)
      ..addAll(
        assetItems
            .map((a) => a.imageId)
            .where((id) => !ImageStore.isLinkedFileId(id)),
      );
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

  /// 合并双端资产库、资产条目与套组：
  /// 1. 同名库自动归并（避免手机相册「芙莉莲」与电脑直连文件夹「芙莉莲」分成两个重复库）；
  /// 2. 仅本机桌面目录路径（`linkedFolderPath`）保留在本机，其余全部资产库设置（默认角色/备注/提示词后缀/自动存入/相册同步偏好）按最新修改时间跨平台完整同步；
  /// 3. 按 `(libraryId, canonicalSyncId)` 与 `id` 去重，并遵守 `assetLib:` / `assetItem:` / `assetPack:` 墓碑。
  static ({
    List<AssetLibrary> libraries,
    List<ReferenceAssetItem> localAssets,
    List<ReferenceAssetItem> wireAssets,
    List<ReferenceAssetPack> packs,
  }) mergeAssetLibraryBundle({
    required List<AssetLibrary> localLibs,
    required List<ReferenceAssetItem> localAssets,
    required List<ReferenceAssetPack> localPacks,
    required List<AssetLibrary> remoteLibs,
    required List<ReferenceAssetItem> remoteAssets,
    required List<ReferenceAssetPack> remotePacks,
    required Map<String, int> tombstones,
  }) {
    final localLibById = {for (final l in localLibs) l.id: l};
    final mergedLibById = <String, AssetLibrary>{};
    final canonicalIdByLowerName = <String, String>{};
    final libIdRemap = <String, String>{};
    final aliasLibIdsByCanonical = <String, Set<String>>{};

    bool isDeletedLib(AssetLibrary l) {
      final ver = l.updatedAt > l.createdAt ? l.updatedAt : l.createdAt;
      final delAt = tombstones['assetLib:${l.id}'] ?? 0;
      if (delAt > ver) return true;
      final nameKey = l.name.trim().toLowerCase();
      if (nameKey.isNotEmpty) {
        final nameDelAt = tombstones['assetLibName:$nameKey'] ?? 0;
        if (nameDelAt > ver) return true;
      }
      return false;
    }

    // 先处理本机库，确保本机私有路径/相册绑定作为基准保留；
    // 同时对本机内部意外存在的同名重复库自动归并，防止出现「手机端保留2个同名库(62个)、电脑端合并成1个(61个)」的数量永久不一致
    for (final l in localLibs) {
      if (isDeletedLib(l)) continue;
      final nameKey = l.name.trim().toLowerCase();
      final existingById = mergedLibById[l.id];
      if (existingById != null) {
        if (l.updatedAt > existingById.updatedAt) {
          mergedLibById[l.id] = existingById.copyWith(
            name: l.name,
            defaultRole: l.defaultRole,
            roleNote: l.roleNote,
            clearRoleNote: l.roleNote == null,
            defaultPromptSuffix: l.defaultPromptSuffix,
            clearPromptSuffix: l.defaultPromptSuffix == null,
            autoSaveGenerated: l.autoSaveGenerated,
            syncToAlbum: l.syncToAlbum,
            sourceAlbumName: l.sourceAlbumName,
            clearSourceAlbumName: l.sourceAlbumName == null,
            linkedFolderPath: l.linkedFolderPath ?? existingById.linkedFolderPath,
            updatedAt: l.updatedAt,
          );
        }
        continue;
      }
      final sameNameId = nameKey.isNotEmpty ? canonicalIdByLowerName[nameKey] : null;
      if (sameNameId != null && mergedLibById.containsKey(sameNameId)) {
        libIdRemap[l.id] = sameNameId;
        aliasLibIdsByCanonical.putIfAbsent(sameNameId, () => <String>{}).add(l.id);
        final existing = mergedLibById[sameNameId]!;
        if (l.updatedAt > existing.updatedAt) {
          mergedLibById[sameNameId] = existing.copyWith(
            name: l.name,
            defaultRole: l.defaultRole,
            roleNote: l.roleNote,
            clearRoleNote: l.roleNote == null,
            defaultPromptSuffix: l.defaultPromptSuffix,
            clearPromptSuffix: l.defaultPromptSuffix == null,
            autoSaveGenerated: l.autoSaveGenerated,
            syncToAlbum: l.syncToAlbum,
            sourceAlbumName: l.sourceAlbumName,
            clearSourceAlbumName: l.sourceAlbumName == null,
            linkedFolderPath: existing.linkedFolderPath ?? l.linkedFolderPath,
            updatedAt: l.updatedAt,
          );
        } else if (existing.linkedFolderPath == null && l.linkedFolderPath != null) {
          mergedLibById[sameNameId] = existing.copyWith(
            linkedFolderPath: l.linkedFolderPath,
            updatedAt: existing.updatedAt,
          );
        }
        continue;
      }
      mergedLibById[l.id] = l;
      if (nameKey.isNotEmpty) {
        canonicalIdByLowerName.putIfAbsent(nameKey, () => l.id);
      }
    }

    for (final r in remoteLibs) {
      if (isDeletedLib(r)) continue;
      final nameKey = r.name.trim().toLowerCase();
      final existingById = mergedLibById[r.id];
      if (existingById != null) {
        if (r.updatedAt > existingById.updatedAt) {
          mergedLibById[r.id] = existingById.copyWith(
            name: r.name,
            defaultRole: r.defaultRole,
            roleNote: r.roleNote,
            clearRoleNote: r.roleNote == null,
            defaultPromptSuffix: r.defaultPromptSuffix,
            clearPromptSuffix: r.defaultPromptSuffix == null,
            autoSaveGenerated: r.autoSaveGenerated,
            syncToAlbum: r.syncToAlbum,
            sourceAlbumName: r.sourceAlbumName,
            clearSourceAlbumName: r.sourceAlbumName == null,
            updatedAt: r.updatedAt,
          );
        }
        continue;
      }

      // 同名库智能归并（例如手机导入的「角色A」与电脑直连文件夹「角色A」）
      final sameNameId = nameKey.isNotEmpty ? canonicalIdByLowerName[nameKey] : null;
      if (sameNameId != null && mergedLibById.containsKey(sameNameId)) {
        libIdRemap[r.id] = sameNameId;
        aliasLibIdsByCanonical.putIfAbsent(sameNameId, () => <String>{}).add(r.id);
        final existing = mergedLibById[sameNameId]!;
        if (r.updatedAt > existing.updatedAt) {
          mergedLibById[sameNameId] = existing.copyWith(
            name: r.name,
            defaultRole: r.defaultRole,
            roleNote: r.roleNote,
            clearRoleNote: r.roleNote == null,
            defaultPromptSuffix: r.defaultPromptSuffix,
            clearPromptSuffix: r.defaultPromptSuffix == null,
            autoSaveGenerated: r.autoSaveGenerated,
            syncToAlbum: r.syncToAlbum,
            sourceAlbumName: r.sourceAlbumName,
            clearSourceAlbumName: r.sourceAlbumName == null,
            updatedAt: r.updatedAt,
          );
        }
        continue;
      }

      mergedLibById[r.id] = AssetLibrary(
        id: r.id,
        name: r.name,
        defaultRole: r.defaultRole,
        roleNote: r.roleNote,
        defaultPromptSuffix: r.defaultPromptSuffix,
        autoSaveGenerated: r.autoSaveGenerated,
        sourceAlbumName: r.sourceAlbumName ?? localLibById[r.id]?.sourceAlbumName,
        syncToAlbum: r.syncToAlbum,
        linkedFolderPath: localLibById[r.id]?.linkedFolderPath,
        createdAt: r.createdAt,
        updatedAt: r.updatedAt,
      );
      if (nameKey.isNotEmpty) {
        canonicalIdByLowerName.putIfAbsent(nameKey, () => r.id);
      }
    }

    String remapLibId(String id) => libIdRemap[id] ?? id;

    String? canonicalSyncIdOf(ReferenceAssetItem item) {
      if (!ImageStore.isLinkedFileId(item.imageId)) return item.imageId;
      if (item.contentHash != null &&
          _canonicalImageIdRe.hasMatch(item.contentHash!.trim())) {
        return item.contentHash!.trim();
      }
      return null;
    }

    bool isDeletedItem(ReferenceAssetItem a) {
      final delAt = tombstones['assetItem:${a.id}'] ?? 0;
      final ver = a.updatedAt > a.createdAt ? a.updatedAt : a.createdAt;
      if (delAt > ver) return true;
      final libId = remapLibId(a.libraryId);
      final mergedLib = mergedLibById[libId];
      if (mergedLib == null) return true;
      final syncId = canonicalSyncIdOf(a);
      if (syncId != null) {
        final contentDelAt = tombstones['assetContent:$libId::$syncId'] ?? 0;
        if (contentDelAt > ver) return true;
        if (libId != a.libraryId) {
          final origContentDelAt =
              tombstones['assetContent:${a.libraryId}::$syncId'] ?? 0;
          if (origContentDelAt > ver) return true;
        }
        final aliases = aliasLibIdsByCanonical[libId];
        if (aliases != null) {
          for (final aliasId in aliases) {
            final aliasDelAt = tombstones['assetContent:$aliasId::$syncId'] ?? 0;
            if (aliasDelAt > ver) return true;
          }
        }
        final lowerLibName = mergedLib.name.trim().toLowerCase();
        if (lowerLibName.isNotEmpty) {
          final nameContentDelAt =
              tombstones['assetContentName:$lowerLibName::$syncId'] ?? 0;
          if (nameContentDelAt > ver) return true;
        }
      }
      return false;
    }

    // 合并条目：同时按 id 与 (libraryId, canonicalSyncId) 去重，保留本机直连 local: 路径
    final localByKey = <String, ReferenceAssetItem>{};
    final wireByKey = <String, ReferenceAssetItem>{};
    final assetIdRemap = <String, String>{};

    void upsertItem(ReferenceAssetItem item, {required bool isLocal}) {
      if (isDeletedItem(item)) return;
      final targetLibId = remapLibId(item.libraryId);
      final normalizedItem = targetLibId == item.libraryId
          ? item
          : item.copyWith(libraryId: targetLibId);
      final syncId = canonicalSyncIdOf(normalizedItem);
      final dedupKey = syncId != null ? '$targetLibId::$syncId' : 'id::${normalizedItem.id}';

      final wireCopy = syncId != null
          ? ReferenceAssetItem(
              id: normalizedItem.id,
              libraryId: targetLibId,
              name: normalizedItem.name,
              hasCustomName: normalizedItem.hasCustomName,
              imageId: syncId,
              mimeType: normalizedItem.mimeType,
              role: normalizedItem.role,
              note: normalizedItem.note,
              selectedAsReference: normalizedItem.selectedAsReference,
              isGeneratedOutput: normalizedItem.isGeneratedOutput,
              contentHash: syncId,
              createdAt: normalizedItem.createdAt,
              updatedAt: normalizedItem.updatedAt,
              lastUsedAt: normalizedItem.lastUsedAt,
            )
          : normalizedItem;

      final existingLocal = localByKey[dedupKey];
      if (existingLocal == null) {
        localByKey[dedupKey] = normalizedItem;
        wireByKey[dedupKey] = wireCopy;
        return;
      }

      final exVer = existingLocal.updatedAt > existingLocal.createdAt
          ? existingLocal.updatedAt
          : existingLocal.createdAt;
      final newVer = normalizedItem.updatedAt > normalizedItem.createdAt
          ? normalizedItem.updatedAt
          : normalizedItem.createdAt;

      // 优先保留已有直连 local: 文件路径，仅用较新记录更新元数据（角色/备注/勾选状态/自定义名）
      final winnerMeta = newVer > exVer ? normalizedItem : existingLocal;
      final preferredImageId = ImageStore.isLinkedFileId(existingLocal.imageId)
          ? existingLocal.imageId
          : (isLocal ? normalizedItem.imageId : existingLocal.imageId);
      final keepId = existingLocal.id;
      if (normalizedItem.id != keepId) {
        assetIdRemap[normalizedItem.id] = keepId;
      }
      final maxLastUsed = existingLocal.lastUsedAt > normalizedItem.lastUsedAt
          ? existingLocal.lastUsedAt
          : normalizedItem.lastUsedAt;
      final maxUpdated = newVer > exVer ? newVer : exVer;

      localByKey[dedupKey] = ReferenceAssetItem(
        id: keepId,
        libraryId: targetLibId,
        name: winnerMeta.name,
        hasCustomName: winnerMeta.hasCustomName,
        imageId: preferredImageId,
        mimeType: winnerMeta.mimeType,
        role: winnerMeta.role,
        note: winnerMeta.note,
        selectedAsReference: winnerMeta.selectedAsReference,
        isGeneratedOutput:
            existingLocal.isGeneratedOutput || normalizedItem.isGeneratedOutput,
        contentHash: syncId ?? existingLocal.contentHash ?? normalizedItem.contentHash,
        sourceFileStamp: existingLocal.sourceFileStamp ?? normalizedItem.sourceFileStamp,
        createdAt: existingLocal.createdAt < normalizedItem.createdAt
            ? existingLocal.createdAt
            : normalizedItem.createdAt,
        updatedAt: maxUpdated,
        lastUsedAt: maxLastUsed,
      );

      if (syncId != null) {
        wireByKey[dedupKey] = ReferenceAssetItem(
          id: keepId,
          libraryId: targetLibId,
          name: winnerMeta.name,
          hasCustomName: winnerMeta.hasCustomName,
          imageId: syncId,
          mimeType: winnerMeta.mimeType,
          role: winnerMeta.role,
          note: winnerMeta.note,
          selectedAsReference: winnerMeta.selectedAsReference,
          isGeneratedOutput:
              existingLocal.isGeneratedOutput || normalizedItem.isGeneratedOutput,
          contentHash: syncId,
          createdAt: existingLocal.createdAt < normalizedItem.createdAt
              ? existingLocal.createdAt
              : normalizedItem.createdAt,
          updatedAt: maxUpdated,
          lastUsedAt: maxLastUsed,
        );
      }
    }

    for (final a in localAssets) {
      upsertItem(a, isLocal: true);
    }
    for (final a in remoteAssets) {
      upsertItem(a, isLocal: false);
    }

    final mergedLocalList = localByKey.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final mergedWireList = wireByKey.values
        .where((a) => !ImageStore.isLinkedFileId(a.imageId))
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final validAssetIds = mergedLocalList.map((e) => e.id).toSet();

    // 合并跨库套组（按 updatedAt LWW 合并）
    final packById = <String, ReferenceAssetPack>{};
    for (final pack in [...remotePacks, ...localPacks]) {
      final delAt = tombstones['assetPack:${pack.id}'] ?? 0;
      if (delAt > pack.updatedAt) continue;
      final remappedIds = pack.assetIds
          .map((id) => assetIdRemap[id] ?? id)
          .where(validAssetIds.contains)
          .toSet()
          .toList();
      if (remappedIds.isEmpty) continue;
      final existing = packById[pack.id];
      if (existing == null || pack.updatedAt >= existing.updatedAt) {
        packById[pack.id] = pack.copyWith(
          assetIds: remappedIds,
          updatedAt: pack.updatedAt,
        );
      }
    }

    final mergedLibsList = mergedLibById.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final mergedPacksList = packById.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    return (
      libraries: mergedLibsList,
      localAssets: mergedLocalList,
      wireAssets: mergedWireList,
      packs: mergedPacksList,
    );
  }

  /// 按记录独立 updatedAt 与墓碑合并本地和远端任务列表（修正收藏/分组/删图后跨端回滚问题）
  static List<TaskRecord> mergeTasks(
    List<TaskRecord> local,
    List<TaskRecord> remote,
    Map<String, int> tombstones,
  ) {
    final byId = <String, TaskRecord>{};
    for (final t in [...remote, ...local]) {
      final delAt = tombstones['task:${t.id}'] ?? 0;
      final tVer = t.syncVersion;
      if (delAt > tVer) continue;
      final existing = byId[t.id];
      if (existing == null) {
        byId[t.id] = t;
      } else {
        final exVer = existing.syncVersion;
        if (tVer > exVer) {
          byId[t.id] = t;
        }
      }
    }
    final list = byId.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  static Map<String, int> _parseTombstones(dynamic raw) {
    final out = <String, int>{};
    if (raw is Map) {
      raw.forEach((k, v) {
        out['$k'] = (v as num?)?.toInt() ?? 0;
      });
    }
    return out;
  }

  static Map<String, int> _mergeTombstones(
    Map<String, int> local,
    Map<String, int> remote,
  ) {
    final merged = <String, int>{...local};
    remote.forEach((k, v) {
      final prev = merged[k] ?? 0;
      if (v > prev) merged[k] = v;
    });
    return merged;
  }

  static List<String> _safeRemoteIds(List<String> ids) =>
      ids.where(ImageStore.isSafeStoreImageId).toList();

  static String? _safeRemoteNullableId(String? id) =>
      (id != null && ImageStore.isSafeStoreImageId(id)) ? id : null;

  static TaskRecord _sanitizeRemoteTask(TaskRecord t) {
    final safeDims = <String, ImageDimensions>{};
    t.imageDimensions.forEach((k, v) {
      if (ImageStore.isSafeStoreImageId(k)) safeDims[k] = v;
    });
    return TaskRecord(
      id: t.id,
      prompt: t.prompt,
      params: t.params,
      status: t.status,
      createdAt: t.createdAt,
      startedAt: t.startedAt,
      finishedAt: t.finishedAt,
      updatedAt: t.updatedAt,
      elapsedMs: t.elapsedMs,
      apiProfileId: t.apiProfileId,
      apiProfileName: t.apiProfileName,
      apiProvider: t.apiProvider,
      apiModel: t.apiModel,
      apiMode: t.apiMode,
      inputImageIds: _safeRemoteIds(t.inputImageIds),
      inputImageRoles: t.inputImageRoles,
      inputImageRoleNotes: t.inputImageRoleNotes,
      referencedLibraryIds: t.referencedLibraryIds,
      autoSaveLibraryIds: t.autoSaveLibraryIds,
      maskImageId: _safeRemoteNullableId(t.maskImageId),
      markupImageId: _safeRemoteNullableId(t.markupImageId),
      inpaintCropRect: t.inpaintCropRect,
      outputImageIds: _safeRemoteIds(t.outputImageIds),
      transparentOriginalImages: _safeRemoteIds(t.transparentOriginalImages),
      streamPartialImageIds: _safeRemoteIds(t.streamPartialImageIds),
      rawImageUrls: t.rawImageUrls,
      remoteOutputs: t.remoteOutputs,
      imageDimensions: safeDims,
      partialPreviewImageId: _safeRemoteNullableId(t.partialPreviewImageId),
      revisedPrompts: t.revisedPrompts,
      actualParams: t.actualParams,
      searchSources: t.searchSources,
      error: t.error,
      rawErrorPayload: t.rawErrorPayload,
      rawResponsePayload: t.rawResponsePayload,
      favorite: t.favorite,
      favoriteCollectionIds: t.favoriteCollectionIds,
      asyncJob: t.asyncJob,
      agentConversationId: t.agentConversationId,
      agentRoundId: t.agentRoundId,
    );
  }

  static AgentConversation _sanitizeRemoteConversation(AgentConversation conv) {
    AgentMessage cleanMsg(AgentMessage m) =>
        m.copyWith(imageIds: _safeRemoteIds(m.imageIds));
    return conv.copyWith(
      messages: conv.messages.map(cleanMsg).toList(),
      branches: conv.branches.map((b) => b.map(cleanMsg).toList()).toList(),
    );
  }

  static List<TaskRecord> _parseTasks(dynamic raw) =>
      (raw as List?)
          ?.whereType<Map>()
          .map((e) => _sanitizeRemoteTask(
                TaskRecord.fromJson(Map<String, dynamic>.from(e)),
              ))
          .where((t) => t.id.isNotEmpty)
          .toList() ??
      const <TaskRecord>[];

  static List<FavoriteCollection> _parseCollections(dynamic raw) =>
      (raw as List?)
          ?.whereType<Map>()
          .map((e) => FavoriteCollection.fromJson(Map<String, dynamic>.from(e)))
          .where((c) => c.id.isNotEmpty)
          .toList() ??
      const <FavoriteCollection>[];

  static List<AgentConversation> _parseConversations(dynamic raw) =>
      (raw as List?)
          ?.whereType<Map>()
          .map((e) => _sanitizeRemoteConversation(
                AgentConversation.fromJson(Map<String, dynamic>.from(e)),
              ))
          .where((c) => c.id.isNotEmpty)
          .toList() ??
      const <AgentConversation>[];

  static List<AssetLibrary> _parseAssetLibraries(dynamic raw) =>
      (raw as List?)
          ?.whereType<Map>()
          .map((e) => AssetLibrary.fromJson(Map<String, dynamic>.from(e)))
          .where((l) => l.id.isNotEmpty)
          // 强制剥离远端传入的本机桌面路径 linkedFolderPath 并清洗相册名，保留全部安全跨端资产库设置
          .map(
            (l) {
              final safeAlbum = _sanitizeAlbumName(l.sourceAlbumName);
              return l.copyWith(
                clearLinkedFolderPath: true,
                sourceAlbumName: safeAlbum,
                clearSourceAlbumName: safeAlbum == null,
                updatedAt: l.updatedAt,
              );
            },
          )
          .toList() ??
      const <AssetLibrary>[];

  static List<ReferenceAssetItem> _parseAssetItems(dynamic raw) =>
      (raw as List?)
          ?.whereType<Map>()
          .map((e) => ReferenceAssetItem.fromJson(Map<String, dynamic>.from(e)))
          // 严禁远端同步注入 local: 宿主机路径或路径穿越 ID
          .where((a) => a.id.isNotEmpty && ImageStore.isSafeStoreImageId(a.imageId))
          .toList() ??
      const <ReferenceAssetItem>[];

  static List<ReferenceAssetPack> _parseAssetPacks(dynamic raw) =>
      (raw as List?)
          ?.whereType<Map>()
          .map((e) => ReferenceAssetPack.fromJson(Map<String, dynamic>.from(e)))
          .where((p) => p.id.isNotEmpty)
          .toList() ??
      const <ReferenceAssetPack>[];

  static List<FavoriteCollection> _mergeCollections(
    List<FavoriteCollection> local,
    List<FavoriteCollection> remote,
    Map<String, int> tombstones,
  ) {
    final byId = <String, FavoriteCollection>{};
    for (final c in [...remote, ...local]) {
      final delAt = tombstones['col:${c.id}'] ?? 0;
      if (delAt > c.updatedAt) continue;
      final existing = byId[c.id];
      if (existing == null || c.updatedAt > existing.updatedAt) {
        byId[c.id] = c;
      }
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
      ids.addAll(t.outputImageIds.where((id) => !ImageStore.isLinkedFileId(id)));
      ids.addAll(t.inputImageIds.where((id) => !ImageStore.isLinkedFileId(id)));
      ids.addAll(
        t.transparentOriginalImages.where((id) => !ImageStore.isLinkedFileId(id)),
      );
      if (t.maskImageId != null && !ImageStore.isLinkedFileId(t.maskImageId!)) {
        ids.add(t.maskImageId!);
      }
      if (t.markupImageId != null && !ImageStore.isLinkedFileId(t.markupImageId!)) {
        ids.add(t.markupImageId!);
      }
    }
    for (final c in convs) {
      for (final m in c.messages) {
        ids.addAll(m.imageIds.where((id) => !ImageStore.isLinkedFileId(id)));
      }
      for (final branch in c.branches) {
        for (final m in branch) {
          ids.addAll(m.imageIds.where((id) => !ImageStore.isLinkedFileId(id)));
        }
      }
    }
    return ids;
  }

  static List<ReferenceAssetItem> _filterIncomingAssetsByMode(
    List<ReferenceAssetItem> remoteAssets, {
    required List<ReferenceAssetPack> remotePacks,
    required Set<String> localExistingSyncIds,
    required AssetSyncMode mode,
  }) {
    if (mode == AssetSyncMode.all) return remoteAssets;
    final packAssetIds = <String>{
      for (final p in remotePacks) ...p.assetIds,
    };
    return remoteAssets
        .where(
          (a) =>
              a.selectedAsReference ||
              packAssetIds.contains(a.id) ||
              localExistingSyncIds.contains(a.imageId),
        )
        .toList();
  }

  static Future<T> _withRetry<T>(
    Future<T> Function() action, {
    CancelToken? cancelToken,
    int maxAttempts = 3,
  }) async {
    Object? lastErr;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      if (cancelToken?.isCancelled == true) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: ''),
          reason: 'cancelled',
        );
      }
      try {
        return await action();
      } catch (e) {
        lastErr = e;
        if (attempt >= maxAttempts || cancelToken?.isCancelled == true) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 250 * attempt));
      }
    }
    throw lastErr!;
  }

  /// 解析 S3 ListObjectsV2 分页响应中的 NextContinuationToken（支持 >1000 张图片完整列举）
  static ({List<String> keys, String? nextContinuationToken}) parseS3ListPage(
    String xml,
  ) {
    final keys = parseXmlKeys(xml, isWebDav: false);
    final truncated = RegExp(
      r'<(?:[a-zA-Z0-9_-]+:)?IsTruncated>\s*true\s*</(?:[a-zA-Z0-9_-]+:)?IsTruncated>',
      caseSensitive: false,
    ).hasMatch(xml);
    if (!truncated) {
      return (keys: keys, nextContinuationToken: null);
    }
    final tokenMatch = RegExp(
      r'<(?:[a-zA-Z0-9_-]+:)?NextContinuationToken>([^<]+)</(?:[a-zA-Z0-9_-]+:)?NextContinuationToken>',
    ).firstMatch(xml);
    final rawToken = tokenMatch?.group(1)?.trim();
    final token = rawToken != null ? _unescapeXml(rawToken) : null;
    return (
      keys: keys,
      nextContinuationToken: (token != null && token.isNotEmpty) ? token : null,
    );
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

    await Future.wait(
      List.generate(limit < items.length ? limit : items.length, (_) => runWorker()),
    );
  }
}

class _S3Adapter implements EtagAwareSyncTransport {
  final CloudSyncConfig config;
  final Dio dio;

  _S3Adapter({required this.config, required this.dio});

  @override
  void close() => dio.close();

  String _fullKey(String relativeKey) =>
      CloudSyncService.buildS3FullKey(config, relativeKey);

  @override
  Future<void> ensureBaseDir() async {}

  @override
  Future<({Uint8List? bytes, String? etag})> getBytesWithEtag(
    String relativeKey, {
    CancelToken? cancelToken,
  }) async {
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
      options: Options(
        headers: {
          ...headers,
          // 禁止中间层对 manifest.json 透明 gzip 导致 Cloudflare R2 返回弱 ETag (W/"...")
          'Accept-Encoding': 'identity',
        },
        responseType: ResponseType.bytes,
      ),
    );
    if (resp.statusCode == 404) return (bytes: null, etag: null);
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw Exception('S3 读取失败 (HTTP ${resp.statusCode})');
    }
    final rawEtag = resp.headers.value('etag')?.trim();
    final strongEtag = (rawEtag != null &&
            rawEtag.isNotEmpty &&
            !rawEtag.startsWith('W/') &&
            !rawEtag.startsWith('w/'))
        ? rawEtag
        : null;
    return (
      bytes: Uint8List.fromList(resp.data ?? const []),
      etag: strongEtag,
    );
  }

  @override
  Future<Uint8List?> getBytes(String relativeKey, {CancelToken? cancelToken}) async {
    final res = await getBytesWithEtag(relativeKey, cancelToken: cancelToken);
    return res.bytes;
  }

  @override
  Future<void> putBytesWithEtag(
    String relativeKey,
    Uint8List bytes, {
    required String contentType,
    String? ifMatchEtag,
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
    final sendIfMatch = ifMatchEtag != null &&
        ifMatchEtag.trim().isNotEmpty &&
        !ifMatchEtag.trim().startsWith('W/') &&
        !ifMatchEtag.trim().startsWith('w/');
    final resp = await dio.putUri(
      uri,
      data: Stream.fromIterable([bytes]),
      cancelToken: cancelToken,
      options: Options(
        headers: {
          ...headers,
          'Content-Length': '${bytes.length}',
          if (sendIfMatch) 'If-Match': ifMatchEtag.trim(),
        },
      ),
    );
    if (resp.statusCode == 412) {
      throw const SyncPreconditionFailedException(
        '云端索引已被其他设备更新（并发写入冲突），请重试同步以合并最新变更',
      );
    }
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw Exception('S3 写入失败 (HTTP ${resp.statusCode})：${resp.data}');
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
  Future<Set<String>> listImageNames({CancelToken? cancelToken}) =>
      listNamesUnderFolder('images', cancelToken: cancelToken);

  Future<Set<String>> listNamesUnderFolder(
    String folder, {
    CancelToken? cancelToken,
  }) async {
    final imagesPrefix = '${_fullKey(folder)}/'.replaceFirst(RegExp(r'^/+'), '');
    final names = <String>{};
    String? continuationToken;
    var v2FailedOnFirstPage = false;

    void collectKeys(List<String> keys) {
      for (final rawKey in keys) {
        final k = rawKey.replaceFirst(RegExp(r'^/+'), '');
        if (!k.startsWith(imagesPrefix)) continue;
        final n = k.substring(imagesPrefix.length);
        if (n.isNotEmpty && !n.contains('/')) {
          names.add(n);
        }
      }
    }

    // 完整分页拉取 S3 ListObjectsV2（突破单页 1000 条限制）
    for (var page = 0; page < 500; page++) {
      if (cancelToken?.isCancelled == true) break;
      final qp = <String, String>{
        'list-type': '2',
        'prefix': imagesPrefix,
        'continuation-token': ?continuationToken,
      };
      final uri = CloudSyncService.buildS3ObjectUri(
        config,
        '',
        queryParameters: qp,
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
        if (page == 0) v2FailedOnFirstPage = true;
        break;
      }
      final parsed = CloudSyncService.parseS3ListPage(resp.data ?? '');
      collectKeys(parsed.keys);
      if (parsed.nextContinuationToken == null) break;
      continuationToken = parsed.nextContinuationToken;
    }

    // 兼容不支持 ListObjectsV2 的老式 S3/OSS/COS 端点，自动回退 ListObjects V1
    if (v2FailedOnFirstPage && cancelToken?.isCancelled != true) {
      final uri = CloudSyncService.buildS3ObjectUri(
        config,
        '',
        queryParameters: {'prefix': imagesPrefix},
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
      if ((resp.statusCode ?? 0) >= 200 && (resp.statusCode ?? 0) < 300) {
        collectKeys(CloudSyncService.parseXmlKeys(resp.data ?? '', isWebDav: false));
      }
    }

    return names;
  }
}

class _WebDavAdapter implements EtagAwareSyncTransport {
  final CloudSyncConfig config;
  final Dio dio;

  _WebDavAdapter({required this.config, required this.dio});

  @override
  void close() => dio.close();

  @override
  Future<({Uint8List? bytes, String? etag})> getBytesWithEtag(
    String relativeKey, {
    CancelToken? cancelToken,
  }) async {
    final resp = await dio.get<List<int>>(
      _urlFor(relativeKey),
      cancelToken: cancelToken,
      options: Options(headers: _authHeaders, responseType: ResponseType.bytes),
    );
    if (resp.statusCode == 404) return (bytes: null, etag: null);
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw Exception('WebDAV 读取失败 (HTTP ${resp.statusCode})');
    }
    final etag = resp.headers.value('etag')?.trim();
    return (
      bytes: Uint8List.fromList(resp.data ?? const []),
      etag: (etag != null && etag.isNotEmpty) ? etag : null,
    );
  }

  @override
  Future<void> putBytesWithEtag(
    String relativeKey,
    Uint8List bytes, {
    required String contentType,
    String? ifMatchEtag,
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
          if (ifMatchEtag != null && ifMatchEtag.isNotEmpty)
            'If-Match': ifMatchEtag,
        },
      ),
    );
    if (resp.statusCode == 412) {
      throw const SyncPreconditionFailedException(
        'WebDAV 远端索引已被其他设备更新（并发冲突），请重试同步',
      );
    }
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw Exception('WebDAV 写入失败 (HTTP ${resp.statusCode})');
    }
  }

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
    final base = config.webdavUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final prefix = config.webdavPrefix.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    final segments = [
      if (prefix.isNotEmpty) ...prefix.split('/').where((e) => e.isNotEmpty),
      'images',
    ];
    var current = base;
    for (final seg in segments) {
      current = '$current/$seg';
      try {
        await dio.request(
          current,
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
    const propfindBody =
        '<?xml version="1.0" encoding="utf-8"?>'
        '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>';
    final baseImagesUrl = _urlFor('images');
    Response<String> resp = await dio.request<String>(
      '$baseImagesUrl/',
      data: propfindBody,
      cancelToken: cancelToken,
      options: Options(
        method: 'PROPFIND',
        headers: {
          ..._authHeaders,
          'Depth': '1',
          'Content-Type': 'application/xml; charset=utf-8',
        },
        responseType: ResponseType.plain,
      ),
    );
    // 兼容部分 WebDAV 服务（如部分 Alist / Nginx 配置）对尾部斜杠返回 301/400/405
    if ((resp.statusCode ?? 0) != 404 &&
        ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300)) {
      resp = await dio.request<String>(
        baseImagesUrl,
        data: propfindBody,
        cancelToken: cancelToken,
        options: Options(
          method: 'PROPFIND',
          headers: {
            ..._authHeaders,
            'Depth': '1',
            'Content-Type': 'application/xml; charset=utf-8',
          },
          responseType: ResponseType.plain,
        ),
      );
    }
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      return {};
    }
    final hrefs = CloudSyncService.parseXmlKeys(resp.data ?? '', isWebDav: true);
    final names = <String>{};
    for (final rawHref in hrefs) {
      final h = rawHref.split('?').first.split('#').first;
      if (h.endsWith('/')) continue;
      final seg = h.split('/').where((e) => e.isNotEmpty).lastOrNull;
      if (seg != null && seg != 'images' && seg.contains('.')) {
        names.add(seg);
      }
    }
    return names;
  }
}
