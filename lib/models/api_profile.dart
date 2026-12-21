import 'dart:convert';
import '../domain/capability_rules.dart';

/// 内置图像服务商标识，参考 CookSleep/gpt_image_playground 的服务商体系
class BuiltInProviders {
  static const String openai = 'openai';
  static const String google = 'google';
  static const String xai = 'xai';
  static const String bytedance = 'bytedance';
  static const String newApi = 'new-api';
  static const String sub2apiAsync = 'sb2api-async';
  static const String fal = 'fal';

  static const List<String> all = [
    openai,
    google,
    xai,
    bytedance,
    newApi,
    sub2apiAsync,
    fal,
  ];

  static bool isBuiltIn(String provider) => all.contains(provider);

  static String displayName(String provider, {bool isEnglish = false}) {
    switch (provider) {
      case openai:
        return 'OpenAI / 兼容接口';
      case google:
        return 'Google Gemini';
      case xai:
        return 'xAI (Grok)';
      case bytedance:
        return isEnglish ? 'ByteDance (Seedream)' : '字节跳动 (Seedream)';
      case newApi:
        return 'New API';
      case sub2apiAsync:
        return isEnglish ? 'sub2api (Async)' : 'sub2api（异步）';
      case fal:
        return 'fal.ai';
      default:
        return provider;
    }
  }

  static String defaultBaseUrl(String provider) {
    switch (provider) {
      case openai:
        return 'https://api.openai.com/v1';
      case google:
        return 'https://generativelanguage.googleapis.com/v1beta';
      case xai:
        return 'https://api.x.ai/v1';
      case bytedance:
        return 'https://ark.cn-beijing.volces.com/api/v3';
      case fal:
        return 'https://fal.run';
      case newApi:
      case sub2apiAsync:
      default:
        return '';
    }
  }

  static String defaultModel(String provider, {String apiMode = 'images'}) {
    switch (provider) {
      case google:
        return 'gemini-nano-banana-3';
      case xai:
        return 'grok-imagine-image-2.0';
      case bytedance:
        return 'doubao-seedream-5-5-261028';
      case fal:
        return 'openai/gpt-image-2.6/sunburst, google/nano-banana-3, xai/grok-imagine-image/v2.0/text-to-image, bytedance/seedream/v5.5/text-to-image';
      case openai:
      case newApi:
      case sub2apiAsync:
      default:
        return apiMode == 'responses' ? 'gpt-6.2-sol' : 'gpt-image-2.6-sunburst';
    }
  }
}

enum ApiMode {
  images,
  responses;

  static ApiMode fromString(String? value) {
    return value == 'responses' ? ApiMode.responses : ApiMode.images;
  }
}

class CustomProviderFileMapping {
  final String field;
  final String source; // 'inputImages' | 'mask'
  final bool array;

  const CustomProviderFileMapping({
    required this.field,
    required this.source,
    this.array = false,
  });

  factory CustomProviderFileMapping.fromJson(Map<String, dynamic> json) {
    return CustomProviderFileMapping(
      field: (json['field'] as String? ?? 'image').trim(),
      source: json['source'] == 'mask' ? 'mask' : 'inputImages',
      array: json['array'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'field': field,
        'source': source,
        if (array) 'array': true,
      };
}

class CustomProviderResultMapping {
  final List<String> imageUrlPaths;
  final List<String> b64JsonPaths;

  const CustomProviderResultMapping({
    this.imageUrlPaths = const ['data.*.url'],
    this.b64JsonPaths = const ['data.*.b64_json'],
  });

  factory CustomProviderResultMapping.fromJson(Map<String, dynamic> json) {
    return CustomProviderResultMapping(
      imageUrlPaths: (json['imageUrlPaths'] as List?)
              ?.whereType<String>()
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList() ??
          const ['data.*.url'],
      b64JsonPaths: (json['b64JsonPaths'] as List?)
              ?.whereType<String>()
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList() ??
          const ['data.*.b64_json'],
    );
  }

  Map<String, dynamic> toJson() => {
        'imageUrlPaths': imageUrlPaths,
        'b64JsonPaths': b64JsonPaths,
      };
}

class CustomProviderSubmitMapping {
  final String path;
  final String method; // 'POST' | 'GET'
  final String contentType; // 'json' | 'multipart'
  final Map<String, String>? query;
  final Map<String, dynamic>? body;
  final Map<String, List<String>>? disabledParameterValues;
  final Map<String, List<dynamic>>? omitValues;
  final List<CustomProviderFileMapping> files;
  final String? taskIdPath;
  final CustomProviderResultMapping? result;

  const CustomProviderSubmitMapping({
    required this.path,
    this.method = 'POST',
    this.contentType = 'json',
    this.query,
    this.body,
    this.disabledParameterValues,
    this.omitValues,
    this.files = const [],
    this.taskIdPath,
    this.result,
  });

  factory CustomProviderSubmitMapping.fromJson(Map<String, dynamic> json) {
    return CustomProviderSubmitMapping(
      path: (json['path'] as String? ?? 'images/generations').trim(),
      method: json['method'] == 'GET' ? 'GET' : 'POST',
      contentType: json['contentType'] == 'multipart' ? 'multipart' : 'json',
      query: (json['query'] as Map?)?.map((k, v) => MapEntry('$k', '$v')),
      body: json['body'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(json['body'] as Map)
          : null,
      disabledParameterValues: _parseDisabledValues(json['disabledParameterValues']),
      omitValues: (json['omitValues'] as Map?)?.map(
        (k, v) => MapEntry('$k', v is List ? List<dynamic>.from(v) : <dynamic>[]),
      ),
      files: (json['files'] as List?)
              ?.whereType<Map>()
              .map((e) => CustomProviderFileMapping.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          const [],
      taskIdPath: json['taskIdPath'] as String?,
      result: json['result'] is Map
          ? CustomProviderResultMapping.fromJson(
              Map<String, dynamic>.from(json['result'] as Map))
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'path': path,
        'method': method,
        'contentType': contentType,
        if (query != null && query!.isNotEmpty) 'query': query,
        if (body != null) 'body': body,
        if (disabledParameterValues != null && disabledParameterValues!.isNotEmpty)
          'disabledParameterValues': disabledParameterValues,
        if (omitValues != null && omitValues!.isNotEmpty) 'omitValues': omitValues,
        if (files.isNotEmpty) 'files': files.map((e) => e.toJson()).toList(),
        if (taskIdPath != null && taskIdPath!.isNotEmpty) 'taskIdPath': taskIdPath,
        if (result != null) 'result': result!.toJson(),
      };
}

Map<String, List<String>>? _parseDisabledValues(dynamic raw) {
  if (raw is! Map) return null;
  final out = <String, List<String>>{};
  raw.forEach((k, v) {
    if (v is List) {
      out['$k'] = v.map((e) => '$e').toList();
    }
  });
  return out.isEmpty ? null : out;
}

List<ImageCapabilityRule> _parseCapabilityRules(dynamic raw) {
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((e) => ImageCapabilityRule.fromJson(Map<String, dynamic>.from(e)))
      .toList();
}

class CustomProviderPollMapping {
  final String path;
  final String method;
  final Map<String, String>? query;
  final int intervalSeconds;
  final String statusPath;
  final List<String> successValues;
  final List<String> failureValues;
  final String? errorPath;
  final CustomProviderResultMapping result;

  const CustomProviderPollMapping({
    required this.path,
    this.method = 'GET',
    this.query,
    this.intervalSeconds = 3,
    required this.statusPath,
    required this.successValues,
    required this.failureValues,
    this.errorPath,
    required this.result,
  });

  factory CustomProviderPollMapping.fromJson(Map<String, dynamic> json) {
    return CustomProviderPollMapping(
      path: (json['path'] as String? ?? 'images/tasks/{task_id}').trim(),
      method: json['method'] == 'POST' ? 'POST' : 'GET',
      query: (json['query'] as Map?)?.map((k, v) => MapEntry('$k', '$v')),
      intervalSeconds: (json['intervalSeconds'] as num?)?.toInt().clamp(1, 30) ?? 3,
      statusPath: (json['statusPath'] as String? ?? 'status').trim(),
      successValues: (json['successValues'] as List?)
              ?.map((e) => '$e')
              .toList() ??
          const ['completed', 'succeeded', 'success'],
      failureValues: (json['failureValues'] as List?)
              ?.map((e) => '$e')
              .toList() ??
          const ['failed', 'error', 'cancelled'],
      errorPath: json['errorPath'] as String?,
      result: json['result'] is Map
          ? CustomProviderResultMapping.fromJson(
              Map<String, dynamic>.from(json['result'] as Map))
          : const CustomProviderResultMapping(),
    );
  }

  Map<String, dynamic> toJson() => {
        'path': path,
        'method': method,
        if (query != null && query!.isNotEmpty) 'query': query,
        'intervalSeconds': intervalSeconds,
        'statusPath': statusPath,
        'successValues': successValues,
        'failureValues': failureValues,
        if (errorPath != null && errorPath!.isNotEmpty) 'errorPath': errorPath,
        'result': result.toJson(),
      };
}

class CustomProviderModelListMapping {
  final String path;
  final String? listPath;
  final String? idPath;

  const CustomProviderModelListMapping({
    required this.path,
    this.listPath,
    this.idPath,
  });

  factory CustomProviderModelListMapping.fromJson(Map<String, dynamic> json) {
    return CustomProviderModelListMapping(
      path: (json['path'] as String? ?? 'models').trim(),
      listPath: json['listPath'] as String?,
      idPath: json['idPath'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'path': path,
        if (listPath != null) 'listPath': listPath,
        if (idPath != null) 'idPath': idPath,
      };
}

class CustomProviderImageSize {
  final String mode; // 'pixels' | 'aspect-ratio'
  final List<String> ratios;
  final List<String> resolutions;

  const CustomProviderImageSize({
    required this.mode,
    this.ratios = const [],
    this.resolutions = const [],
  });

  factory CustomProviderImageSize.fromJson(Map<String, dynamic> json) {
    return CustomProviderImageSize(
      mode: json['mode'] == 'aspect-ratio' ? 'aspect-ratio' : 'pixels',
      ratios: (json['ratios'] as List?)?.whereType<String>().toList() ?? const [],
      resolutions:
          (json['resolutions'] as List?)?.whereType<String>().toList() ?? const [],
    );
  }

  Map<String, dynamic> toJson() => {
        'mode': mode,
        if (ratios.isNotEmpty) 'ratios': ratios,
        if (resolutions.isNotEmpty) 'resolutions': resolutions,
      };
}

class CustomProviderModelOverride {
  final List<String> models;
  final List<ImageCapabilityRule> capabilityRules;
  final Map<String, List<String>>? disabledParameterValues;
  final CustomProviderImageSize? imageSize;
  final CustomProviderSubmitMapping submit;
  final CustomProviderSubmitMapping? editSubmit;
  final CustomProviderPollMapping? poll;

  const CustomProviderModelOverride({
    required this.models,
    this.capabilityRules = const [],
    this.disabledParameterValues,
    this.imageSize,
    required this.submit,
    this.editSubmit,
    this.poll,
  });

  bool matchesModel(String model) {
    final target = model.trim().toLowerCase();
    for (final raw in models) {
      final pattern = raw.trim().toLowerCase();
      if (pattern.isEmpty) continue;
      if (!pattern.contains('*')) {
        if (target == pattern) return true;
        continue;
      }
      final escaped = RegExp.escape(pattern).replaceAll(r'\*', '.*');
      if (RegExp('^$escaped\$').hasMatch(target)) return true;
    }
    return false;
  }

  factory CustomProviderModelOverride.fromJson(Map<String, dynamic> json) {
    return CustomProviderModelOverride(
      models: (json['models'] as List?)?.whereType<String>().toList() ?? const [],
      capabilityRules: _parseCapabilityRules(json['capabilityRules']),
      disabledParameterValues: _parseDisabledValues(json['disabledParameterValues']),
      imageSize: json['imageSize'] is Map
          ? CustomProviderImageSize.fromJson(
              Map<String, dynamic>.from(json['imageSize'] as Map),
            )
          : null,
      submit: CustomProviderSubmitMapping.fromJson(
        json['submit'] is Map
            ? Map<String, dynamic>.from(json['submit'] as Map)
            : const {'path': 'images/generations'},
      ),
      editSubmit: json['editSubmit'] is Map
          ? CustomProviderSubmitMapping.fromJson(
              Map<String, dynamic>.from(json['editSubmit'] as Map),
            )
          : null,
      poll: json['poll'] is Map
          ? CustomProviderPollMapping.fromJson(
              Map<String, dynamic>.from(json['poll'] as Map),
            )
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'models': models,
        if (capabilityRules.isNotEmpty)
          'capabilityRules': capabilityRules.map((e) => e.toJson()).toList(),
        if (disabledParameterValues != null && disabledParameterValues!.isNotEmpty)
          'disabledParameterValues': disabledParameterValues,
        if (imageSize != null) 'imageSize': imageSize!.toJson(),
        'submit': submit.toJson(),
        if (editSubmit != null) 'editSubmit': editSubmit!.toJson(),
        if (poll != null) 'poll': poll!.toJson(),
      };
}

/// 自定义 HTTP 图像服务商配置，完整兼容 gpt_image_playground 的 schema（含 modelOverrides 与 capabilityRules）
class CustomProviderDefinition {
  final String id;
  final String name;
  final CustomProviderModelListMapping? modelList;
  final List<ImageCapabilityRule> capabilityRules;
  final Map<String, List<String>>? disabledParameterValues;
  final CustomProviderImageSize? imageSize;
  final CustomProviderSubmitMapping submit;
  final CustomProviderSubmitMapping? editSubmit;
  final CustomProviderPollMapping? poll;
  final List<CustomProviderModelOverride> modelOverrides;

  const CustomProviderDefinition({
    required this.id,
    required this.name,
    this.modelList,
    this.capabilityRules = const [],
    this.disabledParameterValues,
    this.imageSize,
    required this.submit,
    this.editSubmit,
    this.poll,
    this.modelOverrides = const [],
  });

  /// 按模型 ID 顺序匹配 modelOverrides（支持 * 通配符），返回实际生效的映射
  ({
    CustomProviderSubmitMapping submit,
    CustomProviderSubmitMapping? editSubmit,
    CustomProviderPollMapping? poll,
    CustomProviderImageSize? imageSize,
    List<ImageCapabilityRule> capabilityRules,
    Map<String, List<String>> disabledParameterValues,
  }) resolveForModel(String model) {
    Map<String, List<String>> mergeDisabled(
      Map<String, List<String>>? base,
      Map<String, List<String>>? extra,
    ) {
      final out = <String, List<String>>{};
      base?.forEach((k, v) => out[k] = List<String>.from(v));
      extra?.forEach((k, v) {
        final merged = {...?out[k], ...v};
        out[k] = merged.toList();
      });
      return out;
    }

    for (final ov in modelOverrides) {
      if (ov.matchesModel(model)) {
        final effSubmit = ov.submit;
        return (
          submit: effSubmit,
          editSubmit: ov.editSubmit ?? editSubmit,
          poll: ov.poll ?? poll,
          imageSize: ov.imageSize ?? imageSize,
          capabilityRules: ov.capabilityRules.isNotEmpty
              ? ov.capabilityRules
              : capabilityRules,
          disabledParameterValues: mergeDisabled(
            ov.disabledParameterValues ?? disabledParameterValues,
            effSubmit.disabledParameterValues,
          ),
        );
      }
    }
    return (
      submit: submit,
      editSubmit: editSubmit,
      poll: poll,
      imageSize: imageSize,
      capabilityRules: capabilityRules,
      disabledParameterValues: mergeDisabled(
        disabledParameterValues,
        submit.disabledParameterValues,
      ),
    );
  }

  factory CustomProviderDefinition.fromJson(Map<String, dynamic> json) {
    return CustomProviderDefinition(
      id: (json['id'] as String? ?? '').trim(),
      name: (json['name'] as String? ?? '自定义服务商').trim(),
      modelList: json['modelList'] is Map
          ? CustomProviderModelListMapping.fromJson(
              Map<String, dynamic>.from(json['modelList'] as Map))
          : null,
      capabilityRules: _parseCapabilityRules(json['capabilityRules']),
      disabledParameterValues: _parseDisabledValues(json['disabledParameterValues']),
      imageSize: json['imageSize'] is Map
          ? CustomProviderImageSize.fromJson(
              Map<String, dynamic>.from(json['imageSize'] as Map))
          : null,
      submit: CustomProviderSubmitMapping.fromJson(
        json['submit'] is Map
            ? Map<String, dynamic>.from(json['submit'] as Map)
            : const {'path': 'images/generations'},
      ),
      editSubmit: json['editSubmit'] is Map
          ? CustomProviderSubmitMapping.fromJson(
              Map<String, dynamic>.from(json['editSubmit'] as Map))
          : null,
      poll: json['poll'] is Map
          ? CustomProviderPollMapping.fromJson(
              Map<String, dynamic>.from(json['poll'] as Map))
          : null,
      modelOverrides: (json['modelOverrides'] as List?)
              ?.whereType<Map>()
              .map((e) => CustomProviderModelOverride.fromJson(
                    Map<String, dynamic>.from(e),
                  ))
              .toList() ??
          const [],
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'template': 'http-image',
        if (modelList != null) 'modelList': modelList!.toJson(),
        if (capabilityRules.isNotEmpty)
          'capabilityRules': capabilityRules.map((e) => e.toJson()).toList(),
        if (disabledParameterValues != null && disabledParameterValues!.isNotEmpty)
          'disabledParameterValues': disabledParameterValues,
        if (imageSize != null) 'imageSize': imageSize!.toJson(),
        'submit': submit.toJson(),
        if (editSubmit != null) 'editSubmit': editSubmit!.toJson(),
        if (poll != null) 'poll': poll!.toJson(),
        if (modelOverrides.isNotEmpty)
          'modelOverrides': modelOverrides.map((e) => e.toJson()).toList(),
      };

  /// 内置 sub2api（异步）模板定义
  static const CustomProviderDefinition sub2apiBuiltin = CustomProviderDefinition(
    id: BuiltInProviders.sub2apiAsync,
    name: 'sub2api（异步）',
    submit: CustomProviderSubmitMapping(
      path: 'images/generations/async',
      method: 'POST',
      contentType: 'json',
      body: {
        'model': r'$profile.model',
        'prompt': r'$prompt',
        'size': r'$params.size',
        'quality': r'$params.quality',
        'output_format': r'$params.output_format',
        'moderation': r'$params.moderation',
        'output_compression': r'$params.output_compression',
        'n': r'$params.n',
        'background': r'$params.background',
        'complexity': r'$params.complexity',
        'frame_count': r'$params.frame_count',
        'frame_duration_ms': r'$params.frame_duration_ms',
      },
      taskIdPath: 'task_id',
    ),
    editSubmit: CustomProviderSubmitMapping(
      path: 'images/edits/async',
      method: 'POST',
      contentType: 'multipart',
      body: {
        'model': r'$profile.model',
        'prompt': r'$prompt',
        'size': r'$params.size',
        'quality': r'$params.quality',
        'output_format': r'$params.output_format',
        'moderation': r'$params.moderation',
        'n': r'$params.n',
        'background': r'$params.background',
      },
      files: [
        CustomProviderFileMapping(field: 'image[]', source: 'inputImages', array: true),
        CustomProviderFileMapping(field: 'mask', source: 'mask'),
      ],
      taskIdPath: 'task_id',
    ),
    poll: CustomProviderPollMapping(
      path: 'images/tasks/{task_id}',
      method: 'GET',
      intervalSeconds: 3,
      statusPath: 'status',
      successValues: ['completed'],
      failureValues: ['failed'],
      errorPath: 'error.message',
      result: CustomProviderResultMapping(
        imageUrlPaths: ['result.data.*.url'],
        b64JsonPaths: ['result.data.*.b64_json'],
      ),
    ),
  );

  /// 兼容 OpenAI Images / APIMart 等接口返回 `data.0.task_id` 时的自动异步轮询协议
  static const CustomProviderDefinition openAiCompatAsyncTask =
      CustomProviderDefinition(
    id: 'openai-compat-async-task',
    name: 'OpenAI Images 异步任务',
    submit: CustomProviderSubmitMapping(
      path: 'images/generations',
      taskIdPath: 'data.0.task_id',
    ),
    poll: CustomProviderPollMapping(
      path: 'tasks/{task_id}',
      method: 'GET',
      intervalSeconds: 4,
      statusPath: 'data.status',
      successValues: ['completed', 'succeeded', 'success', 'COMPLETED', 'SUCCESS'],
      failureValues: ['failed', 'cancelled', 'error', 'FAILED', 'FAILURE'],
      errorPath: 'data.error.message',
      result: CustomProviderResultMapping(
        imageUrlPaths: [
          'data.result.images.*.url',
          'data.result.images.*.url.*',
          'data.result.data.*.url',
          'result.data.*.url',
          'data.*.url',
        ],
        b64JsonPaths: [
          'data.result.images.*.b64_json',
          'data.result.data.*.b64_json',
          'result.data.*.b64_json',
          'data.*.b64_json',
        ],
      ),
    ),
  );
}

class ApiProfile {
  final String id;
  final String name;
  /// 配置 Markdown 使用说明 / 备注
  final String? description;
  final String provider;
  final String baseUrl;
  final String apiKey;
  /// 逗号分隔的模型列表
  final String model;
  /// 当前在首页选中的模型
  final String? selectedModel;
  final bool showInModelList;
  final String? imageGenerationModel;
  final int timeout; // 秒，默认 600
  final ApiMode apiMode;
  final String? reasoningEffort;
  /// Codex CLI / 中转兼容模式：Responses 使用 tool_choice=auto，Images 必要时注入尺寸与防改写引导
  final bool codexCli;
  final bool responseFormatB64Json;
  final bool streamImages;
  final int streamPartialImages;
  final String? svgModel;
  final String? svgReasoningEffort;
  /// 'api'（接口原生透明背景）或 'local'（本地去底后处理）
  final String transparentBackgroundMethod;

  const ApiProfile({
    required this.id,
    required this.name,
    this.description,
    required this.provider,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.selectedModel,
    this.showInModelList = true,
    this.imageGenerationModel,
    this.timeout = 600,
    this.apiMode = ApiMode.images,
    this.reasoningEffort,
    this.codexCli = false,
    this.responseFormatB64Json = false,
    this.streamImages = false,
    this.streamPartialImages = 1,
    this.svgModel,
    this.svgReasoningEffort,
    this.transparentBackgroundMethod = 'api',
  });

  List<String> get modelList => model
      .split(RegExp(r'[,，\n]+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toSet()
      .toList();

  String get activeModel {
    final list = modelList;
    if (selectedModel != null && list.contains(selectedModel)) {
      return selectedModel!;
    }
    return list.isNotEmpty ? list.first : BuiltInProviders.defaultModel(provider, apiMode: apiMode.name);
  }

  ApiProfile copyWith({
    String? id,
    String? name,
    String? description,
    bool clearDescription = false,
    String? provider,
    String? baseUrl,
    String? apiKey,
    String? model,
    String? selectedModel,
    bool? showInModelList,
    String? imageGenerationModel,
    int? timeout,
    ApiMode? apiMode,
    String? reasoningEffort,
    bool? codexCli,
    bool? responseFormatB64Json,
    bool? streamImages,
    int? streamPartialImages,
    String? svgModel,
    String? svgReasoningEffort,
    String? transparentBackgroundMethod,
  }) {
    return ApiProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      description: clearDescription ? null : (description ?? this.description),
      provider: provider ?? this.provider,
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: apiKey ?? this.apiKey,
      model: model ?? this.model,
      selectedModel: selectedModel ?? this.selectedModel,
      showInModelList: showInModelList ?? this.showInModelList,
      imageGenerationModel: imageGenerationModel ?? this.imageGenerationModel,
      timeout: timeout ?? this.timeout,
      apiMode: apiMode ?? this.apiMode,
      reasoningEffort: reasoningEffort ?? this.reasoningEffort,
      codexCli: codexCli ?? this.codexCli,
      responseFormatB64Json: responseFormatB64Json ?? this.responseFormatB64Json,
      streamImages: streamImages ?? this.streamImages,
      streamPartialImages: streamPartialImages ?? this.streamPartialImages,
      svgModel: svgModel ?? this.svgModel,
      svgReasoningEffort: svgReasoningEffort ?? this.svgReasoningEffort,
      transparentBackgroundMethod:
          transparentBackgroundMethod ?? this.transparentBackgroundMethod,
    );
  }

  factory ApiProfile.defaultOpenAI() {
    return const ApiProfile(
      id: 'default-openai',
      name: '默认 OpenAI',
      provider: BuiltInProviders.openai,
      baseUrl: 'https://api.openai.com/v1',
      apiKey: '',
      model: 'gpt-image-2.6-sunburst, gpt-image-2',
      selectedModel: 'gpt-image-2.6-sunburst',
      timeout: 600,
      apiMode: ApiMode.images,
      streamImages: false,
      streamPartialImages: 1,
    );
  }

  factory ApiProfile.fromJson(Map<String, dynamic> json) {
    return ApiProfile(
      id: (json['id'] as String? ?? 'default-openai'),
      name: (json['name'] as String? ?? '默认'),
      description: (json['description'] as String?)?.trim().isNotEmpty == true
          ? (json['description'] as String).trim()
          : null,
      provider: (json['provider'] as String? ?? BuiltInProviders.openai),
      baseUrl: (json['baseUrl'] as String? ?? ''),
      apiKey: (json['apiKey'] as String? ?? ''),
      model: (json['model'] as String? ?? 'gpt-image-2.6-sunburst'),
      selectedModel: json['selectedModel'] as String?,
      showInModelList: json['showInModelList'] as bool? ?? true,
      imageGenerationModel: json['imageGenerationModel'] as String?,
      timeout: (json['timeout'] as num?)?.toInt().clamp(30, 3600) ?? 600,
      apiMode: ApiMode.fromString(json['apiMode'] as String?),
      reasoningEffort: json['reasoningEffort'] as String?,
      codexCli: json['codexCli'] as bool? ?? false,
      responseFormatB64Json: json['responseFormatB64Json'] as bool? ?? false,
      streamImages: json['streamImages'] as bool? ?? false,
      streamPartialImages: (json['streamPartialImages'] as num?)?.toInt().clamp(1, 3) ?? 1,
      svgModel: json['svgModel'] as String?,
      svgReasoningEffort: json['svgReasoningEffort'] as String?,
      transparentBackgroundMethod:
          json['transparentBackgroundMethod'] == 'local' ? 'local' : 'api',
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (description != null && description!.isNotEmpty) 'description': description,
        'provider': provider,
        'baseUrl': baseUrl,
        'apiKey': apiKey,
        'model': model,
        if (selectedModel != null) 'selectedModel': selectedModel,
        'showInModelList': showInModelList,
        if (imageGenerationModel != null) 'imageGenerationModel': imageGenerationModel,
        'timeout': timeout,
        'apiMode': apiMode.name,
        if (reasoningEffort != null) 'reasoningEffort': reasoningEffort,
        'codexCli': codexCli,
        'responseFormatB64Json': responseFormatB64Json,
        'streamImages': streamImages,
        'streamPartialImages': streamPartialImages,
        if (svgModel != null) 'svgModel': svgModel,
        if (svgReasoningEffort != null) 'svgReasoningEffort': svgReasoningEffort,
        'transparentBackgroundMethod': transparentBackgroundMethod,
      };

  @override
  String toString() {
    final redacted = toJson();
    if ((redacted['apiKey'] as String?)?.isNotEmpty == true) {
      redacted['apiKey'] = '***redacted***';
    }
    return jsonEncode(redacted);
  }
}
