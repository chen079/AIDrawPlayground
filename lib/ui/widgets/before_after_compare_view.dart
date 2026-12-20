import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// 交互式前后滑动对比视图（Before / After Split Slider）
/// 支持水平/垂直拖动分割线、双击回中，自动对齐两张图显示区域
class BeforeAfterCompareView extends StatefulWidget {
  final String beforePath;
  final String afterPath;
  final String beforeLabel;
  final String afterLabel;
  final bool vertical;

  const BeforeAfterCompareView({
    super.key,
    required this.beforePath,
    required this.afterPath,
    this.beforeLabel = '原图',
    this.afterLabel = '生成图',
    this.vertical = false,
  });

  @override
  State<BeforeAfterCompareView> createState() => _BeforeAfterCompareViewState();
}

class _BeforeAfterCompareViewState extends State<BeforeAfterCompareView> {
  double _ratio = 0.5;

  Widget _buildImage(String path) {
    if (path.toLowerCase().endsWith('.svg')) {
      return Center(
        child: Container(
          color: Colors.white,
          padding: const EdgeInsets.all(16),
          child: SvgPicture.file(File(path), fit: BoxFit.contain),
        ),
      );
    }
    return Image.file(
      File(path),
      fit: BoxFit.contain,
      width: double.infinity,
      height: double.infinity,
      gaplessPlayback: true,
    );
  }

  void _updateFromLocal(Offset pos, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    setState(() {
      _ratio = widget.vertical
          ? (pos.dy / size.height).clamp(0.02, 0.98)
          : (pos.dx / size.width).clamp(0.02, 0.98);
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        final splitX = size.width * _ratio;
        final splitY = size.height * _ratio;

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTap: () => setState(() => _ratio = 0.5),
          onHorizontalDragUpdate: widget.vertical
              ? null
              : (d) => _updateFromLocal(d.localPosition, size),
          onVerticalDragUpdate: widget.vertical
              ? (d) => _updateFromLocal(d.localPosition, size)
              : null,
          onTapDown: (d) => _updateFromLocal(d.localPosition, size),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 底层：After（生成图）
              _buildImage(widget.afterPath),

              // 上层裁切：Before（原图）
              ClipRect(
                clipper: _SplitClipper(ratio: _ratio, vertical: widget.vertical),
                child: _buildImage(widget.beforePath),
              ),

              // 分割线
              if (!widget.vertical)
                Positioned(
                  left: splitX - 1,
                  top: 0,
                  bottom: 0,
                  child: Container(
                    width: 2,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.65),
                          blurRadius: 6,
                        ),
                      ],
                    ),
                  ),
                )
              else
                Positioned(
                  top: splitY - 1,
                  left: 0,
                  right: 0,
                  child: Container(
                    height: 2,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.65),
                          blurRadius: 6,
                        ),
                      ],
                    ),
                  ),
                ),

              // 中心拖动手柄
              Positioned(
                left: widget.vertical ? (size.width / 2 - 20) : (splitX - 20),
                top: widget.vertical ? (splitY - 20) : (size.height / 2 - 20),
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.78),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.5),
                        blurRadius: 8,
                      ),
                    ],
                  ),
                  child: Icon(
                    widget.vertical
                        ? Icons.unfold_more_rounded
                        : Icons.code_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                ),
              ),

              // 左/上角 Before 标签
              Positioned(
                top: 12,
                left: 12,
                child: _ComparePill(label: widget.beforeLabel),
              ),

              // 右/下角 After 标签
              Positioned(
                top: widget.vertical ? null : 12,
                bottom: widget.vertical ? 12 : null,
                right: 12,
                child: _ComparePill(label: widget.afterLabel),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ComparePill extends StatelessWidget {
  final String label;

  const _ComparePill({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white24),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _SplitClipper extends CustomClipper<Rect> {
  final double ratio;
  final bool vertical;

  _SplitClipper({required this.ratio, required this.vertical});

  @override
  Rect getClip(Size size) {
    if (vertical) {
      return Rect.fromLTWH(0, 0, size.width, size.height * ratio);
    }
    return Rect.fromLTWH(0, 0, size.width * ratio, size.height);
  }

  @override
  bool shouldReclip(covariant _SplitClipper oldClipper) {
    return oldClipper.ratio != ratio || oldClipper.vertical != vertical;
  }
}
