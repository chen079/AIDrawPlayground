import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

import '../../domain/inpaint_crop_processor.dart';
import '../../models/task_models.dart';
import '../widgets/confirm_dialog.dart';

enum _MaskTool { paint, erase, cropBox, pan }

/// 遮罩编辑导出结果：包含完整尺寸 Alpha 遮罩 PNG，以及可选的「仅发送裁剪区」像素矩形
class MaskExportResult {
  final Uint8List maskPngBytes;
  final InpaintCropRect? cropRect;

  const MaskExportResult({
    required this.maskPngBytes,
    this.cropRect,
  });
}

class _MaskStroke {
  final List<Offset> points;
  final double width;
  final bool erase;

  _MaskStroke({required this.points, required this.width, required this.erase});
}

/// 局部遮罩编辑器：
/// - 涂抹区域导出为 Alpha 透明洞（OpenAI 规范，Gemini 3 自动转为二值遮罩）；
/// - 可选开启「局部裁剪重绘」：仅将裁剪框内的局部原图与遮罩发送给远端 API，生成后再在本地羽化无损回贴到原图。
class MaskEditorScreen extends StatefulWidget {
  final Uint8List baseImageBytes;
  final InpaintCropRect? initialCropRect;

  const MaskEditorScreen({
    super.key,
    required this.baseImageBytes,
    this.initialCropRect,
  });

  @override
  State<MaskEditorScreen> createState() => _MaskEditorScreenState();
}

class _MaskEditorScreenState extends State<MaskEditorScreen> {
  ui.Image? _baseImage;
  final List<_MaskStroke> _strokes = [];
  final List<_MaskStroke> _redoStack = [];
  final TransformationController _transformCtrl = TransformationController();
  double _brushSize = 28;
  _MaskTool _tool = _MaskTool.paint;
  bool _cropOnlyMode = false;
  Rect? _manualCropRect; // 原图像素坐标系下的手动框选区域
  Offset? _cropDragStart;
  double _currentScale = 1.0;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _transformCtrl.addListener(_onTransformChanged);
    final initCrop = widget.initialCropRect;
    if (initCrop != null && initCrop.isValid) {
      _cropOnlyMode = true;
      _manualCropRect = Rect.fromLTWH(
        initCrop.x.toDouble(),
        initCrop.y.toDouble(),
        initCrop.width.toDouble(),
        initCrop.height.toDouble(),
      );
    }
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

  /// 根据当前所有非擦除笔迹估算自动外扩后的局部裁剪预览框（原图像素坐标）
  Rect? _computeAutoPreviewCropRect(ui.Image base) {
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = -1.0;
    var maxY = -1.0;
    for (final s in _strokes) {
      if (s.erase || s.points.isEmpty) continue;
      final r = s.width / 2;
      for (final p in s.points) {
        if (p.dx - r < minX) minX = p.dx - r;
        if (p.dy - r < minY) minY = p.dy - r;
        if (p.dx + r > maxX) maxX = p.dx + r;
        if (p.dy + r > maxY) maxY = p.dy + r;
      }
    }
    if (maxX < minX || maxY < minY) return null;
    final boxW = maxX - minX;
    final boxH = maxY - minY;
    final padX = math.max(48.0, boxW * 0.25);
    final padY = math.max(48.0, boxH * 0.25);
    final left = (minX - padX).clamp(0.0, base.width.toDouble());
    final top = (minY - padY).clamp(0.0, base.height.toDouble());
    final right = (maxX + padX).clamp(left + 1, base.width.toDouble());
    final bottom = (maxY + padY).clamp(top + 1, base.height.toDouble());
    return Rect.fromLTRB(left, top, right, bottom);
  }

  Rect? _effectivePreviewCropRect(ui.Image base) {
    if (!_cropOnlyMode) return null;
    if (_manualCropRect != null &&
        _manualCropRect!.width >= 16 &&
        _manualCropRect!.height >= 16) {
      return _manualCropRect;
    }
    return _computeAutoPreviewCropRect(base);
  }

  /// 导出与原图等大的 RGBA PNG：未涂抹区域不透明(alpha=255)，涂抹编辑区全透明(alpha=0)；
  /// 若开启「仅发送裁剪区」，同步返回原图像素坐标裁剪框供本地裁剪发送与羽化回贴。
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
        final maskBytes = byteData.buffer.asUint8List();
        InpaintCropRect? cropRect;
        if (_cropOnlyMode) {
          final manual = _manualCropRect;
          if (manual != null && manual.width >= 16 && manual.height >= 16) {
            final left = manual.left.round().clamp(0, base.width - 1);
            final top = manual.top.round().clamp(0, base.height - 1);
            final cw = manual.width.round().clamp(1, base.width - left);
            final ch = manual.height.round().clamp(1, base.height - top);
            cropRect = InpaintCropRect(
              x: left,
              y: top,
              width: cw,
              height: ch,
              sourceWidth: base.width,
              sourceHeight: base.height,
            );
          } else {
            cropRect = InpaintCropProcessor.computeAutoCropRect(maskBytes);
          }
        }
        Navigator.of(context).pop(
          MaskExportResult(
            maskPngBytes: maskBytes,
            cropRect: cropRect,
          ),
        );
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
                        _manualCropRect = null;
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
              panEnabled: _tool == _MaskTool.pan,
              scaleEnabled: _tool == _MaskTool.pan,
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
                        final previewCrop = _effectivePreviewCropRect(base);

                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onPanStart: _tool == _MaskTool.pan
                              ? null
                              : (d) {
                                  final pt = toImageCoord(d.localPosition);
                                  if (_tool == _MaskTool.cropBox) {
                                    setState(() {
                                      _cropOnlyMode = true;
                                      _cropDragStart = pt;
                                      _manualCropRect = Rect.fromPoints(pt, pt);
                                    });
                                    return;
                                  }
                                  setState(() {
                                    _redoStack.clear();
                                    _strokes.add(
                                      _MaskStroke(
                                        points: [pt],
                                        width: _brushSize * scaleX,
                                        erase: _tool == _MaskTool.erase,
                                      ),
                                    );
                                  });
                                },
                          onPanUpdate: _tool == _MaskTool.pan
                              ? null
                              : (d) {
                                  final pt = toImageCoord(d.localPosition);
                                  if (_tool == _MaskTool.cropBox) {
                                    final start = _cropDragStart;
                                    if (start == null) return;
                                    setState(() {
                                      _manualCropRect = Rect.fromPoints(start, pt);
                                    });
                                    return;
                                  }
                                  if (_strokes.isEmpty) return;
                                  setState(() {
                                    _strokes.last.points.add(pt);
                                  });
                                },
                          onPanEnd: _tool == _MaskTool.cropBox
                              ? (_) {
                                  _cropDragStart = null;
                                  if (_manualCropRect != null &&
                                      (_manualCropRect!.width < 16 ||
                                          _manualCropRect!.height < 16)) {
                                    setState(() => _manualCropRect = null);
                                  }
                                }
                              : null,
                          child: CustomPaint(
                            painter: _MaskCanvasPainter(
                              baseImage: base,
                              strokes: _strokes,
                              cropRect: previewCrop,
                              isManualCrop: _manualCropRect != null,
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
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            ChoiceChip(
                              label: const Text('涂抹'),
                              selected: _tool == _MaskTool.paint,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  setState(() => _tool = _MaskTool.paint),
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              label: const Text('橡皮'),
                              selected: _tool == _MaskTool.erase,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  setState(() => _tool = _MaskTool.erase),
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              avatar: const Icon(Icons.crop_free_rounded, size: 15),
                              label: const Text('框选发送区'),
                              selected: _tool == _MaskTool.cropBox,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) => setState(() {
                                _tool = _MaskTool.cropBox;
                                _cropOnlyMode = true;
                              }),
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              avatar:
                                  const Icon(Icons.pan_tool_alt_outlined, size: 15),
                              label: const Text('缩放'),
                              selected: _tool == _MaskTool.pan,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  setState(() => _tool = _MaskTool.pan),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () =>
                                  setState(() => _cropOnlyMode = !_cropOnlyMode),
                              child: Row(
                                children: [
                                  SizedBox(
                                    height: 24,
                                    width: 36,
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Switch(
                                        value: _cropOnlyMode,
                                        onChanged: (v) =>
                                            setState(() => _cropOnlyMode = v),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      _cropOnlyMode
                                          ? (_manualCropRect != null
                                              ? '仅发送框选局部 (${_manualCropRect!.width.round()}×${_manualCropRect!.height.round()}) · 本地羽化回贴'
                                              : '仅发送遮罩周边裁剪区 · 框外不上传，本地无损回贴')
                                          : '仅发送局部裁剪区（框外原图不上传，成图自动回贴）',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: _cropOnlyMode
                                            ? const Color(0xFF38BDF8)
                                            : Colors.white70,
                                        fontWeight: _cropOnlyMode
                                            ? FontWeight.w600
                                            : FontWeight.normal,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (_cropOnlyMode && _manualCropRect != null)
                            TextButton(
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 6),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: () =>
                                  setState(() => _manualCropRect = null),
                              child: const Text('自动框', style: TextStyle(fontSize: 11.5)),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      if (_tool == _MaskTool.cropBox)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            children: [
                              Icon(Icons.info_outline_rounded,
                                  size: 14, color: Color(0xFF38BDF8)),
                              SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '在图片上拖动框选要发送给模型的局部范围（蓝框外绝不上传）',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.white70,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        SizedBox(
                          height: 30,
                          child: Row(
                            children: [
                              const Icon(Icons.brush_rounded, size: 16),
                              Expanded(
                                child: SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    trackHeight: 2.5,
                                    thumbShape: const RoundSliderThumbShape(
                                        enabledThumbRadius: 7),
                                    overlayShape: const RoundSliderOverlayShape(
                                        overlayRadius: 14),
                                  ),
                                  child: Slider(
                                    value: _brushSize,
                                    min: 6,
                                    max: 80,
                                    onChanged: (v) =>
                                        setState(() => _brushSize = v),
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
  final Rect? cropRect;
  final bool isManualCrop;

  _MaskCanvasPainter({
    required this.baseImage,
    required this.strokes,
    this.cropRect,
    this.isManualCrop = false,
  });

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

    // 绘制局部裁剪发送范围预览：压暗框外未上传区域 + 亮青色边界框与四角标记
    if (cropRect != null && cropRect!.width > 1 && cropRect!.height > 1) {
      final viewCrop = Rect.fromLTRB(
        (cropRect!.left * sx).clamp(0, size.width),
        (cropRect!.top * sy).clamp(0, size.height),
        (cropRect!.right * sx).clamp(0, size.width),
        (cropRect!.bottom * sy).clamp(0, size.height),
      );
      final dimPath = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(dstRect)
        ..addRect(viewCrop);
      canvas.drawPath(dimPath, Paint()..color = const Color(0x99000000));

      final borderPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = isManualCrop ? 2.2 : 1.8
        ..color = const Color(0xFF38BDF8);
      canvas.drawRect(viewCrop, borderPaint);

      // 四角 L 型高亮标线
      final cornerLen = math.min(16.0, math.min(viewCrop.width, viewCrop.height) / 3);
      final cornerPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.2
        ..strokeCap = StrokeCap.square
        ..color = const Color(0xFF7DD3FC);
      void drawCorner(Offset origin, double dx, double dy) {
        canvas.drawLine(origin, origin.translate(dx, 0), cornerPaint);
        canvas.drawLine(origin, origin.translate(0, dy), cornerPaint);
      }

      drawCorner(viewCrop.topLeft, cornerLen, cornerLen);
      drawCorner(viewCrop.topRight, -cornerLen, cornerLen);
      drawCorner(viewCrop.bottomLeft, cornerLen, -cornerLen);
      drawCorner(viewCrop.bottomRight, -cornerLen, -cornerLen);
    }
  }

  @override
  bool shouldRepaint(covariant _MaskCanvasPainter oldDelegate) => true;
}
