import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/agent_models.dart';
import '../models/app_settings.dart';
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
  final LocalDatabase db;
  final ImageStore imageStore;

  BackupService({required this.db, required this.imageStore});

  /// 导出 ZIP 备份（支持选择是否包含配置、任务与图片、API Key）
  Future<File> exportFullBackupZip({
    bool includeApiKeys = false,
    bool includeConfig = true,
    bool includeTasks = true,
  }) async {
    if (!includeConfig && !includeTasks) {
      throw const FormatException('请至少选择一项要导出的数据');
    }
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
    final tempDir = await getTemporaryDirectory();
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
    final tempDir = await getTemporaryDirectory();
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
      ArchiveFile? manifestFile;
      final dir = await imageStore.imagesDir;
      for (final entry in archive.files) {
        if (!entry.isFile) continue;
        if (entry.name == 'manifest.json') {
          manifestFile = entry;
        } else if (importTasks && entry.name.startsWith('images/')) {
          final filename = p.basename(entry.name);
          final out = File(p.join(dir.path, filename));
          if (!await out.exists()) {
            await out.writeAsBytes(entry.content as List<int>, flush: true);
            importedImages++;
          }
        }
      }
      if (manifestFile == null) {
        throw const FormatException('备份 ZIP 中缺少 manifest.json');
      }
      manifest = Map<String, dynamic>.from(
        jsonDecode(utf8.decode(manifestFile.content as List<int>)) as Map,
      );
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
      await db.saveSettings(
        current.copyWith(profiles: mergedProfiles, customProviders: mergedCustom),
      );
    }

    var importedTasks = 0;
    if (importTasks && manifest['tasks'] is List) {
      for (final raw in manifest['tasks'] as List) {
        if (raw is Map) {
          final task = TaskRecord.fromJson(Map<String, dynamic>.from(raw));
          if (task.id.isNotEmpty) {
            await db.putTask(task);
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
            await db.putAgentConversation(conv);
          }
        }
      }
    }

    if (importTasks && manifest['referenceAssetLibraries'] is List) {
      await db.putKv(
        'reference_asset_libraries_v1',
        jsonEncode(manifest['referenceAssetLibraries']),
      );
    }
    if (importTasks && manifest['referenceAssets'] is List) {
      await db.putKv('reference_assets_v1', jsonEncode(manifest['referenceAssets']));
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
}
