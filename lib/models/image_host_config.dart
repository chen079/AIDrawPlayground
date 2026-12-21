import 'cloud_sync_config.dart';

/// 支持的主流图床类型
class ImageHostTypes {
  static const String cloudflareR2 = 'cloudflare-r2';
  static const String lskyPro = 'lsky-pro';
  static const String chevereto = 'chevereto';
  static const String smms = 'smms';
  static const String imgbb = 'imgbb';
  static const String easyImages = 'easy-images';
  static const String cfImgBed = 'cf-imgbed';
  static const String custom = 'custom';

  static const List<String> all = [
    cloudflareR2,
    lskyPro,
    chevereto,
    smms,
    imgbb,
    easyImages,
    cfImgBed,
    custom,
  ];

  /// 返回可选图床类型：仅当同步页已配置 R2（或当前已选中 R2）时展示「Cloudflare R2」选项
  static List<String> availableTypes({
    required bool r2Configured,
    String? currentType,
  }) {
    final showR2 = r2Configured || currentType == cloudflareR2;
    return [
      if (showR2) cloudflareR2,
      lskyPro,
      chevereto,
      smms,
      imgbb,
      easyImages,
      cfImgBed,
      custom,
    ];
  }

  static String displayName(String type) {
    switch (type) {
      case cloudflareR2:
        return 'Cloudflare R2（复用同步配置）';
      case lskyPro:
        return 'Lsky Pro（兰空图床）';
      case chevereto:
        return 'Chevereto';
      case smms:
        return 'SM.MS';
      case imgbb:
        return 'ImgBB';
      case easyImages:
        return 'EasyImages（简单图床）';
      case cfImgBed:
        return 'Cloudflare ImgBed / Telegraph';
      case custom:
        return '自定义图床 (Multipart)';
      default:
        return type;
    }
  }

  static String defaultBaseUrl(String type) {
    switch (type) {
      case smms:
        return 'https://sm.ms/api/v2/upload';
      case imgbb:
        return 'https://api.imgbb.com/1/upload';
      case lskyPro:
        return 'https://your-lsky-domain.com';
      case chevereto:
        return 'https://your-chevereto-domain.com';
      case easyImages:
        return 'https://your-easyimages-domain.com';
      case cfImgBed:
        return 'https://your-imgbed.pages.dev';
      case custom:
      default:
        return '';
    }
  }

  static String defaultFieldName(String type) {
    switch (type) {
      case chevereto:
        return 'source';
      case smms:
        return 'smfile';
      case imgbb:
      case easyImages:
        return 'image';
      case lskyPro:
      case cfImgBed:
      case custom:
      default:
        return 'file';
    }
  }

  static String defaultResponseUrlPath(String type) {
    switch (type) {
      case lskyPro:
        return 'data.links.url';
      case chevereto:
        return 'image.url';
      case smms:
      case imgbb:
        return 'data.url';
      case easyImages:
        return 'url';
      case cfImgBed:
        return '0.src';
      case custom:
      default:
        return 'data.url';
    }
  }
}

class ImageHostConfig {
  final bool enabled;
  final String type;
  final String baseUrl;
  final String token;
  /// Cloudflare R2 独立公开图床 Bucket 名称（与私有同步 Bucket 隔离，防止暴露 manifest.json 与 API 密钥）
  final String r2Bucket;
  /// Cloudflare R2 图床目录前缀（可选，独立桶默认可留空）
  final String r2Prefix;
  /// Lsky Pro 可选储存策略 ID
  final String strategyId;
  /// 自定义图床文件字段名（如 file / image / source）
  final String customFileField;
  /// 自定义图床鉴权请求头名（如 Authorization / X-API-Key）
  final String customAuthHeader;
  /// 自定义图床鉴权前缀（如 `Bearer `，可留空）
  final String customAuthPrefix;
  /// 自定义图床响应 JSON 直链路径（如 `data.links.url`）
  final String customResponseUrlPath;
  /// 开启后，对支持 URL 的服务商（APIMart / Grok / Seedream / fal / Responses）优先发送图床直链，替代大体积 Base64
  final bool preferUrlOverBase64;

  const ImageHostConfig({
    this.enabled = false,
    this.type = ImageHostTypes.lskyPro,
    this.baseUrl = '',
    this.token = '',
    this.r2Bucket = '',
    this.r2Prefix = '',
    this.strategyId = '',
    this.customFileField = 'file',
    this.customAuthHeader = 'Authorization',
    this.customAuthPrefix = 'Bearer ',
    this.customResponseUrlPath = 'data.url',
    this.preferUrlOverBase64 = true,
  });

  /// 是否已为 Cloudflare R2 图床配置独立公开 Bucket（与云同步私有 Bucket 隔离）
  bool hasDedicatedR2Bucket(CloudSyncConfig? cloudSync) {
    final b = r2Bucket.trim();
    if (b.isEmpty) return false;
    if (cloudSync == null) return true;
    return b != cloudSync.s3Bucket.trim();
  }

  bool get isConfigured {
    if (!enabled) return false;
    if (type == ImageHostTypes.cloudflareR2) {
      return true;
    }
    if (type == ImageHostTypes.smms || type == ImageHostTypes.imgbb) {
      return token.trim().isNotEmpty;
    }
    return baseUrl.trim().isNotEmpty;
  }

  /// 结合多端同步配置校验图床是否可用（Cloudflare R2 自动复用同步中的 S3/R2 凭据，支持独立公开图床 Bucket）
  bool isConfiguredFor(CloudSyncConfig cloudSync) {
    if (!enabled) return false;
    if (type == ImageHostTypes.cloudflareR2) {
      final hasAuth = cloudSync.protocol == CloudSyncProtocol.s3 &&
          cloudSync.s3Endpoint.trim().isNotEmpty &&
          cloudSync.s3AccessKeyId.trim().isNotEmpty &&
          cloudSync.s3SecretAccessKey.trim().isNotEmpty;
      final hasBucket =
          r2Bucket.trim().isNotEmpty || cloudSync.s3Bucket.trim().isNotEmpty;
      return hasAuth && hasBucket;
    }
    return isConfigured;
  }

  ImageHostConfig copyWith({
    bool? enabled,
    String? type,
    String? baseUrl,
    String? token,
    String? r2Bucket,
    String? r2Prefix,
    String? strategyId,
    String? customFileField,
    String? customAuthHeader,
    String? customAuthPrefix,
    String? customResponseUrlPath,
    bool? preferUrlOverBase64,
  }) {
    return ImageHostConfig(
      enabled: enabled ?? this.enabled,
      type: type ?? this.type,
      baseUrl: baseUrl ?? this.baseUrl,
      token: token ?? this.token,
      r2Bucket: r2Bucket ?? this.r2Bucket,
      r2Prefix: r2Prefix ?? this.r2Prefix,
      strategyId: strategyId ?? this.strategyId,
      customFileField: customFileField ?? this.customFileField,
      customAuthHeader: customAuthHeader ?? this.customAuthHeader,
      customAuthPrefix: customAuthPrefix ?? this.customAuthPrefix,
      customResponseUrlPath:
          customResponseUrlPath ?? this.customResponseUrlPath,
      preferUrlOverBase64: preferUrlOverBase64 ?? this.preferUrlOverBase64,
    );
  }

  factory ImageHostConfig.fromJson(Map<String, dynamic> json) {
    return ImageHostConfig(
      enabled: json['enabled'] as bool? ?? false,
      type: json['type'] as String? ?? ImageHostTypes.lskyPro,
      baseUrl: json['baseUrl'] as String? ?? '',
      token: json['token'] as String? ?? '',
      r2Bucket: json['r2Bucket'] as String? ?? '',
      r2Prefix: json['r2Prefix'] as String? ?? '',
      strategyId: json['strategyId'] as String? ?? '',
      customFileField: json['customFileField'] as String? ?? 'file',
      customAuthHeader: json['customAuthHeader'] as String? ?? 'Authorization',
      customAuthPrefix: json['customAuthPrefix'] as String? ?? 'Bearer ',
      customResponseUrlPath: json['customResponseUrlPath'] as String? ?? 'data.url',
      preferUrlOverBase64: json['preferUrlOverBase64'] as bool? ?? true,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'type': type,
        'baseUrl': baseUrl,
        'token': token,
        if (r2Bucket.trim().isNotEmpty) 'r2Bucket': r2Bucket.trim(),
        if (r2Prefix.trim().isNotEmpty) 'r2Prefix': r2Prefix.trim(),
        'strategyId': strategyId,
        'customFileField': customFileField,
        'customAuthHeader': customAuthHeader,
        'customAuthPrefix': customAuthPrefix,
        'customResponseUrlPath': customResponseUrlPath,
        'preferUrlOverBase64': preferUrlOverBase64,
      };
}
