import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../domain/image_utils.dart';
import '../models/reference_asset.dart';
import '../models/task_models.dart';
import '../services/cloud_sync_service.dart';
import '../services/gallery_album_service.dart';
import '../services/gallery_saver_service.dart';
import '../services/image_transcode_service.dart';
import '../services/share_intent_service.dart';
import '../storage/image_store.dart';
import 'services_provider.dart';

class AlbumImportSummary {
  final int librariesAffected;
  final int addedCount;
  final int skippedDuplicates;
  final List<String> libraryNames;

  const AlbumImportSummary({
    required this.librariesAffected,
    required this.addedCount,
    required this.skippedDuplicates,
    required this.libraryNames,
  });
}

class LibraryMergePreview {
  final String sourceLibraryId;
  final String targetLibraryId;
  final int sourceAssetCount;
  final int targetAssetCount;
  final int uniqueToAddCount;
  final int duplicateCount;

  const LibraryMergePreview({
    required this.sourceLibraryId,
    required this.targetLibraryId,
    required this.sourceAssetCount,
    required this.targetAssetCount,
    required this.uniqueToAddCount,
    required this.duplicateCount,
  });

  int get mergedTotalCount => targetAssetCount + uniqueToAddCount;
}

class LibraryMergeSummary {
  final String sourceLibraryId;
  final String sourceLibraryName;
  final String targetLibraryId;
  final String targetLibraryName;
  final int addedCount;
  final int duplicateCount;
  final int mergedMetadataCount;
  final int totalTargetCount;
  final int syncedToAlbumCount;
  final bool sourceDeleted;

  const LibraryMergeSummary({
    required this.sourceLibraryId,
    required this.sourceLibraryName,
    required this.targetLibraryId,
    required this.targetLibraryName,
    required this.addedCount,
    required this.duplicateCount,
    this.mergedMetadataCount = 0,
    required this.totalTargetCount,
    this.syncedToAlbumCount = 0,
    required this.sourceDeleted,
  });
}

class ReferenceAssetsState {
  final List<AssetLibrary> libraries;
  final List<ReferenceAssetItem> assets;
  final List<ReferenceAssetPack> packs;
  final List<TrashedAssetItem> trash;
  final bool loaded;

  // 惰性 O(1) 内存索引：避免 50+ 人设库 × 上千张资产在高速滚动时反复 O(N) 线性过滤
  Map<String, AssetLibrary>? _libraryByIdCache;
  Map<String, ReferenceAssetItem>? _assetByIdCache;
  Map<String, TrashedAssetItem>? _trashedByIdCache;
  Map<String, List<ReferenceAssetItem>>? _assetsByLibraryCache;
  Map<String, List<ReferenceAssetItem>>? _selectedByLibraryCache;
  Map<String, List<String>>? _coverImageIdsByLibraryCache;
  Map<String, Set<String>>? _libraryIdsByImageIdCache;
  Map<String, String>? _canonicalImageIdByHashCache;
  Set<String>? _referencedImageIdsCache;

  ReferenceAssetsState({
    this.libraries = const [],
    this.assets = const [],
    this.packs = const [],
    this.trash = const [],
    this.loaded = false,
  });

  void _ensureAssetIndexes() {
    if (_assetsByLibraryCache != null) return;
    final byLib = <String, List<ReferenceAssetItem>>{};
    final selByLib = <String, List<ReferenceAssetItem>>{};
    final byAssetId = <String, ReferenceAssetItem>{};
    final libIdsByImg = <String, Set<String>>{};
    final canonicalByHash = <String, String>{};
    final refImgIds = <String>{};

    for (final a in assets) {
      byAssetId[a.id] = a;
      refImgIds.add(a.imageId);
      byLib.putIfAbsent(a.libraryId, () => []).add(a);
      if (a.selectedAsReference) {
        selByLib.putIfAbsent(a.libraryId, () => []).add(a);
      }
      libIdsByImg.putIfAbsent(a.imageId, () => <String>{}).add(a.libraryId);
      if (a.contentHash != null && a.contentHash!.isNotEmpty) {
        libIdsByImg.putIfAbsent(a.contentHash!, () => <String>{}).add(a.libraryId);
      }
      // 建立 64 位 SHA-256 哈希 -> 标准同步文件名（<sha256>.<ext>）索引，用于 R2 图床直接复用风格库已上传链接
      if (!ImageStore.isLinkedFileId(a.imageId)) {
        final dot = a.imageId.indexOf('.');
        final hex = dot > 0 ? a.imageId.substring(0, dot) : a.imageId;
        if (hex.length == 64) {
          canonicalByHash.putIfAbsent(hex.toLowerCase(), () => a.imageId);
        }
      }
      final ch = a.contentHash?.trim() ?? '';
      if (ch.isNotEmpty) {
        final dot = ch.indexOf('.');
        final hex = dot > 0 ? ch.substring(0, dot) : ch;
        if (hex.length == 64) {
          final fallbackExt = ImageUtils.extensionFromMime(a.mimeType);
          final canonical = dot > 0 ? ch : '$hex.$fallbackExt';
          canonicalByHash.putIfAbsent(hex.toLowerCase(), () => canonical);
        }
      }
    }

    for (final t in trash) {
      if (t.item.imageId.isNotEmpty) {
        refImgIds.add(t.item.imageId);
      }
    }

    final covers = <String, List<String>>{};
    for (final entry in byLib.entries) {
      final pinned = selByLib[entry.key] ?? const <ReferenceAssetItem>[];
      final out = <String>[];
      for (final a in pinned) {
        out.add(a.imageId);
        if (out.length == 4) break;
      }
      if (out.length < 4) {
        for (final a in entry.value) {
          if (a.selectedAsReference) continue;
          out.add(a.imageId);
          if (out.length == 4) break;
        }
      }
      covers[entry.key] = out;
    }

    _assetsByLibraryCache = byLib;
    _selectedByLibraryCache = selByLib;
    _assetByIdCache = byAssetId;
    _libraryIdsByImageIdCache = libIdsByImg;
    _canonicalImageIdByHashCache = canonicalByHash;
    _referencedImageIdsCache = refImgIds;
    _coverImageIdsByLibraryCache = covers;
  }

  Map<String, AssetLibrary> get _libraryByIdMap {
    return _libraryByIdCache ??= {
      for (final lib in libraries) lib.id: lib,
    };
  }

  Set<String> get referencedImageIds {
    _ensureAssetIndexes();
    return _referencedImageIdsCache!;
  }

  AssetLibrary? libraryById(String id) => _libraryByIdMap[id];

  AssetLibrary? libraryByName(String name) {
    final target = name.trim().toLowerCase();
    for (final lib in libraries) {
      if (lib.name.trim().toLowerCase() == target) return lib;
    }
    return null;
  }

  ReferenceAssetItem? assetById(String id) {
    _ensureAssetIndexes();
    return _assetByIdCache![id];
  }

  TrashedAssetItem? trashedById(String id) {
    final map = _trashedByIdCache ??= {
      for (final t in trash) t.id: t,
    };
    return map[id];
  }

  List<ReferenceAssetItem> assetsInLibrary(String libraryId) {
    _ensureAssetIndexes();
    return _assetsByLibraryCache![libraryId] ?? const [];
  }

  List<ReferenceAssetItem> selectedReferencesInLibrary(String libraryId) {
    _ensureAssetIndexes();
    return _selectedByLibraryCache![libraryId] ?? const [];
  }

  /// O(1) 获取资料库封面拼接图 ID（最多 4 张，已勾选参考图优先）
  List<String> coverImageIdsForLibrary(String libraryId) {
    _ensureAssetIndexes();
    return _coverImageIdsByLibraryCache![libraryId] ?? const [];
  }

  /// 计算按规则应自动存入的目标资料库 ID：
  /// 1. 仅 1 个资料库且勾选自动存入 -> 自动存入该库
  /// 2. 多个资料库但仅有 1 个开启自动存入 -> 自动存入那 1 个库
  /// 3. 多个资料库且 >=2 个开启自动存入 -> 不自动存入（返回空列表，交由用户在任务条目手动选择）
  List<String> resolveAutoSaveLibraryIds(List<String> referencedLibraryIds) {
    final seen = <String>{};
    final autoEnabled = <String>[];
    for (final lid in referencedLibraryIds) {
      if (!seen.add(lid)) continue;
      final lib = libraryById(lid);
      if (lib != null && lib.autoSaveGenerated) {
        autoEnabled.add(lid);
      }
    }
    return autoEnabled.length == 1 ? autoEnabled : const [];
  }

  /// O(1) 检查任务成图已归档在哪些资料库中
  Set<String> libraryIdsContainingAnyImage(Iterable<String> imageIds) {
    _ensureAssetIndexes();
    final map = _libraryIdsByImageIdCache!;
    final result = <String>{};
    for (final id in imageIds) {
      final libs = map[id];
      if (libs != null) result.addAll(libs);
    }
    return result;
  }

  /// O(1) 快速判断任务是否有任意成图已归档在资料库中
  bool hasAnyImageInLibraries(Iterable<String> imageIds) {
    _ensureAssetIndexes();
    final map = _libraryIdsByImageIdCache!;
    for (final id in imageIds) {
      if (map.containsKey(id)) return true;
    }
    return false;
  }

  /// O(1) 检查某图片 SHA-256 哈希（或资产 ID）是否已存在于风格/角色资产库中，
  /// 若存在则返回其云同步标准文件名（`<sha256>.<ext>`），便于 R2 图床直接复用同步直链
  String? findSyncedLibraryImageId({
    required String sha256Hex,
    String? sourceAssetId,
  }) {
    _ensureAssetIndexes();
    final lowerHex = sha256Hex.toLowerCase();
    final byHash = _canonicalImageIdByHashCache![lowerHex];
    if (byHash != null) return byHash;
    if (sourceAssetId != null && sourceAssetId.isNotEmpty) {
      final asset = _assetByIdCache![sourceAssetId];
      if (asset != null) {
        if (!ImageStore.isLinkedFileId(asset.imageId)) {
          return asset.imageId;
        }
        final ch = asset.contentHash?.trim() ?? '';
        if (ch.isNotEmpty) {
          return ch.contains('.')
              ? ch
              : '$ch.${ImageUtils.extensionFromMime(asset.mimeType)}';
        }
        return '$lowerHex.${ImageUtils.extensionFromMime(asset.mimeType)}';
      }
    }
    return null;
  }

  ReferenceAssetsState copyWith({
    List<AssetLibrary>? libraries,
    List<ReferenceAssetItem>? assets,
    List<ReferenceAssetPack>? packs,
    List<TrashedAssetItem>? trash,
    bool? loaded,
  }) {
    return ReferenceAssetsState(
      libraries: libraries ?? this.libraries,
      assets: assets ?? this.assets,
      packs: packs ?? this.packs,
      trash: trash ?? this.trash,
      loaded: loaded ?? this.loaded,
    );
  }
}

class ReferenceAssetsNotifier extends Notifier<ReferenceAssetsState> {
  static const _uuid = Uuid();
  static const String defaultLibraryId = 'default';
  static const String librariesKvKey = 'reference_asset_libraries_v1';
  static const String assetsKvKey = 'reference_assets_v1';
  static const String packsKvKey = 'reference_asset_packs_v1';
  static const String trashKvKey = 'reference_assets_trash_v1';
  static const String _librariesKvKey = librariesKvKey;
  static const String _assetsKvKey = assetsKvKey;
  static const String _packsKvKey = packsKvKey;
  static const String _trashKvKey = trashKvKey;

  @override
  ReferenceAssetsState build() => ReferenceAssetsState();

  Future<void> load() async {
    final db = ref.read(localDatabaseProvider);
    var libraries = <AssetLibrary>[];
    var assets = <ReferenceAssetItem>[];
    var packs = <ReferenceAssetPack>[];
    var trash = <TrashedAssetItem>[];
    try {
      final rawLibs = await db.getKv(_librariesKvKey);
      if (rawLibs != null && rawLibs.isNotEmpty) {
        final decoded = jsonDecode(rawLibs);
        if (decoded is List) {
          libraries = decoded
              .whereType<Map>()
              .map((e) => AssetLibrary.fromJson(Map<String, dynamic>.from(e)))
              .where((l) => l.id.isNotEmpty)
              .toList();
        }
      }
      final rawAssets = await db.getKv(_assetsKvKey);
      if (rawAssets != null && rawAssets.isNotEmpty) {
        final decoded = jsonDecode(rawAssets);
        if (decoded is List) {
          assets = decoded
              .whereType<Map>()
              .map((e) => ReferenceAssetItem.fromJson(Map<String, dynamic>.from(e)))
              .where((a) => a.id.isNotEmpty && a.imageId.isNotEmpty)
              .toList();
        }
      }
      final rawPacks = await db.getKv(_packsKvKey);
      if (rawPacks != null && rawPacks.isNotEmpty) {
        final decoded = jsonDecode(rawPacks);
        if (decoded is List) {
          packs = decoded
              .whereType<Map>()
              .map((e) => ReferenceAssetPack.fromJson(Map<String, dynamic>.from(e)))
              .where((p) => p.id.isNotEmpty)
              .toList();
        }
      }
      final rawTrash = await db.getKv(_trashKvKey);
      if (rawTrash != null && rawTrash.isNotEmpty) {
        final decoded = jsonDecode(rawTrash);
        if (decoded is List) {
          trash = decoded
              .whereType<Map>()
              .map((e) => TrashedAssetItem.fromJson(Map<String, dynamic>.from(e)))
              .where((t) => t.id.isNotEmpty && t.item.imageId.isNotEmpty)
              .toList()
            ..sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
        }
      }
    } catch (_) {}

    // 兼容历史资产：若存在引用了未登记 libraryId 的资产，自动补建对应库
    final knownLibIds = libraries.map((l) => l.id).toSet();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final a in assets) {
      if (!knownLibIds.contains(a.libraryId)) {
        knownLibIds.add(a.libraryId);
        libraries.add(
          AssetLibrary(
            id: a.libraryId,
            name: a.libraryId == defaultLibraryId ? '默认资产库' : a.libraryId,
            defaultRole: ReferenceImageRole.general,
            createdAt: now,
            updatedAt: now,
          ),
        );
      }
    }

    state = state.copyWith(
      libraries: libraries,
      assets: assets,
      packs: packs,
      trash: trash,
      loaded: true,
    );
  }

  Future<void> _persist() async {
    final db = ref.read(localDatabaseProvider);
    // Capture snapshots up-front: after awaits the provider may already be disposed.
    final snapshot = state;
    final librariesJson =
        jsonEncode(snapshot.libraries.map((e) => e.toJson()).toList());
    final assetsJson =
        jsonEncode(snapshot.assets.map((e) => e.toJson()).toList());
    final packsJson =
        jsonEncode(snapshot.packs.map((e) => e.toJson()).toList());
    final trashJson =
        jsonEncode(snapshot.trash.map((e) => e.toJson()).toList());
    await db.putKv(_librariesKvKey, librariesJson);
    await db.putKv(_assetsKvKey, assetsJson);
    await db.putKv(_packsKvKey, packsJson);
    await db.putKv(_trashKvKey, trashJson);
  }

  /// 创建新角色 / 风格资产库
  Future<AssetLibrary> createLibrary({
    required String name,
    ReferenceImageRole defaultRole = ReferenceImageRole.subject,
    String? roleNote,
    String? defaultPromptSuffix,
    bool autoSaveGenerated = false,
    String? sourceAlbumName,
    bool syncToAlbum = false,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final lib = AssetLibrary(
      id: _uuid.v4(),
      name: name.trim().isEmpty ? '未命名资产库' : name.trim(),
      defaultRole: defaultRole,
      roleNote: (roleNote != null && roleNote.trim().isNotEmpty)
          ? roleNote.trim()
          : null,
      defaultPromptSuffix:
          (defaultPromptSuffix != null && defaultPromptSuffix.trim().isNotEmpty)
              ? defaultPromptSuffix.trim()
              : null,
      autoSaveGenerated: autoSaveGenerated,
      sourceAlbumName:
          (sourceAlbumName != null && sourceAlbumName.trim().isNotEmpty)
              ? sourceAlbumName.trim()
              : null,
      syncToAlbum: syncToAlbum,
      createdAt: now,
      updatedAt: now,
    );
    state = state.copyWith(libraries: [lib, ...state.libraries], loaded: true);
    await _persist();
    return lib;
  }

  /// 按相册/角色名称查找已有库，不存在则自动创建
  Future<AssetLibrary> ensureLibraryByName(
    String name, {
    ReferenceImageRole defaultRole = ReferenceImageRole.subject,
  }) async {
    final cleaned = name.trim().isEmpty ? '分享导入' : name.trim();
    final existing = state.libraryByName(cleaned);
    if (existing != null) return existing;
    return createLibrary(name: cleaned, defaultRole: defaultRole);
  }

  Future<void> updateLibrary(AssetLibrary updated) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final prev = state.libraryById(updated.id);
    final minNext = prev != null ? prev.updatedAt + 1 : now;
    final stamped = updated.copyWith(
      updatedAt: updated.updatedAt >= minNext
          ? updated.updatedAt
          : (now >= minNext ? now : minNext),
    );
    state = state.copyWith(
      libraries:
          state.libraries.map((l) => l.id == stamped.id ? stamped : l).toList(),
    );
    await _persist();
  }

  /// 删除资产库（默认将库内资产移入本机回收站方便误删找回，同时记录墓碑；绝不删除仍被历史任务引用的图片或电脑原文件）
  Future<void> deleteLibrary(
    String libraryId, {
    bool moveToTrash = true,
  }) async {
    final targetLib = state.libraryById(libraryId);
    final removedAssets =
        state.assets.where((a) => a.libraryId == libraryId).toList();
    final removedAssetIds = removedAssets.map((a) => a.id).toSet();
    var deleteTs = DateTime.now().millisecondsSinceEpoch;
    if (targetLib != null && targetLib.updatedAt >= deleteTs) {
      deleteTs = targetLib.updatedAt + 1;
    }
    for (final a in removedAssets) {
      final ver = a.updatedAt > a.createdAt ? a.updatedAt : a.createdAt;
      if (ver >= deleteTs) deleteTs = ver + 1;
    }

    final nextLibs = state.libraries.where((l) => l.id != libraryId).toList();
    final nextAssets =
        state.assets.where((a) => a.libraryId != libraryId).toList();
    final nextPacks = state.packs
        .map(
          (p) => p.copyWith(
            assetIds:
                p.assetIds.where((id) => !removedAssetIds.contains(id)).toList(),
          ),
        )
        .toList();
    final nextTrash = moveToTrash && removedAssets.isNotEmpty
        ? _prependToTrash(
            state.trash,
            removedAssets.map(
              (a) => TrashedAssetItem(
                id: a.id,
                item: a,
                originalLibraryName: targetLib?.name ?? '默认资产库',
                originalLibraryRole: targetLib?.defaultRole ?? a.role,
                deletedAt: deleteTs,
              ),
            ),
          )
        : state.trash;

    state = state.copyWith(
      libraries: nextLibs,
      assets: nextAssets,
      packs: nextPacks,
      trash: nextTrash,
    );
    await _persist();

    final libNameLower = targetLib?.name.trim().toLowerCase();
    final tombstones = <(String, String)>[
      ('assetLib', libraryId),
      if (libNameLower != null && libNameLower.isNotEmpty)
        ('assetLibName', libNameLower),
      ..._buildTombstonesForAssets(
        removedAssets,
        fallbackLibNameLower:
            (libNameLower != null && libNameLower.isNotEmpty) ? libNameLower : null,
      ),
    ];
    await ref
        .read(cloudSyncServiceProvider)
        .recordTombstonesBatch(tombstones, timestampMs: deleteTs);
    if (!moveToTrash && removedAssets.isNotEmpty) {
      await _cleanupUnreferencedLocalImages(removedAssets.map((a) => a.imageId));
    }
  }

  static final RegExp _sha256PrefixRe =
      RegExp(r'^([a-fA-F0-9]{64})(?:\.[a-zA-Z0-9]{2,6})?$');

  static String? _extractSha256Hex(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final match = _sha256PrefixRe.firstMatch(trimmed);
    return match?.group(1)?.toLowerCase();
  }

  static bool _isFileDirectlyInFolder(String filePath, String folderPath) {
    return _pathKey(p.dirname(p.normalize(filePath))) ==
        _pathKey(p.normalize(folderPath));
  }

  /// 计算单个资产的内容去重指纹（优先按图片内容 SHA-256 归一化，兼容沙箱图片与桌面直连 `local:` 文件）
  Future<
      ({
        String key,
        String? sha256Hex,
        String? canonicalId,
        String? fileStamp,
      })> _resolveAssetDedupFingerprint(ReferenceAssetItem item) async {
    final imageStore = ref.read(imageStoreProvider);
    if (ImageStore.isLinkedFileId(item.imageId)) {
      final filePath = ImageStore.linkedFilePath(item.imageId);
      final file = File(filePath);
      if (await file.exists()) {
        String? fileStamp;
        try {
          final st = await file.stat();
          fileStamp = '${st.size}:${st.modified.millisecondsSinceEpoch}';
        } catch (_) {}
        final cachedHex = _extractSha256Hex(item.contentHash);
        if (cachedHex != null &&
            fileStamp != null &&
            item.sourceFileStamp == fileStamp) {
          final trimmedHash = item.contentHash!.trim();
          final canonical = ImageStore.canonicalIdPattern.hasMatch(trimmedHash)
              ? trimmedHash
              : '$cachedHex.${ImageUtils.extensionFromMime(item.mimeType)}';
          return (
            key: 'sha256:$cachedHex',
            sha256Hex: cachedHex,
            canonicalId: canonical,
            fileStamp: fileStamp,
          );
        }
        try {
          final bytes = await file.readAsBytes();
          if (bytes.isNotEmpty) {
            final hex = ImageUtils.sha256Hex(bytes).toLowerCase();
            final mime =
                ImageUtils.detectMimeFromBytes(bytes, fallback: item.mimeType);
            final ext = ImageUtils.extensionFromMime(mime);
            return (
              key: 'sha256:$hex',
              sha256Hex: hex,
              canonicalId: '$hex.$ext',
              fileStamp: fileStamp,
            );
          }
        } catch (_) {}
      }
      final cachedHex = _extractSha256Hex(item.contentHash);
      if (cachedHex != null) {
        final trimmedHash = item.contentHash!.trim();
        final canonical = ImageStore.canonicalIdPattern.hasMatch(trimmedHash)
            ? trimmedHash
            : '$cachedHex.${ImageUtils.extensionFromMime(item.mimeType)}';
        return (
          key: 'sha256:$cachedHex',
          sha256Hex: cachedHex,
          canonicalId: canonical,
          fileStamp: item.sourceFileStamp,
        );
      }
      return (
        key: 'path:${_pathKey(filePath)}',
        sha256Hex: null,
        canonicalId: null,
        fileStamp: item.sourceFileStamp,
      );
    }

    final hex =
        _extractSha256Hex(item.imageId) ?? _extractSha256Hex(item.contentHash);
    if (hex != null) {
      final canonical = ImageStore.canonicalIdPattern.hasMatch(item.imageId)
          ? item.imageId
          : '$hex.${ImageUtils.extensionFromMime(item.mimeType)}';
      return (
        key: 'sha256:$hex',
        sha256Hex: hex,
        canonicalId: canonical,
        fileStamp: null,
      );
    }

    try {
      final bytes = await imageStore.readBytes(item.imageId);
      if (bytes != null && bytes.isNotEmpty) {
        final computedHex = ImageUtils.sha256Hex(bytes).toLowerCase();
        final mime =
            ImageUtils.detectMimeFromBytes(bytes, fallback: item.mimeType);
        final ext = ImageUtils.extensionFromMime(mime);
        return (
          key: 'sha256:$computedHex',
          sha256Hex: computedHex,
          canonicalId: '$computedHex.$ext',
          fileStamp: null,
        );
      }
    } catch (_) {}

    return (
      key: 'id:${item.imageId}',
      sha256Hex: null,
      canonicalId: null,
      fileStamp: null,
    );
  }

  /// 预计算两个参考库的去重合并结果（不修改任何状态，供合并弹窗实时展示预计新增与去重数量）
  Future<LibraryMergePreview> previewMergeLibraries({
    required String sourceLibraryId,
    required String targetLibraryId,
  }) async {
    if (sourceLibraryId == targetLibraryId) {
      final count = state.assetsInLibrary(targetLibraryId).length;
      return LibraryMergePreview(
        sourceLibraryId: sourceLibraryId,
        targetLibraryId: targetLibraryId,
        sourceAssetCount: count,
        targetAssetCount: count,
        uniqueToAddCount: 0,
        duplicateCount: count,
      );
    }

    final sourceAssets = state.assetsInLibrary(sourceLibraryId);
    final targetAssets = state.assetsInLibrary(targetLibraryId);
    final seenKeys = <String>{};

    for (final t in targetAssets) {
      final fp = await _resolveAssetDedupFingerprint(t);
      seenKeys.add(fp.key);
    }

    var uniqueToAdd = 0;
    var duplicates = 0;
    for (final s in sourceAssets) {
      final fp = await _resolveAssetDedupFingerprint(s);
      if (seenKeys.add(fp.key)) {
        uniqueToAdd++;
      } else {
        duplicates++;
      }
    }

    return LibraryMergePreview(
      sourceLibraryId: sourceLibraryId,
      targetLibraryId: targetLibraryId,
      sourceAssetCount: sourceAssets.length,
      targetAssetCount: targetAssets.length,
      uniqueToAddCount: uniqueToAdd,
      duplicateCount: duplicates,
    );
  }

  /// 将来源参考库去重合并到目标参考库：
  /// - 按图片内容 SHA-256 去重（兼容沙箱原图与桌面直连本地文件夹）；
  /// - 重复条目保留目标库记录，同时合并双方的「参考资产」勾选、自定义名称、角色分工与备注；
  /// - 若目标库为桌面直连文件夹，新增图片自动写入该文件夹以保持目录同步；
  /// - 若 `deleteSourceLibrary` 为 true，移除来源库、重写受影响的跨库套组引用并写入云同步墓碑。
  Future<LibraryMergeSummary> mergeLibraries({
    required String sourceLibraryId,
    required String targetLibraryId,
    bool deleteSourceLibrary = true,
  }) async {
    if (sourceLibraryId == targetLibraryId) {
      throw ArgumentError('不能将参考库合并到自身');
    }
    final sourceLib = state.libraryById(sourceLibraryId);
    final targetLib = state.libraryById(targetLibraryId);
    if (sourceLib == null || targetLib == null) {
      throw StateError('找不到指定的参考库');
    }

    final targetAssets =
        state.assets.where((a) => a.libraryId == targetLibraryId).toList();
    final sourceAssets =
        state.assets.where((a) => a.libraryId == sourceLibraryId).toList();

    var mergeTs = DateTime.now().millisecondsSinceEpoch;
    if (sourceLib.updatedAt >= mergeTs) mergeTs = sourceLib.updatedAt + 1;
    if (targetLib.updatedAt >= mergeTs) mergeTs = targetLib.updatedAt + 1;
    for (final a in [...targetAssets, ...sourceAssets]) {
      final ver = a.updatedAt > a.createdAt ? a.updatedAt : a.createdAt;
      if (ver >= mergeTs) mergeTs = ver + 1;
    }

    final imageStore = ref.read(imageStoreProvider);
    final cloudSync = ref.read(cloudSyncServiceProvider);
    final seenByKey = <String, ReferenceAssetItem>{};
    final updatedTargetById = <String, ReferenceAssetItem>{};
    final movedOrAdded = <ReferenceAssetItem>[];
    final movedOrAddedIndexById = <String, int>{};

    for (final t in targetAssets) {
      final fp = await _resolveAssetDedupFingerprint(t);
      var current = t;
      final refreshedHash = fp.canonicalId ?? fp.sha256Hex;
      if (refreshedHash != null &&
          (t.contentHash != refreshedHash ||
              (fp.fileStamp != null && t.sourceFileStamp != fp.fileStamp))) {
        current = t.copyWith(
          contentHash: refreshedHash,
          sourceFileStamp: fp.fileStamp ?? t.sourceFileStamp,
        );
        updatedTargetById[current.id] = current;
      }
      seenByKey.putIfAbsent(fp.key, () => current);
    }

    var addedCount = 0;
    var duplicateCount = 0;
    var mergedMetadataCount = 0;
    final assetIdRemap = <String, String>{};
    final discardedSourceDuplicates = <ReferenceAssetItem>[];
    final movedUniqueSources =
        <({ReferenceAssetItem source, String? syncId})>[];
    final toSyncToAlbum = <String>[];

    for (final src in sourceAssets) {
      final fp = await _resolveAssetDedupFingerprint(src);
      final existing = seenByKey[fp.key];
      if (existing != null) {
        duplicateCount++;
        final mergedSelected =
            existing.selectedAsReference || src.selectedAsReference;
        final existingNote = existing.note?.trim() ?? '';
        final srcNote = src.note?.trim() ?? '';
        final mergedNote = existingNote.isNotEmpty
            ? existing.note
            : (srcNote.isNotEmpty ? srcNote : null);
        final adoptCustomName =
            !existing.hasCustomName && src.hasCustomName && src.name.trim().isNotEmpty;
        final mergedName = adoptCustomName ? src.name.trim() : existing.name;
        final mergedHasCustomName = existing.hasCustomName || adoptCustomName;
        final mergedRole = (existing.role == ReferenceImageRole.general &&
                src.role != ReferenceImageRole.general)
            ? src.role
            : existing.role;
        final mergedLastUsed = existing.lastUsedAt >= src.lastUsedAt
            ? existing.lastUsedAt
            : src.lastUsedAt;
        final mergedHash =
            existing.contentHash ?? fp.canonicalId ?? fp.sha256Hex ?? src.contentHash;

        final metaChanged = mergedSelected != existing.selectedAsReference ||
            mergedNote != existing.note ||
            mergedName != existing.name ||
            mergedHasCustomName != existing.hasCustomName ||
            mergedRole != existing.role;
        final anyChanged = metaChanged ||
            mergedLastUsed != existing.lastUsedAt ||
            mergedHash != existing.contentHash;

        if (anyChanged) {
          final mergedExisting = existing.copyWith(
            name: mergedName,
            hasCustomName: mergedHasCustomName,
            role: mergedRole,
            note: mergedNote,
            selectedAsReference: mergedSelected,
            contentHash: mergedHash,
            updatedAt: metaChanged ? mergeTs : existing.updatedAt,
            lastUsedAt: mergedLastUsed,
          );
          seenByKey[fp.key] = mergedExisting;
          final movedIdx = movedOrAddedIndexById[mergedExisting.id];
          if (movedIdx != null) {
            movedOrAdded[movedIdx] = mergedExisting;
          } else {
            updatedTargetById[mergedExisting.id] = mergedExisting;
          }
          if (metaChanged) mergedMetadataCount++;
        }

        if (deleteSourceLibrary) {
          assetIdRemap[src.id] = existing.id;
          discardedSourceDuplicates.add(
            src.copyWith(
              contentHash: fp.canonicalId ?? fp.sha256Hex ?? src.contentHash,
            ),
          );
        }
        continue;
      }

      var effectiveImageId = src.imageId;
      var effectiveMime = src.mimeType;
      var effectiveHash = fp.canonicalId ?? fp.sha256Hex ?? src.contentHash;
      var effectiveFileStamp = fp.fileStamp ?? src.sourceFileStamp;

      if (targetLib.isLinkedFolder) {
        final alreadyInTargetFolder = ImageStore.isLinkedFileId(src.imageId) &&
            _isFileDirectlyInFolder(
              ImageStore.linkedFilePath(src.imageId),
              targetLib.linkedFolderPath!,
            );
        if (!alreadyInTargetFolder) {
          try {
            final bytes = await imageStore.readBytes(src.imageId);
            if (bytes != null && bytes.isNotEmpty) {
              effectiveMime =
                  ImageUtils.detectMimeFromBytes(bytes, fallback: src.mimeType);
              final writtenPath = await _writeBytesToLinkedFolder(
                targetLib.linkedFolderPath!,
                bytes,
                baseName: src.name.trim().isEmpty ? 'aidraw_asset' : src.name.trim(),
                mimeType: effectiveMime,
              );
              if (writtenPath != null) {
                effectiveImageId = ImageStore.makeLinkedFileId(writtenPath);
                try {
                  final st = await File(writtenPath).stat();
                  effectiveFileStamp =
                      '${st.size}:${st.modified.millisecondsSinceEpoch}';
                } catch (_) {
                  effectiveFileStamp = null;
                }
              } else if (ImageStore.isLinkedFileId(src.imageId)) {
                effectiveImageId = await imageStore.saveBytes(
                  bytes,
                  mimeType: effectiveMime,
                );
                effectiveHash = effectiveImageId;
                effectiveFileStamp = null;
              }
            }
          } catch (_) {}
        }
      } else if (ImageStore.isLinkedFileId(src.imageId)) {
        try {
          final bytes = await imageStore.readBytes(src.imageId);
          if (bytes != null && bytes.isNotEmpty) {
            effectiveMime =
                ImageUtils.detectMimeFromBytes(bytes, fallback: src.mimeType);
            effectiveImageId = await imageStore.saveBytes(
              bytes,
              mimeType: effectiveMime,
            );
            effectiveHash = effectiveImageId;
            effectiveFileStamp = null;
          } else if (fp.canonicalId != null &&
              await imageStore.getFilePath(fp.canonicalId!) != null) {
            effectiveImageId = fp.canonicalId!;
            effectiveFileStamp = null;
          }
        } catch (_) {}
      }

      final newId = deleteSourceLibrary ? src.id : _uuid.v4();
      final mergedItem = ReferenceAssetItem(
        id: newId,
        libraryId: targetLib.id,
        name: src.name,
        hasCustomName: src.hasCustomName,
        imageId: effectiveImageId,
        mimeType: effectiveMime,
        role: src.role,
        note: src.note,
        selectedAsReference: src.selectedAsReference,
        isGeneratedOutput: src.isGeneratedOutput,
        contentHash: effectiveHash,
        sourceFileStamp: effectiveFileStamp,
        createdAt: src.createdAt,
        updatedAt: mergeTs,
        lastUsedAt: src.lastUsedAt,
      );
      movedOrAddedIndexById[mergedItem.id] = movedOrAdded.length;
      movedOrAdded.add(mergedItem);
      seenByKey[fp.key] = mergedItem;
      addedCount++;
      if (deleteSourceLibrary) {
        final srcSyncId = !ImageStore.isLinkedFileId(src.imageId)
            ? src.imageId
            : (fp.canonicalId ?? src.contentHash);
        movedUniqueSources.add((source: src, syncId: srcSyncId));
      }
      if (targetLib.syncToAlbum) {
        toSyncToAlbum.add(effectiveImageId);
      }
    }

    final updatedTargetLib = targetLib.copyWith(updatedAt: mergeTs);
    final nextLibraries = <AssetLibrary>[
      for (final lib in state.libraries)
        if (lib.id == targetLib.id)
          updatedTargetLib
        else if (!deleteSourceLibrary || lib.id != sourceLib.id)
          lib,
    ];

    final nextAssets = <ReferenceAssetItem>[];
    var insertedMoved = false;
    for (final a in state.assets) {
      if (deleteSourceLibrary && a.libraryId == sourceLib.id) {
        continue;
      }
      final replaced = updatedTargetById[a.id] ?? a;
      nextAssets.add(replaced);
    }
    if (movedOrAdded.isNotEmpty) {
      // 追加到现有目标库条目之后，保持目标库原有封面顺序稳定
      final lastTargetIdx =
          nextAssets.lastIndexWhere((a) => a.libraryId == targetLib.id);
      if (lastTargetIdx >= 0) {
        nextAssets.insertAll(lastTargetIdx + 1, movedOrAdded);
      } else {
        nextAssets.insertAll(0, movedOrAdded);
      }
      insertedMoved = true;
    }
    assert(movedOrAdded.isEmpty || insertedMoved);

    final nextPacks = (!deleteSourceLibrary || assetIdRemap.isEmpty)
        ? state.packs
        : state.packs.map((pack) {
            if (!pack.assetIds.any(assetIdRemap.containsKey)) return pack;
            final deduped = <String>[];
            final seenIds = <String>{};
            for (final id in pack.assetIds) {
              final mapped = assetIdRemap[id] ?? id;
              if (seenIds.add(mapped)) {
                deduped.add(mapped);
              }
            }
            return pack.copyWith(assetIds: deduped, updatedAt: mergeTs);
          }).toList();

    state = state.copyWith(
      libraries: nextLibraries,
      assets: nextAssets,
      packs: nextPacks,
    );
    await _persist();

    if (deleteSourceLibrary) {
      final remainingLowerNames = nextLibraries
          .map((l) => l.name.trim().toLowerCase())
          .where((n) => n.isNotEmpty)
          .toSet();
      final sourceNameLower = sourceLib.name.trim().toLowerCase();
      final canTombstoneSourceName = sourceNameLower.isNotEmpty &&
          !remainingLowerNames.contains(sourceNameLower);

      final tombstones = <(String, String)>[
        ('assetLib', sourceLib.id),
        if (canTombstoneSourceName) ('assetLibName', sourceNameLower),
        for (final dup in discardedSourceDuplicates) ...[
          ('assetItem', dup.id),
          if (!ImageStore.isLinkedFileId(dup.imageId)) ...[
            ('assetContent', '${sourceLib.id}::${dup.imageId}'),
            if (canTombstoneSourceName)
              ('assetContentName', '$sourceNameLower::${dup.imageId}'),
          ] else if (dup.contentHash != null &&
              dup.contentHash!.trim().isNotEmpty) ...[
            ('assetContent', '${sourceLib.id}::${dup.contentHash!.trim()}'),
            if (canTombstoneSourceName)
              (
                'assetContentName',
                '$sourceNameLower::${dup.contentHash!.trim()}',
              ),
          ],
        ],
        for (final moved in movedUniqueSources)
          if (moved.syncId != null && moved.syncId!.trim().isNotEmpty)
            ('assetContent', '${sourceLib.id}::${moved.syncId!.trim()}'),
      ];
      await cloudSync.recordTombstonesBatch(tombstones, timestampMs: mergeTs);
    }

    var syncedToAlbumCount = 0;
    if (updatedTargetLib.syncToAlbum && toSyncToAlbum.isNotEmpty) {
      for (final imgId in toSyncToAlbum) {
        if (await _syncImageToAlbumIfEnabled(updatedTargetLib, imgId)) {
          syncedToAlbumCount++;
        }
      }
    }

    final totalTargetCount = state.assetsInLibrary(targetLib.id).length;
    return LibraryMergeSummary(
      sourceLibraryId: sourceLib.id,
      sourceLibraryName: sourceLib.name,
      targetLibraryId: targetLib.id,
      targetLibraryName: targetLib.name,
      addedCount: addedCount,
      duplicateCount: duplicateCount,
      mergedMetadataCount: mergedMetadataCount,
      totalTargetCount: totalTargetCount,
      syncedToAlbumCount: syncedToAlbumCount,
      sourceDeleted: deleteSourceLibrary,
    );
  }

  static String _pathKey(String path) {
    final norm = p.normalize(path);
    return Platform.isWindows ? norm.toLowerCase() : norm;
  }

  static String _sanitizeFileName(String raw) {
    final cleaned = raw
        .trim()
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'\.+$'), '')
        .trim();
    return cleaned.isEmpty ? 'aidraw_output' : cleaned;
  }

  /// 将生成图/图片字节直接写入桌面关联的本地文件夹（自动避让重名），返回写入后的绝对路径
  Future<String?> _writeBytesToLinkedFolder(
    String folderPath,
    Uint8List bytes, {
    required String baseName,
    required String mimeType,
  }) async {
    final dir = Directory(folderPath);
    if (!await dir.exists()) return null;
    final ext = ImageUtils.extensionFromMime(mimeType);
    final safeBase = _sanitizeFileName(baseName);
    var target = p.join(dir.path, '$safeBase.$ext');
    var idx = 1;
    while (await File(target).exists()) {
      target = p.join(dir.path, '${safeBase}_$idx.$ext');
      idx++;
    }
    await File(target).writeAsBytes(bytes, flush: true);
    return p.normalize(target);
  }

  /// 桌面端直接引用本地文件夹（零复制秒级导入）：
  /// - 不往应用数据目录拷贝原图，直接记录 `linkedFolderPath` 与 `local:<filePath>`；
  /// - 若该路径已关联过，则增量同步新增/删除文件并保留已有勾选参考图与备注。
  Future<AlbumImportSummary> linkLocalFolderAlbums(
    List<LocalFolderAlbum> albums, {
    ReferenceImageRole defaultRole = ReferenceImageRole.subject,
  }) async {
    if (albums.isEmpty) {
      return const AlbumImportSummary(
        librariesAffected: 0,
        addedCount: 0,
        skippedDuplicates: 0,
        libraryNames: [],
      );
    }

    final nextLibraries = [...state.libraries];
    final nextAssets = [...state.assets];
    final now = DateTime.now().millisecondsSinceEpoch;
    var added = 0;
    var skipped = 0;
    final affectedNames = <String>[];

    for (final album in albums) {
      final normDir = p.normalize(album.dirPath);
      final dirKey = _pathKey(normDir);

      var libIdx = nextLibraries.indexWhere(
        (l) => l.isLinkedFolder && _pathKey(l.linkedFolderPath!) == dirKey,
      );
      AssetLibrary lib;
      if (libIdx >= 0) {
        lib = nextLibraries[libIdx].copyWith(updatedAt: now);
        nextLibraries[libIdx] = lib;
      } else {
        lib = AssetLibrary(
          id: _uuid.v4(),
          name: album.name.trim().isEmpty ? '本地文件夹' : album.name.trim(),
          defaultRole: defaultRole,
          linkedFolderPath: normDir,
          createdAt: now,
          updatedAt: now,
        );
        nextLibraries.insert(0, lib);
      }

      // 已有条目按规范化文件路径索引，保留用户勾选与自定义元数据
      final existingKeys = <String>{};
      var hasPinnedRef = false;
      for (final a in nextAssets) {
        if (a.libraryId != lib.id) continue;
        if (a.selectedAsReference) hasPinnedRef = true;
        if (ImageStore.isLinkedFileId(a.imageId)) {
          existingKeys.add(_pathKey(ImageStore.linkedFilePath(a.imageId)));
        }
      }

      var libAdded = 0;
      for (final item in album.items) {
        final normFile = p.normalize(item.path);
        final fileKey = _pathKey(normFile);
        if (existingKeys.contains(fileKey)) {
          skipped++;
          continue;
        }
        existingKeys.add(fileKey);

        final ext = p.extension(normFile);
        final mime = ImageUtils.mimeFromExtension(ext);
        final baseName = item.displayName.trim().isNotEmpty
            ? item.displayName.replaceAll(RegExp(r'\.[^.]+$'), '')
            : p.basenameWithoutExtension(normFile);

        final pinAsRef = !hasPinnedRef;
        if (pinAsRef) hasPinnedRef = true;

        nextAssets.insert(
          0,
          ReferenceAssetItem(
            id: _uuid.v4(),
            libraryId: lib.id,
            name: baseName.isEmpty ? album.name : baseName,
            hasCustomName: false,
            imageId: ImageStore.makeLinkedFileId(normFile),
            mimeType: mime,
            role: lib.defaultRole,
            selectedAsReference: pinAsRef,
            createdAt: now,
            lastUsedAt: now,
          ),
        );
        added++;
        libAdded++;
      }

      if (libAdded > 0 || libIdx < 0) {
        affectedNames.add(lib.name);
      }
    }

    state = state.copyWith(
      libraries: nextLibraries,
      assets: nextAssets,
      loaded: true,
    );
    await _persist();
    return AlbumImportSummary(
      librariesAffected: affectedNames.length,
      addedCount: added,
      skippedDuplicates: skipped,
      libraryNames: affectedNames,
    );
  }

  /// 同步单个关联本地文件夹：增量添加该文件夹内新增的图片、移除磁盘上已删的图片，保留已有勾选与备注
  Future<({int added, int removed, bool missingFolder})> syncLinkedLibrary(
    String libraryId,
  ) async {
    final lib = state.libraryById(libraryId);
    if (lib == null || !lib.isLinkedFolder) {
      return (added: 0, removed: 0, missingFolder: false);
    }
    final dir = Directory(lib.linkedFolderPath!);
    if (!await dir.exists()) {
      return (added: 0, removed: 0, missingFolder: true);
    }

    final exts = const {'.png', '.jpg', '.jpeg', '.webp', '.gif', '.bmp'};
    final diskFiles = <String, String>{};
    await for (final entity in dir.list(recursive: false, followLinks: false)) {
      if (entity is! File) continue;
      if (!exts.contains(p.extension(entity.path).toLowerCase())) continue;
      final norm = p.normalize(entity.path);
      diskFiles[_pathKey(norm)] = norm;
    }

    final existingKeys = <String>{};
    final removedAssets = <ReferenceAssetItem>[];
    final removedAssetIds = <String>{};
    final keptAssets = <ReferenceAssetItem>[];
    var hasPinnedRef = false;

    for (final a in state.assets) {
      if (a.libraryId == lib.id && ImageStore.isLinkedFileId(a.imageId)) {
        final key = _pathKey(ImageStore.linkedFilePath(a.imageId));
        if (!diskFiles.containsKey(key)) {
          removedAssets.add(a);
          removedAssetIds.add(a.id);
          continue;
        }
        existingKeys.add(key);
        if (a.selectedAsReference) hasPinnedRef = true;
      } else if (a.libraryId == lib.id && a.selectedAsReference) {
        hasPinnedRef = true;
      }
      keptAssets.add(a);
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final newlyFound = <String>[
      for (final entry in diskFiles.entries)
        if (!existingKeys.contains(entry.key)) entry.value,
    ]..sort((a, b) => p.basename(a).toLowerCase().compareTo(p.basename(b).toLowerCase()));

    for (final filePath in newlyFound) {
      final pinAsRef = !hasPinnedRef;
      if (pinAsRef) hasPinnedRef = true;
      keptAssets.insert(
        0,
        ReferenceAssetItem(
          id: _uuid.v4(),
          libraryId: lib.id,
          name: p.basenameWithoutExtension(filePath),
          hasCustomName: false,
          imageId: ImageStore.makeLinkedFileId(filePath),
          mimeType: ImageUtils.mimeFromExtension(p.extension(filePath)),
          role: lib.defaultRole,
          selectedAsReference: pinAsRef,
          createdAt: now,
          lastUsedAt: now,
        ),
      );
    }

    if (newlyFound.isEmpty && removedAssetIds.isEmpty) {
      return (added: 0, removed: 0, missingFolder: false);
    }

    final nextPacks = removedAssetIds.isEmpty
        ? state.packs
        : state.packs
            .map(
              (pack) => pack.copyWith(
                assetIds: pack.assetIds
                    .where((id) => !removedAssetIds.contains(id))
                    .toList(),
              ),
            )
            .toList();

    state = state.copyWith(
      assets: keptAssets,
      packs: nextPacks,
    );
    await _persist();
    // 在电脑资源管理器中删掉直连文件夹里的图片时，也写入删除墓碑，防止下次双向同步又从手机“复活”回来
    if (removedAssets.isNotEmpty) {
      final tombstones = <(String, String)>[
        for (final a in removedAssets) ...[
          ('assetItem', a.id),
          if (a.contentHash != null && a.contentHash!.isNotEmpty)
            ('assetContent', '${a.libraryId}::${a.contentHash!}'),
        ],
      ];
      await ref.read(cloudSyncServiceProvider).recordTombstonesBatch(tombstones);
    }
    return (
      added: newlyFound.length,
      removed: removedAssetIds.length,
      missingFolder: false,
    );
  }

  /// 批量同步所有直连本地文件夹的资料库
  Future<({int syncedLibs, int added, int removed, int missingFolders})>
      syncAllLinkedLibraries() async {
    final linkedIds = state.libraries
        .where((l) => l.isLinkedFolder)
        .map((l) => l.id)
        .toList();
    var added = 0;
    var removed = 0;
    var missing = 0;
    for (final id in linkedIds) {
      final res = await syncLinkedLibrary(id);
      added += res.added;
      removed += res.removed;
      if (res.missingFolder) missing++;
    }
    return (
      syncedLibs: linkedIds.length,
      added: added,
      removed: removed,
      missingFolders: missing,
    );
  }

  /// 批量按相册名称自动分库导入（用于整册导入或系统分享多相册图片导入）
  Future<AlbumImportSummary> importGroupedByAlbum(
    List<SharedImageItem> items, {
    bool cleanupTempFiles = false,
    ReferenceImageRole defaultRole = ReferenceImageRole.subject,
    String fallbackAlbumName = '分享导入',
    bool syncToAlbum = false,
  }) async {
    if (items.isEmpty) {
      return const AlbumImportSummary(
        librariesAffected: 0,
        addedCount: 0,
        skippedDuplicates: 0,
        libraryNames: [],
      );
    }

    // 按 albumName 分组（保持原顺序）
    final grouped = <String, List<SharedImageItem>>{};
    for (final item in items) {
      final key = item.albumName.trim().isNotEmpty
          ? item.albumName.trim()
          : fallbackAlbumName;
      grouped.putIfAbsent(key, () => []).add(item);
    }

    final imageStore = ref.read(imageStoreProvider);
    var added = 0;
    var skipped = 0;
    final affectedNames = <String>[];
    final nextLibraries = [...state.libraries];
    final nextAssets = [...state.assets];
    final now = DateTime.now().millisecondsSinceEpoch;

    for (final entry in grouped.entries) {
      final albumName = entry.key;
      var libIdx = nextLibraries.indexWhere(
        (l) => l.name.trim().toLowerCase() == albumName.toLowerCase(),
      );
      AssetLibrary lib;
      if (libIdx >= 0) {
        lib = nextLibraries[libIdx];
        if (!lib.isFromAlbum) {
          lib = lib.copyWith(
            sourceAlbumName: albumName,
            syncToAlbum: syncToAlbum ? true : lib.syncToAlbum,
          );
          nextLibraries[libIdx] = lib;
        }
      } else {
        lib = AssetLibrary(
          id: _uuid.v4(),
          name: albumName,
          defaultRole: defaultRole,
          sourceAlbumName: albumName,
          syncToAlbum: syncToAlbum,
          createdAt: now,
          updatedAt: now,
        );
        nextLibraries.insert(0, lib);
      }

      final existingHashes = nextAssets
          .where((a) => a.libraryId == lib.id && a.contentHash != null)
          .map((a) => a.contentHash!)
          .toSet();
      var hasPinnedRef = nextAssets.any(
        (a) => a.libraryId == lib.id && a.selectedAsReference,
      );
      var libAdded = 0;

      for (var i = 0; i < entry.value.length; i++) {
        final item = entry.value[i];
        final file = File(item.path);
        if (!await file.exists()) continue;
        try {
          var bytes = await file.readAsBytes();
          if (bytes.isEmpty) continue;
          var mime = ImageUtils.detectMimeFromBytes(bytes);
          if (!ImageUtils.isStandardWebImageBytes(bytes)) {
            final normalized = await ImageTranscodeService.normalizeToStandardImage(
              bytes,
              hintMime: mime,
            );
            if (normalized != null) {
              bytes = normalized.bytes;
              mime = normalized.mimeType;
            }
          }
          final hash = ImageUtils.sha256Hex(bytes);
          if (existingHashes.contains(hash)) {
            skipped++;
            continue;
          }
          existingHashes.add(hash);
          final imageId = await imageStore.saveBytes(bytes, mimeType: mime);
          final baseName = item.displayName.trim().isNotEmpty
              ? item.displayName.replaceAll(RegExp(r'\.[^.]+$'), '')
              : '$albumName #${i + 1}';

          // 若该库还没有勾选任何参考资产，默认勾选首张方便直接引用
          final pinAsRef = !hasPinnedRef;
          if (pinAsRef) hasPinnedRef = true;

          nextAssets.insert(
            0,
            ReferenceAssetItem(
              id: _uuid.v4(),
              libraryId: lib.id,
              name: baseName,
              hasCustomName: false,
              imageId: imageId,
              mimeType: mime,
              role: lib.defaultRole,
              selectedAsReference: pinAsRef,
              contentHash: hash,
              createdAt: now,
              lastUsedAt: now,
            ),
          );
          added++;
          libAdded++;
        } catch (_) {
        } finally {
          if (cleanupTempFiles) {
            try {
              if (await file.exists()) await file.delete();
            } catch (_) {}
          }
        }
      }

      if (libAdded > 0) {
        affectedNames.add(lib.name);
      }
    }

    state = state.copyWith(
      libraries: nextLibraries,
      assets: nextAssets,
      loaded: true,
    );
    await _persist();
    return AlbumImportSummary(
      librariesAffected: affectedNames.length,
      addedCount: added,
      skippedDuplicates: skipped,
      libraryNames: affectedNames,
    );
  }

  /// 若资料库开启了「同步到手机相册」，在移动端将已落盘的图片写入对应手机相册（Pictures/<相册名>）
  Future<bool> _syncImageToAlbumIfEnabled(
    AssetLibrary lib,
    String imageId,
  ) async {
    if (!lib.syncToAlbum || GallerySaverService.isDesktop) return false;
    try {
      final path = await ref.read(imageStoreProvider).getFilePath(imageId);
      if (path == null || path.toLowerCase().endsWith('.svg')) return false;
      await GallerySaverService.saveImage(path, album: lib.effectiveAlbumName);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 从二进制图片存入指定资产库（若目标库为桌面直连文件夹，则直接写入该文件夹并直连引用）
  Future<ReferenceAssetItem> addAssetFromBytes({
    required Uint8List bytes,
    required String name,
    bool hasCustomName = false,
    String? libraryId,
    String? mimeType,
    ReferenceImageRole role = ReferenceImageRole.general,
    String? note,
    bool selectedAsReference = true,
  }) async {
    var effectiveBytes = bytes;
    var resolvedMime = mimeType ?? ImageUtils.detectMimeFromBytes(bytes);
    if (!ImageUtils.isStandardWebImageBytes(bytes)) {
      final normalized = await ImageTranscodeService.normalizeToStandardImage(
        bytes,
        hintMime: mimeType,
      );
      if (normalized != null) {
        effectiveBytes = normalized.bytes;
        resolvedMime = normalized.mimeType;
      }
    }
    final hash = ImageUtils.sha256Hex(effectiveBytes);
    final targetLib =
        (libraryId != null && libraryId.isNotEmpty) ? state.libraryById(libraryId) : null;
    String imageId;
    if (targetLib != null && targetLib.isLinkedFolder) {
      final writtenPath = await _writeBytesToLinkedFolder(
        targetLib.linkedFolderPath!,
        effectiveBytes,
        baseName: name.trim().isEmpty ? 'reference' : name.trim(),
        mimeType: resolvedMime,
      );
      if (writtenPath != null) {
        imageId = ImageStore.makeLinkedFileId(writtenPath);
      } else {
        imageId = await ref
            .read(imageStoreProvider)
            .saveBytes(effectiveBytes, mimeType: resolvedMime);
      }
    } else {
      imageId = await ref
          .read(imageStoreProvider)
          .saveBytes(effectiveBytes, mimeType: resolvedMime);
    }
    return addAssetFromStoredImageId(
      imageId: imageId,
      name: name,
      hasCustomName: hasCustomName,
      libraryId: libraryId,
      mimeType: resolvedMime,
      role: role,
      note: note,
      selectedAsReference: selectedAsReference,
      contentHash: hash,
    );
  }

  /// 从已有 ImageStore 图片 ID 存入指定资产库（若目标库为桌面直连文件夹则直写该目录；移动端若开启同步相册则同步保存）
  Future<ReferenceAssetItem> addAssetFromStoredImageId({
    required String imageId,
    required String name,
    bool hasCustomName = false,
    String? libraryId,
    String mimeType = 'image/png',
    ReferenceImageRole role = ReferenceImageRole.general,
    String? note,
    bool selectedAsReference = true,
    bool isGeneratedOutput = false,
    String? contentHash,
  }) async {
    var targetLibId = libraryId;
    if (targetLibId == null ||
        targetLibId.isEmpty ||
        state.libraryById(targetLibId) == null) {
      final def = await ensureLibraryByName('默认资产库', defaultRole: role);
      targetLibId = def.id;
    }

    var effectiveImageId = imageId;
    var effectiveMime = mimeType;
    var effectiveHash = contentHash;
    final targetLibBefore = state.libraryById(targetLibId);
    if (targetLibBefore != null &&
        targetLibBefore.isLinkedFolder &&
        !ImageStore.isLinkedFileId(imageId)) {
      try {
        final bytes = await ref.read(imageStoreProvider).readBytes(imageId);
        if (bytes != null && bytes.isNotEmpty) {
          effectiveMime = ImageUtils.detectMimeFromBytes(bytes);
          final writtenPath = await _writeBytesToLinkedFolder(
            targetLibBefore.linkedFolderPath!,
            bytes,
            baseName: name.trim().isEmpty ? 'aidraw_asset' : name.trim(),
            mimeType: effectiveMime,
          );
          if (writtenPath != null) {
            effectiveImageId = ImageStore.makeLinkedFileId(writtenPath);
            effectiveHash ??= imageId;
          }
        }
      } catch (_) {}
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final item = ReferenceAssetItem(
      id: _uuid.v4(),
      libraryId: targetLibId,
      name: name.trim().isEmpty ? '参考资产' : name.trim(),
      hasCustomName: hasCustomName,
      imageId: effectiveImageId,
      mimeType: effectiveMime,
      role: role,
      note: (note != null && note.trim().isNotEmpty) ? note.trim() : null,
      selectedAsReference: selectedAsReference,
      isGeneratedOutput: isGeneratedOutput,
      contentHash: effectiveHash,
      createdAt: now,
      lastUsedAt: now,
    );
    state = state.copyWith(assets: [item, ...state.assets], loaded: true);
    await _persist();
    final targetLib = state.libraryById(targetLibId);
    if (targetLib != null && targetLib.syncToAlbum) {
      await _syncImageToAlbumIfEnabled(targetLib, imageId);
    }
    return item;
  }

  /// 将生成图归入一个或多个目标资料库（默认不勾为参考图，避免污染参考集；若库开启同步到相册则自动同步至手机相册）
  Future<({int savedCount, int syncedToAlbumCount})> saveGeneratedOutputsToLibraries({
    required List<String> libraryIds,
    required List<String> outputImageIds,
    String? prompt,
  }) async {
    if (libraryIds.isEmpty || outputImageIds.isEmpty) {
      return (savedCount: 0, syncedToAlbumCount: 0);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final labelBase = (prompt ?? '').trim();
    final shortName = labelBase.isEmpty
        ? '生成成图'
        : (labelBase.length > 18 ? '${labelBase.substring(0, 18)}…' : labelBase);

    final nextAssets = [...state.assets];
    final imageStore = ref.read(imageStoreProvider);
    var savedCount = 0;
    var syncedCount = 0;
    final toSync = <(AssetLibrary, String)>[];

    for (final libId in libraryIds) {
      final lib = state.libraryById(libId);
      if (lib == null) continue;
      final existingKeys = <String>{};
      for (final a in nextAssets) {
        if (a.libraryId != libId) continue;
        existingKeys.add(a.imageId);
        if (a.contentHash != null && a.contentHash!.isNotEmpty) {
          existingKeys.add(a.contentHash!);
        }
      }
      for (var i = 0; i < outputImageIds.length; i++) {
        final imgId = outputImageIds[i];
        if (existingKeys.contains(imgId)) continue;
        existingKeys.add(imgId);

        var storedRefId = imgId;
        var mimeType = ImageUtils.mimeFromExtension(p.extension(imgId));
        if (lib.isLinkedFolder && !ImageStore.isLinkedFileId(imgId)) {
          try {
            final bytes = await imageStore.readBytes(imgId);
            if (bytes != null && bytes.isNotEmpty) {
              mimeType = ImageUtils.detectMimeFromBytes(bytes);
              final ts = DateTime.now();
              final stamp =
                  '${ts.year}${ts.month.toString().padLeft(2, '0')}${ts.day.toString().padLeft(2, '0')}_${ts.hour.toString().padLeft(2, '0')}${ts.minute.toString().padLeft(2, '0')}${ts.second.toString().padLeft(2, '0')}';
              final fileBase =
                  'aidraw_$stamp${outputImageIds.length > 1 ? '_${i + 1}' : ''}';
              final writtenPath = await _writeBytesToLinkedFolder(
                lib.linkedFolderPath!,
                bytes,
                baseName: fileBase,
                mimeType: mimeType,
              );
              if (writtenPath != null) {
                storedRefId = ImageStore.makeLinkedFileId(writtenPath);
                existingKeys.add(storedRefId);
              }
            }
          } catch (_) {
            // 若直连目录临时不可写，回退为应用内引用，确保不丢失生成图记录
          }
        }

        nextAssets.insert(
          0,
          ReferenceAssetItem(
            id: _uuid.v4(),
            libraryId: libId,
            name: outputImageIds.length > 1 ? '$shortName #${i + 1}' : shortName,
            hasCustomName: false,
            imageId: storedRefId,
            mimeType: mimeType,
            role: lib.defaultRole,
            selectedAsReference: false,
            isGeneratedOutput: true,
            contentHash: imgId,
            createdAt: now,
            lastUsedAt: now,
          ),
        );
        savedCount++;
        if (lib.syncToAlbum) {
          toSync.add((lib, imgId));
        }
      }
    }

    if (savedCount > 0) {
      state = state.copyWith(assets: nextAssets);
      await _persist();
      for (final pair in toSync) {
        if (await _syncImageToAlbumIfEnabled(pair.$1, pair.$2)) {
          syncedCount++;
        }
      }
    }
    return (savedCount: savedCount, syncedToAlbumCount: syncedCount);
  }

  /// 切换单张资产的「选为参考资产」状态（同步更新 updatedAt，确保跨端 LWW 合并时最新勾选生效）
  Future<void> toggleSelectedAsReference(String assetId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    state = state.copyWith(
      assets: state.assets
          .map((a) => a.id == assetId
              ? a.copyWith(
                  selectedAsReference: !a.selectedAsReference,
                  updatedAt: now,
                )
              : a)
          .toList(),
    );
    await _persist();
  }

  /// 批量设置指定资产是否为「参考资产」（用于多选模式，同步推进 updatedAt）
  Future<void> setAssetsReferenceSelection(
    Iterable<String> assetIds, {
    required bool selected,
  }) async {
    final idSet = assetIds.toSet();
    if (idSet.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    state = state.copyWith(
      assets: state.assets
          .map((a) => idSet.contains(a.id)
              ? a.copyWith(selectedAsReference: selected, updatedAt: now)
              : a)
          .toList(),
    );
    await _persist();
  }

  /// 批量勾选或清空某资产库内的参考资产选择
  Future<void> setLibraryReferenceSelection(
    String libraryId, {
    required bool selectAll,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    state = state.copyWith(
      assets: state.assets
          .map((a) => a.libraryId == libraryId
              ? a.copyWith(selectedAsReference: selectAll, updatedAt: now)
              : a)
          .toList(),
    );
    await _persist();
  }

  Future<void> updateAsset(ReferenceAssetItem updated) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final stamped = updated.copyWith(
      updatedAt: updated.updatedAt > now ? updated.updatedAt : now,
    );
    state = state.copyWith(
      assets: state.assets.map((a) => a.id == stamped.id ? stamped : a).toList(),
    );
    await _persist();
  }

  List<TrashedAssetItem> _prependToTrash(
    List<TrashedAssetItem> existing,
    Iterable<TrashedAssetItem> additions,
  ) {
    final addedList = additions.toList();
    if (addedList.isEmpty) return existing;
    final addedIds = addedList.map((t) => t.id).toSet();
    return [
      ...addedList,
      ...existing.where((t) => !addedIds.contains(t.id)),
    ];
  }

  List<(String, String)> _buildTombstonesForAssets(
    Iterable<ReferenceAssetItem> items, {
    String? fallbackLibNameLower,
  }) {
    final out = <(String, String)>[];
    for (final a in items) {
      out.add(('assetItem', a.id));
      final syncId = !ImageStore.isLinkedFileId(a.imageId)
          ? a.imageId
          : (a.contentHash != null && a.contentHash!.trim().isNotEmpty
              ? a.contentHash!.trim()
              : null);
      if (syncId != null && syncId.isNotEmpty) {
        out.add(('assetContent', '${a.libraryId}::$syncId'));
        final libNameLower =
            state.libraryById(a.libraryId)?.name.trim().toLowerCase() ??
                fallbackLibNameLower;
        if (libNameLower != null && libNameLower.isNotEmpty) {
          out.add(('assetContentName', '$libNameLower::$syncId'));
        }
      }
    }
    return out;
  }

  /// 安全清理不再被任何活跃资产、回收站、画廊任务或 Agent 对话引用的本机图片（绝不删 `local:` 电脑原文件）
  Future<int> _cleanupUnreferencedLocalImages(
    Iterable<String> candidateImageIds,
  ) async {
    final candidates = candidateImageIds
        .where((id) => id.isNotEmpty && !ImageStore.isLinkedFileId(id))
        .toSet();
    if (candidates.isEmpty) return 0;

    final stillUsed = <String>{
      ...state.referencedImageIds,
    };
    final db = ref.read(localDatabaseProvider);
    try {
      final tasks = await db.loadTasks();
      for (final t in tasks) {
        stillUsed.addAll(t.outputImageIds);
        stillUsed.addAll(t.transparentOriginalImages);
        stillUsed.addAll(t.streamPartialImageIds);
        stillUsed.addAll(t.inputImageIds);
        if (t.maskImageId != null) stillUsed.add(t.maskImageId!);
        if (t.markupImageId != null) stillUsed.add(t.markupImageId!);
        if (t.partialPreviewImageId != null) {
          stillUsed.add(t.partialPreviewImageId!);
        }
      }
    } catch (_) {}
    try {
      final convs = await db.loadAgentConversations();
      for (final c in convs) {
        for (final m in c.messages) {
          stillUsed.addAll(m.imageIds);
        }
        for (final branch in c.branches) {
          for (final m in branch) {
            stillUsed.addAll(m.imageIds);
          }
        }
      }
    } catch (_) {}

    final removable = candidates.where((id) => !stillUsed.contains(id)).toList();
    if (removable.isEmpty) return 0;
    await ref.read(imageStoreProvider).deleteIfUnreferenced(removable, stillUsed);
    return removable.length;
  }

  Future<void> deleteAsset(
    String assetId, {
    bool moveToTrash = true,
  }) async {
    await deleteAssetsBatch([assetId], moveToTrash: moveToTrash);
  }

  /// 批量删除资产（默认移入本机回收站方便误删找回；moveToTrash=false 时跳过回收站直接本机移除）
  Future<int> deleteAssetsBatch(
    Iterable<String> assetIds, {
    bool moveToTrash = true,
  }) async {
    final idSet = assetIds.where((id) => id.isNotEmpty).toSet();
    if (idSet.isEmpty) return 0;

    final removed = state.assets.where((a) => idSet.contains(a.id)).toList();
    if (removed.isEmpty) return 0;

    var deleteTs = DateTime.now().millisecondsSinceEpoch;
    for (final a in removed) {
      final ver = a.updatedAt > a.createdAt ? a.updatedAt : a.createdAt;
      if (ver >= deleteTs) deleteTs = ver + 1;
    }

    final tombstones = _buildTombstonesForAssets(removed);
    final nextAssets = state.assets.where((a) => !idSet.contains(a.id)).toList();
    final nextPacks = state.packs
        .map(
          (p) => p.assetIds.any(idSet.contains)
              ? p.copyWith(
                  assetIds:
                      p.assetIds.where((id) => !idSet.contains(id)).toList(),
                )
              : p,
        )
        .toList();
    final nextTrash = moveToTrash
        ? _prependToTrash(
            state.trash,
            removed.map((a) {
              final lib = state.libraryById(a.libraryId);
              return TrashedAssetItem(
                id: a.id,
                item: a,
                originalLibraryName: lib?.name ?? '默认资产库',
                originalLibraryRole: lib?.defaultRole ?? a.role,
                deletedAt: deleteTs,
              );
            }),
          )
        : state.trash;

    state = state.copyWith(
      assets: nextAssets,
      packs: nextPacks,
      trash: nextTrash,
    );
    await _persist();
    await ref
        .read(cloudSyncServiceProvider)
        .recordTombstonesBatch(tombstones, timestampMs: deleteTs);
    if (!moveToTrash) {
      await _cleanupUnreferencedLocalImages(removed.map((a) => a.imageId));
    }
    return removed.length;
  }

  /// 从回收站恢复指定资产（若原资料库已被删除，自动按原名重建资料库并刷新时间戳确保跨端同步正常复活）
  Future<int> restoreFromTrash(Iterable<String> trashIds) async {
    final idSet = trashIds.where((id) => id.isNotEmpty).toSet();
    if (idSet.isEmpty) return 0;
    final toRestore = state.trash.where((t) => idSet.contains(t.id)).toList();
    if (toRestore.isEmpty) return 0;

    var restoreTs = DateTime.now().millisecondsSinceEpoch;
    for (final t in toRestore) {
      if (t.deletedAt >= restoreTs) restoreTs = t.deletedAt + 1;
      final ver = t.item.updatedAt > t.item.createdAt
          ? t.item.updatedAt
          : t.item.createdAt;
      if (ver >= restoreTs) restoreTs = ver + 1;
    }

    final nextLibs = [...state.libraries];
    final libById = <String, AssetLibrary>{
      for (final l in nextLibs) l.id: l,
    };
    final libByLowerName = <String, AssetLibrary>{
      for (final l in nextLibs) l.name.trim().toLowerCase(): l,
    };

    final existingAssetIds = state.assets.map((a) => a.id).toSet();
    final restoredItems = <ReferenceAssetItem>[];

    for (final t in toRestore) {
      var targetLibId = t.item.libraryId;
      if (!libById.containsKey(targetLibId)) {
        final lowerName = t.originalLibraryName.trim().toLowerCase();
        final sameName = lowerName.isNotEmpty ? libByLowerName[lowerName] : null;
        if (sameName != null) {
          targetLibId = sameName.id;
        } else {
          final recreated = AssetLibrary(
            id: targetLibId.isNotEmpty ? targetLibId : _uuid.v4(),
            name: t.originalLibraryName.trim().isEmpty
                ? '已恢复资产库'
                : t.originalLibraryName.trim(),
            defaultRole: t.originalLibraryRole,
            createdAt: restoreTs,
            updatedAt: restoreTs,
          );
          targetLibId = recreated.id;
          nextLibs.insert(0, recreated);
          libById[recreated.id] = recreated;
          libByLowerName[recreated.name.trim().toLowerCase()] = recreated;
        }
      }

      if (!existingAssetIds.contains(t.item.id)) {
        existingAssetIds.add(t.item.id);
        restoredItems.add(
          t.item.copyWith(
            libraryId: targetLibId,
            updatedAt: restoreTs,
          ),
        );
      }
    }

    final nextTrash = state.trash.where((t) => !idSet.contains(t.id)).toList();
    state = state.copyWith(
      libraries: nextLibs,
      assets: [...restoredItems, ...state.assets],
      trash: nextTrash,
    );
    await _persist();
    return restoredItems.length;
  }

  /// 一键恢复回收站中的所有资产
  Future<int> restoreAllTrash() =>
      restoreFromTrash(state.trash.map((t) => t.id));

  /// 从回收站彻底删除选中资产（仅清理本机记录与不再被引用的本机原图，不触碰电脑直连原文件）
  Future<int> permanentlyDeleteFromTrash(Iterable<String> trashIds) async {
    final idSet = trashIds.where((id) => id.isNotEmpty).toSet();
    if (idSet.isEmpty) return 0;
    final removed = state.trash.where((t) => idSet.contains(t.id)).toList();
    if (removed.isEmpty) return 0;

    state = state.copyWith(
      trash: state.trash.where((t) => !idSet.contains(t.id)).toList(),
    );
    await _persist();
    await _cleanupUnreferencedLocalImages(removed.map((t) => t.item.imageId));
    return removed.length;
  }

  /// 清空回收站
  Future<int> emptyTrash() =>
      permanentlyDeleteFromTrash(state.trash.map((t) => t.id));

  /// 从云端彻底删除选中资产（同时移除本机活跃资产/回收站记录、删除云端未引用原图，并广播删除墓碑使所有同步设备下次同步时自动删除）
  Future<CloudAssetDeleteResult> deleteAssetsFromCloudAndLocal({
    Iterable<String> assetIds = const [],
    Iterable<String> trashIds = const [],
    void Function(CloudSyncProgress progress)? onProgress,
    CancelToken? cancelToken,
    SyncRemoteTransport? transportOverride,
  }) async {
    final activeIdSet = assetIds.where((id) => id.isNotEmpty).toSet();
    final trashIdSet = trashIds.where((id) => id.isNotEmpty).toSet();
    final allIdSet = {...activeIdSet, ...trashIdSet};
    if (allIdSet.isEmpty) return const CloudAssetDeleteResult();

    final targets = <({ReferenceAssetItem item, String? libraryName})>[];
    final seenTargetIds = <String>{};

    for (final a in state.assets) {
      if (allIdSet.contains(a.id) && seenTargetIds.add(a.id)) {
        targets.add((item: a, libraryName: state.libraryById(a.libraryId)?.name));
      }
    }
    for (final t in state.trash) {
      if ((trashIdSet.contains(t.id) || allIdSet.contains(t.item.id)) &&
          seenTargetIds.add(t.item.id)) {
        targets.add((item: t.item, libraryName: t.originalLibraryName));
      }
    }
    if (targets.isEmpty) return const CloudAssetDeleteResult();

    final syncService = ref.read(cloudSyncServiceProvider);
    final CloudAssetDeleteResult remoteResult;
    if (transportOverride != null) {
      remoteResult = await syncService.deleteAssetsFromTransport(
        transportOverride,
        targets: targets,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    } else {
      final cloudConfig = ref.read(settingsProvider).cloudSync;
      if (!cloudConfig.isConfigured) {
        throw Exception('请先在「设置 → 云同步」中完成云同步配置并启用后再从云端删除');
      }
      remoteResult = await syncService.deleteAssetsFromCloud(
        config: cloudConfig,
        targets: targets,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    }

    // 云端删除成功后同步清理本机活跃资产、套组引用、回收站及孤立原图（不进回收站）
    final nextAssets =
        state.assets.where((a) => !seenTargetIds.contains(a.id)).toList();
    final nextPacks = state.packs
        .map(
          (p) => p.assetIds.any(seenTargetIds.contains)
              ? p.copyWith(
                  assetIds: p.assetIds
                      .where((id) => !seenTargetIds.contains(id))
                      .toList(),
                )
              : p,
        )
        .toList();
    final nextTrash = state.trash
        .where((t) =>
            !trashIdSet.contains(t.id) && !seenTargetIds.contains(t.item.id))
        .toList();

    state = state.copyWith(
      assets: nextAssets,
      packs: nextPacks,
      trash: nextTrash,
    );
    await _persist();
    await _cleanupUnreferencedLocalImages(targets.map((t) => t.item.imageId));

    return CloudAssetDeleteResult(
      deletedLocalAssets: targets.length,
      deletedRemoteItems: remoteResult.deletedRemoteItems,
      deletedRemoteImages: remoteResult.deletedRemoteImages,
      recordedTombstones: remoteResult.recordedTombstones,
    );
  }

  /// 将单张资产转为 Composer 参考图草稿（携带来源资产库 ID，支持成图自动回存）
  Future<InputImageDraft?> toInputDraft(ReferenceAssetItem asset) async {
    final bytes = await ref.read(imageStoreProvider).readBytes(asset.imageId);
    if (bytes == null) return null;
    final lib = state.libraryById(asset.libraryId);
    final now = DateTime.now().millisecondsSinceEpoch;
    final updated = asset.copyWith(lastUsedAt: now);
    state = state.copyWith(
      assets: state.assets.map((a) => a.id == asset.id ? updated : a).toList(),
    );
    await _persist();
    return InputImageDraft(
      id: _uuid.v4(),
      bytes: bytes,
      mimeType: asset.mimeType,
      role: asset.role != ReferenceImageRole.general
          ? asset.role
          : (lib?.defaultRole ?? ReferenceImageRole.general),
      roleNote: (asset.note != null && asset.note!.isNotEmpty)
          ? asset.note
          : lib?.roleNote,
      sourceAssetId: asset.id,
      sourceLibraryId: lib?.id,
      sourceLibraryName: lib?.name,
      customLabel:
          asset.hasCustomName && asset.name.trim().isNotEmpty ? asset.name.trim() : null,
    );
  }

  /// 引用指定角色/风格资产库：仅附带该库中被勾选为「参考资产」的图片 + 可选附加提示词
  Future<int> mountLibraryToComposer(AssetLibrary library) async {
    final refs = state.selectedReferencesInLibrary(library.id);
    if (refs.isEmpty) return 0;
    final composer = ref.read(composerProvider.notifier);
    var mounted = 0;
    for (final asset in refs) {
      final draft = await toInputDraft(asset);
      if (draft == null) continue;
      composer.addInputImage(draft);
      mounted++;
    }
    final suffix = library.defaultPromptSuffix?.trim() ?? '';
    if (suffix.isNotEmpty) {
      final currentPrompt = ref.read(composerProvider).prompt;
      if (!currentPrompt.contains(suffix)) {
        final joined = currentPrompt.trim().isEmpty
            ? suffix
            : '${currentPrompt.trim()}, $suffix';
        composer.setPrompt(joined);
      }
    }
    composer.setExpanded(true);
    return mounted;
  }

  /// 将当前 Composer 参考图列表保存为跨库套组
  Future<ReferenceAssetPack> saveDraftsAsPack({
    required String packName,
    String description = '',
    String? defaultPromptSuffix,
    required List<InputImageDraft> drafts,
  }) async {
    final assetIds = <String>[];
    final targetLib = await ensureLibraryByName(
      packName.trim().isEmpty ? '参考套组' : packName.trim(),
      defaultRole: drafts.first.role,
    );
    for (var i = 0; i < drafts.length; i++) {
      final d = drafts[i];
      if (d.sourceAssetId != null && state.assetById(d.sourceAssetId!) != null) {
        assetIds.add(d.sourceAssetId!);
      } else {
        final created = await addAssetFromBytes(
          bytes: d.bytes,
          mimeType: d.mimeType,
          libraryId: targetLib.id,
          name: '$packName #${i + 1}',
          role: d.role,
          note: d.roleNote,
          selectedAsReference: true,
        );
        assetIds.add(created.id);
      }
    }
    final pack = ReferenceAssetPack(
      id: _uuid.v4(),
      name: packName.trim().isEmpty ? '未命名套组' : packName.trim(),
      description: description.trim(),
      assetIds: assetIds,
      defaultPromptSuffix: (defaultPromptSuffix != null &&
              defaultPromptSuffix.trim().isNotEmpty)
          ? defaultPromptSuffix.trim()
          : null,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    state = state.copyWith(packs: [pack, ...state.packs], loaded: true);
    await _persist();
    return pack;
  }

  Future<void> upsertPack(ReferenceAssetPack pack) async {
    final exists = state.packs.any((p) => p.id == pack.id);
    final nextPacks = exists
        ? state.packs.map((p) => p.id == pack.id ? pack : p).toList()
        : [pack, ...state.packs];
    state = state.copyWith(packs: nextPacks, loaded: true);
    await _persist();
  }

  Future<void> deletePack(String packId) async {
    state = state.copyWith(
      packs: state.packs.where((p) => p.id != packId).toList(),
    );
    await _persist();
    await ref.read(cloudSyncServiceProvider).recordTombstone('assetPack', packId);
  }

  /// 将整套套组挂载到 Composer，返回挂载成功的图片数
  Future<int> mountPackToComposer(ReferenceAssetPack pack) async {
    final composer = ref.read(composerProvider.notifier);
    var mountedCount = 0;
    for (final aid in pack.assetIds) {
      final asset = state.assetById(aid);
      if (asset == null) continue;
      final draft = await toInputDraft(asset);
      if (draft == null) continue;
      composer.addInputImage(draft);
      mountedCount++;
    }
    final suffix = pack.defaultPromptSuffix?.trim() ?? '';
    if (suffix.isNotEmpty) {
      final currentPrompt = ref.read(composerProvider).prompt;
      if (!currentPrompt.contains(suffix)) {
        final joined = currentPrompt.trim().isEmpty
            ? suffix
            : '${currentPrompt.trim()}, $suffix';
        composer.setPrompt(joined);
      }
    }
    composer.setExpanded(true);
    return mountedCount;
  }
}

final referenceAssetsProvider =
    NotifierProvider<ReferenceAssetsNotifier, ReferenceAssetsState>(
  ReferenceAssetsNotifier.new,
);
