import 'package:dio/dio.dart';

import '../domain/image_utils.dart';
import '../domain/model_catalog.dart';
import '../models/api_profile.dart';
import '../models/app_settings.dart';
import '../models/task_models.dart';
import 'compat_providers.dart';
import 'fal_provider.dart';
import 'google_provider.dart';
import 'http_template_provider.dart';
import 'openai_provider.dart';
import 'provider_types.dart';

class ProviderRegistry {
  static Future<GenerateImageResult> generateImage(
    GenerateImageRequest req,
    AppSettings settings,
  ) {
    final provider = req.profile.provider;
    final family = ModelCatalog.detectFamily(req.profile, req.model);

    if (provider == BuiltInProviders.fal) {
      return FalImageProvider.generate(req);
    }

    if (provider == BuiltInProviders.sub2apiAsync) {
      return HttpTemplateImageProvider.generate(
        req,
        CustomProviderDefinition.sub2apiBuiltin,
      );
    }

    if (!BuiltInProviders.isBuiltIn(provider)) {
      final custom = settings.customProviderById(provider);
      if (custom == null) {
        throw ProviderApiException('未找到自定义服务商定义：$provider');
      }
      return HttpTemplateImageProvider.generate(req, custom);
    }

    if (ModelCatalog.usesNativeGeminiApi(req.profile, req.model)) {
      return GoogleGeminiProvider.generate(req);
    }

    if (family == ImageModelFamily.seedream) {
      return CompatImageProvider.generateSeedream(req);
    }

    if (family == ImageModelFamily.grok) {
      return CompatImageProvider.generateGrok(req);
    }

    return OpenAIImageProvider.generate(req);
  }

  /// 断线重连或应用冷启动后恢复异步生成任务（fal.ai / sub2api-async / 自定义异步）
  static Future<GenerateImageResult> resumeAsyncJob({
    required AsyncJobInfo job,
    required ApiProfile profile,
    required AppSettings settings,
    required String outputFormat,
    required CancelToken cancelToken,
  }) {
    if (job.kind == 'fal') {
      return FalImageProvider.pollTask(
        profile: profile,
        endpoint: job.endpoint ?? profile.activeModel,
        requestId: job.taskId,
        outputFormat: outputFormat,
        cancelToken: cancelToken,
      );
    }
    if (job.kind == 'openai_task') {
      return HttpTemplateImageProvider.pollTask(
        profile: profile,
        poll: CustomProviderDefinition.openAiCompatAsyncTask.poll!,
        taskId: job.taskId,
        fallbackMime: ImageUtils.mimeFromExtension(outputFormat),
        cancelToken: cancelToken,
      );
    }
    final def = settings.customProviderById(profile.provider);
    if (def?.poll == null) {
      throw ProviderApiException('服务商不支持异步轮询恢复');
    }
    return HttpTemplateImageProvider.pollTask(
      profile: profile,
      poll: def!.poll!,
      taskId: job.taskId,
      fallbackMime: ImageUtils.mimeFromExtension(outputFormat),
      cancelToken: cancelToken,
    );
  }

  static Future<List<String>> fetchModels(
    ApiProfile profile,
    AppSettings settings,
  ) async {
    switch (profile.provider) {
      case BuiltInProviders.google:
        return GoogleGeminiProvider.fetchModels(profile);
      case BuiltInProviders.xai:
        return CompatImageProvider.fetchXaiModels(profile);
      case BuiltInProviders.fal:
        return const [
          'openai/gpt-image-2.6/sunburst',
          'openai/gpt-image-2.6/flare',
          'openai/gpt-image-2',
          'google/nano-banana-3',
          'xai/grok-imagine-image/v2.0/text-to-image',
          'bytedance/seedream/v5.5/text-to-image',
        ];
      default:
        final custom = settings.customProviderById(profile.provider);
        return OpenAIImageProvider.fetchModels(
          profile,
          customPath: custom?.modelList?.path,
        );
    }
  }
}
