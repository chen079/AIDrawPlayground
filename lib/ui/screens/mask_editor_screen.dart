import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

import '../widgets/confirm_dialog.dart';

class _MaskStroke {
  final List<Offset> points;
  final double width;
  final bool erase;

  _MaskStroke({required this.points, required this.width, required this.erase});
}

/// 移动端局部遮罩编辑器：涂抹区域导出为 Alpha 透明洞（OpenAI 规范，Gemini 3 自动转为二值遮罩）
class MaskEditorScreen extends StatefulWidget {
  final Uint8List baseImageBytes;

  const MaskEditorScreen({super.key, required this.baseImageBytes});

  @override
  State<MaskEditorScreen> createState() => _MaskEditorScreenState();
}

class _MaskEditorScreenState extends State<MaskEditorScreen> {
  ui.Image? _baseImage;
  final List<_MaskStroke> _strokes = [];
  final List<_MaskStroke> _redoStack = [];
  final TransformationController _transformCtrl = TransformationController();
  double _brushSize = 28;
  bool _isEraser = false;
  bool _isPanMode = false;
  double _currentScale = 1.0;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _transformCtrl.addListener(_onTransformChanged);
    _decodeBase();
  }

  void _onTransformChanged() {
    final s = _transformCtrl.value.getMaxScaleOnAxis();
    if ((s - _currentScale).abs() > 0.02 && mounted) {
      setState(() => _currentScale = s);
    }
  }

  @override
  void dispose() {
    _transformCtrl.removeListener(_onTransformChanged);
    _transformCtrl.dispose();
    super.dispose();
  }

  void _undo() {
    if (_strokes.isEmpty) return;
    setState(() => _redoStack.add(_strokes.removeLast()));
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    setState(() => _strokes.add(_redoStack.removeLast()));
  }

  void _resetZoom() {
    _transformCtrl.value = Matrix4.identity();
    setState(() => _currentScale = 1.0);
  }

  Future<void> _decodeBase() async {
    final codec = await ui.instantiateImageCodec(widget.baseImageBytes);
    final frame = await codec.getNextFrame();
    if (mounted) {
      setState(() => _baseImage = frame.image);
    }
  }

  /// 导出与原图等大的 RGBA PNG：未涂抹区域不透明(alpha=255)，涂抹编辑区全透明(alpha=0)
  Future<void> _exportMask() async {
    final base = _baseImage;
    if (base == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      final w = base.width.toDouble();
      final h = base.height.toDouble();
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, w, h));

      // 填充不透明底色（表示保留区）
      canvas.drawRect(
        Rect.fromLTWH(0, 0, w, h),
        Paint()..color = const Color(0xFF000000),
      );

      // 涂抹区域使用 BlendMode.clear 挖成透明（表示重绘区），橡皮擦恢复不透明
      for (final stroke in _strokes) {
        if (stroke.points.isEmpty) continue;
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = stroke.width
          ..blendMode = stroke.erase ? BlendMode.srcOver : BlendMode.clear
          ..color = const Color(0xFF000000);

        if (stroke.points.length == 1) {
          canvas.drawCircle(
            stroke.points.first,
            stroke.width / 2,
            paint..style = PaintingStyle.fill,
          );
        } else {
          final path = Path()..moveTo(stroke.points.first.dx, stroke.points.first.dy);
          for (var i = 1; i < stroke.points.length; i++) {
            path.lineTo(stroke.points[i].dx, stroke.points[i].dy);
          }
          canvas.drawPath(path, paint);
        }
      }

      final picture = recorder.endRecording();
      final outImg = await picture.toImage(base.width, base.height);
      final byteData = await outImg.toByteData(format: ui.ImageByteFormat.png);
      if (mounted && byteData != null) {
        Navigator.of(context).pop(byteData.buffer.asUint8List());
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final base = _baseImage;
    return Scaffold(
      backgroundColor: const Color(0xFF0B0B0F),
      appBar: AppBar(
        title: const Text('遮罩编辑（涂抹重绘区）'),
        actions: [
          if (_currentScale > 1.05)
            IconButton(
              onPressed: _resetZoom,
              tooltip: '重置缩放',
              icon: const Icon(Icons.fit_screen_rounded),
            ),
          IconButton(
            onPressed: _strokes.isEmpty ? null : _undo,
            tooltip: '撤销',
            icon: const Icon(Icons.undo_rounded),
          ),
          IconButton(
            onPressed: _redoStack.isEmpty ? null : _redo,
            tooltip: '重做',
            icon: const Icon(Icons.redo_rounded),
          ),
          IconButton(
            onPressed: _strokes.isEmpty
                ? null
                : () async {
                    final ok = await ConfirmDialog.show(
                      context,
                      title: '清空遮罩',
                      content: '确定清空当前所有遮罩涂抹笔迹吗？',
                      confirmLabel: '清空',
                      destructive: true,
                    );
                    if (ok && mounted) {
                      setState(() {
                        _strokes.clear();
                        _redoStack.clear();
                      });
                    }
                  },
            tooltip: '清空',
            icon: const Icon(Icons.layers_clear_rounded),
          ),
          TextButton.icon(
            onPressed: (_strokes.isEmpty || _exporting) ? null : _exportMask,
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('完成', maxLines: 1, softWrap: false),
          ),
        ],
      ),
      body: base == null
          ? const Center(child: CircularProgressIndicator())
          : InteractiveViewer(
              transformationController: _transformCtrl,
              panEnabled: _isPanMode,
              scaleEnabled: _isPanMode,
              minScale: 1.0,
              maxScale: 6.0,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: AspectRatio(
                    aspectRatio: base.width / base.height,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final scaleX = base.width / constraints.maxWidth;
                        final scaleY = base.height / constraints.maxHeight;
                        Offset toImageCoord(Offset local) => Offset(
                              (local.dx * scaleX).clamp(0, base.width.toDouble()),
                              (local.dy * scaleY).clamp(0, base.height.toDouble()),
                            );

                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onPanStart: _isPanMode
                              ? null
                              : (d) {
                                  setState(() {
                                    _redoStack.clear();
                                    _strokes.add(
                                      _MaskStroke(
                                        points: [toImageCoord(d.localPosition)],
                                        width: _brushSize * scaleX,
                                        erase: _isEraser,
                                      ),
                                    );
                                  });
                                },
                          onPanUpdate: _isPanMode
                              ? null
                              : (d) {
                                  if (_strokes.isEmpty) return;
                                  setState(() {
                                    _strokes.last.points
                                        .add(toImageCoord(d.localPosition));
                                  });
                                },
                          child: CustomPaint(
                            painter: _MaskCanvasPainter(
                              baseImage: base,
                              strokes: _strokes,
                            ),
                            size: Size(constraints.maxWidth, constraints.maxHeight),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
      bottomNavigationBar: base == null
          ? null
          : Material(
              color: const Color(0xFF14141A),
              child: SafeArea(
                top: false,
                minimum: const EdgeInsets.only(bottom: 10),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 6),
                  decoration: const BoxDecoration(
                    border: Border(top: BorderSide(color: Color(0xFF272730))),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          ChoiceChip(
                            label: const Text('涂抹'),
                            selected: !_isPanMode && !_isEraser,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => setState(() {
                              _isPanMode = false;
                              _isEraser = false;
                            }),
                          ),
                          const SizedBox(width: 8),
                          ChoiceChip(
                            label: const Text('橡皮'),
                            selected: !_isPanMode && _isEraser,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => setState(() {
                              _isPanMode = false;
                              _isEraser = true;
                            }),
                          ),
                          const SizedBox(width: 8),
                          ChoiceChip(
                            avatar: const Icon(Icons.pan_tool_alt_outlined, size: 15),
                            label: const Text('缩放'),
                            selected: _isPanMode,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => setState(() => _isPanMode = true),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      SizedBox(
                        height: 30,
                        child: Row(
                          children: [
                            const Icon(Icons.brush_rounded, size: 16),
                            Expanded(
                              child: SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                  trackHeight: 2.5,
                                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                                  overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                                ),
                                child: Slider(
                                  value: _brushSize,
                                  min: 6,
                                  max: 80,
                                  onChanged: (v) => setState(() => _brushSize = v),
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 36,
                              child: Text(
                                '${_brushSize.round()}px',
                                textAlign: TextAlign.right,
                                style: const TextStyle(fontSize: 11.5),
                              ),
                            ),
                          ],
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

class _MaskCanvasPainter extends CustomPainter {
  final ui.Image baseImage;
  final List<_MaskStroke> strokes;

  _MaskCanvasPainter({required this.baseImage, required this.strokes});

  @override
  void paint(Canvas canvas, Size size) {
    final srcRect = Rect.fromLTWH(0, 0, baseImage.width.toDouble(), baseImage.height.toDouble());
    final dstRect = Rect.fromLTWH(0, 0, size.width, size.height);
    canvas.drawImageRect(baseImage, srcRect, dstRect, Paint());

    // 在离屏图层绘制半透明红色遮罩，使橡皮擦只擦除遮罩而不影响底图
    canvas.saveLayer(dstRect, Paint());
    final sx = size.width / baseImage.width;
    final sy = size.height / baseImage.height;

    for (final stroke in strokes) {
      if (stroke.points.isEmpty) continue;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = stroke.width * sx
        ..blendMode = stroke.erase ? BlendMode.clear : BlendMode.src
        ..color = const Color(0x99EF4444);

      if (stroke.points.length == 1) {
        final p = Offset(stroke.points.first.dx * sx, stroke.points.first.dy * sy);
        canvas.drawCircle(p, (stroke.width * sx) / 2, paint..style = PaintingStyle.fill);
      } else {
        final path = Path()
          ..moveTo(stroke.points.first.dx * sx, stroke.points.first.dy * sy);
        for (var i = 1; i < stroke.points.length; i++) {
          path.lineTo(stroke.points[i].dx * sx, stroke.points[i].dy * sy);
        }
        canvas.drawPath(path, paint);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MaskCanvasPainter oldDelegate) => true;
}
