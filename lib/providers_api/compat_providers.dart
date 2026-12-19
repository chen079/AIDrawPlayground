import 'dart:convert';
import 'package:dio/dio.dart';

import '../domain/image_utils.dart';
import '../domain/model_catalog.dart';
import '../domain/size_utils.dart';
import '../models/api_profile.dart';
import 'openai_provider.dart';
import 'provider_types.dart';

/// 兼容服务商适配器：xAI Grok Imagine、字节跳动 Seedream（火山 Ark）
class CompatImageProvider {
  static Future<GenerateImageResult> generateSeedream(GenerateImageRequest req) async {
    final dio = ProviderHttpHelper.createDio(req.profile.timeout);
    final params = req.params;
    final mime = ImageUtils.mimeFromExtension(params.outputFormat);

    String sizeValue = params.size;
    if (sizeValue == 'auto' && params.resolution != null && params.aspectRatio != null) {
      sizeValue = SizeUtils.calculateSizeFromTierAndRatio(
            params.resolution!,
            params.aspectRatio!,
            seedream: true,
          ) ??
          '2048x2048';
    } else if (sizeValue != 'auto') {
      sizeValue = SizeUtils.normalizeSeedreamSize(sizeValue);
    }

    final body = <String, dynamic>{
      'model': req.model,
      'prompt': req.prompt,
      if (sizeValue != 'auto') 'size': sizeValue,
      'watermark': params.watermark ?? false,
      'output_format': params.outputFormat == 'jpeg' ? 'jpeg' : 'png',
      if (params.background != 'auto') 'background': params.background,
      if (req.profile.responseFormatB64Json) 'response_format': 'b64_json',
      if (req.inputImages.isNotEmpty)
        'image': req.inputImages
            .map((e) => ImageUtils.bytesToDataUrl(e.bytes, mimeType: e.mimeType))
            .toList(),
    };

    final n = params.n.clamp(1, 10);
    Future<GenerateImageResult> callOne() async {
      final url = ProviderHttpHelper.buildUrl(
        req.profile.baseUrl,
        'images/generations',
        defaultVersion: req.profile.provider == BuiltInProviders.bytedance ? 'v3' : 'v1',
      );
      final resp = await dio.post(
        url,
        data: body,
        cancelToken: req.cancelToken,
        options: Options(
          headers: {
            'Content-Type': 'application/json',
            if (req.profile.apiKey.trim().isNotEmpty)
              'Authorization': 'Bearer ${req.profile.apiKey.trim()}',
          },
        ),
      );
      if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
        throw ProviderApiException(
          ProviderHttpHelper.extractErrorMessage(resp.data, resp.statusCode),
          statusCode: resp.statusCode,
          rawPayload: jsonEncode(resp.data),
        );
      }
      return OpenAIImageProvider.parseImagesJsonPayload(resp.data, dio, mime, req.cancelToken);
    }

    if (n <= 1) return callOne();
    final results = await Future.wait(List.generate(n, (_) => callOne()));
    return GenerateImageResult(
      images: results.expand((r) => r.images).toList(),
      actualParams: results.first.actualParams,
    );
  }

  static Future<GenerateImageResult> generateGrok(GenerateImageRequest req) async {
    final dio = ProviderHttpHelper.createDio(req.profile.timeout);
    final params = req.params;
    final isEdit = req.inputImages.isNotEmpty;
    final path = isEdit ? 'images/edits' : 'images/generations';

    final body = <String, dynamic>{
      'model': req.model,
      'prompt': req.prompt,
      if (params.n > 1) 'n': params.n,
      if (params.aspectRatio != null && params.aspectRatio != 'auto')
        'aspect_ratio': params.aspectRatio,
      if (params.resolution != null && params.resolution!.isNotEmpty)
        'resolution': params.resolution!.toLowerCase(),
      if (params.quality != 'auto') 'quality': params.quality,
      if (req.profile.responseFormatB64Json) 'response_format': 'b64_json',
    };

    if (isEdit) {
      final urls = req.inputImages
          .map((e) => {
                'type': 'image_url',
                'url': ImageUtils.bytesToDataUrl(e.bytes, mimeType: e.mimeType),
              })
          .toList();
      if (urls.length == 1) {
        body['image'] = urls.first;
      } else {
        body['images'] = urls;
      }
    }

    final url = ProviderHttpHelper.buildUrl(req.profile.baseUrl, path);
    final resp = await dio.post(
      url,
      data: body,
      cancelToken: req.cancelToken,
      options: Options(
        headers: {
          'Content-Type': 'application/json',
          if (req.profile.apiKey.trim().isNotEmpty)
            'Authorization': 'Bearer ${req.profile.apiKey.trim()}',
        },
      ),
    );
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw ProviderApiException(
        ProviderHttpHelper.extractErrorMessage(resp.data, resp.statusCode),
        statusCode: resp.statusCode,
        rawPayload: jsonEncode(resp.data),
      );
    }
    return OpenAIImageProvider.parseImagesJsonPayload(
      resp.data,
      dio,
      'image/jpeg',
      req.cancelToken,
    );
  }

  static Future<List<String>> fetchXaiModels(ApiProfile profile) async {
    try {
      return await OpenAIImageProvider.fetchModels(
        profile,
        customPath: 'image-generation-models',
      );
    } catch (_) {
      return OpenAIImageProvider.fetchModels(profile, customPath: 'models');
    }
  }

  static ImageModelFamily detectFamilyForCompat(ApiProfile profile, String model) {
    return ModelCatalog.detectFamily(profile, model);
  }
}
