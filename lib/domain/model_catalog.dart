import '../models/api_profile.dart';
import '../models/task_models.dart';
import 'capability_rules.dart';

enum ImageModelFamily {
  gptImage,
  gemini,
  grok,
  seedream,
  custom,
}

enum ImageSizeMode {
  pixels,
  aspectRatio,
  seedream,
}

class ModelCapabilities {
  final ImageModelFamily family;
  final ImageSizeMode sizeMode;
  final int maxInputImages;
  final bool supportsQuality;
  final List<String> qualityOptions;
  final bool supportsOutputFormat;
  final List<String> outputFormats;
  final bool supportsBackground;
  final bool supportsComplexity;
  final bool supportsModeration;
  final bool supportsSafetyTolerance;
  final bool supportsCompression;
  final bool supportsMask;
  final bool supportsMarkup;
  final bool supportsWatermark;
  final bool supportsGoogleSearch;
  final bool supportsImageSearch;
  final bool supportsThinkingLevel;
  final List<String> aspectRatios;
  final List<String> resolutions;
  final ResolvedCapabilityConstraints constraints;

  const ModelCapabilities({
    required this.family,
    required this.sizeMode,
    this.maxInputImages = 16,
    this.supportsQuality = false,
    this.qualityOptions = const ['auto', 'low', 'medium', 'high'],
    this.supportsOutputFormat = true,
    this.outputFormats = const ['png', 'jpeg', 'webp'],
    this.supportsBackground = false,
    this.supportsComplexity = false,
    this.supportsModeration = false,
    this.supportsSafetyTolerance = false,
    this.supportsCompression = false,
    this.supportsMask = false,
    this.supportsMarkup = false,
    this.supportsWatermark = false,
    this.supportsGoogleSearch = false,
    this.supportsImageSearch = false,
    this.supportsThinkingLevel = false,
    this.aspectRatios = const [
      'auto', '1:1', '2:3', '3:2', '3:4', '4:3', '4:5', '5:4', '9:16', '16:9', '21:9'
    ],
    this.resolutions = const ['1K', '2K', '4K'],
    this.constraints = const ResolvedCapabilityConstraints(),
  });
}

class ModelCatalog {
  /// OpenAI Images API 在 output_format=svg 且未单独指定 svgModel 时的默认文本模型
  static const String defaultSvgModel = 'gpt-6.2-sol';
  static String normalizeModelId(String model) =>
      model.trim().toLowerCase().replaceFirst(RegExp(r'^models/'), '');

  static bool isSeedreamModel(String model) =>
      RegExp(r'(?:^|/)(?:doubao-)?seedream(?:$|[-_./ \d]|v\d)')
          .hasMatch(normalizeModelId(model));

  static bool isNanoBanana3(String model) =>
      RegExp(r'(?:^|/)(?:gemini-)?nano[-_]?banana[-_/ ]?v?3(?:$|[-_./])')
          .hasMatch(normalizeModelId(model));

  static bool isGeminiImageModel(String model) {
    final m = normalizeModelId(model);
    return RegExp(r'(?:^|/)gemini-[^/]*image').hasMatch(m) ||
        RegExp(r'(?:^|/)(?:gemini-)?nano[-_]?banana').hasMatch(m);
  }

  static bool isGrokImageModel(String model) {
    final m = normalizeModelId(model);
    return !RegExp(r'[-_/]video(?:$|[-_./])').hasMatch(m) &&
        RegExp(r'(?:^|/)grok-[^/]*image|(?:^|/)grok-imagine[-_/]v?\d').hasMatch(m);
  }

  static bool isGptImageModel(String model) =>
      RegExp(r'(?:^|[/\-_])gpt-image-').hasMatch(normalizeModelId(model));

  static ({int major, int minor})? parseGptImageVersion(String model) {
    final match = RegExp(r'(?:^|[/\-_])gpt-image-(\d+)(?:\.(\d+))?(?:$|[-./_ ])')
        .firstMatch(normalizeModelId(model));
    if (match == null) return null;
    return (
      major: int.parse(match.group(1)!),
      minor: int.tryParse(match.group(2) ?? '0') ?? 0,
    );
  }

  static bool isGptImage25Plus(String model) {
    final v = parseGptImageVersion(model);
    if (v == null) return false;
    return v.major > 2 || (v.major == 2 && v.minor >= 5);
  }

  static bool isGptImage26Plus(String model) {
    final v = parseGptImageVersion(model);
    if (v == null) return false;
    return v.major > 2 || (v.major == 2 && v.minor >= 6);
  }

  static ImageModelFamily detectFamily(ApiProfile profile, [String? overrideModel]) {
    final model = overrideModel ?? profile.activeModel;
    if (profile.provider == BuiltInProviders.google) return ImageModelFamily.gemini;
    if (profile.provider == BuiltInProviders.xai) return ImageModelFamily.grok;
    if (profile.provider == BuiltInProviders.bytedance) return ImageModelFamily.seedream;
    if (!BuiltInProviders.isBuiltIn(profile.provider)) {
      if (isGeminiImageModel(model)) return ImageModelFamily.gemini;
      if (isGrokImageModel(model)) return ImageModelFamily.grok;
      if (isSeedreamModel(model)) return ImageModelFamily.seedream;
      return ImageModelFamily.custom;
    }
    if (isSeedreamModel(model)) return ImageModelFamily.seedream;
    if (isGeminiImageModel(model)) return ImageModelFamily.gemini;
    if (isGrokImageModel(model)) return ImageModelFamily.grok;
    return ImageModelFamily.gptImage;
  }

  static bool usesNativeGeminiApi(ApiProfile profile, [String? overrideModel]) {
    if (profile.provider == BuiltInProviders.google) return true;
    return profile.provider == BuiltInProviders.newApi &&
        detectFamily(profile, overrideModel) == ImageModelFamily.gemini;
  }

  static bool supportsResponsesApi(String provider) {
    return provider == BuiltInProviders.openai || provider == BuiltInProviders.newApi;
  }

  static bool usesResponsesApi(ApiProfile profile, [String? overrideModel]) {
    final family = detectFamily(profile, overrideModel);
    return supportsResponsesApi(profile.provider) &&
        profile.apiMode == ApiMode.responses &&
        family == ImageModelFamily.gptImage;
  }

  static ModelCapabilities capabilitiesFor(
    ApiProfile profile, [
    String? overrideModel,
    CustomProviderDefinition? customProvider,
    TaskParams? currentParams,
    int inputImageCount = 0,
    bool hasMask = false,
  ]) {
    final model = overrideModel ?? profile.activeModel;
    final family = detectFamily(profile, model);
    final resolvedCustom = customProvider?.resolveForModel(model);
    final customImageSize = resolvedCustom?.imageSize;
    final constraints = resolvedCustom != null &&
            (resolvedCustom.capabilityRules.isNotEmpty ||
                resolvedCustom.disabledParameterValues.isNotEmpty)
        ? CapabilityRulesEngine.evaluate(
            params: currentParams ?? const TaskParams(),
            inputImageCount: inputImageCount,
            hasMask: hasMask,
            rules: resolvedCustom.capabilityRules,
            disabledParameterValues: resolvedCustom.disabledParameterValues,
          )
        : const ResolvedCapabilityConstraints();

    ModelCapabilities applyCustomImageSize(ModelCapabilities base) {
      var sizeMode = base.sizeMode;
      var aspectRatios = base.aspectRatios;
      var resolutions = base.resolutions;
      if (customImageSize != null && customImageSize.mode == 'aspect-ratio') {
        sizeMode = ImageSizeMode.aspectRatio;
        if (customImageSize.ratios.isNotEmpty) {
          aspectRatios = customImageSize.ratios;
        }
        if (customImageSize.resolutions.isNotEmpty) {
          resolutions = customImageSize.resolutions;
        }
      }
      final maxInputRange = constraints.numericRanges['input_image_count'];
      final effMaxInput = maxInputRange?.max != null
          ? maxInputRange!.max!.toInt().clamp(0, base.maxInputImages)
          : base.maxInputImages;
      final qualityOpts = constraints.filterOptions('quality', base.qualityOptions);
      final formatOpts = constraints.filterOptions('output_format', base.outputFormats);
      final ratioOpts = constraints.filterOptions('aspect_ratio', aspectRatios);
      final resOpts = constraints.filterOptions('resolution', resolutions);

      return ModelCapabilities(
        family: base.family,
        sizeMode: sizeMode,
        maxInputImages: constraints.isParamDisabled('input_image_count') ? 0 : effMaxInput,
        supportsQuality: base.supportsQuality && !constraints.isParamDisabled('quality') && qualityOpts.isNotEmpty,
        qualityOptions: qualityOpts.isNotEmpty ? qualityOpts : base.qualityOptions,
        supportsOutputFormat: base.supportsOutputFormat && !constraints.isParamDisabled('output_format') && formatOpts.isNotEmpty,
        outputFormats: formatOpts.isNotEmpty ? formatOpts : base.outputFormats,
        supportsBackground: base.supportsBackground && !constraints.isParamDisabled('background'),
        supportsComplexity: base.supportsComplexity && !constraints.isParamDisabled('complexity'),
        supportsModeration: base.supportsModeration && !constraints.isParamDisabled('moderation'),
        supportsSafetyTolerance: base.supportsSafetyTolerance && !constraints.isParamDisabled('safety_tolerance'),
        supportsCompression: base.supportsCompression && !constraints.isParamDisabled('output_compression'),
        supportsMask: base.supportsMask && !constraints.isParamDisabled('mask'),
        supportsMarkup: base.supportsMarkup,
        supportsWatermark: base.supportsWatermark && !constraints.isParamDisabled('watermark'),
        supportsGoogleSearch: base.supportsGoogleSearch && !constraints.isParamDisabled('google_search'),
        supportsImageSearch: base.supportsImageSearch && !constraints.isParamDisabled('image_search'),
        supportsThinkingLevel: base.supportsThinkingLevel && !constraints.isParamDisabled('thinking_level'),
        aspectRatios: ratioOpts.isNotEmpty ? ratioOpts : aspectRatios,
        resolutions: resOpts.isNotEmpty ? resOpts : resolutions,
        constraints: constraints,
      );
    }

    switch (family) {
      case ImageModelFamily.gemini:
        final nb3 = isNanoBanana3(model);
        return applyCustomImageSize(ModelCapabilities(
          family: ImageModelFamily.gemini,
          sizeMode: ImageSizeMode.aspectRatio,
          maxInputImages: 14,
          supportsQuality: false,
          supportsOutputFormat: nb3,
          outputFormats: nb3
              ? (profile.provider == BuiltInProviders.fal
                  ? const ['png', 'jpeg', 'webp', 'svg']
                  : const ['png', 'svg'])
              : const ['png'],
          supportsBackground: nb3,
          supportsSafetyTolerance: profile.provider == BuiltInProviders.fal,
          supportsMask: nb3,
          supportsGoogleSearch: true,
          supportsImageSearch: true,
          supportsThinkingLevel: true,
          resolutions: nb3
              ? const ['512', '1K', '2K', '4K', '8K']
              : const ['512', '1K', '2K', '4K'],
        ));

      case ImageModelFamily.grok:
        final isFalGrok = profile.provider == BuiltInProviders.fal;
        return applyCustomImageSize(ModelCapabilities(
          family: ImageModelFamily.grok,
          sizeMode: ImageSizeMode.aspectRatio,
          maxInputImages: 5,
          supportsQuality: true,
          qualityOptions: const ['auto', 'low', 'medium'],
          supportsOutputFormat: false,
          outputFormats: const ['jpeg'],
          aspectRatios: const [
            'auto', '1:1', '2:3', '3:2', '3:4', '4:3', '9:16', '16:9',
            '21:9', '1:2', '2:1', '9:19.5', '19.5:9', '9:20', '20:9'
          ],
          resolutions: isFalGrok ? const ['1K', '1.5K', '2K'] : const ['1K', '2K'],
        ));

      case ImageModelFamily.seedream:
        return applyCustomImageSize(const ModelCapabilities(
          family: ImageModelFamily.seedream,
          sizeMode: ImageSizeMode.seedream,
          maxInputImages: 10,
          supportsQuality: false,
          supportsOutputFormat: true,
          outputFormats: ['png', 'jpeg'],
          supportsBackground: true,
          supportsWatermark: true,
          resolutions: ['1K', '1.5K', '2K', '4K'],
        ));

      case ImageModelFamily.gptImage:
      case ImageModelFamily.custom:
        final effectiveModel = usesResponsesApi(profile, model) &&
                (profile.imageGenerationModel?.trim().isNotEmpty ?? false)
            ? profile.imageGenerationModel!.trim()
            : model;
        final is25 = isGptImage25Plus(effectiveModel);
        final is26 = isGptImage26Plus(effectiveModel);
        final extendedQuality = is25 && profile.provider != BuiltInProviders.fal;
        return applyCustomImageSize(ModelCapabilities(
          family: family,
          sizeMode: ImageSizeMode.pixels,
          maxInputImages: 16,
          supportsQuality: true,
          qualityOptions: extendedQuality
              ? const ['auto', 'low', 'medium', 'high', 'xhigh', 'max']
              : const ['auto', 'low', 'medium', 'high'],
          supportsOutputFormat: true,
          outputFormats: is26
              ? const ['png', 'jpeg', 'webp', 'svg', 'gif']
              : const ['png', 'jpeg', 'webp'],
          supportsBackground: true,
          supportsComplexity: is26,
          supportsModeration: profile.provider != BuiltInProviders.fal,
          supportsCompression: profile.provider != BuiltInProviders.fal,
          supportsMask: true,
          supportsMarkup: is25,
          resolutions: const ['1K', '2K', '4K'],
        ));
    }
  }
}
