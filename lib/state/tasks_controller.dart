import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../domain/image_utils.dart';
import '../domain/inpaint_crop_processor.dart';
import '../domain/model_catalog.dart';
import '../domain/prompt_mentions.dart';
import '../domain/transparent_image_processor.dart';
import '../models/api_profile.dart';
import '../models/app_settings.dart';
import '../models/reference_asset.dart';
import '../models/task_models.dart';
import '../providers_api/provider_registry.dart';
import '../providers_api/provider_types.dart';
import '../services/gallery_saver_service.dart';
import 'reference_assets_controller.dart';
import 'services_provider.dart';

class BatchProgress {
  final int total;
  final int started;
  final int finished;

  const BatchProgress({
    required this.total,
    required this.started,
    required this.finished,
  });

  BatchProgress copyWith({int? total, int? started, int? finished}) {
    return BatchProgress(
      total: total ?? this.total,
      started: started ?? this.started,
      finished: finished ?? this.finished,
    );
  }
}

/// 画廊多维筛选条件（适用于任务卡片视图与纯图瀑布流视图）
class GalleryFilter {
  final String? model;
  final String? provider;
  final String orientation; // 'all' | 'landscape' | 'portrait' | 'square'
  final String referenceFilter; // 'all' | 'text2img' | 'img2img'
  final String dateRange; // 'all' | 'today' | '7d' | '30d'

  const GalleryFilter({
    this.model,
    this.provider,
    this.orientation = 'all',
    this.referenceFilter = 'all',
    this.dateRange = 'all',
  });

  int get activeCount {
    var c = 0;
    if (model != null && model!.isNotEmpty) c++;
    if (provider != null && provider!.isNotEmpty) c++;
    if (orientation != 'all') c++;
    if (referenceFilter != 'all') c++;
    if (dateRange != 'all') c++;
    return c;
  }

  bool get isActive => activeCount > 0;

  GalleryFilter copyWith({
    String? model,
    bool clearModel = false,
    String? provider,
    bool clearProvider = false,
    String? orientation,
    String? referenceFilter,
    String? dateRange,
  }) {
    return GalleryFilter(
      model: clearModel ? null : (model ?? this.model),
      provider: clearProvider ? null : (provider ?? this.provider),
      orientation: orientation ?? this.orientation,
      referenceFilter: referenceFilter ?? this.referenceFilter,
      dateRange: dateRange ?? this.dateRange,
    );
  }

  /// 估算任务或单张图片的宽高比（优先实际尺寸，其次参数比例/尺寸）
  static double? resolveAspectRatio(TaskRecord task, [String? imageId]) {
    if (imageId != null) {
      final dims = task.imageDimensions[imageId];
      if (dims != null && dims.width > 0 && dims.height > 0) {
        return dims.width / dims.height;
      }
    }
    for (final dims in task.imageDimensions.values) {
      if (dims.width > 0 && dims.height > 0) {
        return dims.width / dims.height;
      }
    }
    final ar = task.params.aspectRatio;
    if (ar != null && ar.contains(':')) {
      final parts = ar.split(':');
      final w = double.tryParse(parts[0]);
      final h = parts.length > 1 ? double.tryParse(parts[1]) : null;
      if (w != null && h != null && w > 0 && h > 0) return w / h;
    }
    final size = task.params.size;
    if (size.contains('x')) {
      final parts = size.toLowerCase().split('x');
      final w = double.tryParse(parts[0]);
      final h = parts.length > 1 ? double.tryParse(parts[1]) : null;
      if (w != null && h != null && w > 0 && h > 0) return w / h;
    }
    return null;
  }

  static String classifyOrientation(double? ratio) {
    if (ratio == null) return 'square';
    if (ratio > 1.08) return 'landscape';
    if (ratio < 0.92) return 'portrait';
    return 'square';
  }

  bool matchesTask(TaskRecord task) {
    if (model != null && model!.isNotEmpty && task.apiModel != model) {
      return false;
    }
    if (provider != null && provider!.isNotEmpty && task.apiProvider != provider) {
      return false;
    }
    if (referenceFilter == 'text2img' && task.inputImageIds.isNotEmpty) {
      return false;
    }
    if (referenceFilter == 'img2img' && task.inputImageIds.isEmpty) {
      return false;
    }
    if (dateRange != 'all') {
      final now = DateTime.now();
      final created = DateTime.fromMillisecondsSinceEpoch(task.createdAt);
      if (dateRange == 'today') {
        final startOfDay = DateTime(now.year, now.month, now.day);
        if (created.isBefore(startOfDay)) return false;
      } else if (dateRange == '7d') {
        if (now.difference(created).inDays >= 7) return false;
      } else if (dateRange == '30d') {
        if (now.difference(created).inDays >= 30) return false;
      }
    }
    if (orientation != 'all') {
      if (task.outputImageIds.isNotEmpty) {
        final anyMatch = task.outputImageIds.any(
          (id) => classifyOrientation(resolveAspectRatio(task, id)) == orientation,
        );
        if (!anyMatch) return false;
      } else {
        if (classifyOrientation(resolveAspectRatio(task)) != orientation) {
          return false;
        }
      }
    }
    return true;
  }

  bool matchesImage(TaskRecord task, String imageId) {
    if (!matchesTask(task)) return false;
    if (orientation != 'all') {
      return classifyOrientation(resolveAspectRatio(task, imageId)) == orientation;
    }
    return true;
  }
}

class TasksState {
  final List<TaskRecord> tasks;
  final List<FavoriteCollection> collections;
  final String searchQuery;
  final String filterMode; // 'all' | 'running' | 'favorites' | 'failed' | 'col:<id>'
  final GalleryFilter galleryFilter;
  final bool masonryView;
  final bool initialized;
  final BatchProgress? batchProgress;
  /// 进行中任务的瞬时网络自动重试提示（不落盘，仅用于卡片实时反馈）
  final Map<String, String> retryHints;

  const TasksState({
    this.tasks = const [],
    this.collections = const [],
    this.searchQuery = '',
    this.filterMode = 'all',
    this.galleryFilter = const GalleryFilter(),
    this.masonryView = false,
    this.initialized = false,
    this.batchProgress,
    this.retryHints = const {},
  });

  String? retryHintFor(String taskId) => retryHints[taskId];

  int get runningCount =>
      tasks.where((t) => t.status == TaskStatus.running).length;

  /// 去重后的历史提示词列表（按最近使用倒序）
  List<String> get promptHistory {
    final seen = <String>{};
    final out = <String>[];
    for (final t in tasks) {
      final p = t.prompt.trim();
      if (p.isNotEmpty && seen.add(p)) {
        out.add(p);
      }
    }
    return out;
  }

  List<TaskRecord> get filteredTasks {
    final q = searchQuery.trim().toLowerCase();
    return tasks.where((t) {
      if (filterMode == 'running' && t.status != TaskStatus.running) return false;
      if (filterMode == 'favorites' && !t.favorite) return false;
      if (filterMode == 'failed' && t.status != TaskStatus.error) return false;
      if (filterMode.startsWith('col:')) {
        final colId = filterMode.substring(4);
        if (!t.favoriteCollectionIds.contains(colId)) return false;
      }
      if (q.isNotEmpty) {
        final matchPrompt = t.prompt.toLowerCase().contains(q);
        final matchModel = (t.apiModel ?? '').toLowerCase().contains(q);
        final matchProfile = (t.apiProfileName ?? '').toLowerCase().contains(q);
        if (!matchPrompt && !matchModel && !matchProfile) return false;
      }
      if (galleryFilter.isActive && !galleryFilter.matchesTask(t)) {
        return false;
      }
      return true;
    }).toList();
  }

  TasksState copyWith({
    List<TaskRecord>? tasks,
    List<FavoriteCollection>? collections,
    String? searchQuery,
    String? filterMode,
    GalleryFilter? galleryFilter,
    bool? masonryView,
    bool? initialized,
    BatchProgress? batchProgress,
    bool clearBatchProgress = false,
    Map<String, String>? retryHints,
  }) {
    return TasksState(
      tasks: tasks ?? this.tasks,
      collections: collections ?? this.collections,
      searchQuery: searchQuery ?? this.searchQuery,
      filterMode: filterMode ?? this.filterMode,
      galleryFilter: galleryFilter ?? this.galleryFilter,
      masonryView: masonryView ?? this.masonryView,
      initialized: initialized ?? this.initialized,
      batchProgress: clearBatchProgress ? null : (batchProgress ?? this.batchProgress),
      retryHints: retryHints ?? this.retryHints,
    );
  }
}

class TasksNotifier extends Notifier<TasksState> {
  static const _uuid = Uuid();
  final Map<String, CancelToken> _activeCancels = {};
  bool _batchCancelled = false;

  bool _isAppInForeground = true;
  int _bgCompletedCount = 0;
  int _bgFailedCount = 0;
  String? _latestBgTaskId;
  String? _latestBgPrompt;
  String? _latestBgPreviewPath;
  String? _latestBgError;

  @override
  TasksState build() => const TasksState();

  String? _firstRunningPrompt() {
    for (final t in state.tasks) {
      if (t.status == TaskStatus.running && t.prompt.trim().isNotEmpty) {
        return t.prompt;
      }
    }
    return null;
  }

  /// 进入或切回 APP 前台：重置后台聚合计数、停止前台通知并清理通知栏
  Future<void> onAppResumed() async {
    _isAppInForeground = true;
    _bgCompletedCount = 0;
    _bgFailedCount = 0;
    _latestBgTaskId = null;
    _latestBgPrompt = null;
    _latestBgPreviewPath = null;
    _latestBgError = null;
    final notif = ref.read(notificationServiceProvider);
    notif.isAppInForeground = true;
    await _syncKeepAlive();
    await notif.clearDeliveredNotifications();
  }

  /// 离开 APP 进入后台：若有进行中任务，立即在顶部展示单条聚合进度通知
  Future<void> onAppBackgrounded() async {
    if (!_isAppInForeground) return;
    _isAppInForeground = false;
    ref.read(notificationServiceProvider).isAppInForeground = false;
    await _syncKeepAlive();
  }

  Future<void> loadAndRecover() async {
    final db = ref.read(localDatabaseProvider);
    final tasks = await db.loadTasks();
    final collections = await db.loadFavoriteCollections();

    final recoveredTasks = <TaskRecord>[];
    final resumableAsyncTasks = <TaskRecord>[];

    for (final task in tasks) {
      if (task.status == TaskStatus.running) {
        if (task.asyncJob != null && task.asyncJob!.taskId.isNotEmpty) {
          recoveredTasks.add(task);
          resumableAsyncTasks.add(task);
        } else {
          // 同步任务若上次进程意外退出未能完成，标记为可重试的错误状态
          final failed = task.copyWith(
            status: TaskStatus.error,
            error: '上次绘图时应用已关闭，请点击重试',
            finishedAt: DateTime.now().millisecondsSinceEpoch,
          );
          await db.putTask(failed);
          recoveredTasks.add(failed);
        }
      } else {
        recoveredTasks.add(task);
      }
    }

    state = state.copyWith(
      tasks: recoveredTasks,
      collections: collections,
      initialized: true,
    );

    // 自动恢复未完成的异步队列任务（fal.ai / sub2api-async / 自定义异步）
    for (final asyncTask in resumableAsyncTasks) {
      unawaited(_resumeAsyncTask(asyncTask));
    }
    await _syncKeepAlive();
  }

  void setSearchQuery(String query) {
    state = state.copyWith(searchQuery: query);
  }

  void setFilterMode(String mode) {
    state = state.copyWith(filterMode: mode);
  }

  void setGalleryFilter(GalleryFilter filter) {
    state = state.copyWith(galleryFilter: filter);
  }

  void resetGalleryFilter() {
    state = state.copyWith(galleryFilter: const GalleryFilter());
  }

  void setMasonryView(bool enabled) {
    state = state.copyWith(masonryView: enabled);
  }

  Future<void> _syncKeepAlive({String? latestPrompt}) async {
    final settings = ref.read(settingsProvider);
    final keepAlive = ref.read(keepAliveServiceProvider);
    final notif = ref.read(notificationServiceProvider);
    final runningCount = state.runningCount;

    if (latestPrompt != null && latestPrompt.trim().isNotEmpty) {
      _latestBgPrompt = latestPrompt;
    }

    final promptPreview = _latestBgPrompt ?? _firstRunningPrompt();
    final fgsShowingNotification = await keepAlive.syncState(
      runningCount: runningCount,
      completedCount: _bgCompletedCount,
      failedCount: _bgFailedCount,
      isAppInForeground: _isAppInForeground,
      keepAliveEnabled: settings.enableForegroundKeepAlive,
      keepScreenAwake: settings.keepScreenAwakeWhileDrawing,
      latestPromptPreview: promptPreview,
    );

    if (_isAppInForeground) {
      return;
    }

    if (runningCount > 0) {
      if (fgsShowingNotification) {
        // 前台保活服务已接管唯一一条顶部进度通知，清理可能存在的其他通知避免重复
        await notif.clearDeliveredNotifications();
      } else {
        await notif.showBackgroundProgressSummary(
          runningCount: runningCount,
          completedCount: _bgCompletedCount,
          failedCount: _bgFailedCount,
          policy: settings.notificationPolicy,
          latestPrompt: promptPreview,
          elapsedText: keepAlive.currentElapsedLabel(),
        );
      }
      return;
    }

    if (_bgCompletedCount > 0 || _bgFailedCount > 0) {
      await notif.showBackgroundCompletedSummary(
        completedCount: _bgCompletedCount,
        failedCount: _bgFailedCount,
        policy: settings.notificationPolicy,
        latestTaskId: _latestBgTaskId,
        latestPrompt: _latestBgPrompt,
        latestPreviewImagePath: _latestBgPreviewPath,
        latestError: _latestBgError,
      );
    }
  }

  void stopBatch() {
    _batchCancelled = true;
    state = state.copyWith(clearBatchProgress: true);
  }

  /// 提交单条或批量提示词绘图任务，返回创建的任务 ID 列表
  Future<List<String>> submitFromComposer() async {
    final composer = ref.read(composerProvider);
    final settings = ref.read(settingsProvider);
    final profile = (composer.tempProfileId != null
            ? settings.profileById(composer.tempProfileId)
            : null) ??
        settings.activeProfile;
    final overrideModel = composer.tempModel;
    final rawPrompt = composer.prompt.trim();

    if (rawPrompt.isEmpty) {
      throw const FormatException('请输入提示词');
    }
    if (profile.provider != BuiltInProviders.fal && profile.baseUrl.trim().isEmpty) {
      throw const FormatException('请先在设置中配置 API Base URL');
    }

    final prompts = settings.batchPromptEnabled
        ? ImageUtils.splitBatchPrompts(rawPrompt)
        : [rawPrompt];

    final inputDrafts = List<InputImageDraft>.from(composer.inputImages);
    final excludedAutoSave = Set<String>.from(composer.excludedAutoSaveLibraryIds);
    final params = composer.params;

    if (settings.clearInputAfterSubmit) {
      ref.read(composerProvider.notifier).clearAfterSubmit();
    } else if (composer.hasTempProfile) {
      ref.read(composerProvider.notifier).clearTempProfile();
    }

    final taskIds = <String>[];
    if (prompts.length == 1) {
      final id = await submitSingleTask(
        prompt: prompts.first,
        params: params,
        profile: profile,
        overrideModel: overrideModel,
        inputDrafts: inputDrafts,
        excludedAutoSaveLibraryIds: excludedAutoSave,
      );
      taskIds.add(id);
      return taskIds;
    }

    // 批量提交：支持排队逐条 / 并发上限 / 全部并发，并实时跟踪进度与支持停止剩余批次
    _batchCancelled = false;
    final maxConc = !settings.batchConcurrent
        ? 1
        : (settings.batchConcurrencyLimited
            ? settings.batchConcurrency.clamp(1, prompts.length)
            : prompts.length);
    state = state.copyWith(
      batchProgress: BatchProgress(total: prompts.length, started: 0, finished: 0),
    );
    var index = 0;
    Future<void> worker() async {
      while (index < prompts.length && !_batchCancelled) {
        final current = prompts[index++];
        state = state.copyWith(
          batchProgress: state.batchProgress?.copyWith(
            started: (state.batchProgress?.started ?? 0) + 1,
          ),
        );
        final id = await submitSingleTask(
          prompt: current,
          params: params,
          profile: profile,
          overrideModel: overrideModel,
          inputDrafts: inputDrafts,
          excludedAutoSaveLibraryIds: excludedAutoSave,
          awaitCompletion: true,
        );
        taskIds.add(id);
        state = state.copyWith(
          batchProgress: state.batchProgress?.copyWith(
            finished: (state.batchProgress?.finished ?? 0) + 1,
          ),
        );
      }
    }

    unawaited(
      Future.wait(List.generate(maxConc.clamp(1, prompts.length), (_) => worker()))
          .whenComplete(() {
        state = state.copyWith(clearBatchProgress: true);
      }),
    );
    return taskIds;
  }

  Future<String> submitSingleTask({
    required String prompt,
    required TaskParams params,
    required ApiProfile profile,
    String? overrideModel,
    List<InputImageDraft> inputDrafts = const [],
    Set<String> excludedAutoSaveLibraryIds = const {},
    String? agentConversationId,
    String? agentRoundId,
    bool awaitCompletion = false,
  }) async {
    final imageStore = ref.read(imageStoreProvider);
    final db = ref.read(localDatabaseProvider);
    final now = DateTime.now().millisecondsSinceEpoch;
    final taskId = _uuid.v4();
    final model = overrideModel ?? profile.activeModel;

    // 若存在遮罩，优先把带遮罩的参考图排到第一位，并同步重映射提示词中的 @图N 编号
    final prevIds = inputDrafts.map((d) => d.id).toList();
    final orderedDrafts = List<InputImageDraft>.from(inputDrafts);
    final maskIdx = orderedDrafts.indexWhere((d) => d.maskPngBytes != null);
    if (maskIdx > 0) {
      final target = orderedDrafts.removeAt(maskIdx);
      orderedDrafts.insert(0, target);
    }
    final nextIds = orderedDrafts.map((d) => d.id).toList();
    final remappedPrompt = maskIdx > 0
        ? PromptImageMentions.remapForOrder(prompt, prevIds, nextIds)
        : prompt;
    var apiPrompt =
        PromptImageMentions.replaceForApi(remappedPrompt, orderedDrafts.length);
    final roleBlock = ReferenceImageRole.formatRolesForPrompt(
      orderedDrafts.map((d) => (role: d.role, note: d.roleNote)).toList(),
    );
    if (roleBlock.isNotEmpty) {
      apiPrompt = '$apiPrompt\n\n$roleBlock';
    }
    final commentBlock = ImageComment.formatCommentsForPrompt(
      orderedDrafts.map((d) => d.comments).toList(),
    );
    if (commentBlock.isNotEmpty) {
      apiPrompt = '$apiPrompt\n\n$commentBlock';
    }
    final settings = ref.read(settingsProvider);
    if (!settings.allowPromptRewrite) {
      apiPrompt = '${TransparentImageProcessor.promptRewriteGuardPrefix}\n$apiPrompt';
    }

    final inputImageIds = <String>[];
    for (final d in orderedDrafts) {
      inputImageIds.add(await imageStore.saveBytes(d.bytes, mimeType: d.mimeType));
    }

    Uint8List? maskPngBytes;
    String? maskImageId;
    InpaintCropRect? inpaintCropRect;
    Uint8List? markupPngBytes;
    String? markupImageId;
    if (orderedDrafts.isNotEmpty) {
      maskPngBytes = orderedDrafts.first.maskPngBytes;
      if (maskPngBytes != null) {
        maskImageId = await imageStore.saveBytes(maskPngBytes, mimeType: 'image/png');
        final rect = orderedDrafts.first.inpaintCropRect;
        if (rect != null && rect.isValid) {
          inpaintCropRect = rect;
        }
      }
      markupPngBytes = orderedDrafts.first.markupPngBytes;
      if (markupPngBytes != null) {
        markupImageId = await imageStore.saveBytes(markupPngBytes, mimeType: 'image/png');
      }
    }

    // 若在收藏夹筛选页新建任务且开启自动归类，自动归入当前收藏夹
    final initialCollections = <String>[];
    if (settings.saveTasksToActiveFavoriteCollection &&
        state.filterMode.startsWith('col:')) {
      final colId = state.filterMode.substring(4);
      if (state.collections.any((c) => c.id == colId)) {
        initialCollections.add(colId);
      }
    }

    final hasNonDefaultRole = orderedDrafts.any(
      (d) => d.role != ReferenceImageRole.general || (d.roleNote?.trim().isNotEmpty ?? false),
    );
    final assetsState = ref.read(referenceAssetsProvider);
    final refLibIds = <String>[];
    for (final d in orderedDrafts) {
      final lid = d.sourceLibraryId;
      if (lid != null && lid.isNotEmpty && !refLibIds.contains(lid)) {
        refLibIds.add(lid);
      }
    }
    // 自动存入规则：仅当引用中恰好有 1 个开启了「自动存入」的资料库时自动存入；
    // 多个资料库均开启自动存入时不自动存入，交由用户在任务卡片手动勾选目标库
    final resolvedAutoLibs = assetsState.resolveAutoSaveLibraryIds(refLibIds);
    final autoSaveLibIds = [
      for (final lid in resolvedAutoLibs)
        if (!excludedAutoSaveLibraryIds.contains(lid)) lid,
    ];
    final task = TaskRecord(
      id: taskId,
      prompt: remappedPrompt,
      params: params,
      status: TaskStatus.running,
      createdAt: now,
      startedAt: now,
      apiProfileId: profile.id,
      apiProfileName: profile.name,
      apiProvider: profile.provider,
      apiModel: model,
      apiMode: profile.apiMode.name,
      inputImageIds: inputImageIds,
      inputImageRoles: hasNonDefaultRole
          ? orderedDrafts.map((d) => d.role.name).toList()
          : const [],
      inputImageRoleNotes: hasNonDefaultRole
          ? orderedDrafts.map((d) => d.roleNote ?? '').toList()
          : const [],
      referencedLibraryIds: refLibIds,
      autoSaveLibraryIds: autoSaveLibIds,
      maskImageId: maskImageId,
      markupImageId: markupImageId,
      inpaintCropRect: inpaintCropRect,
      favorite: initialCollections.isNotEmpty,
      favoriteCollectionIds: initialCollections,
      agentConversationId: agentConversationId,
      agentRoundId: agentRoundId,
    );

    await db.putTask(task);
    state = state.copyWith(tasks: [task, ...state.tasks]);
    await _syncKeepAlive(latestPrompt: prompt);

    final runFuture = _executeTask(
      task: task,
      apiPrompt: apiPrompt,
      profile: profile,
      model: model,
      inputImages: orderedDrafts
          .map((d) => (bytes: d.bytes, mimeType: d.mimeType))
          .toList(),
      inputDraftsMeta: orderedDrafts
          .map((d) => (sourceLibraryId: d.sourceLibraryId, sourceAssetId: d.sourceAssetId))
          .toList(),
      maskPngBytes: maskPngBytes,
      markupPngBytes: markupPngBytes,
    );

    if (awaitCompletion) {
      await runFuture;
    } else {
      unawaited(runFuture);
    }
    return taskId;
  }

  void _setRetryHint(String taskId, String? hint) {
    final current = state.retryHints;
    if (hint == null) {
      if (!current.containsKey(taskId)) return;
      final next = Map<String, String>.from(current)..remove(taskId);
      state = state.copyWith(retryHints: next);
    } else {
      if (current[taskId] == hint) return;
      state = state.copyWith(retryHints: {...current, taskId: hint});
    }
  }

  Future<void> _executeTask({
    required TaskRecord task,
    required String apiPrompt,
    required ApiProfile profile,
    required String model,
    required List<({Uint8List bytes, String mimeType})> inputImages,
    List<({String? sourceLibraryId, String? sourceAssetId})> inputDraftsMeta =
        const [],
    Uint8List? maskPngBytes,
    Uint8List? markupPngBytes,
  }) async {
    final cancelToken = CancelToken();
    _activeCancels[task.id] = cancelToken;
    final settings = ref.read(settingsProvider);
    final imageStore = ref.read(imageStoreProvider);
    final startedAt = task.startedAt ?? DateTime.now().millisecondsSinceEpoch;
    final maxAutoRetries = settings.networkAutoRetryCount;
    var retriedCount = 0;

    try {
      // 若开启「局部裁剪重绘」：仅在本地切出裁剪框内的子图与子遮罩发送给图床/AI 接口，框外原图绝不离开本机
      var effectiveInputImages = inputImages;
      var effectiveMaskBytes = maskPngBytes;
      var croppedPrimaryInput = false;
      final cropRect = task.inpaintCropRect;
      if (cropRect != null &&
          cropRect.isValid &&
          maskPngBytes != null &&
          inputImages.isNotEmpty) {
        final cropped = await compute(
          InpaintCropProcessor.cropImageAndMask,
          <String, dynamic>{
            'baseImageBytes': inputImages.first.bytes,
            'maskPngBytes': maskPngBytes,
            'cropRect': cropRect.toJson(),
          },
        );
        effectiveInputImages = [
          (bytes: cropped.croppedImagePng, mimeType: 'image/png'),
          ...inputImages.skip(1),
        ];
        effectiveMaskBytes = cropped.croppedMaskPng;
        croppedPrimaryInput = true;
      }

      // 如果启用了图床，自动将参考图（与遮罩图）上传获取公网直链，并支持网络错误自动重试、同图去重与 R2 风格库直链复用
      final inputImageUrls = <String?>[];
      String? maskImageUrl;
      if (settings.isImageHostConfigured) {
        final hostService = ref.read(imageHostServiceProvider);
        final assetsState = ref.read(referenceAssetsProvider);
        final batchDedupUrls = <String, String>{};
        for (var i = 0; i < effectiveInputImages.length; i++) {
          final img = effectiveInputImages[i];
          final hash = ImageUtils.sha256Hex(img.bytes);
          final cachedInTask = batchDedupUrls[hash];
          if (cachedInTask != null) {
            inputImageUrls.add(cachedInTask);
            continue;
          }
          final skipLibraryReuse = croppedPrimaryInput && i == 0;
          final meta = (!skipLibraryReuse && i < inputDraftsMeta.length)
              ? inputDraftsMeta[i]
              : null;
          final libSyncedId = skipLibraryReuse
              ? null
              : assetsState.findSyncedLibraryImageId(
                  sha256Hex: hash,
                  sourceAssetId: meta?.sourceAssetId,
                );
          final isInStyleLibrary = !skipLibraryReuse &&
              (libSyncedId != null ||
                  (meta?.sourceLibraryId?.isNotEmpty ?? false) ||
                  (meta?.sourceAssetId?.isNotEmpty ?? false));
          final url = await NetworkRetryHelper.runWithRetry(
            (_) => hostService.uploadImage(
              config: settings.imageHost,
              bytes: img.bytes,
              mimeType: img.mimeType,
              cloudSync: settings.cloudSync,
              checkSyncedLibraryFirst: isInStyleLibrary,
              syncedLibraryImageId: libSyncedId,
              cancelToken: cancelToken,
            ),
            maxRetries: maxAutoRetries,
            cancelToken: cancelToken,
            onRetry: (retryIdx, limit, _) {
              retriedCount = retryIdx;
              _setRetryHint(task.id, '上传参考图网络波动，重试 $retryIdx/$limit…');
            },
          );
          batchDedupUrls[hash] = url;
          inputImageUrls.add(url);
        }
        if (effectiveMaskBytes != null) {
          maskImageUrl = await NetworkRetryHelper.runWithRetry(
            (_) => hostService.uploadImage(
              config: settings.imageHost,
              bytes: effectiveMaskBytes!,
              mimeType: 'image/png',
              cloudSync: settings.cloudSync,
              cancelToken: cancelToken,
            ),
            maxRetries: maxAutoRetries,
            cancelToken: cancelToken,
            onRetry: (retryIdx, limit, _) {
              retriedCount = retryIdx;
              _setRetryHint(task.id, '上传遮罩网络波动，重试 $retryIdx/$limit…');
            },
          );
        }
        _setRetryHint(task.id, null);
      }

      // 若已提交为远端异步任务后在轮询期断网，自动重试直接恢复轮询而不重复扣费提交
      AsyncJobInfo? enqueuedJob;
      final result = await NetworkRetryHelper.runWithRetry<GenerateImageResult>(
        (_) {
          if (enqueuedJob != null) {
            return ProviderRegistry.resumeAsyncJob(
              job: enqueuedJob!,
              profile: profile,
              settings: settings,
              outputFormat: task.params.outputFormat,
              cancelToken: cancelToken,
            );
          }
          return ProviderRegistry.generateImage(
            GenerateImageRequest(
              profile: profile,
              model: model,
              prompt: apiPrompt,
              params: task.params,
              inputImages: effectiveInputImages,
              inputImageUrls: inputImageUrls,
              maskPngBytes: effectiveMaskBytes,
              maskImageUrl: maskImageUrl,
              markupPngBytes: markupPngBytes,
              preferHostedUrls: settings.imageHost.preferUrlOverBase64,
              allowPromptRewrite: settings.allowPromptRewrite,
              imagePromptHints: settings.imagePromptHints,
              cancelToken: cancelToken,
              onPartialImage: (bytes, mime) async {
                final partialId = await imageStore.saveBytes(bytes, mimeType: mime);
                await _updateTask(
                  task.id,
                  (cur) => cur.copyWith(
                    partialPreviewImageId: partialId,
                    streamPartialImageIds: [
                      ...cur.streamPartialImageIds.where((e) => e != partialId),
                      partialId,
                    ],
                  ),
                );
              },
              onAsyncJobEnqueued: (job) async {
                enqueuedJob = job;
                await _updateTask(
                  task.id,
                  (cur) => cur.copyWith(asyncJob: job),
                );
              },
            ),
            settings,
          );
        },
        maxRetries: maxAutoRetries,
        cancelToken: cancelToken,
        onRetry: (retryIdx, limit, _) {
          retriedCount = retryIdx;
          _setRetryHint(task.id, '网络波动，自动重试 $retryIdx/$limit…');
        },
      );

      await _finishTaskSuccess(task.id, startedAt, result);
    } on DioException catch (e) {
      final retrySuffix = retriedCount > 0 ? '（已自动重试 $retriedCount 次）' : '';
      final msg = CancelToken.isCancel(e)
          ? '已取消生成'
          : (e.type == DioExceptionType.connectionTimeout ||
                  e.type == DioExceptionType.receiveTimeout)
              ? '请求超时$retrySuffix，请检查网络或适当调大配置中的超时时间'
              : '网络请求失败$retrySuffix：${e.message ?? e.type.name}';
      await _finishTaskError(task.id, startedAt, msg, null, notify: !CancelToken.isCancel(e));
    } on ProviderApiException catch (e) {
      final retrySuffix = retriedCount > 0 ? '（已自动重试 $retriedCount 次）' : '';
      await _finishTaskError(task.id, startedAt, '${e.message}$retrySuffix', e.rawPayload);
    } catch (e) {
      final retrySuffix = retriedCount > 0 ? '（已自动重试 $retriedCount 次）' : '';
      await _finishTaskError(task.id, startedAt, '$e$retrySuffix', null);
    } finally {
      _setRetryHint(task.id, null);
      _activeCancels.remove(task.id);
      await _syncKeepAlive();
    }
  }

  Future<void> _resumeAsyncTask(TaskRecord task) async {
    final job = task.asyncJob;
    if (job == null) return;
    final settings = ref.read(settingsProvider);
    final profile = settings.profileById(job.profileId ?? task.apiProfileId) ??
        settings.activeProfile;
    final cancelToken = CancelToken();
    _activeCancels[task.id] = cancelToken;
    final startedAt = task.startedAt ?? task.createdAt;
    var retriedCount = 0;

    try {
      final result = await NetworkRetryHelper.runWithRetry(
        (_) => ProviderRegistry.resumeAsyncJob(
          job: job,
          profile: profile,
          settings: settings,
          outputFormat: task.params.outputFormat,
          cancelToken: cancelToken,
        ),
        maxRetries: settings.networkAutoRetryCount,
        cancelToken: cancelToken,
        onRetry: (retryIdx, limit, _) {
          retriedCount = retryIdx;
          _setRetryHint(task.id, '网络波动，自动重试 $retryIdx/$limit…');
        },
      );
      await _finishTaskSuccess(task.id, startedAt, result);
    } catch (e) {
      final retrySuffix = retriedCount > 0 ? '（已自动重试 $retriedCount 次）' : '';
      await _finishTaskError(task.id, startedAt, '恢复异步任务失败$retrySuffix：$e', null);
    } finally {
      _setRetryHint(task.id, null);
      _activeCancels.remove(task.id);
      await _syncKeepAlive();
    }
  }

  Future<void> _finishTaskSuccess(
    String taskId,
    int startedAt,
    GenerateImageResult result,
  ) async {
    final imageStore = ref.read(imageStoreProvider);
    final settings = ref.read(settingsProvider);
    final now = DateTime.now().millisecondsSinceEpoch;
    final elapsedMs = (now - startedAt).clamp(0, 86400000);

    final outputIds = <String>[];
    final transparentOriginals = <String>[];
    final dimsMap = <String, ImageDimensions>{};
    final revised = <String?>[];
    String? firstPath;

    final currentTask = state.tasks.where((t) => t.id == taskId).firstOrNull;
    final taskProfile = settings.profileById(currentTask?.apiProfileId) ?? settings.activeProfile;
    final taskCaps = ModelCatalog.capabilitiesFor(
      taskProfile,
      currentTask?.apiModel,
      settings.customProviderById(taskProfile.provider),
    );
    final useLocalCutout = currentTask != null &&
        currentTask.params.transparentOutput &&
        (taskProfile.transparentBackgroundMethod == 'local' ||
            !taskCaps.supportsBackground);

    // 若本次任务启用了局部裁剪重绘，预加载本机完整原图与完整遮罩用于成图后本地羽化无损回贴
    Uint8List? stitchOrigBytes;
    Uint8List? stitchMaskBytes;
    final stitchCropRect = currentTask?.inpaintCropRect;
    if (stitchCropRect != null &&
        stitchCropRect.isValid &&
        currentTask != null &&
        currentTask.inputImageIds.isNotEmpty &&
        currentTask.maskImageId != null) {
      stitchOrigBytes = await imageStore.readBytes(currentTask.inputImageIds.first);
      stitchMaskBytes = await imageStore.readBytes(currentTask.maskImageId!);
    }

    for (final img in result.images) {
      var bytes = img.bytes;
      var mime = img.mimeType;
      if (stitchOrigBytes != null &&
          stitchMaskBytes != null &&
          stitchCropRect != null &&
          !mime.contains('svg') &&
          !mime.contains('gif')) {
        bytes = await compute(
          InpaintCropProcessor.stitchGeneratedPatch,
          <String, dynamic>{
            'fullOriginalBytes': stitchOrigBytes,
            'fullMaskPngBytes': stitchMaskBytes,
            'generatedPatchBytes': bytes,
            'cropRect': stitchCropRect.toJson(),
          },
        );
        mime = 'image/png';
      }
      if (useLocalCutout && !mime.contains('svg') && !mime.contains('gif')) {
        // 保存本地去背前的原图，便于详情页随时对照或下载原图
        final origId = await imageStore.saveBytes(bytes, mimeType: mime);
        transparentOriginals.add(origId);
        bytes = TransparentImageProcessor.removeBackgroundToPng(bytes);
        mime = 'image/png';
      }
      final id = await imageStore.saveBytes(bytes, mimeType: mime);
      outputIds.add(id);
      revised.add(img.revisedPrompt);
      final dims = ImageUtils.decodeDimensions(bytes, mimeType: mime);
      if (dims != null) {
        dimsMap[id] = ImageDimensions(dims.width, dims.height);
      }
      final filePath = await imageStore.getFilePath(id);
      firstPath ??= filePath;

      if (settings.autoSaveToGallery && filePath != null && !filePath.endsWith('.svg')) {
        try {
          await GallerySaverService.saveImage(filePath, album: 'AIDrawPlayground');
        } catch (_) {}
      }
    }

    final oldPartials = currentTask?.streamPartialImageIds ?? const <String>[];
    TaskRecord? updatedTask;
    await _updateTask(taskId, (cur) {
      updatedTask = cur.copyWith(
        status: TaskStatus.done,
        finishedAt: now,
        elapsedMs: elapsedMs,
        outputImageIds: outputIds,
        transparentOriginalImages: transparentOriginals,
        streamPartialImageIds: const [],
        rawImageUrls: result.rawImageUrls,
        remoteOutputs: result.remoteOutputs,
        rawResponsePayload: result.rawResponsePayload,
        imageDimensions: dimsMap,
        revisedPrompts: revised,
        actualParams: result.actualParams,
        searchSources: result.searchSources,
        clearPartialPreview: true,
        clearAsyncJob: true,
        clearError: true,
      );
      return updatedTask!;
    });

    if (oldPartials.isNotEmpty) {
      final stillUsed = await _collectAllReferencedIds(state.tasks);
      await imageStore.deleteIfUnreferenced(oldPartials, stillUsed);
    }

    // 若引用了开启「自动存入资产库」的角色/风格库，将生成图自动存入用户选定的目标库
    if (updatedTask != null &&
        updatedTask!.autoSaveLibraryIds.isNotEmpty &&
        outputIds.isNotEmpty) {
      try {
        await ref.read(referenceAssetsProvider.notifier).saveGeneratedOutputsToLibraries(
              libraryIds: updatedTask!.autoSaveLibraryIds,
              outputImageIds: outputIds,
              prompt: updatedTask!.prompt,
            );
      } catch (_) {}
    }

    if (updatedTask != null && !_isAppInForeground) {
      _bgCompletedCount++;
      _latestBgTaskId = taskId;
      _latestBgPrompt = updatedTask!.prompt;
      _latestBgPreviewPath = firstPath;
    }
  }

  Future<void> _finishTaskError(
    String taskId,
    int startedAt,
    String error,
    String? rawPayload, {
    bool notify = true,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final elapsedMs = (now - startedAt).clamp(0, 86400000);
    TaskRecord? updatedTask;

    await _updateTask(taskId, (cur) {
      updatedTask = cur.copyWith(
        status: TaskStatus.error,
        finishedAt: now,
        elapsedMs: elapsedMs,
        error: error,
        rawErrorPayload: rawPayload,
        clearAsyncJob: true,
      );
      return updatedTask!;
    });

    if (notify && updatedTask != null && !_isAppInForeground) {
      _bgFailedCount++;
      _latestBgTaskId = taskId;
      _latestBgError = error;
    }
  }

  Future<void> cancelTask(String taskId) async {
    final token = _activeCancels[taskId];
    if (token != null && !token.isCancelled) {
      token.cancel('用户取消');
    } else {
      await _updateTask(
        taskId,
        (cur) => cur.copyWith(
          status: TaskStatus.error,
          error: '已取消生成',
          finishedAt: DateTime.now().millisecondsSinceEpoch,
          clearAsyncJob: true,
        ),
      );
      await _syncKeepAlive();
    }
  }

  Future<String> retryTask(TaskRecord task) async {
    final settings = ref.read(settingsProvider);
    final imageStore = ref.read(imageStoreProvider);
    final profile = settings.profileById(task.apiProfileId) ?? settings.activeProfile;

    final drafts = <InputImageDraft>[];
    for (var i = 0; i < task.inputImageIds.length; i++) {
      final id = task.inputImageIds[i];
      final bytes = await imageStore.readBytes(id);
      if (bytes == null) continue;
      Uint8List? mask;
      Uint8List? markup;
      if (i == 0 && task.maskImageId != null) {
        mask = await imageStore.readBytes(task.maskImageId!);
      }
      if (i == 0 && task.markupImageId != null) {
        markup = await imageStore.readBytes(task.markupImageId!);
      }
      final role = i < task.inputImageRoles.length
          ? ReferenceImageRole.fromString(task.inputImageRoles[i])
          : ReferenceImageRole.general;
      final roleNote =
          i < task.inputImageRoleNotes.length && task.inputImageRoleNotes[i].isNotEmpty
              ? task.inputImageRoleNotes[i]
              : null;
      drafts.add(
        InputImageDraft(
          id: id,
          bytes: bytes,
          mimeType: ImageUtils.detectMimeFromBytes(bytes),
          maskPngBytes: mask,
          inpaintCropRect: i == 0 ? task.inpaintCropRect : null,
          markupPngBytes: markup,
          role: role,
          roleNote: roleNote,
        ),
      );
    }

    final shouldOverwrite = settings.retryMode == RetryMode.overwriteAll ||
        (settings.retryMode == RetryMode.overwriteFailed &&
            task.status == TaskStatus.error);
    if (shouldOverwrite) {
      await deleteTask(task.id);
    }

    return submitSingleTask(
      prompt: task.prompt,
      params: task.params,
      profile: profile,
      overrideModel: task.apiModel,
      inputDrafts: drafts,
    );
  }

  Future<void> toggleFavorite(String taskId) async {
    await _updateTask(taskId, (cur) => cur.copyWith(favorite: !cur.favorite));
  }

  Future<void> toggleTaskCollection(String taskId, String collectionId) async {
    await _updateTask(taskId, (cur) {
      final ids = [...cur.favoriteCollectionIds];
      if (ids.contains(collectionId)) {
        ids.remove(collectionId);
      } else {
        ids.add(collectionId);
      }
      return cur.copyWith(
        favoriteCollectionIds: ids,
        favorite: ids.isNotEmpty ? true : cur.favorite,
      );
    });
  }

  Future<void> addTasksToCollectionBatch(
    List<String> taskIds,
    String collectionId,
  ) async {
    for (final id in taskIds) {
      await _updateTask(id, (cur) {
        final ids = {...cur.favoriteCollectionIds, collectionId}.toList();
        return cur.copyWith(favoriteCollectionIds: ids, favorite: true);
      });
    }
  }

  Future<void> createCollection(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final col = FavoriteCollection(
      id: _uuid.v4(),
      name: trimmed,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    await ref.read(localDatabaseProvider).putFavoriteCollection(col);
    state = state.copyWith(collections: [...state.collections, col]);
  }

  Future<void> renameCollection(String id, String nextName) async {
    final trimmed = nextName.trim();
    if (trimmed.isEmpty) return;
    FavoriteCollection? updated;
    final nextCols = state.collections.map((c) {
      if (c.id != id) return c;
      updated = FavoriteCollection(
        id: c.id,
        name: trimmed,
        createdAt: c.createdAt,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      return updated!;
    }).toList();
    if (updated != null) {
      await ref.read(localDatabaseProvider).putFavoriteCollection(updated!);
      state = state.copyWith(collections: nextCols);
    }
  }

  Future<void> deleteCollection(String id) async {
    await ref.read(localDatabaseProvider).deleteFavoriteCollection(id);
    await ref.read(cloudSyncServiceProvider).recordTombstone('col', id);
    final nextCols = state.collections.where((c) => c.id != id).toList();
    final nextFilter = state.filterMode == 'col:$id' ? 'all' : state.filterMode;
    state = state.copyWith(collections: nextCols, filterMode: nextFilter);
  }

  /// 删除任务中的单张输出图（若为唯一一张则改为删除整个任务）
  Future<void> deleteSingleOutputImage(String taskId, String imageId) async {
    final target = state.tasks.where((t) => t.id == taskId).firstOrNull;
    if (target == null) return;
    if (target.outputImageIds.length <= 1) {
      await deleteTask(taskId);
      return;
    }
    final nextOutputs = target.outputImageIds.where((e) => e != imageId).toList();
    final nextDims = Map<String, ImageDimensions>.from(target.imageDimensions)
      ..remove(imageId);
    await _updateTask(
      taskId,
      (cur) => cur.copyWith(
        outputImageIds: nextOutputs,
        imageDimensions: nextDims,
      ),
    );
    final stillUsed = await _collectAllReferencedIds(state.tasks);
    await ref.read(imageStoreProvider).deleteIfUnreferenced([imageId], stillUsed);
  }

  /// 单独重试下载任务中下载失败的远端图片
  Future<void> retryRemoteOutputDownload(String taskId, int requestIndex) async {
    final target = state.tasks.where((t) => t.id == taskId).firstOrNull;
    if (target == null) return;
    final remote = target.remoteOutputs
        .where((r) => r.requestIndex == requestIndex)
        .firstOrNull;
    if (remote == null) return;

    final imageStore = ref.read(imageStoreProvider);
    final downloaded = await ProviderHttpHelper.downloadImageFromUrl(remote.url);
    var outBytes = downloaded.bytes;
    var outMime = downloaded.mimeType;
    final cropRect = target.inpaintCropRect;
    if (cropRect != null &&
        cropRect.isValid &&
        target.inputImageIds.isNotEmpty &&
        target.maskImageId != null &&
        !outMime.contains('svg') &&
        !outMime.contains('gif')) {
      final origBytes = await imageStore.readBytes(target.inputImageIds.first);
      final maskBytes = await imageStore.readBytes(target.maskImageId!);
      if (origBytes != null && maskBytes != null) {
        outBytes = await compute(
          InpaintCropProcessor.stitchGeneratedPatch,
          <String, dynamic>{
            'fullOriginalBytes': origBytes,
            'fullMaskPngBytes': maskBytes,
            'generatedPatchBytes': outBytes,
            'cropRect': cropRect.toJson(),
          },
        );
        outMime = 'image/png';
      }
    }
    final id = await imageStore.saveBytes(
      outBytes,
      mimeType: outMime,
    );
    final dims = ImageUtils.decodeDimensions(
      outBytes,
      mimeType: outMime,
    );
    final nextDims = Map<String, ImageDimensions>.from(target.imageDimensions);
    if (dims != null) {
      nextDims[id] = ImageDimensions(dims.width, dims.height);
    }
    final nextRemotes = target.remoteOutputs
        .where((r) => r.requestIndex != requestIndex)
        .toList();
    await _updateTask(
      taskId,
      (cur) => cur.copyWith(
        outputImageIds: [...cur.outputImageIds, id],
        imageDimensions: nextDims,
        revisedPrompts: [...cur.revisedPrompts, remote.revisedPrompt],
        remoteOutputs: nextRemotes,
      ),
    );
  }

  /// 一键清理指定的失败任务列表
  Future<int> clearFailedTasks(List<String> failedTaskIds) async {
    var count = 0;
    for (final id in failedTaskIds) {
      await deleteTask(id);
      count++;
    }
    return count;
  }

  /// 按勾选项清空本机数据（配置 / 任务与图片；仅回收不再被资产库引用的图片，绝不误删风格/角色资产库原图）
  Future<void> clearLocalData({
    required bool clearConfig,
    required bool clearTasks,
  }) async {
    final db = ref.read(localDatabaseProvider);
    if (clearTasks) {
      for (final token in _activeCancels.values) {
        if (!token.isCancelled) token.cancel('已清空本机数据');
      }
      _activeCancels.clear();
      _batchCancelled = true;
      await db.clearTasksAndConversations();

      // 保留所有资产库（包括尚未加载到内存的持久化记录）引用的图片，仅删除孤立任务/对话图片
      final preservedAssetIds = await _collectPersistedAssetImageIds();
      final imageStore = ref.read(imageStoreProvider);
      if (preservedAssetIds.isEmpty) {
        await imageStore.clearAllImages();
      } else {
        final allStoredIds = await imageStore.listImageIds();
        await imageStore.deleteIfUnreferenced(allStoredIds, preservedAssetIds);
      }
      state = const TasksState(initialized: true);
      await _syncKeepAlive();
    }
    if (clearConfig) {
      await db.resetSettingsToDefaults();
      await ref.read(settingsProvider.notifier).load();
    }
  }

  Future<void> deleteTasksBatch(List<String> taskIds) async {
    for (final id in taskIds) {
      await deleteTask(id);
    }
  }

  Future<void> deleteTask(String taskId) async {
    _activeCancels[taskId]?.cancel('已删除');
    _activeCancels.remove(taskId);
    final target = state.tasks.where((t) => t.id == taskId).firstOrNull;
    await ref.read(localDatabaseProvider).deleteTask(taskId);
    await ref.read(cloudSyncServiceProvider).recordTombstone('task', taskId);
    final remaining = state.tasks.where((t) => t.id != taskId).toList();
    state = state.copyWith(tasks: remaining);

    if (target != null) {
      final candidates = <String>{
        ...target.outputImageIds,
        ...target.transparentOriginalImages,
        ...target.streamPartialImageIds,
        ...target.inputImageIds,
        if (target.maskImageId != null) target.maskImageId!,
        if (target.markupImageId != null) target.markupImageId!,
        if (target.partialPreviewImageId != null) target.partialPreviewImageId!,
      };
      final stillUsed = await _collectAllReferencedIds(remaining);
      await ref.read(imageStoreProvider).deleteIfUnreferenced(candidates, stillUsed);
    }
    await _syncKeepAlive();
  }

  Future<Set<String>> _collectPersistedAssetImageIds() async {
    final ids = <String>{
      ...ref.read(referenceAssetsProvider).referencedImageIds,
    };
    final db = ref.read(localDatabaseProvider);
    try {
      final raw = await db.getKv('reference_assets_v1');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final entry in decoded) {
            if (entry is Map) {
              final imgId = entry['imageId'];
              if (imgId is String && imgId.isNotEmpty) ids.add(imgId);
            }
          }
        }
      }
    } catch (_) {}
    // 纳入回收站中资产引用的图片，防止误删图片在恢复前被 GC 清理
    try {
      final rawTrash = await db.getKv('reference_assets_trash_v1');
      if (rawTrash != null && rawTrash.isNotEmpty) {
        final decoded = jsonDecode(rawTrash);
        if (decoded is List) {
          for (final entry in decoded) {
            if (entry is Map) {
              final item = entry['item'];
              if (item is Map) {
                final imgId = item['imageId'];
                if (imgId is String && imgId.isNotEmpty) ids.add(imgId);
              }
            }
          }
        }
      }
    } catch (_) {}
    return ids;
  }

  Future<Set<String>> _collectAllReferencedIds(List<TaskRecord> tasks) async {
    final stillUsed = await _collectPersistedAssetImageIds();
    for (final t in tasks) {
      stillUsed.addAll(t.outputImageIds);
      stillUsed.addAll(t.transparentOriginalImages);
      stillUsed.addAll(t.streamPartialImageIds);
      stillUsed.addAll(t.inputImageIds);
      if (t.maskImageId != null) stillUsed.add(t.maskImageId!);
      if (t.markupImageId != null) stillUsed.add(t.markupImageId!);
      if (t.partialPreviewImageId != null) stillUsed.add(t.partialPreviewImageId!);
    }
    // 纳入所有 Agent 对话及历史分支中引用的图片，防止删除生图任务时误删 Agent 对话图片
    try {
      final convs = await ref.read(localDatabaseProvider).loadAgentConversations();
      for (final c in convs) {
        for (final m in c.messages) {
          stillUsed.addAll(m.imageIds);
        }
        for (final branch in c.branches) {
          for (final m in branch) {
            stillUsed.addAll(m.imageIds);
          }
        }
      }
    } catch (_) {}
    return stillUsed;
  }

  Future<void> _updateTask(
    String taskId,
    TaskRecord Function(TaskRecord current) updater,
  ) async {
    TaskRecord? modified;
    final now = DateTime.now().millisecondsSinceEpoch;
    final nextList = state.tasks.map((t) {
      if (t.id != taskId) return t;
      final next = updater(t);
      modified = next.copyWith(
        updatedAt: (next.updatedAt != null && next.updatedAt! > now)
            ? next.updatedAt
            : now,
      );
      return modified!;
    }).toList();
    if (modified != null) {
      state = state.copyWith(tasks: nextList);
      await ref.read(localDatabaseProvider).putTask(modified!);
    }
  }
}

final tasksProvider = NotifierProvider<TasksNotifier, TasksState>(
  TasksNotifier.new,
);
