import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';

import '../domain/image_utils.dart';
import '../models/api_profile.dart';
import '../models/task_models.dart';

class ProviderApiException implements Exception {
  final String message;
  final int? statusCode;
  final String? rawPayload;

  ProviderApiException(this.message, {this.statusCode, this.rawPayload});

  @override
  String toString() => message;
}

class GeneratedImageData {
  final Uint8List bytes;
  final String mimeType;
  final String? revisedPrompt;
  final Map<String, dynamic>? actualParams;

  const GeneratedImageData({
    required this.bytes,
    required this.mimeType,
    this.revisedPrompt,
    this.actualParams,
  });
}

class GenerateImageResult {
  final List<GeneratedImageData> images;
  final Map<String, dynamic>? actualParams;
  final List<ImageSearchSource> searchSources;
  final List<String> rawImageUrls;
  final List<RemoteImageOutput> remoteOutputs;
  final String? rawResponsePayload;

  const GenerateImageResult({
    required this.images,
    this.actualParams,
    this.searchSources = const [],
    this.rawImageUrls = const [],
    this.remoteOutputs = const [],
    this.rawResponsePayload,
  });
}

class GenerateImageRequest {
  final ApiProfile profile;
  final String model;
  final String prompt;
  final TaskParams params;
  final List<({Uint8List bytes, String mimeType})> inputImages;
  /// 与 inputImages 对齐的图床公网直链列表（启用图床时由任务执行器自动上传填充）
  final List<String?> inputImageUrls;
  final Uint8List? maskPngBytes;
  final String? maskImageUrl;
  final Uint8List? markupPngBytes;
  final bool preferHostedUrls;
  final bool allowPromptRewrite;
  final bool imagePromptHints;
  final CancelToken cancelToken;
  final void Function(Uint8List bytes, String mimeType)? onPartialImage;
  final void Function(AsyncJobInfo job)? onAsyncJobEnqueued;

  const GenerateImageRequest({
    required this.profile,
    required this.model,
    required this.prompt,
    required this.params,
    this.inputImages = const [],
    this.inputImageUrls = const [],
    this.maskPngBytes,
    this.maskImageUrl,
    this.markupPngBytes,
    this.preferHostedUrls = true,
    this.allowPromptRewrite = true,
    this.imagePromptHints = true,
    required this.cancelToken,
    this.onPartialImage,
    this.onAsyncJobEnqueued,
  });

  /// 根据索引优先返回已上传的图床 HTTP 直链，否则回退为 Data URL
  String resolvedInputImageUri(int index) {
    if (preferHostedUrls && index < inputImageUrls.length) {
      final hosted = inputImageUrls[index];
      if (hosted != null && hosted.isNotEmpty) return hosted;
    }
    final img = inputImages[index];
    return ImageUtils.bytesToDataUrl(img.bytes, mimeType: img.mimeType);
  }

  String? get resolvedMaskUri {
    if (preferHostedUrls && maskImageUrl != null && maskImageUrl!.isNotEmpty) {
      return maskImageUrl;
    }
    if (maskPngBytes == null) return null;
    return ImageUtils.bytesToDataUrl(maskPngBytes!, mimeType: 'image/png');
  }
}

class ProviderHttpHelper {
  static Dio createDio(int timeoutSeconds) {
    final timeout = Duration(seconds: timeoutSeconds.clamp(30, 3600));
    return Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 30),
        sendTimeout: timeout,
        receiveTimeout: timeout,
        validateStatus: (_) => true,
      ),
    );
  }

  /// 拼接服务商 API 地址，自动处理尾部斜杠与版本前缀
  static String buildUrl(String baseUrl, String path, {String defaultVersion = 'v1'}) {
    var base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final cleanPath = path.trim().replaceFirst(RegExp(r'^/+'), '');
    if (base.isEmpty) {
      throw ProviderApiException('请先在设置中填写 API Base URL');
    }
    if (!base.startsWith('http://') && !base.startsWith('https://')) {
      base = 'https://$base';
    }
    if (cleanPath.isEmpty) return base;
    if (RegExp(r'/v\d+(?:beta|alpha)?$', caseSensitive: false).hasMatch(base)) {
      return '$base/$cleanPath';
    }
    if (cleanPath.startsWith('v1/') ||
        cleanPath.startsWith('v1beta/') ||
        cleanPath.startsWith('v3/')) {
      return '$base/$cleanPath';
    }
    if (defaultVersion.isNotEmpty && !base.contains('/api/v')) {
      return '$base/$defaultVersion/$cleanPath';
    }
    return '$base/$cleanPath';
  }

  static String extractErrorMessage(dynamic data, int? statusCode) {
    if (data is Map) {
      final err = data['error'];
      if (err is Map && err['message'] is String && (err['message'] as String).isNotEmpty) {
        var msg = err['message'] as String;
        final details = err['moderation_details'];
        if (details is Map) {
          final parts = <String>[];
          final stage = details['moderation_stage'];
          if (stage == 'input') parts.add('拦截阶段：输入审核');
          if (stage == 'output') parts.add('拦截阶段：输出审核');
          final cats = (details['moderation_categories'] as List?)
              ?.whereType<String>()
              .where((c) => c.trim().isNotEmpty)
              .toList();
          if (cats != null && cats.isNotEmpty) {
            parts.add('涉及类别：${cats.join('、')}');
          }
          if (parts.isNotEmpty) {
            msg = '$msg\n${parts.join(' · ')}';
          }
        }
        return msg;
      }
      if (err is String && err.isNotEmpty) return err;
      if (data['message'] is String && (data['message'] as String).isNotEmpty) {
        return data['message'] as String;
      }
      if (data['detail'] is String && (data['detail'] as String).isNotEmpty) {
        return data['detail'] as String;
      }
      if (data['detail'] is List && (data['detail'] as List).isNotEmpty) {
        return (data['detail'] as List).map((e) => '$e').join('; ');
      }
    }
    if (data is String && data.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(data);
        return extractErrorMessage(decoded, statusCode);
      } catch (_) {
        final text = data.trim();
        return text.length > 300 ? '${text.substring(0, 300)}...' : text;
      }
    }
    return '请求失败 (HTTP ${statusCode ?? '未知'})';
  }

  static Future<GeneratedImageData> resolveImageValue({
    required Dio dio,
    required String value,
    required String fallbackMime,
    required CancelToken cancelToken,
    String? revisedPrompt,
    Map<String, dynamic>? actualParams,
  }) async {
    final trimmed = value.trim();
    if (trimmed.startsWith('data:')) {
      final parsed = ImageUtils.parseDataUrl(trimmed);
      if (parsed == null) {
        throw ProviderApiException('返回了无效的 Data URL 图片数据');
      }
      return GeneratedImageData(
        bytes: parsed.bytes,
        mimeType: parsed.mimeType,
        revisedPrompt: revisedPrompt,
        actualParams: actualParams,
      );
    }

    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      final resp = await dio.get<List<int>>(
        trimmed,
        cancelToken: cancelToken,
        options: Options(responseType: ResponseType.bytes),
      );
      if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300 || resp.data == null) {
        throw ProviderApiException('下载生成结果图片失败 (HTTP ${resp.statusCode})');
      }
      final bytes = Uint8List.fromList(resp.data!);
      final headerMime = resp.headers.value('content-type')?.split(';').first.trim();
      final mime = (headerMime != null && headerMime.startsWith('image/'))
          ? headerMime
          : ImageUtils.detectMimeFromBytes(bytes, fallback: fallbackMime);
      return GeneratedImageData(
        bytes: bytes,
        mimeType: mime,
        revisedPrompt: revisedPrompt,
        actualParams: actualParams,
      );
    }

    // 纯 Base64 字符串
    final bytes = base64Decode(trimmed.replaceAll(RegExp(r'\s+'), ''));
    final mime = ImageUtils.detectMimeFromBytes(bytes, fallback: fallbackMime);
    return GeneratedImageData(
      bytes: bytes,
      mimeType: mime,
      revisedPrompt: revisedPrompt,
      actualParams: actualParams,
    );
  }

  /// 安全编码原始响应体（避免把超大 Base64 整段存入 SQLite）
  static String? safeCompactPayload(dynamic payload, {int maxChars = 16000}) {
    if (payload == null) return null;
    try {
      dynamic scrub(dynamic v) {
        if (v is String && v.length > 512 && !v.startsWith('http')) {
          return '${v.substring(0, 120)}... [truncated ${v.length} chars]';
        }
        if (v is List) return v.map(scrub).toList();
        if (v is Map) {
          return v.map((k, val) => MapEntry('$k', scrub(val)));
        }
        return v;
      }

      final text = const JsonEncoder.withIndent('  ').convert(scrub(payload));
      return text.length > maxChars ? '${text.substring(0, maxChars)}\n... [truncated]' : text;
    } catch (_) {
      final s = '$payload';
      return s.length > maxChars ? '${s.substring(0, maxChars)}...' : s;
    }
  }

  /// 从 HTTP(S) 链接下载单张图片字节（用于 URL 添加参考图与远端结果重试下载）
  static Future<({Uint8List bytes, String mimeType})> downloadImageFromUrl(
    String url, {
    int timeoutSeconds = 60,
    CancelToken? cancelToken,
  }) async {
    final trimmed = url.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw ProviderApiException('请输入有效的 HTTP/HTTPS 图片链接');
    }
    final dio = createDio(timeoutSeconds);
    final resp = await dio.get<List<int>>(
      trimmed,
      cancelToken: cancelToken,
      options: Options(responseType: ResponseType.bytes),
    );
    final status = resp.statusCode ?? 0;
    if (status < 200 || status >= 300 || resp.data == null || resp.data!.isEmpty) {
      throw ProviderApiException('下载图片失败 (HTTP $status)');
    }
    final bytes = Uint8List.fromList(resp.data!);
    final headerMime = resp.headers.value('content-type')?.split(';').first.trim().toLowerCase();
    final detected = ImageUtils.detectMimeFromBytes(bytes, fallback: '');
    final mime = (headerMime != null && headerMime.startsWith('image/'))
        ? headerMime
        : (detected.isNotEmpty ? detected : 'image/png');
    if (headerMime != null && headerMime.startsWith('text/html') && detected.isEmpty) {
      throw ProviderApiException('该链接返回的是网页而非图片文件');
    }
    return (bytes: bytes, mimeType: mime);
  }

  /// 点路径读取，支持数组索引（如 `data.0.task_id`）
  static dynamic getByPath(dynamic source, String? path) {
    if (path == null || path.trim().isEmpty) return source;
    dynamic current = source;
    for (final part in path.split('.').where((e) => e.isNotEmpty)) {
      if (current == null) return null;
      if (current is String && (current.trim().startsWith('{') || current.trim().startsWith('['))) {
        try {
          current = jsonDecode(current);
        } catch (_) {
          return null;
        }
      }
      if (current is List) {
        final idx = int.tryParse(part);
        if (idx == null || idx < 0 || idx >= current.length) return null;
        current = current[idx];
      } else if (current is Map) {
        current = current[part];
      } else {
        return null;
      }
    }
    return current;
  }

  /// 支持通配符 `*` 的路径读取（如 `result.data.*.url`）
  static List<dynamic> getAllByPath(dynamic source, String? path) {
    if (path == null || path.trim().isEmpty) return [source];
    var current = <dynamic>[source];
    for (final key in path.split('.').where((e) => e.isNotEmpty)) {
      final next = <dynamic>[];
      for (var item in current) {
        if (item == null) continue;
        if (item is String && (item.trim().startsWith('{') || item.trim().startsWith('['))) {
          try {
            item = jsonDecode(item);
          } catch (_) {
            continue;
          }
        }
        if (key == '*') {
          if (item is List) {
            next.addAll(item);
          } else if (item is Map) {
            next.addAll(item.values);
          }
          continue;
        }
        if (item is List) {
          final idx = int.tryParse(key);
          if (idx != null && idx >= 0 && idx < item.length) {
            next.add(item[idx]);
          }
        } else if (item is Map) {
          next.add(item[key]);
        }
      }
      current = next;
    }
    final flattened = <dynamic>[];
    for (final item in current) {
      if (item is List) {
        flattened.addAll(item.where((e) => e != null));
      } else if (item != null) {
        flattened.add(item);
      }
    }
    return flattened;
  }
}
