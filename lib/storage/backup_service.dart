import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/agent_models.dart';
import '../models/app_settings.dart';
import '../models/reference_asset.dart';
import '../models/task_models.dart';
import 'image_store.dart';
import 'local_database.dart';

class BackupImportSummary {
  final int importedTasks;
  final int importedProfiles;
  final int importedImages;

  const BackupImportSummary({
    required this.importedTasks,
    required this.importedProfiles,
    required this.importedImages,
  });
}

class BackupService {
  static const int _maxZipEntries = 50000;
  static const int _maxZipSingleEntryBytes = 100 * 1024 * 1024; // 100 MB
  static const int _maxZipTotalBytes = 2 * 1024 * 1024 * 1024; // 2 GB

  final LocalDatabase db;
  final ImageStore imageStore;
  final Directory? tempDirOverride;

  BackupService({
    required this.db,
    required this.imageStore,
    this.tempDirOverride,
  });

  Future<Directory> _resolveTempDir() async =>
      tempDirOverride ?? await getTemporaryDirectory();

  /// 清理临时目录中超过 1 小时的历史导出 ZIP（防止残留占空间）
  Future<void> cleanupOldTempBackups({
    Duration maxAge = const Duration(hours: 1),
  }) async {
    try {
      final tempDir = await _resolveTempDir();
      if (!await tempDir.exists()) return;
      final cutoff = DateTime.now().subtract(maxAge);
      await for (final entity in tempDir.list()) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (!name.startsWith('ai_draw_backup_') &&
            !name.startsWith('ai_draw_selected_')) {
          continue;
        }
        try {
          final stat = await entity.stat();
          if (stat.modified.isBefore(cutoff)) {
            await entity.delete();
          }
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 导出 ZIP 备份（支持选择是否包含配置、任务与图片、API Key；默认彻底脱敏所有密钥与凭据）
  Future<File> exportFullBackupZip({
    bool includeApiKeys = false,
    bool includeConfig = true,
    bool includeTasks = true,
  }) async {
    if (!includeConfig && !includeTasks) {
      throw const FormatException('请至少选择一项要导出的数据');
    }
    await cleanupOldTempBackups();
    final manifest = <String, dynamic>{
      'schema': 'ai_draw_playground_backup_v1',
      'exportedAt': DateTime.now().toIso8601String(),
    };

    if (includeConfig) {
      final settings = await db.loadSettings();
      final exportedSettings = includeApiKeys
          ? settings
          : settings.copyWith(
              profiles: settings.profiles
                  .map((p) => p.copyWith(apiKey: ''))
                  .toList(),
              imageHost: settings.imageHost.copyWith(token: ''),
              cloudSync: settings.cloudSync.copyWith(
                s3AccessKeyId: '',
                s3SecretAccessKey: '',
                webdavUsername: '',
                webdavPassword: '',
              ),
            );
      manifest['settings'] = exportedSettings.toJson();
    }

    if (includeTasks) {
      final tasks = await db.loadTasks();
      final collections = await db.loadFavoriteCollections();
      final conversations = await db.loadAgentConversations();
      manifest['tasks'] = tasks.map((t) => t.toJson()).toList();
      manifest['favoriteCollections'] = collections.map((c) => c.toJson()).toList();
      manifest['agentConversations'] = conversations.map((c) => c.toJson()).toList();
      final rawLibs = await db.getKv('reference_asset_libraries_v1');
      if (rawLibs != null && rawLibs.isNotEmpty) {
        manifest['referenceAssetLibraries'] = jsonDecode(rawLibs);
      }
      final rawAssets = await db.getKv('reference_assets_v1');
      if (rawAssets != null && rawAssets.isNotEmpty) {
        manifest['referenceAssets'] = jsonDecode(rawAssets);
      }
      final rawPacks = await db.getKv('reference_asset_packs_v1');
      if (rawPacks != null && rawPacks.isNotEmpty) {
        manifest['referenceAssetPacks'] = jsonDecode(rawPacks);
      }
    }

    final archive = Archive();
    final manifestBytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest));
    archive.addFile(ArchiveFile('manifest.json', manifestBytes.length, manifestBytes));

    if (includeTasks) {
      final dir = await imageStore.imagesDir;
      if (await dir.exists()) {
        await for (final entity in dir.list()) {
          if (entity is File) {
            final bytes = await entity.readAsBytes();
            final name = 'images/${p.basename(entity.path)}';
            archive.addFile(ArchiveFile(name, bytes.length, bytes));
          }
        }
      }
    }

    final zipBytes = ZipEncoder().encode(archive);
    final tempDir = await _resolveTempDir();
    final ts = DateTime.now().millisecondsSinceEpoch;
    final outFile = File(p.join(tempDir.path, 'ai_draw_backup_$ts.zip'));
    await outFile.writeAsBytes(zipBytes, flush: true);
    return outFile;
  }

  /// 将画廊中多选的任务成图打包导出为 ZIP 文件
  Future<File> exportSelectedTasksImagesZip(List<TaskRecord> tasks) async {
    final archive = Archive();
    var count = 0;
    for (var i = 0; i < tasks.length; i++) {
      final task = tasks[i];
      for (var j = 0; j < task.outputImageIds.length; j++) {
        final imgId = task.outputImageIds[j];
        final bytes = await imageStore.readBytes(imgId);
        if (bytes == null) continue;
        final ext = p.extension(imgId).isEmpty ? '.png' : p.extension(imgId);
        final name = 'task_${i + 1}_img_${j + 1}$ext';
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
        count++;
      }
    }
    if (count == 0) {
      throw const FormatException('所选任务中没有可导出的生成图片');
    }
    final zipBytes = ZipEncoder().encode(archive);
    final tempDir = await _resolveTempDir();
    final ts = DateTime.now().millisecondsSinceEpoch;
    final outFile = File(p.join(tempDir.path, 'ai_draw_selected_$ts.zip'));
    await outFile.writeAsBytes(zipBytes, flush: true);
    return outFile;
  }

  /// 导入 ZIP 或 JSON 备份文件（支持选择是否导入配置或任务与图片）
  Future<BackupImportSummary> importBackupFile(
    File file, {
    bool importConfig = true,
    bool importTasks = true,
  }) async {
    if (!importConfig && !importTasks) {
      throw const FormatException('请至少选择一项要导入的数据');
    }
    final bytes = await file.readAsBytes();
    Map<String, dynamic> manifest;
    var importedImages = 0;

    if (file.path.toLowerCase().endsWith('.zip') ||
        (bytes.length >= 2 && bytes[0] == 0x50 && bytes[1] == 0x4B)) {
      final archive = ZipDecoder().decodeBytes(bytes);
      if (archive.files.length > _maxZipEntries) {
        throw const FormatException('备份压缩包文件数量超出安全上限');
      }
      ArchiveFile? manifestFile;
      final imageEntries = <(String filename, ArchiveFile entry)>[];
      var totalUncompressed = 0;

      // 1. 先校验压缩包边界与 manifest.json，校验通过后再落盘图片（防止 Zip Bomb 与半写入污染）
      for (final entry in archive.files) {
        if (!entry.isFile) continue;
        final declaredSize = entry.size;
        if (declaredSize > _maxZipSingleEntryBytes) {
          throw FormatException('备份中单个文件过大：${entry.name}');
        }
        totalUncompressed += declaredSize;
        if (totalUncompressed > _maxZipTotalBytes) {
          throw const FormatException('备份解压后总大小超出安全上限');
        }
        if (entry.name == 'manifest.json') {
          manifestFile = entry;
        } else if (importTasks && entry.name.startsWith('images/')) {
          final filename = p.basename(entry.name);
          if (ImageStore.isSafeStoreImageId(filename)) {
            imageEntries.add((filename, entry));
          }
        }
      }
      if (manifestFile == null) {
        throw const FormatException('备份 ZIP 中缺少 manifest.json');
      }
      manifest = Map<String, dynamic>.from(
        jsonDecode(utf8.decode(manifestFile.content as List<int>)) as Map,
      );

      for (final (filename, entry) in imageEntries) {
        final rawBytes = Uint8List.fromList(entry.content as List<int>);
        if (rawBytes.isEmpty || rawBytes.length > _maxZipSingleEntryBytes) {
          continue;
        }
        final existing = await imageStore.getFilePath(filename);
        if (existing == null) {
          try {
            await imageStore.saveRawWithId(filename, rawBytes);
            importedImages++;
          } catch (_) {
            // 跳过损坏或哈希不匹配的图片条目
          }
        }
      }
    } else {
      manifest = Map<String, dynamic>.from(jsonDecode(utf8.decode(bytes)) as Map);
    }

    var importedProfiles = 0;
    if (importConfig && manifest['settings'] is Map) {
      final importedSettings = AppSettings.fromJson(
        Map<String, dynamic>.from(manifest['settings'] as Map),
      );
      final current = await db.loadSettings();
      final mergedProfiles = [...current.profiles];
      for (final profile in importedSettings.profiles) {
        if (!mergedProfiles.any((e) => e.id == profile.id)) {
          mergedProfiles.add(profile);
          importedProfiles++;
        }
      }
      final mergedCustom = [...current.customProviders];
      for (final cp in importedSettings.customProviders) {
        if (!mergedCustom.any((e) => e.id == cp.id)) {
          mergedCustom.add(cp);
        }
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      final nextSettings = current.copyWith(
        profiles: mergedProfiles,
        customProviders: mergedCustom,
        settingsUpdatedAt:
            (importedProfiles > 0 || mergedCustom.length != current.customProviders.length)
                ? (now > current.settingsUpdatedAt ? now : current.settingsUpdatedAt + 1)
                : current.settingsUpdatedAt,
      );
      await db.saveSettings(nextSettings);
    }

    var importedTasks = 0;
    if (importTasks && manifest['tasks'] is List) {
      for (final raw in manifest['tasks'] as List) {
        if (raw is Map) {
          final parsed = TaskRecord.fromJson(Map<String, dynamic>.from(raw));
          if (parsed.id.isNotEmpty) {
            await db.putTask(_sanitizeTaskRecord(parsed));
            importedTasks++;
          }
        }
      }
    }

    if (importTasks && manifest['favoriteCollections'] is List) {
      for (final raw in manifest['favoriteCollections'] as List) {
        if (raw is Map) {
          final col = FavoriteCollection.fromJson(Map<String, dynamic>.from(raw));
          if (col.id.isNotEmpty) {
            await db.putFavoriteCollection(col);
          }
        }
      }
    }

    if (importTasks && manifest['agentConversations'] is List) {
      for (final raw in manifest['agentConversations'] as List) {
        if (raw is Map) {
          final conv = AgentConversation.fromJson(Map<String, dynamic>.from(raw));
          if (conv.id.isNotEmpty) {
            await db.putAgentConversation(_sanitizeConversation(conv));
          }
        }
      }
    }

    if (importTasks && manifest['referenceAssetLibraries'] is List) {
      final sanitizedLibs = (manifest['referenceAssetLibraries'] as List)
          .whereType<Map>()
          .map((e) => AssetLibrary.fromJson(Map<String, dynamic>.from(e)))
          .where((l) => l.id.isNotEmpty)
          .map(
            (l) => l.copyWith(
              clearLinkedFolderPath: true,
              clearSourceAlbumName: true,
              syncToAlbum: false,
              updatedAt: l.updatedAt,
            ),
          )
          .map((l) => l.toJson())
          .toList();
      await db.putKv('reference_asset_libraries_v1', jsonEncode(sanitizedLibs));
    }
    if (importTasks && manifest['referenceAssets'] is List) {
      final sanitizedAssets = (manifest['referenceAssets'] as List)
          .whereType<Map>()
          .map((e) => ReferenceAssetItem.fromJson(Map<String, dynamic>.from(e)))
          .where((a) => a.id.isNotEmpty && ImageStore.isSafeStoreImageId(a.imageId))
          .map((a) => a.toJson())
          .toList();
      await db.putKv('reference_assets_v1', jsonEncode(sanitizedAssets));
    }
    if (importTasks && manifest['referenceAssetPacks'] is List) {
      await db.putKv(
        'reference_asset_packs_v1',
        jsonEncode(manifest['referenceAssetPacks']),
      );
    }

    return BackupImportSummary(
      importedTasks: importedTasks,
      importedProfiles: importedProfiles,
      importedImages: importedImages,
    );
  }

  static List<String> _safeIdList(List<String> ids) =>
      ids.where(ImageStore.isSafeStoreImageId).toList();

  static String? _safeNullableId(String? id) =>
      (id != null && ImageStore.isSafeStoreImageId(id)) ? id : null;

  static TaskRecord _sanitizeTaskRecord(TaskRecord t) {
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
      elapsedMs: t.elapsedMs,
      apiProfileId: t.apiProfileId,
      apiProfileName: t.apiProfileName,
      apiProvider: t.apiProvider,
      apiModel: t.apiModel,
      apiMode: t.apiMode,
      inputImageIds: _safeIdList(t.inputImageIds),
      inputImageRoles: t.inputImageRoles,
      inputImageRoleNotes: t.inputImageRoleNotes,
      referencedLibraryIds: t.referencedLibraryIds,
      autoSaveLibraryIds: t.autoSaveLibraryIds,
      maskImageId: _safeNullableId(t.maskImageId),
      markupImageId: _safeNullableId(t.markupImageId),
      inpaintCropRect: t.inpaintCropRect,
      outputImageIds: _safeIdList(t.outputImageIds),
      transparentOriginalImages: _safeIdList(t.transparentOriginalImages),
      streamPartialImageIds: _safeIdList(t.streamPartialImageIds),
      rawImageUrls: t.rawImageUrls,
      remoteOutputs: t.remoteOutputs,
      imageDimensions: safeDims,
      partialPreviewImageId: _safeNullableId(t.partialPreviewImageId),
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

  static AgentConversation _sanitizeConversation(AgentConversation conv) {
    AgentMessage cleanMsg(AgentMessage m) =>
        m.copyWith(imageIds: _safeIdList(m.imageIds));
    return conv.copyWith(
      messages: conv.messages.map(cleanMsg).toList(),
      branches: conv.branches.map((b) => b.map(cleanMsg).toList()).toList(),
    );
  }
}
