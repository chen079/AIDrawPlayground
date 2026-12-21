import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/app_update_service.dart';

/// 显示应用更新弹窗（更新日志以 Markdown 渲染）。
Future<void> showAppUpdateDialog(
  BuildContext context, {
  required AppReleaseInfo release,
  String dismissLabel = '稍后',
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AppUpdateDialog(
      release: release,
      dismissLabel: dismissLabel,
    ),
  );
}

class AppUpdateDialog extends StatelessWidget {
  final AppReleaseInfo release;
  final String dismissLabel;

  const AppUpdateDialog({
    super.key,
    required this.release,
    this.dismissLabel = '稍后',
  });

  void _openDownload(BuildContext context) {
    Navigator.of(context).pop();
    final url = Uri.parse(release.preferredDownloadUrl ?? release.htmlUrl);
    launchUrl(url, mode: LaunchMode.externalApplication);
  }

  MarkdownStyleSheet _markdownStyle(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final body = theme.textTheme.bodyMedium?.copyWith(
      fontSize: 13.5,
      height: 1.6,
      color: scheme.onSurface,
    );
    return MarkdownStyleSheet.fromTheme(theme).copyWith(
      p: body,
      pPadding: const EdgeInsets.only(bottom: 4),
      a: body?.copyWith(
        color: scheme.primary,
        decoration: TextDecoration.underline,
        decorationColor: scheme.primary.withValues(alpha: 0.5),
      ),
      em: body?.copyWith(fontStyle: FontStyle.italic),
      strong: body?.copyWith(fontWeight: FontWeight.w700),
      del: body?.copyWith(decoration: TextDecoration.lineThrough),
      listBullet: body,
      listBulletPadding: const EdgeInsets.only(right: 6),
      blockSpacing: 8,
      h1: theme.textTheme.titleMedium
          ?.copyWith(fontWeight: FontWeight.w800, height: 1.35),
      h2: theme.textTheme.titleSmall
          ?.copyWith(fontWeight: FontWeight.w800, height: 1.35),
      h3: theme.textTheme.bodyLarge
          ?.copyWith(fontWeight: FontWeight.w700, height: 1.4),
      h4: body?.copyWith(fontWeight: FontWeight.w700),
      h5: body?.copyWith(fontWeight: FontWeight.w700),
      h6: body?.copyWith(fontWeight: FontWeight.w700),
      h1Padding: const EdgeInsets.only(top: 6, bottom: 6),
      h2Padding: const EdgeInsets.only(top: 4, bottom: 4),
      h3Padding: const EdgeInsets.only(top: 4, bottom: 2),
      code: TextStyle(
        fontFamily: 'monospace',
        fontFamilyFallback: const ['Consolas', 'Menlo', 'Courier New'],
        fontSize: 12.5,
        color: scheme.onSurface,
        backgroundColor: scheme.surfaceContainerHighest,
      ),
      codeblockPadding: const EdgeInsets.all(10),
      codeblockDecoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(10),
      ),
      blockquote: body?.copyWith(color: scheme.onSurfaceVariant),
      blockquotePadding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      blockquoteDecoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        border: Border(
          left: BorderSide(color: scheme.primary.withValues(alpha: 0.45), width: 3),
        ),
        borderRadius: BorderRadius.circular(6),
      ),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: theme.dividerColor)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final notes = release.releaseNotes.trim();
    final maxBodyHeight = MediaQuery.sizeOf(context).height * 0.48;

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 8, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 16, 4),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      title: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.system_update_rounded, size: 19, color: scheme.primary),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '发现新版本 v${release.version}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 2),
                Text(
                  '当前版本 v${AppUpdateService.currentVersion}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '关闭',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close_rounded, size: 20),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxBodyHeight),
          child: notes.isEmpty
              ? Text(
                  'GitHub Releases 已发布新版本，点击下方按钮下载更新。',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    height: 1.55,
                    color: scheme.onSurfaceVariant,
                  ),
                )
              : Scrollbar(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(right: 6),
                    child: MarkdownBody(
                      data: notes,
                      selectable: true,
                      shrinkWrap: true,
                      styleSheet: _markdownStyle(context),
                      onTapLink: (_, href, _) {
                        if (href == null || href.isEmpty) return;
                        final uri = Uri.tryParse(href);
                        if (uri != null) {
                          launchUrl(uri, mode: LaunchMode.externalApplication);
                        }
                      },
                    ),
                  ),
                ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(dismissLabel),
        ),
        FilledButton.icon(
          onPressed: () => _openDownload(context),
          icon: const Icon(Icons.download_rounded, size: 17),
          label: Text(release.preferredDownloadLabel),
        ),
      ],
    );
  }
}
