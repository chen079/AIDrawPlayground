import 'dart:convert';
import 'package:dio/dio.dart';

import '../domain/image_utils.dart';
import '../domain/model_catalog.dart';
import '../domain/size_utils.dart';
import '../models/api_profile.dart';
import '../models/task_models.dart';
import 'http_template_provider.dart';
import 'provider_types.dart';
import 'sse_parser.dart';

class OpenAIImageProvider {
  /// 构造 OpenAI SVG 嵌套参数（`svg.model` 与 `svg.reasoning.effort`）
  static Map<String, dynamic>? buildSvgOptions(ApiProfile profile, {bool tool = false}) {
    final rawModel = profile.svgModel?.trim() ?? '';
    final model = rawModel.isNotEmpty ? rawModel : (tool ? null : ModelCatalog.defaultSvgModel);
    final effort = profile.svgReasoningEffort?.trim() ?? '';
    if (model == null && effort.isEmpty) return null;
    return {
      'model': ?model,
      if (effort.isNotEmpty) 'reasoning': {'effort': effort},
    };
  }

  static Future<GenerateImageResult> generate(GenerateImageRequest req) async {
    if (ModelCatalog.usesResponsesApi(req.profile, req.model)) {
      return _callResponsesApi(req);
    }
    return _callImagesApi(req);
  }

  static Future<GenerateImageResult> _callImagesApi(GenerateImageRequest req) async {
    final dio = ProviderHttpHelper.createDio(req.profile.timeout);
    final isEdit = req.inputImages.isNotEmpty;
    final params = req.params;
    final mime = ImageUtils.mimeFromExtension(params.outputFormat);
    final normalizedSize =
        params.size == 'auto' ? 'auto' : SizeUtils.normalizeImageSize(params.size);
    final isVectorOrGif = params.outputFormat == 'svg' || params.outputFormat == 'gif';
    final stream = req.profile.streamImages && !isVectorOrGif;

    final headers = <String, dynamic>{
      if (req.profile.apiKey.trim().isNotEmpty)
        'Authorization': 'Bearer ${req.profile.apiKey.trim()}',
    };

    Response<dynamic> response;
    if (isEdit) {
      final url = ProviderHttpHelper.buildUrl(req.profile.baseUrl, 'images/edits');
      final form = FormData();
      form.fields.add(MapEntry('model', req.model));
      form.fields.add(MapEntry('prompt', req.prompt));
      if (normalizedSize != 'auto') form.fields.add(MapEntry('size', normalizedSize));
      if (params.quality != 'auto') form.fields.add(MapEntry('quality', params.quality));
      if (params.moderation != 'auto') {
        form.fields.add(MapEntry('moderation', params.moderation));
      }
      if (params.complexity != 'auto') {
        form.fields.add(MapEntry('complexity', params.complexity));
      }
      form.fields.add(MapEntry('output_format', params.outputFormat));
      if (params.outputCompression != null &&
          (params.outputFormat == 'jpeg' || params.outputFormat == 'webp')) {
        form.fields.add(MapEntry('output_compression', '${params.outputCompression}'));
      }
      if (params.background != 'auto') {
        form.fields.add(MapEntry('background', params.background));
      }
      if (params.n > 1) form.fields.add(MapEntry('n', '${params.n}'));
      if (req.profile.responseFormatB64Json) {
        form.fields.add(const MapEntry('response_format', 'b64_json'));
      }
      if (stream) {
        form.fields.add(const MapEntry('stream', 'true'));
        form.fields.add(MapEntry('partial_images', '${req.profile.streamPartialImages}'));
      }
      if (params.outputFormat == 'gif') {
        form.fields.add(MapEntry('frame_count', '${params.frameCount}'));
        form.fields.add(MapEntry('frame_duration_ms', '${params.frameDurationMs}'));
      }
      if (params.outputFormat == 'svg') {
        final svgOpts = buildSvgOptions(req.profile, tool: false);
        if (svgOpts != null) {
          if (svgOpts['model'] is String) {
            form.fields.add(MapEntry('svg[model]', svgOpts['model'] as String));
          }
          final reasoning = svgOpts['reasoning'];
          if (reasoning is Map && reasoning['effort'] is String) {
            form.fields.add(
              MapEntry('svg[reasoning][effort]', reasoning['effort'] as String),
            );
          }
        }
      }

      final imageField = req.inputImages.length > 1 ? 'image[]' : 'image';
      for (var i = 0; i < req.inputImages.length; i++) {
        final item = req.inputImages[i];
        final rawBytes =
            (req.maskPngBytes != null && i == 0) ? ImageUtils.ensurePngBytes(item.bytes) : item.bytes;
        final ext = (req.maskPngBytes != null && i == 0)
            ? 'png'
            : ImageUtils.extensionFromMime(item.mimeType);
        form.files.add(
          MapEntry(
            imageField,
            MultipartFile.fromBytes(
              rawBytes,
              filename: 'input-${i + 1}.$ext',
              contentType: DioMediaType.parse(
                (req.maskPngBytes != null && i == 0) ? 'image/png' : item.mimeType,
              ),
            ),
          ),
        );
      }

      if (req.maskPngBytes != null) {
        form.files.add(
          MapEntry(
            'mask',
            MultipartFile.fromBytes(
              req.maskPngBytes!,
              filename: 'mask.png',
              contentType: DioMediaType.parse('image/png'),
            ),
          ),
        );
      }
      if (req.markupPngBytes != null) {
        form.files.add(
          MapEntry(
            'markup',
            MultipartFile.fromBytes(
              req.markupPngBytes!,
              filename: 'markup.png',
              contentType: DioMediaType.parse('image/png'),
            ),
          ),
        );
      }

      response = await dio.post(
        url,
        data: form,
        cancelToken: req.cancelToken,
        options: Options(
          headers: headers,
          responseType: stream ? ResponseType.stream : ResponseType.json,
        ),
      );
    } else {
      final url = ProviderHttpHelper.buildUrl(req.profile.baseUrl, 'images/generations');
      final body = <String, dynamic>{
        'model': req.model,
        'prompt': req.prompt,
        'size': normalizedSize,
        if (params.quality != 'auto') 'quality': params.quality,
        if (params.moderation != 'auto') 'moderation': params.moderation,
        if (params.complexity != 'auto') 'complexity': params.complexity,
        'output_format': params.outputFormat,
        if (params.outputCompression != null &&
            (params.outputFormat == 'jpeg' || params.outputFormat == 'webp'))
          'output_compression': params.outputCompression,
        if (params.background != 'auto') 'background': params.background,
        if (params.n > 1) 'n': params.n,
        if (req.profile.responseFormatB64Json) 'response_format': 'b64_json',
        if (stream) 'stream': true,
        if (stream) 'partial_images': req.profile.streamPartialImages,
        if (params.outputFormat == 'gif') 'frame_count': params.frameCount,
        if (params.outputFormat == 'gif') 'frame_duration_ms': params.frameDurationMs,
        if (params.outputFormat == 'svg')
          'svg': ?buildSvgOptions(req.profile, tool: false),
      };

      response = await dio.post(
        url,
        data: body,
        cancelToken: req.cancelToken,
        options: Options(
          headers: {...headers, 'Content-Type': 'application/json'},
          responseType: stream ? ResponseType.stream : ResponseType.json,
        ),
      );
    }

    final status = response.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      dynamic errBody = response.data;
      if (errBody is ResponseBody) {
        errBody = await utf8.decoder.bind(errBody.stream).join();
      }
      throw ProviderApiException(
        ProviderHttpHelper.extractErrorMessage(errBody, status),
        statusCode: status,
        rawPayload: errBody is String ? errBody : jsonEncode(errBody),
      );
    }

    final contentType = response.headers.value('content-type') ?? '';
    if (stream && response.data is ResponseBody) {
      final body = response.data as ResponseBody;
      if (contentType.contains('text/event-stream')) {
        return _parseImagesSseStream(body, dio, mime, req);
      }
      final text = await utf8.decoder.bind(body.stream).join();
      final decoded = jsonDecode(text);
      return parseOrPollImagesPayload(decoded, dio, mime, req);
    }

    return parseOrPollImagesPayload(response.data, dio, mime, req);
  }

  /// 检测兼容接口是否返回了异步任务 ID（如 APIMart 的 `data.0.task_id`），若是则自动轮询 `/tasks/{task_id}`
  static String? extractAsyncTaskId(dynamic payload) {
    final fromList = ProviderHttpHelper.getByPath(payload, 'data.0.task_id');
    if (fromList is String && fromList.trim().isNotEmpty) return fromList.trim();
    if (ProviderHttpHelper.getByPath(payload, 'data.object') == 'generation.task') {
      final id = ProviderHttpHelper.getByPath(payload, 'data.id');
      if (id is String && id.trim().isNotEmpty) return id.trim();
    }
    final topTaskId = ProviderHttpHelper.getByPath(payload, 'task_id');
    if (topTaskId is String && topTaskId.trim().isNotEmpty) return topTaskId.trim();
    return null;
  }

  static Future<GenerateImageResult> parseOrPollImagesPayload(
    dynamic payload,
    Dio dio,
    String mime,
    GenerateImageRequest req,
  ) async {
    final taskId = extractAsyncTaskId(payload);
    if (taskId != null) {
      req.onAsyncJobEnqueued?.call(
        AsyncJobInfo(
          kind: 'openai_task',
          taskId: taskId,
          profileId: req.profile.id,
        ),
      );
      return HttpTemplateImageProvider.pollTask(
        profile: req.profile,
        poll: CustomProviderDefinition.openAiCompatAsyncTask.poll!,
        taskId: taskId,
        fallbackMime: mime,
        cancelToken: req.cancelToken,
      );
    }
    return parseImagesJsonPayload(payload, dio, mime, req.cancelToken);
  }

  static Future<GenerateImageResult> _parseImagesSseStream(
    ResponseBody body,
    Dio dio,
    String mime,
    GenerateImageRequest req,
  ) async {
    final completedItems = <Map<String, dynamic>>[];
    Map<String, dynamic>? resultPayload;

    await for (final event in parseJsonSseStream(body.stream)) {
      final type = event['type'] as String? ?? '';
      final obj = event['object'] as String? ?? '';

      if (type == 'error' || event['error'] != null) {
        throw ProviderApiException(
          ProviderHttpHelper.extractErrorMessage(event, null),
          rawPayload: jsonEncode(event),
        );
      }

      if (type == 'image_generation.partial_image' || type == 'image_edit.partial_image') {
        final b64 = event['b64_json'] as String?;
        if (b64 != null && b64.isNotEmpty) {
          try {
            final bytes = base64Decode(b64);
            req.onPartialImage?.call(bytes, ImageUtils.detectMimeFromBytes(bytes, fallback: mime));
          } catch (_) {}
        }
        continue;
      }

      if (obj == 'image.generation.result' || obj == 'image.edit.result') {
        resultPayload = event;
        break;
      }

      if (type == 'image_generation.completed' || type == 'image_edit.completed') {
        completedItems.add(event);
      }
    }

    if (resultPayload != null) {
      return parseImagesJsonPayload(resultPayload, dio, mime, req.cancelToken);
    }
    if (completedItems.isEmpty) {
      throw ProviderApiException('流式接口未返回最终图片数据');
    }
    return parseImagesJsonPayload({'data': completedItems}, dio, mime, req.cancelToken);
  }

  static Future<GenerateImageResult> parseImagesJsonPayload(
    dynamic payload,
    Dio dio,
    String mime,
    CancelToken cancelToken,
  ) async {
    final map = payload is Map<String, dynamic>
        ? payload
        : payload is Map
            ? Map<String, dynamic>.from(payload)
            : payload is List
                ? <String, dynamic>{'data': payload}
                : null;
    final dataList = map?['data'];
    if (dataList is! List || dataList.isEmpty) {
      throw ProviderApiException(
        '接口未返回可识别的图片数据，请检查服务商响应格式或使用自定义服务商。',
        rawPayload: jsonEncode(payload),
      );
    }

    final topActual = _pickActualParams(map);
    final images = <GeneratedImageData>[];
    final rawImageUrls = <String>[];
    final remoteOutputs = <RemoteImageOutput>[];
    var reqIndex = 0;

    for (final rawItem in dataList) {
      if (rawItem is! Map) continue;
      final item = Map<String, dynamic>.from(rawItem);
      final urlVal = item['url'] as String?;
      final b64Val = item['b64_json'] as String?;
      final value = (b64Val != null && b64Val.trim().isNotEmpty) ? b64Val : urlVal;
      if (value == null || value.trim().isEmpty) continue;
      if (urlVal != null && (urlVal.startsWith('http://') || urlVal.startsWith('https://'))) {
        rawImageUrls.add(urlVal.trim());
      }
      final itemActual = {...?topActual, ...?_pickActualParams(item)};
      final idx = reqIndex++;
      try {
        final img = await ProviderHttpHelper.resolveImageValue(
          dio: dio,
          value: value,
          fallbackMime: mime,
          cancelToken: cancelToken,
          revisedPrompt: item['revised_prompt'] as String?,
          actualParams: itemActual.isEmpty ? null : itemActual,
        );
        images.add(img);
      } catch (e) {
        if (urlVal != null &&
            (urlVal.startsWith('http://') || urlVal.startsWith('https://'))) {
          remoteOutputs.add(
            RemoteImageOutput(
              requestIndex: idx,
              url: urlVal.trim(),
              downloadError: e.toString(),
              revisedPrompt: item['revised_prompt'] as String?,
              actualParams: itemActual.isEmpty ? null : itemActual,
            ),
          );
        } else {
          rethrow;
        }
      }
    }

    if (images.isEmpty && remoteOutputs.isEmpty) {
      throw ProviderApiException(
        '接口返回列表为空或不包含图片链接/Base64。',
        rawPayload: ProviderHttpHelper.safeCompactPayload(payload),
      );
    }

    return GenerateImageResult(
      images: images,
      actualParams: topActual,
      rawImageUrls: rawImageUrls,
      remoteOutputs: remoteOutputs,
      rawResponsePayload: ProviderHttpHelper.safeCompactPayload(payload),
    );
  }

  static Future<GenerateImageResult> _callResponsesApi(GenerateImageRequest req) async {
    final dio = ProviderHttpHelper.createDio(req.profile.timeout);
    final params = req.params;
    final mime = ImageUtils.mimeFromExtension(params.outputFormat);
    final normalizedSize =
        params.size == 'auto' ? 'auto' : SizeUtils.normalizeImageSize(params.size);
    final stream = req.profile.streamImages && params.outputFormat != 'svg';

    final content = <Map<String, dynamic>>[
      {'type': 'input_text', 'text': req.prompt},
      for (var i = 0; i < req.inputImages.length; i++)
        {
          'type': 'input_image',
          'image_url': req.resolvedInputImageUri(i),
        },
    ];

    final tool = <String, dynamic>{
      'type': 'image_generation',
      'action': req.inputImages.isNotEmpty ? 'edit' : 'generate',
      if (req.profile.imageGenerationModel?.trim().isNotEmpty ?? false)
        'model': req.profile.imageGenerationModel!.trim(),
      'size': normalizedSize,
      if (params.quality != 'auto') 'quality': params.quality,
      if (params.moderation != 'auto') 'moderation': params.moderation,
      if (params.complexity != 'auto') 'complexity': params.complexity,
      'output_format': params.outputFormat,
      if (params.outputCompression != null &&
          (params.outputFormat == 'jpeg' || params.outputFormat == 'webp'))
        'output_compression': params.outputCompression,
      if (params.background != 'auto') 'background': params.background,
      if (params.outputFormat == 'gif') 'frame_count': params.frameCount,
      if (params.outputFormat == 'gif') 'frame_duration_ms': params.frameDurationMs,
      if (params.outputFormat == 'svg')
        'svg': ?buildSvgOptions(req.profile, tool: true),
      if (stream && params.outputFormat != 'gif')
        'partial_images': req.profile.streamPartialImages,
      if (req.resolvedMaskUri != null)
        'input_image_mask': {
          'image_url': req.resolvedMaskUri,
        },
    };

    final body = <String, dynamic>{
      'model': req.model,
      'input': [
        {'role': 'user', 'content': content},
      ],
      'tools': [tool],
      'tool_choice': req.profile.codexCli ? 'auto' : 'required',
      if (req.profile.reasoningEffort != null && req.profile.reasoningEffort!.isNotEmpty)
        'reasoning': {'effort': req.profile.reasoningEffort},
      if (stream) 'stream': true,
    };

    final url = ProviderHttpHelper.buildUrl(req.profile.baseUrl, 'responses');
    final resp = await dio.post(
      url,
      data: body,
      cancelToken: req.cancelToken,
      options: Options(
        headers: {
          if (req.profile.apiKey.trim().isNotEmpty)
            'Authorization': 'Bearer ${req.profile.apiKey.trim()}',
          'Content-Type': 'application/json',
        },
        responseType: stream ? ResponseType.stream : ResponseType.json,
      ),
    );

    final status = resp.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      dynamic errBody = resp.data;
      if (errBody is ResponseBody) {
        errBody = await utf8.decoder.bind(errBody.stream).join();
      }
      throw ProviderApiException(
        ProviderHttpHelper.extractErrorMessage(errBody, status),
        statusCode: status,
        rawPayload: errBody is String ? errBody : jsonEncode(errBody),
      );
    }

    if (stream && resp.data is ResponseBody) {
      final rb = resp.data as ResponseBody;
      final contentType = resp.headers.value('content-type') ?? '';
      if (contentType.contains('text/event-stream')) {
        final outputItems = <Map<String, dynamic>>[];
        Map<String, dynamic>? completedResp;

        await for (final event in parseJsonSseStream(rb.stream)) {
          final type = event['type'] as String? ?? '';
          if (type == 'error' || event['error'] != null) {
            throw ProviderApiException(
              ProviderHttpHelper.extractErrorMessage(event, null),
              rawPayload: jsonEncode(event),
            );
          }
          if (type == 'response.image_generation_call.partial_image') {
            final b64 = event['partial_image_b64'] as String?;
            if (b64 != null && b64.isNotEmpty) {
              try {
                final bytes = base64Decode(b64);
                req.onPartialImage?.call(bytes, ImageUtils.detectMimeFromBytes(bytes, fallback: mime));
              } catch (_) {}
            }
            continue;
          }
          if (type == 'response.output_item.done' && event['item'] is Map) {
            outputItems.add(Map<String, dynamic>.from(event['item'] as Map));
          }
          if (type == 'response.completed' && event['response'] is Map) {
            completedResp = Map<String, dynamic>.from(event['response'] as Map);
          }
        }
        final finalOutput = (completedResp?['output'] as List?) ?? outputItems;
        return _parseResponsesOutput(finalOutput, dio, mime, req.cancelToken);
      }

      final text = await utf8.decoder.bind(rb.stream).join();
      final decoded = jsonDecode(text);
      return _parseResponsesOutput(
        (decoded is Map ? decoded['output'] as List? : null) ?? const [],
        dio,
        mime,
        req.cancelToken,
      );
    }

    final output = (resp.data is Map ? resp.data['output'] as List? : null) ?? const [];
    return _parseResponsesOutput(output, dio, mime, req.cancelToken);
  }

  static Future<GenerateImageResult> _parseResponsesOutput(
    List<dynamic> output,
    Dio dio,
    String mime,
    CancelToken cancelToken,
  ) async {
    final images = <GeneratedImageData>[];
    final rawImageUrls = <String>[];
    final remoteOutputs = <RemoteImageOutput>[];
    var reqIdx = 0;

    for (final raw in output) {
      if (raw is! Map) continue;
      final item = Map<String, dynamic>.from(raw);
      if (item['type'] != 'image_generation_call') continue;
      final res = item['result'];
      String? value;
      String? urlVal;
      if (res is String && res.trim().isNotEmpty) {
        value = res;
        if (res.startsWith('http://') || res.startsWith('https://')) urlVal = res.trim();
      } else if (res is Map) {
        value = (res['b64_json'] ?? res['base64'] ?? res['url'] ?? res['image']) as String?;
        if (res['url'] is String && (res['url'] as String).startsWith('http')) {
          urlVal = (res['url'] as String).trim();
        }
      }
      if (value == null || value.trim().isEmpty) continue;
      if (urlVal != null) rawImageUrls.add(urlVal);
      final idx = reqIdx++;
      try {
        images.add(
          await ProviderHttpHelper.resolveImageValue(
            dio: dio,
            value: value,
            fallbackMime: mime,
            cancelToken: cancelToken,
            revisedPrompt: item['revised_prompt'] as String?,
            actualParams: _pickActualParams(item),
          ),
        );
      } catch (e) {
        if (urlVal != null) {
          remoteOutputs.add(
            RemoteImageOutput(
              requestIndex: idx,
              url: urlVal,
              downloadError: e.toString(),
              revisedPrompt: item['revised_prompt'] as String?,
              actualParams: _pickActualParams(item),
            ),
          );
        } else {
          rethrow;
        }
      }
    }
    if (images.isEmpty && remoteOutputs.isEmpty) {
      throw ProviderApiException(
        'Responses 接口未返回图片结果',
        rawPayload: ProviderHttpHelper.safeCompactPayload(output),
      );
    }
    return GenerateImageResult(
      images: images,
      actualParams: images.isNotEmpty ? images.first.actualParams : null,
      rawImageUrls: rawImageUrls,
      remoteOutputs: remoteOutputs,
      rawResponsePayload: ProviderHttpHelper.safeCompactPayload(output),
    );
  }

  static Map<String, dynamic>? _pickActualParams(Map<String, dynamic>? src) {
    if (src == null) return null;
    final out = <String, dynamic>{};
    for (final k in ['size', 'quality', 'output_format', 'output_compression', 'moderation']) {
      if (src[k] != null) out[k] = src[k];
    }
    return out.isEmpty ? null : out;
  }

  static Future<List<String>> fetchModels(ApiProfile profile, {String? customPath}) async {
    final dio = ProviderHttpHelper.createDio(30);
    final url = ProviderHttpHelper.buildUrl(
      profile.baseUrl,
      customPath ?? 'models',
      defaultVersion: profile.provider == BuiltInProviders.bytedance ? 'v3' : 'v1',
    );
    final resp = await dio.get(
      url,
      options: Options(
        headers: {
          if (profile.apiKey.trim().isNotEmpty)
            'Authorization': 'Bearer ${profile.apiKey.trim()}',
        },
      ),
    );
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw ProviderApiException(
        ProviderHttpHelper.extractErrorMessage(resp.data, resp.statusCode),
        statusCode: resp.statusCode,
      );
    }
    final list = ProviderHttpHelper.getByPath(resp.data, 'data') ??
        ProviderHttpHelper.getByPath(resp.data, 'models');
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((e) => (e['id'] ?? e['name'] ?? '').toString().replaceFirst(RegExp(r'^models/'), '').trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }
}
