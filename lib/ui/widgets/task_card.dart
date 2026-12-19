import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/size_utils.dart';
import '../../models/task_models.dart';
import '../theme/app_theme.dart';
import 'stored_image_view.dart';

/// 现代化画廊任务卡片：精致缩略图、渐变运行态描边、服务商色标与快捷操作条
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
    final accent = AppTheme.providerColor(task.apiProvider);
    final isRunning = task.status == TaskStatus.running;
    final isError = task.status == TaskStatus.error;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isRunning
              ? AppTheme.brandIndigo.withValues(alpha: 0.65)
              : isError
                  ? theme.colorScheme.error.withValues(alpha: 0.45)
                  : theme.dividerColor,
          width: isRunning ? 1.3 : 1,
        ),
        boxShadow: theme.brightness == Brightness.dark
            ? [
                if (isRunning)
                  BoxShadow(
                    color: AppTheme.brandIndigo.withValues(alpha: 0.18),
                    blurRadius: 16,
                    spreadRadius: -2,
                  ),
              ]
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onTapCard,
        child: Padding(
          padding: const EdgeInsets.all(11),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 左侧艺术缩略图区
              GestureDetector(
                onTap: primaryId != null ? widget.onTapImage : widget.onTapCard,
                child: SizedBox(
                  width: 134,
                  height: 134,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (primaryId != null)
                        Hero(
                          tag: 'task-img-${task.id}-$primaryId',
                          child: StoredImageView(
                            imageId: primaryId,
                            fit: BoxFit.cover,
                            borderRadius: BorderRadius.circular(14),
                          ),
                        )
                      else
                        Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            gradient: isRunning
                                ? LinearGradient(
                                    colors: [
                                      AppTheme.brandIndigo.withValues(alpha: 0.16),
                                      AppTheme.brandViolet.withValues(alpha: 0.12),
                                    ],
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                  )
                                : null,
                            color: isRunning
                                ? null
                                : theme.colorScheme.surfaceContainerHighest,
                          ),
                          child: Center(
                            child: isRunning
                                ? Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const SizedBox(
                                        width: 28,
                                        height: 28,
                                        child: CircularProgressIndicator(strokeWidth: 2.6),
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        task.asyncJob != null ? '队列绘制中' : '生成中',
                                        style: theme.textTheme.labelSmall?.copyWith(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        _formatElapsed(),
                                        style: theme.textTheme.labelSmall?.copyWith(
                                          color: theme.colorScheme.primary,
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
                                        size: 30,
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

                      // 尺寸比例玻璃角标
                      if (dims != null)
                        Positioned(
                          top: 6,
                          left: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.66),
                              borderRadius: BorderRadius.circular(7),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.14),
                                width: 0.5,
                              ),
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

                      // 多图计数角标
                      if (task.outputImageIds.length > 1)
                        Positioned(
                          bottom: 6,
                          right: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.collections_outlined,
                                    size: 11, color: Colors.white),
                                const SizedBox(width: 3),
                                Text(
                                  '${task.outputImageIds.length}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),

                      // 流式中间图状态角标
                      if (isRunning && primaryId != null)
                        Positioned(
                          bottom: 6,
                          left: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                            decoration: BoxDecoration(
                              gradient: AppTheme.buttonGradient,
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
                                const SizedBox(width: 5),
                                Text(
                                  '流式 ${_formatElapsed()}',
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
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),

              // 右侧提示词 + 元数据胶囊 + 操作图标
              Expanded(
                child: SizedBox(
                  height: 134,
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
                      if (isError && task.error != null)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.errorContainer.withValues(alpha: 0.35),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Text(
                            task.error!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.error,
                              fontSize: 11,
                            ),
                          ),
                        )
                      else
                        Wrap(
                          spacing: 5,
                          runSpacing: 4,
                          children: [
                            if (task.apiProfileName != null)
                              _MetaPill(
                                dotColor: accent,
                                label: task.apiProfileName!,
                              ),
                            if (task.apiModel != null)
                              _MetaPill(
                                icon: Icons.auto_awesome_rounded,
                                label: task.apiModel!,
                              ),
                            if (task.status == TaskStatus.done && task.elapsedMs != null)
                              _MetaPill(
                                icon: Icons.bolt_rounded,
                                label: _formatElapsed(),
                              ),
                          ],
                        ),
                      const Spacer(),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (isRunning)
                            FilledButton.tonalIcon(
                              onPressed: widget.onCancel,
                              icon: const Icon(Icons.stop_rounded, size: 16),
                              label: const Text('停止', style: TextStyle(fontSize: 12)),
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                foregroundColor: theme.colorScheme.error,
                                padding: const EdgeInsets.symmetric(horizontal: 10),
                              ),
                            )
                          else ...[
                            _ActionIcon(
                              icon: task.favorite
                                  ? Icons.star_rounded
                                  : Icons.star_outline_rounded,
                              color: task.favorite ? const Color(0xFFFBBF24) : null,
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
                                icon: Icons.auto_fix_high_rounded,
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
  final IconData? icon;
  final Color? dotColor;
  final String label;

  const _MetaPill({this.icon, this.dotColor, required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      constraints: const BoxConstraints(maxWidth: 132),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(7),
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
      padding: const EdgeInsets.all(6),
      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
      icon: Icon(icon, color: color ?? Theme.of(context).colorScheme.onSurfaceVariant),
    );
  }
}
