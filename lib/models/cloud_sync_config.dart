enum CloudSyncProtocol {
  s3,
  webdav;

  static CloudSyncProtocol fromString(String? value) {
    return value == 'webdav' ? CloudSyncProtocol.webdav : CloudSyncProtocol.s3;
  }
}

/// 多设备增量云同步配置（支持 S3 兼容存储与标准 WebDAV）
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

  // WebDAV 配置（Alist / Nextcloud / 坚果云 / 自建 WebDAV）
  final String webdavUrl;
  final String webdavUsername;
  final String webdavPassword;
  final String webdavPrefix;

  // 同步策略
  final bool syncConfigs;
  final bool syncTasksAndImages;
  final bool autoSyncOnStartup;
  final int concurrency;
  final int? lastSyncAt;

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
    this.webdavUrl = '',
    this.webdavUsername = '',
    this.webdavPassword = '',
    this.webdavPrefix = 'ai-draw-playground',
    this.syncConfigs = false,
    this.syncTasksAndImages = true,
    this.autoSyncOnStartup = false,
    this.concurrency = 4,
    this.lastSyncAt,
  });

  bool get isConfigured {
    if (!enabled) return false;
    if (protocol == CloudSyncProtocol.s3) {
      return s3Endpoint.trim().isNotEmpty &&
          s3Bucket.trim().isNotEmpty &&
          s3AccessKeyId.trim().isNotEmpty &&
          s3SecretAccessKey.trim().isNotEmpty;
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
    String? webdavUrl,
    String? webdavUsername,
    String? webdavPassword,
    String? webdavPrefix,
    bool? syncConfigs,
    bool? syncTasksAndImages,
    bool? autoSyncOnStartup,
    int? concurrency,
    int? lastSyncAt,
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
      webdavUrl: webdavUrl ?? this.webdavUrl,
      webdavUsername: webdavUsername ?? this.webdavUsername,
      webdavPassword: webdavPassword ?? this.webdavPassword,
      webdavPrefix: webdavPrefix ?? this.webdavPrefix,
      syncConfigs: syncConfigs ?? this.syncConfigs,
      syncTasksAndImages: syncTasksAndImages ?? this.syncTasksAndImages,
      autoSyncOnStartup: autoSyncOnStartup ?? this.autoSyncOnStartup,
      concurrency: (concurrency ?? this.concurrency).clamp(1, 16),
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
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
      webdavUrl: json['webdavUrl'] as String? ?? '',
      webdavUsername: json['webdavUsername'] as String? ?? '',
      webdavPassword: json['webdavPassword'] as String? ?? '',
      webdavPrefix: json['webdavPrefix'] as String? ?? 'ai-draw-playground',
      syncConfigs: json['syncConfigs'] as bool? ?? false,
      syncTasksAndImages: json['syncTasksAndImages'] as bool? ?? true,
      autoSyncOnStartup: json['autoSyncOnStartup'] as bool? ?? false,
      concurrency: (json['concurrency'] as num?)?.toInt().clamp(1, 16) ?? 4,
      lastSyncAt: (json['lastSyncAt'] as num?)?.toInt(),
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
        'webdavUrl': webdavUrl,
        'webdavUsername': webdavUsername,
        'webdavPassword': webdavPassword,
        'webdavPrefix': webdavPrefix,
        'syncConfigs': syncConfigs,
        'syncTasksAndImages': syncTasksAndImages,
        'autoSyncOnStartup': autoSyncOnStartup,
        'concurrency': concurrency,
        if (lastSyncAt != null) 'lastSyncAt': lastSyncAt,
      };
}
