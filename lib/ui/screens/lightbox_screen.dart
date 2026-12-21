import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:share_plus/share_plus.dart';
import 'package:uuid/uuid.dart';

import '../../domain/image_utils.dart';
import '../../models/task_models.dart';
import '../../services/gallery_saver_service.dart';
import '../../services/image_clipboard_service.dart';
import '../../state/reference_assets_controller.dart';
import '../../state/services_provider.dart';
import '../widgets/app_toast.dart';
import '../widgets/before_after_compare_view.dart';
import 'outpaint_editor_screen.dart';
import 'reference_assets_sheet.dart';

/// 对比候选图项（原图 / 抠图原图 / 同组其他图）
class LightboxCompareCandidate {
  final String imageId;
  final String label;

  const LightboxCompareCandidate({
    required this.imageId,
    required this.label,
  });
}

/// 全屏图片灯箱（支持双指缩放、滑动切换、前后滑动对比 Before/After、可视化扩图、保存相册、图床直链与发送参考图）
class LightboxScreen extends ConsumerStatefulWidget {
  final List<String> imageIds;
  final int initialIndex;
  final String? title;
  final List<TaskRecord>? taskList;
  final int? initialTaskIndex;
  final List<LightboxCompareCandidate>? compareCandidates;
  final bool initialCompareMode;

  /// 资产库预览模式：与 [imageIds] 一一对应的资产 ID 列表。
  /// 传入后顶部会显示「设为参考资产 / 取消参考」快捷操作，并隐藏无关的对比与入库入口。
  final List<String>? referenceAssetIds;

  const LightboxScreen({
    super.key,
    required this.imageIds,
    this.initialIndex = 0,
    this.title,
    this.taskList,
    this.initialTaskIndex,
    this.compareCandidates,
    this.initialCompareMode = false,
    this.referenceAssetIds,
  });

  bool get isLibraryPreview => referenceAssetIds != null;

  /// 根据任务自动提取可供前后对比的候选图列表
  static List<LightboxCompareCandidate> candidatesForTask(
    TaskRecord task, {
    String? excludeImageId,
  }) {
    final out = <LightboxCompareCandidate>[];
    final seen = <String>{?excludeImageId};
    for (var i = 0; i < task.inputImageIds.length; i++) {
      final id = task.inputImageIds[i];
      if (seen.add(id)) {
        out.add(
          LightboxCompareCandidate(
            imageId: id,
            label: task.inputImageIds.length == 1 ? '参考原图' : '参考图 ${i + 1}',
          ),
        );
      }
    }
    for (var i = 0; i < task.transparentOriginalImages.length; i++) {
      final id = task.transparentOriginalImages[i];
      if (seen.add(id)) {
        out.add(
          LightboxCompareCandidate(
            imageId: id,
            label: task.transparentOriginalImages.length == 1
                ? '去背原图'
                : '去背原图 ${i + 1}',
          ),
        );
      }
    }
    for (var i = 0; i < task.outputImageIds.length; i++) {
      final id = task.outputImageIds[i];
      if (seen.add(id)) {
        out.add(
          LightboxCompareCandidate(
            imageId: id,
            label: '同组图 ${i + 1}',
          ),
        );
      }
    }
    return out;
  }

  @override
  ConsumerState<LightboxScreen> createState() => _LightboxScreenState();
}

class _LightboxScreenState extends ConsumerState<LightboxScreen> {
  static const _uuid = Uuid();
  late PageController _pageController;
  late List<String> _imageIds;
  late int _currentIndex;
  String? _title;
  int _taskIndex = -1;
  bool _saving = false;
  bool _uploading = false;
  bool _compareMode = false;
  bool _verticalSplit = false;
  int _compareCandidateIdx = 0;

  @override
  void initState() {
    super.initState();
    _imageIds = widget.imageIds;
    _title = widget.title;
    _taskIndex = widget.initialTaskIndex ?? -1;
    _currentIndex =
        widget.initialIndex.clamp(0, (_imageIds.length - 1).clamp(0, 9999));
    _pageController = PageController(initialPage: _currentIndex);
    _compareMode = widget.initialCompareMode && _activeCandidates.isNotEmpty;
  }

  TaskRecord? get _currentTask {
    final list = widget.taskList;
    if (list == null || _taskIndex < 0 || _taskIndex >= list.length) return null;
    return list[_taskIndex];
  }

  List<LightboxCompareCandidate> get _activeCandidates {
    if (widget.isLibraryPreview) return const [];
    final currentId = _imageIds.isNotEmpty ? _currentImageId : null;
    final task = _currentTask;
    if (task != null) {
      return LightboxScreen.candidatesForTask(task, excludeImageId: currentId);
    }
    final explicit = widget.compareCandidates;
    if (explicit != null && explicit.isNotEmpty) {
      return explicit.where((c) => c.imageId != currentId).toList();
    }
    if (_imageIds.length > 1) {
      return [
        for (var i = 0; i < _imageIds.length; i++)
          if (_imageIds[i] != currentId)
            LightboxCompareCandidate(
              imageId: _imageIds[i],
              label: '图片 ${i + 1}',
            ),
      ];
    }
    return const [];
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
      _compareCandidateIdx = 0;
      if (_compareMode && _activeCandidates.isEmpty) {
        _compareMode = false;
      }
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
      final path =
          await ref.read(imageStoreProvider).getFilePath(_currentImageId);
      if (path == null) throw Exception('本地图片文件不存在');
      if (path.toLowerCase().endsWith('.svg')) {
        if (GallerySaverService.isDesktop) {
          final saved = await GallerySaverService.exportFile(
            File(path),
            mimeType: 'image/svg+xml',
          );
          if (mounted && saved != null) {
            AppToast.success(
              context,
              'SVG 已导出',
              actionLabel: '打开文件夹',
              onAction: () => GallerySaverService.revealInFileManager(saved),
            );
          }
        } else {
          await _shareCurrent();
        }
        return;
      }
      final savedPath =
          await GallerySaverService.saveImage(path, album: 'AIDrawPlayground');
      if (mounted) {
        AppToast.success(
          context,
          '已保存到${GallerySaverService.saveDestinationLabel} (Pictures/AIDrawPlayground)',
          actionLabel: GallerySaverService.isDesktop ? '打开文件夹' : null,
          onAction: GallerySaverService.isDesktop
              ? () => GallerySaverService.revealInFileManager(savedPath)
              : null,
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, '保存失败：$e');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _revealCurrentInFileManager() async {
    final path =
        await ref.read(imageStoreProvider).getFilePath(_currentImageId);
    if (path == null) return;
    final ok = await GallerySaverService.revealInFileManager(path);
    if (!ok && mounted) {
      AppToast.info(context, '无法在文件管理器中打开此文件');
    }
  }

  void _stepPrevious() {
    if (_currentIndex > 0) {
      _pageController.previousPage(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    } else if (_taskIndex > 0) {
      _switchToTask(_taskIndex - 1);
    }
  }

  void _stepNext() {
    if (_currentIndex < _imageIds.length - 1) {
      _pageController.nextPage(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    } else if (widget.taskList != null &&
        _taskIndex >= 0 &&
        _taskIndex < widget.taskList!.length - 1) {
      _switchToTask(_taskIndex + 1);
    }
  }

  Future<void> _shareCurrent() async {
    final path =
        await ref.read(imageStoreProvider).getFilePath(_currentImageId);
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
    final settings = ref.read(settingsProvider);
    final cfg = settings.imageHost;
    if (!settings.isImageHostConfigured) {
      AppToast.info(context, '请先在「设置 → 图床直链上传」中启用并配置图床');
      return;
    }
    setState(() => _uploading = true);
    try {
      final bytes =
          await ref.read(imageStoreProvider).readBytes(_currentImageId);
      if (bytes == null) throw Exception('本地图片不存在');
      final url = await ref.read(imageHostServiceProvider).uploadImage(
            config: cfg,
            bytes: bytes,
            mimeType: ImageUtils.detectMimeFromBytes(bytes),
            cloudSync: settings.cloudSync,
            checkSyncedLibraryFirst: true,
            syncedLibraryImageId: _currentImageId,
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
    final path =
        await ref.read(imageStoreProvider).getFilePath(_currentImageId);
    final ok = path != null && await ImageClipboardService.copyImageFile(path);
    if (!mounted) return;
    if (ok) {
      AppToast.success(context, '图片已复制到剪贴板', icon: Icons.copy_rounded);
    } else {
      AppToast.info(context, '当前平台暂不支持直接复制图片到剪贴板');
    }
  }

  Future<void> _useAsReference() async {
    final bytes =
        await ref.read(imageStoreProvider).readBytes(_currentImageId);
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

  Future<void> _saveToAssetLibrary() async {
    if (widget.isLibraryPreview) return;
    final saved = await ReferenceAssetsSheet.showSaveAssetDialog(
      context,
      ref,
      storedImageId: _currentImageId,
      suggestedName: (_title ?? '').trim().isNotEmpty
          ? (_title!.trim().length > 20
              ? _title!.trim().substring(0, 20)
              : _title!.trim())
          : '画廊作品',
    );
    if (saved != null && mounted) {
      AppToast.success(context, '已存入资产库：${saved.name}');
    }
  }

  Future<void> _openOutpaint() async {
    final bytes =
        await ref.read(imageStoreProvider).readBytes(_currentImageId);
    if (bytes == null || !mounted) return;
    final res = await Navigator.of(context).push<OutpaintExportResult>(
      MaterialPageRoute(
        builder: (_) => OutpaintEditorScreen(baseImageBytes: bytes),
      ),
    );
    if (res == null || !mounted) return;
    ref.read(composerProvider.notifier).addInputImage(
          InputImageDraft(
            id: _uuid.v4(),
            bytes: res.expandedImagePng,
            mimeType: 'image/png',
            maskPngBytes: res.maskPng,
          ),
        );
    if (res.suggestedAspectRatio != null) {
      final curParams = ref.read(composerProvider).params;
      ref.read(composerProvider.notifier).updateParams(
            curParams.copyWith(aspectRatio: res.suggestedAspectRatio),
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
      '已生成扩图画布与遮罩 (${res.width}×${res.height}) 并填入输入框',
      icon: Icons.open_in_full_rounded,
    );
    Navigator.of(context).pop();
  }

  String? get _currentReferenceAssetId {
    final ids = widget.referenceAssetIds;
    if (ids == null || _currentIndex < 0 || _currentIndex >= ids.length) {
      return null;
    }
    return ids[_currentIndex];
  }

  @override
  Widget build(BuildContext context) {
    final store = ref.watch(imageStoreProvider);
    final referenceAssetsState =
        widget.isLibraryPreview ? ref.watch(referenceAssetsProvider) : null;
    final currentAssetId = _currentReferenceAssetId;
    final currentAsset = currentAssetId == null
        ? null
        : referenceAssetsState?.assetById(currentAssetId);
    final candidates = _activeCandidates;
    final safeCandIdx = candidates.isEmpty
        ? 0
        : _compareCandidateIdx.clamp(0, candidates.length - 1);

    final wideScreen = MediaQuery.sizeOf(context).width >= 760;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft): _stepPrevious,
        const SingleActivator(LogicalKeyboardKey.arrowRight): _stepNext,
        const SingleActivator(LogicalKeyboardKey.keyC): () {
          if (candidates.isNotEmpty) {
            setState(() => _compareMode = !_compareMode);
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyC, control: true):
            _copyCurrentToClipboard,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black.withValues(alpha: 0.72),
        foregroundColor: Colors.white,
        title: Text(
          _compareMode
              ? '前后对比'
              : (_imageIds.length > 1
                  ? '${_currentIndex + 1} / ${_imageIds.length}'
                  : '图片预览'),
          style: const TextStyle(color: Colors.white, fontSize: 16),
        ),
        actions: [
          if (_currentReferenceAssetId != null && currentAsset != null)
            IconButton(
              onPressed: () => ref
                  .read(referenceAssetsProvider.notifier)
                  .toggleSelectedAsReference(_currentReferenceAssetId!),
              tooltip: currentAsset.selectedAsReference
                  ? '取消参考资产'
                  : '设为参考资产',
              icon: Icon(
                currentAsset.selectedAsReference
                    ? Icons.bookmark_added_rounded
                    : Icons.bookmark_add_outlined,
                color: currentAsset.selectedAsReference
                    ? Colors.amberAccent
                    : Colors.white,
              ),
            ),
          if (candidates.isNotEmpty)
            IconButton(
              onPressed: () => setState(() => _compareMode = !_compareMode),
              tooltip: _compareMode ? '退出前后对比' : '前后滑动对比',
              icon: Icon(
                Icons.compare_rounded,
                color: _compareMode ? Colors.amberAccent : Colors.white,
              ),
            ),
          if (_compareMode)
            IconButton(
              onPressed: () =>
                  setState(() => _verticalSplit = !_verticalSplit),
              tooltip: _verticalSplit ? '切换左右对比' : '切换上下对比',
              icon: Icon(
                _verticalSplit
                    ? Icons.swap_vert_rounded
                    : Icons.swap_horiz_rounded,
              ),
            ),
          IconButton(
            onPressed: _useAsReference,
            tooltip: '设为参考图',
            icon: const Icon(Icons.add_photo_alternate_outlined),
          ),
          IconButton(
            onPressed: _saving ? null : _saveToGallery,
            tooltip: GallerySaverService.isDesktop ? '保存到图片文件夹' : '保存到相册',
            icon: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.download_rounded),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
            onSelected: (val) {
              if (val == 'outpaint') _openOutpaint();
              if (val == 'asset') _saveToAssetLibrary();
              if (val == 'copy') _copyCurrentToClipboard();
              if (val == 'reveal') _revealCurrentInFileManager();
              if (val == 'upload') _uploadToImageHost();
              if (val == 'share') _shareCurrent();
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'outpaint',
                child: ListTile(
                  dense: true,
                  leading: Icon(Icons.open_in_full_rounded),
                  title: Text('可视化扩图 (Outpaint)'),
                ),
              ),
              if (!widget.isLibraryPreview)
                const PopupMenuItem(
                  value: 'asset',
                  child: ListTile(
                    dense: true,
                    leading: Icon(Icons.collections_bookmark_outlined),
                    title: Text('存入角色 / 风格资产库'),
                  ),
                ),
              const PopupMenuItem(
                value: 'copy',
                child: ListTile(
                  dense: true,
                  leading: Icon(Icons.copy_rounded),
                  title: Text('复制图片到剪贴板'),
                ),
              ),
              if (GallerySaverService.isDesktop)
                const PopupMenuItem(
                  value: 'reveal',
                  child: ListTile(
                    dense: true,
                    leading: Icon(Icons.folder_open_rounded),
                    title: Text('在文件夹中显示'),
                  ),
                ),
              PopupMenuItem(
                value: 'upload',
                enabled: !_uploading,
                child: ListTile(
                  dense: true,
                  leading: const Icon(Icons.cloud_upload_outlined),
                  title: Text(_uploading ? '上传图床中…' : '上传图床并复制直链'),
                ),
              ),
              if (!GallerySaverService.isDesktop)
                const PopupMenuItem(
                  value: 'share',
                  child: ListTile(
                    dense: true,
                    leading: Icon(Icons.share_rounded),
                    title: Text('系统分享'),
                  ),
                ),
            ],
          ),
        ],
      ),
      body: _compareMode && candidates.isNotEmpty
          ? FutureBuilder<List<String?>>(
              key: ValueKey(
                  'cmp:${candidates[safeCandIdx].imageId}:$_currentImageId'),
              future: Future.wait([
                store.getFilePath(candidates[safeCandIdx].imageId),
                store.getFilePath(_currentImageId),
              ]),
              builder: (context, snapshot) {
                final paths = snapshot.data;
                if (paths == null) {
                  return const Center(child: CircularProgressIndicator());
                }
                final beforePath = paths[0];
                final afterPath = paths[1];
                if (beforePath == null || afterPath == null) {
                  return const Center(
                    child: Text(
                      '对比图片文件不存在',
                      style: TextStyle(color: Colors.white70),
                    ),
                  );
                }
                return Column(
                  children: [
                    Expanded(
                      child: BeforeAfterCompareView(
                        beforePath: beforePath,
                        afterPath: afterPath,
                        beforeLabel: candidates[safeCandIdx].label,
                        afterLabel: _imageIds.length > 1
                            ? '当前图 ${_currentIndex + 1}'
                            : '生成结果',
                        vertical: _verticalSplit,
                      ),
                    ),
                    if (candidates.length > 1)
                      Container(
                        height: 44,
                        color: Colors.black.withValues(alpha: 0.8),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: candidates.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (_, idx) {
                            final selected = idx == safeCandIdx;
                            return ChoiceChip(
                              label: Text(
                                candidates[idx].label,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: selected ? Colors.black : Colors.white,
                                ),
                              ),
                              selected: selected,
                              selectedColor: Colors.white,
                              backgroundColor: const Color(0xFF222228),
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  setState(() => _compareCandidateIdx = idx),
                            );
                          },
                        ),
                      ),
                  ],
                );
              },
            )
          : FutureBuilder<List<String?>>(
              key: ValueKey('$_taskIndex:${_imageIds.join(",")}'),
              future: Future.wait(_imageIds.map(store.getFilePath)),
              builder: (context, snapshot) {
                final paths = snapshot.data;
                if (paths == null) {
                  return const Center(child: CircularProgressIndicator());
                }
                return Stack(
                  children: [
                    PhotoViewGallery.builder(
                      pageController: _pageController,
                      itemCount: paths.length,
                      onPageChanged: (i) => setState(() {
                        _currentIndex = i;
                        _compareCandidateIdx = 0;
                      }),
                      builder: (context, index) {
                        final path = paths[index];
                        if (path == null) {
                          return PhotoViewGalleryPageOptions.customChild(
                            child: const Center(
                              child: Icon(Icons.broken_image_outlined,
                                  color: Colors.white54, size: 48),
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
                    ),
                    if (wideScreen && paths.length > 1) ...[
                      if (_currentIndex > 0)
                        Positioned(
                          left: 16,
                          top: 0,
                          bottom: 0,
                          child: Center(
                            child: IconButton.filled(
                              style: IconButton.styleFrom(
                                backgroundColor:
                                    Colors.black.withValues(alpha: 0.55),
                                foregroundColor: Colors.white,
                              ),
                              tooltip: '上一张 (←)',
                              onPressed: _stepPrevious,
                              icon: const Icon(Icons.chevron_left_rounded, size: 28),
                            ),
                          ),
                        ),
                      if (_currentIndex < paths.length - 1)
                        Positioned(
                          right: 16,
                          top: 0,
                          bottom: 0,
                          child: Center(
                            child: IconButton.filled(
                              style: IconButton.styleFrom(
                                backgroundColor:
                                    Colors.black.withValues(alpha: 0.55),
                                foregroundColor: Colors.white,
                              ),
                              tooltip: '下一张 (→)',
                              onPressed: _stepNext,
                              icon: const Icon(Icons.chevron_right_rounded, size: 28),
                            ),
                          ),
                        ),
                    ],
                  ],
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
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Row(
                  children: [
                    TextButton.icon(
                      style:
                          TextButton.styleFrom(foregroundColor: Colors.white),
                      onPressed: _taskIndex > 0
                          ? () => _switchToTask(_taskIndex - 1)
                          : null,
                      icon: const Icon(Icons.chevron_left_rounded, size: 18),
                      label:
                          const Text('上一任务', maxLines: 1, softWrap: false),
                    ),
                    Expanded(
                      child: Text(
                        '任务 ${_taskIndex + 1} / ${widget.taskList!.length}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 12),
                      ),
                    ),
                    TextButton.icon(
                      style:
                          TextButton.styleFrom(foregroundColor: Colors.white),
                      onPressed: _taskIndex < widget.taskList!.length - 1
                          ? () => _switchToTask(_taskIndex + 1)
                          : null,
                      icon: const Icon(Icons.chevron_right_rounded, size: 18),
                      label:
                          const Text('下一任务', maxLines: 1, softWrap: false),
                    ),
                  ],
                ),
              ),
            )
          : null,
        ),
      ),
    );
  }
}
