import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domain/tag_autocomplete_engine.dart';
import '../storage/local_database.dart';

/// 提示词补全词库加载与频率持久化服务（支持内置 Danbooru 14万词库 + 自定义 CSV/翻译 CSV 导入）
class TagAutocompleteService {
  static const String usageKvKey = 'tag_autocomplete_usage_v1';
  static const String _usageKvKey = usageKvKey;
  static const String _customTagsFileName = 'custom_tags.csv';
  static const String _customTransFileName = 'custom_translations.csv';

  final LocalDatabase db;
  TagAutocompleteEngine? _engine;
  Future<TagAutocompleteEngine>? _loadingFuture;
  Map<String, int> _usageCounts = {};
  bool _hasCustomTags = false;
  bool _hasCustomTranslations = false;

  TagAutocompleteService({required this.db});

  TagAutocompleteEngine? get engine => _engine;
  bool get isLoaded => _engine != null;
  bool get hasCustomTags => _hasCustomTags;
  bool get hasCustomTranslations => _hasCustomTranslations;
  int get loadedTagCount => _engine?.totalTagCount ?? 0;
  int get loadedTranslationCount => _engine?.translations.length ?? 0;

  Future<Directory> _customDir() async {
    final doc = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(doc.path, 'tagcomplete'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// 懒加载内置 + 用户自定义词库（在后台 Isolate 中解压与解析，不阻塞 UI）
  Future<TagAutocompleteEngine> ensureLoaded({bool forceReload = false}) {
    if (!forceReload && _engine != null) {
      return Future.value(_engine!);
    }
    if (!forceReload && _loadingFuture != null) {
      return _loadingFuture!;
    }
    _loadingFuture = _loadInternal();
    return _loadingFuture!;
  }

  Future<TagAutocompleteEngine> _loadInternal() async {
    try {
      // 1. 加载本地使用频次统计
      try {
        final rawUsage = await db.getKv(_usageKvKey);
        if (rawUsage != null && rawUsage.isNotEmpty) {
          final decoded = jsonDecode(rawUsage);
          if (decoded is Map) {
            _usageCounts = {
              for (final e in decoded.entries)
                '${e.key}'.toLowerCase(): (e.value as num?)?.toInt() ?? 0,
            };
          }
        }
      } catch (_) {}

      // 2. 读取内置压缩 Danbooru CSV + 质量词 + 咒语 + 内置中文翻译
      Uint8List? gzBytes;
      String extraCsv = '';
      String chantsJson = '';
      String builtinZhCsv = '';
      try {
        final bd = await rootBundle.load('assets/tags/danbooru.csv.gz');
        gzBytes = bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
      } catch (_) {}
      try {
        extraCsv = await rootBundle.loadString('assets/tags/extra-quality-tags.csv');
      } catch (_) {}
      try {
        chantsJson = await rootBundle.loadString('assets/tags/demo-chants.json');
      } catch (_) {}
      try {
        builtinZhCsv =
            await rootBundle.loadString('assets/tags/builtin_zh_translations.csv');
      } catch (_) {}

      // 3. 读取用户自定义词库与翻译 CSV（若存在）
      String customTagsCsv = '';
      String customTransCsv = '';
      try {
        final dir = await _customDir();
        final customTagsFile = File(p.join(dir.path, _customTagsFileName));
        if (await customTagsFile.exists()) {
          customTagsCsv = await customTagsFile.readAsString();
          _hasCustomTags = customTagsCsv.trim().isNotEmpty;
        } else {
          _hasCustomTags = false;
        }
        final customTransFile = File(p.join(dir.path, _customTransFileName));
        if (await customTransFile.exists()) {
          customTransCsv = await customTransFile.readAsString();
          _hasCustomTranslations = customTransCsv.trim().isNotEmpty;
        } else {
          _hasCustomTranslations = false;
        }
      } catch (_) {}

      // 4. 在后台 Isolate 解压和解析（测试/非 Isolate 异常时自动回退主线程）
      final payload = (
        gzBytes: gzBytes,
        extraCsv: extraCsv,
        chantsJson: chantsJson,
        builtinZhCsv: builtinZhCsv,
        customTagsCsv: customTagsCsv,
        customTransCsv: customTransCsv,
      );

      TagAutocompleteEngine built;
      try {
        built = await Isolate.run(() => _buildEngineInIsolate(payload));
      } catch (_) {
        built = _buildEngineInIsolate(payload);
      }

      _engine = built;
      return built;
    } finally {
      _loadingFuture = null;
    }
  }

  static TagAutocompleteEngine _buildEngineInIsolate(
    ({
      Uint8List? gzBytes,
      String extraCsv,
      String chantsJson,
      String builtinZhCsv,
      String customTagsCsv,
      String customTransCsv,
    }) data,
  ) {
    List<TagEntry> mainTags = const [];
    if (data.gzBytes != null && data.gzBytes!.isNotEmpty) {
      final rawBytes = gzip.decode(data.gzBytes!);
      final csv = utf8.decode(rawBytes, allowMalformed: true);
      mainTags = TagAutocompleteEngine.parseTagsCsv(csv);
    }

    final extras = <TagEntry>[
      if (data.extraCsv.isNotEmpty)
        ...TagAutocompleteEngine.parseTagsCsv(data.extraCsv, isExtra: true),
      if (data.customTagsCsv.isNotEmpty)
        ...TagAutocompleteEngine.parseTagsCsv(data.customTagsCsv, isExtra: true),
    ];

    final chants = data.chantsJson.isNotEmpty
        ? TagAutocompleteEngine.parseChantsJson(data.chantsJson)
        : const <TagEntry>[];

    final translations = <String, String>{};
    if (data.builtinZhCsv.isNotEmpty) {
      translations.addAll(
        TagAutocompleteEngine.parseTranslationsCsv(data.builtinZhCsv),
      );
    }
    if (data.customTransCsv.isNotEmpty) {
      translations.addAll(
        TagAutocompleteEngine.parseTranslationsCsv(data.customTransCsv),
      );
    }

    return TagAutocompleteEngine(
      tags: mainTags,
      extras: extras,
      chants: chants,
      translations: translations,
    );
  }

  /// 执行本地即时检索
  List<TagSuggestion> search(
    ActiveTagQuery query, {
    required String fullPrompt,
    required TagAutocompleteOptions options,
  }) {
    final eng = _engine;
    if (eng == null) return const [];
    return eng.search(
      query,
      fullPrompt: fullPrompt,
      options: options,
      usageCounts: _usageCounts,
    );
  }

  /// 记录一次标签选用频次（提升常用词排序）
  Future<void> recordUse(TagSuggestion suggestion) async {
    final key = suggestion.entry.lowerName;
    _usageCounts[key] = (_usageCounts[key] ?? 0) + 1;
    // 只保留最近高频前 1500 条防止 KV 膨胀
    if (_usageCounts.length > 1500) {
      final sorted = _usageCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      _usageCounts = Map.fromEntries(sorted.take(1500));
    }
    try {
      await db.putKv(_usageKvKey, jsonEncode(_usageCounts));
    } catch (_) {}
  }

  /// 从本地数据库重新加载提示词使用频次（供云同步/局域网同步后立即生效）
  Future<void> reloadUsageCounts() async {
    try {
      final rawUsage = await db.getKv(_usageKvKey);
      if (rawUsage != null && rawUsage.isNotEmpty) {
        final decoded = jsonDecode(rawUsage);
        if (decoded is Map) {
          _usageCounts = {
            for (final e in decoded.entries)
              '${e.key}'.toLowerCase(): (e.value as num?)?.toInt() ?? 0,
          };
          return;
        }
      }
      _usageCounts = {};
    } catch (_) {}
  }

  /// 清空使用频次偏好
  Future<void> resetUsageCounts() async {
    _usageCounts.clear();
    try {
      await db.deleteKv(_usageKvKey);
    } catch (_) {}
  }

  /// 导入自定义扩展标签 CSV（支持标准 a1111-sd-webui-tagcomplete CSV 格式）
  Future<int> importCustomTagsCsv(String csvContent) async {
    final parsed = TagAutocompleteEngine.parseTagsCsv(csvContent, isExtra: true);
    if (parsed.isEmpty) {
      throw const FormatException('CSV 文件中未解析到有效标签行');
    }
    final dir = await _customDir();
    final file = File(p.join(dir.path, _customTagsFileName));
    await file.writeAsString(csvContent, flush: true);
    _hasCustomTags = true;
    await ensureLoaded(forceReload: true);
    return parsed.length;
  }

  /// 导入自定义翻译 CSV（例如中文翻译表 `<tag>,<中文>`）
  Future<int> importCustomTranslationsCsv(String csvContent) async {
    final parsed = TagAutocompleteEngine.parseTranslationsCsv(csvContent);
    if (parsed.isEmpty) {
      throw const FormatException('翻译 CSV 文件中未解析到有效映射');
    }
    final dir = await _customDir();
    final file = File(p.join(dir.path, _customTransFileName));
    await file.writeAsString(csvContent, flush: true);
    _hasCustomTranslations = true;
    await ensureLoaded(forceReload: true);
    return parsed.length;
  }

  /// 清除已导入的自定义扩展/翻译 CSV
  Future<void> clearCustomFiles() async {
    final dir = await _customDir();
    for (final name in [_customTagsFileName, _customTransFileName]) {
      final f = File(p.join(dir.path, name));
      if (await f.exists()) await f.delete();
    }
    _hasCustomTags = false;
    _hasCustomTranslations = false;
    await ensureLoaded(forceReload: true);
  }
}
