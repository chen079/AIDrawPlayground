import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../domain/image_utils.dart';
import '../../domain/size_utils.dart';
import '../../models/reference_asset.dart';
import '../../models/task_models.dart';
import '../../services/gallery_saver_service.dart';
import '../../services/image_clipboard_service.dart';
import '../../state/services_provider.dart';
import '../../state/tasks_controller.dart';
import '../widgets/app_toast.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/stored_image_view.dart';
import 'lightbox_screen.dart';
import 'outpaint_editor_screen.dart';
import 'reference_assets_sheet.dart';

/// 任务详情弹窗：展示多张结果图（支持单图删除）、实际参数差异高亮、跨任务切换、改写提示词、搜索来源与收藏夹归类
class TaskDetailSheet extends ConsumerStatefulWidget {
  final String taskId;
  final List<String>? navigationTaskIds;

  const TaskDetailSheet({
    super.key,
    required this.taskId,
    this.navigationTaskIds,
  });

  static Future<void> show(
    BuildContext context,
    String taskId, {
    List<String>? navigationTaskIds,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 920),
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.86,
        minChildSize: 0.45,
        maxChildSize: 0.96,
        builder: (_, controller) => _TaskDetailHost(
          initialTaskId: taskId,
          navigationTaskIds: navigationTaskIds,
          scrollController: controller,
        ),
      ),
    );
  }

  @override
  ConsumerState<TaskDetailSheet> createState() => _TaskDetailSheetState();
}

class _TaskDetailSheetState extends ConsumerState<TaskDetailSheet> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _TaskDetailHost(
      initialTaskId: widget.taskId,
      navigationTaskIds: widget.navigationTaskIds,
      scrollController: _controller,
    );
  }
}

class _TaskDetailHost extends ConsumerStatefulWidget {
  final String initialTaskId;
  final List<String>? navigationTaskIds;
  final ScrollController scrollController;

  const _TaskDetailHost({
    required this.initialTaskId,
    this.navigationTaskIds,
    required this.scrollController,
  });

  @override
  ConsumerState<_TaskDetailHost> createState() => _TaskDetailHostState();
}

class _TaskDetailHostState extends ConsumerState<_TaskDetailHost> {
  late String _currentTaskId;

  @override
  void initState() {
    super.initState();
    _currentTaskId = widget.initialTaskId;
  }

  @override
  Widget build(BuildContext context) {
    final tasksState = ref.watch(tasksProvider);
    final navIds = (widget.navigationTaskIds ??
            tasksState.filteredTasks.map((t) => t.id).toList())
        .where((id) => tasksState.tasks.any((t) => t.id == id))
        .toList();
    final navIdx = navIds.indexOf(_currentTaskId);

    return Column(
      children: [
        Expanded(
          child: _TaskDetailContent(
            taskId: _currentTaskId,
            scrollController: widget.scrollController,
          ),
        ),
        if (navIds.length > 1 && navIdx >= 0)
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                border: Border(
                  top: BorderSide(color: Theme.of(context).dividerColor),
                ),
              ),
              child: Row(
                children: [
                  TextButton.icon(
                    onPressed: navIdx > 0
                        ? () => setState(() => _currentTaskId = navIds[navIdx - 1])
                        : null,
                    icon: const Icon(Icons.chevron_left_rounded, size: 18),
                    label: const Text('上一任务', maxLines: 1, softWrap: false),
                  ),
                  Expanded(
                    child: Text(
                      '${navIdx + 1} / ${navIds.length}',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: navIdx < navIds.length - 1
                        ? () => setState(() => _currentTaskId = navIds[navIdx + 1])
                        : null,
                    icon: const Icon(Icons.chevron_right_rounded, size: 18),
                    label: const Text('下一任务', maxLines: 1, softWrap: false),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _TaskDetailContent extends ConsumerWidget {
  final String taskId;
  final ScrollController scrollController;

  const _TaskDetailContent({
    required this.taskId,
    required this.scrollController,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasksState = ref.watch(tasksProvider);
    final task = tasksState.tasks.where((t) => t.id == taskId).firstOrNull;
    if (task == null) {
      return const Center(child: Text('任务已删除'));
    }

    final theme = Theme.of(context);
    final timeStr = DateFormat('yyyy-MM-dd HH:mm:ss')
        .format(DateTime.fromMillisecondsSinceEpoch(task.createdAt));

    return ListView(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: [
        Center(
          child: Container(
            width: 38,
            height: 4,
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
        Row(
          children: [
            Expanded(
              child: Text(
                '任务详情',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: () => ref.read(tasksProvider.notifier).toggleFavorite(task.id),
              icon: Icon(
                task.favorite ? Icons.star_rounded : Icons.star_outline_rounded,
                color: task.favorite ? Colors.amber : null,
              ),
            ),
            if (task.outputImageIds.isNotEmpty &&
                LightboxScreen.candidatesForTask(
                  task,
                  excludeImageId: task.outputImageIds.first,
                ).isNotEmpty)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '前后滑动对比',
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => LightboxScreen(
                        imageIds: task.outputImageIds,
                        initialIndex: 0,
                        title: task.prompt,
                        compareCandidates: LightboxScreen.candidatesForTask(
                          task,
                          excludeImageId: task.outputImageIds.first,
                        ),
                        initialCompareMode: true,
                      ),
                    ),
                  );
                },
                icon: const Icon(Icons.compare_rounded, size: 20),
              ),
            if (task.outputImageIds.isNotEmpty)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '可视化扩图',
                onPressed: () async {
                  final bytes = await ref
                      .read(imageStoreProvider)
                      .readBytes(task.outputImageIds.first);
                  if (bytes == null || !context.mounted) return;
                  final res = await Navigator.of(context).push<OutpaintExportResult>(
                    MaterialPageRoute(
                      builder: (_) => OutpaintEditorScreen(baseImageBytes: bytes),
                    ),
                  );
                  if (res == null || !context.mounted) return;
                  ref.read(composerProvider.notifier).addInputImage(
                        InputImageDraft(
                          id: 'outpaint_${DateTime.now().millisecondsSinceEpoch}',
                          bytes: res.expandedImagePng,
                          mimeType: 'image/png',
                          maskPngBytes: res.maskPng,
                        ),
                      );
                  if (res.suggestedAspectRatio != null) {
                    final cur = ref.read(composerProvider).params;
                    ref.read(composerProvider.notifier).updateParams(
                          cur.copyWith(aspectRatio: res.suggestedAspectRatio),
                        );
                  }
                  if (ref.read(composerProvider).prompt.trim().isEmpty) {
                    ref.read(composerProvider.notifier).setPrompt(
                          '自然无缝地向外扩展画面边缘，保持原图风格、光影与透视完全一致',
                        );
                  }
                  ref.read(composerProvider.notifier).setExpanded(true);
                  AppToast.success(
                    context,
                    '已生成扩图画布与遮罩 (${res.width}×${res.height})',
                    icon: Icons.open_in_full_rounded,
                  );
                  Navigator.of(context).pop();
                },
                icon: const Icon(Icons.open_in_full_rounded, size: 19),
              ),
            if (task.outputImageIds.isNotEmpty)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '存入角色 / 风格资产库',
                onPressed: () async {
                  final saved = await ReferenceAssetsSheet.showSaveAssetDialog(
                    context,
                    ref,
                    storedImageId: task.outputImageIds.first,
                    suggestedName: task.prompt.trim().length > 18
                        ? task.prompt.trim().substring(0, 18)
                        : task.prompt.trim(),
                  );
                  if (saved != null && context.mounted) {
                    AppToast.success(context, '已存入资产库：${saved.name}');
                  }
                },
                icon: const Icon(Icons.collections_bookmark_outlined, size: 19),
              ),
            if (task.outputImageIds.isNotEmpty)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '复制图片到剪贴板',
                onPressed: () async {
                  final path = await ref
                      .read(imageStoreProvider)
                      .getFilePath(task.outputImageIds.first);
                  final ok = path != null &&
                      await ImageClipboardService.copyImageFile(path);
                  if (context.mounted) {
                    if (ok) {
                      AppToast.success(context, '图片已复制到剪贴板',
                          icon: Icons.copy_rounded);
                    } else {
                      AppToast.info(context, '当前平台暂不支持直接复制图片到剪贴板');
                    }
                  }
                },
                icon: const Icon(Icons.copy_rounded, size: 20),
              ),
            if (task.outputImageIds.isNotEmpty)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: GallerySaverService.isDesktop ? '保存到图片文件夹' : '全部保存到相册',
                onPressed: () => _saveAll(context, ref, task),
                icon: const Icon(Icons.download_rounded),
              ),
            if (task.outputImageIds.isNotEmpty && !GallerySaverService.isDesktop)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '分享',
                onPressed: () => _shareAll(ref, task),
                icon: const Icon(Icons.share_rounded),
              ),
            if (task.outputImageIds.isNotEmpty && GallerySaverService.isDesktop)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '在文件夹中显示',
                onPressed: () async {
                  final path = await ref
                      .read(imageStoreProvider)
                      .getFilePath(task.outputImageIds.first);
                  if (path != null) {
                    await GallerySaverService.revealInFileManager(path);
                  }
                },
                icon: const Icon(Icons.folder_open_rounded),
              ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: '删除任务',
              onPressed: () async {
                final confirmed = await ConfirmDialog.show(
                  context,
                  title: '删除任务',
                  content: '确定删除这条生成记录及其独享图片吗？删除后无法恢复。',
                  confirmLabel: '删除',
                  destructive: true,
                );
                if (confirmed) {
                  await ref.read(tasksProvider.notifier).deleteTask(task.id);
                  if (context.mounted) {
                    AppToast.success(context, '已删除任务');
                    Navigator.of(context).pop();
                  }
                }
              },
              icon: Icon(
                Icons.delete_outline_rounded,
                color: theme.colorScheme.error,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),

        // 生成结果图网格
        if (task.outputImageIds.isNotEmpty)
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: task.outputImageIds.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: task.outputImageIds.length == 1 ? 1 : 2,
              crossAxisSpacing: 8,
              mainAxisSpacing: 8,
              childAspectRatio: 1,
            ),
            itemBuilder: (context, idx) {
              final imgId = task.outputImageIds[idx];
              final dims = task.imageDimensions[imgId];
              return GestureDetector(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => LightboxScreen(
                      imageIds: task.outputImageIds,
                      initialIndex: idx,
                      title: task.prompt,
                      compareCandidates: LightboxScreen.candidatesForTask(
                        task,
                        excludeImageId: imgId,
                      ),
                    ),
                  ),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    StoredImageView(
                      imageId: imgId,
                      fit: BoxFit.cover,
                      memCacheWidth: task.outputImageIds.length == 1 ? 880 : 440,
                      filterQuality: FilterQuality.medium,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    if (dims != null)
                      Positioned(
                        top: 8,
                        left: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '${SizeUtils.formatAspectRatioBadge(dims.width, dims.height)}  ${dims.width}×${dims.height}',
                            style: const TextStyle(color: Colors.white, fontSize: 11),
                          ),
                        ),
                      ),
                    if (task.outputImageIds.length > 1)
                      Positioned(
                        top: 6,
                        right: 6,
                        child: GestureDetector(
                          onTap: () async {
                            final ok = await ConfirmDialog.show(
                              context,
                              title: '删除此张结果图',
                              content: '确定从该任务中删除第 ${idx + 1} 张图片吗？其余结果图会保留。',
                              confirmLabel: '删除',
                              destructive: true,
                            );
                            if (!ok) return;
                            await ref
                                .read(tasksProvider.notifier)
                                .deleteSingleOutputImage(task.id, imgId);
                            if (context.mounted) {
                              AppToast.success(context, '已删除该结果图');
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.all(5),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.72),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.delete_outline_rounded,
                              size: 15,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),

        // 本地去背前原图对照/下载
        if (task.transparentOriginalImages.isNotEmpty) ...[
          const SizedBox(height: 12),
          const _SectionHeader(title: '本地去背前原图'),
          SizedBox(
            height: 76,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: task.transparentOriginalImages.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, idx) {
                final origId = task.transparentOriginalImages[idx];
                return GestureDetector(
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => LightboxScreen(
                        imageIds: task.transparentOriginalImages,
                        initialIndex: idx,
                        title: '${task.prompt} (原图)',
                      ),
                    ),
                  ),
                  child: Stack(
                    children: [
                      StoredImageView(
                        imageId: origId,
                        width: 76,
                        height: 76,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      Positioned(
                        bottom: 3,
                        left: 3,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 4, vertical: 1),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            '原图',
                            style: TextStyle(color: Colors.white, fontSize: 9),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],

        // 流式生成失败时保留的中间步骤图
        if (task.status == TaskStatus.error &&
            task.streamPartialImageIds.isNotEmpty) ...[
          const SizedBox(height: 12),
          _SectionHeader(
            title: '流式中间步骤图 (${task.streamPartialImageIds.length})',
          ),
          SizedBox(
            height: 76,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: task.streamPartialImageIds.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, idx) => GestureDetector(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => LightboxScreen(
                      imageIds: task.streamPartialImageIds,
                      initialIndex: idx,
                      title: '流式中间图',
                    ),
                  ),
                ),
                child: StoredImageView(
                  imageId: task.streamPartialImageIds[idx],
                  width: 76,
                  height: 76,
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
        ],

        // 下载失败的远端结果（支持单独重试下载或复制直链）
        if (task.remoteOutputs.isNotEmpty) ...[
          const SizedBox(height: 12),
          const _SectionHeader(title: '未下载成功的远端图片'),
          for (final remote in task.remoteOutputs)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: theme.dividerColor),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    remote.url,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                  ),
                  if (remote.downloadError != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      remote.downloadError!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: remote.url));
                          AppToast.success(context, '已复制结果链接');
                        },
                        icon: const Icon(Icons.link_rounded, size: 15),
                        label: const Text('复制链接'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () async {
                          try {
                            await ref
                                .read(tasksProvider.notifier)
                                .retryRemoteOutputDownload(
                                  task.id,
                                  remote.requestIndex,
                                );
                            if (context.mounted) {
                              AppToast.success(context, '远端图片下载成功');
                            }
                          } catch (e) {
                            if (context.mounted) {
                              AppToast.error(context, '下载失败：$e');
                            }
                          }
                        },
                        icon: const Icon(Icons.refresh_rounded, size: 15),
                        label: const Text('重试下载'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],

        // 原始链接与接口原始响应排障工具条
        if (task.rawImageUrls.isNotEmpty ||
            (task.rawResponsePayload?.isNotEmpty ?? false) ||
            (task.rawErrorPayload?.isNotEmpty ?? false)) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (task.rawImageUrls.isNotEmpty)
                ActionChip(
                  avatar: const Icon(Icons.link_rounded, size: 15),
                  label: Text('原始图片链接 (${task.rawImageUrls.length})'),
                  onPressed: () => _showRawTextDialog(
                    context,
                    title: '原始图片链接 (${task.rawImageUrls.length})',
                    content: task.rawImageUrls.join('\n'),
                  ),
                ),
              if ((task.rawResponsePayload?.isNotEmpty ?? false) ||
                  (task.rawErrorPayload?.isNotEmpty ?? false))
                ActionChip(
                  avatar: const Icon(Icons.code_rounded, size: 15),
                  label: const Text('查看接口原始响应'),
                  onPressed: () => _showRawTextDialog(
                    context,
                    title: '接口原始响应 JSON',
                    content: task.rawResponsePayload?.isNotEmpty == true
                        ? task.rawResponsePayload!
                        : task.rawErrorPayload!,
                  ),
                ),
            ],
          ),
        ],

        if (task.status == TaskStatus.error && task.error != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: theme.colorScheme.error.withValues(alpha: 0.4)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '错误信息',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.error,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                SelectableText(task.error!, style: theme.textTheme.bodySmall),
                if (task.rawErrorPayload != null && task.rawErrorPayload!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text('查看原始接口响应', style: TextStyle(fontSize: 12)),
                    children: [
                      SelectableText(
                        task.rawErrorPayload!,
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],

        const SizedBox(height: 14),
        _SectionHeader(
          title: '提示词',
          trailing: TextButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: task.prompt));
              AppToast.success(context, '已复制提示词', icon: Icons.copy_rounded);
            },
            icon: const Icon(Icons.copy_rounded, size: 14),
            label: const Text('复制', maxLines: 1, softWrap: false),
          ),
        ),
        SelectableText(task.prompt, style: theme.textTheme.bodyMedium),

        // 改写后的提示词
        if (task.revisedPrompts.any((e) => e != null && e.trim().isNotEmpty)) ...[
          const SizedBox(height: 12),
          const _SectionHeader(title: '模型改写提示词'),
          for (final rp in task.revisedPrompts.whereType<String>().where((e) => e.trim().isNotEmpty))
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: SelectableText(
                rp,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],

        // 参考图预览
        if (task.inputImageIds.isNotEmpty) ...[
          const SizedBox(height: 12),
          const _SectionHeader(title: '输入参考图'),
          SizedBox(
            height: 76,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: task.inputImageIds.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, idx) => GestureDetector(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => LightboxScreen(
                      imageIds: task.inputImageIds,
                      initialIndex: idx,
                    ),
                  ),
                ),
                child: StoredImageView(
                  imageId: task.inputImageIds[idx],
                  width: 76,
                  height: 76,
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
        ],

        // 参数明细（对比 actualParams 与请求值，存在差异时高亮提示）
        const SizedBox(height: 14),
        const _SectionHeader(title: '生成参数'),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            _ParamBadge('配置', task.apiProfileName ?? '-'),
            _ParamBadge('模型', task.apiModel ?? '-'),
            _ParamBadge(
              '尺寸',
              task.params.aspectRatio ?? task.params.size,
              actualValue: task.actualParams?['size']?.toString(),
            ),
            if (task.params.resolution != null) _ParamBadge('分辨率', task.params.resolution!),
            if (task.params.quality != 'auto' || task.actualParams?['quality'] != null)
              _ParamBadge(
                '质量',
                task.params.quality,
                actualValue: task.actualParams?['quality']?.toString(),
              ),
            if (task.params.n > 1) _ParamBadge('数量', '${task.params.n}'),
            _ParamBadge(
              '格式',
              task.params.outputFormat.toUpperCase(),
              actualValue: task.actualParams?['output_format']?.toString().toUpperCase(),
            ),
            if (task.params.background != 'auto')
              _ParamBadge(
                '背景',
                task.params.background == 'transparent' ? '透明' : '不透明',
              ),
            if (task.params.moderation != 'auto' ||
                task.actualParams?['moderation'] != null)
              _ParamBadge(
                '审核',
                task.params.moderation == 'low' ? '宽松 (low)' : task.params.moderation,
                actualValue: task.actualParams?['moderation']?.toString(),
              ),
            if (task.params.safetyTolerance != null)
              _ParamBadge('安全容忍度', task.params.safetyTolerance!),
            if (task.params.outputCompression != null)
              _ParamBadge('压缩率', '${task.params.outputCompression}%'),
            if (task.params.complexity != 'auto')
              _ParamBadge('复杂度', task.params.complexity),
            if (task.params.thinkingLevel != null && task.params.thinkingLevel != 'auto')
              _ParamBadge('思考', task.params.thinkingLevel!),
            if (task.params.outputFormat == 'gif')
              _ParamBadge('GIF', '${task.params.frameCount}帧 · ${task.params.frameDurationMs}ms'),
            if (task.params.googleSearch) const _ParamBadge('搜索', 'Google'),
            if (task.params.imageSearch) const _ParamBadge('图搜', '开启'),
            if (task.params.watermark != null)
              _ParamBadge('水印', task.params.watermark! ? '保留' : '去除'),
            if (task.elapsedMs != null)
              _ParamBadge('耗时', '${(task.elapsedMs! / 1000).toStringAsFixed(1)}s'),
            _ParamBadge('时间', timeStr),
          ],
        ),

        // 收藏夹归类
        if (tasksState.collections.isNotEmpty) ...[
          const SizedBox(height: 14),
          const _SectionHeader(title: '收藏夹'),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final col in tasksState.collections)
                FilterChip(
                  label: Text(col.name),
                  selected: task.favoriteCollectionIds.contains(col.id),
                  onSelected: (_) => ref
                      .read(tasksProvider.notifier)
                      .toggleTaskCollection(task.id, col.id),
                ),
            ],
          ),
        ],

        // Google Search / Image Search 来源
        if (task.searchSources.isNotEmpty) ...[
          const SizedBox(height: 14),
          const _SectionHeader(title: '搜索来源 (Grounding)'),
          for (final src in task.searchSources)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.public_rounded, size: 18),
              title: Text(src.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(src.domain ?? src.uri, maxLines: 1),
              onTap: () => launchUrl(Uri.parse(src.uri), mode: LaunchMode.externalApplication),
            ),
        ],

        const SizedBox(height: 20),
        LayoutBuilder(
          builder: (context, constraints) {
            final textScale =
                MediaQuery.textScalerOf(context).scale(14.0) / 14.0;
            final effectiveWidth = constraints.maxWidth / textScale.clamp(1.0, 2.0);
            final hasOutput = task.outputImageIds.isNotEmpty;
            final compactPadding = const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 10,
            );

            Widget singleLineLabel(String text) => FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(text, maxLines: 1, softWrap: false),
                );

            final reuseBtn = OutlinedButton.icon(
              style: OutlinedButton.styleFrom(padding: compactPadding),
              onPressed: () async {
                final store = ref.read(imageStoreProvider);
                final drafts = <InputImageDraft>[];
                for (var i = 0; i < task.inputImageIds.length; i++) {
                  final imgId = task.inputImageIds[i];
                  final bytes = await store.readBytes(imgId);
                  if (bytes == null) continue;
                  Uint8List? mask;
                  Uint8List? markup;
                  if (i == 0 && task.maskImageId != null) {
                    mask = await store.readBytes(task.maskImageId!);
                  }
                  if (i == 0 && task.markupImageId != null) {
                    markup = await store.readBytes(task.markupImageId!);
                  }
                  final role = i < task.inputImageRoles.length
                      ? ReferenceImageRole.fromString(task.inputImageRoles[i])
                      : ReferenceImageRole.general;
                  final roleNote = i < task.inputImageRoleNotes.length &&
                          task.inputImageRoleNotes[i].isNotEmpty
                      ? task.inputImageRoleNotes[i]
                      : null;
                  drafts.add(
                    InputImageDraft(
                      id: imgId,
                      bytes: bytes,
                      mimeType: ImageUtils.detectMimeFromBytes(bytes),
                      maskPngBytes: mask,
                      markupPngBytes: markup,
                      role: role,
                      roleNote: roleNote,
                    ),
                  );
                }

                // 根据「临时复用任务 API 配置」开关决定临时覆盖还是切换全局默认配置
                final settings = ref.read(settingsProvider);
                final targetProfile = task.apiProfileId != null
                    ? settings.profileById(task.apiProfileId)
                    : null;
                final matchedModel = (targetProfile != null &&
                        task.apiModel != null &&
                        targetProfile.modelList.contains(task.apiModel))
                    ? task.apiModel
                    : null;

                if (settings.reuseTaskApiProfileTemporarily && targetProfile != null) {
                  ref.read(composerProvider.notifier).loadFromTask(
                        prompt: task.prompt,
                        params: task.params,
                        inputImages: drafts,
                        tempProfileId: targetProfile.id,
                        tempProfileName: targetProfile.name,
                        tempModel: matchedModel ?? targetProfile.activeModel,
                      );
                } else {
                  if (targetProfile != null) {
                    await ref.read(settingsProvider.notifier).selectProfile(
                          targetProfile.id,
                          model: matchedModel,
                        );
                  }
                  ref.read(composerProvider.notifier).loadFromTask(
                        prompt: task.prompt,
                        params: task.params,
                        inputImages: drafts,
                      );
                }
                if (context.mounted) {
                  AppToast.success(
                    context,
                    drafts.isNotEmpty
                        ? '已复用配置与 ${drafts.length} 张参考图'
                        : '已复用参数与提示词',
                  );
                  Navigator.of(context).pop();
                }
              },
              icon: const Icon(Icons.edit_rounded, size: 16),
              label: singleLineLabel('复用参数'),
            );

            final editBtn = OutlinedButton.icon(
              style: OutlinedButton.styleFrom(padding: compactPadding),
              onPressed: () async {
                final firstId = task.outputImageIds.first;
                final bytes = await ref.read(imageStoreProvider).readBytes(firstId);
                if (bytes != null) {
                  ref.read(composerProvider.notifier).addInputImage(
                        InputImageDraft(
                          id: firstId,
                          bytes: bytes,
                          mimeType: ImageUtils.detectMimeFromBytes(bytes),
                        ),
                      );
                  ref.read(composerProvider.notifier).setExpanded(true);
                }
                if (context.mounted) {
                  if (bytes != null) {
                    AppToast.success(
                      context,
                      '已添加到参考图列表',
                      icon: Icons.add_photo_alternate_outlined,
                    );
                  }
                  Navigator.of(context).pop();
                }
              },
              icon: const Icon(Icons.add_photo_alternate_outlined, size: 16),
              label: singleLineLabel('继续编辑'),
            );

            final retryBtn = FilledButton.icon(
              style: FilledButton.styleFrom(padding: compactPadding),
              onPressed: () {
                ref.read(tasksProvider.notifier).retryTask(task);
                Navigator.of(context).pop();
              },
              icon: const Icon(Icons.replay_rounded, size: 16),
              label: singleLineLabel('重新生成'),
            );

            // 窄屏或大字体模式下避免 3 个四字按钮同行挤压换行：次操作并排 + 主操作通栏
            if (hasOutput && effectiveWidth < 360) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: reuseBtn),
                      const SizedBox(width: 8),
                      Expanded(child: editBtn),
                    ],
                  ),
                  const SizedBox(height: 8),
                  retryBtn,
                ],
              );
            }

            return Row(
              children: [
                Expanded(child: reuseBtn),
                if (hasOutput) ...[
                  const SizedBox(width: 8),
                  Expanded(child: editBtn),
                ],
                const SizedBox(width: 8),
                Expanded(child: retryBtn),
              ],
            );
          },
        ),
      ],
    );
  }

  Future<void> _saveAll(BuildContext context, WidgetRef ref, TaskRecord task) async {
    final store = ref.read(imageStoreProvider);
    var saved = 0;
    String? lastSavedPath;
    for (final id in task.outputImageIds) {
      final path = await store.getFilePath(id);
      if (path != null && !path.toLowerCase().endsWith('.svg')) {
        try {
          lastSavedPath = await GallerySaverService.saveImage(
            path,
            album: 'AIDrawPlayground',
          );
          saved++;
        } catch (_) {}
      }
    }
    if (context.mounted) {
      AppToast.success(
        context,
        '已保存 $saved 张图片到${GallerySaverService.saveDestinationLabel}',
        actionLabel: (GallerySaverService.isDesktop && lastSavedPath != null)
            ? '打开文件夹'
            : null,
        onAction: (GallerySaverService.isDesktop && lastSavedPath != null)
            ? () => GallerySaverService.revealInFileManager(lastSavedPath!)
            : null,
      );
    }
  }

  Future<void> _shareAll(WidgetRef ref, TaskRecord task) async {
    final store = ref.read(imageStoreProvider);
    final files = <XFile>[];
    for (final id in task.outputImageIds) {
      final path = await store.getFilePath(id);
      if (path != null) files.add(XFile(path));
    }
    if (files.isEmpty) return;
    await SharePlus.instance.share(ShareParams(files: files, text: task.prompt));
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  final Widget? trailing;

  const _SectionHeader({required this.title, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          title,
          style: Theme.of(context).textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
        ),
        const Spacer(),
        ?trailing,
      ],
    );
  }
}

class _ParamBadge extends StatelessWidget {
  final String k;
  final String v;
  final String? actualValue;

  const _ParamBadge(this.k, this.v, {this.actualValue});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasDiff = actualValue != null &&
        actualValue!.trim().isNotEmpty &&
        actualValue!.trim().toLowerCase() != v.trim().toLowerCase() &&
        v.trim().toLowerCase() != 'auto';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: hasDiff
            ? Colors.amber.withValues(alpha: 0.16)
            : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(10),
        border: hasDiff ? Border.all(color: Colors.amber.withValues(alpha: 0.55)) : null,
      ),
      child: Text(
        hasDiff ? '$k: $v → $actualValue' : '$k: $v',
        style: theme.textTheme.labelSmall?.copyWith(
          color: hasDiff ? Colors.amber.shade700 : null,
          fontWeight: hasDiff ? FontWeight.w700 : null,
        ),
      ),
    );
  }
}

Future<void> _showRawTextDialog(
  BuildContext context, {
  required String title,
  required String content,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16),
            ),
          ),
          TextButton.icon(
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: content));
              AppToast.success(ctx, '已复制全部内容', icon: Icons.copy_rounded);
            },
            icon: const Icon(Icons.copy_rounded, size: 15),
            label: const Text('复制'),
          ),
        ],
      ),
      content: SizedBox(
        width: 440,
        height: 360,
        child: SingleChildScrollView(
          child: SelectableText(
            content,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, height: 1.45),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}
