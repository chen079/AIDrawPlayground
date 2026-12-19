import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/size_utils.dart';
import '../../models/task_models.dart';
import 'stored_image_view.dart';

/// 参考参考项目移动端卡片布局：左侧圆角缩略图 + 尺寸比例徽标，右侧提示词、配置/模型标签与快捷操作
class TaskCard extends ConsumerStatefulWidget {
  final TaskRecord task;
  final VoidCallback onTapImage;
  final VoidCallback onTapCard;
  final VoidCallback onToggleFavorite;
  final VoidCallback onRetry;
  final VoidCallback onUseAsReference;
  final VoidCallback onDelete;
  final VoidCallback onCancel;

  const TaskCard({
    super.key,
    required this.task,
    required this.onTapImage,
    required this.onTapCard,
    required this.onToggleFavorite,
    required this.onRetry,
    required this.onUseAsReference,
    required this.onDelete,
    required this.onCancel,
  });

  @override
  ConsumerState<TaskCard> createState() => _TaskCardState();
}

class _TaskCardState extends ConsumerState<TaskCard> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant TaskCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.task.status != widget.task.status) {
      _syncTicker();
    }
  }

  void _syncTicker() {
    _ticker?.cancel();
    if (widget.task.status == TaskStatus.running) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  String _formatElapsed() {
    final task = widget.task;
    final ms = task.status == TaskStatus.running
        ? (DateTime.now().millisecondsSinceEpoch - (task.startedAt ?? task.createdAt))
        : (task.elapsedMs ?? 0);
    final sec = (ms / 1000).clamp(0, 86400);
    if (sec < 60) return '${sec.toStringAsFixed(task.status == TaskStatus.running ? 0 : 1)}s';
    final m = sec ~/ 60;
    final s = (sec % 60).floor().toString().padLeft(2, '0');
    return '${m}m${s}s';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final task = widget.task;
    final primaryId = task.primaryImageId;
    final dims = primaryId != null ? task.imageDimensions[primaryId] : null;
    final ratioLabel = dims != null
        ? SizeUtils.formatAspectRatioBadge(dims.width, dims.height)
        : null;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onTapCard,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 左侧图片/进度预览区
              GestureDetector(
                onTap: primaryId != null ? widget.onTapImage : widget.onTapCard,
                child: SizedBox(
                  width: 132,
                  height: 132,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (primaryId != null)
                        StoredImageView(
                          imageId: primaryId,
                          fit: BoxFit.cover,
                          borderRadius: BorderRadius.circular(12),
                        )
                      else
                        Container(
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Center(
                            child: task.status == TaskStatus.running
                                ? Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const SizedBox(
                                        width: 26,
                                        height: 26,
                                        child: CircularProgressIndicator(strokeWidth: 2.5),
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        _formatElapsed(),
                                        style: theme.textTheme.labelSmall,
                                      ),
                                    ],
                                  )
                                : Icon(
                                    Icons.error_outline_rounded,
                                    color: theme.colorScheme.error,
                                    size: 32,
                                  ),
                          ),
                        ),

                      // 尺寸比例角标
                      if (dims != null)
                        Positioned(
                          top: 6,
                          left: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.68),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '${ratioLabel ?? ''} ${dims.width}×${dims.height}'.trim(),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),

                      // 多图数量角标
                      if (task.outputImageIds.length > 1)
                        Positioned(
                          bottom: 6,
                          right: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '${task.outputImageIds.length} 张',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),

                      // 流式预览进行中叠加层
                      if (task.status == TaskStatus.running && primaryId != null)
                        Positioned(
                          bottom: 6,
                          left: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primary.withValues(alpha: 0.88),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const SizedBox(
                                  width: 10,
                                  height: 10,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.8,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '预览 ${_formatElapsed()}',
                                  style: const TextStyle(color: Colors.white, fontSize: 10),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),

              // 右侧信息与操作
              Expanded(
                child: SizedBox(
                  height: 132,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        task.prompt,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          height: 1.35,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 6),
                      if (task.status == TaskStatus.error && task.error != null)
                        Text(
                          task.error!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        )
                      else
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            if (task.apiProfileName != null)
                              _MetaPill(
                                icon: Icons.code_rounded,
                                label: task.apiProfileName!,
                              ),
                            if (task.apiModel != null)
                              _MetaPill(
                                icon: Icons.auto_awesome_rounded,
                                label: task.apiModel!,
                              ),
                            if (task.status == TaskStatus.done && task.elapsedMs != null)
                              _MetaPill(
                                icon: Icons.timer_outlined,
                                label: _formatElapsed(),
                              ),
                          ],
                        ),
                      const Spacer(),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (task.status == TaskStatus.running)
                            TextButton.icon(
                              onPressed: widget.onCancel,
                              icon: const Icon(Icons.stop_circle_outlined, size: 16),
                              label: const Text('停止'),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                foregroundColor: theme.colorScheme.error,
                              ),
                            )
                          else ...[
                            _ActionIcon(
                              icon: task.favorite
                                  ? Icons.star_rounded
                                  : Icons.star_outline_rounded,
                              color: task.favorite ? Colors.amber : null,
                              tooltip: '收藏',
                              onTap: widget.onToggleFavorite,
                            ),
                            _ActionIcon(
                              icon: Icons.replay_rounded,
                              tooltip: '重试生成',
                              onTap: widget.onRetry,
                            ),
                            if (task.outputImageIds.isNotEmpty)
                              _ActionIcon(
                                icon: Icons.edit_note_rounded,
                                tooltip: '作为参考图编辑',
                                onTap: widget.onUseAsReference,
                              ),
                            _ActionIcon(
                              icon: Icons.delete_outline_rounded,
                              tooltip: '删除',
                              onTap: widget.onDelete,
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MetaPill extends StatelessWidget {
  final IconData icon;
  final String label;

  const _MetaPill({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      constraints: const BoxConstraints(maxWidth: 130),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(fontSize: 10.5),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionIcon extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final Color? color;
  final VoidCallback onTap;

  const _ActionIcon({
    required this.icon,
    required this.tooltip,
    this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onTap,
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      iconSize: 19,
      padding: const EdgeInsets.all(6),
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      icon: Icon(icon, color: color ?? Theme.of(context).colorScheme.onSurfaceVariant),
    );
  }
}
