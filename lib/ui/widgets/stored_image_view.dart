import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../state/services_provider.dart';

/// 统一渲染本地内容寻址仓库中的图片（自动适配 PNG/JPEG/WebP/GIF 与 SVG）
class StoredImageView extends ConsumerWidget {
  final String imageId;
  final BoxFit fit;
  final double? width;
  final double? height;
  final BorderRadius? borderRadius;

  const StoredImageView({
    super.key,
    required this.imageId,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.borderRadius,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final store = ref.watch(imageStoreProvider);
    return FutureBuilder<String?>(
      future: store.getFilePath(imageId),
      builder: (context, snapshot) {
        final path = snapshot.data;
        Widget child;
        if (path == null) {
          child = Container(
            width: width,
            height: height,
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: const Center(
              child: Icon(Icons.image_outlined, size: 28, color: Colors.grey),
            ),
          );
        } else if (path.toLowerCase().endsWith('.svg')) {
          child = SvgPicture.file(
            File(path),
            width: width,
            height: height,
            fit: fit,
          );
        } else {
          child = Image.file(
            File(path),
            width: width,
            height: height,
            fit: fit,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => Container(
              width: width,
              height: height,
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: const Center(child: Icon(Icons.broken_image_outlined)),
            ),
          );
        }

        if (borderRadius != null) {
          return ClipRRect(borderRadius: borderRadius!, child: child);
        }
        return child;
      },
    );
  }
}
