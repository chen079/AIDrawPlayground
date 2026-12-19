import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/image_utils.dart';
import '../../models/task_models.dart';
import '../../state/agent_controller.dart';
import '../../state/services_provider.dart';
import '../../state/tasks_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/composer_sheet.dart';
import '../widgets/task_card.dart';
import 'agent_tab.dart';
import 'lightbox_screen.dart';
import 'settings_screen.dart';
import 'task_detail_sheet.dart';

/// 现代化主界面：应用图标品牌头、流光暗色背景、分段导航、收藏夹筛选与底部毛玻璃输入面板
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with WidgetsBindingObserver {
  int _tabIndex = 0; // 0 = 画廊, 1 = Agent
  bool _showSearch = false;
  final TextEditingController _searchCtrl = TextEditingController();
  StreamSubscription<String>? _notifTapSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    try {
      await ref.read(notificationServiceProvider).init();
      await ref.read(keepAliveServiceProvider).init();
      await ref.read(settingsProvider.notifier).load();
      await ref.read(tasksProvider.notifier).loadAndRecover();
      await ref.read(agentProvider.notifier).load();
    } catch (_) {
      // 忽略测试环境无原生存储通道时的初始化异常
    }

    _notifTapSub =
        ref.read(notificationServiceProvider).onNotificationTaskTapped.listen((taskId) {
      if (!mounted) return;
      setState(() => _tabIndex = 0);
      TaskDetailSheet.show(context, taskId);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final isForeground = state == AppLifecycleState.resumed;
    ref.read(notificationServiceProvider).isAppInForeground = isForeground;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notifTapSub?.cancel();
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

  void _openSettings({bool openPresets = false}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(autoOpenPresets: openPresets),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tasksState = ref.watch(tasksProvider);
    final runningCount = tasksState.runningCount;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return WithForegroundTask(
      child: Scaffold(
        extendBodyBehindAppBar: false,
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
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(9),
                      child: Image.asset(
                        'assets/icon/app_icon.png',
                        width: 30,
                        height: 30,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Container(
                          width: 30,
                          height: 30,
                          decoration: const BoxDecoration(
                            gradient: AppTheme.brandGradient,
                          ),
                          child: const Icon(Icons.auto_awesome,
                              size: 16, color: Colors.white),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    const Text('AI Draw Playground'),
                    if (runningCount > 0) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          gradient: AppTheme.buttonGradient,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 10,
                              height: 10,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.8,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              '$runningCount',
                              style: const TextStyle(
                                fontSize: 11,
                                color: Colors.white,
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
            if (_tabIndex == 0)
              IconButton(
                tooltip: _showSearch ? '关闭搜索' : '搜索',
                icon: Icon(_showSearch ? Icons.close_rounded : Icons.search_rounded),
                onPressed: () {
                  setState(() => _showSearch = !_showSearch);
                  if (!_showSearch) {
                    _searchCtrl.clear();
                    ref.read(tasksProvider.notifier).setSearchQuery('');
                  }
                },
              ),
            IconButton(
              tooltip: '设置与服务商预置',
              icon: const Icon(Icons.tune_rounded),
              onPressed: () => _openSettings(),
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: Stack(
          children: [
            // 深色模式顶部柔和氛围极光背景
            if (isDark)
              Positioned(
                top: -90,
                left: -40,
                right: -40,
                height: 240,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: Alignment.topCenter,
                        radius: 0.9,
                        colors: [
                          AppTheme.brandIndigo.withValues(alpha: 0.16),
                          AppTheme.brandViolet.withValues(alpha: 0.06),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            Column(
              children: [
                // 现代化分段导航条
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: theme.cardColor.withValues(alpha: 0.9),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: theme.dividerColor),
                    ),
                    child: Row(
                      children: [
                        _SegmentButton(
                          icon: Icons.photo_library_outlined,
                          label: '画廊',
                          selected: _tabIndex == 0,
                          onTap: () => setState(() => _tabIndex = 0),
                        ),
                        _SegmentButton(
                          icon: Icons.auto_awesome_outlined,
                          label: 'Agent',
                          selected: _tabIndex == 1,
                          onTap: () => setState(() => _tabIndex = 1),
                        ),
                      ],
                    ),
                  ),
                ),

                if (_tabIndex == 0) ...[
                  SizedBox(
                    height: 38,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      children: [
                        _FilterPill(
                          label: '全部 (${tasksState.tasks.length})',
                          selected: tasksState.filterMode == 'all',
                          onTap: () =>
                              ref.read(tasksProvider.notifier).setFilterMode('all'),
                        ),
                        const SizedBox(width: 6),
                        if (runningCount > 0) ...[
                          _FilterPill(
                            label: '进行中 ($runningCount)',
                            selected: tasksState.filterMode == 'running',
                            onTap: () => ref
                                .read(tasksProvider.notifier)
                                .setFilterMode('running'),
                          ),
                          const SizedBox(width: 6),
                        ],
                        _FilterPill(
                          label: '收藏',
                          selected: tasksState.filterMode == 'favorites',
                          onTap: () => ref
                              .read(tasksProvider.notifier)
                              .setFilterMode('favorites'),
                        ),
                        const SizedBox(width: 6),
                        for (final col in tasksState.collections) ...[
                          _FilterPill(
                            label: col.name,
                            selected: tasksState.filterMode == 'col:${col.id}',
                            onTap: () => ref
                                .read(tasksProvider.notifier)
                                .setFilterMode('col:${col.id}'),
                          ),
                          const SizedBox(width: 6),
                        ],
                        _FilterPill(
                          label: '失败',
                          selected: tasksState.filterMode == 'failed',
                          onTap: () =>
                              ref.read(tasksProvider.notifier).setFilterMode('failed'),
                        ),
                        const SizedBox(width: 6),
                        ActionChip(
                          avatar: const Icon(Icons.create_new_folder_outlined, size: 15),
                          label: const Text('收藏夹', style: TextStyle(fontSize: 12)),
                          visualDensity: VisualDensity.compact,
                          onPressed: _createCollectionDialog,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),

                  Expanded(
                    child: tasksState.filteredTasks.isEmpty
                        ? _EmptyGalleryHero(
                            hasAnyTasks: tasksState.tasks.isNotEmpty,
                            onOpenPresets: () => _openSettings(openPresets: true),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.only(bottom: 16),
                            itemCount: tasksState.filteredTasks.length,
                            itemBuilder: (_, idx) {
                              final task = tasksState.filteredTasks[idx];
                              return TaskCard(
                                key: ValueKey(task.id),
                                task: task,
                                onTapImage: () {
                                  final ids = task.outputImageIds.isNotEmpty
                                      ? task.outputImageIds
                                      : [
                                          if (task.partialPreviewImageId != null)
                                            task.partialPreviewImageId!
                                        ];
                                  if (ids.isEmpty) return;
                                  Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => LightboxScreen(
                                        imageIds: ids,
                                        title: task.prompt,
                                      ),
                                    ),
                                  );
                                },
                                onTapCard: () => TaskDetailSheet.show(context, task.id),
                                onToggleFavorite: () => ref
                                    .read(tasksProvider.notifier)
                                    .toggleFavorite(task.id),
                                onRetry: () =>
                                    ref.read(tasksProvider.notifier).retryTask(task),
                                onUseAsReference: () async {
                                  if (task.outputImageIds.isEmpty) return;
                                  final firstId = task.outputImageIds.first;
                                  final bytes = await ref
                                      .read(imageStoreProvider)
                                      .readBytes(firstId);
                                  if (bytes != null) {
                                    ref.read(composerProvider.notifier).addInputImage(
                                          InputImageDraft(
                                            id: firstId,
                                            bytes: bytes,
                                            mimeType:
                                                ImageUtils.detectMimeFromBytes(bytes),
                                          ),
                                        );
                                    ref.read(composerProvider.notifier).setExpanded(true);
                                  }
                                },
                                onDelete: () =>
                                    ref.read(tasksProvider.notifier).deleteTask(task.id),
                                onCancel: () =>
                                    ref.read(tasksProvider.notifier).cancelTask(task.id),
                              );
                            },
                          ),
                  ),

                  const ComposerSheet(),
                ] else
                  const Expanded(child: AgentTab()),
              ],
            ),
          ],
        ),
      ),
    );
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
        child: Container(
          constraints: const BoxConstraints(maxWidth: 360),
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            color: theme.cardColor.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: theme.dividerColor),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 68,
                height: 68,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  boxShadow: [
                    BoxShadow(
                      color: AppTheme.brandIndigo.withValues(alpha: 0.3),
                      blurRadius: 20,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: Image.asset(
                  'assets/icon/app_icon.png',
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Container(
                    decoration: const BoxDecoration(gradient: AppTheme.brandGradient),
                    child: const Icon(Icons.auto_awesome_rounded,
                        size: 34, color: Colors.white),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                hasAnyTasks ? '当前筛选暂无匹配作品' : '开启你的 AI 绘画工作台',
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Text(
                hasAnyTasks
                    ? '尝试切换筛选条件或清除搜索关键词。'
                    : '内置 APIMart、摸鱼 AI、JuCodex、MaruCode、Sublyx、Google Gemini、OpenAI、fal.ai 等预置服务商，支持 Android 后台防断联与成图大图通知。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  height: 1.5,
                ),
              ),
              if (!hasAnyTasks) ...[
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.tonalIcon(
                    onPressed: onOpenPresets,
                    icon: const Icon(Icons.rocket_launch_outlined, size: 18),
                    label: const Text('一键导入预置服务商'),
                  ),
                ),
              ],
            ],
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
            gradient: selected ? AppTheme.buttonGradient : null,
            borderRadius: BorderRadius.circular(12),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: AppTheme.brandIndigo.withValues(alpha: 0.28),
                      blurRadius: 10,
                      offset: const Offset(0, 2),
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
                    ? Colors.white
                    : theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected
                      ? Colors.white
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
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      selected: selected,
      visualDensity: VisualDensity.compact,
      onSelected: (_) => onTap(),
    );
  }
}
