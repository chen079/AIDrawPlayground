import 'dart:convert';
import 'package:flutter/material.dart';
import '../domain/reference_presets.dart';
import '../domain/tag_autocomplete_engine.dart';
import 'api_profile.dart';
import 'cloud_sync_config.dart';
import 'image_host_config.dart';

enum NotificationPolicy {
  always,
  backgroundOnly,
  off;

  static NotificationPolicy fromString(String? value) {
    switch (value) {
      case 'off':
        return NotificationPolicy.off;
      case 'always':
      case 'backgroundOnly':
      default:
        return NotificationPolicy.backgroundOnly;
    }
  }
}

enum RetryMode {
  newTask,
  overwriteFailed,
  overwriteAll;

  static RetryMode fromString(String? value) {
    switch (value) {
      case 'overwriteFailed':
        return RetryMode.overwriteFailed;
      case 'overwriteAll':
        return RetryMode.overwriteAll;
      case 'newTask':
      default:
        return RetryMode.newTask;
    }
  }
}

enum ReferenceImageEditAction {
  ask,
  sketch,
  mask;

  static ReferenceImageEditAction fromString(String? value) {
    switch (value) {
      case 'sketch':
        return ReferenceImageEditAction.sketch;
      case 'mask':
        return ReferenceImageEditAction.mask;
      case 'ask':
      default:
        return ReferenceImageEditAction.ask;
    }
  }
}

enum AgentApiConfigMode {
  off,
  native,
  hybrid;

  static AgentApiConfigMode fromString(String? value) {
    switch (value) {
      case 'native':
        return AgentApiConfigMode.native;
      case 'hybrid':
        return AgentApiConfigMode.hybrid;
      case 'off':
      default:
        return AgentApiConfigMode.off;
    }
  }
}

class AppSettings {
  final List<ApiProfile> profiles;
  final String activeProfileId;
  final List<CustomProviderDefinition> customProviders;
  final ThemeMode themeMode;
  final String language; // 'auto' | 'zh' | 'en'
  final NotificationPolicy notificationPolicy;
  final bool enableForegroundKeepAlive;
  final bool keepScreenAwakeWhileDrawing;
  final bool clearInputAfterSubmit;
  final bool persistInputOnRestart;
  final ReferenceImageEditAction referenceImageEditAction;
  final bool reuseTaskApiProfileTemporarily;
  final bool alwaysShowRetryButton;
  final int networkAutoRetryCount;
  final bool allowPromptRewrite;
  final bool imagePromptHints;
  final RetryMode retryMode;
  final bool saveTasksToActiveFavoriteCollection;
  final bool autoCheckUpdate;
  final bool batchPromptEnabled;
  final bool batchConcurrent;
  final bool batchConcurrencyLimited;
  final int batchConcurrency;
  final bool autoSaveToGallery;
  final ImageHostConfig imageHost;
  final CloudSyncConfig cloudSync;
  final AgentApiConfigMode agentApiConfigMode;
  final String? agentTextProfileId;
  final String? agentImageProfileId;
  final bool agentWebSearch;
  final int agentMaxToolRounds;
  final TagAutocompleteOptions tagAutocomplete;
  /// 跨端可同步配置（不含 cloudSync 凭据与同步状态）的最近修改时间戳（毫秒），用于精确 LWW 合并
  final int settingsUpdatedAt;

  const AppSettings({
    required this.profiles,
    required this.activeProfileId,
    this.customProviders = const [],
    this.themeMode = ThemeMode.dark,
    this.language = 'zh',
    this.notificationPolicy = NotificationPolicy.backgroundOnly,
    this.enableForegroundKeepAlive = true,
    this.keepScreenAwakeWhileDrawing = false,
    this.clearInputAfterSubmit = true,
    this.persistInputOnRestart = true,
    this.referenceImageEditAction = ReferenceImageEditAction.ask,
    this.reuseTaskApiProfileTemporarily = false,
    this.alwaysShowRetryButton = false,
    this.networkAutoRetryCount = 3,
    this.allowPromptRewrite = true,
    this.imagePromptHints = true,
    this.retryMode = RetryMode.newTask,
    this.saveTasksToActiveFavoriteCollection = true,
    this.autoCheckUpdate = true,
    this.batchPromptEnabled = false,
    this.batchConcurrent = true,
    this.batchConcurrencyLimited = true,
    this.batchConcurrency = 2,
    this.autoSaveToGallery = false,
    this.imageHost = const ImageHostConfig(),
    this.cloudSync = const CloudSyncConfig(),
    this.agentApiConfigMode = AgentApiConfigMode.off,
    this.agentTextProfileId,
    this.agentImageProfileId,
    this.agentWebSearch = false,
    this.agentMaxToolRounds = 8,
    this.tagAutocomplete = const TagAutocompleteOptions(),
    this.settingsUpdatedAt = 0,
  });

  factory AppSettings.defaults() {
    final defaultProfile = ApiProfile.defaultOpenAI();
    return AppSettings(
      profiles: [defaultProfile],
      activeProfileId: defaultProfile.id,
    );
  }

  ApiProfile get activeProfile {
    for (final p in profiles) {
      if (p.id == activeProfileId) return p;
    }
    return profiles.isNotEmpty ? profiles.first : ApiProfile.defaultOpenAI();
  }

  /// 图床直链是否已就绪（当类型为 Cloudflare R2 时自动联动检查多端同步中的 R2 配置）
  bool get isImageHostConfigured => imageHost.isConfiguredFor(cloudSync);

  ApiProfile? profileById(String? id) {
    if (id == null) return null;
    for (final p in profiles) {
      if (p.id == id) return p;
    }
    return null;
  }

  CustomProviderDefinition? customProviderById(String id) {
    if (id == BuiltInProviders.sub2apiAsync) {
      return CustomProviderDefinition.sub2apiBuiltin;
    }
    for (final c in customProviders) {
      if (c.id == id) return c;
    }
    if (id == ReferenceProviderPresets.apimartProviderId) {
      return ReferenceProviderPresets.apimartCustomProvider;
    }
    return null;
  }

  AppSettings copyWith({
    List<ApiProfile>? profiles,
    String? activeProfileId,
    List<CustomProviderDefinition>? customProviders,
    ThemeMode? themeMode,
    String? language,
    NotificationPolicy? notificationPolicy,
    bool? enableForegroundKeepAlive,
    bool? keepScreenAwakeWhileDrawing,
    bool? clearInputAfterSubmit,
    bool? persistInputOnRestart,
    ReferenceImageEditAction? referenceImageEditAction,
    bool? reuseTaskApiProfileTemporarily,
    bool? alwaysShowRetryButton,
    int? networkAutoRetryCount,
    bool? allowPromptRewrite,
    bool? imagePromptHints,
    RetryMode? retryMode,
    bool? saveTasksToActiveFavoriteCollection,
    bool? autoCheckUpdate,
    bool? batchPromptEnabled,
    bool? batchConcurrent,
    bool? batchConcurrencyLimited,
    int? batchConcurrency,
    bool? autoSaveToGallery,
    ImageHostConfig? imageHost,
    CloudSyncConfig? cloudSync,
    AgentApiConfigMode? agentApiConfigMode,
    String? agentTextProfileId,
    bool clearAgentTextProfile = false,
    String? agentImageProfileId,
    bool clearAgentImageProfile = false,
    bool? agentWebSearch,
    int? agentMaxToolRounds,
    TagAutocompleteOptions? tagAutocomplete,
    int? settingsUpdatedAt,
  }) {
    return AppSettings(
      profiles: profiles ?? this.profiles,
      activeProfileId: activeProfileId ?? this.activeProfileId,
      customProviders: customProviders ?? this.customProviders,
      themeMode: themeMode ?? this.themeMode,
      language: language ?? this.language,
      notificationPolicy: notificationPolicy ?? this.notificationPolicy,
      enableForegroundKeepAlive:
          enableForegroundKeepAlive ?? this.enableForegroundKeepAlive,
      keepScreenAwakeWhileDrawing:
          keepScreenAwakeWhileDrawing ?? this.keepScreenAwakeWhileDrawing,
      clearInputAfterSubmit: clearInputAfterSubmit ?? this.clearInputAfterSubmit,
      persistInputOnRestart: persistInputOnRestart ?? this.persistInputOnRestart,
      referenceImageEditAction:
          referenceImageEditAction ?? this.referenceImageEditAction,
      reuseTaskApiProfileTemporarily:
          reuseTaskApiProfileTemporarily ?? this.reuseTaskApiProfileTemporarily,
      alwaysShowRetryButton:
          alwaysShowRetryButton ?? this.alwaysShowRetryButton,
      networkAutoRetryCount:
          (networkAutoRetryCount ?? this.networkAutoRetryCount).clamp(0, 5),
      allowPromptRewrite: allowPromptRewrite ?? this.allowPromptRewrite,
      imagePromptHints: imagePromptHints ?? this.imagePromptHints,
      retryMode: retryMode ?? this.retryMode,
      saveTasksToActiveFavoriteCollection:
          saveTasksToActiveFavoriteCollection ?? this.saveTasksToActiveFavoriteCollection,
      autoCheckUpdate: autoCheckUpdate ?? this.autoCheckUpdate,
      batchPromptEnabled: batchPromptEnabled ?? this.batchPromptEnabled,
      batchConcurrent: batchConcurrent ?? this.batchConcurrent,
      batchConcurrencyLimited:
          batchConcurrencyLimited ?? this.batchConcurrencyLimited,
      batchConcurrency: (batchConcurrency ?? this.batchConcurrency).clamp(1, 6),
      autoSaveToGallery: autoSaveToGallery ?? this.autoSaveToGallery,
      imageHost: imageHost ?? this.imageHost,
      cloudSync: cloudSync ?? this.cloudSync,
      agentApiConfigMode: agentApiConfigMode ?? this.agentApiConfigMode,
      agentTextProfileId: clearAgentTextProfile
          ? null
          : (agentTextProfileId ?? this.agentTextProfileId),
      agentImageProfileId: clearAgentImageProfile
          ? null
          : (agentImageProfileId ?? this.agentImageProfileId),
      agentWebSearch: agentWebSearch ?? this.agentWebSearch,
      agentMaxToolRounds: (agentMaxToolRounds ?? this.agentMaxToolRounds).clamp(1, 20),
      tagAutocomplete: tagAutocomplete ?? this.tagAutocomplete,
      settingsUpdatedAt: settingsUpdatedAt ?? this.settingsUpdatedAt,
    );
  }

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final rawProfiles = (json['profiles'] as List?)
            ?.whereType<Map>()
            .map((e) => ApiProfile.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        [];
    final profiles = rawProfiles.isNotEmpty ? rawProfiles : [ApiProfile.defaultOpenAI()];
    final activeId = json['activeProfileId'] as String?;
    final resolvedActiveId =
        profiles.any((p) => p.id == activeId) ? activeId! : profiles.first.id;

    ThemeMode mode = ThemeMode.dark;
    switch (json['themeMode']) {
      case 'light':
        mode = ThemeMode.light;
        break;
      case 'system':
        mode = ThemeMode.system;
        break;
      default:
        mode = ThemeMode.dark;
    }

    return AppSettings(
      profiles: profiles,
      activeProfileId: resolvedActiveId,
      customProviders: (json['customProviders'] as List?)
              ?.whereType<Map>()
              .map((e) => CustomProviderDefinition.fromJson(Map<String, dynamic>.from(e)))
              .where((e) => e.id.isNotEmpty)
              .toList() ??
          const [],
      themeMode: mode,
      language: json['language'] as String? ?? 'zh',
      notificationPolicy:
          NotificationPolicy.fromString(json['notificationPolicy'] as String?),
      enableForegroundKeepAlive: json['enableForegroundKeepAlive'] as bool? ?? true,
      keepScreenAwakeWhileDrawing: json['keepScreenAwakeWhileDrawing'] as bool? ?? false,
      clearInputAfterSubmit: json['clearInputAfterSubmit'] as bool? ?? true,
      persistInputOnRestart: json['persistInputOnRestart'] as bool? ?? true,
      referenceImageEditAction: ReferenceImageEditAction.fromString(
          json['referenceImageEditAction'] as String?),
      reuseTaskApiProfileTemporarily:
          json['reuseTaskApiProfileTemporarily'] as bool? ?? false,
      alwaysShowRetryButton: json['alwaysShowRetryButton'] as bool? ?? false,
      networkAutoRetryCount:
          ((json['networkAutoRetryCount'] as num?)?.toInt() ?? 3).clamp(0, 5),
      allowPromptRewrite: json['allowPromptRewrite'] as bool? ?? true,
      imagePromptHints: json['imagePromptHints'] as bool? ?? true,
      retryMode: RetryMode.fromString(json['retryMode'] as String?),
      saveTasksToActiveFavoriteCollection:
          json['saveTasksToActiveFavoriteCollection'] as bool? ?? true,
      autoCheckUpdate: json['autoCheckUpdate'] as bool? ?? true,
      batchPromptEnabled: json['batchPromptEnabled'] as bool? ?? false,
      batchConcurrent: json['batchConcurrent'] as bool? ?? true,
      batchConcurrencyLimited:
          json['batchConcurrencyLimited'] as bool? ?? true,
      batchConcurrency: (json['batchConcurrency'] as num?)?.toInt().clamp(1, 6) ?? 2,
      autoSaveToGallery: json['autoSaveToGallery'] as bool? ?? false,
      imageHost: json['imageHost'] is Map
          ? ImageHostConfig.fromJson(
              Map<String, dynamic>.from(json['imageHost'] as Map),
            )
          : const ImageHostConfig(),
      cloudSync: json['cloudSync'] is Map
          ? CloudSyncConfig.fromJson(
              Map<String, dynamic>.from(json['cloudSync'] as Map),
            )
          : const CloudSyncConfig(),
      agentApiConfigMode:
          AgentApiConfigMode.fromString(json['agentApiConfigMode'] as String?),
      agentTextProfileId: json['agentTextProfileId'] as String?,
      agentImageProfileId: json['agentImageProfileId'] as String?,
      agentWebSearch: json['agentWebSearch'] as bool? ?? false,
      agentMaxToolRounds: (json['agentMaxToolRounds'] as num?)?.toInt().clamp(1, 20) ?? 8,
      tagAutocomplete: json['tagAutocomplete'] is Map
          ? TagAutocompleteOptions.fromJson(
              Map<String, dynamic>.from(json['tagAutocomplete'] as Map),
            )
          : const TagAutocompleteOptions(),
      settingsUpdatedAt: (json['settingsUpdatedAt'] as num?)?.toInt() ?? 0,
    );
  }

  /// 导出可跨平台同步的全部应用配置（排除本机云同步连接凭据/状态与时间戳本身）
  Map<String, dynamic> toSyncableJson() {
    final map = toJson();
    map.remove('cloudSync');
    map.remove('settingsUpdatedAt');
    return map;
  }

  /// 判断两份配置在可跨端同步字段上是否存在实质差异
  bool hasSyncableConfigDifference(AppSettings other) {
    return jsonEncode(toSyncableJson()) != jsonEncode(other.toSyncableJson());
  }

  Map<String, dynamic> toJson() => {
        'profiles': profiles.map((e) => e.toJson()).toList(),
        'activeProfileId': activeProfileId,
        'customProviders': customProviders.map((e) => e.toJson()).toList(),
        'themeMode': themeMode.name,
        'language': language,
        'notificationPolicy': notificationPolicy.name,
        'enableForegroundKeepAlive': enableForegroundKeepAlive,
        'keepScreenAwakeWhileDrawing': keepScreenAwakeWhileDrawing,
        'clearInputAfterSubmit': clearInputAfterSubmit,
        'persistInputOnRestart': persistInputOnRestart,
        'referenceImageEditAction': referenceImageEditAction.name,
        'reuseTaskApiProfileTemporarily': reuseTaskApiProfileTemporarily,
        'alwaysShowRetryButton': alwaysShowRetryButton,
        'networkAutoRetryCount': networkAutoRetryCount,
        'allowPromptRewrite': allowPromptRewrite,
        'imagePromptHints': imagePromptHints,
        'retryMode': retryMode.name,
        'saveTasksToActiveFavoriteCollection': saveTasksToActiveFavoriteCollection,
        'autoCheckUpdate': autoCheckUpdate,
        'batchPromptEnabled': batchPromptEnabled,
        'batchConcurrent': batchConcurrent,
        'batchConcurrencyLimited': batchConcurrencyLimited,
        'batchConcurrency': batchConcurrency,
        'autoSaveToGallery': autoSaveToGallery,
        'imageHost': imageHost.toJson(),
        'cloudSync': cloudSync.toJson(),
        'agentApiConfigMode': agentApiConfigMode.name,
        if (agentTextProfileId != null) 'agentTextProfileId': agentTextProfileId,
        if (agentImageProfileId != null) 'agentImageProfileId': agentImageProfileId,
        'agentWebSearch': agentWebSearch,
        'agentMaxToolRounds': agentMaxToolRounds,
        'tagAutocomplete': tagAutocomplete.toJson(),
        if (settingsUpdatedAt > 0) 'settingsUpdatedAt': settingsUpdatedAt,
      };
}
