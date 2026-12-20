import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/task_models.dart';
import '../../services/gallery_saver_service.dart';
import '../../state/services_provider.dart';
import '../../state/tasks_controller.dart';
import '../widgets/app_toast.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/stored_image_view.dart';

/// 收藏夹封面网格概览与管理弹窗（参考 reference `FavoriteCollectionsView`）
class CollectionsOverviewSheet extends ConsumerWidget {
  final ValueChanged<String> onSelectFilterMode;
  final VoidCallback onCreateCollection;

  const CollectionsOverviewSheet({
    super.key,
    required this.onSelectFilterMode,
    required this.onCreateCollection,
  });

  static Future<void> show(
    BuildContext context, {
    required ValueChanged<String> onSelectFilterMode,
    required VoidCallback onCreateCollection,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 920),
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.78,
        minChildSize: 0.45,
        maxChildSize: 0.94,
        builder: (_, sc) => _CollectionsOverviewContent(
          scrollController: sc,
          onSelectFilterMode: onSelectFilterMode,
          onCreateCollection: onCreateCollection,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return _CollectionsOverviewContent(
      scrollController: ScrollController(),
      onSelectFilterMode: onSelectFilterMode,
      onCreateCollection: onCreateCollection,
    );
  }
}

class _CollectionsOverviewContent extends ConsumerWidget {
  final ScrollController scrollController;
  final ValueChanged<String> onSelectFilterMode;
  final VoidCallback onCreateCollection;

  const _CollectionsOverviewContent({
    required this.scrollController,
    required this.onSelectFilterMode,
    required this.onCreateCollection,
  });

  Future<void> _exportCollectionZip(
    BuildContext context,
    WidgetRef ref,
    String title,
    List<TaskRecord> tasks,
  ) async {
    try {
      final zip =
          await ref.read(backupServiceProvider).exportSelectedTasksImagesZip(tasks);
      final savedPath = await GallerySaverService.exportFile(
        zip,
        shareText: 'AI Draw Playground 收藏夹「$title」',
      );
      if (context.mounted && GallerySaverService.isDesktop && savedPath != null) {
        AppToast.success(
          context,
          '收藏夹已导出',
          actionLabel: '打开文件夹',
          onAction: () => GallerySaverService.revealInFileManager(savedPath),
        );
      }
    } catch (e) {
      if (context.mounted) AppToast.error(context, '导出失败：$e');
    }
  }

  Future<void> _saveCollectionToGallery(
    BuildContext context,
    WidgetRef ref,
    List<TaskRecord> tasks,
  ) async {
    final store = ref.read(imageStoreProvider);
    var saved = 0;
    for (final t in tasks) {
      for (final imgId in t.outputImageIds) {
        final path = await store.getFilePath(imgId);
        if (path != null && !path.toLowerCase().endsWith('.svg')) {
          try {
            await GallerySaverService.saveImage(path, album: 'AIDrawPlayground');
            saved++;
          } catch (_) {}
        }
      }
    }
    if (context.mounted) {
      if (saved > 0) {
        AppToast.success(
          context,
          '已保存 $saved 张图片到${GallerySaverService.saveDestinationLabel}',
        );
      } else {
        AppToast.info(context, '该收藏夹中暂无可保存的图片');
      }
    }
  }

  Future<void> _renameCollection(
    BuildContext context,
    WidgetRef ref,
    FavoriteCollection col,
  ) async {
    final ctrl = TextEditingController(text: col.name);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名收藏夹'),
        content: TextField(controller: ctrl, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    final nextName = ctrl.text.trim();
    ctrl.dispose();
    if (ok == true && nextName.isNotEmpty) {
      await ref.read(tasksProvider.notifier).renameCollection(col.id, nextName);
      if (context.mounted) AppToast.success(context, '收藏夹已重命名');
    }
  }

  Future<void> _deleteCollection(
    BuildContext context,
    WidgetRef ref,
    FavoriteCollection col,
  ) async {
    final ok = await ConfirmDialog.show(
      context,
      title: '删除收藏夹',
      content: '确定删除收藏夹「${col.name}」吗？（不会删除里面的任务图片）',
      confirmLabel: '删除',
      destructive: true,
    );
    if (ok && context.mounted) {
      await ref.read(tasksProvider.notifier).deleteCollection(col.id);
      if (context.mounted) AppToast.success(context, '已删除收藏夹');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasksState = ref.watch(tasksProvider);
    final theme = Theme.of(context);
    final favoriteTasks = tasksState.tasks.where((t) => t.favorite).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
          child: Row(
            children: [
              Text(
                '收藏夹概览 (${tasksState.collections.length})',
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              TextButton.icon(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: () {
                  Navigator.of(context).pop();
                  onCreateCollection();
                },
                icon: const Icon(Icons.create_new_folder_outlined, size: 17),
                label: const Text('新建', maxLines: 1, softWrap: false),
              ),
              IconButton(
                icon: const Icon(Icons.close_rounded, size: 20),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final cols = constraints.maxWidth >= 720
                  ? 4
                  : (constraints.maxWidth >= 500 ? 3 : 2);
              return GridView.builder(
                controller: scrollController,
                padding: const EdgeInsets.all(14),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                  childAspectRatio: 0.86,
                ),
                itemCount: 1 + tasksState.collections.length,
                itemBuilder: (context, idx) {
              if (idx == 0) {
                return _CollectionCoverCard(
                  title: '全部收藏',
                  tasks: favoriteTasks,
                  onTap: () {
                    onSelectFilterMode('favorites');
                    Navigator.of(context).pop();
                  },
                  onExportZip: () =>
                      _exportCollectionZip(context, ref, '全部收藏', favoriteTasks),
                  onSaveAll: () =>
                      _saveCollectionToGallery(context, ref, favoriteTasks),
                );
              }
              final col = tasksState.collections[idx - 1];
              final colTasks = tasksState.tasks
                  .where((t) => t.favoriteCollectionIds.contains(col.id))
                  .toList();
              return _CollectionCoverCard(
                title: col.name,
                tasks: colTasks,
                onTap: () {
                  onSelectFilterMode('col:${col.id}');
                  Navigator.of(context).pop();
                },
                onExportZip: () =>
                    _exportCollectionZip(context, ref, col.name, colTasks),
                onSaveAll: () => _saveCollectionToGallery(context, ref, colTasks),
                onRename: () => _renameCollection(context, ref, col),
                onDelete: () => _deleteCollection(context, ref, col),
              );
            },
          );
            },
          ),
        ),
      ],
    );
  }
}

class _CollectionCoverCard extends StatelessWidget {
  final String title;
  final List<TaskRecord> tasks;
  final VoidCallback onTap;
  final VoidCallback onExportZip;
  final VoidCallback onSaveAll;
  final VoidCallback? onRename;
  final VoidCallback? onDelete;

  const _CollectionCoverCard({
    required this.title,
    required this.tasks,
    required this.onTap,
    required this.onExportZip,
    required this.onSaveAll,
    this.onRename,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final coverIds = <String>[];
    var totalImages = 0;
    for (final t in tasks) {
      totalImages += t.outputImageIds.length;
      for (final id in t.outputImageIds) {
        if (coverIds.length < 4) coverIds.add(id);
      }
    }

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Container(
                color: theme.colorScheme.surfaceContainerHighest,
                child: coverIds.isEmpty
                    ? Icon(
                        Icons.folder_outlined,
                        size: 40,
                        color: theme.colorScheme.onSurfaceVariant
                            .withValues(alpha: 0.45),
                      )
                    : coverIds.length == 1
                        ? StoredImageView(
                            imageId: coverIds.first,
                            fit: BoxFit.cover,
                            memCacheWidth: 320,
                          )
                        : GridView.builder(
                            physics: const NeverScrollableScrollPhysics(),
                            padding: EdgeInsets.zero,
                            gridDelegate:
                                const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              crossAxisSpacing: 1.5,
                              mainAxisSpacing: 1.5,
                            ),
                            itemCount: 4,
                            itemBuilder: (_, i) => i < coverIds.length
                                ? StoredImageView(
                                    imageId: coverIds[i],
                                    fit: BoxFit.cover,
                                    memCacheWidth: 180,
                                  )
                                : Container(
                                    color:
                                        theme.colorScheme.surfaceContainerHighest,
                                  ),
                          ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                          ),
                        ),
                        Text(
                          '${tasks.length} 任务 · $totalImages 图',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.more_vert_rounded, size: 18),
                    onSelected: (v) {
                      if (v == 'save') onSaveAll();
                      if (v == 'zip') onExportZip();
                      if (v == 'rename') onRename?.call();
                      if (v == 'delete') onDelete?.call();
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'save',
                        child: Text(
                          GallerySaverService.isDesktop ? '保存到图片文件夹' : '保存到相册',
                        ),
                      ),
                      const PopupMenuItem(value: 'zip', child: Text('导出图片 ZIP')),
                      if (onRename != null)
                        const PopupMenuItem(value: 'rename', child: Text('重命名')),
                      if (onDelete != null)
                        const PopupMenuItem(
                          value: 'delete',
                          child: Text('删除收藏夹', style: TextStyle(color: Colors.redAccent)),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
