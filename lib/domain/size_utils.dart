import 'dart:math' as math;

class SizeUtils {
  static final RegExp _sizePattern = RegExp(r'^\s*(\d+)\s*[xX×]\s*(\d+)\s*$');
  static final RegExp _ratioPattern =
      RegExp(r'^\s*(\d+(?:\.\d+)?)\s*[:xX×]\s*(\d+(?:\.\d+)?)\s*$');

  static const int _sizeMultiple = 16;
  static const int _maxEdge = 3840;
  static const double _maxAspectRatio = 3.0;
  static const int _minPixels = 655360;
  static const int _maxPixels = 8294400;

  static const List<String> presetRatios = [
    '1:1', '3:2', '2:3', '16:9', '9:16', '4:3', '3:4', '21:9',
  ];

  static const Map<String, int> _tierSide = {
    '1K': 1024,
    '1.5K': 1536,
    '2K': 2048,
    '4K': 2880,
  };

  static ({int width, int height})? parseDimensions(String size) {
    final match = _sizePattern.firstMatch(size);
    if (match == null) return null;
    final w = int.tryParse(match.group(1)!);
    final h = int.tryParse(match.group(2)!);
    if (w == null || h == null || w <= 0 || h <= 0) return null;
    return (width: w, height: h);
  }

  static ({double width, double height})? parseRatio(String ratio) {
    final match = _ratioPattern.firstMatch(ratio);
    if (match == null) return null;
    final w = double.tryParse(match.group(1)!);
    final h = double.tryParse(match.group(2)!);
    if (w == null || h == null || w <= 0 || h <= 0) return null;
    return (width: w, height: h);
  }

  static int _roundTo(double value, int multiple) =>
      math.max(multiple, (value / multiple).round() * multiple);

  static int _floorTo(double value, int multiple) =>
      math.max(multiple, (value / multiple).floor() * multiple);

  static int _ceilTo(double value, int multiple) =>
      math.max(multiple, (value / multiple).ceil() * multiple);

  /// 规整像素尺寸以满足 GPT Image 限制（16 的倍数、最大边 3840、比例不超过 3:1）
  static String normalizeImageSize(String size) {
    final dims = parseDimensions(size);
    if (dims == null) return size.trim();
    var w = _roundTo(dims.width.toDouble(), _sizeMultiple);
    var h = _roundTo(dims.height.toDouble(), _sizeMultiple);

    for (var i = 0; i < 4; i++) {
      final maxEdge = math.max(w, h);
      if (maxEdge > _maxEdge) {
        final s = _maxEdge / maxEdge;
        w = _floorTo(w * s, _sizeMultiple);
        h = _floorTo(h * s, _sizeMultiple);
      }
      if (w / h > _maxAspectRatio) {
        w = _floorTo(h * _maxAspectRatio, _sizeMultiple);
      } else if (h / w > _maxAspectRatio) {
        h = _floorTo(w * _maxAspectRatio, _sizeMultiple);
      }
      final pixels = w * h;
      if (pixels > _maxPixels) {
        final s = math.sqrt(_maxPixels / pixels);
        w = _floorTo(w * s, _sizeMultiple);
        h = _floorTo(h * s, _sizeMultiple);
      } else if (pixels < _minPixels) {
        final s = math.sqrt(_minPixels / pixels);
        w = _ceilTo(w * s, _sizeMultiple);
        h = _ceilTo(h * s, _sizeMultiple);
      }
    }
    return '${w}x$h';
  }

  static String normalizeSeedreamSize(String size) {
    final dims = parseDimensions(size);
    if (dims == null) return size.trim();
    var w = dims.width;
    var h = dims.height;
    for (var i = 0; i < 4; i++) {
      w = math.min(w, h * 16);
      h = math.min(h, w * 16);
      final pixels = w * h;
      if (pixels < 921600) {
        final s = math.sqrt(921600 / pixels);
        w = (w * s).ceil();
        h = (h * s).ceil();
      } else if (pixels > _maxPixels) {
        final s = math.sqrt(_maxPixels / pixels);
        w = (w * s).floor();
        h = (h * s).floor();
      }
    }
    return '${w}x$h';
  }

  static String? calculateSizeFromTierAndRatio(
    String tier,
    String ratio, {
    bool seedream = false,
  }) {
    final parsed = parseRatio(ratio);
    if (parsed == null) return null;
    final side = _tierSide[tier] ?? 1024;
    final major = math.max(parsed.width, parsed.height);
    final minor = math.min(parsed.width, parsed.height);
    final shortSide = side / math.sqrt(major / minor);
    final longSide = shortSide * (major / minor);
    final raw = parsed.width >= parsed.height
        ? '${longSide.round()}x${shortSide.round()}'
        : '${shortSide.round()}x${longSide.round()}';
    return seedream ? normalizeSeedreamSize(raw) : normalizeImageSize(raw);
  }

  /// 计算易于阅读的比例标签，例如 `2:3` 或 `≈16:9`
  static String formatAspectRatioBadge(int width, int height) {
    if (width <= 0 || height <= 0) return '';
    final target = width / height;
    const known = [
      ('1:1', 1.0),
      ('2:3', 2 / 3),
      ('3:2', 3 / 2),
      ('3:4', 3 / 4),
      ('4:3', 4 / 3),
      ('4:5', 4 / 5),
      ('5:4', 5 / 4),
      ('9:16', 9 / 16),
      ('16:9', 16 / 9),
      ('21:9', 21 / 9),
      ('1:2', 0.5),
      ('2:1', 2.0),
    ];
    String bestLabel = '$width:$height';
    double bestDiff = double.infinity;
    for (final (label, ratio) in known) {
      final diff = (target - ratio).abs() / ratio;
      if (diff < bestDiff) {
        bestDiff = diff;
        bestLabel = label;
      }
    }
    if (bestDiff < 0.005) return bestLabel;
    if (bestDiff < 0.06) return '≈$bestLabel';
    final g = _gcd(width, height);
    final rw = width ~/ g;
    final rh = height ~/ g;
    if (rw <= 32 && rh <= 32) return '$rw:$rh';
    return '${target.toStringAsFixed(2)}:1';
  }

  static int _gcd(int a, int b) => b == 0 ? a : _gcd(b, a % b);
}
