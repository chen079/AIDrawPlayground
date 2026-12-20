import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

/// 可视化扩图导出结果：包含外扩画布 PNG 与对应局部重绘遮罩 PNG（外扩区 alpha=0，保留区 alpha=255）
class OutpaintExportResult {
  final Uint8List expandedImagePng;
  final Uint8List maskPng;
  final int width;
  final int height;
  final String? suggestedAspectRatio;

  const OutpaintExportResult({
    required this.expandedImagePng,
    required this.maskPng,
    required this.width,
    required this.height,
    this.suggestedAspectRatio,
  });
}

/// 移动端可视化扩图编辑器（支持目标画幅预设、倍率外扩、四向微调、拖拽原图偏移与接缝羽化重叠）
class OutpaintEditorScreen extends StatefulWidget {
  final Uint8List baseImageBytes;

  const OutpaintEditorScreen({super.key, required this.baseImageBytes});

  @override
  State<OutpaintEditorScreen> createState() => _OutpaintEditorScreenState();
}

class _OutpaintEditorScreenState extends State<OutpaintEditorScreen> {
  static const int _maxOutputEdge = 2048;

  ui.Image? _baseImage;
  double _padLeft = 0.15;
  double _padRight = 0.15;
  double _padTop = 0.15;
  double _padBottom = 0.15;
  double _seamOverlapPx = 8;
  String? _selectedRatioPreset;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _decodeBase();
  }

  Future<void> _decodeBase() async {
    final codec = await ui.instantiateImageCodec(widget.baseImageBytes);
    final frame = await codec.getNextFrame();
    if (mounted) {
      setState(() => _baseImage = frame.image);
    }
  }

  bool get _hasExpansion =>
      _padLeft > 0.005 || _padRight > 0.005 || _padTop > 0.005 || _padBottom > 0.005;

  ({int width, int height, double scale}) _computeOutputDimensions(ui.Image base) {
    final rawW = base.width * (1.0 + _padLeft + _padRight);
    final rawH = base.height * (1.0 + _padTop + _padBottom);
    final longest = math.max(rawW, rawH);
    final scale = longest > _maxOutputEdge ? _maxOutputEdge / longest : 1.0;
    return (
      width: (rawW * scale).round().clamp(64, _maxOutputEdge),
      height: (rawH * scale).round().clamp(64, _maxOutputEdge),
      scale: scale,
    );
  }

  void _applyZoomOut(double factor) {
    final pad = ((factor - 1.0) / 2.0).clamp(0.0, 1.0);
    setState(() {
      _padLeft = pad;
      _padRight = pad;
      _padTop = pad;
      _padBottom = pad;
      _selectedRatioPreset = null;
    });
  }

  void _applyTargetRatio(String label, double targetRatio) {
    final base = _baseImage;
    if (base == null) return;
    final origRatio = base.width / base.height;
    setState(() {
      _selectedRatioPreset = label;
      if ((targetRatio - origRatio).abs() < 0.02) {
        // 原图已经接近目标比例时，四向轻微外扩 15%
        _padLeft = 0.15;
        _padRight = 0.15;
        _padTop = 0.15;
        _padBottom = 0.15;
      } else if (targetRatio > origRatio) {
        // 需要左右扩宽
        final totalWidthFactor = targetRatio / origRatio;
        final each = ((totalWidthFactor - 1.0) / 2.0).clamp(0.0, 1.2);
        _padLeft = each;
        _padRight = each;
        _padTop = 0.0;
        _padBottom = 0.0;
      } else {
        // 需要上下扩高
        final totalHeightFactor = origRatio / targetRatio;
        final each = ((totalHeightFactor - 1.0) / 2.0).clamp(0.0, 1.2);
        _padLeft = 0.0;
        _padRight = 0.0;
        _padTop = each;
        _padBottom = each;
      }
    });
  }

  void _resetPadding() {
    setState(() {
      _padLeft = 0;
      _padRight = 0;
      _padTop = 0;
      _padBottom = 0;
      _selectedRatioPreset = null;
    });
  }

  Future<void> _exportOutpaint() async {
    final base = _baseImage;
    if (base == null || _exporting || !_hasExpansion) return;
    setState(() => _exporting = true);
    try {
      final dims = _computeOutputDimensions(base);
      final outW = dims.width.toDouble();
      final outH = dims.height.toDouble();
      final totalW = 1.0 + _padLeft + _padRight;
      final totalH = 1.0 + _padTop + _padBottom;

      final imgLeft = (_padLeft / totalW) * outW;
      final imgTop = (_padTop / totalH) * outH;
      final imgW = (1.0 / totalW) * outW;
      final imgH = (1.0 / totalH) * outH;
      final dstRect = Rect.fromLTWH(imgLeft, imgTop, imgW, imgH);
      final srcRect = Rect.fromLTWH(0, 0, base.width.toDouble(), base.height.toDouble());

      // 1. 生成外扩底图（透明背景 + 原图居于目标位置）
      final imgRec = ui.PictureRecorder();
      final imgCanvas = Canvas(imgRec, Rect.fromLTWH(0, 0, outW, outH));
      imgCanvas.drawImageRect(
        base,
        srcRect,
        dstRect,
        Paint()..filterQuality = FilterQuality.high,
      );
      final outImage = await imgRec.endRecording().toImage(dims.width, dims.height);
      final expandedData = await outImage.toByteData(format: ui.ImageByteFormat.png);

      // 2. 生成对应遮罩 PNG：保留原图内部（不透明 alpha=255），外扩区域与边缘羽化带设为透明（alpha=0）
      final maskRec = ui.PictureRecorder();
      final maskCanvas = Canvas(maskRec, Rect.fromLTWH(0, 0, outW, outH));
      final overlap = _seamOverlapPx.clamp(0.0, math.min(imgW, imgH) * 0.25);
      final keepRect = Rect.fromLTRB(
        imgLeft + (_padLeft > 0.005 ? overlap : 0),
        imgTop + (_padTop > 0.005 ? overlap : 0),
        imgLeft + imgW - (_padRight > 0.005 ? overlap : 0),
        imgTop + imgH - (_padBottom > 0.005 ? overlap : 0),
      );
      if (keepRect.width > 1 && keepRect.height > 1) {
        maskCanvas.drawRect(
          keepRect,
          Paint()..color = const Color(0xFF000000),
        );
      }
      final maskImg = await maskRec.endRecording().toImage(dims.width, dims.height);
      final maskData = await maskImg.toByteData(format: ui.ImageByteFormat.png);

      if (mounted && expandedData != null && maskData != null) {
        Navigator.of(context).pop(
          OutpaintExportResult(
            expandedImagePng: expandedData.buffer.asUint8List(),
            maskPng: maskData.buffer.asUint8List(),
            width: dims.width,
            height: dims.height,
            suggestedAspectRatio: _selectedRatioPreset,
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
    final dims = base != null ? _computeOutputDimensions(base) : null;

    return Scaffold(
      backgroundColor: const Color(0xFF0B0B0F),
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('可视化扩图 (Outpaint)', style: TextStyle(fontSize: 16)),
            if (dims != null)
              Text(
                '输出 ${dims.width} × ${dims.height} px（拖动画面可调整位置）',
                style: const TextStyle(fontSize: 11, color: Colors.white60),
              ),
          ],
        ),
        actions: [
          IconButton(
            onPressed: _hasExpansion ? _resetPadding : null,
            tooltip: '重置外扩',
            icon: const Icon(Icons.restart_alt_rounded),
          ),
          TextButton.icon(
            onPressed: (!_hasExpansion || _exporting) ? null : _exportOutpaint,
            icon: _exporting
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.check_rounded, size: 18),
            label: const Text('应用', maxLines: 1, softWrap: false),
          ),
        ],
      ),
      body: base == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                // 交互式外扩画布预览
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final totalW = 1.0 + _padLeft + _padRight;
                        final totalH = 1.0 + _padTop + _padBottom;
                        final outRatio = (base.width * totalW) / (base.height * totalH);

                        double canvasW = constraints.maxWidth;
                        double canvasH = canvasW / outRatio;
                        if (canvasH > constraints.maxHeight) {
                          canvasH = constraints.maxHeight;
                          canvasW = canvasH * outRatio;
                        }

                        final imgRect = Rect.fromLTWH(
                          (_padLeft / totalW) * canvasW,
                          (_padTop / totalH) * canvasH,
                          (1.0 / totalW) * canvasW,
                          (1.0 / totalH) * canvasH,
                        );

                        return Center(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onPanUpdate: (d) {
                              final sumH = _padLeft + _padRight;
                              final sumV = _padTop + _padBottom;
                              if (sumH <= 0.001 && sumV <= 0.001) return;
                              setState(() {
                                if (sumH > 0.001 && imgRect.width > 1) {
                                  final delta = d.delta.dx / imgRect.width;
                                  final nextL = (_padLeft + delta).clamp(0.0, sumH);
                                  _padLeft = nextL;
                                  _padRight = (sumH - nextL).clamp(0.0, sumH);
                                }
                                if (sumV > 0.001 && imgRect.height > 1) {
                                  final delta = d.delta.dy / imgRect.height;
                                  final nextT = (_padTop + delta).clamp(0.0, sumV);
                                  _padTop = nextT;
                                  _padBottom = (sumV - nextT).clamp(0.0, sumV);
                                }
                              });
                            },
                            child: SizedBox(
                              width: canvasW,
                              height: canvasH,
                              child: CustomPaint(
                                painter: _OutpaintCanvasPainter(
                                  baseImage: base,
                                  imageRect: imgRect,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),

                // 底部控制区：快捷倍率、目标比例与四向微调滑块
                Material(
                  color: const Color(0xFF141418),
                  child: SafeArea(
                    top: false,
                    minimum: const EdgeInsets.only(bottom: 10),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                      decoration: const BoxDecoration(
                        border: Border(top: BorderSide(color: Color(0xFF27272E))),
                      ),
                      child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 快捷倍率 & 目标画幅预设
                        SizedBox(
                          height: 34,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            children: [
                              _PresetPill(
                                label: '1.25×',
                                onTap: () => _applyZoomOut(1.25),
                              ),
                              const SizedBox(width: 6),
                              _PresetPill(
                                label: '1.5×',
                                onTap: () => _applyZoomOut(1.5),
                              ),
                              const SizedBox(width: 6),
                              _PresetPill(
                                label: '2×',
                                onTap: () => _applyZoomOut(2.0),
                              ),
                              const SizedBox(width: 10),
                              for (final preset in const [
                                ('1:1', 1.0),
                                ('16:9', 16 / 9),
                                ('9:16', 9 / 16),
                                ('4:3', 4 / 3),
                                ('3:4', 3 / 4),
                                ('3:2', 3 / 2),
                                ('2:3', 2 / 3),
                              ]) ...[
                                _PresetPill(
                                  label: preset.$1,
                                  selected: _selectedRatioPreset == preset.$1,
                                  onTap: () =>
                                      _applyTargetRatio(preset.$1, preset.$2),
                                ),
                                const SizedBox(width: 6),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),

                        // 四向外扩滑块（2×2 紧凑布局）
                        Row(
                          children: [
                            Expanded(
                              child: _PadSlider(
                                label: '左',
                                value: _padLeft,
                                onChanged: (v) => setState(() {
                                  _padLeft = v;
                                  _selectedRatioPreset = null;
                                }),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _PadSlider(
                                label: '右',
                                value: _padRight,
                                onChanged: (v) => setState(() {
                                  _padRight = v;
                                  _selectedRatioPreset = null;
                                }),
                              ),
                            ),
                          ],
                        ),
                        Row(
                          children: [
                            Expanded(
                              child: _PadSlider(
                                label: '上',
                                value: _padTop,
                                onChanged: (v) => setState(() {
                                  _padTop = v;
                                  _selectedRatioPreset = null;
                                }),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _PadSlider(
                                label: '下',
                                value: _padBottom,
                                onChanged: (v) => setState(() {
                                  _padBottom = v;
                                  _selectedRatioPreset = null;
                                }),
                              ),
                            ),
                          ],
                        ),
                        Row(
                          children: [
                            const Text(
                              '接缝重叠',
                              style: TextStyle(color: Colors.white70, fontSize: 11.5),
                            ),
                            Expanded(
                              child: Slider(
                                value: _seamOverlapPx,
                                min: 0,
                                max: 24,
                                divisions: 12,
                                onChanged: (v) => setState(() => _seamOverlapPx = v),
                              ),
                            ),
                            SizedBox(
                              width: 42,
                              child: Text(
                                '${_seamOverlapPx.round()}px',
                                textAlign: TextAlign.right,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                ),
              ],
            ),
    );
  }
}

class _PresetPill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _PresetPill({
    required this.label,
    this.selected = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? Colors.white : const Color(0xFF22222A),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? Colors.white : const Color(0xFF34343F),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.black : Colors.white,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _PadSlider extends StatelessWidget {
  final String label;
  final double value;
  final ValueChanged<double> onChanged;

  const _PadSlider({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 18,
          child: Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2.5,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            ),
            child: Slider(
              value: value.clamp(0.0, 1.2),
              min: 0,
              max: 1.2,
              onChanged: onChanged,
            ),
          ),
        ),
        SizedBox(
          width: 36,
          child: Text(
            '${(value * 100).round()}%',
            textAlign: TextAlign.right,
            style: const TextStyle(color: Colors.white60, fontSize: 11),
          ),
        ),
      ],
    );
  }
}

class _OutpaintCanvasPainter extends CustomPainter {
  final ui.Image baseImage;
  final Rect imageRect;

  _OutpaintCanvasPainter({
    required this.baseImage,
    required this.imageRect,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // 1. 绘制透明棋盘格表示待 AI 补全的外扩区
    const tile = 12.0;
    final lightPaint = Paint()..color = const Color(0xFF2B2B33);
    final darkPaint = Paint()..color = const Color(0xFF1E1E24);
    canvas.drawRect(Offset.zero & size, darkPaint);
    for (double y = 0; y < size.height; y += tile) {
      for (double x = 0; x < size.width; x += tile) {
        if (((x ~/ tile) + (y ~/ tile)).isEven) {
          canvas.drawRect(
            Rect.fromLTWH(
              x,
              y,
              math.min(tile, size.width - x),
              math.min(tile, size.height - y),
            ),
            lightPaint,
          );
        }
      }
    }

    // 2. 绘制原图
    canvas.drawImageRect(
      baseImage,
      Rect.fromLTWH(0, 0, baseImage.width.toDouble(), baseImage.height.toDouble()),
      imageRect,
      Paint()..filterQuality = FilterQuality.medium,
    );

    // 3. 原图边界高亮线
    canvas.drawRect(
      imageRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Colors.white.withValues(alpha: 0.9),
    );

    // 4. 外扩画布外框线
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = Colors.white54,
    );
  }

  @override
  bool shouldRepaint(covariant _OutpaintCanvasPainter oldDelegate) => true;
}
