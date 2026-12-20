import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

import '../widgets/confirm_dialog.dart';

class _SketchStroke {
  final List<Offset> points;
  final Color color;
  final double width;

  _SketchStroke({required this.points, required this.color, required this.width});
}

class SketchExportResult {
  final Uint8List compositePng;
  final Uint8List? transparentMarkupPng;

  const SketchExportResult({
    required this.compositePng,
    this.transparentMarkupPng,
  });
}

/// 移动端自由画板 / 参考图标注编辑器
class SketchBoardScreen extends StatefulWidget {
  final Uint8List? baseImageBytes;

  const SketchBoardScreen({super.key, this.baseImageBytes});

  @override
  State<SketchBoardScreen> createState() => _SketchBoardScreenState();
}

class _SketchBoardScreenState extends State<SketchBoardScreen> {
  static const List<Color> _palette = [
    Color(0xFFEF4444),
    Color(0xFFF59E0B),
    Color(0xFF10B981),
    Color(0xFF3B82F6),
    Color(0xFFA855F7),
    Color(0xFFFFFFFF),
    Color(0xFF111111),
  ];

  ui.Image? _baseImage;
  final List<_SketchStroke> _strokes = [];
  Color _selectedColor = _palette.first;
  double _brushWidth = 6;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    if (widget.baseImageBytes != null) {
      _decodeBase(widget.baseImageBytes!);
    }
  }

  Future<void> _decodeBase(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    if (mounted) setState(() => _baseImage = frame.image);
  }

  Future<Uint8List> _renderCanvas({required bool includeBase}) async {
    final w = _baseImage?.width ?? 1024;
    final h = _baseImage?.height ?? 1024;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));

    if (includeBase) {
      if (_baseImage != null) {
        canvas.drawImage(_baseImage!, Offset.zero, Paint());
      } else {
        canvas.drawRect(
          Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
          Paint()..color = Colors.white,
        );
      }
    }

    for (final s in _strokes) {
      if (s.points.isEmpty) continue;
      final paint = Paint()
        ..color = s.color
        ..strokeWidth = s.width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      if (s.points.length == 1) {
        canvas.drawCircle(s.points.first, s.width / 2, paint..style = PaintingStyle.fill);
      } else {
        final path = Path()..moveTo(s.points.first.dx, s.points.first.dy);
        for (var i = 1; i < s.points.length; i++) {
          path.lineTo(s.points[i].dx, s.points[i].dy);
        }
        canvas.drawPath(path, paint);
      }
    }

    final picture = recorder.endRecording();
    final img = await picture.toImage(w, h);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  Future<void> _finish() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final composite = await _renderCanvas(includeBase: true);
      final markup = _baseImage != null ? await _renderCanvas(includeBase: false) : null;
      if (mounted) {
        Navigator.of(context).pop(
          SketchExportResult(
            compositePng: composite,
            transparentMarkupPng: markup,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = _baseImage?.width ?? 1024;
    final h = _baseImage?.height ?? 1024;

    return Scaffold(
      backgroundColor: const Color(0xFF0B0B0F),
      appBar: AppBar(
        title: Text(widget.baseImageBytes != null ? '画板标注' : '空白草图板'),
        actions: [
          IconButton(
            onPressed: _strokes.isEmpty ? null : () => setState(() => _strokes.removeLast()),
            tooltip: '撤销',
            icon: const Icon(Icons.undo_rounded),
          ),
          IconButton(
            onPressed: _strokes.isEmpty
                ? null
                : () async {
                    final ok = await ConfirmDialog.show(
                      context,
                      title: '清空画板',
                      content: '确定清空当前画板上的全部笔迹吗？',
                      confirmLabel: '清空',
                      destructive: true,
                    );
                    if (ok && mounted) setState(() => _strokes.clear());
                  },
            tooltip: '清空',
            icon: const Icon(Icons.delete_sweep_outlined),
          ),
          TextButton.icon(
            onPressed: _exporting ? null : _finish,
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('完成', maxLines: 1, softWrap: false),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio: w / h,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final scaleX = w / constraints.maxWidth;
                    final scaleY = h / constraints.maxHeight;
                    Offset toCanvas(Offset local) => Offset(
                          (local.dx * scaleX).clamp(0, w.toDouble()),
                          (local.dy * scaleY).clamp(0, h.toDouble()),
                        );

                    return GestureDetector(
                      onPanStart: (d) {
                        setState(() {
                          _strokes.add(
                            _SketchStroke(
                              points: [toCanvas(d.localPosition)],
                              color: _selectedColor,
                              width: _brushWidth * scaleX,
                            ),
                          );
                        });
                      },
                      onPanUpdate: (d) {
                        if (_strokes.isEmpty) return;
                        setState(() => _strokes.last.points.add(toCanvas(d.localPosition)));
                      },
                      child: CustomPaint(
                        painter: _SketchPainter(
                          baseImage: _baseImage,
                          strokes: _strokes,
                          canvasWidth: w.toDouble(),
                          canvasHeight: h.toDouble(),
                        ),
                        size: Size(constraints.maxWidth, constraints.maxHeight),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              color: const Color(0xFF14141A),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      for (final color in _palette)
                        GestureDetector(
                          onTap: () => setState(() => _selectedColor = color),
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: _selectedColor == color
                                    ? Theme.of(context).colorScheme.primary
                                    : Colors.grey.shade600,
                                width: _selectedColor == color ? 3 : 1,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Icon(Icons.line_weight_rounded, size: 16),
                      Expanded(
                        child: Slider(
                          value: _brushWidth,
                          min: 2,
                          max: 28,
                          onChanged: (v) => setState(() => _brushWidth = v),
                        ),
                      ),
                      Text('${_brushWidth.round()}px', style: const TextStyle(fontSize: 12)),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SketchPainter extends CustomPainter {
  final ui.Image? baseImage;
  final List<_SketchStroke> strokes;
  final double canvasWidth;
  final double canvasHeight;

  _SketchPainter({
    required this.baseImage,
    required this.strokes,
    required this.canvasWidth,
    required this.canvasHeight,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final dstRect = Rect.fromLTWH(0, 0, size.width, size.height);
    if (baseImage != null) {
      final srcRect = Rect.fromLTWH(
        0,
        0,
        baseImage!.width.toDouble(),
        baseImage!.height.toDouble(),
      );
      canvas.drawImageRect(baseImage!, srcRect, dstRect, Paint());
    } else {
      canvas.drawRect(dstRect, Paint()..color = Colors.white);
    }

    final sx = size.width / canvasWidth;
    final sy = size.height / canvasHeight;

    for (final s in strokes) {
      if (s.points.isEmpty) continue;
      final paint = Paint()
        ..color = s.color
        ..strokeWidth = s.width * sx
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      if (s.points.length == 1) {
        final p = Offset(s.points.first.dx * sx, s.points.first.dy * sy);
        canvas.drawCircle(p, (s.width * sx) / 2, paint..style = PaintingStyle.fill);
      } else {
        final path = Path()..moveTo(s.points.first.dx * sx, s.points.first.dy * sy);
        for (var i = 1; i < s.points.length; i++) {
          path.lineTo(s.points[i].dx * sx, s.points[i].dy * sy);
        }
        canvas.drawPath(path, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SketchPainter oldDelegate) => true;
}
