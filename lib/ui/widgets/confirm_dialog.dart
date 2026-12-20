import 'package:flutter/material.dart';

enum UnsavedAction { save, discard, cancel }

/// 统一的现代化二次确认弹窗（支持危险操作红标强调与未保存更改拦截）
class ConfirmDialog {
  static Future<bool> show(
    BuildContext context, {
    required String title,
    required String content,
    String confirmLabel = '确定',
    String cancelLabel = '取消',
    bool destructive = false,
  }) async {
    final theme = Theme.of(context);
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          title,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
        content: Text(
          content,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            height: 1.45,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(cancelLabel, maxLines: 1, softWrap: false),
          ),
          FilledButton(
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: theme.colorScheme.error,
                    foregroundColor: theme.colorScheme.onError,
                  )
                : null,
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(confirmLabel, maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
    return result == true;
  }

  static Future<UnsavedAction> showUnsavedChanges(
    BuildContext context, {
    String title = '有未保存的更改',
    String content = '当前页面的修改尚未保存，离开前是否保存？',
  }) async {
    final theme = Theme.of(context);
    final result = await showDialog<UnsavedAction>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          title,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
        content: Text(
          content,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            height: 1.45,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(UnsavedAction.cancel),
            child: const Text('继续编辑', maxLines: 1, softWrap: false),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: theme.colorScheme.error),
            onPressed: () => Navigator.of(ctx).pop(UnsavedAction.discard),
            child: const Text('放弃修改', maxLines: 1, softWrap: false),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(UnsavedAction.save),
            child: const Text('保存并退出', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
    return result ?? UnsavedAction.cancel;
  }
}
