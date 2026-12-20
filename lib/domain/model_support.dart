import '../models/api_profile.dart';
import 'model_catalog.dart';

class UnsupportedModelEntry {
  final String model;
  final String reason;

  const UnsupportedModelEntry({required this.model, required this.reason});
}

enum ModelSupportRole { any, image, text }

/// 统一判断模型是否受支持（移植自 reference `modelSupport.ts`）
class ModelSupport {
  static final List<RegExp> _nonGenerationPatterns = [
    RegExp(r'(?:^|/)whisper(?:$|[-_./])'),
    RegExp(r'(?:^|/)tts(?:$|[-_./])|[-_/]tts(?:$|[-_./])'),
    RegExp(r'[-_/]live(?:$|[-_./])'),
    RegExp(r'[-_/]transcribe(?:$|[-_./])'),
    RegExp(r'embedding'),
    RegExp(r'(?:^|/)omni-moderation(?:$|[-_./])'),
    RegExp(r'(?:^|/)veo(?:$|[-_./\d])'),
    RegExp(r'(?:^|/)lyria(?:$|[-_./\d])'),
    RegExp(r'(?:^|/)genie(?:$|[-_./\d])'),
    RegExp(r'(?:^|/)aqa(?:$|[-_./])'),
    RegExp(r'(?:^|/)babbage(?:$|[-_./])'),
    RegExp(r'(?:^|/)davinci(?:$|[-_./])'),
    RegExp(r'(?:^|/)learnlm(?:$|[-_./\d])'),
    RegExp(r'(?:^|/)gemma(?:$|[-_./\d])'),
  ];

  static final List<RegExp> _legacyTextPatterns = [
    RegExp(r'(?:^|/)gpt-3\.5(?:$|[-_./])'),
    RegExp(r'(?:^|/)gpt-4o?(?:$|[-_./])'),
    RegExp(r'(?:^|/)chatgpt-4o(?:$|[-_./])'),
    RegExp(r'(?:^|/)o1(?:$|[-_./])'),
    RegExp(r'(?:^|/)o3(?:$|[-_./])'),
    RegExp(r'(?:^|/)o4-mini(?:$|[-_./])'),
  ];

  static ({int major, int minor})? _parseSeedreamVersion(String normalized) {
    final match = RegExp(
      r'(?:^|/)(?:doubao-)?seedream[-_/ ]*v?(\d+)(?:[._-](\d+))?(?:$|[-_./ ])',
    ).firstMatch(normalized);
    if (match == null || match.group(1)!.length >= 4) return null;
    final major = int.parse(match.group(1)!);
    final minorStr = match.group(2);
    final minor =
        (minorStr != null && minorStr.length < 4) ? int.parse(minorStr) : 0;
    return (major: major, minor: minor);
  }

  static bool isSeedream55Plus(String model) {
    final v = _parseSeedreamVersion(ModelCatalog.normalizeModelId(model));
    if (v == null) return false;
    return v.major > 5 || (v.major == 5 && v.minor >= 5);
  }

  static bool _isSupportedNanoBanana(String normalized) {
    return RegExp(
      r'(?:^|/)(?:gemini-)?nano[-_]?banana[-_/ ]?v?(?:pro|example|[2-9]|[1-9]\d)(?:$|[\s,._/-])',
    ).hasMatch(normalized);
  }

  static bool _isNanoBanana(String normalized) {
    return _isSupportedNanoBanana(normalized) ||
        RegExp(r'(?:^|/)(?:gemini-)?nano[-_]?banana(?:$|[-_./ \d])')
            .hasMatch(normalized);
  }

  static bool _isGemini3Plus(String normalized) {
    return RegExp(r'(?:^|/)gemini-(?:[3-9]|[1-9]\d+)(?:$|[-_./])')
        .hasMatch(normalized);
  }

  static bool _isGeminiTextCandidate(String normalized) {
    return (_isGemini3Plus(normalized) ||
            RegExp(r'(?:^|/)gemini-example(?:$|[-_./])').hasMatch(normalized)) &&
        !ModelCatalog.isGeminiImageModel(normalized);
  }

  static bool _isGoogleSupportedModel(String normalized) {
    return _isGemini3Plus(normalized) ||
        _isSupportedNanoBanana(normalized) ||
        RegExp(r'(?:^|/)gemini-(?:example(?:-image)?|image)(?:$|[-_./])')
            .hasMatch(normalized);
  }

  static bool _isKnownImageModel(String normalized) {
    return ModelCatalog.isGptImageModel(normalized) ||
        ModelCatalog.isGeminiImageModel(normalized) ||
        ModelCatalog.isGrokImageModel(normalized) ||
        ModelCatalog.isSeedreamModel(normalized);
  }

  /// 返回 null 表示受支持；否则返回原因说明
  static String? getUnsupportedReason({
    required String provider,
    required String model,
    ModelSupportRole role = ModelSupportRole.any,
    CustomProviderDefinition? customProvider,
    bool isEnglish = false,
  }) {
    final normalized = ModelCatalog.normalizeModelId(model);
    if (normalized.isEmpty) return null;

    if (role != ModelSupportRole.text &&
        !BuiltInProviders.isBuiltIn(provider) &&
        customProvider != null &&
        customProvider.resolveForModel(model.trim()).imageSize != null) {
      return null;
    }

    if (RegExp(r'(?:^|/)dall-?e(?:$|[-_./\d])').hasMatch(normalized)) {
      return isEnglish ? 'DALL·E models are not supported' : '不支持 DALL·E 系列模型';
    }

    final gptImageVersion = ModelCatalog.parseGptImageVersion(normalized);
    if (gptImageVersion != null && gptImageVersion.major < 2) {
      return isEnglish
          ? 'Only GPT Image 2+ models are supported'
          : '仅支持 GPT Image 2 及以上图像模型';
    }

    if (RegExp(r'(?:^|/)imagen(?:$|[-_./\d])').hasMatch(normalized)) {
      return isEnglish
          ? 'Google Imagen is deprecated; use Nano Banana instead'
          : 'Google 已下线 Imagen 系列，请改用 Nano Banana';
    }

    if (_nonGenerationPatterns.any((p) => p.hasMatch(normalized))) {
      return isEnglish
          ? 'Not a supported image or text generation model'
          : '此模型不是支持的文本或图像生成模型';
    }

    if (_isNanoBanana(normalized) && !_isSupportedNanoBanana(normalized)) {
      return isEnglish
          ? 'Only Gemini 3 (Nano Banana Pro / 2 / 3)+ image models are supported'
          : '仅支持 Gemini 3（Nano Banana Pro / 2 / 3）及以上图像模型';
    }

    final geminiMatch =
        RegExp(r'(?:^|/)gemini-(\d+)(?:\.(\d+))?(?:$|[-_./])')
            .firstMatch(normalized);
    if (geminiMatch != null && int.parse(geminiMatch.group(1)!) < 3) {
      if (ModelCatalog.isGeminiImageModel(normalized)) {
        return isEnglish
            ? 'Only Gemini 3 (Nano Banana Pro / 2 / 3)+ image models are supported'
            : '仅支持 Gemini 3（Nano Banana Pro / 2 / 3）及以上图像模型';
      }
      return isEnglish
          ? 'Only Gemini 3+ text models are supported'
          : '仅支持 Gemini 3 及以上文本模型';
    }

    if (RegExp(r'(?:^|/)gemini-pro(?:-vision)?(?:$|[-_/])')
        .hasMatch(normalized)) {
      return isEnglish
          ? 'Only Gemini 3+ text models are supported'
          : '仅支持 Gemini 3 及以上文本模型';
    }

    if (ModelCatalog.isSeedreamModel(normalized)) {
      final v = _parseSeedreamVersion(normalized);
      if (v != null && (v.major < 5 || (v.major == 5 && v.minor < 5))) {
        return isEnglish
            ? 'Only Seedream 5.5+ models are supported'
            : '仅支持 Seedream 5.5 及以上模型';
      }
    }

    if (RegExp(r'(?:^|/)grok-2-image(?:$|[-_./])').hasMatch(normalized) ||
        RegExp(r'(?:^|/)grok-imagine(?:-image)?[-_/]v?1(?:[._-]\d+)?(?:$|[-_./])')
            .hasMatch(normalized)) {
      return isEnglish
          ? 'Only Grok Imagine Image 2.0+ models are supported'
          : '仅支持 Grok Imagine Image 2.0 及以上图像模型';
    }

    if (_legacyTextPatterns.any((p) => p.hasMatch(normalized))) {
      return isEnglish
          ? 'Legacy text model not supported; use GPT-5+ instead'
          : '不支持过旧的文本模型，请使用 GPT-5 及以上文本模型';
    }

    if (provider == BuiltInProviders.bytedance && !isSeedream55Plus(normalized)) {
      return isEnglish
          ? 'ByteDance provider only supports Seedream 5.5+ models'
          : '字节跳动供应商仅支持 Seedream 5.5 及以上模型';
    }

    if (provider == BuiltInProviders.xai &&
        !ModelCatalog.isGrokImageModel(normalized)) {
      return isEnglish
          ? 'xAI provider only supports Grok Imagine Image 2.0+ models'
          : 'xAI 供应商仅支持 Grok Imagine Image 2.0 及以上图像模型';
    }

    if (RegExp(r'(?:^|/)grok(?:$|[-_./])').hasMatch(normalized) &&
        RegExp(r'[-_/]video(?:$|[-_./])').hasMatch(normalized)) {
      return isEnglish
          ? 'Not a supported image or text generation model'
          : '此模型不是支持的文本或图像生成模型';
    }

    if (provider == BuiltInProviders.google &&
        !_isGoogleSupportedModel(normalized)) {
      return isEnglish
          ? 'Google provider only supports Gemini 3+ models'
          : 'Google 供应商仅支持 Gemini 3 及以上文本或图像模型';
    }

    if (role == ModelSupportRole.text && _isKnownImageModel(normalized)) {
      return isEnglish
          ? 'Image model cannot be used as a text model'
          : '此模型为图像模型，不支持作为文本模型使用';
    }
    if (role == ModelSupportRole.image && _isGeminiTextCandidate(normalized)) {
      return isEnglish
          ? 'Text model cannot generate images directly'
          : '此模型为文本模型，不支持直接生成图像';
    }

    return null;
  }

  static ({List<String> supported, List<UnsupportedModelEntry> unsupported})
      partitionModels({
    required String provider,
    required List<String> models,
    ModelSupportRole role = ModelSupportRole.any,
    CustomProviderDefinition? customProvider,
    bool isEnglish = false,
  }) {
    final supported = <String>[];
    final unsupported = <UnsupportedModelEntry>[];
    for (final m in models) {
      final reason = getUnsupportedReason(
        provider: provider,
        model: m,
        role: role,
        customProvider: customProvider,
        isEnglish: isEnglish,
      );
      if (reason != null) {
        unsupported.add(UnsupportedModelEntry(model: m, reason: reason));
      } else {
        supported.add(m);
      }
    }
    return (supported: supported, unsupported: unsupported);
  }
}
