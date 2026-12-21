import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/prompt_mentions.dart';
import '../models/api_profile.dart';
import '../models/app_settings.dart';
import '../models/task_models.dart';
import '../services/app_update_service.dart';
import '../services/background_keepalive_service.dart';
import '../services/cloud_sync_service.dart';
import '../services/image_host_service.dart';
import '../services/lan_sync_service.dart';
import '../services/notification_service.dart';
import '../services/share_intent_service.dart';
import '../services/tag_autocomplete_service.dart';
import '../storage/backup_service.dart';
import '../storage/image_store.dart';
import '../storage/local_database.dart';

final localDatabaseProvider = Provider<LocalDatabase>((ref) {
  final db = LocalDatabase();
  ref.onDispose(db.close);
  return db;
});

final imageStoreProvider = Provider<ImageStore>((ref) => ImageStore());

final backupServiceProvider = Provider<BackupService>((ref) {
  return BackupService(
    db: ref.watch(localDatabaseProvider),
    imageStore: ref.watch(imageStoreProvider),
  );
});

final keepAliveServiceProvider = Provider<BackgroundKeepAliveService>((ref) {
  return BackgroundKeepAliveService();
});

final imageHostServiceProvider = Provider<ImageHostService>((ref) {
  return ImageHostService(db: ref.watch(localDatabaseProvider));
});

final cloudSyncServiceProvider = Provider<CloudSyncService>((ref) {
  return CloudSyncService(
    db: ref.watch(localDatabaseProvider),
    imageStore: ref.watch(imageStoreProvider),
  );
});

final lanSyncServiceProvider = Provider<LanSyncService>((ref) {
  final service = LanSyncService(
    cloudSyncService: ref.watch(cloudSyncServiceProvider),
  );
  ref.onDispose(() {
    service.dispose();
  });
  return service;
});

final appUpdateServiceProvider = Provider<AppUpdateService>((ref) {
  return AppUpdateService();
});

final notificationServiceProvider = Provider<NotificationService>((ref) {
  final service = NotificationService();
  ref.onDispose(service.dispose);
  return service;
});

final shareIntentServiceProvider = Provider<ShareIntentService>((ref) {
  final service = ShareIntentService();
  ref.onDispose(service.dispose);
  return service;
});

final tagAutocompleteServiceProvider = Provider<TagAutocompleteService>((ref) {
  return TagAutocompleteService(db: ref.watch(localDatabaseProvider));
});

class SettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() => AppSettings.defaults();

  Future<void> load() async {
    final loaded = await ref.read(localDatabaseProvider).loadSettings();
    state = loaded;
  }

  Future<void> updateSettings(AppSettings next) async {
    var stamped = next;
    if (state.hasSyncableConfigDifference(next)) {
      final now = DateTime.now().millisecondsSinceEpoch;
      final minNext = state.settingsUpdatedAt + 1;
      final ts = next.settingsUpdatedAt >= minNext
          ? next.settingsUpdatedAt
          : (now >= minNext ? now : minNext);
      stamped = next.copyWith(settingsUpdatedAt: ts);
    }
    state = stamped;
    await ref.read(localDatabaseProvider).saveSettings(stamped);
  }

  /// 即时更新局部设置并持久化（避免页面维护大量草稿副本）
  Future<void> update(AppSettings Function(AppSettings current) updater) async {
    await updateSettings(updater(state));
  }

  Future<void> selectProfile(String profileId, {String? model}) async {
    final profiles = state.profiles.map((p) {
      if (p.id != profileId) return p;
      return model != null ? p.copyWith(selectedModel: model) : p;
    }).toList();
    await updateSettings(
      state.copyWith(profiles: profiles, activeProfileId: profileId),
    );
  }

  Future<void> upsertProfile(ApiProfile profile, {bool makeActive = false}) async {
    final exists = state.profiles.any((p) => p.id == profile.id);
    final nextProfiles = exists
        ? state.profiles.map((p) => p.id == profile.id ? profile : p).toList()
        : [...state.profiles, profile];
    await updateSettings(
      state.copyWith(
        profiles: nextProfiles,
        activeProfileId: makeActive ? profile.id : state.activeProfileId,
      ),
    );
  }

  Future<void> deleteProfile(String profileId) async {
    if (state.profiles.length <= 1) return;
    final nextProfiles = state.profiles.where((p) => p.id != profileId).toList();
    final nextActive = state.activeProfileId == profileId
        ? nextProfiles.first.id
        : state.activeProfileId;
    await updateSettings(
      state.copyWith(profiles: nextProfiles, activeProfileId: nextActive),
    );
  }

  Future<void> upsertCustomProvider(CustomProviderDefinition def) async {
    final exists = state.customProviders.any((c) => c.id == def.id);
    final next = exists
        ? state.customProviders.map((c) => c.id == def.id ? def : c).toList()
        : [...state.customProviders, def];
    await updateSettings(state.copyWith(customProviders: next));
  }

  Future<void> deleteCustomProvider(String id) async {
    final next = state.customProviders.where((c) => c.id != id).toList();
    await updateSettings(state.copyWith(customProviders: next));
  }

  /// 调整 API 配置列表顺序（上移 / 下移）
  Future<void> moveProfile(int oldIndex, int newIndex) async {
    if (oldIndex < 0 ||
        oldIndex >= state.profiles.length ||
        newIndex < 0 ||
        newIndex >= state.profiles.length ||
        oldIndex == newIndex) {
      return;
    }
    final next = [...state.profiles];
    final item = next.removeAt(oldIndex);
    next.insert(newIndex, item);
    await updateSettings(state.copyWith(profiles: next));
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(
  SettingsNotifier.new,
);

/// 首页底部绘图参数与参考图草稿状态
class ComposerState {
  final String prompt;
  final TaskParams params;
  final List<InputImageDraft> inputImages;
  final bool expanded;
  /// 开启「临时复用任务 API 配置」时记录的临时目标配置与模型（仅对下一次提交生效）
  final String? tempProfileId;
  final String? tempProfileName;
  final String? tempModel;
  /// 本次提交中用户手动取消自动存入的资产库 ID 集合（多库同时开启自动存入时可自由勾选任意子集）
  final Set<String> excludedAutoSaveLibraryIds;

  const ComposerState({
    this.prompt = '',
    this.params = const TaskParams(),
    this.inputImages = const [],
    this.expanded = false,
    this.tempProfileId,
    this.tempProfileName,
    this.tempModel,
    this.excludedAutoSaveLibraryIds = const {},
  });

  bool get hasTempProfile => tempProfileId != null && tempProfileId!.isNotEmpty;

  /// 当前参考图列表涉及的所有去重资产库 ID
  List<String> get referencedLibraryIds {
    final seen = <String>{};
    final out = <String>[];
    for (final img in inputImages) {
      final lid = img.sourceLibraryId;
      if (lid != null && lid.isNotEmpty && seen.add(lid)) {
        out.add(lid);
      }
    }
    return out;
  }

  ComposerState copyWith({
    String? prompt,
    TaskParams? params,
    List<InputImageDraft>? inputImages,
    bool? expanded,
    String? tempProfileId,
    String? tempProfileName,
    String? tempModel,
    bool clearTempProfile = false,
    Set<String>? excludedAutoSaveLibraryIds,
  }) {
    return ComposerState(
      prompt: prompt ?? this.prompt,
      params: params ?? this.params,
      inputImages: inputImages ?? this.inputImages,
      expanded: expanded ?? this.expanded,
      tempProfileId: clearTempProfile ? null : (tempProfileId ?? this.tempProfileId),
      tempProfileName: clearTempProfile ? null : (tempProfileName ?? this.tempProfileName),
      tempModel: clearTempProfile ? null : (tempModel ?? this.tempModel),
      excludedAutoSaveLibraryIds:
          excludedAutoSaveLibraryIds ?? this.excludedAutoSaveLibraryIds,
    );
  }
}

class ComposerNotifier extends Notifier<ComposerState> {
  static const String _draftPromptKey = 'composer_draft_prompt_v1';

  @override
  ComposerState build() => const ComposerState();

  Future<void> loadPersistedDraft() async {
    try {
      final settings = ref.read(settingsProvider);
      if (!settings.persistInputOnRestart) return;
      final saved = await ref.read(localDatabaseProvider).getKv(_draftPromptKey);
      if (saved != null && saved.isNotEmpty && state.prompt.isEmpty) {
        state = state.copyWith(prompt: saved);
      }
    } catch (_) {}
  }

  void setPrompt(String text) {
    state = state.copyWith(prompt: text);
    try {
      if (ref.read(settingsProvider).persistInputOnRestart) {
        ref.read(localDatabaseProvider).putKv(_draftPromptKey, text);
      }
    } catch (_) {}
  }

  void updateParams(TaskParams params) => state = state.copyWith(params: params);

  void setExpanded(bool expanded) => state = state.copyWith(expanded: expanded);

  void addInputImage(InputImageDraft draft) {
    if (state.inputImages.length >= 16) return;
    state = state.copyWith(inputImages: [...state.inputImages, draft]);
  }

  void updateInputImage(InputImageDraft updated) {
    state = state.copyWith(
      inputImages: state.inputImages
          .map((e) => e.id == updated.id ? updated : e)
          .toList(),
    );
  }

  void removeInputImage(String id) {
    final prevIds = state.inputImages.map((e) => e.id).toList();
    final nextImages = state.inputImages.where((e) => e.id != id).toList();
    final nextIds = nextImages.map((e) => e.id).toList();
    final remappedPrompt = PromptImageMentions.remapForOrder(
      state.prompt,
      prevIds,
      nextIds,
    );
    state = state.copyWith(
      prompt: remappedPrompt,
      inputImages: nextImages,
    );
  }

  void clearInputImages() {
    state = state.copyWith(
      inputImages: const [],
      excludedAutoSaveLibraryIds: const {},
    );
  }

  /// 切换本次生成是否自动存入指定资产库（同时引用多个自动存入库时可自由任选）
  void toggleAutoSaveLibrary(String libraryId) {
    final next = Set<String>.from(state.excludedAutoSaveLibraryIds);
    if (next.contains(libraryId)) {
      next.remove(libraryId);
    } else {
      next.add(libraryId);
    }
    state = state.copyWith(excludedAutoSaveLibraryIds: next);
  }

  void setOnlyAutoSaveLibrary(String libraryId, Iterable<String> allEligibleIds) {
    final next = <String>{
      for (final id in allEligibleIds)
        if (id != libraryId) id,
    };
    state = state.copyWith(excludedAutoSaveLibraryIds: next);
  }

  void clearExcludedAutoSaveLibraries() {
    state = state.copyWith(excludedAutoSaveLibraryIds: const {});
  }

  /// 复用历史任务的提示词、参数及参考图列表（保留遮罩与标注，可选临时覆盖配置）
  void loadFromTask({
    required String prompt,
    required TaskParams params,
    required List<InputImageDraft> inputImages,
    String? tempProfileId,
    String? tempProfileName,
    String? tempModel,
  }) {
    state = state.copyWith(
      prompt: prompt,
      params: params,
      inputImages: inputImages.take(16).toList(),
      expanded: true,
      tempProfileId: tempProfileId,
      tempProfileName: tempProfileName,
      tempModel: tempModel,
      clearTempProfile: tempProfileId == null,
    );
  }

  void clearTempProfile() {
    state = state.copyWith(clearTempProfile: true);
  }

  void restoreSnapshot(ComposerState snapshot) {
    state = snapshot;
  }

  void clearAfterSubmit() {
    state = state.copyWith(
      prompt: '',
      inputImages: const [],
      excludedAutoSaveLibraryIds: const {},
      clearTempProfile: true,
    );
    try {
      ref.read(localDatabaseProvider).deleteKv(_draftPromptKey);
    } catch (_) {}
  }
}

final composerProvider = NotifierProvider<ComposerNotifier, ComposerState>(
  ComposerNotifier.new,
);

/// 隐私模式状态（参考 reference `privacyMode.ts`）：进入时隐藏全部已有历史、收藏夹和草稿，退出时完整还原
class PrivacyModeState {
  final bool enabled;
  final int startedAt;
  final Set<String> hiddenTaskIds;
  final Set<String> hiddenConversationIds;
  final ComposerState? inputSnapshot;

  const PrivacyModeState({
    this.enabled = false,
    this.startedAt = 0,
    this.hiddenTaskIds = const {},
    this.hiddenConversationIds = const {},
    this.inputSnapshot,
  });

  bool isTaskHidden(TaskRecord task) {
    if (!enabled) return false;
    return task.createdAt < startedAt ||
        hiddenTaskIds.contains(task.id) ||
        (task.agentConversationId != null &&
            hiddenConversationIds.contains(task.agentConversationId));
  }

  bool isConversationHidden(String id, int createdAt) {
    if (!enabled) return false;
    return createdAt < startedAt || hiddenConversationIds.contains(id);
  }
}

class PrivacyModeNotifier extends Notifier<PrivacyModeState> {
  @override
  PrivacyModeState build() => const PrivacyModeState();

  void enter({
    required Iterable<String> existingTaskIds,
    required Iterable<String> existingConversationIds,
  }) {
    if (state.enabled) return;
    final snapshot = ref.read(composerProvider);
    state = PrivacyModeState(
      enabled: true,
      startedAt: DateTime.now().millisecondsSinceEpoch,
      hiddenTaskIds: existingTaskIds.toSet(),
      hiddenConversationIds: existingConversationIds.toSet(),
      inputSnapshot: snapshot,
    );
    ref.read(composerProvider.notifier).restoreSnapshot(
          ComposerState(params: snapshot.params),
        );
  }

  void exit() {
    if (!state.enabled) return;
    final snapshot = state.inputSnapshot;
    state = const PrivacyModeState();
    if (snapshot != null) {
      ref.read(composerProvider.notifier).restoreSnapshot(snapshot);
    }
  }
}

final privacyModeProvider =
    NotifierProvider<PrivacyModeNotifier, PrivacyModeState>(
  PrivacyModeNotifier.new,
);
