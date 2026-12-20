import 'dart:convert';
import 'package:dio/dio.dart';

import '../domain/image_utils.dart';
import '../domain/model_catalog.dart';
import '../domain/size_utils.dart';
import '../models/api_profile.dart';
import '../models/task_models.dart';
import 'provider_types.dart';

/// fal.ai 队列式图像生成服务商（支持后台断线后按 request_id 自动恢复轮询）
class FalImageProvider {
  static String _mapEndpoint(String model, bool isEdit, bool isSvg) {
    final normalized = model.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    final m = normalized.isEmpty ? 'openai/gpt-image-2' : normalized;
    if (ModelCatalog.isNanoBanana3(m)) {
      final base = m.replaceFirst(RegExp(r'/(?:edit|svg-layering)$', caseSensitive: false), '');
      if (isSvg) return '$base/svg-layering';
      return isEdit ? '$base/edit' : base;
    }
    if (m.endsWith('/edit')) {
      return isEdit ? m : m.replaceFirst(RegExp(r'/edit$'), '/text-to-image');
    }
    if (m.endsWith('/text-to-image')) {
      return isEdit ? m.replaceFirst(RegExp(r'/text-to-image$'), '/edit') : m;
    }
    if (RegExp(r'gpt-image-\d+\.\d+/').hasMatch(m)) {
      return '$m/${isEdit ? 'edit' : 'text-to-image'}';
    }
    return isEdit ? '$m/edit' : m;
  }

  static String _queueBaseUrl(ApiProfile profile) {
    final base = profile.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty || base == 'https://fal.run' || base == 'https://queue.fal.run') {
      return 'https://queue.fal.run';
    }
    return base;
  }

  static Map<String, String> _headers(ApiProfile profile) => {
        'Content-Type': 'application/json',
        if (profile.apiKey.trim().isNotEmpty)
          'Authorization': 'Key ${profile.apiKey.trim()}',
      };

  static Future<GenerateImageResult> generate(GenerateImageRequest req) async {
    final dio = ProviderHttpHelper.createDio(req.profile.timeout);
    final isEdit = req.inputImages.isNotEmpty;
    final params = req.params;
    final family = ModelCatalog.detectFamily(req.profile, req.model);
    final isSvg = params.outputFormat == 'svg';
    final endpoint = _mapEndpoint(req.model, isEdit, isSvg);

    final input = <String, dynamic>{
      'prompt': req.prompt,
      'num_images': params.n,
      'output_format': params.outputFormat,
      if (isEdit)
        'image_urls': List.generate(
          req.inputImages.length,
          (i) => req.resolvedInputImageUri(i),
        ),
    };

    if (family == ImageModelFamily.gemini || family == ImageModelFamily.grok) {
      if (params.aspectRatio != null && params.aspectRatio != 'auto') {
        input['aspect_ratio'] = params.aspectRatio;
      }
      if (params.resolution != null && params.resolution!.isNotEmpty) {
        input['resolution'] = family == ImageModelFamily.grok
            ? params.resolution!.toLowerCase()
            : (params.resolution == '512' ? '0.5K' : params.resolution);
      }
      if (family == ImageModelFamily.gemini) {
        if (params.background != 'auto') input['background'] = params.background;
        if (params.googleSearch) input['enable_web_search'] = true;
        if (params.imageSearch) input['enable_image_search'] = true;
        if (params.thinkingLevel != null && params.thinkingLevel != 'auto') {
          input['thinking_level'] = params.thinkingLevel;
        }
        if (params.safetyTolerance != null && params.safetyTolerance!.isNotEmpty) {
          input['safety_tolerance'] = params.safetyTolerance;
        }
        if (isEdit && req.maskPngBytes != null) {
          final binMask = ImageUtils.alphaMaskToBinaryPng(req.maskPngBytes!);
          input['mask_url'] = ImageUtils.bytesToDataUrl(binMask, mimeType: 'image/png');
        }
      }
    } else if (family == ImageModelFamily.seedream) {
      final dims = SizeUtils.parseDimensions(params.size);
      input['image_size'] = dims != null
          ? {'width': dims.width, 'height': dims.height}
          : 'auto_2K';
      input['watermark'] = params.watermark ?? false;
      if (params.background != 'auto') input['background'] = params.background;
    } else {
      final dims = SizeUtils.parseDimensions(params.size);
      input['image_size'] =
          dims != null ? {'width': dims.width, 'height': dims.height} : params.size;
      if (params.quality != 'auto') input['quality'] = params.quality;
      if (params.background != 'auto') input['background'] = params.background;
      if (params.complexity != 'auto') input['reasoning_effort'] = params.complexity;
      if (params.outputFormat == 'gif') {
        input['frame_count'] = params.frameCount;
        input['frame_duration_ms'] = params.frameDurationMs;
      }
      if (req.resolvedMaskUri != null) {
        input['mask_url'] = req.resolvedMaskUri;
      }
      if (req.markupPngBytes != null) {
        input['markup_image_url'] =
            ImageUtils.bytesToDataUrl(req.markupPngBytes!, mimeType: 'image/png');
      }
    }

    final submitUrl = '${_queueBaseUrl(req.profile)}/$endpoint';
    final submitResp = await dio.post(
      submitUrl,
      data: input,
      cancelToken: req.cancelToken,
      options: Options(headers: _headers(req.profile)),
    );

    if ((submitResp.statusCode ?? 0) < 200 || (submitResp.statusCode ?? 0) >= 300) {
      throw ProviderApiException(
        ProviderHttpHelper.extractErrorMessage(submitResp.data, submitResp.statusCode),
        statusCode: submitResp.statusCode,
        rawPayload: jsonEncode(submitResp.data),
      );
    }

    final data = submitResp.data;
    if (data is Map && data['request_id'] is String) {
      final requestId = data['request_id'] as String;
      req.onAsyncJobEnqueued?.call(
        AsyncJobInfo(
          kind: 'fal',
          taskId: requestId,
          endpoint: endpoint,
          profileId: req.profile.id,
        ),
      );
      return pollTask(
        profile: req.profile,
        endpoint: endpoint,
        requestId: requestId,
        outputFormat: params.outputFormat,
        cancelToken: req.cancelToken,
      );
    }

    return _parseFalResult(data, dio, params.outputFormat, req.cancelToken);
  }

  /// 轮询已入队的 fal.ai 异步任务（支持应用重启或网络重连后继续获取结果）
  static Future<GenerateImageResult> pollTask({
    required ApiProfile profile,
    required String endpoint,
    required String requestId,
    required String outputFormat,
    required CancelToken cancelToken,
  }) async {
    final dio = ProviderHttpHelper.createDio(profile.timeout);
    final base = _queueBaseUrl(profile);
    final statusUrl = '$base/$endpoint/requests/$requestId/status';
    final resultUrl = '$base/$endpoint/requests/$requestId';
    final deadline = DateTime.now().add(Duration(seconds: profile.timeout));

    while (DateTime.now().isBefore(deadline)) {
      if (cancelToken.isCancelled) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: statusUrl),
          reason: '已取消',
        );
      }

      try {
        final stResp = await dio.get(
          statusUrl,
          cancelToken: cancelToken,
          options: Options(headers: _headers(profile)),
        );
        if ((stResp.statusCode ?? 0) >= 200 && (stResp.statusCode ?? 0) < 300) {
          final status = (stResp.data is Map ? stResp.data['status'] : null)?.toString().toUpperCase();
          if (status == 'COMPLETED') {
            final resResp = await dio.get(
              resultUrl,
              cancelToken: cancelToken,
              options: Options(headers: _headers(profile)),
            );
            if ((resResp.statusCode ?? 0) < 200 || (resResp.statusCode ?? 0) >= 300) {
              throw ProviderApiException(
                ProviderHttpHelper.extractErrorMessage(resResp.data, resResp.statusCode),
                statusCode: resResp.statusCode,
              );
            }
            return await _parseFalResult(resResp.data, dio, outputFormat, cancelToken);
          }
          if (status == 'FAILED' || status == 'CANCELLED') {
            throw ProviderApiException(
              ProviderHttpHelper.extractErrorMessage(stResp.data, stResp.statusCode),
              rawPayload: jsonEncode(stResp.data),
            );
          }
        }
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        // 短暂网络波动时继续重试轮询，保证后台绘图不轻易失败
      }

      await Future.delayed(const Duration(seconds: 3));
    }

    throw ProviderApiException('fal.ai 任务轮询超时 (${profile.timeout}s)');
  }

  static Future<GenerateImageResult> _parseFalResult(
    dynamic payload,
    Dio dio,
    String outputFormat,
    CancelToken cancelToken,
  ) async {
    final mime = ImageUtils.mimeFromExtension(outputFormat);
    final candidates = <dynamic>[];
    if (payload is Map) {
      if (payload['svg'] != null) candidates.add(payload['svg']);
      if (payload['images'] is List) candidates.addAll(payload['images'] as List);
      if (payload['image'] != null) candidates.add(payload['image']);
      if (payload['url'] != null) candidates.add(payload['url']);
    }

    final images = <GeneratedImageData>[];
    for (final c in candidates) {
      String? value;
      Map<String, dynamic>? actual;
      if (c is String) {
        value = c;
      } else if (c is Map) {
        value = (c['url'] ?? c['b64_json'] ?? c['base64'] ?? c['data']) as String?;
        if (c['width'] is num && c['height'] is num) {
          actual = {'size': '${(c['width'] as num).round()}x${(c['height'] as num).round()}'};
        }
      }
      if (value == null || value.trim().isEmpty) continue;
      images.add(
        await ProviderHttpHelper.resolveImageValue(
          dio: dio,
          value: value,
          fallbackMime: mime,
          cancelToken: cancelToken,
          actualParams: actual,
        ),
      );
    }

    if (images.isEmpty) {
      throw ProviderApiException('fal.ai 未返回可用图片', rawPayload: jsonEncode(payload));
    }

    return GenerateImageResult(images: images, actualParams: images.first.actualParams);
  }
}
