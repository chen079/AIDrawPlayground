import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

import '../widgets/confirm_dialog.dart';

enum SketchTool {
  pen,
  eraser,
  line,
  arrow,
  rect,
  ellipse,
  text,
  pan,
}

abstract class _SketchElement {
  const _SketchElement();
}

class _PathElement extends _SketchElement {
  final List<Offset> points;
  final Color color;
  final double width;
  final bool erase;

  _PathElement({
    required this.points,
    required this.color,
    required this.width,
    this.erase = false,
  });
}

class _ShapeElement extends _SketchElement {
  final SketchTool kind; // line | arrow | rect | ellipse
  final Offset start;
  Offset end;
  final Color color;
  final double width;

  _ShapeElement({
    required this.kind,
    required this.start,
    required this.end,
    required this.color,
    required this.width,
  });
}

class _TextElement extends _SketchElement {
  final Offset position;
  final String text;
  final Color color;
  final double fontSize;

  const _TextElement({
    required this.position,
    required this.text,
    required this.color,
    required this.fontSize,
  });
}

class SketchExportResult {
  final Uint8List compositePng;
  final Uint8List? transparentMarkupPng;

  const SketchExportResult({
    required this.compositePng,
    this.transparentMarkupPng,
  });
}

/// 移动端自由画板 / 参考图标注编辑器（支持画笔、橡皮、直线/箭头/矩形/椭圆、文字标注、撤销/重做与缩放平移）
class SketchBoardScreen extends StatefulWidget {
  final Uint8List? baseImageBytes;

  const SketchBoardScreen({super.key, this.baseImageBytes});

  @override
  State<SketchBoardScreen> createState() => _SketchBoardScreenState();
}

class _SketchBoardScreenState extends State<SketchBoardScreen> {
  static const List<Color> _palette = [
    Color(0xFFEF4444),
    Color(0xFFF97316),
    Color(0xFFF59E0B),
    Color(0xFF10B981),
    Color(0xFF06B6D4),
    Color(0xFF3B82F6),
    Color(0xFFA855F7),
    Color(0xFFFFFFFF),
    Color(0xFF111111),
  ];

  ui.Image? _baseImage;
  final List<_SketchElement> _elements = [];
  final List<_SketchElement> _redoStack = [];
  final TransformationController _transformCtrl = TransformationController();
  SketchTool _tool = SketchTool.pen;
  Color _selectedColor = _palette.first;
  double _brushWidth = 6;
  bool _exporting = false;
  double _currentScale = 1.0;

  @override
  void initState() {
    super.initState();
    _transformCtrl.addListener(_onTransformChanged);
    if (widget.baseImageBytes != null) {
      _decodeBase(widget.baseImageBytes!);
    }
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

  Future<void> _decodeBase(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    if (mounted) setState(() => _baseImage = frame.image);
  }

  void _undo() {
    if (_elements.isEmpty) return;
    setState(() => _redoStack.add(_elements.removeLast()));
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    setState(() => _elements.add(_redoStack.removeLast()));
  }

  void _resetZoom() {
    _transformCtrl.value = Matrix4.identity();
    setState(() => _currentScale = 1.0);
  }

  Future<void> _addTextAt(Offset canvasPos, double scaleX) async {
    final ctrl = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('添加文字标注'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 3,
          decoration: const InputDecoration(hintText: '输入要在画布上标注的文字…'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (text == null || text.isEmpty || !mounted) return;
    setState(() {
      _redoStack.clear();
      _elements.add(
        _TextElement(
          position: canvasPos,
          text: text,
          color: _selectedColor,
          fontSize: (_brushWidth * 2.8 + 14) * scaleX,
        ),
      );
    });
  }

  Future<Uint8List> _renderCanvas({required bool includeBase}) async {
    final w = _baseImage?.width ?? 1024;
    final h = _baseImage?.height ?? 1024;
    final recorder = ui.PictureRecorder();
    final rect = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    final canvas = Canvas(recorder, rect);

    if (includeBase) {
      if (_baseImage != null) {
        canvas.drawImage(_baseImage!, Offset.zero, Paint());
      } else {
        canvas.drawRect(rect, Paint()..color = Colors.white);
      }
    }

    // 独立墨水图层，确保橡皮擦只擦除标注而不破坏底图
    canvas.saveLayer(rect, Paint());
    _paintElements(canvas, _elements, 1.0, 1.0);
    canvas.restore();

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
    final isPanMode = _tool == SketchTool.pan;

    return Scaffold(
      backgroundColor: const Color(0xFF0B0B0F),
      appBar: AppBar(
        title: Text(widget.baseImageBytes != null ? '画板标注' : '空白草图板'),
        actions: [
          if (_currentScale > 1.05)
            IconButton(
              onPressed: _resetZoom,
              tooltip: '重置缩放',
              icon: const Icon(Icons.fit_screen_rounded),
            ),
          IconButton(
            onPressed: _elements.isEmpty ? null : _undo,
            tooltip: '撤销',
            icon: const Icon(Icons.undo_rounded),
          ),
          IconButton(
            onPressed: _redoStack.isEmpty ? null : _redo,
            tooltip: '重做',
            icon: const Icon(Icons.redo_rounded),
          ),
          IconButton(
            onPressed: _elements.isEmpty
                ? null
                : () async {
                    final ok = await ConfirmDialog.show(
                      context,
                      title: '清空画板',
                      content: '确定清空当前画板上的全部标注与笔迹吗？',
                      confirmLabel: '清空',
                      destructive: true,
                    );
                    if (ok && mounted) {
                      setState(() {
                        _elements.clear();
                        _redoStack.clear();
                      });
                    }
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
      body: InteractiveViewer(
        transformationController: _transformCtrl,
        panEnabled: isPanMode,
        scaleEnabled: isPanMode,
        minScale: 1.0,
        maxScale: 6.0,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(8),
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
                    behavior: HitTestBehavior.opaque,
                    onTapUp: _tool == SketchTool.text
                        ? (d) => _addTextAt(toCanvas(d.localPosition), scaleX)
                        : null,
                    onPanStart: (isPanMode || _tool == SketchTool.text)
                        ? null
                        : (d) {
                            final pos = toCanvas(d.localPosition);
                            setState(() {
                              _redoStack.clear();
                              if (_tool == SketchTool.pen ||
                                  _tool == SketchTool.eraser) {
                                _elements.add(
                                  _PathElement(
                                    points: [pos],
                                    color: _selectedColor,
                                    width: (_tool == SketchTool.eraser
                                            ? _brushWidth * 2.2
                                            : _brushWidth) *
                                        scaleX,
                                    erase: _tool == SketchTool.eraser,
                                  ),
                                );
                              } else {
                                _elements.add(
                                  _ShapeElement(
                                    kind: _tool,
                                    start: pos,
                                    end: pos,
                                    color: _selectedColor,
                                    width: _brushWidth * scaleX,
                                  ),
                                );
                              }
                            });
                          },
                    onPanUpdate: (isPanMode || _tool == SketchTool.text)
                        ? null
                        : (d) {
                            if (_elements.isEmpty) return;
                            final pos = toCanvas(d.localPosition);
                            final last = _elements.last;
                            setState(() {
                              if (last is _PathElement) {
                                last.points.add(pos);
                              } else if (last is _ShapeElement) {
                                last.end = pos;
                              }
                            });
                          },
                    child: CustomPaint(
                      painter: _SketchPainter(
                        baseImage: _baseImage,
                        elements: _elements,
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
      ),
      bottomNavigationBar: Material(
        color: const Color(0xFF14141A),
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.only(bottom: 10),
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: Color(0xFF272730))),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 工具条：画笔 / 橡皮 / 直线 / 箭头 / 矩形 / 椭圆 / 文字 / 缩放平移
                SizedBox(
                  height: 36,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      _ToolChip(
                        icon: Icons.edit_rounded,
                        label: '画笔',
                        selected: _tool == SketchTool.pen,
                        onTap: () => setState(() => _tool = SketchTool.pen),
                      ),
                      _ToolChip(
                        icon: Icons.auto_fix_normal_rounded,
                        label: '橡皮',
                        selected: _tool == SketchTool.eraser,
                        onTap: () => setState(() => _tool = SketchTool.eraser),
                      ),
                      _ToolChip(
                        icon: Icons.horizontal_rule_rounded,
                        label: '直线',
                        selected: _tool == SketchTool.line,
                        onTap: () => setState(() => _tool = SketchTool.line),
                      ),
                      _ToolChip(
                        icon: Icons.north_east_rounded,
                        label: '箭头',
                        selected: _tool == SketchTool.arrow,
                        onTap: () => setState(() => _tool = SketchTool.arrow),
                      ),
                      _ToolChip(
                        icon: Icons.crop_square_rounded,
                        label: '矩形',
                        selected: _tool == SketchTool.rect,
                        onTap: () => setState(() => _tool = SketchTool.rect),
                      ),
                      _ToolChip(
                        icon: Icons.circle_outlined,
                        label: '椭圆',
                        selected: _tool == SketchTool.ellipse,
                        onTap: () => setState(() => _tool = SketchTool.ellipse),
                      ),
                      _ToolChip(
                        icon: Icons.text_fields_rounded,
                        label: '文字',
                        selected: _tool == SketchTool.text,
                        onTap: () => setState(() => _tool = SketchTool.text),
                      ),
                      _ToolChip(
                        icon: Icons.pan_tool_alt_outlined,
                        label: '缩放',
                        selected: _tool == SketchTool.pan,
                        onTap: () => setState(() => _tool = SketchTool.pan),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    for (final color in _palette)
                      GestureDetector(
                        onTap: () => setState(() {
                          _selectedColor = color;
                          if (_tool == SketchTool.eraser || _tool == SketchTool.pan) {
                            _tool = SketchTool.pen;
                          }
                        }),
                        child: Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: _selectedColor == color
                                  ? Theme.of(context).colorScheme.primary
                                  : Colors.grey.shade600,
                              width: _selectedColor == color ? 2.8 : 1,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                SizedBox(
                  height: 30,
                  child: Row(
                    children: [
                      const Icon(Icons.line_weight_rounded, size: 16),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 2.5,
                            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                          ),
                          child: Slider(
                            value: _brushWidth,
                            min: 2,
                            max: 28,
                            onChanged: (v) => setState(() => _brushWidth = v),
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 34,
                        child: Text(
                          '${_brushWidth.round()}px',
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

class _ToolChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _ToolChip({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        avatar: Icon(
          icon,
          size: 15,
          color: selected ? theme.colorScheme.onPrimary : null,
        ),
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: selected,
        visualDensity: VisualDensity.compact,
        onSelected: (_) => onTap(),
      ),
    );
  }
}

void _paintElements(
  Canvas canvas,
  List<_SketchElement> elements,
  double sx,
  double sy,
) {
  for (final el in elements) {
    if (el is _PathElement) {
      if (el.points.isEmpty) continue;
      final paint = Paint()
        ..color = el.erase ? const Color(0xFF000000) : el.color
        ..blendMode = el.erase ? BlendMode.clear : BlendMode.srcOver
        ..strokeWidth = el.width * sx
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      if (el.points.length == 1) {
        final p = Offset(el.points.first.dx * sx, el.points.first.dy * sy);
        canvas.drawCircle(p, (el.width * sx) / 2, paint..style = PaintingStyle.fill);
      } else {
        final path = Path()..moveTo(el.points.first.dx * sx, el.points.first.dy * sy);
        for (var i = 1; i < el.points.length; i++) {
          path.lineTo(el.points[i].dx * sx, el.points[i].dy * sy);
        }
        canvas.drawPath(path, paint);
      }
    } else if (el is _ShapeElement) {
      final p1 = Offset(el.start.dx * sx, el.start.dy * sy);
      final p2 = Offset(el.end.dx * sx, el.end.dy * sy);
      final strokeW = el.width * sx;
      final paint = Paint()
        ..color = el.color
        ..strokeWidth = strokeW
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      switch (el.kind) {
        case SketchTool.line:
          canvas.drawLine(p1, p2, paint);
          break;
        case SketchTool.arrow:
          canvas.drawLine(p1, p2, paint);
          final angle = math.atan2(p2.dy - p1.dy, p2.dx - p1.dx);
          final headLen = math.max(strokeW * 3.5, 14.0);
          const spread = 0.5;
          final wing1 = Offset(
            p2.dx - headLen * math.cos(angle - spread),
            p2.dy - headLen * math.sin(angle - spread),
          );
          final wing2 = Offset(
            p2.dx - headLen * math.cos(angle + spread),
            p2.dy - headLen * math.sin(angle + spread),
          );
          canvas.drawLine(p2, wing1, paint);
          canvas.drawLine(p2, wing2, paint);
          break;
        case SketchTool.rect:
          canvas.drawRect(Rect.fromPoints(p1, p2), paint);
          break;
        case SketchTool.ellipse:
          canvas.drawOval(Rect.fromPoints(p1, p2), paint);
          break;
        default:
          break;
      }
    } else if (el is _TextElement) {
      final tp = TextPainter(
        text: TextSpan(
          text: el.text,
          style: TextStyle(
            color: el.color,
            fontSize: el.fontSize * sx,
            fontWeight: FontWeight.w700,
            shadows: const [
              Shadow(color: Colors.black87, blurRadius: 3, offset: Offset(1, 1)),
            ],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(el.position.dx * sx, el.position.dy * sy));
    }
  }
}

class _SketchPainter extends CustomPainter {
  final ui.Image? baseImage;
  final List<_SketchElement> elements;
  final double canvasWidth;
  final double canvasHeight;

  _SketchPainter({
    required this.baseImage,
    required this.elements,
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

    canvas.saveLayer(dstRect, Paint());
    final sx = size.width / canvasWidth;
    final sy = size.height / canvasHeight;
    _paintElements(canvas, elements, sx, sy);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SketchPainter oldDelegate) => true;
}
