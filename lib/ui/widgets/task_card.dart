import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/size_utils.dart';
import '../../models/task_models.dart';
import '../theme/app_theme.dart';
import 'stored_image_view.dart';

/// 极简纯色画廊任务卡片：无渐变干扰，焦点完全落在图片作品本身
class TaskCard extends ConsumerStatefulWidget {
  final TaskRecord task;
  final VoidCallback onTapImage;
  final VoidCallback onTapCard;
  final VoidCallback onToggleFavorite;
  final VoidCallback? onSaveToLibrary;
  final bool savedToLibrary;
  final VoidCallback onRetry;
  final VoidCallback onUseAsReference;
  final VoidCallback onDelete;
  final VoidCallback onCancel;
  final VoidCallback? onLongPress;
  final bool selectionMode;
  final bool selected;
  final bool alwaysShowRetry;
  final String? retryHint;

  const TaskCard({
    super.key,
    required this.task,
    required this.onTapImage,
    required this.onTapCard,
    required this.onToggleFavorite,
    this.onSaveToLibrary,
    this.savedToLibrary = false,
    required this.onRetry,
    required this.onUseAsReference,
    required this.onDelete,
    required this.onCancel,
    this.onLongPress,
    this.selectionMode = false,
    this.selected = false,
    this.alwaysShowRetry = false,
    this.retryHint,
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
    if (sec < 60) {
      return '${sec.toStringAsFixed(task.status == TaskStatus.running ? 0 : 1)}s';
    }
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
    final providerDot = AppTheme.providerColor(task.apiProvider);
    final isRunning = task.status == TaskStatus.running;
    final isError = task.status == TaskStatus.error;

    return RepaintBoundary(
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: widget.selected
              ? theme.colorScheme.primary
              : isRunning
                  ? theme.colorScheme.primary.withValues(alpha: 0.45)
                  : isError
                      ? theme.colorScheme.error.withValues(alpha: 0.45)
                      : theme.dividerColor,
          width: widget.selected ? 1.8 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: widget.selected
                ? theme.colorScheme.primary.withValues(alpha: 0.16)
                : Colors.black.withValues(
                    alpha: theme.brightness == Brightness.dark ? 0.22 : 0.05,
                  ),
            blurRadius: widget.selected ? 18 : 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onTapCard,
        onLongPress: widget.onLongPress,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                onTap: widget.selectionMode
                    ? widget.onTapCard
                    : (primaryId != null ? widget.onTapImage : widget.onTapCard),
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
                          memCacheWidth: 320,
                          borderRadius: BorderRadius.circular(16),
                        )
                      else
                        Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            color: theme.colorScheme.surfaceContainerHighest,
                          ),
                          child: Center(
                            child: isRunning
                                ? Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const SizedBox(
                                        width: 24,
                                        height: 24,
                                        child: CircularProgressIndicator(strokeWidth: 2.2),
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        widget.retryHint != null
                                            ? '自动重试中'
                                            : (task.asyncJob != null ? '队列绘制中' : '生成中'),
                                        style: theme.textTheme.labelSmall?.copyWith(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        _formatElapsed(),
                                        style: theme.textTheme.labelSmall?.copyWith(
                                          color: theme.colorScheme.onSurfaceVariant,
                                          fontFeatures: const [FontFeature.tabularFigures()],
                                        ),
                                      ),
                                    ],
                                  )
                                : Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.error_outline_rounded,
                                        color: theme.colorScheme.error,
                                        size: 28,
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        '生成失败',
                                        style: theme.textTheme.labelSmall?.copyWith(
                                          color: theme.colorScheme.error,
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                        ),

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
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),

                      if (task.outputImageIds.length > 1)
                        Positioned(
                          bottom: 6,
                          right: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(6),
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

                      if (isRunning && primaryId != null)
                        Positioned(
                          bottom: 6,
                          left: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.78),
                              borderRadius: BorderRadius.circular(6),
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
                                const SizedBox(width: 5),
                                Text(
                                  '预览 ${_formatElapsed()}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (widget.selectionMode)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: widget.selected
                                  ? theme.colorScheme.primary
                                  : Colors.black.withValues(alpha: 0.55),
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white, width: 1.6),
                            ),
                            child: widget.selected
                                ? Icon(
                                    Icons.check_rounded,
                                    size: 15,
                                    color: theme.colorScheme.onPrimary,
                                  )
                                : null,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),

              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 132),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            task.prompt,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              height: 1.4,
                              fontWeight: FontWeight.w500,
                              letterSpacing: -0.1,
                            ),
                          ),
                          const SizedBox(height: 6),
                          if (isRunning && widget.retryHint != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Text(
                                widget.retryHint!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: Colors.amber.shade400,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          if (isError && task.error != null)
                            Text(
                              task.error!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.error,
                                fontSize: 11.5,
                              ),
                            )
                          else
                            Wrap(
                              spacing: 5,
                              runSpacing: 4,
                              children: [
                                if (task.apiProfileName != null)
                                  _MetaPill(
                                    dotColor: providerDot,
                                    label: task.apiProfileName!,
                                  ),
                                if (task.apiModel != null)
                                  _MetaPill(
                                    icon: Icons.auto_awesome_outlined,
                                    label: task.apiModel!,
                                  ),
                                if (task.inputImageIds.isNotEmpty)
                                  _MetaPill(
                                    icon: Icons.attach_file_rounded,
                                    label: '${task.inputImageIds.length}参考',
                                  ),
                                if (task.status == TaskStatus.done && task.elapsedMs != null)
                                  _MetaPill(
                                    icon: Icons.timer_outlined,
                                    label: _formatElapsed(),
                                  ),
                              ],
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isRunning)
                                TextButton.icon(
                                  onPressed: widget.onCancel,
                                  icon: const Icon(Icons.stop_circle_outlined, size: 16),
                                  label: const Text('停止', style: TextStyle(fontSize: 12)),
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    foregroundColor: theme.colorScheme.error,
                                  ),
                                )
                              else ...[
                                if (task.outputImageIds.isNotEmpty &&
                                    widget.onSaveToLibrary != null)
                                  Padding(
                                    padding: const EdgeInsets.only(right: 2),
                                    child: IconButton(
                                      onPressed: widget.onSaveToLibrary,
                                      tooltip: widget.savedToLibrary
                                          ? '已存入资料库（点击管理/多存）'
                                          : '保存到资料库',
                                      visualDensity: VisualDensity.compact,
                                      iconSize: 18,
                                      padding: const EdgeInsets.all(5),
                                      constraints: const BoxConstraints(
                                        minWidth: 32,
                                        minHeight: 32,
                                      ),
                                      style: IconButton.styleFrom(
                                        tapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                        backgroundColor: const Color(0xFF3B82F6)
                                            .withValues(
                                          alpha:
                                              widget.savedToLibrary ? 0.22 : 0.14,
                                        ),
                                        foregroundColor: theme.brightness ==
                                                Brightness.dark
                                            ? const Color(0xFF60A5FA)
                                            : const Color(0xFF2563EB),
                                      ),
                                      icon: Icon(
                                        widget.savedToLibrary
                                            ? Icons.library_add_check_rounded
                                            : Icons.library_add_outlined,
                                      ),
                                    ),
                                  ),
                                _ActionIcon(
                                  icon: task.favorite
                                      ? Icons.star_rounded
                                      : Icons.star_outline_rounded,
                                  color: task.favorite ? const Color(0xFFF59E0B) : null,
                                  tooltip: '收藏',
                                  onTap: widget.onToggleFavorite,
                                ),
                                if (isError || widget.alwaysShowRetry)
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
                        ),
                      ),
                    ],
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

class _MetaPill extends StatelessWidget {
  final IconData? icon;
  final Color? dotColor;
  final String label;

  const _MetaPill({this.icon, this.dotColor, required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      constraints: const BoxConstraints(maxWidth: 132),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: theme.dividerColor.withValues(alpha: 0.6),
          width: 0.6,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dotColor != null) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
            ),
            const SizedBox(width: 4),
          ] else if (icon != null) ...[
            Icon(icon, size: 11, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 3),
          ],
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
      padding: const EdgeInsets.all(5),
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Icon(icon, color: color ?? Theme.of(context).colorScheme.onSurfaceVariant),
    );
  }
}
