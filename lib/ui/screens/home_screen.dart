import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/image_utils.dart';
import '../../models/task_models.dart';
import '../../state/agent_controller.dart';
import '../../state/services_provider.dart';
import '../../state/tasks_controller.dart';
import '../widgets/composer_sheet.dart';
import '../widgets/task_card.dart';
import 'agent_tab.dart';
import 'lightbox_screen.dart';
import 'settings_screen.dart';
import 'task_detail_sheet.dart';

/// 主界面：顶部画廊 / Agent 分段切换、搜索与收藏夹筛选、后台保活状态提示与底部悬浮绘图输入栏
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> with WidgetsBindingObserver {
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

    _notifTapSub = ref.read(notificationServiceProvider).onNotificationTaskTapped.listen((taskId) {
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

  @override
  Widget build(BuildContext context) {
    final tasksState = ref.watch(tasksProvider);
    final runningCount = tasksState.runningCount;
    final theme = Theme.of(context);

    return WithForegroundTask(
      child: Scaffold(
        appBar: AppBar(
          title: _showSearch
              ? TextField(
                  controller: _searchCtrl,
                  autofocus: true,
                  onChanged: (v) => ref.read(tasksProvider.notifier).setSearchQuery(v),
                  decoration: const InputDecoration(
                    hintText: '搜索提示词、模型或配置…',
                    border: InputBorder.none,
                    filled: false,
                  ),
                )
              : Row(
                  children: [
                    const Text('AI Draw Playground'),
                    if (runningCount > 0) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 10,
                              height: 10,
                              child: CircularProgressIndicator(strokeWidth: 1.8),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              '$runningCount 绘制中',
                              style: TextStyle(
                                fontSize: 11,
                                color: theme.colorScheme.primary,
                                fontWeight: FontWeight.w600,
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
              tooltip: '设置',
              icon: const Icon(Icons.settings_outlined),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SettingsScreen()),
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            // 顶部画廊 / Agent 分段切换条（贴合移动端参考界面）
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: theme.cardColor,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: theme.dividerColor),
                ),
                child: Row(
                  children: [
                    _SegmentButton(
                      label: '画廊',
                      selected: _tabIndex == 0,
                      onTap: () => setState(() => _tabIndex = 0),
                    ),
                    _SegmentButton(
                      label: 'Agent',
                      selected: _tabIndex == 1,
                      onTap: () => setState(() => _tabIndex = 1),
                    ),
                  ],
                ),
              ),
            ),

            if (_tabIndex == 0) ...[
              // 筛选与收藏夹标签条
              SizedBox(
                height: 36,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  children: [
                    _FilterPill(
                      label: '全部 (${tasksState.tasks.length})',
                      selected: tasksState.filterMode == 'all',
                      onTap: () => ref.read(tasksProvider.notifier).setFilterMode('all'),
                    ),
                    const SizedBox(width: 6),
                    if (runningCount > 0) ...[
                      _FilterPill(
                        label: '进行中 ($runningCount)',
                        selected: tasksState.filterMode == 'running',
                        onTap: () => ref.read(tasksProvider.notifier).setFilterMode('running'),
                      ),
                      const SizedBox(width: 6),
                    ],
                    _FilterPill(
                      label: '收藏',
                      selected: tasksState.filterMode == 'favorites',
                      onTap: () => ref.read(tasksProvider.notifier).setFilterMode('favorites'),
                    ),
                    const SizedBox(width: 6),
                    for (final col in tasksState.collections) ...[
                      _FilterPill(
                        label: col.name,
                        selected: tasksState.filterMode == 'col:${col.id}',
                        onTap: () =>
                            ref.read(tasksProvider.notifier).setFilterMode('col:${col.id}'),
                      ),
                      const SizedBox(width: 6),
                    ],
                    _FilterPill(
                      label: '失败',
                      selected: tasksState.filterMode == 'failed',
                      onTap: () => ref.read(tasksProvider.notifier).setFilterMode('failed'),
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

              // 画廊任务卡片流
              Expanded(
                child: tasksState.filteredTasks.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(28),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.palette_outlined,
                                size: 48,
                                color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.45),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                tasksState.tasks.isEmpty ? '还没有绘图记录' : '没有匹配的任务',
                                style: theme.textTheme.titleMedium,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '在下方输入提示词即可开始创作，先点右上角设置配置 API Key。',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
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
                            onToggleFavorite: () =>
                                ref.read(tasksProvider.notifier).toggleFavorite(task.id),
                            onRetry: () => ref.read(tasksProvider.notifier).retryTask(task),
                            onUseAsReference: () async {
                              if (task.outputImageIds.isEmpty) return;
                              final firstId = task.outputImageIds.first;
                              final bytes =
                                  await ref.read(imageStoreProvider).readBytes(firstId);
                              if (bytes != null) {
                                ref.read(composerProvider.notifier).addInputImage(
                                      InputImageDraft(
                                        id: firstId,
                                        bytes: bytes,
                                        mimeType: ImageUtils.detectMimeFromBytes(bytes),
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

              // 底部悬浮可展开绘图输入面板
              const ComposerSheet(),
            ] else
              const Expanded(child: AgentTab()),
          ],
        ),
      ),
    );
  }
}

class _SegmentButton extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SegmentButton({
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
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: selected
                ? theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.9)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected
                  ? theme.colorScheme.onSurface
                  : theme.colorScheme.onSurfaceVariant,
            ),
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
