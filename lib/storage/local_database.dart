import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/agent_models.dart';
import '../models/app_settings.dart';
import '../models/task_models.dart';

class LocalDatabase {
  static const int _dbVersion = 1;
  static const String _dbName = 'ai_draw_playground.db';
  static const String _settingsKey = 'app_settings_v1';
  static const String _hostedUrlPrefix = 'img_host_url:';

  Database? _db;
  Future<Database>? _opening;
  final String? customPath;

  LocalDatabase({this.customPath});

  Future<Database> get database async {
    if (_db != null) return _db!;
    _opening ??= _open().then((db) {
      _db = db;
      return db;
    }).catchError((Object e, StackTrace st) {
      _opening = null;
      Error.throwWithStackTrace(e, st);
    });
    return _opening!;
  }

  Future<Database> _open() async {
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }

    final dbPath = customPath ??
        p.join((await getApplicationDocumentsDirectory()).path, _dbName);

    return openDatabase(
      dbPath,
      version: _dbVersion,
      onConfigure: (db) async {
        try {
          await db.rawQuery('PRAGMA busy_timeout = 5000');
        } catch (_) {}
        try {
          await db.rawQuery('PRAGMA journal_mode = WAL');
        } catch (_) {}
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE kv_store (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE tasks (
            id TEXT PRIMARY KEY,
            created_at INTEGER NOT NULL,
            status TEXT NOT NULL,
            favorite INTEGER NOT NULL DEFAULT 0,
            payload TEXT NOT NULL
          )
        ''');
        await db.execute(
          'CREATE INDEX idx_tasks_created_at ON tasks(created_at DESC)',
        );
        await db.execute('''
          CREATE TABLE favorite_collections (
            id TEXT PRIMARY KEY,
            created_at INTEGER NOT NULL,
            payload TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE agent_conversations (
            id TEXT PRIMARY KEY,
            updated_at INTEGER NOT NULL,
            payload TEXT NOT NULL
          )
        ''');
      },
    );
  }

  Future<int> getDatabaseSizeBytes() async {
    final db = await database;
    final file = File(db.path);
    if (await file.exists()) {
      return file.length();
    }
    return 0;
  }

  Future<void> clearTasksAndConversations() async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('tasks');
      await txn.delete('favorite_collections');
      await txn.delete('agent_conversations');
    });
  }

  Future<void> resetSettingsToDefaults() async {
    await saveSettings(AppSettings.defaults());
  }

  Future<void> close() async {
    final pending = _opening;
    _opening = null;
    if (_db == null && pending != null) {
      try {
        _db = await pending;
      } catch (_) {}
    }
    await _db?.close();
    _db = null;
  }

  // ===== Settings =====

  Future<AppSettings> loadSettings() async {
    final db = await database;
    final rows = await db.query(
      'kv_store',
      where: 'key = ?',
      whereArgs: [_settingsKey],
      limit: 1,
    );
    if (rows.isEmpty) return AppSettings.defaults();
    try {
      final raw = jsonDecode(rows.first['value'] as String);
      if (raw is Map<String, dynamic>) {
        return AppSettings.fromJson(raw);
      }
    } catch (_) {}
    return AppSettings.defaults();
  }

  Future<void> saveSettings(AppSettings settings) async {
    final db = await database;
    await db.insert(
      'kv_store',
      {'key': _settingsKey, 'value': jsonEncode(settings.toJson())},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // ===== Tasks =====

  Future<List<TaskRecord>> loadTasks() async {
    final db = await database;
    final rows = await db.query('tasks', orderBy: 'created_at DESC');
    final result = <TaskRecord>[];
    for (final row in rows) {
      try {
        final map = jsonDecode(row['payload'] as String);
        if (map is Map<String, dynamic>) {
          result.add(TaskRecord.fromJson(map));
        }
      } catch (_) {}
    }
    return result;
  }

  Future<void> putTask(TaskRecord task) async {
    final db = await database;
    await db.insert(
      'tasks',
      {
        'id': task.id,
        'created_at': task.createdAt,
        'status': task.status.name,
        'favorite': task.favorite ? 1 : 0,
        'payload': jsonEncode(task.toJson()),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteTask(String id) async {
    final db = await database;
    await db.delete('tasks', where: 'id = ?', whereArgs: [id]);
  }

  // ===== Favorite Collections =====

  Future<List<FavoriteCollection>> loadFavoriteCollections() async {
    final db = await database;
    final rows = await db.query('favorite_collections', orderBy: 'created_at ASC');
    return rows
        .map((r) => FavoriteCollection.fromJson(
              Map<String, dynamic>.from(jsonDecode(r['payload'] as String) as Map),
            ))
        .toList();
  }

  Future<void> putFavoriteCollection(FavoriteCollection col) async {
    final db = await database;
    await db.insert(
      'favorite_collections',
      {
        'id': col.id,
        'created_at': col.createdAt,
        'payload': jsonEncode(col.toJson()),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteFavoriteCollection(String id) async {
    final db = await database;
    await db.delete('favorite_collections', where: 'id = ?', whereArgs: [id]);
  }

  // ===== Agent Conversations =====

  Future<List<AgentConversation>> loadAgentConversations() async {
    final db = await database;
    final rows = await db.query('agent_conversations', orderBy: 'updated_at DESC');
    final result = <AgentConversation>[];
    for (final row in rows) {
      try {
        final map = jsonDecode(row['payload'] as String);
        if (map is Map<String, dynamic>) {
          result.add(AgentConversation.fromJson(map));
        }
      } catch (_) {}
    }
    return result;
  }

  Future<void> putAgentConversation(AgentConversation conv) async {
    final db = await database;
    await db.insert(
      'agent_conversations',
      {
        'id': conv.id,
        'updated_at': conv.updatedAt,
        'payload': jsonEncode(conv.toJson()),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteAgentConversation(String id) async {
    final db = await database;
    await db.delete('agent_conversations', where: 'id = ?', whereArgs: [id]);
  }

  // ===== Hosted Image URL Cache (SHA-256 -> Direct URL) =====

  Future<String?> getHostedImageUrl(String cacheKey) async {
    final db = await database;
    final rows = await db.query(
      'kv_store',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['$_hostedUrlPrefix$cacheKey'],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final val = rows.first['value'] as String?;
    return (val != null && val.trim().isNotEmpty) ? val.trim() : null;
  }

  Future<void> putHostedImageUrl(String cacheKey, String url) async {
    final db = await database;
    await db.insert(
      'kv_store',
      {'key': '$_hostedUrlPrefix$cacheKey', 'value': url},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// 批量写入图床/R2 直链持久化缓存（单事务提交，供云同步完成后一次性登记全部已同步图片直链）
  Future<void> putHostedImageUrlsBatch(Map<String, String> entries) async {
    if (entries.isEmpty) return;
    final db = await database;
    final batch = db.batch();
    entries.forEach((cacheKey, url) {
      if (cacheKey.isEmpty || url.trim().isEmpty) return;
      batch.insert(
        'kv_store',
        {'key': '$_hostedUrlPrefix$cacheKey', 'value': url.trim()},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
    await batch.commit(noResult: true);
  }

  Future<int> countHostedImageUrls() async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM kv_store WHERE key LIKE ?',
      ['$_hostedUrlPrefix%'],
    );
    return (rows.first['cnt'] as num?)?.toInt() ?? 0;
  }

  Future<int> clearHostedImageUrls() async {
    final db = await database;
    return db.delete(
      'kv_store',
      where: 'key LIKE ?',
      whereArgs: ['$_hostedUrlPrefix%'],
    );
  }

  // ===== 通用 KV 存储（用于输入草稿持久化、云同步删除墓碑等） =====

  Future<String?> getKv(String key) async {
    final db = await database;
    final rows = await db.query(
      'kv_store',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['value'] as String?;
  }

  Future<void> putKv(String key, String value) async {
    final db = await database;
    await db.insert(
      'kv_store',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteKv(String key) async {
    final db = await database;
    await db.delete('kv_store', where: 'key = ?', whereArgs: [key]);
  }
}
