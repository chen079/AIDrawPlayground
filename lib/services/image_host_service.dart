import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';

import '../domain/image_utils.dart';
import '../models/image_host_config.dart';
import '../providers_api/provider_types.dart';

/// 图床上传服务：将本地参考图或成品图上传至 Lsky Pro / Chevereto / SM.MS / ImgBB / EasyImages / CF-ImgBed / 自定义图床获取公网直链
class ImageHostService {
  /// 内存缓存：`<configFingerprint>:<sha256>` -> `https://...`，避免同一参考图重复上传
  final Map<String, String> _urlCache = {};

  String _cacheKey(ImageHostConfig config, Uint8List bytes) {
    final hash = ImageUtils.sha256Hex(bytes);
    return '${config.type}|${config.baseUrl.trim()}|${config.strategyId.trim()}|$hash';
  }

  /// 计算实际上传端点（支持用户仅填域名，也支持直接填完整上传路径）
  static String resolveUploadEndpoint(ImageHostConfig config) {
    var base = config.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) {
      base = ImageHostTypes.defaultBaseUrl(config.type);
    }
    if (base.isEmpty) {
      throw ProviderApiException('请先填写图床 API 地址');
    }
    if (!base.startsWith('http://') && !base.startsWith('https://')) {
      base = 'https://$base';
    }

    switch (config.type) {
      case ImageHostTypes.lskyPro:
        if (base.endsWith('/upload')) return base;
        if (base.endsWith('/api/v1')) return '$base/upload';
        return '$base/api/v1/upload';

      case ImageHostTypes.chevereto:
        if (base.endsWith('/upload')) return base;
        if (base.endsWith('/api/1')) return '$base/upload';
        return '$base/api/1/upload';

      case ImageHostTypes.smms:
        return base.endsWith('/upload') ? base : 'https://sm.ms/api/v2/upload';

      case ImageHostTypes.imgbb:
        return base.endsWith('/upload') ? base : 'https://api.imgbb.com/1/upload';

      case ImageHostTypes.easyImages:
        if (base.endsWith('.php')) return base;
        return '$base/api/index.php';

      case ImageHostTypes.cfImgBed:
        final endpoint = base.endsWith('/upload') ? base : '$base/upload';
        final token = config.token.trim();
        if (token.isEmpty || endpoint.contains('authCode=')) return endpoint;
        final sep = endpoint.contains('?') ? '&' : '?';
        return '$endpoint${sep}authCode=${Uri.encodeQueryComponent(token)}';

      case ImageHostTypes.custom:
      default:
        return base;
    }
  }

  /// 从各图床响应中解析图片直链
  static String? extractDirectUrl(
    ImageHostConfig config,
    dynamic payload,
    String endpointUrl,
  ) {
    dynamic data = payload;
    if (data is String) {
      try {
        data = jsonDecode(data);
      } catch (_) {
        final trimmed = data.trim();
        if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
          return trimmed;
        }
        return null;
      }
    }

    final candidatePaths = <String>[
      if (config.type == ImageHostTypes.custom &&
          config.customResponseUrlPath.trim().isNotEmpty)
        config.customResponseUrlPath.trim(),
      ImageHostTypes.defaultResponseUrlPath(config.type),
      // 常见图床兼容兜底路径
      'data.links.url',
      'data.url',
      'image.url',
      'images', // SM.MS 重复上传返回
      'url',
      '0.src',
      'data.src',
    ];

    for (final path in candidatePaths) {
      final value = ProviderHttpHelper.getByPath(data, path);
      if (value is String && value.trim().isNotEmpty) {
        final raw = value.trim();
        if (raw.startsWith('http://') || raw.startsWith('https://')) {
          return raw;
        }
        if (raw.startsWith('/')) {
          final uri = Uri.tryParse(endpointUrl);
          if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
            return '${uri.origin}$raw';
          }
        }
      }
    }
    return null;
  }

  /// 上传图片字节并返回直链 URL（自动按 SHA-256 缓存去重）
  Future<String> uploadImage({
    required ImageHostConfig config,
    required Uint8List bytes,
    String? mimeType,
    CancelToken? cancelToken,
    bool bypassCache = false,
  }) async {
    final key = _cacheKey(config, bytes);
    if (!bypassCache && _urlCache.containsKey(key)) {
      return _urlCache[key]!;
    }

    final endpoint = resolveUploadEndpoint(config);
    final mime = mimeType ?? ImageUtils.detectMimeFromBytes(bytes);
    final ext = ImageUtils.extensionFromMime(mime);
    final filename = 'aidraw_${DateTime.now().millisecondsSinceEpoch}.$ext';
    final token = config.token.trim();

    final dio = ProviderHttpHelper.createDio(60);
    final headers = <String, dynamic>{
      'Accept': 'application/json',
    };

    dynamic body;
    switch (config.type) {
      case ImageHostTypes.lskyPro:
        if (token.isNotEmpty) {
          headers['Authorization'] =
              token.startsWith('Bearer ') ? token : 'Bearer $token';
        }
        body = FormData.fromMap({
          'file': MultipartFile.fromBytes(
            bytes,
            filename: filename,
            contentType: DioMediaType.parse(mime),
          ),
          if (config.strategyId.trim().isNotEmpty)
            'strategy_id': config.strategyId.trim(),
        });
        break;

      case ImageHostTypes.chevereto:
        if (token.isNotEmpty) headers['X-API-Key'] = token;
        body = FormData.fromMap({
          'source': MultipartFile.fromBytes(
            bytes,
            filename: filename,
            contentType: DioMediaType.parse(mime),
          ),
          if (token.isNotEmpty) 'key': token,
          'format': 'json',
        });
        break;

      case ImageHostTypes.smms:
        if (token.isNotEmpty) headers['Authorization'] = token;
        body = FormData.fromMap({
          'smfile': MultipartFile.fromBytes(
            bytes,
            filename: filename,
            contentType: DioMediaType.parse(mime),
          ),
        });
        break;

      case ImageHostTypes.imgbb:
        body = FormData.fromMap({
          'key': token,
          'image': base64Encode(bytes),
        });
        break;

      case ImageHostTypes.easyImages:
        body = FormData.fromMap({
          'image': MultipartFile.fromBytes(
            bytes,
            filename: filename,
            contentType: DioMediaType.parse(mime),
          ),
          if (token.isNotEmpty) 'token': token,
        });
        break;

      case ImageHostTypes.cfImgBed:
        body = FormData.fromMap({
          'file': MultipartFile.fromBytes(
            bytes,
            filename: filename,
            contentType: DioMediaType.parse(mime),
          ),
        });
        break;

      case ImageHostTypes.custom:
      default:
        final field = config.customFileField.trim().isNotEmpty
            ? config.customFileField.trim()
            : 'file';
        if (token.isNotEmpty && config.customAuthHeader.trim().isNotEmpty) {
          headers[config.customAuthHeader.trim()] =
              '${config.customAuthPrefix}$token';
        }
        body = FormData.fromMap({
          field: MultipartFile.fromBytes(
            bytes,
            filename: filename,
            contentType: DioMediaType.parse(mime),
          ),
        });
        break;
    }

    final resp = await dio.post(
      endpoint,
      data: body,
      cancelToken: cancelToken,
      options: Options(headers: headers),
    );

    final status = resp.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      throw ProviderApiException(
        '图床上传失败 (HTTP $status)：${ProviderHttpHelper.extractErrorMessage(resp.data, status)}',
        statusCode: status,
        rawPayload: resp.data is String ? resp.data as String : jsonEncode(resp.data),
      );
    }

    final url = extractDirectUrl(config, resp.data, endpoint);
    if (url == null || url.isEmpty) {
      final msg = ProviderHttpHelper.extractErrorMessage(resp.data, status);
      throw ProviderApiException(
        '图床未返回可识别的图片直链（$msg）',
        rawPayload: resp.data is String ? resp.data as String : jsonEncode(resp.data),
      );
    }

    _urlCache[key] = url;
    return url;
  }

  /// 测试图床配置（上传一张 1x1 透明 PNG 并返回直链）
  Future<String> testConnection(ImageHostConfig config) {
    // 最小有效 1x1 PNG 字节
    final tinyPng = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
    );
    return uploadImage(
      config: config,
      bytes: tinyPng,
      mimeType: 'image/png',
      bypassCache: true,
    );
  }
}
