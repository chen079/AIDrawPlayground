import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';

import '../../domain/app_strings.dart';
import '../../domain/image_utils.dart';
import '../../models/task_models.dart';
import '../../services/app_update_service.dart';
import '../../services/gallery_saver_service.dart';
import '../../services/share_intent_service.dart';
import '../../state/agent_controller.dart';
import '../../state/reference_assets_controller.dart';
import '../../state/services_provider.dart';
import '../../state/tasks_controller.dart';
import '../widgets/app_toast.dart';
import '../widgets/app_update_dialog.dart';
import '../widgets/composer_sheet.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/gallery_filter_sheet.dart';
import '../widgets/masonry_gallery_view.dart';
import '../widgets/task_card.dart';
import 'agent_tab.dart';
import 'collections_overview_sheet.dart';
import 'lightbox_screen.dart';
import 'outpaint_editor_screen.dart';
import 'reference_assets_sheet.dart';
import 'settings_screen.dart';
import 'task_detail_sheet.dart';

/// 极简纯色现代主界面
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with WidgetsBindingObserver {
  int _tabIndex = 0; // 0 = 画廊, 1 = Agent
  bool _showSearch = false;
  bool _selectionMode = false;
  final Set<String> _selectedTaskIds = <String>{};
  final TextEditingController _searchCtrl = TextEditingController();
  StreamSubscription<String>? _notifTapSub;
  StreamSubscription<List<SharedImageItem>>? _shareSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    String? launchTaskId;
    final notifService = ref.read(notificationServiceProvider);
    notifService.isAppInForeground = true;
    try {
      await notifService.init();
      launchTaskId = notifService.consumeLaunchTaskId();
      await notifService.clearDeliveredNotifications();
      if (!GallerySaverService.isDesktop) {
        await ref.read(keepAliveServiceProvider).init();
      }
      await ref.read(imageStoreProvider).warmup();
      await ref.read(settingsProvider.notifier).load();
      await ref.read(composerProvider.notifier).loadPersistedDraft();
      await ref.read(referenceAssetsProvider.notifier).load();
      await ref.read(tasksProvider.notifier).loadAndRecover();
      await ref.read(agentProvider.notifier).load();
    } catch (_) {
      // 忽略测试环境无原生存储通道时的初始化异常
    }

    // 启动时静默检查可选自动云同步与 GitHub 新版本
    final settings = ref.read(settingsProvider);
    if (settings.cloudSync.isConfigured && settings.cloudSync.autoSyncOnStartup) {
      unawaited(_runStartupCloudSync());
    }
    if (settings.autoCheckUpdate) {
      unawaited(_checkStartupUpdate());
    }

    _notifTapSub = notifService.onNotificationTaskTapped.listen((taskId) {
      if (!mounted) return;
      unawaited(ref.read(tasksProvider.notifier).onAppResumed());
      setState(() => _tabIndex = 0);
      TaskDetailSheet.show(context, taskId);
    });

    if (launchTaskId != null && mounted) {
      final taskId = launchTaskId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) TaskDetailSheet.show(context, taskId);
      });
    }

    // 仅移动端：监听从系统相册等应用分享进来的单张/多张/多相册图片
    if (!GallerySaverService.isDesktop) {
      final shareService = ref.read(shareIntentServiceProvider);
      _shareSub = shareService.onSharedImages.listen(_importSharedImages);
      final initialShared = await shareService.initAndConsumeInitial();
      if (initialShared.isNotEmpty) {
        await _importSharedImages(initialShared);
      }
    }
  }

  Future<void> _importSharedImages(List<SharedImageItem> items) async {
    if (items.isEmpty || !mounted) return;
    setState(() => _tabIndex = 0);

    // 统计检测到的相册分布
    final albumCounts = <String, int>{};
    for (final it in items) {
      final name = it.albumName.trim().isNotEmpty ? it.albumName.trim() : '分享导入';
      albumCounts[name] = (albumCounts[name] ?? 0) + 1;
    }
    final albumSummary = albumCounts.entries
        .map((e) => '${e.key} (${e.value}张)')
        .join('、');

    var syncToAlbum = false;
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '收到 ${items.length} 张分享图片',
                      style: Theme.of(ctx)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '识别到相册：$albumSummary',
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                          ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.add_photo_alternate_outlined),
                title: const Text('添加到当前输入框作为参考图'),
                subtitle: const Text('立即用于本次图生图或局部编辑（最多保留 16 张）'),
                onTap: () => Navigator.of(ctx).pop('composer'),
              ),
              ListTile(
                leading: const Icon(Icons.collections_bookmark_outlined),
                title: Text(
                  albumCounts.length > 1
                      ? '按相册名自动分库导入资料库 (${albumCounts.length} 个库)'
                      : '导入到角色 / 风格资料库（${albumCounts.keys.first}）',
                ),
                subtitle: const Text('按相册名称分开管理，可在库内挑选参考图并长期复用'),
                onTap: () => Navigator.of(ctx).pop('library'),
              ),
              CheckboxListTile(
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                controlAffinity: ListTileControlAffinity.leading,
                value: syncToAlbum,
                onChanged: (v) => setModalState(() => syncToAlbum = v ?? false),
                title: const Text(
                  '导入资料库时开启「同步存入对应手机相册」',
                  style: TextStyle(fontSize: 12.5),
                ),
              ),
              const SizedBox(height: 4),
            ],
          ),
        ),
      ),
    );

    if (!mounted) return;
    final shareService = ref.read(shareIntentServiceProvider);
    if (choice == 'library') {
      final summary = await ref
          .read(referenceAssetsProvider.notifier)
          .importGroupedByAlbum(
            items,
            cleanupTempFiles: true,
            syncToAlbum: syncToAlbum,
          );
      if (mounted) {
        final dup = summary.skippedDuplicates > 0
            ? '，跳过 ${summary.skippedDuplicates} 张重复'
            : '';
        AppToast.success(
          context,
          '已按相册导入 ${summary.librariesAffected} 个资产库（${summary.addedCount} 张$dup）',
          actionLabel: '查看',
          onAction: () => ReferenceAssetsSheet.show(context),
        );
      }
      return;
    }

    if (choice == 'composer') {
      final drafts = await shareService.loadDraftsFromItems(items);
      if (drafts.isEmpty || !mounted) return;
      final notifier = ref.read(composerProvider.notifier);
      final before = ref.read(composerProvider).inputImages.length;
      for (final d in drafts) {
        notifier.addInputImage(d);
      }
      final added = ref.read(composerProvider).inputImages.length - before;
      if (added > 0 && mounted) {
        AppToast.success(
          context,
          '已添加 $added 张分享图片作为参考图',
          icon: Icons.add_photo_alternate_outlined,
        );
      }
      return;
    }

    await shareService.cleanupTempFiles(items);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final tasksNotifier = ref.read(tasksProvider.notifier);
    switch (state) {
      case AppLifecycleState.resumed:
        unawaited(tasksNotifier.onAppResumed());
        break;
      case AppLifecycleState.inactive:
        // 下拉系统通知栏或系统弹窗时应用仍可见，不误判为离开 APP
        break;
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        unawaited(tasksNotifier.onAppBackgrounded());
        break;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notifTapSub?.cancel();
    _shareSub?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _createCollectionDialog() async {
    final ctrl = TextEditingController();
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建收藏夹'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: '输入收藏夹名称'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
          FilledButton(
            onPressed: () async {
              await ref.read(tasksProvider.notifier).createCollection(ctrl.text);
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            child: const Text('创建'),
          ),
        ],
      ),
    );
  }

  Future<void> _runStartupCloudSync() async {
    try {
      final cfg = ref.read(settingsProvider).cloudSync;
      final summary = await ref.read(cloudSyncServiceProvider).syncNow(cfg);
      await ref.read(imageStoreProvider).warmup();
      await ref.read(settingsProvider.notifier).load();
      await ref.read(tasksProvider.notifier).loadAndRecover();
      await ref.read(referenceAssetsProvider.notifier).load();
      await ref.read(agentProvider.notifier).load();
      await ref.read(tagAutocompleteServiceProvider).reloadUsageCounts();
      if (mounted &&
          (summary.downloadedImages > 0 ||
              summary.uploadedImages > 0 ||
              summary.missingRemoteImages > 0 ||
              summary.mergedAssetLibraries > 0 ||
              summary.settingsUpdated)) {
        if (summary.missingRemoteImages > 0) {
          AppToast.info(
            context,
            '云同步完成：上传 ${summary.uploadedImages} 张，下载 ${summary.downloadedImages} 张（另有 ${summary.missingRemoteImages} 张图片云端缺失）',
          );
        } else {
          final cfgTip = summary.settingsUpdated ? '，已更新最新配置' : '';
          AppToast.success(
            context,
            '云同步完成：上传 ${summary.uploadedImages} 张，下载 ${summary.downloadedImages} 张，资产库 ${summary.mergedAssetLibraries} 个$cfgTip',
          );
        }
      }
    } catch (_) {}
  }

  Future<void> _checkStartupUpdate() async {
    try {
      final release = await ref.read(appUpdateServiceProvider).checkForUpdate();
      if (release == null || !mounted) return;
      await _showUpdateDialog(release);
    } catch (_) {}
  }

  Future<void> _showUpdateDialog(AppReleaseInfo release) async {
    await showAppUpdateDialog(context, release: release);
  }

  void _exitSelectionMode() {
    setState(() {
      _selectionMode = false;
      _selectedTaskIds.clear();
    });
  }

  void _toggleSelectTask(String taskId) {
    setState(() {
      if (_selectedTaskIds.contains(taskId)) {
        _selectedTaskIds.remove(taskId);
        if (_selectedTaskIds.isEmpty) _selectionMode = false;
      } else {
        _selectedTaskIds.add(taskId);
        _selectionMode = true;
      }
    });
  }

  Future<void> _batchDeleteSelected() async {
    if (_selectedTaskIds.isEmpty) return;
    final count = _selectedTaskIds.length;
    final ok = await ConfirmDialog.show(
      context,
      title: '批量删除任务',
      content: '确定删除已选中的 $count 个任务及其独享图片吗？此操作无法撤销。',
      confirmLabel: '删除 ($count)',
      destructive: true,
    );
    if (!ok || !mounted) return;
    await ref
        .read(tasksProvider.notifier)
        .deleteTasksBatch(_selectedTaskIds.toList());
    _exitSelectionMode();
    if (mounted) AppToast.success(context, '已删除 $count 个任务');
  }

  Future<void> _batchSaveToGallery() async {
    final tasks = ref
        .read(tasksProvider)
        .tasks
        .where((t) => _selectedTaskIds.contains(t.id))
        .toList();
    final store = ref.read(imageStoreProvider);
    var saved = 0;
    String? lastSavedPath;
    for (final t in tasks) {
      for (final imgId in t.outputImageIds) {
        final path = await store.getFilePath(imgId);
        if (path != null && !path.toLowerCase().endsWith('.svg')) {
          try {
            lastSavedPath = await GallerySaverService.saveImage(
              path,
              album: 'AIDrawPlayground',
            );
            saved++;
          } catch (_) {}
        }
      }
    }
    _exitSelectionMode();
    if (mounted) {
      AppToast.success(
        context,
        '已批量保存 $saved 张图片到${GallerySaverService.saveDestinationLabel}',
        actionLabel: (GallerySaverService.isDesktop && lastSavedPath != null)
            ? '打开文件夹'
            : null,
        onAction: (GallerySaverService.isDesktop && lastSavedPath != null)
            ? () => GallerySaverService.revealInFileManager(lastSavedPath!)
            : null,
      );
    }
  }

  Future<void> _batchExportZip() async {
    final tasks = ref
        .read(tasksProvider)
        .tasks
        .where((t) => _selectedTaskIds.contains(t.id))
        .toList();
    try {
      final zip =
          await ref.read(backupServiceProvider).exportSelectedTasksImagesZip(tasks);
      final savedPath = await GallerySaverService.exportFile(
        zip,
        shareText: 'AI Draw Playground 批量导出图片',
      );
      _exitSelectionMode();
      if (mounted && GallerySaverService.isDesktop && savedPath != null) {
        AppToast.success(
          context,
          '批量图片已导出',
          actionLabel: '打开文件夹',
          onAction: () => GallerySaverService.revealInFileManager(savedPath),
        );
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '导出失败：$e');
    }
  }

  Future<void> _batchAddToCollection() async {
    final collections = ref.read(tasksProvider).collections;
    if (collections.isEmpty) {
      AppToast.info(context, '请先创建一个收藏夹');
      await _createCollectionDialog();
      return;
    }
    final picked = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text('批量加入收藏夹', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
            const Divider(height: 1),
            for (final col in collections)
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(col.name),
                onTap: () => Navigator.of(ctx).pop(col.id),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    final count = _selectedTaskIds.length;
    await ref
        .read(tasksProvider.notifier)
        .addTasksToCollectionBatch(_selectedTaskIds.toList(), picked);
    _exitSelectionMode();
    if (mounted) AppToast.success(context, '已将 $count 个任务加入收藏夹');
  }

  Future<void> _manageCollectionSheet(FavoriteCollection col) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline_rounded),
              title: Text('重命名「${col.name}」'),
              onTap: () => Navigator.of(ctx).pop('rename'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded,
                  color: Theme.of(ctx).colorScheme.error),
              title: Text(
                '删除收藏夹「${col.name}」',
                style: TextStyle(color: Theme.of(ctx).colorScheme.error),
              ),
              onTap: () => Navigator.of(ctx).pop('delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'rename') {
      final ctrl = TextEditingController(text: col.name);
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('重命名收藏夹'),
          content: TextField(controller: ctrl, autofocus: true),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('保存')),
          ],
        ),
      );
      final nextName = ctrl.text.trim();
      ctrl.dispose();
      if (ok == true && nextName.isNotEmpty) {
        await ref.read(tasksProvider.notifier).renameCollection(col.id, nextName);
        if (mounted) AppToast.success(context, '收藏夹已重命名');
      }
    } else if (action == 'delete') {
      final ok = await ConfirmDialog.show(
        context,
        title: '删除收藏夹',
        content: '确定删除收藏夹「${col.name}」吗？（不会删除里面的任务图片）',
        confirmLabel: '删除',
        destructive: true,
      );
      if (ok && mounted) {
        await ref.read(tasksProvider.notifier).deleteCollection(col.id);
        if (mounted) AppToast.success(context, '已删除收藏夹');
      }
    }
  }

  void _togglePrivacyMode() {
    final privacy = ref.read(privacyModeProvider);
    if (privacy.enabled) {
      ref.read(privacyModeProvider.notifier).exit();
      AppToast.info(context, '已退出隐私模式，历史记录已恢复');
    } else {
      _exitSelectionMode();
      final taskIds = ref.read(tasksProvider).tasks.map((t) => t.id);
      final convIds = ref
          .read(agentProvider)
          .conversations
          .where((c) => c.messages.isNotEmpty)
          .map((c) => c.id);
      ref.read(privacyModeProvider.notifier).enter(
            existingTaskIds: taskIds,
            existingConversationIds: convIds,
          );
      AppToast.info(
        context,
        '已进入隐私模式，原有历史记录与收藏夹已隐藏',
        icon: Icons.visibility_off_outlined,
      );
    }
  }

  Future<void> _clearVisibleFailedTasks(List<TaskRecord> visibleFailed) async {
    if (visibleFailed.isEmpty) return;
    final ok = await ConfirmDialog.show(
      context,
      title: '清理失败任务',
      content: '确定清理当前筛选中的 ${visibleFailed.length} 条失败记录吗？此操作无法撤销。',
      confirmLabel: '清理 (${visibleFailed.length})',
      destructive: true,
    );
    if (!ok || !mounted) return;
    final count = await ref
        .read(tasksProvider.notifier)
        .clearFailedTasks(visibleFailed.map((e) => e.id).toList());
    if (mounted) {
      AppToast.success(context, '已清理 $count 条失败任务');
    }
  }

  void _openSettings({bool openPresets = false}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(autoOpenPresets: openPresets),
      ),
    );
  }

  Future<void> _showMasonryImageActions(
    MasonryImageEntry entry,
    List<TaskRecord> visibleTasks,
  ) async {
    final task = entry.task;
    final candidates = LightboxScreen.candidatesForTask(
      task,
      excludeImageId: entry.imageId,
    );
    await showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.info_outline_rounded),
              title: const Text('查看任务详情与参数'),
              onTap: () {
                Navigator.of(ctx).pop();
                TaskDetailSheet.show(
                  context,
                  task.id,
                  navigationTaskIds: visibleTasks.map((t) => t.id).toList(),
                );
              },
            ),
            if (candidates.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.compare_rounded),
                title: const Text('前后滑动对比 (Before/After)'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => LightboxScreen(
                        imageIds: [entry.imageId],
                        title: task.prompt,
                        compareCandidates: candidates,
                        initialCompareMode: true,
                      ),
                    ),
                  );
                },
              ),
            ListTile(
              leading: const Icon(Icons.add_photo_alternate_outlined),
              title: const Text('设为参考图'),
              onTap: () async {
                Navigator.of(ctx).pop();
                final bytes =
                    await ref.read(imageStoreProvider).readBytes(entry.imageId);
                if (bytes != null && mounted) {
                  ref.read(composerProvider.notifier).addInputImage(
                        InputImageDraft(
                          id: entry.imageId,
                          bytes: bytes,
                          mimeType: ImageUtils.detectMimeFromBytes(bytes),
                        ),
                      );
                  AppToast.success(context, '已添加到参考图列表');
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.open_in_full_rounded),
              title: const Text('可视化扩图 (Outpaint)'),
              onTap: () async {
                Navigator.of(ctx).pop();
                final bytes =
                    await ref.read(imageStoreProvider).readBytes(entry.imageId);
                if (bytes == null || !mounted) return;
                final res =
                    await Navigator.of(context).push<OutpaintExportResult>(
                  MaterialPageRoute(
                    builder: (_) => OutpaintEditorScreen(baseImageBytes: bytes),
                  ),
                );
                if (res != null && mounted) {
                  ref.read(composerProvider.notifier).addInputImage(
                        InputImageDraft(
                          id: 'outpaint_${DateTime.now().millisecondsSinceEpoch}',
                          bytes: res.expandedImagePng,
                          mimeType: 'image/png',
                          maskPngBytes: res.maskPng,
                        ),
                      );
                  if (ref.read(composerProvider).prompt.trim().isEmpty) {
                    ref.read(composerProvider.notifier).setPrompt(
                          '自然无缝地向外扩展画面边缘，保持原图风格、光影与透视完全一致',
                        );
                  }
                  AppToast.success(
                    context,
                    '已生成扩图画布与遮罩 (${res.width}×${res.height})',
                  );
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.collections_bookmark_outlined),
              title: const Text('存入角色 / 风格资产库'),
              onTap: () async {
                Navigator.of(ctx).pop();
                final saved = await ReferenceAssetsSheet.showSaveAssetDialog(
                  context,
                  ref,
                  storedImageId: entry.imageId,
                  suggestedName: task.prompt.trim().length > 18
                      ? task.prompt.trim().substring(0, 18)
                      : task.prompt.trim(),
                );
                if (saved != null && mounted) {
                  AppToast.success(context, '已存入资产库：${saved.name}');
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.checklist_rounded),
              title: const Text('多选任务'),
              onTap: () {
                Navigator.of(ctx).pop();
                _toggleSelectTask(task.id);
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tasksState = ref.watch(tasksProvider);
    final settings = ref.watch(settingsProvider);
    final privacy = ref.watch(privacyModeProvider);
    final assetsState = ref.watch(referenceAssetsProvider);
    final str = AppStrings.of(context, settings.language);
    final visibleAllTasks = tasksState.tasks
        .where((t) => !privacy.isTaskHidden(t))
        .toList();
    final visibleTasks = tasksState.filteredTasks
        .where((t) => !privacy.isTaskHidden(t))
        .toList();
    final runningCount =
        visibleAllTasks.where((t) => t.status == TaskStatus.running).length;
    final visibleFailed =
        visibleTasks.where((t) => t.status == TaskStatus.error).toList();
    final theme = Theme.of(context);

    final scaffold = CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
            if (_tabIndex == 0) {
              setState(() => _showSearch = true);
            }
          },
          const SingleActivator(LogicalKeyboardKey.keyB, control: true): () {
            if (_tabIndex == 0) {
              ReferenceAssetsSheet.show(context);
            }
          },
          const SingleActivator(LogicalKeyboardKey.escape): () {
            if (_showSearch) {
              setState(() => _showSearch = false);
              _searchCtrl.clear();
              ref.read(tasksProvider.notifier).setSearchQuery('');
            } else if (_selectionMode) {
              _exitSelectionMode();
            }
          },
        },
        child: Scaffold(
        appBar: AppBar(
          titleSpacing: 14,
          title: _showSearch
              ? TextField(
                  controller: _searchCtrl,
                  autofocus: true,
                  onChanged: (v) => ref.read(tasksProvider.notifier).setSearchQuery(v),
                  decoration: const InputDecoration(
                    hintText: '搜索提示词、模型或配置…',
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    filled: false,
                  ),
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(1.6),
                      decoration: BoxDecoration(
                        color: theme.cardColor,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: theme.dividerColor,
                          width: 1.2,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.18),
                            blurRadius: 10,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10.4),
                        child: Image.asset(
                          'assets/icon/app_icon.png',
                          width: 31,
                          height: 31,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => Container(
                            width: 31,
                            height: 31,
                            color: theme.colorScheme.surface,
                            child: Icon(
                              Icons.auto_awesome_rounded,
                              size: 17,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (runningCount > 0) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 10,
                              height: 10,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.8,
                                color: theme.colorScheme.onPrimary,
                              ),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              '$runningCount',
                              style: TextStyle(
                                fontSize: 11,
                                color: theme.colorScheme.onPrimary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
          actions: [
            if (_tabIndex == 0 && _selectionMode) ...[
              IconButton(
                tooltip: str.isEnglish ? 'Select all' : '全选',
                icon: const Icon(Icons.select_all_rounded),
                onPressed: () {
                  final allIds = visibleTasks.map((t) => t.id).toSet();
                  setState(() {
                    if (_selectedTaskIds.length == allIds.length) {
                      _selectedTaskIds.clear();
                      _selectionMode = false;
                    } else {
                      _selectedTaskIds
                        ..clear()
                        ..addAll(allIds);
                    }
                  });
                },
              ),
              IconButton(
                tooltip: str.isEnglish ? 'Invert selection' : '反选',
                icon: const Icon(Icons.flip_to_back_rounded),
                onPressed: () {
                  final allIds = visibleTasks.map((t) => t.id).toSet();
                  final inverted = allIds.difference(_selectedTaskIds);
                  setState(() {
                    _selectedTaskIds
                      ..clear()
                      ..addAll(inverted);
                    if (_selectedTaskIds.isEmpty) _selectionMode = false;
                  });
                },
              ),
              IconButton(
                tooltip: str.isEnglish ? 'Add to collection' : '加入收藏夹',
                icon: const Icon(Icons.folder_copy_outlined),
                onPressed: _batchAddToCollection,
              ),
              IconButton(
                tooltip: str.isEnglish
                    ? (GallerySaverService.isDesktop
                        ? 'Save to Pictures'
                        : 'Save to gallery')
                    : (GallerySaverService.isDesktop ? '保存到图片文件夹' : '保存到相册'),
                icon: const Icon(Icons.download_rounded),
                onPressed: _batchSaveToGallery,
              ),
              IconButton(
                tooltip: str.isEnglish ? 'Export ZIP' : '打包导出 ZIP',
                icon: const Icon(Icons.archive_outlined),
                onPressed: _batchExportZip,
              ),
              IconButton(
                tooltip: str.isEnglish ? 'Delete selected' : '批量删除',
                icon: Icon(Icons.delete_outline_rounded,
                    color: theme.colorScheme.error),
                onPressed: _batchDeleteSelected,
              ),
              IconButton(
                tooltip: str.isEnglish ? 'Exit selection' : '退出多选',
                icon: const Icon(Icons.close_rounded),
                onPressed: _exitSelectionMode,
              ),
            ] else ...[
              IconButton(
                tooltip: privacy.enabled
                    ? (str.isEnglish ? 'Exit Privacy Mode' : '退出隐私模式')
                    : (str.isEnglish ? 'Privacy Mode' : '隐私模式'),
                icon: Icon(
                  privacy.enabled
                      ? Icons.visibility_off_rounded
                      : Icons.visibility_off_outlined,
                  color: privacy.enabled ? theme.colorScheme.primary : null,
                ),
                onPressed: _togglePrivacyMode,
              ),
              if (_tabIndex == 0) ...[
                IconButton(
                  tooltip: tasksState.masonryView ? '切换任务卡片视图' : '切换纯图瀑布流',
                  icon: Icon(
                    tasksState.masonryView
                        ? Icons.view_agenda_outlined
                        : Icons.dashboard_outlined,
                  ),
                  onPressed: () => ref
                      .read(tasksProvider.notifier)
                      .setMasonryView(!tasksState.masonryView),
                ),
                IconButton(
                  tooltip: '多维筛选',
                  icon: Badge(
                    isLabelVisible: tasksState.galleryFilter.isActive,
                    label: Text('${tasksState.galleryFilter.activeCount}'),
                    child: Icon(
                      Icons.filter_list_rounded,
                      color: tasksState.galleryFilter.isActive
                          ? theme.colorScheme.primary
                          : null,
                    ),
                  ),
                  onPressed: () async {
                    final next = await GalleryFilterSheet.show(
                      context,
                      current: tasksState.galleryFilter,
                      allTasks: visibleAllTasks,
                    );
                    if (next != null) {
                      ref.read(tasksProvider.notifier).setGalleryFilter(next);
                    }
                  },
                ),
                IconButton(
                  tooltip: _showSearch
                      ? (str.isEnglish ? 'Close search' : '关闭搜索')
                      : (str.isEnglish ? 'Search' : '搜索'),
                  icon: Icon(_showSearch ? Icons.close_rounded : Icons.search_rounded),
                  onPressed: () {
                    setState(() => _showSearch = !_showSearch);
                    if (!_showSearch) {
                      _searchCtrl.clear();
                      ref.read(tasksProvider.notifier).setSearchQuery('');
                    }
                  },
                ),
              ],
              IconButton(
                tooltip: str.settings,
                icon: const Icon(Icons.settings_outlined),
                onPressed: () => _openSettings(),
              ),
              const SizedBox(width: 4),
            ],
          ],
        ),
        body: TweenAnimationBuilder<double>(
          key: ValueKey('home_tab_$_tabIndex'),
          tween: Tween<double>(begin: 0, end: 1),
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          builder: (context, t, child) => Opacity(
            opacity: t,
            child: Transform.translate(
              offset: Offset(0, (1 - t) * 10),
              child: child,
            ),
          ),
          child: DecoratedBox(
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
          ),
          child: Column(
          children: [
            // 分段导航条（桌面宽屏居中收束宽度，手机全宽）
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.sizeOf(context).width >= 720
                        ? 420
                        : double.infinity,
                  ),
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: theme.cardColor.withValues(alpha: 0.86),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: theme.dividerColor.withValues(alpha: 0.9),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: theme.brightness == Brightness.dark
                                ? 0.22
                                : 0.05,
                          ),
                          blurRadius: 16,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        _SegmentButton(
                          icon: Icons.photo_library_outlined,
                          label: str.gallery,
                          selected: _tabIndex == 0,
                          onTap: () => setState(() => _tabIndex = 0),
                        ),
                        _SegmentButton(
                          icon: Icons.chat_bubble_outline_rounded,
                          label: str.agent,
                          selected: _tabIndex == 1,
                          onTap: () => setState(() => _tabIndex = 1),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            if (privacy.enabled)
              Container(
                margin: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: theme.colorScheme.primary.withValues(alpha: 0.28),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.visibility_off_outlined, size: 15),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        str.isEnglish
                            ? 'Privacy Mode active — previous history hidden'
                            : '隐私模式已开启 — 已隐藏原有历史、收藏与对话',
                        style: theme.textTheme.labelSmall,
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 26),
                      ),
                      onPressed: _togglePrivacyMode,
                      child: Text(str.isEnglish ? 'Exit' : '退出'),
                    ),
                  ],
                ),
              ),

            if (_tabIndex == 0) ...[
              SizedBox(
                height: 40,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  children: [
                    _FilterPill(
                      label: '${str.all} (${visibleAllTasks.length})',
                      selected: tasksState.filterMode == 'all',
                      onTap: () =>
                          ref.read(tasksProvider.notifier).setFilterMode('all'),
                    ),
                    const SizedBox(width: 6),
                    if (runningCount > 0) ...[
                      _FilterPill(
                        label: '${str.running} ($runningCount)',
                        selected: tasksState.filterMode == 'running',
                        onTap: () => ref
                            .read(tasksProvider.notifier)
                            .setFilterMode('running'),
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (!privacy.enabled) ...[
                      _FilterPill(
                        label: str.favorites,
                        selected: tasksState.filterMode == 'favorites',
                        onTap: () => ref
                            .read(tasksProvider.notifier)
                            .setFilterMode('favorites'),
                      ),
                      const SizedBox(width: 6),
                      for (final col in tasksState.collections) ...[
                        GestureDetector(
                          onLongPress: () => _manageCollectionSheet(col),
                          child: _FilterPill(
                            label: col.name,
                            selected: tasksState.filterMode == 'col:${col.id}',
                            onTap: () => ref
                                .read(tasksProvider.notifier)
                                .setFilterMode('col:${col.id}'),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                    ],
                    _FilterPill(
                      label: str.failed,
                      selected: tasksState.filterMode == 'failed',
                      onTap: () =>
                          ref.read(tasksProvider.notifier).setFilterMode('failed'),
                    ),
                    if (tasksState.filterMode == 'failed' &&
                        visibleFailed.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      ActionChip(
                        avatar: Icon(
                          Icons.delete_sweep_outlined,
                          size: 15,
                          color: theme.colorScheme.error,
                        ),
                        label: Text(
                          str.isEnglish
                              ? 'Clear Failed (${visibleFailed.length})'
                              : '清理失败 (${visibleFailed.length})',
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.error,
                          ),
                        ),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _clearVisibleFailedTasks(visibleFailed),
                      ),
                    ],
                    if (!privacy.enabled) ...[
                      const SizedBox(width: 6),
                      ActionChip(
                        avatar: const Icon(Icons.grid_view_rounded, size: 15),
                        label: Text(
                          str.isEnglish ? 'Folders' : '封面管理',
                          style: const TextStyle(fontSize: 12),
                        ),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => CollectionsOverviewSheet.show(
                          context,
                          onSelectFilterMode: (mode) =>
                              ref.read(tasksProvider.notifier).setFilterMode(mode),
                          onCreateCollection: _createCollectionDialog,
                        ),
                      ),
                      const SizedBox(width: 6),
                      ActionChip(
                        avatar: const Icon(Icons.create_new_folder_outlined, size: 15),
                        label: Text(str.collection, style: const TextStyle(fontSize: 12)),
                        visualDensity: VisualDensity.compact,
                        onPressed: _createCollectionDialog,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 6),
              if (tasksState.galleryFilter.isActive)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        if (tasksState.galleryFilter.orientation != 'all') ...[
                          InputChip(
                            label: Text(
                              switch (tasksState.galleryFilter.orientation) {
                                'portrait' => '竖屏',
                                'landscape' => '横屏',
                                'square' => '方形',
                                _ => tasksState.galleryFilter.orientation,
                              },
                              style: const TextStyle(fontSize: 11.5),
                            ),
                            visualDensity: VisualDensity.compact,
                            onDeleted: () => ref
                                .read(tasksProvider.notifier)
                                .setGalleryFilter(
                                  tasksState.galleryFilter
                                      .copyWith(orientation: 'all'),
                                ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        if (tasksState.galleryFilter.referenceFilter != 'all') ...[
                          InputChip(
                            label: Text(
                              tasksState.galleryFilter.referenceFilter == 'text2img'
                                  ? '仅文生图'
                                  : '含参考图',
                              style: const TextStyle(fontSize: 11.5),
                            ),
                            visualDensity: VisualDensity.compact,
                            onDeleted: () => ref
                                .read(tasksProvider.notifier)
                                .setGalleryFilter(
                                  tasksState.galleryFilter
                                      .copyWith(referenceFilter: 'all'),
                                ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        if (tasksState.galleryFilter.dateRange != 'all') ...[
                          InputChip(
                            label: Text(
                              switch (tasksState.galleryFilter.dateRange) {
                                'today' => '今天',
                                '7d' => '近7天',
                                '30d' => '近30天',
                                _ => tasksState.galleryFilter.dateRange,
                              },
                              style: const TextStyle(fontSize: 11.5),
                            ),
                            visualDensity: VisualDensity.compact,
                            onDeleted: () => ref
                                .read(tasksProvider.notifier)
                                .setGalleryFilter(
                                  tasksState.galleryFilter
                                      .copyWith(dateRange: 'all'),
                                ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        if (tasksState.galleryFilter.model != null) ...[
                          InputChip(
                            label: Text(
                              tasksState.galleryFilter.model!,
                              style: const TextStyle(fontSize: 11.5),
                            ),
                            visualDensity: VisualDensity.compact,
                            onDeleted: () => ref
                                .read(tasksProvider.notifier)
                                .setGalleryFilter(
                                  tasksState.galleryFilter
                                      .copyWith(clearModel: true),
                                ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        if (tasksState.galleryFilter.provider != null) ...[
                          InputChip(
                            label: Text(
                              tasksState.galleryFilter.provider!,
                              style: const TextStyle(fontSize: 11.5),
                            ),
                            visualDensity: VisualDensity.compact,
                            onDeleted: () => ref
                                .read(tasksProvider.notifier)
                                .setGalleryFilter(
                                  tasksState.galleryFilter
                                      .copyWith(clearProvider: true),
                                ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        ActionChip(
                          label: const Text('重置筛选', style: TextStyle(fontSize: 11.5)),
                          visualDensity: VisualDensity.compact,
                          onPressed: () =>
                              ref.read(tasksProvider.notifier).resetGalleryFilter(),
                        ),
                      ],
                    ),
                  ),
                ),

              Expanded(
                child: visibleTasks.isEmpty
                    ? _EmptyGalleryHero(
                        hasAnyTasks: visibleAllTasks.isNotEmpty,
                        onOpenPresets: () => _openSettings(openPresets: true),
                      )
                    : tasksState.masonryView
                        ? MasonryGalleryView(
                            tasks: visibleTasks,
                            filter: tasksState.galleryFilter,
                            selectionMode: _selectionMode,
                            selectedTaskIds: _selectedTaskIds,
                            onTapImage: (entry, allEntries, flatIndex) {
                              if (_selectionMode) {
                                _toggleSelectTask(entry.task.id);
                                return;
                              }
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => LightboxScreen(
                                    imageIds: allEntries
                                        .map((e) => e.imageId)
                                        .toList(),
                                    initialIndex: flatIndex,
                                    title: entry.task.prompt,
                                    compareCandidates:
                                        LightboxScreen.candidatesForTask(
                                      entry.task,
                                      excludeImageId: entry.imageId,
                                    ),
                                  ),
                                ),
                              );
                            },
                            onLongPressImage: (entry) =>
                                _showMasonryImageActions(entry, visibleTasks),
                          )
                        : LayoutBuilder(
                            builder: (context, constraints) {
                              Widget buildTaskCard(int idx) {
                                final task = visibleTasks[idx];
                                final isSelected =
                                    _selectedTaskIds.contains(task.id);
                                return TaskCard(
                                  key: ValueKey(task.id),
                                  task: task,
                                  selectionMode: _selectionMode,
                                  selected: isSelected,
                                  alwaysShowRetry:
                                      settings.alwaysShowRetryButton,
                                  retryHint: tasksState.retryHintFor(task.id),
                                  onLongPress: () => _toggleSelectTask(task.id),
                                  onTapImage: () {
                                    final ids = task.outputImageIds.isNotEmpty
                                        ? task.outputImageIds
                                        : [
                                            if (task.partialPreviewImageId !=
                                                null)
                                              task.partialPreviewImageId!
                                          ];
                                    if (ids.isEmpty) return;
                                    final withImages = visibleTasks
                                        .where((t) =>
                                            t.outputImageIds.isNotEmpty ||
                                            t.partialPreviewImageId != null)
                                        .toList();
                                    final tIdx = withImages
                                        .indexWhere((t) => t.id == task.id);
                                    Navigator.of(context).push(
                                      MaterialPageRoute(
                                        builder: (_) => LightboxScreen(
                                          imageIds: ids,
                                          title: task.prompt,
                                          taskList: withImages,
                                          initialTaskIndex:
                                              tIdx >= 0 ? tIdx : null,
                                        ),
                                      ),
                                    );
                                  },
                                  onTapCard: () {
                                    if (_selectionMode) {
                                      _toggleSelectTask(task.id);
                                    } else {
                                      TaskDetailSheet.show(
                                        context,
                                        task.id,
                                        navigationTaskIds: visibleTasks
                                            .map((t) => t.id)
                                            .toList(),
                                      );
                                    }
                                  },
                                  onToggleFavorite: () => ref
                                      .read(tasksProvider.notifier)
                                      .toggleFavorite(task.id),
                                  savedToLibrary: assetsState
                                      .hasAnyImageInLibraries(
                                          task.outputImageIds),
                                  onSaveToLibrary: task
                                          .outputImageIds.isNotEmpty
                                      ? () => ReferenceAssetsSheet
                                          .showSaveTaskToLibrariesSheet(
                                            context,
                                            ref,
                                            task,
                                          )
                                      : null,
                                  onRetry: () => ref
                                      .read(tasksProvider.notifier)
                                      .retryTask(task),
                                  onUseAsReference: () async {
                                    if (task.outputImageIds.isEmpty) return;
                                    final firstId = task.outputImageIds.first;
                                    final bytes = await ref
                                        .read(imageStoreProvider)
                                        .readBytes(firstId);
                                    if (bytes != null) {
                                      ref
                                          .read(composerProvider.notifier)
                                          .addInputImage(
                                            InputImageDraft(
                                              id: firstId,
                                              bytes: bytes,
                                              mimeType: ImageUtils
                                                  .detectMimeFromBytes(bytes),
                                            ),
                                          );
                                      if (context.mounted) {
                                        AppToast.success(
                                          context,
                                          '已添加到参考图列表',
                                          icon:
                                              Icons.add_photo_alternate_outlined,
                                        );
                                      }
                                    }
                                  },
                                  onDelete: () async {
                                    final ok = await ConfirmDialog.show(
                                      context,
                                      title: '删除任务',
                                      content: '确定删除这条生成记录及其独享图片吗？删除后无法恢复。',
                                      confirmLabel: '删除',
                                      destructive: true,
                                    );
                                    if (!ok || !context.mounted) return;
                                    await ref
                                        .read(tasksProvider.notifier)
                                        .deleteTask(task.id);
                                    if (context.mounted) {
                                      AppToast.success(context, '已删除任务');
                                    }
                                  },
                                  onCancel: () async {
                                    final ok = await ConfirmDialog.show(
                                      context,
                                      title: '停止生成',
                                      content: '确定停止当前正在进行的绘图任务吗？',
                                      confirmLabel: '停止',
                                      destructive: true,
                                    );
                                    if (!ok || !context.mounted) return;
                                    await ref
                                        .read(tasksProvider.notifier)
                                        .cancelTask(task.id);
                                    if (context.mounted) {
                                      AppToast.info(context, '已停止生成任务');
                                    }
                                  },
                                );
                              }

                              if (constraints.maxWidth >= 920) {
                                final cols =
                                    constraints.maxWidth >= 1480 ? 3 : 2;
                                return MasonryGridView.count(
                                  crossAxisCount: cols,
                                  mainAxisSpacing: 2,
                                  crossAxisSpacing: 2,
                                  cacheExtent: 720,
                                  addAutomaticKeepAlives: false,
                                  padding:
                                      const EdgeInsets.fromLTRB(6, 0, 6, 12),
                                  itemCount: visibleTasks.length,
                                  itemBuilder: (_, idx) => buildTaskCard(idx),
                                );
                              }

                              return ListView.builder(
                                scrollCacheExtent:
                                    const ScrollCacheExtent.pixels(640),
                                addAutomaticKeepAlives: false,
                                padding: const EdgeInsets.only(bottom: 12),
                                itemCount: visibleTasks.length,
                                itemBuilder: (_, idx) => buildTaskCard(idx),
                              );
                            },
                          ),
              ),

              const ComposerSheet(),
            ] else
              const Expanded(child: AgentTab()),
          ],
        ),
          ),
        ),
        ),
      );
    return GallerySaverService.isDesktop
        ? scaffold
        : WithForegroundTask(child: scaffold);
  }
}

class _EmptyGalleryHero extends StatelessWidget {
  final bool hasAnyTasks;
  final VoidCallback onOpenPresets;

  const _EmptyGalleryHero({
    required this.hasAnyTasks,
    required this.onOpenPresets,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: 0, end: 1),
          duration: const Duration(milliseconds: 380),
          curve: Curves.easeOutCubic,
          builder: (context, t, child) => Opacity(
            opacity: t,
            child: Transform.translate(
              offset: Offset(0, (1 - t) * 14),
              child: child,
            ),
          ),
          child: Container(
          constraints: const BoxConstraints(maxWidth: 348),
          padding: const EdgeInsets.fromLTRB(24, 26, 24, 24),
          decoration: BoxDecoration(
            color: theme.cardColor,
            borderRadius: BorderRadius.circular(28),
            border: Border.all(
              color: theme.colorScheme.primary.withValues(alpha: 0.22),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(
                  alpha: theme.brightness == Brightness.dark ? 0.35 : 0.07,
                ),
                blurRadius: 28,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: theme.dividerColor),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.16),
                      blurRadius: 16,
                      offset: const Offset(0, 5),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(19),
                  child: Image.asset(
                    'assets/icon/app_icon.png',
                    width: 64,
                    height: 64,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      width: 64,
                      height: 64,
                      color: theme.colorScheme.surfaceContainerHighest,
                      child: const Icon(Icons.brush_rounded, size: 30),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                hasAnyTasks ? '当前筛选暂无匹配作品' : '开始你的 AI 绘画创作',
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                hasAnyTasks
                    ? '尝试切换筛选条件或清除搜索关键词。'
                    : '内置 APIMart、摸鱼 AI、JuCodex、MaruCode、Sublyx、Google Gemini、OpenAI、fal.ai 等预置服务商，支持 Android 与 Windows 跨端创作。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  height: 1.5,
                ),
              ),
              if (!hasAnyTasks) ...[
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: onOpenPresets,
                    icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
                    label: const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('一键导入预置服务商', maxLines: 1, softWrap: false),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        ),
      ),
    );
  }
}

class _SegmentButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SegmentButton({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: selected
                ? theme.colorScheme.primary
                : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.16),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 16,
                color: selected
                    ? theme.colorScheme.onPrimary
                    : theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected
                      ? theme.colorScheme.onPrimary
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _FilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? theme.colorScheme.primary : theme.cardColor,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? Colors.transparent
                : theme.dividerColor.withValues(alpha: 0.85),
          ),
          boxShadow: selected
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.16),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ]
              : null,
        ),
        child: Text(
          label,
          maxLines: 1,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected
                ? theme.colorScheme.onPrimary
                : theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
