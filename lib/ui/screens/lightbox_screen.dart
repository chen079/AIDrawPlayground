import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:gal/gal.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:share_plus/share_plus.dart';

import '../../domain/image_utils.dart';
import '../../models/task_models.dart';
import '../../services/image_clipboard_service.dart';
import '../../state/services_provider.dart';
import '../widgets/app_toast.dart';

/// 全屏图片灯箱（基于 photo_view 实现双指缩放、滑动切换、跨任务切换、保存到相册、系统分享与发送至参考图）
class LightboxScreen extends ConsumerStatefulWidget {
  final List<String> imageIds;
  final int initialIndex;
  final String? title;
  final List<TaskRecord>? taskList;
  final int? initialTaskIndex;

  const LightboxScreen({
    super.key,
    required this.imageIds,
    this.initialIndex = 0,
    this.title,
    this.taskList,
    this.initialTaskIndex,
  });

  @override
  ConsumerState<LightboxScreen> createState() => _LightboxScreenState();
}

class _LightboxScreenState extends ConsumerState<LightboxScreen> {
  late PageController _pageController;
  late List<String> _imageIds;
  late int _currentIndex;
  String? _title;
  int _taskIndex = -1;
  bool _saving = false;
  bool _uploading = false;

  @override
  void initState() {
    super.initState();
    _imageIds = widget.imageIds;
    _title = widget.title;
    _taskIndex = widget.initialTaskIndex ?? -1;
    _currentIndex = widget.initialIndex.clamp(0, (_imageIds.length - 1).clamp(0, 9999));
    _pageController = PageController(initialPage: _currentIndex);
  }

  void _switchToTask(int nextIdx) {
    final list = widget.taskList;
    if (list == null || nextIdx < 0 || nextIdx >= list.length) return;
    final nextTask = list[nextIdx];
    final nextIds = nextTask.outputImageIds.isNotEmpty
        ? nextTask.outputImageIds
        : [
            if (nextTask.partialPreviewImageId != null)
              nextTask.partialPreviewImageId!,
          ];
    if (nextIds.isEmpty) return;
    setState(() {
      _taskIndex = nextIdx;
      _imageIds = nextIds;
      _title = nextTask.prompt;
      _currentIndex = 0;
      _pageController.dispose();
      _pageController = PageController(initialPage: 0);
    });
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  String get _currentImageId => _imageIds[_currentIndex];

  Future<void> _saveToGallery() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final path = await ref.read(imageStoreProvider).getFilePath(_currentImageId);
      if (path == null) throw Exception('本地图片文件不存在');
      if (path.toLowerCase().endsWith('.svg')) {
        await _shareCurrent();
        return;
      }
      await Gal.putImage(path, album: 'AIDrawPlayground');
      if (mounted) {
        AppToast.success(context, '已保存到相册 (Pictures/AIDrawPlayground)');
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, '保存失败：$e');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _shareCurrent() async {
    final path = await ref.read(imageStoreProvider).getFilePath(_currentImageId);
    if (path == null) return;
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(path)],
        text: _title,
      ),
    );
  }

  Future<void> _uploadToImageHost() async {
    if (_uploading) return;
    final cfg = ref.read(settingsProvider).imageHost;
    if (!cfg.isConfigured) {
      AppToast.info(context, '请先在「设置 → 图床直链上传」中启用并配置图床');
      return;
    }
    setState(() => _uploading = true);
    try {
      final bytes = await ref.read(imageStoreProvider).readBytes(_currentImageId);
      if (bytes == null) throw Exception('本地图片不存在');
      final url = await ref.read(imageHostServiceProvider).uploadImage(
            config: cfg,
            bytes: bytes,
            mimeType: ImageUtils.detectMimeFromBytes(bytes),
          );
      await Clipboard.setData(ClipboardData(text: url));
      if (mounted) {
        AppToast.success(context, '已上传图床并复制直链');
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, '上传图床失败：$e');
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _copyCurrentToClipboard() async {
    final path = await ref.read(imageStoreProvider).getFilePath(_currentImageId);
    final ok = path != null && await ImageClipboardService.copyImageFile(path);
    if (!mounted) return;
    if (ok) {
      AppToast.success(context, '图片已复制到剪贴板', icon: Icons.copy_rounded);
    } else {
      AppToast.info(context, '当前平台暂不支持直接复制图片到剪贴板');
    }
  }

  Future<void> _useAsReference() async {
    final bytes = await ref.read(imageStoreProvider).readBytes(_currentImageId);
    if (bytes == null) return;
    ref.read(composerProvider.notifier).addInputImage(
          InputImageDraft(
            id: _currentImageId,
            bytes: bytes,
            mimeType: ImageUtils.detectMimeFromBytes(bytes),
          ),
        );
    ref.read(composerProvider.notifier).setExpanded(true);
    if (mounted) {
      AppToast.success(
        context,
        '已添加到参考图列表',
        icon: Icons.add_photo_alternate_outlined,
      );
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = ref.watch(imageStoreProvider);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black.withValues(alpha: 0.7),
        foregroundColor: Colors.white,
        title: Text(
          _imageIds.length > 1
              ? '${_currentIndex + 1} / ${_imageIds.length}'
              : '图片预览',
          style: const TextStyle(color: Colors.white, fontSize: 16),
        ),
        actions: [
          IconButton(
            onPressed: _copyCurrentToClipboard,
            tooltip: '复制图片到剪贴板',
            icon: const Icon(Icons.copy_rounded, size: 20),
          ),
          IconButton(
            onPressed: _uploading ? null : _uploadToImageHost,
            tooltip: '上传图床复制直链',
            icon: _uploading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.cloud_upload_outlined),
          ),
          IconButton(
            onPressed: _useAsReference,
            tooltip: '设为参考图',
            icon: const Icon(Icons.add_photo_alternate_outlined),
          ),
          IconButton(
            onPressed: _saving ? null : _saveToGallery,
            tooltip: '保存到相册',
            icon: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.download_rounded),
          ),
          IconButton(
            onPressed: _shareCurrent,
            tooltip: '分享',
            icon: const Icon(Icons.share_rounded),
          ),
        ],
      ),
      body: FutureBuilder<List<String?>>(
        key: ValueKey('$_taskIndex:${_imageIds.join(",")}'),
        future: Future.wait(_imageIds.map(store.getFilePath)),
        builder: (context, snapshot) {
          final paths = snapshot.data;
          if (paths == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return PhotoViewGallery.builder(
            pageController: _pageController,
            itemCount: paths.length,
            onPageChanged: (i) => setState(() => _currentIndex = i),
            builder: (context, index) {
              final path = paths[index];
              if (path == null) {
                return PhotoViewGalleryPageOptions.customChild(
                  child: const Center(
                    child: Icon(Icons.broken_image_outlined, color: Colors.white54, size: 48),
                  ),
                );
              }
              if (path.toLowerCase().endsWith('.svg')) {
                return PhotoViewGalleryPageOptions.customChild(
                  child: Center(
                    child: Container(
                      color: Colors.white,
                      padding: const EdgeInsets.all(16),
                      child: SvgPicture.file(File(path)),
                    ),
                  ),
                );
              }
              return PhotoViewGalleryPageOptions(
                imageProvider: FileImage(File(path)),
                minScale: PhotoViewComputedScale.contained,
                maxScale: PhotoViewComputedScale.covered * 4.0,
              );
            },
          );
        },
      ),
      bottomNavigationBar: (widget.taskList != null &&
              widget.taskList!.length > 1 &&
              _taskIndex >= 0)
          ? SafeArea(
              top: false,
              child: Container(
                color: Colors.black.withValues(alpha: 0.78),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Row(
                  children: [
                    TextButton.icon(
                      style: TextButton.styleFrom(foregroundColor: Colors.white),
                      onPressed: _taskIndex > 0 ? () => _switchToTask(_taskIndex - 1) : null,
                      icon: const Icon(Icons.chevron_left_rounded, size: 18),
                      label: const Text('上一任务', maxLines: 1, softWrap: false),
                    ),
                    Expanded(
                      child: Text(
                        '任务 ${_taskIndex + 1} / ${widget.taskList!.length}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white70, fontSize: 12),
                      ),
                    ),
                    TextButton.icon(
                      style: TextButton.styleFrom(foregroundColor: Colors.white),
                      onPressed: _taskIndex < widget.taskList!.length - 1
                          ? () => _switchToTask(_taskIndex + 1)
                          : null,
                      icon: const Icon(Icons.chevron_right_rounded, size: 18),
                      label: const Text('下一任务', maxLines: 1, softWrap: false),
                    ),
                  ],
                ),
              ),
            )
          : null,
    );
  }
}
