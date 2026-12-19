import 'package:flutter/material.dart';
import '../domain/reference_presets.dart';
import 'api_profile.dart';
import 'image_host_config.dart';

enum NotificationPolicy {
  always,
  backgroundOnly,
  off;

  static NotificationPolicy fromString(String? value) {
    switch (value) {
      case 'backgroundOnly':
        return NotificationPolicy.backgroundOnly;
      case 'off':
        return NotificationPolicy.off;
      case 'always':
      default:
        return NotificationPolicy.always;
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
  final bool batchPromptEnabled;
  final bool batchConcurrent;
  final int batchConcurrency;
  final bool autoSaveToGallery;
  final ImageHostConfig imageHost;
  final String? agentTextProfileId;
  final String? agentImageProfileId;

  const AppSettings({
    required this.profiles,
    required this.activeProfileId,
    this.customProviders = const [],
    this.themeMode = ThemeMode.dark,
    this.language = 'auto',
    this.notificationPolicy = NotificationPolicy.always,
    this.enableForegroundKeepAlive = true,
    this.keepScreenAwakeWhileDrawing = false,
    this.clearInputAfterSubmit = true,
    this.batchPromptEnabled = false,
    this.batchConcurrent = true,
    this.batchConcurrency = 2,
    this.autoSaveToGallery = false,
    this.imageHost = const ImageHostConfig(),
    this.agentTextProfileId,
    this.agentImageProfileId,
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
    bool? batchPromptEnabled,
    bool? batchConcurrent,
    int? batchConcurrency,
    bool? autoSaveToGallery,
    ImageHostConfig? imageHost,
    String? agentTextProfileId,
    bool clearAgentTextProfile = false,
    String? agentImageProfileId,
    bool clearAgentImageProfile = false,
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
      batchPromptEnabled: batchPromptEnabled ?? this.batchPromptEnabled,
      batchConcurrent: batchConcurrent ?? this.batchConcurrent,
      batchConcurrency: (batchConcurrency ?? this.batchConcurrency).clamp(1, 6),
      autoSaveToGallery: autoSaveToGallery ?? this.autoSaveToGallery,
      imageHost: imageHost ?? this.imageHost,
      agentTextProfileId: clearAgentTextProfile
          ? null
          : (agentTextProfileId ?? this.agentTextProfileId),
      agentImageProfileId: clearAgentImageProfile
          ? null
          : (agentImageProfileId ?? this.agentImageProfileId),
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
      language: json['language'] as String? ?? 'auto',
      notificationPolicy:
          NotificationPolicy.fromString(json['notificationPolicy'] as String?),
      enableForegroundKeepAlive: json['enableForegroundKeepAlive'] as bool? ?? true,
      keepScreenAwakeWhileDrawing: json['keepScreenAwakeWhileDrawing'] as bool? ?? false,
      clearInputAfterSubmit: json['clearInputAfterSubmit'] as bool? ?? true,
      batchPromptEnabled: json['batchPromptEnabled'] as bool? ?? false,
      batchConcurrent: json['batchConcurrent'] as bool? ?? true,
      batchConcurrency: (json['batchConcurrency'] as num?)?.toInt().clamp(1, 6) ?? 2,
      autoSaveToGallery: json['autoSaveToGallery'] as bool? ?? false,
      imageHost: json['imageHost'] is Map
          ? ImageHostConfig.fromJson(
              Map<String, dynamic>.from(json['imageHost'] as Map),
            )
          : const ImageHostConfig(),
      agentTextProfileId: json['agentTextProfileId'] as String?,
      agentImageProfileId: json['agentImageProfileId'] as String?,
    );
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
        'batchPromptEnabled': batchPromptEnabled,
        'batchConcurrent': batchConcurrent,
        'batchConcurrency': batchConcurrency,
        'autoSaveToGallery': autoSaveToGallery,
        'imageHost': imageHost.toJson(),
        if (agentTextProfileId != null) 'agentTextProfileId': agentTextProfileId,
        if (agentImageProfileId != null) 'agentImageProfileId': agentImageProfileId,
      };
}
