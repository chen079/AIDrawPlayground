enum CloudSyncProtocol {
  s3,
  webdav;

  static CloudSyncProtocol fromString(String? value) {
    return value == 'webdav' ? CloudSyncProtocol.webdav : CloudSyncProtocol.s3;
  }
}

/// 资产库图片同步策略
enum AssetSyncMode {
  /// 同步资产库内的全部图片（双端完整镜像）
  all,
  /// 仅同步已勾选为「参考资产」的核心图（大幅节省空间与流量）
  pinnedOnly;

  static AssetSyncMode fromString(String? value) {
    return value == 'pinnedOnly' ? AssetSyncMode.pinnedOnly : AssetSyncMode.all;
  }
}

/// 多设备增量同步配置（支持 S3 兼容存储、标准 WebDAV 与局域网直连记忆）
class CloudSyncConfig {
  final bool enabled;
  final CloudSyncProtocol protocol;

  // S3 兼容配置（Cloudflare R2 / AWS S3 / MinIO / 阿里云 OSS / 腾讯云 COS / B2）
  final String s3Endpoint;
  final String s3Bucket;
  final String s3Region;
  final String s3AccessKeyId;
  final String s3SecretAccessKey;
  final String s3Prefix;
  final bool s3PathStyle;
  /// R2 / S3 自定义公网访问域名（如 https://img.example.com 或 https://pub-xxx.r2.dev），供图床直链与同步直链缓存复用
  final String s3PublicUrl;

  // WebDAV 配置（Alist / Nextcloud / 坚果云 / 自建 WebDAV）
  final String webdavUrl;
  final String webdavUsername;
  final String webdavPassword;
  final String webdavPrefix;

  // 同步内容与策略
  final bool syncConfigs;
  final bool syncTasksAndImages;
  final bool syncAssetLibraries;
  final AssetSyncMode assetSyncMode;
  final bool autoSyncOnStartup;
  final int concurrency;
  final int? lastSyncAt;

  // 局域网直连上次连接记忆（方便一键重连）
  final String lastLanHost;
  final int lastLanPort;

  const CloudSyncConfig({
    this.enabled = false,
    this.protocol = CloudSyncProtocol.s3,
    this.s3Endpoint = '',
    this.s3Bucket = '',
    this.s3Region = 'auto',
    this.s3AccessKeyId = '',
    this.s3SecretAccessKey = '',
    this.s3Prefix = 'ai-draw-playground',
    this.s3PathStyle = true,
    this.s3PublicUrl = '',
    this.webdavUrl = '',
    this.webdavUsername = '',
    this.webdavPassword = '',
    this.webdavPrefix = 'ai-draw-playground',
    this.syncConfigs = false,
    this.syncTasksAndImages = true,
    this.syncAssetLibraries = true,
    this.assetSyncMode = AssetSyncMode.all,
    this.autoSyncOnStartup = false,
    this.concurrency = 4,
    this.lastSyncAt,
    this.lastLanHost = '',
    this.lastLanPort = 47921,
  });

  /// 是否已填写完整的 S3 / Cloudflare R2 连接凭据（不要求开启云同步开关即可被图床复用）
  bool get hasS3Credentials {
    return protocol == CloudSyncProtocol.s3 &&
        s3Endpoint.trim().isNotEmpty &&
        s3Bucket.trim().isNotEmpty &&
        s3AccessKeyId.trim().isNotEmpty &&
        s3SecretAccessKey.trim().isNotEmpty;
  }

  /// 是否已配置 Cloudflare R2（或兼容 S3 存储，可供图床直链复用）
  bool get isR2Available => hasS3Credentials;

  bool get isConfigured {
    if (!enabled) return false;
    if (protocol == CloudSyncProtocol.s3) {
      return hasS3Credentials;
    }
    return webdavUrl.trim().isNotEmpty;
  }

  CloudSyncConfig copyWith({
    bool? enabled,
    CloudSyncProtocol? protocol,
    String? s3Endpoint,
    String? s3Bucket,
    String? s3Region,
    String? s3AccessKeyId,
    String? s3SecretAccessKey,
    String? s3Prefix,
    bool? s3PathStyle,
    String? s3PublicUrl,
    String? webdavUrl,
    String? webdavUsername,
    String? webdavPassword,
    String? webdavPrefix,
    bool? syncConfigs,
    bool? syncTasksAndImages,
    bool? syncAssetLibraries,
    AssetSyncMode? assetSyncMode,
    bool? autoSyncOnStartup,
    int? concurrency,
    int? lastSyncAt,
    String? lastLanHost,
    int? lastLanPort,
  }) {
    return CloudSyncConfig(
      enabled: enabled ?? this.enabled,
      protocol: protocol ?? this.protocol,
      s3Endpoint: s3Endpoint ?? this.s3Endpoint,
      s3Bucket: s3Bucket ?? this.s3Bucket,
      s3Region: s3Region ?? this.s3Region,
      s3AccessKeyId: s3AccessKeyId ?? this.s3AccessKeyId,
      s3SecretAccessKey: s3SecretAccessKey ?? this.s3SecretAccessKey,
      s3Prefix: s3Prefix ?? this.s3Prefix,
      s3PathStyle: s3PathStyle ?? this.s3PathStyle,
      s3PublicUrl: s3PublicUrl ?? this.s3PublicUrl,
      webdavUrl: webdavUrl ?? this.webdavUrl,
      webdavUsername: webdavUsername ?? this.webdavUsername,
      webdavPassword: webdavPassword ?? this.webdavPassword,
      webdavPrefix: webdavPrefix ?? this.webdavPrefix,
      syncConfigs: syncConfigs ?? this.syncConfigs,
      syncTasksAndImages: syncTasksAndImages ?? this.syncTasksAndImages,
      syncAssetLibraries: syncAssetLibraries ?? this.syncAssetLibraries,
      assetSyncMode: assetSyncMode ?? this.assetSyncMode,
      autoSyncOnStartup: autoSyncOnStartup ?? this.autoSyncOnStartup,
      concurrency: (concurrency ?? this.concurrency).clamp(1, 16),
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
      lastLanHost: lastLanHost ?? this.lastLanHost,
      lastLanPort: (lastLanPort ?? this.lastLanPort).clamp(1024, 65535),
    );
  }

  factory CloudSyncConfig.fromJson(Map<String, dynamic> json) {
    return CloudSyncConfig(
      enabled: json['enabled'] as bool? ?? false,
      protocol: CloudSyncProtocol.fromString(json['protocol'] as String?),
      s3Endpoint: json['s3Endpoint'] as String? ?? '',
      s3Bucket: json['s3Bucket'] as String? ?? '',
      s3Region: json['s3Region'] as String? ?? 'auto',
      s3AccessKeyId: json['s3AccessKeyId'] as String? ?? '',
      s3SecretAccessKey: json['s3SecretAccessKey'] as String? ?? '',
      s3Prefix: json['s3Prefix'] as String? ?? 'ai-draw-playground',
      s3PathStyle: json['s3PathStyle'] as bool? ?? true,
      s3PublicUrl: json['s3PublicUrl'] as String? ?? '',
      webdavUrl: json['webdavUrl'] as String? ?? '',
      webdavUsername: json['webdavUsername'] as String? ?? '',
      webdavPassword: json['webdavPassword'] as String? ?? '',
      webdavPrefix: json['webdavPrefix'] as String? ?? 'ai-draw-playground',
      syncConfigs: json['syncConfigs'] as bool? ?? false,
      syncTasksAndImages: json['syncTasksAndImages'] as bool? ?? true,
      syncAssetLibraries: json['syncAssetLibraries'] as bool? ?? true,
      assetSyncMode: AssetSyncMode.fromString(json['assetSyncMode'] as String?),
      autoSyncOnStartup: json['autoSyncOnStartup'] as bool? ?? false,
      concurrency: (json['concurrency'] as num?)?.toInt().clamp(1, 16) ?? 4,
      lastSyncAt: (json['lastSyncAt'] as num?)?.toInt(),
      lastLanHost: json['lastLanHost'] as String? ?? '',
      lastLanPort: ((json['lastLanPort'] as num?)?.toInt() ?? 47921).clamp(1024, 65535),
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'protocol': protocol.name,
        's3Endpoint': s3Endpoint,
        's3Bucket': s3Bucket,
        's3Region': s3Region,
        's3AccessKeyId': s3AccessKeyId,
        's3SecretAccessKey': s3SecretAccessKey,
        's3Prefix': s3Prefix,
        's3PathStyle': s3PathStyle,
        if (s3PublicUrl.trim().isNotEmpty) 's3PublicUrl': s3PublicUrl.trim(),
        'webdavUrl': webdavUrl,
        'webdavUsername': webdavUsername,
        'webdavPassword': webdavPassword,
        'webdavPrefix': webdavPrefix,
        'syncConfigs': syncConfigs,
        'syncTasksAndImages': syncTasksAndImages,
        'syncAssetLibraries': syncAssetLibraries,
        'assetSyncMode': assetSyncMode.name,
        'autoSyncOnStartup': autoSyncOnStartup,
        'concurrency': concurrency,
        if (lastSyncAt != null) 'lastSyncAt': lastSyncAt,
        if (lastLanHost.isNotEmpty) 'lastLanHost': lastLanHost,
        'lastLanPort': lastLanPort,
      };
}
