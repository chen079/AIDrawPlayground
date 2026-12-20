import 'dart:typed_data';
import 'package:flutter/material.dart';

import '../../models/task_models.dart';
import '../widgets/confirm_dialog.dart';

/// 参考图坐标评论标注编辑器（参考 gpt_image_playground 的 CommentMarks / SketchCommentLayer）：
/// 点击图片任意位置即可添加带编号的修改评论点，发送给模型时自动附带相对坐标修改指令。
class CommentEditorScreen extends StatefulWidget {
  final Uint8List imageBytes;
  final List<ImageComment> initialComments;

  const CommentEditorScreen({
    super.key,
    required this.imageBytes,
    this.initialComments = const [],
  });

  @override
  State<CommentEditorScreen> createState() => _CommentEditorScreenState();
}

class _CommentEditorScreenState extends State<CommentEditorScreen> {
  late List<ImageComment> _comments;

  @override
  void initState() {
    super.initState();
    _comments = List<ImageComment>.from(widget.initialComments);
  }

  Future<void> _addOrEditComment({
    int? editIndex,
    double? x,
    double? y,
  }) async {
    final existing = editIndex != null ? _comments[editIndex] : null;
    final ctrl = TextEditingController(text: existing?.text ?? '');
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(editIndex != null ? '编辑标注 #${editIndex + 1}' : '添加坐标修改标注'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 3,
          decoration: const InputDecoration(
            hintText: '描述这一处的修改要求，例如：把帽子换成红色贝雷帽',
          ),
        ),
        actions: [
          if (editIndex != null)
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(ctx).colorScheme.error,
              ),
              onPressed: () => Navigator.of(ctx).pop('delete'),
              child: const Text('删除'),
            ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop('save'),
            child: const Text('确定'),
          ),
        ],
      ),
    );

    final text = ctrl.text.trim();
    ctrl.dispose();

    if (!mounted || action == null) return;
    if (action == 'delete' && editIndex != null) {
      setState(() => _comments.removeAt(editIndex));
      return;
    }
    if (action == 'save' && text.isNotEmpty) {
      setState(() {
        if (editIndex != null) {
          _comments[editIndex] = _comments[editIndex].copyWith(text: text);
        } else {
          _comments.add(
            ImageComment(
              x: (x ?? 0.5).clamp(0.0, 1.0),
              y: (y ?? 0.5).clamp(0.0, 1.0),
              text: text,
            ),
          );
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text('评论点标注 (${_comments.length})'),
        actions: [
          if (_comments.isNotEmpty)
            IconButton(
              tooltip: '清空全部标注',
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: () async {
                final ok = await ConfirmDialog.show(
                  context,
                  title: '清空标注',
                  content: '确定清空这张参考图上的全部 ${_comments.length} 条评论标注吗？',
                  confirmLabel: '清空',
                  destructive: true,
                );
                if (ok && mounted) setState(() => _comments.clear());
              },
            ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_comments),
            child: const Text('保存', maxLines: 1, softWrap: false),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            color: theme.colorScheme.surfaceContainerHighest,
            child: Text(
              '点击图片任意位置添加修改点，点击已有编号圆点可编辑或删除。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: LayoutBuilder(
                  builder: (_, constraints) {
                    return GestureDetector(
                      onTapUp: (details) {
                        final box = context.findRenderObject() as RenderBox?;
                        if (box == null) return;
                      },
                      child: _CommentCanvas(
                        imageBytes: widget.imageBytes,
                        comments: _comments,
                        onTapPoint: (nx, ny) => _addOrEditComment(x: nx, y: ny),
                        onTapPin: (idx) => _addOrEditComment(editIndex: idx),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
          if (_comments.isNotEmpty)
            Container(
              constraints: const BoxConstraints(maxHeight: 168),
              decoration: BoxDecoration(
                color: theme.cardColor,
                border: Border(top: BorderSide(color: theme.dividerColor)),
              ),
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                itemCount: _comments.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, idx) {
                  final c = _comments[idx];
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      radius: 12,
                      backgroundColor: theme.colorScheme.primary,
                      child: Text(
                        '${idx + 1}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: theme.colorScheme.onPrimary,
                        ),
                      ),
                    ),
                    title: Text(c.text, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      '位置 (${(c.x * 100).round()}%, ${(c.y * 100).round()}%)',
                      style: const TextStyle(fontSize: 11),
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.edit_outlined, size: 17),
                      onPressed: () => _addOrEditComment(editIndex: idx),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _CommentCanvas extends StatelessWidget {
  final Uint8List imageBytes;
  final List<ImageComment> comments;
  final void Function(double nx, double ny) onTapPoint;
  final void Function(int index) onTapPin;

  const _CommentCanvas({
    required this.imageBytes,
    required this.comments,
    required this.onTapPoint,
    required this.onTapPin,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (ctx, _) {
        return IntrinsicWidth(
          child: IntrinsicHeight(
            child: Builder(
              builder: (innerCtx) => GestureDetector(
                onTapUp: (details) {
                  final box = innerCtx.findRenderObject() as RenderBox?;
                  if (box == null || box.size.width <= 0 || box.size.height <= 0) {
                    return;
                  }
                  final nx = (details.localPosition.dx / box.size.width).clamp(0.0, 1.0);
                  final ny = (details.localPosition.dy / box.size.height).clamp(0.0, 1.0);
                  onTapPoint(nx, ny);
                },
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.memory(imageBytes, fit: BoxFit.contain),
                    ),
                    Positioned.fill(
                      child: LayoutBuilder(
                        builder: (_, imgConstraints) {
                          return Stack(
                            clipBehavior: Clip.none,
                            children: [
                              for (var i = 0; i < comments.length; i++)
                                Positioned(
                                  left: comments[i].x * imgConstraints.maxWidth - 13,
                                  top: comments[i].y * imgConstraints.maxHeight - 13,
                                  child: GestureDetector(
                                    onTap: () => onTapPin(i),
                                    child: Container(
                                      width: 26,
                                      height: 26,
                                      decoration: BoxDecoration(
                                        color: theme.colorScheme.primary,
                                        shape: BoxShape.circle,
                                        border: Border.all(color: Colors.white, width: 2),
                                        boxShadow: const [
                                          BoxShadow(
                                            color: Colors.black54,
                                            blurRadius: 6,
                                            offset: Offset(0, 2),
                                          ),
                                        ],
                                      ),
                                      alignment: Alignment.center,
                                      child: Text(
                                        '${i + 1}',
                                        style: TextStyle(
                                          color: theme.colorScheme.onPrimary,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
