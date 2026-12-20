import 'package:flutter/material.dart';

import '../../models/task_models.dart';
import '../../state/tasks_controller.dart';
import 'stored_image_view.dart';

/// 瀑布流中的单张纯图条目
class MasonryImageEntry {
  final TaskRecord task;
  final String imageId;
  final int indexInTask;
  final double aspectRatio;

  const MasonryImageEntry({
    required this.task,
    required this.imageId,
    required this.indexInTask,
    required this.aspectRatio,
  });
}

/// 纯图瀑布流视图（自适应 2 列/3 列交错排布，按真实宽高比平衡列高，支持点击大图浏览与长按快捷操作）
class MasonryGalleryView extends StatelessWidget {
  final List<TaskRecord> tasks;
  final GalleryFilter filter;
  final bool selectionMode;
  final Set<String> selectedTaskIds;
  final void Function(MasonryImageEntry entry, List<MasonryImageEntry> allEntries, int flatIndex)
      onTapImage;
  final void Function(MasonryImageEntry entry) onLongPressImage;

  const MasonryGalleryView({
    super.key,
    required this.tasks,
    required this.filter,
    required this.selectionMode,
    required this.selectedTaskIds,
    required this.onTapImage,
    required this.onLongPressImage,
  });

  static List<MasonryImageEntry> flattenEntries(
    List<TaskRecord> tasks,
    GalleryFilter filter,
  ) {
    final entries = <MasonryImageEntry>[];
    for (final task in tasks) {
      final ids = task.outputImageIds.isNotEmpty
          ? task.outputImageIds
          : [
              if (task.partialPreviewImageId != null)
                task.partialPreviewImageId!,
            ];
      for (var i = 0; i < ids.length; i++) {
        final id = ids[i];
        if (filter.isActive && !filter.matchesImage(task, id)) continue;
        final rawRatio = GalleryFilter.resolveAspectRatio(task, id) ?? 1.0;
        final clamped = rawRatio.clamp(0.55, 2.0);
        entries.add(
          MasonryImageEntry(
            task: task,
            imageId: id,
            indexInTask: i,
            aspectRatio: clamped,
          ),
        );
      }
    }
    return entries;
  }

  @override
  Widget build(BuildContext context) {
    final entries = flattenEntries(tasks, filter);
    final theme = Theme.of(context);

    if (entries.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.photo_library_outlined,
                size: 40,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Text(
                '当前筛选下没有可展示的成品图片',
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 4),
              Text(
                '切换其他筛选条件或生成新作品后即可在瀑布流中浏览。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final colCount = constraints.maxWidth >= 600 ? 3 : 2;
        final columns = List.generate(colCount, (_) => <(MasonryImageEntry, int)>[]);
        final colHeights = List<double>.filled(colCount, 0.0);

        for (var i = 0; i < entries.length; i++) {
          final e = entries[i];
          var shortest = 0;
          for (var c = 1; c < colCount; c++) {
            if (colHeights[c] < colHeights[shortest]) {
              shortest = c;
            }
          }
          columns[shortest].add((e, i));
          colHeights[shortest] += 1.0 / e.aspectRatio;
        }

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(10, 2, 10, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var c = 0; c < colCount; c++) ...[
                if (c > 0) const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    children: [
                      for (final pair in columns[c])
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _MasonryTile(
                            entry: pair.$1,
                            selectionMode: selectionMode,
                            selected: selectedTaskIds.contains(pair.$1.task.id),
                            onTap: () => onTapImage(pair.$1, entries, pair.$2),
                            onLongPress: () => onLongPressImage(pair.$1),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _MasonryTile extends StatelessWidget {
  final MasonryImageEntry entry;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _MasonryTile({
    required this.entry,
    required this.selectionMode,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isRunning = entry.task.status == TaskStatus.running;
    final hasBeforeCompare = entry.task.inputImageIds.isNotEmpty ||
        entry.task.transparentOriginalImages.isNotEmpty;

    return RepaintBoundary(
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? theme.colorScheme.primary : theme.dividerColor,
              width: selected ? 2.2 : 0.8,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: AspectRatio(
            aspectRatio: entry.aspectRatio,
            child: Stack(
              fit: StackFit.expand,
              children: [
                StoredImageView(
                  imageId: entry.imageId,
                  fit: BoxFit.cover,
                ),
                if (isRunning)
                  Positioned(
                    top: 6,
                    left: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 10,
                            height: 10,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.6,
                              color: Colors.white,
                            ),
                          ),
                          SizedBox(width: 4),
                          Text(
                            '生成中',
                            style: TextStyle(color: Colors.white, fontSize: 10),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (selectionMode)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: selected
                            ? theme.colorScheme.primary
                            : Colors.black.withValues(alpha: 0.55),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 1.5),
                      ),
                      child: selected
                          ? Icon(
                              Icons.check_rounded,
                              size: 14,
                              color: theme.colorScheme.onPrimary,
                            )
                          : null,
                    ),
                  )
                else if (entry.task.favorite)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.star_rounded,
                        size: 13,
                        color: Colors.amber,
                      ),
                    ),
                  ),
                if (hasBeforeCompare && !selectionMode)
                  Positioned(
                    bottom: 6,
                    right: 6,
                    child: Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.58),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Icon(
                        Icons.compare_rounded,
                        size: 12,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
