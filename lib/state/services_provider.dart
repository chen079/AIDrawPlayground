import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/prompt_mentions.dart';
import '../models/api_profile.dart';
import '../models/app_settings.dart';
import '../models/task_models.dart';
import '../services/app_update_service.dart';
import '../services/background_keepalive_service.dart';
import '../services/cloud_sync_service.dart';
import '../services/image_host_service.dart';
import '../services/notification_service.dart';
import '../services/share_intent_service.dart';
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

class SettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() => AppSettings.defaults();

  Future<void> load() async {
    final loaded = await ref.read(localDatabaseProvider).loadSettings();
    state = loaded;
  }

  Future<void> updateSettings(AppSettings next) async {
    state = next;
    await ref.read(localDatabaseProvider).saveSettings(next);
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

  const ComposerState({
    this.prompt = '',
    this.params = const TaskParams(),
    this.inputImages = const [],
    this.expanded = false,
  });

  ComposerState copyWith({
    String? prompt,
    TaskParams? params,
    List<InputImageDraft>? inputImages,
    bool? expanded,
  }) {
    return ComposerState(
      prompt: prompt ?? this.prompt,
      params: params ?? this.params,
      inputImages: inputImages ?? this.inputImages,
      expanded: expanded ?? this.expanded,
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
    state = state.copyWith(inputImages: const []);
  }

  /// 复用历史任务的提示词、参数及参考图列表（保留遮罩与标注）
  void loadFromTask({
    required String prompt,
    required TaskParams params,
    required List<InputImageDraft> inputImages,
  }) {
    state = state.copyWith(
      prompt: prompt,
      params: params,
      inputImages: inputImages.take(16).toList(),
      expanded: true,
    );
  }

  void clearAfterSubmit() {
    state = state.copyWith(prompt: '', inputImages: const []);
    try {
      ref.read(localDatabaseProvider).deleteKv(_draftPromptKey);
    } catch (_) {}
  }
}

final composerProvider = NotifierProvider<ComposerNotifier, ComposerState>(
  ComposerNotifier.new,
);
