import '../models/task_models.dart';

/// 自定义服务商单参数动态约束（兼容 reference `ImageParameterLimit`）
class ImageParameterLimit {
  final bool disabled;
  final num? min;
  final num? max;
  final List<dynamic>? allowed;
  final List<dynamic>? excluded;
  final bool required;

  const ImageParameterLimit({
    this.disabled = false,
    this.min,
    this.max,
    this.allowed,
    this.excluded,
    this.required = false,
  });

  factory ImageParameterLimit.fromJson(dynamic raw) {
    if (raw == false) {
      return const ImageParameterLimit(disabled: true);
    }
    if (raw is Map) {
      return ImageParameterLimit(
        disabled: false,
        min: raw['min'] as num?,
        max: raw['max'] as num?,
        allowed: raw['allowed'] is List ? List<dynamic>.from(raw['allowed'] as List) : null,
        excluded: raw['excluded'] is List ? List<dynamic>.from(raw['excluded'] as List) : null,
        required: raw['required'] == true,
      );
    }
    return const ImageParameterLimit();
  }

  dynamic toJson() {
    if (disabled) return false;
    return {
      if (min != null) 'min': min,
      if (max != null) 'max': max,
      if (allowed != null) 'allowed': allowed,
      if (excluded != null) 'excluded': excluded,
      if (required) 'required': true,
    };
  }
}

/// 自定义服务商能力规则（兼容 reference `ImageCapabilityRule`）
class ImageCapabilityRule {
  final Map<String, dynamic>? when;
  final Map<String, ImageParameterLimit> params;
  final String? reason;

  const ImageCapabilityRule({
    this.when,
    required this.params,
    this.reason,
  });

  factory ImageCapabilityRule.fromJson(Map<String, dynamic> json) {
    final rawParams = json['params'];
    final parsedParams = <String, ImageParameterLimit>{};
    if (rawParams is Map) {
      rawParams.forEach((k, v) {
        parsedParams['$k'] = ImageParameterLimit.fromJson(v);
      });
    }
    return ImageCapabilityRule(
      when: json['when'] is Map ? Map<String, dynamic>.from(json['when'] as Map) : null,
      params: parsedParams,
      reason: json['reason'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        if (when != null && when!.isNotEmpty) 'when': when,
        'params': params.map((k, v) => MapEntry(k, v.toJson())),
        if (reason != null && reason!.isNotEmpty) 'reason': reason,
      };
}

class ResolvedCapabilityConstraints {
  final Set<String> disabledParams;
  final Map<String, String> disabledReasons;
  final Map<String, Set<String>> excludedValues;
  final Map<String, Set<String>> allowedValues;
  final Map<String, ({num? min, num? max})> numericRanges;

  const ResolvedCapabilityConstraints({
    this.disabledParams = const {},
    this.disabledReasons = const {},
    this.excludedValues = const {},
    this.allowedValues = const {},
    this.numericRanges = const {},
  });

  bool isParamDisabled(String key) => disabledParams.contains(key);

  List<String> filterOptions(String key, List<String> options) {
    final allowed = allowedValues[key];
    final excluded = excludedValues[key];
    var result = options;
    if (allowed != null && allowed.isNotEmpty) {
      result = result.where((o) => allowed.contains(o)).toList();
    }
    if (excluded != null && excluded.isNotEmpty) {
      result = result.where((o) => !excluded.contains(o)).toList();
    }
    return result;
  }
}

/// 评估自定义服务商的 `capabilityRules` 与 `disabledParameterValues`
class CapabilityRulesEngine {
  static ResolvedCapabilityConstraints evaluate({
    required TaskParams params,
    required int inputImageCount,
    bool hasMask = false,
    List<ImageCapabilityRule> rules = const [],
    Map<String, List<String>> disabledParameterValues = const {},
  }) {
    final disabledParams = <String>{};
    final disabledReasons = <String, String>{};
    final excludedValues = <String, Set<String>>{};
    final allowedValues = <String, Set<String>>{};
    final numericRanges = <String, ({num? min, num? max})>{};

    // 1. 静态 disabledParameterValues
    disabledParameterValues.forEach((paramKey, values) {
      if (values.isNotEmpty) {
        excludedValues.putIfAbsent(paramKey, () => <String>{}).addAll(values);
      }
    });

    // 2. 动态 capabilityRules
    final context = <String, dynamic>{
      'mode': inputImageCount > 0 ? 'edit' : 'generate',
      'input_image_count': inputImageCount,
      'mask': hasMask,
      'size': params.size,
      'aspect_ratio': params.aspectRatio ?? 'auto',
      'resolution': params.resolution ?? '1K',
      'quality': params.quality,
      'complexity': params.complexity,
      'output_format': params.outputFormat,
      'output_compression': params.outputCompression,
      'moderation': params.moderation,
      'safety_tolerance': params.safetyTolerance,
      'n': params.n,
      'transparent_output': params.transparentOutput,
      'background': params.background,
      'watermark': params.watermark,
      'google_search': params.googleSearch,
      'image_search': params.imageSearch,
      'thinking_level': params.thinkingLevel,
      'frame_count': params.frameCount,
      'frame_duration_ms': params.frameDurationMs,
    };

    for (final rule in rules) {
      if (!_matchesWhen(rule.when, context)) continue;
      rule.params.forEach((key, limit) {
        if (limit.disabled) {
          disabledParams.add(key);
          if (rule.reason != null && rule.reason!.isNotEmpty) {
            disabledReasons[key] = rule.reason!;
          }
          return;
        }
        if (limit.excluded != null && limit.excluded!.isNotEmpty) {
          excludedValues
              .putIfAbsent(key, () => <String>{})
              .addAll(limit.excluded!.map((e) => '$e'));
        }
        if (limit.allowed != null && limit.allowed!.isNotEmpty) {
          final nextSet = limit.allowed!.map((e) => '$e').toSet();
          if (allowedValues.containsKey(key)) {
            allowedValues[key] = allowedValues[key]!.intersection(nextSet);
          } else {
            allowedValues[key] = nextSet;
          }
        }
        if (limit.min != null || limit.max != null) {
          final prev = numericRanges[key];
          final nextMin = _maxNum(prev?.min, limit.min);
          final nextMax = _minNum(prev?.max, limit.max);
          numericRanges[key] = (min: nextMin, max: nextMax);
        }
      });
    }

    return ResolvedCapabilityConstraints(
      disabledParams: disabledParams,
      disabledReasons: disabledReasons,
      excludedValues: excludedValues,
      allowedValues: allowedValues,
      numericRanges: numericRanges,
    );
  }

  static bool _matchesWhen(
    Map<String, dynamic>? when,
    Map<String, dynamic> context,
  ) {
    if (when == null || when.isEmpty) return true;
    for (final entry in when.entries) {
      final actual = context[entry.key];
      final expected = entry.value;
      if (expected is List) {
        if (!expected.any((e) => _valuesEqual(actual, e))) return false;
      } else if (expected is Map) {
        if (actual is! num) return false;
        final min = expected['min'];
        final max = expected['max'];
        if (min is num && actual < min) return false;
        if (max is num && actual > max) return false;
      } else {
        if (!_valuesEqual(actual, expected)) return false;
      }
    }
    return true;
  }

  static bool _valuesEqual(dynamic a, dynamic b) {
    if (a == b) return true;
    if (a == null || b == null) return false;
    return '$a' == '$b';
  }

  static num? _maxNum(num? a, num? b) {
    if (a == null) return b;
    if (b == null) return a;
    return a > b ? a : b;
  }

  static num? _minNum(num? a, num? b) {
    if (a == null) return b;
    if (b == null) return a;
    return a < b ? a : b;
  }
}
