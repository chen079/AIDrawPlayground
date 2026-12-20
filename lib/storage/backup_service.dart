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

  /// 导出完整 ZIP 备份（含配置、任务、收藏夹、Agent 会话和本地图片）
  Future<File> exportFullBackupZip({bool includeApiKeys = false}) async {
    final settings = await db.loadSettings();
    final tasks = await db.loadTasks();
    final collections = await db.loadFavoriteCollections();
    final conversations = await db.loadAgentConversations();

    final exportedSettings = includeApiKeys
        ? settings
        : settings.copyWith(
            profiles: settings.profiles
                .map((p) => p.copyWith(apiKey: ''))
                .toList(),
          );

    final manifest = {
      'schema': 'ai_draw_playground_backup_v1',
      'exportedAt': DateTime.now().toIso8601String(),
      'settings': exportedSettings.toJson(),
      'tasks': tasks.map((t) => t.toJson()).toList(),
      'favoriteCollections': collections.map((c) => c.toJson()).toList(),
      'agentConversations': conversations.map((c) => c.toJson()).toList(),
    };

    final archive = Archive();
    final manifestBytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest));
    archive.addFile(ArchiveFile('manifest.json', manifestBytes.length, manifestBytes));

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

  /// 导入 ZIP 或 JSON 备份文件
  Future<BackupImportSummary> importBackupFile(File file) async {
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
        } else if (entry.name.startsWith('images/')) {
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
    if (manifest['settings'] is Map) {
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
    if (manifest['tasks'] is List) {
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

    if (manifest['favoriteCollections'] is List) {
      for (final raw in manifest['favoriteCollections'] as List) {
        if (raw is Map) {
          final col = FavoriteCollection.fromJson(Map<String, dynamic>.from(raw));
          if (col.id.isNotEmpty) {
            await db.putFavoriteCollection(col);
          }
        }
      }
    }

    if (manifest['agentConversations'] is List) {
      for (final raw in manifest['agentConversations'] as List) {
        if (raw is Map) {
          final conv = AgentConversation.fromJson(Map<String, dynamic>.from(raw));
          if (conv.id.isNotEmpty) {
            await db.putAgentConversation(conv);
          }
        }
      }
    }

    return BackupImportSummary(
      importedTasks: importedTasks,
      importedProfiles: importedProfiles,
      importedImages: importedImages,
    );
  }
}
