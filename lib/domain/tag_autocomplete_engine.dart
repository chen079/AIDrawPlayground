import 'dart:convert';
import 'package:flutter/material.dart';

/// 补全结果类型（参考 a1111-sd-webui-tagcomplete）
enum TagResultType {
  tag,
  extra,
  chant,
}

/// 单条标签词条
class TagEntry {
  final String name;
  final String lowerName;
  final int category;
  final int count;
  final List<String> aliases;
  final List<String> lowerAliases;
  final String? meta;
  final TagResultType type;
  final String? content; // chant 内容

  const TagEntry({
    required this.name,
    required this.lowerName,
    required this.category,
    required this.count,
    this.aliases = const [],
    this.lowerAliases = const [],
    this.meta,
    this.type = TagResultType.tag,
    this.content,
  });
}

/// 搜索命中项
class TagSuggestion {
  final TagEntry entry;
  final String? matchedAlias;
  final String? translation;
  final bool alreadyInPrompt;
  final bool isFrequent;
  final int useCount;

  const TagSuggestion({
    required this.entry,
    this.matchedAlias,
    this.translation,
    this.alreadyInPrompt = false,
    this.isFrequent = false,
    this.useCount = 0,
  });

  String get insertSource =>
      entry.type == TagResultType.chant ? (entry.content ?? entry.name) : entry.name;
}

/// 光标处提取出的当前正在输入的词元
class ActiveTagQuery {
  final int start;
  final int end;
  final String rawToken;
  final String query;
  final bool isChantTrigger;

  const ActiveTagQuery({
    required this.start,
    required this.end,
    required this.rawToken,
    required this.query,
    this.isChantTrigger = false,
  });
}

/// 提示词补全选项（参考 a1111-sd-webui-tagcomplete）
class TagAutocompleteOptions {
  final bool enabled;
  final int maxResults;
  final bool replaceUnderscores;
  final bool appendComma;
  final bool escapeParentheses;
  final bool searchByAlias;
  final bool searchByTranslation;
  final bool frequencySort;
  final int minQueryLength;

  const TagAutocompleteOptions({
    this.enabled = true,
    this.maxResults = 15,
    this.replaceUnderscores = true,
    this.appendComma = true,
    this.escapeParentheses = false,
    this.searchByAlias = true,
    this.searchByTranslation = true,
    this.frequencySort = true,
    this.minQueryLength = 1,
  });

  TagAutocompleteOptions copyWith({
    bool? enabled,
    int? maxResults,
    bool? replaceUnderscores,
    bool? appendComma,
    bool? escapeParentheses,
    bool? searchByAlias,
    bool? searchByTranslation,
    bool? frequencySort,
    int? minQueryLength,
  }) {
    return TagAutocompleteOptions(
      enabled: enabled ?? this.enabled,
      maxResults: (maxResults ?? this.maxResults).clamp(5, 50),
      replaceUnderscores: replaceUnderscores ?? this.replaceUnderscores,
      appendComma: appendComma ?? this.appendComma,
      escapeParentheses: escapeParentheses ?? this.escapeParentheses,
      searchByAlias: searchByAlias ?? this.searchByAlias,
      searchByTranslation: searchByTranslation ?? this.searchByTranslation,
      frequencySort: frequencySort ?? this.frequencySort,
      minQueryLength: (minQueryLength ?? this.minQueryLength).clamp(1, 5),
    );
  }

  factory TagAutocompleteOptions.fromJson(Map<String, dynamic> json) {
    return TagAutocompleteOptions(
      enabled: json['enabled'] as bool? ?? true,
      maxResults: (json['maxResults'] as num?)?.toInt().clamp(5, 50) ?? 15,
      replaceUnderscores: json['replaceUnderscores'] as bool? ?? true,
      appendComma: json['appendComma'] as bool? ?? true,
      escapeParentheses: json['escapeParentheses'] as bool? ?? false,
      searchByAlias: json['searchByAlias'] as bool? ?? true,
      searchByTranslation: json['searchByTranslation'] as bool? ?? true,
      frequencySort: json['frequencySort'] as bool? ?? true,
      minQueryLength: (json['minQueryLength'] as num?)?.toInt().clamp(1, 5) ?? 1,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'maxResults': maxResults,
        'replaceUnderscores': replaceUnderscores,
        'appendComma': appendComma,
        'escapeParentheses': escapeParentheses,
        'searchByAlias': searchByAlias,
        'searchByTranslation': searchByTranslation,
        'frequencySort': frequencySort,
        'minQueryLength': minQueryLength,
      };
}

/// 纯 Dart 实现的 Booru / 提示词自动补全核心引擎（移植自 a1111-sd-webui-tagcomplete）
class TagAutocompleteEngine {
  final List<TagEntry> tags;
  final List<TagEntry> extras;
  final List<TagEntry> chants;
  final Map<String, String> translations; // lower tag -> translation
  final Map<String, String> lowerTranslations; // lower tag -> lower translation

  TagAutocompleteEngine({
    required this.tags,
    this.extras = const [],
    this.chants = const [],
    Map<String, String> translations = const {},
  })  : translations = translations,
        lowerTranslations = {
          for (final e in translations.entries) e.key.toLowerCase(): e.value.toLowerCase(),
        };

  int get totalTagCount => tags.length + extras.length;

  /// Danbooru 分类着色（深色 / 浅色模式，与 a1111-sd-webui-tagcomplete 保持一致）
  static Color colorForCategory(int category, Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    return switch (category) {
      0 => isDark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8), // General
      1 => isDark ? const Color(0xFFFCA5A5) : const Color(0xFFB91C1C), // Artist
      3 => isDark ? const Color(0xFFD8B4FE) : const Color(0xFF7E22CE), // Copyright
      4 => isDark ? const Color(0xFF86EFAC) : const Color(0xFF15803D), // Character
      5 => isDark ? const Color(0xFFFDBA74) : const Color(0xFFC2410C), // Meta / Quality
      _ => isDark ? const Color(0xFFF87171) : const Color(0xFF991B1B),
    };
  }

  static String categoryLabel(int category, {bool isEnglish = false}) {
    if (isEnglish) {
      return switch (category) {
        0 => 'General',
        1 => 'Artist',
        3 => 'Copyright',
        4 => 'Character',
        5 => 'Meta',
        _ => 'Tag',
      };
    }
    return switch (category) {
      0 => '通用',
      1 => '画师',
      3 => '作品',
      4 => '角色',
      5 => '元/质量',
      _ => '标签',
    };
  }

  /// 紧凑格式化发帖热度（与 Danbooru / tagcomplete 一致：6.0M / 435k / 1.5k）
  static String formatCount(int count) {
    if (count <= 0) return '';
    if (count >= 1000000) {
      return '${(count / 1000000).toStringAsFixed(1)}M';
    }
    if (count >= 10000) {
      return '${(count / 1000).round()}k';
    }
    if (count >= 1000) {
      return '${(count / 1000).toStringAsFixed(1)}k';
    }
    return '$count';
  }

  /// 解析标准 Danbooru / Extra CSV 行（支持双引号内包含逗号）
  static List<String> parseCsvLine(String line) {
    final result = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          buf.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == ',' && !inQuotes) {
        result.add(buf.toString());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    result.add(buf.toString());
    return result;
  }

  /// 解析主标签 CSV（如 danbooru.csv: `name,category,count,"alias1,alias2"`）
  static List<TagEntry> parseTagsCsv(String csvContent, {bool isExtra = false}) {
    final entries = <TagEntry>[];
    final lines = const LineSplitter().convert(csvContent);
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final cols = parseCsvLine(line);
      if (cols.isEmpty) continue;
      final name = cols[0].trim();
      if (name.isEmpty) continue;
      // 跳过可能的表头行
      if (entries.isEmpty &&
          name.toLowerCase() == 'tag' &&
          cols.length > 1 &&
          int.tryParse(cols[1].trim()) == null) {
        continue;
      }
      final category = cols.length > 1 ? (int.tryParse(cols[1].trim()) ?? 0) : 0;
      int count = 0;
      String? meta;
      if (isExtra) {
        meta = cols.length > 2 && cols[2].trim().isNotEmpty
            ? cols[2].trim()
            : 'Custom tag';
      } else {
        count = cols.length > 2 ? (int.tryParse(cols[2].trim()) ?? 0) : 0;
      }
      final rawAliases = cols.length > 3 ? cols[3].trim() : '';
      final aliases = rawAliases.isEmpty
          ? const <String>[]
          : rawAliases
              .split(',')
              .map((a) => a.trim())
              .where((a) => a.isNotEmpty)
              .toList();
      entries.add(
        TagEntry(
          name: name,
          lowerName: name.toLowerCase(),
          category: category,
          count: count,
          aliases: aliases,
          lowerAliases: aliases.map((a) => a.toLowerCase()).toList(),
          meta: meta,
          type: isExtra ? TagResultType.extra : TagResultType.tag,
        ),
      );
    }
    return entries;
  }

  /// 解析翻译 CSV（支持 2 列 `<tag>,<zh>` 与 3 列旧格式）
  static Map<String, String> parseTranslationsCsv(String csvContent) {
    final map = <String, String>{};
    final lines = const LineSplitter().convert(csvContent);
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final cols = parseCsvLine(line);
      if (cols.length < 2) continue;
      final key = cols[0].trim().toLowerCase();
      if (key.isEmpty) continue;
      // 3 列旧格式通常是 tag,category,translation；2 列格式是 tag,translation
      final value = (cols.length >= 3 && int.tryParse(cols[1].trim()) != null)
          ? cols[2].trim()
          : cols[1].trim();
      if (value.isNotEmpty) {
        map[key] = value;
      }
    }
    return map;
  }

  /// 解析 Chants JSON（如 demo-chants.json）
  static List<TagEntry> parseChantsJson(String jsonContent) {
    try {
      final decoded = jsonDecode(jsonContent);
      if (decoded is! List) return const [];
      final out = <TagEntry>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final name = '${item['name'] ?? ''}'.trim();
        final content = '${item['content'] ?? ''}'.trim();
        if (name.isEmpty || content.isEmpty) continue;
        final terms = '${item['terms'] ?? ''}'
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
        final color = (item['color'] as num?)?.toInt() ?? 5;
        out.add(
          TagEntry(
            name: name,
            lowerName: name.toLowerCase(),
            category: color,
            count: 0,
            aliases: terms,
            lowerAliases: terms.map((e) => e.toLowerCase()).toList(),
            meta: 'Chant',
            type: TagResultType.chant,
            content: content,
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// 从光标位置提取当前正在编辑的提示词片段；不干扰 `@图N` 引用
  static ActiveTagQuery? extractQueryAtCursor(
    String text,
    int cursor, {
    int minQueryLength = 1,
  }) {
    if (cursor <= 0 || cursor > text.length) return null;
    final before = text.substring(0, cursor);

    // 扫描分隔符：英文/中文逗号、换行、分号、权重括号、管道符
    var start = cursor;
    while (start > 0) {
      final ch = before[start - 1];
      if (ch == ',' ||
          ch == '，' ||
          ch == '\n' ||
          ch == '\r' ||
          ch == ';' ||
          ch == '；' ||
          ch == '|' ||
          ch == '(' ||
          ch == ')' ||
          ch == '[' ||
          ch == ']' ||
          ch == '{' ||
          ch == '}') {
        break;
      }
      start--;
    }

    // 跳过 token 左侧空白
    while (start < cursor &&
        (before[start] == ' ' || before[start] == '\t')) {
      start++;
    }
    if (start >= cursor) return null;

    final rawToken = text.substring(start, cursor);
    // 跳过 @图 提及（包括句中空格后紧跟 @ 的情况，如 `modify @图1`）
    if (rawToken.startsWith('@') || rawToken.startsWith('＠')) return null;
    final lastWord = rawToken.split(RegExp(r'\s+')).last;
    if (lastWord.startsWith('@') || lastWord.startsWith('＠')) return null;

    // 去掉可能的末尾权重（例如 `1girl:1.2` 不触发补全）
    if (rawToken.contains(':')) {
      // 允许 `<c:xxx` 触发 chant 补全
      if (rawToken.toLowerCase().startsWith('<c:')) {
        final q = rawToken.substring(3).trim().toLowerCase();
        return ActiveTagQuery(
          start: start,
          end: cursor,
          rawToken: rawToken,
          query: q,
          isChantTrigger: true,
        );
      }
      return null;
    }

    if (rawToken.trim().isEmpty) return null;

    // 检查是否包含中文或超过最小长度
    final cleaned = rawToken.trim();
    final hasNonAscii = cleaned.codeUnits.any((c) => c > 127);
    final effectiveQuery = cleaned.startsWith('*') ? cleaned.substring(1) : cleaned;
    if (!hasNonAscii && effectiveQuery.length < minQueryLength) {
      return null;
    }

    return ActiveTagQuery(
      start: start,
      end: cursor,
      rawToken: rawToken,
      query: cleaned.toLowerCase(),
    );
  }

  /// 提取当前提示词中已经包含的标准化标签集合（用于标注 🔁 已使用）
  static Set<String> extractExistingTags(String prompt) {
    final result = <String>{};
    final parts = prompt.replaceAll('\n', ',').replaceAll('，', ',').split(',');
    for (final p in parts) {
      var token = p.trim();
      if (token.isEmpty) continue;
      // 去掉包裹括号与权重
      token = token.replaceAll(RegExp(r'^[\(\[\{]+|[\)\]\}]+$'), '').trim();
      final colonIdx = token.lastIndexOf(':');
      if (colonIdx > 0) {
        final tail = token.substring(colonIdx + 1).trim();
        if (double.tryParse(tail) != null) {
          token = token.substring(0, colonIdx).trim();
        }
      }
      token = token
          .replaceAll(r'\(', '(')
          .replaceAll(r'\)', ')')
          .replaceAll(' ', '_')
          .toLowerCase();
      if (token.isNotEmpty) result.add(token);
    }
    return result;
  }

  /// 搜索补全候选
  List<TagSuggestion> search(
    ActiveTagQuery activeQuery, {
    required String fullPrompt,
    required TagAutocompleteOptions options,
    Map<String, int> usageCounts = const {},
  }) {
    if (!options.enabled) return const [];
    final existingTags = extractExistingTags(fullPrompt);
    final rawQ = activeQuery.query;

    // 1. `<c:` 显式触发 Chant 快捷咒语补全
    if (activeQuery.isChantTrigger) {
      final out = <TagSuggestion>[];
      for (final c in chants) {
        if (rawQ.isEmpty ||
            c.lowerName.contains(rawQ) ||
            c.lowerAliases.any((a) => a.contains(rawQ))) {
          final uses = usageCounts[c.lowerName] ?? 0;
          out.add(
            TagSuggestion(
              entry: c,
              isFrequent: uses > 0,
              useCount: uses,
            ),
          );
        }
      }
      return out.take(options.maxResults).toList();
    }

    if (rawQ.isEmpty) return const [];
    final wildcard = rawQ.startsWith('*');
    final needle = (wildcard ? rawQ.substring(1) : rawQ).replaceAll(' ', '_');
    final rawNeedle = wildcard ? rawQ.substring(1) : rawQ;
    if (needle.isEmpty) return const [];

    bool matchWordBoundary(String haystack, String q) {
      final idx = haystack.indexOf(q);
      if (idx < 0) return false;
      if (wildcard || idx == 0) return true;
      // 词边界（非英文字母前缀，例如下划线、连字符、空格、括号）
      var pos = idx;
      while (pos >= 0) {
        if (pos == 0) return true;
        final prev = haystack.codeUnitAt(pos - 1);
        final isLetter =
            (prev >= 97 && prev <= 122) || (prev >= 65 && prev <= 90);
        if (!isLetter) return true;
        pos = haystack.indexOf(q, pos + 1);
      }
      return false;
    }

    final candidates = <_ScoredSuggestion>[];
    final maxScanPool = options.maxResults * 8;

    void scanList(List<TagEntry> list, {bool isExtra = false}) {
      for (final entry in list) {
        String? matchedAlias;
        var matchRank = 0; // 3 = exact/prefix name, 2 = boundary/substring name, 1 = alias/translation

        if (entry.lowerName.startsWith(needle)) {
          matchRank = entry.lowerName == needle ? 4 : 3;
        } else if (matchWordBoundary(entry.lowerName, needle)) {
          matchRank = 2;
        } else if (options.searchByAlias && entry.lowerAliases.isNotEmpty) {
          for (var i = 0; i < entry.lowerAliases.length; i++) {
            final al = entry.lowerAliases[i];
            if (matchWordBoundary(al, needle) || matchWordBoundary(al, rawNeedle)) {
              matchedAlias = entry.aliases[i];
              matchRank = 1;
              break;
            }
          }
        }

        final zh = translations[entry.lowerName];
        if (matchRank == 0 && options.searchByTranslation) {
          final lowerZh = lowerTranslations[entry.lowerName];
          if (lowerZh != null && lowerZh.contains(rawNeedle)) {
            matchRank = 2;
          }
        }

        if (matchRank == 0) continue;

        final uses = options.frequencySort ? (usageCounts[entry.lowerName] ?? 0) : 0;
        final alreadyUsed = existingTags.contains(entry.lowerName) &&
            entry.lowerName != needle;

        // 综合评分：常用偏好 > 精确前缀 > 词边界 > 别名 > 热度
        double score = matchRank * 10000000.0 + entry.count.toDouble();
        if (isExtra) score += 5000000.0;
        if (uses > 0) {
          score += uses * 3000000.0;
        }
        candidates.add(
          _ScoredSuggestion(
            score: score,
            suggestion: TagSuggestion(
              entry: entry,
              matchedAlias: matchedAlias,
              translation: zh,
              alreadyInPrompt: alreadyUsed,
              isFrequent: uses > 0,
              useCount: uses,
            ),
          ),
        );

        // 原始 Danbooru CSV 已按热度降序排列，收集足够高优候选后提前终止保证毫秒级响应
        if (!isExtra && candidates.length >= maxScanPool && matchRank >= 2) {
          // 继续小范围扫完避免错过高频常用词；达到上限 300 即停
          if (candidates.length >= 300) break;
        }
      }
    }

    scanList(extras, isExtra: true);
    scanList(tags);

    // 若用户输入较长（>=2字符），也检索 Chants
    if (rawNeedle.length >= 2) {
      for (final c in chants) {
        if (c.lowerName.contains(rawNeedle) ||
            c.lowerAliases.any((a) => a.contains(rawNeedle))) {
          final uses = options.frequencySort ? (usageCounts[c.lowerName] ?? 0) : 0;
          candidates.add(
            _ScoredSuggestion(
              score: 12000000.0 + uses * 3000000.0,
              suggestion: TagSuggestion(
                entry: c,
                isFrequent: uses > 0,
                useCount: uses,
              ),
            ),
          );
        }
      }
    }

    candidates.sort((a, b) => b.score.compareTo(a.score));
    return candidates
        .take(options.maxResults)
        .map((e) => e.suggestion)
        .toList();
  }

  /// 将选中的标签替换插入到文本光标位置
  static ({String text, int cursor}) applySuggestion({
    required String text,
    required ActiveTagQuery query,
    required TagSuggestion suggestion,
    required TagAutocompleteOptions options,
  }) {
    var insertText = suggestion.insertSource;
    if (suggestion.entry.type != TagResultType.chant) {
      if (options.replaceUnderscores) {
        insertText = insertText.replaceAll('_', ' ');
      }
      if (options.escapeParentheses) {
        insertText = insertText.replaceAll('(', r'\(').replaceAll(')', r'\)');
      }
    }

    final afterRaw = text.substring(query.end);
    final hasTrailingComma = afterRaw.trimLeft().startsWith(',') ||
        afterRaw.trimLeft().startsWith('，');
    final suffix = (options.appendComma && !hasTrailingComma) ? ', ' : '';

    final before = text.substring(0, query.start);
    final nextText = '$before$insertText$suffix$afterRaw';
    final nextCursor = before.length + insertText.length + suffix.length;
    return (text: nextText, cursor: nextCursor);
  }
}

class _ScoredSuggestion {
  final double score;
  final TagSuggestion suggestion;

  const _ScoredSuggestion({required this.score, required this.suggestion});
}
