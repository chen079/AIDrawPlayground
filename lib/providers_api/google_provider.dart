import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';

import '../domain/image_utils.dart';
import '../domain/model_catalog.dart';
import '../models/api_profile.dart';
import '../models/task_models.dart';
import 'provider_types.dart';
import 'sse_parser.dart';

class GoogleGeminiProvider {
  static Future<GenerateImageResult> generate(GenerateImageRequest req) async {
    final n = req.params.n.clamp(1, 10);
    if (n <= 1) return _generateSingle(req);

    // Gemini generateContent 不支持 n 参数，多张并发独立请求
    final futures = List.generate(n, (_) => _generateSingle(req));
    final results = await Future.wait(futures);
    final images = <GeneratedImageData>[];
    final sources = <ImageSearchSource>[];
    for (final r in results) {
      images.addAll(r.images);
      for (final s in r.searchSources) {
        if (!sources.any((e) => e.uri == s.uri)) sources.add(s);
      }
    }
    return GenerateImageResult(
      images: images,
      actualParams: results.first.actualParams,
      searchSources: sources,
    );
  }

  static Future<GenerateImageResult> _generateSingle(GenerateImageRequest req) async {
    final dio = ProviderHttpHelper.createDio(req.profile.timeout);
    final model = req.model.trim().replaceFirst(RegExp(r'^models/'), '');
    final params = req.params;
    final isNb3 = ModelCatalog.isNanoBanana3(model);
    final isSvg = isNb3 && params.outputFormat == 'svg';
    final streaming = req.profile.streamImages && !isSvg;

    final effectivePrompt = req.imagePromptHints &&
            !req.prompt.trim().toLowerCase().startsWith('generate an image') &&
            !req.prompt.trim().startsWith('请生成一张图片')
        ? 'Generate an image:\n${req.prompt}'
        : req.prompt;
    final parts = <Map<String, dynamic>>[
      {'text': effectivePrompt},
    ];

    Uint8List? binaryMask;
    if (isNb3 && !isSvg && req.maskPngBytes != null && req.inputImages.isNotEmpty) {
      binaryMask = ImageUtils.alphaMaskToBinaryPng(req.maskPngBytes!);
    }

    for (var i = 0; i < req.inputImages.length; i++) {
      final item = req.inputImages[i];
      final inlineData = {
        'mimeType': item.mimeType,
        'data': base64Encode(item.bytes),
      };
      if (binaryMask != null && i == 0) {
        parts.add({
          'inlineData': inlineData,
          'imageMetadata': {'referenceType': 'BASE_IMAGE'},
        });
        parts.add({
          'inlineData': {
            'mimeType': 'image/png',
            'data': base64Encode(binaryMask),
          },
          'imageMetadata': {'referenceType': 'MASK'},
        });
      } else {
        parts.add({'inlineData': inlineData});
      }
    }

    final imageConfig = <String, dynamic>{
      if (params.aspectRatio != null && params.aspectRatio != 'auto')
        'aspectRatio': params.aspectRatio,
      if (params.resolution != null && params.resolution!.isNotEmpty)
        'imageSize': params.resolution,
      if (isNb3 && !isSvg && params.background != 'auto')
        'background': params.background.toUpperCase(),
      if (isSvg) 'task': 'SVG_LAYERING',
    };

    final thinkingConfig = (params.thinkingLevel != null && params.thinkingLevel != 'auto') || streaming
        ? <String, dynamic>{
            if (params.thinkingLevel != null && params.thinkingLevel != 'auto')
              'thinkingLevel': params.thinkingLevel!.toUpperCase(),
            if (streaming) 'includeThoughts': true,
          }
        : null;

    final tools = (!isSvg && (params.googleSearch || params.imageSearch))
        ? [
            {
              'googleSearch': {
                'searchTypes': {
                  if (params.googleSearch) 'webSearch': <String, dynamic>{},
                  if (params.imageSearch) 'imageSearch': <String, dynamic>{},
                },
              },
            }
          ]
        : null;

    final action = streaming ? 'streamGenerateContent?alt=sse' : 'generateContent';
    final url = ProviderHttpHelper.buildUrl(
      req.profile.baseUrl,
      'models/$model:$action',
      defaultVersion: 'v1beta',
    );

    final body = <String, dynamic>{
      'contents': [
        {'role': 'user', 'parts': parts},
      ],
      'tools': ?tools,
      'generationConfig': {
        'responseModalities': ['IMAGE'],
        if (imageConfig.isNotEmpty) 'imageConfig': imageConfig,
        'thinkingConfig': ?thinkingConfig,
      },
    };

    final resp = await dio.post(
      url,
      data: body,
      cancelToken: req.cancelToken,
      options: Options(
        headers: {
          'Content-Type': 'application/json',
          if (req.profile.apiKey.trim().isNotEmpty)
            'x-goog-api-key': req.profile.apiKey.trim(),
        },
        responseType: streaming ? ResponseType.stream : ResponseType.json,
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

    final collected = <GeneratedImageData>[];
    final sources = <ImageSearchSource>[];
    String? blockReason;
    String? finishReason;

    void collectPayload(Map<String, dynamic> payload, bool emitThoughtPartials) {
      final feedback = payload['promptFeedback'] ?? payload['prompt_feedback'];
      if (feedback is Map) {
        final br = feedback['blockReason'] ?? feedback['block_reason'];
        if (br is String && br.isNotEmpty) blockReason ??= br;
      }

      final candidates = payload['candidates'];
      if (candidates is! List) return;
      for (final rawCand in candidates) {
        if (rawCand is! Map) continue;
        final fr = rawCand['finishReason'] ?? rawCand['finish_reason'];
        if (fr is String && fr.isNotEmpty && fr != 'FINISH_REASON_UNSPECIFIED') {
          finishReason = fr;
        }

        final gm = rawCand['groundingMetadata'] ?? rawCand['grounding_metadata'];
        if (gm is Map && gm['groundingChunks'] is List) {
          for (final chunk in gm['groundingChunks'] as List) {
            if (chunk is! Map) continue;
            final web = chunk['web'];
            if (web is Map && web['uri'] is String) {
              final uri = web['uri'] as String;
              if (!sources.any((s) => s.uri == uri)) {
                sources.add(
                  ImageSearchSource(
                    uri: uri,
                    title: (web['title'] as String?) ?? uri,
                    domain: Uri.tryParse(uri)?.host,
                  ),
                );
              }
            }
          }
        }

        final content = rawCand['content'];
        final rawParts = content is Map ? content['parts'] : null;
        if (rawParts is! List) continue;
        for (final rawPart in rawParts) {
          if (rawPart is! Map) continue;
          final inline = rawPart['inlineData'] ?? rawPart['inline_data'];
          if (inline is! Map) continue;
          final mime = (inline['mimeType'] ?? inline['mime_type']) as String? ?? '';
          final b64 = inline['data'] as String? ?? '';
          if (b64.isEmpty || !mime.toLowerCase().startsWith('image/')) continue;

          final bytes = base64Decode(b64);
          if (rawPart['thought'] == true) {
            if (emitThoughtPartials) {
              req.onPartialImage?.call(bytes, mime);
            }
            continue;
          }
          collected.add(
            GeneratedImageData(
              bytes: bytes,
              mimeType: mime,
              actualParams: {
                if (params.aspectRatio != null) 'aspect_ratio': params.aspectRatio,
                if (params.resolution != null) 'resolution': params.resolution,
              },
            ),
          );
        }
      }
    }

    if (streaming && resp.data is ResponseBody) {
      final rb = resp.data as ResponseBody;
      final ct = resp.headers.value('content-type') ?? '';
      if (ct.contains('text/event-stream')) {
        await for (final event in parseJsonSseStream(rb.stream)) {
          if (event['error'] != null) {
            throw ProviderApiException(
              ProviderHttpHelper.extractErrorMessage(event, null),
              rawPayload: jsonEncode(event),
            );
          }
          collectPayload(event, true);
        }
      } else {
        final text = await utf8.decoder.bind(rb.stream).join();
        final decoded = jsonDecode(text);
        if (decoded is Map<String, dynamic>) collectPayload(decoded, false);
        if (decoded is List) {
          for (final item in decoded.whereType<Map>()) {
            collectPayload(Map<String, dynamic>.from(item), false);
          }
        }
      }
    } else if (resp.data is Map) {
      collectPayload(Map<String, dynamic>.from(resp.data as Map), false);
    }

    if (collected.isEmpty) {
      final reason = blockReason ?? finishReason;
      throw ProviderApiException(
        reason != null ? 'Gemini 未返回图片（原因：$reason）' : 'Gemini 接口未返回图片数据',
        rawPayload: ProviderHttpHelper.safeCompactPayload(resp.data),
      );
    }

    return GenerateImageResult(
      images: collected,
      actualParams: collected.first.actualParams,
      searchSources: sources,
      rawResponsePayload: ProviderHttpHelper.safeCompactPayload(resp.data),
    );
  }

  static Future<List<String>> fetchModels(ApiProfile profile) async {
    final dio = ProviderHttpHelper.createDio(30);
    final url = ProviderHttpHelper.buildUrl(
      profile.baseUrl,
      'models?pageSize=1000',
      defaultVersion: 'v1beta',
    );
    final resp = await dio.get(
      url,
      options: Options(
        headers: {
          if (profile.apiKey.trim().isNotEmpty)
            'x-goog-api-key': profile.apiKey.trim(),
        },
      ),
    );
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw ProviderApiException(
        ProviderHttpHelper.extractErrorMessage(resp.data, resp.statusCode),
        statusCode: resp.statusCode,
      );
    }
    final models = ProviderHttpHelper.getByPath(resp.data, 'models');
    if (models is! List) return const [];
    return models
        .whereType<Map>()
        .map((e) => (e['name'] ?? '').toString().replaceFirst(RegExp(r'^models/'), '').trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }
}
