import 'dart:convert';
import 'package:dio/dio.dart';

import '../domain/image_utils.dart';
import '../domain/size_utils.dart';
import '../models/api_profile.dart';
import '../models/task_models.dart';
import 'provider_types.dart';

/// 通用自定义 HTTP 模板图像服务商引擎（同时驱动内置 sub2api-async 与用户自定义服务商）
class HttpTemplateImageProvider {
  static Map<String, dynamic> _buildContext(GenerateImageRequest req) {
    final params = req.params;
    final normalizedSize =
        params.size == 'auto' ? 'auto' : SizeUtils.normalizeImageSize(params.size);
    return {
      'profile': {
        'model': req.model,
        'baseUrl': req.profile.baseUrl,
      },
      'prompt': req.prompt,
      'mode': req.inputImages.isNotEmpty ? 'image-to-image' : 'text-to-image',
      if (params.resolution != null && params.resolution!.isNotEmpty)
        'resolution': {
          'upper': params.resolution!.toUpperCase(),
          'lower': params.resolution!.toLowerCase(),
        },
      'params': {
        'size': normalizedSize,
        if (params.aspectRatio != null && params.aspectRatio != 'auto')
          'aspect_ratio': params.aspectRatio,
        if (params.resolution != null) 'resolution': params.resolution,
        if (params.quality != 'auto') 'quality': params.quality,
        if (params.complexity != 'auto') 'complexity': params.complexity,
        'output_format': params.outputFormat,
        if (params.outputCompression != null) 'output_compression': params.outputCompression,
        if (params.moderation != 'auto') 'moderation': params.moderation,
        if (params.safetyTolerance != null && params.safetyTolerance!.isNotEmpty)
          'safety_tolerance': params.safetyTolerance,
        'n': params.n,
        if (params.background != 'auto') 'background': params.background,
        if (params.watermark != null) 'watermark': params.watermark,
        if (params.googleSearch) 'google_search': true,
        if (params.imageSearch) 'image_search': true,
        if (params.outputFormat == 'gif') 'frame_count': params.frameCount,
        if (params.outputFormat == 'gif') 'frame_duration_ms': params.frameDurationMs,
      },
      'inputImages': {
        if (req.inputImages.isNotEmpty)
          'dataUrls': List.generate(
            req.inputImages.length,
            (i) => req.resolvedInputImageUri(i),
          ),
        if (req.inputImageUrls.whereType<String>().where((u) => u.isNotEmpty).isNotEmpty)
          'urls': req.inputImageUrls.whereType<String>().where((u) => u.isNotEmpty).toList(),
        if (req.inputImages.isNotEmpty)
          'base64': req.inputImages.map((e) => base64Encode(e.bytes)).toList(),
        'count': req.inputImages.length,
      },
      'mask': {
        if (req.resolvedMaskUri != null) 'dataUrl': req.resolvedMaskUri,
        if (req.maskImageUrl != null && req.maskImageUrl!.isNotEmpty)
          'url': req.maskImageUrl,
      },
    };
  }

  static dynamic resolveTemplate(
    dynamic value,
    Map<String, dynamic> ctx,
    Map<String, List<dynamic>>? omitValues,
  ) {
    if (value is String && value.startsWith(r'$')) {
      final resolved = ProviderHttpHelper.getByPath(ctx, value.substring(1));
      final omits = omitValues?[value];
      if (omits != null && omits.contains(resolved)) return null;
      return resolved;
    }
    if (value is List) {
      return value
          .map((e) => resolveTemplate(e, ctx, omitValues))
          .where((e) => e != null)
          .toList();
    }
    if (value is Map) {
      final out = <String, dynamic>{};
      value.forEach((k, v) {
        final resolved = resolveTemplate(v, ctx, omitValues);
        if (resolved != null && !(resolved is List && resolved.isEmpty)) {
          out['$k'] = resolved;
        }
      });
      return out;
    }
    return value;
  }

  static Future<GenerateImageResult> generate(
    GenerateImageRequest req,
    CustomProviderDefinition def,
  ) async {
    final dio = ProviderHttpHelper.createDio(req.profile.timeout);
    final isEdit = req.inputImages.isNotEmpty;
    final resolved = def.resolveForModel(req.model);
    final mapping =
        (isEdit && resolved.editSubmit != null) ? resolved.editSubmit! : resolved.submit;
    final pollMapping = resolved.poll;
    final ctx = _buildContext(req);
    final url = ProviderHttpHelper.buildUrl(req.profile.baseUrl, mapping.path);
    final headers = <String, dynamic>{
      if (req.profile.apiKey.trim().isNotEmpty)
        'Authorization': 'Bearer ${req.profile.apiKey.trim()}',
    };

    dynamic data;
    if (mapping.contentType == 'multipart') {
      final form = FormData();
      final body = resolveTemplate(mapping.body ?? const {}, ctx, mapping.omitValues);
      if (body is Map) {
        body.forEach((k, v) {
          if (v == null) return;
          if (v is List) {
            for (final item in v) {
              form.fields.add(MapEntry('$k', '$item'));
            }
          } else {
            form.fields.add(MapEntry('$k', '$v'));
          }
        });
      }
      for (final fileMap in mapping.files) {
        if (fileMap.source == 'inputImages') {
          for (var i = 0; i < req.inputImages.length; i++) {
            final img = req.inputImages[i];
            final ext = ImageUtils.extensionFromMime(img.mimeType);
            form.files.add(
              MapEntry(
                fileMap.field,
                MultipartFile.fromBytes(
                  img.bytes,
                  filename: 'input-${i + 1}.$ext',
                  contentType: DioMediaType.parse(img.mimeType),
                ),
              ),
            );
          }
        } else if (fileMap.source == 'mask' && req.maskPngBytes != null) {
          form.files.add(
            MapEntry(
              fileMap.field,
              MultipartFile.fromBytes(
                req.maskPngBytes!,
                filename: 'mask.png',
                contentType: DioMediaType.parse('image/png'),
              ),
            ),
          );
        }
      }
      data = form;
    } else {
      headers['Content-Type'] = 'application/json';
      data = resolveTemplate(mapping.body ?? const {}, ctx, mapping.omitValues);
    }

    final query = mapping.query?.map(
      (k, v) => MapEntry(k, '${resolveTemplate(v, ctx, mapping.omitValues) ?? ''}'),
    )?..removeWhere((_, v) => v.isEmpty);

    final resp = await dio.request(
      url,
      data: mapping.method == 'GET' ? null : data,
      queryParameters: query,
      cancelToken: req.cancelToken,
      options: Options(method: mapping.method, headers: headers),
    );

    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw ProviderApiException(
        ProviderHttpHelper.extractErrorMessage(resp.data, resp.statusCode),
        statusCode: resp.statusCode,
        rawPayload: jsonEncode(resp.data),
      );
    }

    final mime = ImageUtils.mimeFromExtension(req.params.outputFormat);
    if (mapping.taskIdPath != null && pollMapping != null) {
      final taskId = ProviderHttpHelper.getByPath(resp.data, mapping.taskIdPath)?.toString().trim();
      if (taskId == null || taskId.isEmpty) {
        throw ProviderApiException(
          '异步接口未返回 task_id（路径：${mapping.taskIdPath}）',
          rawPayload: jsonEncode(resp.data),
        );
      }
      req.onAsyncJobEnqueued?.call(
        AsyncJobInfo(kind: 'custom', taskId: taskId, profileId: req.profile.id),
      );
      return pollTask(
        profile: req.profile,
        poll: pollMapping,
        taskId: taskId,
        fallbackMime: mime,
        cancelToken: req.cancelToken,
      );
    }

    final resultMapping = mapping.result ?? const CustomProviderResultMapping();
    return _extractImagesFromPayload(resp.data, resultMapping, dio, mime, req.cancelToken);
  }

  static Future<GenerateImageResult> pollTask({
    required ApiProfile profile,
    required CustomProviderPollMapping poll,
    required String taskId,
    required String fallbackMime,
    required CancelToken cancelToken,
  }) async {
    final dio = ProviderHttpHelper.createDio(profile.timeout);
    final path = poll.path.replaceAll('{task_id}', Uri.encodeComponent(taskId));
    final url = ProviderHttpHelper.buildUrl(profile.baseUrl, path);
    final deadline = DateTime.now().add(Duration(seconds: profile.timeout));

    while (DateTime.now().isBefore(deadline)) {
      if (cancelToken.isCancelled) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: url),
          reason: '已取消',
        );
      }

      try {
        final resp = await dio.request(
          url,
          queryParameters: poll.query,
          cancelToken: cancelToken,
          options: Options(
            method: poll.method,
            headers: {
              if (profile.apiKey.trim().isNotEmpty)
                'Authorization': 'Bearer ${profile.apiKey.trim()}',
            },
          ),
        );
        if ((resp.statusCode ?? 0) >= 200 && (resp.statusCode ?? 0) < 300) {
          final rawStatus = ProviderHttpHelper.getByPath(resp.data, poll.statusPath) ??
              ProviderHttpHelper.getByPath(resp.data, 'status');
          final statusText = rawStatus?.toString().trim() ?? '';
          final statusLower = statusText.toLowerCase();
          final isSuccess = poll.successValues.any((s) => s.toLowerCase() == statusLower);
          final isFailure = poll.failureValues.any((s) => s.toLowerCase() == statusLower);
          if (isSuccess) {
            return await _extractImagesFromPayload(
              resp.data,
              poll.result,
              dio,
              fallbackMime,
              cancelToken,
            );
          }
          if (isFailure) {
            final errVal = (poll.errorPath != null
                    ? ProviderHttpHelper.getByPath(resp.data, poll.errorPath)
                    : null) ??
                ProviderHttpHelper.getByPath(resp.data, 'data.fail_reason') ??
                ProviderHttpHelper.getByPath(resp.data, 'error.message');
            throw ProviderApiException(
              errVal?.toString().trim().isNotEmpty == true
                  ? errVal.toString()
                  : '异步生成任务失败 (status=$statusText)',
              rawPayload: jsonEncode(resp.data),
            );
          }
        }
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        // 瞬时断网时继续重试轮询
      }

      await Future.delayed(Duration(seconds: poll.intervalSeconds));
    }

    throw ProviderApiException('异步任务轮询超时 (${profile.timeout}s)');
  }

  static Future<GenerateImageResult> _extractImagesFromPayload(
    dynamic payload,
    CustomProviderResultMapping mapping,
    Dio dio,
    String fallbackMime,
    CancelToken cancelToken,
  ) async {
    final values = <String>[];
    for (final path in mapping.b64JsonPaths) {
      for (final item in ProviderHttpHelper.getAllByPath(payload, path)) {
        if (item is String && item.trim().isNotEmpty) values.add(item);
      }
    }
    for (final path in mapping.imageUrlPaths) {
      for (final item in ProviderHttpHelper.getAllByPath(payload, path)) {
        if (item is String && item.trim().isNotEmpty) values.add(item);
      }
    }

    final unique = values.toSet().toList();
    if (unique.isEmpty) {
      throw ProviderApiException('自定义服务商响应中未找到图片数据', rawPayload: jsonEncode(payload));
    }

    final images = <GeneratedImageData>[];
    for (final v in unique) {
      images.add(
        await ProviderHttpHelper.resolveImageValue(
          dio: dio,
          value: v,
          fallbackMime: fallbackMime,
          cancelToken: cancelToken,
        ),
      );
    }
    return GenerateImageResult(images: images);
  }
}
