import 'dart:async';
import 'dart:convert';
import 'dart:io';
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
      return NetworkRetryHelper.runWithRetry(
        (_) async {
          final resp = await dio.get<List<int>>(
            trimmed,
            cancelToken: cancelToken,
            options: Options(responseType: ResponseType.bytes),
          );
          final status = resp.statusCode ?? 0;
          if (status < 200 || status >= 300 || resp.data == null) {
            throw ProviderApiException(
              '下载生成结果图片失败 (HTTP $status)',
              statusCode: status,
            );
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
        },
        cancelToken: cancelToken,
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
    return NetworkRetryHelper.runWithRetry(
      (_) async {
        final resp = await dio.get<List<int>>(
          trimmed,
          cancelToken: cancelToken,
          options: Options(responseType: ResponseType.bytes),
        );
        final status = resp.statusCode ?? 0;
        if (status < 200 || status >= 300 || resp.data == null || resp.data!.isEmpty) {
          throw ProviderApiException(
            '下载图片失败 (HTTP $status)',
            statusCode: status,
          );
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
      },
      cancelToken: cancelToken,
    );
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

/// 统一的网络错误自动重试策略：
/// - 仅对瞬时网络异常（连接断开、超时、DNS/TLS 抖动、网关 502/503/504/408/429 等）自动重试；
/// - 绝不对鉴权失败、余额不足、内容审核、参数错误 (400/401/402/403/404/422) 或用户主动取消进行重试；
/// - 退避等待期间响应 CancelToken，点击停止可立刻中断。
class NetworkRetryHelper {
  static const int defaultMaxRetries = 3;

  static const Set<int> _retryableHttpStatuses = {
    408, // Request Timeout
    429, // Too Many Requests (transient rate limit / relay congestion)
    500, // Internal Server Error (often transient on image relays)
    502, // Bad Gateway
    503, // Service Unavailable
    504, // Gateway Timeout
    520, // Cloudflare Unknown Error
    521, // Cloudflare Web Server Down
    522, // Cloudflare Connection Timed Out
    523, // Cloudflare Origin Unreachable
    524, // Cloudflare Timeout Occurred
  };

  static bool isRetryableError(Object error) {
    if (error is DioException) {
      if (CancelToken.isCancel(error)) return false;
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.connectionError:
          return true;
        case DioExceptionType.badResponse:
          final code = error.response?.statusCode;
          return code != null && _retryableHttpStatuses.contains(code);
        case DioExceptionType.unknown:
          final inner = error.error;
          if (inner is SocketException ||
              inner is HttpException ||
              inner is HandshakeException ||
              inner is TlsException ||
              inner is TimeoutException) {
            return true;
          }
          return _looksLikeNetworkErrorMessage(error.message ?? error.toString());
        case DioExceptionType.badCertificate:
        case DioExceptionType.cancel:
          return false;
        default:
          return _looksLikeNetworkErrorMessage(error.message ?? error.toString());
      }
    }

    if (error is SocketException ||
        error is HttpException ||
        error is HandshakeException ||
        error is TlsException ||
        error is TimeoutException) {
      return true;
    }

    if (error is ProviderApiException) {
      if (error.statusCode != null) {
        return _retryableHttpStatuses.contains(error.statusCode);
      }
      return _looksLikeNetworkErrorMessage(error.message);
    }

    return _looksLikeNetworkErrorMessage(error.toString());
  }

  static bool _looksLikeNetworkErrorMessage(String raw) {
    final s = raw.toLowerCase();
    return s.contains('socketexception') ||
        s.contains('connection closed') ||
        s.contains('connection reset') ||
        s.contains('connection refused') ||
        s.contains('connection abort') ||
        s.contains('connection terminated') ||
        s.contains('broken pipe') ||
        s.contains('failed host lookup') ||
        s.contains('network is unreachable') ||
        s.contains('handshakeexception') ||
        s.contains('timed out') ||
        s.contains('timeout') ||
        s.contains('clientexception') ||
        s.contains('eof') ||
        s.contains('bad gateway') ||
        s.contains('service unavailable') ||
        s.contains('gateway timeout') ||
        s.contains('网络') ||
        s.contains('超时') ||
        s.contains('连接断开');
  }

  /// 执行并在遇到可恢复网络错误时自动重试（最多重试 `maxRetries` 次，即总共最多尝试 `1 + maxRetries` 次）。
  static Future<T> runWithRetry<T>(
    Future<T> Function(int attempt) action, {
    int maxRetries = defaultMaxRetries,
    CancelToken? cancelToken,
    Duration baseDelay = const Duration(milliseconds: 1500),
    void Function(int retryIndex, int maxRetries, Object error)? onRetry,
  }) async {
    final limit = maxRetries.clamp(0, 5);
    var attempt = 0;
    while (true) {
      if (cancelToken?.isCancelled == true) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: ''),
          reason: '用户取消',
        );
      }
      try {
        return await action(attempt);
      } catch (e) {
        if (cancelToken?.isCancelled == true ||
            attempt >= limit ||
            !isRetryableError(e)) {
          rethrow;
        }
        attempt++;
        onRetry?.call(attempt, limit, e);
        final waitMs = (baseDelay.inMilliseconds * attempt).clamp(0, 10000);
        if (waitMs > 0) {
          await _delayCancellable(Duration(milliseconds: waitMs), cancelToken);
        }
      }
    }
  }

  static Future<void> _delayCancellable(
    Duration duration,
    CancelToken? cancelToken,
  ) async {
    if (cancelToken == null) {
      await Future<void>.delayed(duration);
      return;
    }
    if (cancelToken.isCancelled) return;
    final completer = Completer<void>();
    final timer = Timer(duration, () {
      if (!completer.isCompleted) completer.complete();
    });
    cancelToken.whenCancel.then((_) {
      timer.cancel();
      if (!completer.isCompleted) completer.complete();
    });
    await completer.future;
  }
}
