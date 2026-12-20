import 'package:flutter/material.dart';

class AtImageQuery {
  final int start;
  final String query;

  const AtImageQuery({required this.start, required this.query});
}

/// 参考 CookSleep/gpt_image_playground 的输入框 `@图N` 参考图提及机制
class PromptImageMentions {
  static final RegExp _mentionRe = RegExp(r'@图(\d+)');

  static String labelFor(int index) => '@图${index + 1}';

  /// 检测光标前是否正在输入 `@` 提及（无空白字符间隔）
  static AtImageQuery? getAtImageQuery(
    String text,
    int cursor,
    int imageCount,
  ) {
    if (imageCount <= 0 || cursor < 0 || cursor > text.length) return null;
    final before = text.substring(0, cursor);
    final atIdx = before.lastIndexOf('@');
    if (atIdx < 0) return null;
    final query = before.substring(atIdx + 1);
    if (RegExp(r'\s').hasMatch(query)) return null;
    return AtImageQuery(start: atIdx, query: query);
  }

  static bool matchesQuery(String query, int index) {
    final norm = query.trim().toLowerCase();
    if (norm.isEmpty) return true;
    final n = '${index + 1}';
    final candidates = [n, '图$n', 'image$n', 'image $n', 'img$n', 'img $n'];
    return candidates.any((c) => c.contains(norm));
  }

  /// 将 `[start, cursor)` 替换为 `@图N ` 并返回新文本与新光标位置
  static ({String text, int cursor}) insertMention(
    String text,
    int start,
    int cursor,
    int imageIndex,
  ) {
    final safeStart = start.clamp(0, text.length);
    final safeCursor = cursor.clamp(safeStart, text.length);
    final insertion = '${labelFor(imageIndex)} ';
    final nextText =
        '${text.substring(0, safeStart)}$insertion${text.substring(safeCursor)}';
    return (text: nextText, cursor: safeStart + insertion.length);
  }

  /// 当参考图列表删除或重排时，同步更新提示词中的 `@图N` 编号
  static String remapForOrder(
    String prompt,
    List<String> previousIds,
    List<String> nextIds,
  ) {
    if (prompt.isEmpty || previousIds.isEmpty) return prompt;
    return prompt.replaceAllMapped(_mentionRe, (match) {
      final oldIdx = (int.tryParse(match.group(1) ?? '') ?? 0) - 1;
      if (oldIdx < 0 || oldIdx >= previousIds.length) return match.group(0)!;
      final targetId = previousIds[oldIdx];
      final newIdx = nextIds.indexOf(targetId);
      if (newIdx >= 0) return labelFor(newIdx);
      return '@已移除图片';
    });
  }

  /// 发送给图像 API 前，将 `@图N` 转换为模型更易理解的 `[image N]`
  static String replaceForApi(String prompt, int imageCount) {
    if (imageCount <= 0 || prompt.isEmpty) return prompt;
    return prompt.replaceAllMapped(_mentionRe, (match) {
      final n = int.tryParse(match.group(1) ?? '') ?? 0;
      if (n < 1 || n > imageCount) return match.group(0)!;
      return '[image $n]';
    });
  }
}

/// 在原生 Flutter TextField 内高亮显示 `@图N` 胶囊标签，不干扰输入法与光标编辑
class MentionTextEditingController extends TextEditingController {
  int imageCount = 0;

  MentionTextEditingController({super.text});

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final currentText = text;
    if (currentText.isEmpty || imageCount <= 0) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final badgeBg = isDark ? const Color(0xFF2E2E38) : const Color(0xFFE4E4E7);
    final badgeFg = theme.colorScheme.onSurface;

    final children = <InlineSpan>[];
    var lastEnd = 0;

    for (final match in PromptImageMentions._mentionRe.allMatches(currentText)) {
      final idx = (int.tryParse(match.group(1) ?? '') ?? 0) - 1;
      if (idx < 0 || idx >= imageCount) continue;

      if (match.start > lastEnd) {
        children.add(
          TextSpan(text: currentText.substring(lastEnd, match.start), style: style),
        );
      }
      children.add(
        TextSpan(
          text: match.group(0),
          style: (style ?? const TextStyle()).copyWith(
            fontWeight: FontWeight.w700,
            color: badgeFg,
            backgroundColor: badgeBg,
          ),
        ),
      );
      lastEnd = match.end;
    }

    if (lastEnd < currentText.length) {
      children.add(TextSpan(text: currentText.substring(lastEnd), style: style));
    }

    return TextSpan(style: style, children: children);
  }
}
