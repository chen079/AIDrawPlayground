import 'dart:convert';
import 'package:uuid/uuid.dart';

import '../models/api_profile.dart';
import '../models/app_settings.dart';

class ConfigImportDiffItem {
  final String field;
  final String before;
  final String after;

  const ConfigImportDiffItem({
    required this.field,
    required this.before,
    required this.after,
  });
}

class ParsedConfigImport {
  final List<ApiProfile> profiles;
  final List<CustomProviderDefinition> customProviders;
  final bool isUpdate;
  final List<ConfigImportDiffItem> diffs;

  const ParsedConfigImport({
    required this.profiles,
    this.customProviders = const [],
    this.isUpdate = false,
    this.diffs = const [],
  });
}

/// URL / 分享链接配置解析与生成工具（兼容 gpt_image_playground `?settings=` 与 New API 查询参数）
class ConfigLinkParser {
  static const _uuid = Uuid();

  /// 复制给外部 AI（ChatGPT / Claude / Gemini）用于根据第三方 API 文档自动生成自定义供应商 JSON 的提示词
  static const String customProviderLlmPrompt = '''请根据我提供的图像生成 API 文档，生成一个与 AI Draw Playground / gpt_image_playground 兼容的自定义供应商 JSON 配置。
要求：
1. 仅输出合法 JSON（不要多余解释）；
2. 顶层包含 id、name、template("http-image")、submit，按需包含 editSubmit、poll、imageSize、modelOverrides；
3. 可用模板变量：\$profile.model、\$prompt、\$params.size、\$params.aspect_ratio、\$params.resolution、\$params.quality、\$params.output_format、\$params.moderation、\$params.safety_tolerance、\$params.n、\$params.background、\$params.complexity、\$inputImages.dataUrls、\$inputImages.urls、\$mask.dataUrl；
4. 异步接口需在 submit 中提供 taskIdPath，并在 poll 中提供 path（含 {task_id}）、statusPath、successValues、failureValues、result（imageUrlPaths / b64JsonPaths）。
以下是我的 API 文档：
''';

  /// 为单个 API 配置生成标准分享链接（可选是否附带 API Key）
  static String buildShareLink(
    ApiProfile profile, {
    CustomProviderDefinition? customProvider,
    bool includeApiKey = false,
  }) {
    if (customProvider != null) {
      final profileJson = profile.toJson()..remove('id');
      if (!includeApiKey) profileJson.remove('apiKey');
      final payload = {
        'profiles': [profileJson],
        'customProviders': [customProvider.toJson()],
      };
      return Uri(
        scheme: 'aidraw',
        host: 'import',
        queryParameters: {'settings': jsonEncode(payload)},
      ).toString();
    }

    final query = <String, String>{
      'provider': profile.provider,
      'profileName': profile.name,
      if (profile.baseUrl.isNotEmpty) 'apiUrl': profile.baseUrl,
      if (includeApiKey && profile.apiKey.isNotEmpty) 'apiKey': profile.apiKey,
      'model': profile.model,
      'apiMode': profile.apiMode.name,
      if (profile.timeout != 600) 'timeout': '${profile.timeout}',
      if (profile.streamImages) 'streamImages': 'true',
      if (profile.streamPartialImages != 1)
        'streamPartialImages': '${profile.streamPartialImages}',
      if (profile.responseFormatB64Json) 'responseFormatB64Json': 'true',
      if (profile.reasoningEffort != null && profile.reasoningEffort!.isNotEmpty)
        'reasoningEffort': profile.reasoningEffort!,
      if (profile.imageGenerationModel != null && profile.imageGenerationModel!.isNotEmpty)
        'imageGenerationModel': profile.imageGenerationModel!,
      if (profile.svgModel != null && profile.svgModel!.isNotEmpty)
        'svgModel': profile.svgModel!,
      if (profile.svgReasoningEffort != null && profile.svgReasoningEffort!.isNotEmpty)
        'svgReasoningEffort': profile.svgReasoningEffort!,
      if (profile.codexCli) 'codexCli': 'true',
      if (profile.description != null && profile.description!.isNotEmpty)
        'description': profile.description!,
      if (profile.transparentBackgroundMethod == 'local')
        'transparentBackgroundMethod': 'local',
    };
    return Uri(
      scheme: 'aidraw',
      host: 'import',
      queryParameters: query,
    ).toString();
  }

  /// 解析剪贴板中的链接或纯 JSON 配置，并与当前设置做差异对比
  static ParsedConfigImport parseInput(String raw, AppSettings current) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('内容为空，请先复制配置链接或 JSON');
    }

    // 1. 直接粘贴 JSON
    if (trimmed.startsWith('{')) {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) {
        return _fromSettingsPayload(decoded, current);
      }
      throw const FormatException('JSON 格式不正确');
    }

    // 2. URL 查询参数解析
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.queryParameters.isEmpty) {
      throw const FormatException('未识别到有效的配置链接参数（需包含 ?settings= 或 ?apiUrl=）');
    }
    final q = uri.queryParameters;

    if (q['settings'] != null && q['settings']!.trim().isNotEmpty) {
      final decoded = jsonDecode(q['settings']!);
      if (decoded is Map<String, dynamic>) {
        return _fromSettingsPayload(decoded, current);
      }
      throw const FormatException('settings 参数不是合法 JSON');
    }

    final hasAnyField = q.containsKey('apiUrl') ||
        q.containsKey('apiKey') ||
        q.containsKey('model') ||
        q.containsKey('provider');
    if (!hasAnyField) {
      throw const FormatException('链接中未包含 apiUrl / apiKey / model / provider 参数');
    }

    final targetId = q['profileId']?.trim();
    final existing = (targetId != null && targetId.isNotEmpty)
        ? current.profileById(targetId)
        : null;

    final provider = q['provider']?.trim().isNotEmpty == true
        ? q['provider']!.trim()
        : (existing?.provider ?? BuiltInProviders.openai);
    final apiMode = q['apiMode'] != null
        ? ApiMode.fromString(q['apiMode'])
        : (existing?.apiMode ?? ApiMode.images);

    final nextProfile = (existing ??
            ApiProfile(
              id: (targetId != null && targetId.isNotEmpty) ? targetId : _uuid.v4(),
              name: q['profileName']?.trim().isNotEmpty == true
                  ? q['profileName']!.trim()
                  : '链接导入配置',
              provider: provider,
              baseUrl: BuiltInProviders.defaultBaseUrl(provider),
              apiKey: '',
              model: BuiltInProviders.defaultModel(provider, apiMode: apiMode.name),
            ))
        .copyWith(
      name: q['profileName']?.trim().isNotEmpty == true ? q['profileName']!.trim() : null,
      provider: provider,
      baseUrl: q['apiUrl']?.trim(),
      apiKey: q['apiKey']?.trim(),
      model: q['model']?.trim().isNotEmpty == true ? q['model']!.trim() : null,
      apiMode: apiMode,
      timeout: q['timeout'] != null ? int.tryParse(q['timeout']!) : null,
      streamImages: q['streamImages'] != null ? q['streamImages'] == 'true' : null,
      streamPartialImages: q['streamPartialImages'] != null
          ? int.tryParse(q['streamPartialImages']!)
          : null,
      responseFormatB64Json: q['responseFormatB64Json'] != null
          ? q['responseFormatB64Json'] == 'true'
          : null,
      reasoningEffort: q['reasoningEffort']?.trim().isNotEmpty == true
          ? q['reasoningEffort']!.trim()
          : null,
      imageGenerationModel: q['imageGenerationModel']?.trim().isNotEmpty == true
          ? q['imageGenerationModel']!.trim()
          : null,
      svgModel: q['svgModel']?.trim().isNotEmpty == true ? q['svgModel']!.trim() : null,
      svgReasoningEffort: q['svgReasoningEffort']?.trim().isNotEmpty == true
          ? q['svgReasoningEffort']!.trim()
          : null,
      codexCli: q['codexCli'] != null ? q['codexCli'] == 'true' : null,
      description: q['description']?.trim().isNotEmpty == true
          ? q['description']!.trim()
          : null,
      showInModelList:
          q['showInModelList'] != null ? q['showInModelList'] == 'true' : null,
      transparentBackgroundMethod: q['transparentBackgroundMethod'] == 'local'
          ? 'local'
          : (q['transparentBackgroundMethod'] == 'api' ? 'api' : null),
    );

    final diffs = existing != null
        ? _diffProfile(existing, nextProfile)
        : [
            ConfigImportDiffItem(field: '配置名称', before: '新建', after: nextProfile.name),
            ConfigImportDiffItem(field: '服务商', before: '-', after: nextProfile.provider),
            ConfigImportDiffItem(field: 'Base URL', before: '-', after: nextProfile.baseUrl),
            ConfigImportDiffItem(field: '模型', before: '-', after: nextProfile.model),
          ];

    return ParsedConfigImport(
      profiles: [nextProfile],
      isUpdate: existing != null,
      diffs: diffs,
    );
  }

  static ParsedConfigImport _fromSettingsPayload(
    Map<String, dynamic> decoded,
    AppSettings current,
  ) {
    final customProviders = (decoded['customProviders'] as List?)
            ?.whereType<Map>()
            .map((e) => CustomProviderDefinition.fromJson(Map<String, dynamic>.from(e)))
            .where((c) => c.id.isNotEmpty)
            .toList() ??
        const <CustomProviderDefinition>[];

    final rawProfiles = (decoded['profiles'] as List?)
            ?.whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList() ??
        const <Map<String, dynamic>>[];

    if (rawProfiles.isEmpty && customProviders.isEmpty) {
      throw const FormatException('配置数据中不包含 profiles 或 customProviders');
    }

    final profiles = <ApiProfile>[];
    final diffs = <ConfigImportDiffItem>[];
    var isUpdate = false;

    for (final raw in rawProfiles) {
      final rawId = (raw['id'] as String? ?? '').trim();
      final existing = rawId.isNotEmpty ? current.profileById(rawId) : null;
      final parsed = ApiProfile.fromJson({
        ...raw,
        'id': rawId.isNotEmpty ? rawId : _uuid.v4(),
        if (existing != null && (raw['apiKey'] as String? ?? '').isEmpty)
          'apiKey': existing.apiKey,
      });
      profiles.add(parsed);
      if (existing != null) {
        isUpdate = true;
        diffs.addAll(_diffProfile(existing, parsed));
      } else {
        diffs.add(
          ConfigImportDiffItem(
            field: '新增配置',
            before: '-',
            after: '${parsed.name} (${parsed.provider})',
          ),
        );
      }
    }

    for (final cp in customProviders) {
      diffs.add(
        ConfigImportDiffItem(
          field: '自定义服务商',
          before: current.customProviders.any((e) => e.id == cp.id) ? '覆盖更新' : '新增',
          after: '${cp.name} (${cp.id})',
        ),
      );
    }

    return ParsedConfigImport(
      profiles: profiles,
      customProviders: customProviders,
      isUpdate: isUpdate,
      diffs: diffs,
    );
  }

  static List<ConfigImportDiffItem> _diffProfile(ApiProfile a, ApiProfile b) {
    final diffs = <ConfigImportDiffItem>[];
    void add(String name, String va, String vb) {
      if (va != vb) {
        diffs.add(ConfigImportDiffItem(field: name, before: va, after: vb));
      }
    }

    add('名称', a.name, b.name);
    add('服务商', a.provider, b.provider);
    add('Base URL', a.baseUrl, b.baseUrl);
    add('模型', a.model, b.model);
    add('接口模式', a.apiMode.name, b.apiMode.name);
    add('超时', '${a.timeout}s', '${b.timeout}s');
    add('流式预览', '${a.streamImages}', '${b.streamImages}');
    add('Codex 兼容', '${a.codexCli}', '${b.codexCli}');
    if ((a.description ?? '') != (b.description ?? '')) {
      add('配置说明', a.description ?? '-', b.description ?? '-');
    }
    if (b.apiKey.isNotEmpty && a.apiKey != b.apiKey) {
      diffs.add(const ConfigImportDiffItem(field: 'API Key', before: '旧密钥', after: '新密钥'));
    }
    return diffs;
  }
}
