import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../state/services_provider.dart';

/// 统一渲染本地内容寻址仓库中的图片（自动适配 PNG/JPEG/WebP/GIF 与 SVG）：
/// 1. 优先同步 O(1) 命中 ImageStore 路径缓存，零 FutureBuilder / 磁盘 stat 抖动；
/// 2. 支持 `memCacheWidth` 硬件/底层按需降采样解码（大幅降低大图列表内存占用与滑动解码耗时）。
class StoredImageView extends ConsumerStatefulWidget {
  final String imageId;
  final BoxFit fit;
  final double? width;
  final double? height;
  final BorderRadius? borderRadius;
  /// 目标内存解码宽度（像素）；缩略图场景建议 160–420，避免把 12MP 原图全尺寸解进内存造成卡顿
  final int? memCacheWidth;
  final FilterQuality filterQuality;

  const StoredImageView({
    super.key,
    required this.imageId,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.borderRadius,
    this.memCacheWidth,
    this.filterQuality = FilterQuality.low,
  });

  @override
  ConsumerState<StoredImageView> createState() => _StoredImageViewState();
}

class _StoredImageViewState extends ConsumerState<StoredImageView> {
  String? _resolvedPath;
  bool _resolving = false;

  @override
  void initState() {
    super.initState();
    _resolveSyncOrAsync();
  }

  @override
  void didUpdateWidget(covariant StoredImageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageId != widget.imageId) {
      _resolvedPath = null;
      _resolveSyncOrAsync();
    } else if (_resolvedPath == null && !_resolving) {
      _resolveSyncOrAsync();
    }
  }

  void _resolveSyncOrAsync() {
    final store = ref.read(imageStoreProvider);
    final syncPath = store.getFilePathSync(widget.imageId);
    if (syncPath != null) {
      _resolvedPath = syncPath;
      _resolving = false;
      return;
    }
    _resolving = true;
    final targetId = widget.imageId;
    store.getFilePath(targetId).then((path) {
      if (!mounted || widget.imageId != targetId) return;
      setState(() {
        _resolvedPath = path;
        _resolving = false;
      });
    });
  }

  int? _effectiveCacheWidth(BuildContext context) {
    if (widget.memCacheWidth != null && widget.memCacheWidth! > 0) {
      return widget.memCacheWidth;
    }
    if (widget.width != null && widget.width!.isFinite && widget.width! > 0) {
      final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
      return (widget.width! * dpr).round().clamp(64, 1440);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final path = _resolvedPath;
    Widget child;
    if (path == null) {
      child = Container(
        width: widget.width,
        height: widget.height,
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: _resolving
            ? null
            : const Center(
                child: Icon(Icons.image_outlined, size: 24, color: Colors.grey),
              ),
      );
    } else if (path.toLowerCase().endsWith('.svg')) {
      child = SvgPicture.file(
        File(path),
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
      );
    } else {
      final cacheW = _effectiveCacheWidth(context);
      child = Image.file(
        File(path),
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        cacheWidth: cacheW,
        filterQuality: widget.filterQuality,
        gaplessPlayback: true,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => Container(
          width: widget.width,
          height: widget.height,
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: const Center(child: Icon(Icons.broken_image_outlined)),
        ),
      );
    }

    if (widget.borderRadius != null) {
      return ClipRRect(borderRadius: widget.borderRadius!, child: child);
    }
    return child;
  }
}
