import '../models/api_profile.dart';

class PresetProviderEntry {
  final String id;
  final String name;
  final String badge;
  final String description;
  final String provider;
  final String baseUrl;
  final String model;
  final ApiMode apiMode;
  final bool streamImages;
  final String? websiteUrl;
  final CustomProviderDefinition? bundledCustomProvider;

  const PresetProviderEntry({
    required this.id,
    required this.name,
    required this.badge,
    required this.description,
    required this.provider,
    required this.baseUrl,
    required this.model,
    this.apiMode = ApiMode.images,
    this.streamImages = false,
    this.websiteUrl,
    this.bundledCustomProvider,
  });

  ApiProfile toApiProfile(String profileId) => ApiProfile(
        id: profileId,
        name: name,
        provider: provider,
        baseUrl: baseUrl,
        apiKey: '',
        model: model,
        selectedModel: model.split(',').first.trim(),
        apiMode: apiMode,
        streamImages: streamImages,
      );
}

/// 完整适配参考项目 `CookSleep/gpt_image_playground`（含 sponsor-presets.json）的内置与预置服务商定义
class ReferenceProviderPresets {
  static const String apimartProviderId = 'custom-apimart';

  /// APIMart 完整自定义服务商定义（含全部 modelOverrides：GPT Image 2/2.5/2.6、Nano Banana、Seedream 5.5、Grok Imagine）
  static final CustomProviderDefinition apimartCustomProvider =
      CustomProviderDefinition.fromJson({
    'id': apimartProviderId,
    'name': 'APIMart',
    'template': 'http-image',
    'submit': {
      'path': 'images/generations',
      'method': 'POST',
      'contentType': 'json',
      'body': {
        'model': r'$profile.model',
        'prompt': r'$prompt',
        'size': r'$params.size',
        'quality': r'$params.quality',
        'output_format': r'$params.output_format',
        'output_compression': r'$params.output_compression',
        'moderation': r'$params.moderation',
        'n': r'$params.n',
        'background': r'$params.background',
        'image_urls': r'$inputImages.dataUrls',
        'mask_url': r'$mask.dataUrl',
      },
      'taskIdPath': 'data.0.task_id',
    },
    'poll': {
      'path': 'tasks/{task_id}',
      'method': 'GET',
      'intervalSeconds': 4,
      'statusPath': 'data.status',
      'successValues': ['completed', 'succeeded', 'SUCCESS'],
      'failureValues': ['failed', 'cancelled', 'FAILED'],
      'errorPath': 'data.error.message',
      'result': {
        'imageUrlPaths': [
          'data.result.images.*.url.*',
          'data.result.images.*.url',
        ],
        'b64JsonPaths': ['data.result.images.*.b64_json'],
      },
    },
    'modelOverrides': [
      {
        'models': ['gpt-image-2.6-sunburst', 'gpt-image-2.6-flare'],
        'submit': {
          'path': 'images/generations',
          'body': {
            'model': r'$profile.model',
            'prompt': r'$prompt',
            'size': r'$params.size',
            'quality': r'$params.quality',
            'output_format': r'$params.output_format',
            'output_compression': r'$params.output_compression',
            'moderation': r'$params.moderation',
            'n': r'$params.n',
            'background': r'$params.background',
            'image_urls': r'$inputImages.dataUrls',
            'mask_url': r'$mask.dataUrl',
            'complexity': r'$params.complexity',
            'frame_count': r'$params.frame_count',
            'frame_duration_ms': r'$params.frame_duration_ms',
          },
          'taskIdPath': 'data.0.task_id',
        },
      },
      {
        'models': ['gpt-image-2.6-ext', 'gpt-image-2.5-ext'],
        'imageSize': {
          'mode': 'aspect-ratio',
          'ratios': [
            'auto', '1:1', '3:2', '2:3', '4:3', '3:4', '5:4', '4:5', '16:9', '9:16', '21:9'
          ],
          'resolutions': ['1K', '2K', '4K'],
        },
        'submit': {
          'path': 'images/generations',
          'body': {
            'model': r'$profile.model',
            'prompt': r'$prompt',
            'size': r'$params.aspect_ratio',
            'resolution': r'$resolution.upper',
            'quality': r'$params.quality',
            'output_format': r'$params.output_format',
            'complexity': r'$params.complexity',
            'n': r'$params.n',
            'image_urls': r'$inputImages.dataUrls',
          },
          'taskIdPath': 'data.0.task_id',
        },
      },
      {
        'models': [
          'gemini-nano-banana-2.1',
          'gemini-nano-banana-2.1-ext',
          'gemini-3.1-flash-image-preview*',
          'nano-banana-2*',
          'gemini-3-pro-image-preview*',
          'nano-banana-pro*',
          'gemini-2.5-flash-image-preview*',
          'nano-banana',
          'nano-banana-ext',
        ],
        'imageSize': {
          'mode': 'aspect-ratio',
          'ratios': [
            'auto', '1:1', '2:3', '3:2', '3:4', '4:3', '4:5', '5:4', '9:16', '16:9', '21:9'
          ],
          'resolutions': ['0.5K', '1K', '2K', '4K'],
        },
        'submit': {
          'path': 'images/generations',
          'body': {
            'model': r'$profile.model',
            'prompt': r'$prompt',
            'size': r'$params.aspect_ratio',
            'resolution': r'$resolution.upper',
            'n': r'$params.n',
            'google_search': r'$params.google_search',
            'google_image_search': r'$params.image_search',
            'image_urls': r'$inputImages.dataUrls',
          },
          'taskIdPath': 'data.0.task_id',
        },
      },
      {
        'models': ['seedream-5-5', 'seedream*'],
        'submit': {
          'path': 'images/generations',
          'body': {
            'model': r'$profile.model',
            'prompt': r'$prompt',
            'size': r'$params.size',
            'background': r'$params.background',
            'output_format': r'$params.output_format',
            'watermark': r'$params.watermark',
            'image_urls': r'$inputImages.dataUrls',
          },
          'taskIdPath': 'data.0.task_id',
        },
      },
      {
        'models': ['grok-imagine-image-2.0', 'grok-imagine*'],
        'imageSize': {
          'mode': 'aspect-ratio',
          'ratios': [
            'auto', '1:1', '3:4', '4:3', '9:16', '16:9', '2:3', '3:2', '1:2', '2:1'
          ],
          'resolutions': ['1K', '2K'],
        },
        'submit': {
          'path': 'images/generations',
          'body': {
            'model': r'$profile.model',
            'prompt': r'$prompt',
            'aspect_ratio': r'$params.aspect_ratio',
            'resolution': r'$resolution.lower',
            'n': r'$params.n',
            'quality': r'$params.quality',
            'image_urls': r'$inputImages.dataUrls',
          },
          'omitValues': {
            r'$params.quality': ['auto'],
          },
          'taskIdPath': 'data.0.task_id',
        },
      },
    ],
  });

  /// 参考项目中的所有预置与主流官方服务商模板，一键导入只需填写 API Key
  static final List<PresetProviderEntry> allPresets = [
    PresetProviderEntry(
      id: 'preset-apimart',
      name: 'APIMart',
      badge: '异步队列 · 预置',
      description: '专注 AI 图片/视频生成的异步 API 平台，支持 GPT Image 2.6、Nano Banana、Seedream 5.5、Grok Imagine，内置全模型映射。',
      provider: apimartProviderId,
      baseUrl: 'https://api.apimart.ai/v1',
      model: 'gpt-image-2.6-sunburst, gpt-image-2.6-flare, gemini-nano-banana-2.1, seedream-5-5, grok-imagine-image-2.0',
      websiteUrl: 'https://go.apimart.ai/gh-gpt_image_playground',
      bundledCustomProvider: apimartCustomProvider,
    ),
    const PresetProviderEntry(
      id: 'preset-moyuu',
      name: '摸鱼 AI',
      badge: 'OpenAI 兼容 · 预置',
      description: '支持 GPT Image、Claude、Gemini 等主流模型，OpenAI 标准接口直连。',
      provider: BuiltInProviders.openai,
      baseUrl: 'https://long.moyuu.cc/v1',
      model: 'gpt-image-2, gpt-image-2.6-sunburst',
      websiteUrl: 'https://moyuu.cc/register?aff=z95r',
    ),
    const PresetProviderEntry(
      id: 'preset-jucodex',
      name: 'JuCodex',
      badge: 'New API · 预置',
      description: '高可用低延迟中转网关，兼容 New API 自动分流 OpenAI / Gemini / Grok 图像模型。',
      provider: BuiltInProviders.newApi,
      baseUrl: 'https://alb.jucodex.com',
      model: 'gpt-image-2.6-sunburst, gpt-image-2',
      websiteUrl: 'https://jucodex.com/register?aff=3JDW',
    ),
    const PresetProviderEntry(
      id: 'preset-marucode',
      name: 'MaruCode',
      badge: 'OpenAI 兼容 · 预置',
      description: '提供 OpenAI、Anthropic 与 GPT Image 2.5 等主流模型，兼容标准 Images 接口。',
      provider: BuiltInProviders.openai,
      baseUrl: 'https://api.muteki.site',
      model: 'gpt-image-2.5-sunburst, gpt-image-2',
      websiteUrl: 'https://api.muteki.site/register?aff=CookSleep&promo=CookSleep',
    ),
    const PresetProviderEntry(
      id: 'preset-sublyx',
      name: 'Sublyx',
      badge: 'New API · 预置',
      description: 'AI API 聚合网关，预置 GPT Image 2.6 与 Gemini Nano Banana 3 模型列表。',
      provider: BuiltInProviders.newApi,
      baseUrl: 'https://api.sublyx.net',
      model: 'gpt-image-2.6-sunburst, gpt-image-2.6-flare, gemini-nano-banana-3',
      websiteUrl: 'https://api.sublyx.net/register?aff=U62PAZERCHEA',
    ),
    const PresetProviderEntry(
      id: 'preset-google',
      name: 'Google Gemini (Nano Banana)',
      badge: '官方原生',
      description: '原生 Gemini 图像协议，支持流式思考图预览、联网搜索 Grounding、8K 与 Nano Banana 3 硬遮罩。',
      provider: BuiltInProviders.google,
      baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
      model: 'gemini-nano-banana-3, gemini-3.1-flash-image-preview, gemini-3-pro-image-preview',
      streamImages: true,
    ),
    const PresetProviderEntry(
      id: 'preset-openai',
      name: 'OpenAI 官方',
      badge: '官方原生',
      description: '支持 Images API 与 Responses API，支持 SSE 流式中间图、透明背景、SVG 与 GIF。',
      provider: BuiltInProviders.openai,
      baseUrl: 'https://api.openai.com/v1',
      model: 'gpt-image-2.6-sunburst, gpt-image-2.6-flare, gpt-image-2',
    ),
    const PresetProviderEntry(
      id: 'preset-xai',
      name: 'xAI (Grok Imagine)',
      badge: '官方原生',
      description: 'xAI 原生图像生成与参考图编辑接口，支持多比例与质量档位。',
      provider: BuiltInProviders.xai,
      baseUrl: 'https://api.x.ai/v1',
      model: 'grok-imagine-image-2.0',
    ),
    const PresetProviderEntry(
      id: 'preset-bytedance',
      name: '字节跳动 (Seedream / 火山 Ark)',
      badge: '官方原生',
      description: '火山引擎 Seedream 5.5 图像生成接口，支持自定义像素尺寸、多图参考与去水印。',
      provider: BuiltInProviders.bytedance,
      baseUrl: 'https://ark.cn-beijing.volces.com/api/v3',
      model: 'doubao-seedream-5-5-261028',
    ),
    const PresetProviderEntry(
      id: 'preset-fal',
      name: 'fal.ai',
      badge: '官方队列',
      description: 'fal.ai 队列式异步图像服务，内置 GPT Image / Nano Banana 3 / Grok / Seedream 端点，支持断线恢复。',
      provider: BuiltInProviders.fal,
      baseUrl: 'https://fal.run',
      model: 'openai/gpt-image-2.6/sunburst, openai/gpt-image-2.6/flare, google/nano-banana-3, xai/grok-imagine-image/v2.0/text-to-image, bytedance/seedream/v5.5/text-to-image',
    ),
    const PresetProviderEntry(
      id: 'preset-sub2api',
      name: 'sub2api（异步）',
      badge: '异步中转',
      description: '内置 sub2api 异步提交与 `/images/tasks/{task_id}` 自动轮询恢复协议。',
      provider: BuiltInProviders.sub2apiAsync,
      baseUrl: '',
      model: 'gpt-image-2.6-sunburst, gpt-image-2',
    ),
  ];
}
